with Ada.Unchecked_Deallocation;

with Imagelib.Codecs.SVG.Unicode;
with Imagelib.Failures;

package body Imagelib.Codecs.SVG.Bidi is

   use Imagelib.Codecs.SVG.Unicode;

   Max_Depth : constant := 125;

   type Class_Array is array (Positive range <>) of Bidi_Class;
   type Class_Access is access Class_Array;
   type Natural_Array is array (Positive range <>) of Natural;
   type Natural_Access is access Natural_Array;
   type Boolean_Array is array (Positive range <>) of Boolean;
   type Boolean_Access is access Boolean_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Class_Array, Class_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Natural_Array, Natural_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Boolean_Array, Boolean_Access);

   function Is_Isolate_Initiator (C : Bidi_Class) return Boolean is (C in LRI | RLI | FSI);

   function Is_Removed_By_X9 (C : Bidi_Class) return Boolean is (C in LRE | RLE | LRO | RLO | PDF | BN);

   --  Neutral or isolate formatting, for N1 and N2.
   function Is_NI (C : Bidi_Class) return Boolean is (C in B | S | WS | ON | LRI | RLI | FSI | PDI);

   procedure Resolve (Codes : Code_Array; Paragraph : Natural; Levels : out Level_Array) is
      First : constant Positive := Codes'First;
      Last  : constant Natural := Codes'Last;

      Original : Class_Access := new Class_Array (First .. Last);
      Types    : Class_Access := new Class_Array (First .. Last);
      --  The matching PDI of an isolate initiator, or 0; whether a PDI is
      --  matched.
      Match    : Natural_Access := new Natural_Array (First .. Last);
      Matched  : Boolean_Access := new Boolean_Array (First .. Last);
      --  Retained characters (not removed by X9), as a list of indices.
      Kept     : Natural_Access := new Natural_Array (1 .. Codes'Length);
      Count    : Natural := 0;
      --  The position of a character in Kept, or 0.
      Place    : Natural_Access := new Natural_Array (First .. Last);
      --  The explicit levels (X1-X8), before the implicit rules change them.
      Explicit : Natural_Access := new Natural_Array (First .. Last);

      --  P2 and P3 from From up to To: the first strong type, skipping
      --  isolates; 1 for R or AL, 0 for L or none.
      function First_Strong (From, To : Natural) return Natural is
         I : Natural := From;
      begin
         while I <= To loop
            case Original (I) is
               when L =>
                  return 0;
               when R | AL =>
                  return 1;
               when LRI | RLI | FSI =>
                  if Match (I) = 0 then
                     return 0;
                  end if;
                  I := Match (I);
               when others =>
                  null;
            end case;
            I := I + 1;
         end loop;
         return 0;
      end First_Strong;

      procedure Release is
      begin
         Free (Original);
         Free (Types);
         Free (Match);
         Free (Matched);
         Free (Kept);
         Free (Place);
         Free (Explicit);
      end Release;
   begin
      for I in Codes'Range loop
         Original (I) := Bidi_Class_Of (Codes (I));
         Types (I) := Original (I);
         Match (I) := 0;
         Matched (I) := False;
         Place (I) := 0;
         Levels (I) := Paragraph;
      end loop;

      --  BD9: the matching PDIs.
      declare
         Stack : Natural_Access := new Natural_Array (1 .. Natural'Max (Codes'Length, 1));
         Top   : Natural := 0;
      begin
         for I in Codes'Range loop
            if Is_Isolate_Initiator (Original (I)) then
               Top := Top + 1;
               Stack (Top) := I;
            elsif Original (I) = PDI and then Top > 0 then
               Match (Stack (Top)) := I;
               Matched (I) := True;
               Top := Top - 1;
            elsif Original (I) = B then
               Top := 0;
            end if;
         end loop;
         Free (Stack);
      end;

      --  X1-X8: explicit levels and directions.
      declare
         type Entry_Type is record
            Level    : Natural;
            Override : Bidi_Class;  --  ON for none
            Isolate  : Boolean;
         end record;
         Stack : array (1 .. Max_Depth + 2) of Entry_Type;
         Top   : Positive := 1;
         Overflow_Isolates   : Natural := 0;
         Overflow_Embeddings : Natural := 0;
         Valid_Isolates      : Natural := 0;

         function Next_Odd (Level : Natural) return Natural is (if Level mod 2 = 0 then Level + 1 else Level + 2);
         function Next_Even (Level : Natural) return Natural is (if Level mod 2 = 0 then Level + 2 else Level + 1);

         procedure Apply_Override (I : Positive) is
         begin
            if Stack (Top).Override /= ON then
               Types (I) := Stack (Top).Override;
            end if;
         end Apply_Override;
      begin
         Stack (1) := (Paragraph, ON, False);
         for I in Codes'Range loop
            case Original (I) is
               when RLE | LRE | RLO | LRO =>
                  declare
                     Is_RTL : constant Boolean := Original (I) in RLE | RLO;
                     Level  : constant Natural :=
                       (if Is_RTL then Next_Odd (Stack (Top).Level) else Next_Even (Stack (Top).Level));
                  begin
                     Levels (I) := Stack (Top).Level;
                     if Level <= Max_Depth and then Overflow_Isolates = 0 and then Overflow_Embeddings = 0 then
                        Top := Top + 1;
                        Stack (Top) :=
                          (Level, (case Original (I) is when RLO => R, when LRO => L, when others => ON), False);
                     elsif Overflow_Isolates = 0 then
                        Overflow_Embeddings := Overflow_Embeddings + 1;
                     end if;
                  end;
               when RLI | LRI | FSI =>
                  Levels (I) := Stack (Top).Level;
                  Apply_Override (I);
                  declare
                     Is_RTL : constant Boolean :=
                       Original (I) = RLI
                       or else (Original (I) = FSI
                                and then First_Strong (I + 1, (if Match (I) = 0 then Last else Match (I) - 1)) = 1);
                     Level  : constant Natural :=
                       (if Is_RTL then Next_Odd (Stack (Top).Level) else Next_Even (Stack (Top).Level));
                  begin
                     if Level <= Max_Depth and then Overflow_Isolates = 0 and then Overflow_Embeddings = 0 then
                        Valid_Isolates := Valid_Isolates + 1;
                        Top := Top + 1;
                        Stack (Top) := (Level, ON, True);
                     else
                        Overflow_Isolates := Overflow_Isolates + 1;
                     end if;
                  end;
               when PDI =>
                  if Overflow_Isolates > 0 then
                     Overflow_Isolates := Overflow_Isolates - 1;
                  elsif Valid_Isolates > 0 then
                     Overflow_Embeddings := 0;
                     while not Stack (Top).Isolate and then Top > 1 loop
                        Top := Top - 1;
                     end loop;
                     if Top > 1 then
                        Top := Top - 1;
                     end if;
                     Valid_Isolates := Valid_Isolates - 1;
                  end if;
                  Levels (I) := Stack (Top).Level;
                  Apply_Override (I);
               when PDF =>
                  Levels (I) := Stack (Top).Level;
                  if Overflow_Isolates > 0 then
                     null;
                  elsif Overflow_Embeddings > 0 then
                     Overflow_Embeddings := Overflow_Embeddings - 1;
                  elsif not Stack (Top).Isolate and then Top >= 2 then
                     Top := Top - 1;
                  end if;
               when B =>
                  Levels (I) := Paragraph;
                  Top := 1;
                  Overflow_Isolates := 0;
                  Overflow_Embeddings := 0;
                  Valid_Isolates := 0;
               when BN =>
                  Levels (I) := Stack (Top).Level;
               when others =>
                  Levels (I) := Stack (Top).Level;
                  Apply_Override (I);
            end case;
         end loop;
      end;

      --  X9: what is left.
      for I in Codes'Range loop
         Explicit (I) := Levels (I);
         if not Is_Removed_By_X9 (Original (I)) then
            Count := Count + 1;
            Kept (Count) := I;
            Place (I) := Count;
         end if;
      end loop;

      --  X10: the isolating run sequences, each resolved in turn.
      declare
         --  The level runs, as ranges of Kept.
         Run_Start : Natural_Access := new Natural_Array (1 .. Natural'Max (Count, 1));
         Run_End   : Natural_Access := new Natural_Array (1 .. Natural'Max (Count, 1));
         Run_Of    : Natural_Access := new Natural_Array (1 .. Natural'Max (Count, 1));
         Runs      : Natural := 0;
         Done      : Boolean_Access := new Boolean_Array (1 .. Natural'Max (Count, 1));
         Sequence  : Natural_Access := new Natural_Array (1 .. Natural'Max (Count, 1));
         Seq_Length : Natural;

         procedure Release_Runs is
         begin
            Free (Run_Start);
            Free (Run_End);
            Free (Run_Of);
            Free (Done);
            Free (Sequence);
         end Release_Runs;

         --  Resolve one isolating run sequence (Sequence (1 .. Seq_Length),
         --  indices of characters).
         procedure Resolve_Sequence is
            Level : constant Natural := Levels (Sequence (1));
            SOS, EOS : Bidi_Class;
            Embedding : constant Bidi_Class := (if Level mod 2 = 0 then L else R);

            function T (K : Positive) return Bidi_Class is (Types (Sequence (K)));
            procedure Set (K : Positive; C : Bidi_Class) is
            begin
               Types (Sequence (K)) := C;
            end Set;
         begin
            --  sos and eos: against the levels of the characters before and after.
            declare
               First_I : constant Positive := Sequence (1);
               Last_I  : constant Positive := Sequence (Seq_Length);
               Before  : Natural := Paragraph;
               After   : Natural := Paragraph;
            begin
               if Place (First_I) > 1 then
                  Before := Explicit (Kept (Place (First_I) - 1));
               end if;
               if not Is_Isolate_Initiator (Original (Last_I)) and then Place (Last_I) < Count then
                  After := Explicit (Kept (Place (Last_I) + 1));
               end if;
               SOS := (if Natural'Max (Before, Level) mod 2 = 0 then L else R);
               EOS := (if Natural'Max (After, Level) mod 2 = 0 then L else R);
            end;

            --  W1
            for K in 1 .. Seq_Length loop
               if T (K) = NSM then
                  if K = 1 then
                     Set (K, SOS);
                  elsif T (K - 1) in LRI | RLI | FSI | PDI then
                     Set (K, ON);
                  else
                     Set (K, T (K - 1));
                  end if;
               end if;
            end loop;
            --  W2, W3
            declare
               Strong : Bidi_Class := SOS;
            begin
               for K in 1 .. Seq_Length loop
                  case T (K) is
                     when L | R | AL =>
                        Strong := T (K);
                     when EN =>
                        if Strong = AL then
                           Set (K, AN);
                        end if;
                     when others =>
                        null;
                  end case;
               end loop;
               for K in 1 .. Seq_Length loop
                  if T (K) = AL then
                     Set (K, R);
                  end if;
               end loop;
            end;
            --  W4
            for K in 2 .. Seq_Length - 1 loop
               if T (K) = ES and then T (K - 1) = EN and then T (K + 1) = EN then
                  Set (K, EN);
               elsif T (K) = CS and then T (K - 1) = EN and then T (K + 1) = EN then
                  Set (K, EN);
               elsif T (K) = CS and then T (K - 1) = AN and then T (K + 1) = AN then
                  Set (K, AN);
               end if;
            end loop;
            --  W5
            declare
               K : Positive := 1;
            begin
               while K <= Seq_Length loop
                  if T (K) = ET then
                     declare
                        Stop : Positive := K;
                     begin
                        while Stop < Seq_Length and then T (Stop + 1) = ET loop
                           Stop := Stop + 1;
                        end loop;
                        if (K > 1 and then T (K - 1) = EN) or else (Stop < Seq_Length and then T (Stop + 1) = EN) then
                           for J in K .. Stop loop
                              Set (J, EN);
                           end loop;
                        end if;
                        K := Stop + 1;
                     end;
                  else
                     K := K + 1;
                  end if;
               end loop;
            end;
            --  W6
            for K in 1 .. Seq_Length loop
               if T (K) in ES | ET | CS then
                  Set (K, ON);
               end if;
            end loop;
            --  W7
            declare
               Strong : Bidi_Class := SOS;
            begin
               for K in 1 .. Seq_Length loop
                  if T (K) in L | R then
                     Strong := T (K);
                  elsif T (K) = EN and then Strong = L then
                     Set (K, L);
                  end if;
               end loop;
            end;

            --  N0: paired brackets.
            declare
               Max_Openers : constant := 63;
               type Pair is record
                  Open, Close : Positive;
               end record;
               type Pair_Array is array (Positive range <>) of Pair;
               Pairs  : Pair_Array (1 .. Max_Openers * 4);
               Found  : Natural := 0;
               Openers : array (1 .. Max_Openers) of Natural;
               Wanted  : array (1 .. Max_Openers) of Natural;
               Top     : Natural := 0;

               function Canonical (C : Natural) return Natural is
                 (case C is when 16#2329# => 16#3008#, when 16#232A# => 16#3009#, when others => C);

               function Strong_Of (K : Positive) return Bidi_Class is
                 (case T (K) is when L => L, when R | EN | AN => R, when others => ON);
            begin
               Scan :
               for K in 1 .. Seq_Length loop
                  if T (K) = ON then
                     declare
                        Kind  : Bracket_Kind;
                        Other : Natural;
                     begin
                        Bracket_Of (Codes (Sequence (K)), Kind, Other);
                        if Kind = Open then
                           exit Scan when Top = Max_Openers;
                           Top := Top + 1;
                           Openers (Top) := K;
                           Wanted (Top) := Canonical (Other);
                        elsif Kind = Close then
                           for J in reverse 1 .. Top loop
                              if Wanted (J) = Canonical (Codes (Sequence (K))) then
                                 if Found < Pairs'Last then
                                    Found := Found + 1;
                                    Pairs (Found) := (Openers (J), K);
                                 end if;
                                 Top := J - 1;
                                 exit;
                              end if;
                           end loop;
                        end if;
                     end;
                  end if;
               end loop Scan;
               --  By opening position.
               for I in 2 .. Found loop
                  declare
                     P : constant Pair := Pairs (I);
                     J : Natural := I - 1;
                  begin
                     while J >= 1 and then Pairs (J).Open > P.Open loop
                        Pairs (J + 1) := Pairs (J);
                        J := J - 1;
                     end loop;
                     Pairs (J + 1) := P;
                  end;
               end loop;
               for I in 1 .. Found loop
                  declare
                     P        : constant Pair := Pairs (I);
                     Same     : Boolean := False;
                     Opposite : Boolean := False;
                     Chosen   : Bidi_Class := ON;
                  begin
                     for K in P.Open + 1 .. P.Close - 1 loop
                        if Strong_Of (K) = Embedding then
                           Same := True;
                           exit;
                        elsif Strong_Of (K) /= ON then
                           Opposite := True;
                        end if;
                     end loop;
                     if Same then
                        Chosen := Embedding;
                     elsif Opposite then
                        declare
                           Context : Bidi_Class := SOS;
                        begin
                           for K in reverse 1 .. P.Open - 1 loop
                              if Strong_Of (K) /= ON then
                                 Context := Strong_Of (K);
                                 exit;
                              end if;
                           end loop;
                           Chosen := (if Context /= Embedding then Context else Embedding);
                        end;
                     end if;
                     if Chosen /= ON then
                        Set (P.Open, Chosen);
                        Set (P.Close, Chosen);
                        for Bracket of Natural_Array'[P.Open, P.Close] loop
                           for K in Bracket + 1 .. Seq_Length loop
                              exit when Original (Sequence (K)) /= NSM;
                              Set (K, Chosen);
                           end loop;
                        end loop;
                     end if;
                  end;
               end loop;
            end;

            --  N1, N2
            declare
               K : Positive := 1;
            begin
               while K <= Seq_Length loop
                  if Is_NI (T (K)) then
                     declare
                        Stop   : Positive := K;
                        Before : Bidi_Class;
                        After  : Bidi_Class;
                     begin
                        while Stop < Seq_Length and then Is_NI (T (Stop + 1)) loop
                           Stop := Stop + 1;
                        end loop;
                        Before := (if K = 1 then SOS
                                   else (case T (K - 1) is when L => L, when others => R));
                        After := (if Stop = Seq_Length then EOS
                                  else (case T (Stop + 1) is when L => L, when others => R));
                        for J in K .. Stop loop
                           Set (J, (if Before = After then Before else Embedding));
                        end loop;
                        K := Stop + 1;
                     end;
                  else
                     K := K + 1;
                  end if;
               end loop;
            end;

            --  I1, I2
            for K in 1 .. Seq_Length loop
               declare
                  I : constant Positive := Sequence (K);
               begin
                  if Levels (I) mod 2 = 0 then
                     if T (K) = R then
                        Levels (I) := Levels (I) + 1;
                     elsif T (K) in AN | EN then
                        Levels (I) := Levels (I) + 2;
                     end if;
                  elsif T (K) in L | EN | AN then
                     Levels (I) := Levels (I) + 1;
                  end if;
               end;
            end loop;
         end Resolve_Sequence;
      begin
         --  Level runs.
         for K in 1 .. Count loop
            if K = 1 or else Levels (Kept (K)) /= Levels (Kept (K - 1)) then
               Runs := Runs + 1;
               Run_Start (Runs) := K;
            end if;
            Run_End (Runs) := K;
            Run_Of (K) := Runs;
         end loop;
         for Run in 1 .. Runs loop
            Done (Run) := False;
         end loop;
         --  Sequences: a run not starting with a matched PDI starts one,
         --  continued through each isolate initiator's matching PDI.
         for Run in 1 .. Runs loop
            declare
               Start_I : constant Positive := Kept (Run_Start (Run));
            begin
               if not Done (Run) and then not (Original (Start_I) = PDI and then Matched (Start_I)) then
                  declare
                     Current : Natural := Run;
                  begin
                     Seq_Length := 0;
                     loop
                        Done (Current) := True;
                        for K in Run_Start (Current) .. Run_End (Current) loop
                           Seq_Length := Seq_Length + 1;
                           Sequence (Seq_Length) := Kept (K);
                        end loop;
                        declare
                           End_I : constant Positive := Kept (Run_End (Current));
                        begin
                           exit when not Is_Isolate_Initiator (Original (End_I)) or else Match (End_I) = 0
                             or else Place (Match (End_I)) = 0;
                           Current := Run_Of (Place (Match (End_I)));
                        end;
                     end loop;
                     Resolve_Sequence;
                  end;
               end if;
            end;
         end loop;
         --  Runs left over (a matched PDI whose initiator's run was not
         --  reached cannot happen, but stay safe).
         for Run in 1 .. Runs loop
            if not Done (Run) then
               Seq_Length := 0;
               for K in Run_Start (Run) .. Run_End (Run) loop
                  Seq_Length := Seq_Length + 1;
                  Sequence (Seq_Length) := Kept (K);
               end loop;
               Resolve_Sequence;
            end if;
         end loop;
         Release_Runs;
      exception
         when others =>
            Release_Runs;
            raise;
      end;

      --  L1: separators, and white space and isolate controls before them
      --  and at the end of the line, back to the paragraph level.
      declare
         Trailing : Boolean := True;
      begin
         for I in reverse Codes'Range loop
            case Original (I) is
               when S | B =>
                  Levels (I) := Paragraph;
                  Trailing := True;
               when WS | LRI | RLI | FSI | PDI =>
                  if Trailing then
                     Levels (I) := Paragraph;
                  end if;
               when LRE | RLE | LRO | RLO | PDF | BN =>
                  null;
               when others =>
                  Trailing := False;
            end case;
         end loop;
      end;
      for I in Codes'Range loop
         if Is_Removed_By_X9 (Original (I)) then
            Levels (I) := Removed;
         end if;
      end loop;
      Release;
   exception
      when Error : others =>
         Release;
         Imagelib.Failures.Reraise_Out_Of_Memory (Error);
         Levels := [others => Paragraph];
   end Resolve;

   procedure Reorder (Levels : Level_Array; Order : out Index_Array) is
      type Level_List is array (Positive range <>) of Natural;
      type Level_Access is access Level_List;
      procedure Free is new Ada.Unchecked_Deallocation (Level_List, Level_Access);
      Effective : Level_Access := new Level_List (Levels'Range);
      Highest   : Natural := 0;
      Lowest_Odd : Natural := Natural'Last;
      Previous  : Natural := 0;
   begin
      for I in Levels'Range loop
         Order (I) := I;
         Effective (I) := (if Levels (I) = Removed then Previous else Levels (I));
         Previous := Effective (I);
         Highest := Natural'Max (Highest, Effective (I));
         if Effective (I) mod 2 = 1 then
            Lowest_Odd := Natural'Min (Lowest_Odd, Effective (I));
         end if;
      end loop;
      if Lowest_Odd /= Natural'Last then
         for Level in reverse Lowest_Odd .. Highest loop
            declare
               I : Natural := Levels'First;
            begin
               while I <= Levels'Last loop
                  if Effective (Order (I)) >= Level then
                     declare
                        Stop : Natural := I;
                     begin
                        while Stop < Levels'Last and then Effective (Order (Stop + 1)) >= Level loop
                           Stop := Stop + 1;
                        end loop;
                        for K in 0 .. (Stop - I + 1) / 2 - 1 loop
                           declare
                              Swap : constant Positive := Order (I + K);
                           begin
                              Order (I + K) := Order (Stop - K);
                              Order (Stop - K) := Swap;
                           end;
                        end loop;
                        I := Stop + 1;
                     end;
                  else
                     I := I + 1;
                  end if;
               end loop;
            end;
         end loop;
      end if;
      Free (Effective);
   end Reorder;

end Imagelib.Codecs.SVG.Bidi;
