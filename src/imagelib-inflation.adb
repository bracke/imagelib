with Interfaces;
with Imagelib.Failures;

package body Imagelib.Inflation is

   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_16;
   use type Interfaces.Unsigned_32;
   use type Interfaces.Unsigned_64;
   use type Zlib.Header_Type;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   Chunk : constant := 65_536;

   ---------------------------------------------------------------------------
   --  A whole zlib stream inflated at once, in place
   ---------------------------------------------------------------------------

   --  A zlib stream held whole in memory is inflated straight into the
   --  caller's buffer: a 64-bit bit buffer, Huffman codes of up to ten bits
   --  found by one table lookup, matches copied as slices. It finishes only
   --  streams zlib's streaming decoder (Filter_Type) also takes whole;
   --  anything else -- a preset dictionary, a code or a distance that is
   --  wrong, bytes after the stream, a bad checksum -- it declines, and the
   --  streaming decoder then decides, so every stream is judged as before.
   --  What it does finish is the same bytes: Deflate's output is fixed by
   --  its input.

   --  What the in-place decoder made of a stream.
   type Verdict is
     (
      --  Inflated, its Adler-32 holding, nothing after it.
      Done,
      --  A valid stream so far that outgrew the buffer: refused, as the
      --  streaming decoder refuses it.
      Too_Large,
      --  Anything else: for the streaming decoder to decide.
      Declined);

   Fast_Bits : constant := 10;

   type Count_Array is array (0 .. 15) of Natural;
   type Symbol_Array is array (0 .. 319) of Natural;
   type Fast_Array is array (0 .. 2 ** Fast_Bits - 1) of Interfaces.Unsigned_16;

   --  A canonical Huffman code: how many codes of each length, its symbols
   --  in code order, and for each ten-bit window of input the length and
   --  symbol of the code it begins with (Length * 512 + Symbol), zero where
   --  that code is longer.
   type Code is record
      Count  : Count_Array := [others => 0];
      Symbol : Symbol_Array := [others => 0];
      Fast   : Fast_Array := [others => 0];
   end record;

   type Length_Array is array (Natural range <>) of Natural;

   Not_Mine : exception;  --  the stream is declined
   Overflow : exception;  --  the stream outgrew its buffer

   --  Build Item from code lengths; an over-subscribed set is declined (as
   --  zlib refuses it), an incomplete one allowed (as zlib allows it).
   procedure Build (Item : out Code; Lengths : Length_Array) is
      Offsets : array (1 .. 15) of Natural;
      Left    : Integer := 1;
      Next    : Natural := 0;
   begin
      Item.Count := [others => 0];
      Item.Fast := [others => 0];
      for L of Lengths loop
         Item.Count (L) := Item.Count (L) + 1;
      end loop;
      for Len in 1 .. 15 loop
         Left := Left * 2 - Item.Count (Len);
         if Left < 0 then
            raise Not_Mine;
         end if;
      end loop;
      Offsets (1) := 0;
      for Len in 1 .. 14 loop
         Offsets (Len + 1) := Offsets (Len) + Item.Count (Len);
      end loop;
      for S in Lengths'Range loop
         if Lengths (S) /= 0 then
            Item.Symbol (Offsets (Lengths (S))) := S - Lengths'First;
            Offsets (Lengths (S)) := Offsets (Lengths (S)) + 1;
         end if;
      end loop;
      --  The short codes in the table, by their bits as the stream holds
      --  them: Deflate packs a code's first bit lowest.
      declare
         Value : Natural := 0;
      begin
         for Len in 1 .. Fast_Bits loop
            for Index in 0 .. Item.Count (Len) - 1 loop
               declare
                  Reversed : Natural := 0;
                  Bits     : Natural := Value;
               begin
                  for Ignored in 1 .. Len loop
                     Reversed := Reversed * 2 + Bits mod 2;
                     Bits := Bits / 2;
                  end loop;
                  for Fill in 0 .. 2 ** (Fast_Bits - Len) - 1 loop
                     Item.Fast (Reversed + Fill * 2 ** Len) :=
                       Interfaces.Unsigned_16 (Len * 512 + Item.Symbol (Next + Index));
                  end loop;
               end;
               Value := Value + 1;
            end loop;
            Next := Next + Item.Count (Len);
            Value := Value * 2;
         end loop;
      end;
   end Build;

   Length_Base  : constant array (257 .. 285) of Natural :=
     [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
      35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258];
   Length_Extra : constant array (257 .. 285) of Natural :=
     [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0];
   Distance_Base  : constant array (0 .. 29) of Natural :=
     [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
      257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
      8193, 12289, 16385, 24577];
   Distance_Extra : constant array (0 .. 29) of Natural :=
     [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
      7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13];
   Length_Order : constant array (0 .. 18) of Natural :=
     [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15];

   --  The fixed codes, built as the package is elaborated (so two tasks
   --  inflating at once never meet them half made).
   Fixed_Literal  : Code;
   Fixed_Distance : Code;

   --  Inflate Input, a whole zlib stream, into Output (1 .. Last).
   procedure Inflate_Whole
     (Input   : Byte_Array;
      Output  : in out Byte_Array;
      Last    : out Offset;
      Outcome : out Verdict)
   is
      Pos      : Offset := Input'First;
      Buf      : Interfaces.Unsigned_64 := 0;
      Count    : Natural := 0;
      Out_Last : Offset := Output'First - 1;

      procedure Refill with Inline is
      begin
         while Count <= 56 and then Pos <= Input'Last loop
            Buf := Buf or Interfaces.Shift_Left (Interfaces.Unsigned_64 (Input (Pos)), Count);
            Pos := Pos + 1;
            Count := Count + 8;
         end loop;
      end Refill;

      function Bits (N : Natural) return Natural with Inline is
         Value : Natural;
      begin
         if N = 0 then
            return 0;
         end if;
         if Count < N then
            Refill;
            if Count < N then
               raise Not_Mine;
            end if;
         end if;
         Value := Natural (Buf and (Interfaces.Shift_Left (1, N) - 1));
         Buf := Interfaces.Shift_Right (Buf, N);
         Count := Count - N;
         return Value;
      end Bits;

      function Decode (Item : Code) return Natural with Inline is
         Entry_Of : Interfaces.Unsigned_16;
      begin
         if Count < 15 then
            Refill;
         end if;
         Entry_Of := Item.Fast (Natural (Buf and (2 ** Fast_Bits - 1)));
         if Entry_Of /= 0 then
            declare
               Len : constant Natural := Natural (Entry_Of / 512);
            begin
               if Len > Count then
                  raise Not_Mine;
               end if;
               Buf := Interfaces.Shift_Right (Buf, Len);
               Count := Count - Len;
               return Natural (Entry_Of mod 512);
            end;
         end if;
         --  Longer than the table: one bit at a time, as the code's
         --  canonical order gives it.
         declare
            Code_Value : Natural := 0;
            First      : Natural := 0;
            Index      : Natural := 0;
         begin
            for Len in 1 .. 15 loop
               exit when Len > Count;
               Code_Value := Code_Value + Natural (Interfaces.Shift_Right (Buf, Len - 1) and 1);
               if Code_Value < First + Item.Count (Len) then
                  Buf := Interfaces.Shift_Right (Buf, Len);
                  Count := Count - Len;
                  return Item.Symbol (Index + (Code_Value - First));
               end if;
               Index := Index + Item.Count (Len);
               First := (First + Item.Count (Len)) * 2;
               Code_Value := Code_Value * 2;
            end loop;
            raise Not_Mine;
         end;
      end Decode;

      procedure Inflate_Block (Literal, Distance : Code) is
      begin
         loop
            declare
               Symbol : constant Natural := Decode (Literal);
            begin
               if Symbol < 256 then
                  if Out_Last >= Output'Last then
                     raise Overflow;
                  end if;
                  Out_Last := Out_Last + 1;
                  Output (Out_Last) := Byte (Symbol);
               elsif Symbol = 256 then
                  return;
               elsif Symbol > 285 then
                  raise Not_Mine;
               else
                  declare
                     Len  : constant Offset := Offset (Length_Base (Symbol) + Bits (Length_Extra (Symbol)));
                     Dsym : constant Natural := Decode (Distance);
                  begin
                     if Dsym > 29 then
                        raise Not_Mine;
                     end if;
                     declare
                        Dist : constant Offset := Offset (Distance_Base (Dsym) + Bits (Distance_Extra (Dsym)));
                     begin
                        if Dist > Out_Last - Output'First + 1 then
                           raise Not_Mine;
                        elsif Len > Output'Last - Out_Last then
                           raise Overflow;
                        end if;
                        if Dist >= Len and then Len > 32 then
                           Output (Out_Last + 1 .. Out_Last + Len) :=
                             Output (Out_Last + 1 - Dist .. Out_Last + Len - Dist);
                        elsif Dist >= Len then
                           --  A short copy byte by byte: a slice would be a
                           --  library call for each. Bounds checked above.
                           declare
                              pragma Suppress (Index_Check);
                           begin
                              for K in Out_Last + 1 .. Out_Last + Len loop
                                 Output (K) := Output (K - Dist);
                              end loop;
                           end;
                        elsif Dist = 1 then
                           Output (Out_Last + 1 .. Out_Last + Len) := [others => Output (Out_Last)];
                        else
                           for K in Out_Last + 1 .. Out_Last + Len loop
                              Output (K) := Output (K - Dist);
                           end loop;
                        end if;
                        Out_Last := Out_Last + Len;
                     end;
                  end;
               end if;
            end;
         end loop;
      end Inflate_Block;

      procedure Dynamic_Block is
         HLIT        : constant Natural := Bits (5) + 257;
         HDIST       : constant Natural := Bits (5) + 1;
         HCLEN       : constant Natural := Bits (4) + 4;
         Lengths     : Length_Array (0 .. 18) := [others => 0];
         Lencode     : Code;
         All_Lengths : Length_Array (0 .. HLIT + HDIST - 1) := [others => 0];
         Index       : Natural := 0;
         Literal     : Code;
         Distance    : Code;
      begin
         if HLIT > 286 or else HDIST > 30 then
            raise Not_Mine;
         end if;
         for K in 0 .. HCLEN - 1 loop
            Lengths (Length_Order (K)) := Bits (3);
         end loop;
         Build (Lencode, Lengths);
         while Index < HLIT + HDIST loop
            declare
               Symbol : constant Natural := Decode (Lencode);
               Repeat : Natural;
               Value  : Natural := 0;
            begin
               if Symbol < 16 then
                  All_Lengths (Index) := Symbol;
                  Index := Index + 1;
               else
                  if Symbol = 16 then
                     if Index = 0 then
                        raise Not_Mine;
                     end if;
                     Value := All_Lengths (Index - 1);
                     Repeat := 3 + Bits (2);
                  elsif Symbol = 17 then
                     Repeat := 3 + Bits (3);
                  else
                     Repeat := 11 + Bits (7);
                  end if;
                  if Index + Repeat > HLIT + HDIST then
                     raise Not_Mine;
                  end if;
                  All_Lengths (Index .. Index + Repeat - 1) := [others => Value];
                  Index := Index + Repeat;
               end if;
            end;
         end loop;
         --  A block with no end-of-block code could never end.
         if All_Lengths (256) = 0 then
            raise Not_Mine;
         end if;
         Build (Literal, All_Lengths (0 .. HLIT - 1));
         Build (Distance, All_Lengths (HLIT .. HLIT + HDIST - 1));
         Inflate_Block (Literal, Distance);
      end Dynamic_Block;

      Final : Boolean := False;
   begin
      Last := Output'First - 1;
      Outcome := Declined;
      --  The zlib header: Deflate, a window zlib knows, the check holding,
      --  and no preset dictionary.
      if Input'Length < 6 then
         return;
      end if;
      declare
         CMF : constant Natural := Natural (Input (Input'First));
         FLG : constant Natural := Natural (Input (Input'First + 1));
      begin
         if CMF mod 16 /= 8 or else CMF / 16 > 7 or else (CMF * 256 + FLG) mod 31 /= 0
           or else (FLG / 32) mod 2 = 1
         then
            return;
         end if;
      end;
      Pos := Input'First + 2;

      while not Final loop
         Final := Bits (1) = 1;
         case Bits (2) is
            when 0 =>
               --  Stored: from the next byte, as many as it says.
               declare
                  Dropped : constant Natural := Bits (Count mod 8);
                  Len     : constant Natural := Bits (16);
                  Nlen    : constant Natural := Bits (16);
                  pragma Unreferenced (Dropped);
               begin
                  if Len + Nlen /= 16#FFFF# then
                     raise Not_Mine;
                  elsif Offset (Len) > Output'Last - Out_Last then
                     raise Overflow;
                  end if;
                  for Ignored in 1 .. Len loop
                     if Count >= 8 then
                        Out_Last := Out_Last + 1;
                        Output (Out_Last) := Byte (Buf and 16#FF#);
                        Buf := Interfaces.Shift_Right (Buf, 8);
                        Count := Count - 8;
                     elsif Pos <= Input'Last then
                        Out_Last := Out_Last + 1;
                        Output (Out_Last) := Input (Pos);
                        Pos := Pos + 1;
                     else
                        raise Not_Mine;
                     end if;
                  end loop;
               end;
            when 1 =>
               Inflate_Block (Fixed_Literal, Fixed_Distance);
            when 2 =>
               Dynamic_Block;
            when others =>
               raise Not_Mine;
         end case;
      end loop;

      --  The Adler-32 of what came out, from the next byte; and nothing
      --  after it.
      declare
         Dropped  : constant Natural := Bits (Count mod 8);
         --  Big-endian, one byte after another: each read a statement of
         --  its own, the order of operands being the compiler's.
         B1       : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Bits (8));
         B2       : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Bits (8));
         B3       : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Bits (8));
         B4       : constant Interfaces.Unsigned_32 := Interfaces.Unsigned_32 (Bits (8));
         Expected : constant Interfaces.Unsigned_32 :=
           Interfaces.Shift_Left (B1, 24) or Interfaces.Shift_Left (B2, 16) or Interfaces.Shift_Left (B3, 8) or B4;
         A        : Interfaces.Unsigned_32 := 1;
         B        : Interfaces.Unsigned_32 := 0;
         Next     : Offset := Output'First;
         pragma Unreferenced (Dropped);
      begin
         if Count /= 0 or else Pos <= Input'Last then
            return;
         end if;
         --  At most 5552 bytes between reductions: B cannot overflow.
         while Next <= Out_Last loop
            declare
               Stop : constant Offset := Offset'Min (Out_Last, Next + 5551);
            begin
               for K in Next .. Stop loop
                  A := A + Interfaces.Unsigned_32 (Output (K));
                  B := B + A;
               end loop;
               A := A mod 65_521;
               B := B mod 65_521;
               Next := Stop + 1;
            end;
         end loop;
         if (Interfaces.Shift_Left (B, 16) or A) /= Expected then
            return;
         end if;
      end;
      Last := Out_Last;
      Outcome := Done;
   exception
      when Overflow =>
         Outcome := Too_Large;
      when Not_Mine | Constraint_Error =>
         Outcome := Declined;
   end Inflate_Whole;

   ---------------------------------------------------------------------------
   --  The streaming decoder
   ---------------------------------------------------------------------------

   --  Inflate Compressed with zlib's streaming decoder, handing each piece
   --  it gives to Keep (which says False to stop: too much).
   procedure Stream
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Keep       : not null access function (Piece : Byte_Array) return Boolean;
      Ok         : out Boolean)
   is
      Filter   : Zlib.Filter_Type;
      Position : Offset := Compressed'First;
      Output   : Byte_Array (1 .. Chunk);

      procedure Close_Filter is
      begin
         if Zlib.Is_Open (Filter) then
            Zlib.Close (Filter, Ignore_Error => True);
         end if;
      exception
         --  Closing after a failure: the failure is what is reported.
         when others =>
            null;
      end Close_Filter;

      procedure Fail is
      begin
         Close_Filter;
         Ok := False;
      end Fail;
   begin
      Ok := False;
      Zlib.Inflate_Init (Filter, Header => Header);
      while Position <= Compressed'Last loop
         declare
            In_Last  : Offset;
            Out_Last : Offset;
            Before   : constant Offset := Position;
         begin
            Zlib.Translate (Filter, Compressed (Position .. Compressed'Last), In_Last, Output, Out_Last);
            if not Keep (Output (Output'First .. Out_Last)) then
               Fail;
               return;
            end if;
            if In_Last >= Before then
               Position := In_Last + 1;
            end if;
            if Zlib.Stream_End (Filter) then
               if Position <= Compressed'Last then
                  Fail;  --  bytes after the stream's end
                  return;
               end if;
               exit;
            end if;
            if In_Last < Before and then Out_Last < Output'First then
               Fail;  --  no progress: a stream that cannot go on
               return;
            end if;
         end;
      end loop;

      while not Zlib.Stream_End (Filter) loop
         declare
            Empty    : constant Byte_Array (1 .. 0) := [];
            In_Last  : Offset;
            Out_Last : Offset;
         begin
            Zlib.Translate (Filter, Empty, In_Last, Output, Out_Last, Zlib.Finish);
            if not Keep (Output (Output'First .. Out_Last))
              or else (Out_Last < Output'First and then not Zlib.Stream_End (Filter))
            then
               Fail;  --  truncated
               return;
            end if;
         end;
      end loop;
      Zlib.Close (Filter);
      Ok := True;
   exception
      --  zlib raises on corrupt data: that is a failed inflate. Running out
      --  of memory is not, and goes on to the decode's handler.
      when Error : others =>
         Fail;
         Imagelib.Failures.Reraise_Out_Of_Memory (Error);
   end Stream;

   ---------------------------------------------------------------------------
   --  Inflate
   ---------------------------------------------------------------------------

   procedure Inflate
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Output     : out Byte_Array;
      Last       : out Ada.Streams.Stream_Element_Offset;
      Ok         : out Boolean)
   is
      Kept : Offset := Output'First - 1;

      function Keep (Piece : Byte_Array) return Boolean is
      begin
         if Piece'Length > Output'Last - Kept then
            return False;
         end if;
         Output (Kept + 1 .. Kept + Piece'Length) := Piece;
         Kept := Kept + Piece'Length;
         return True;
      end Keep;
   begin
      Last := Output'First - 1;
      Ok := False;
      if Header = Zlib.Zlib_Header then
         declare
            Outcome : Verdict;
         begin
            Inflate_Whole (Compressed, Output, Last, Outcome);
            case Outcome is
               when Done =>
                  Ok := True;
                  return;
               when Too_Large =>
                  Last := Output'First - 1;
                  return;
               when Declined =>
                  null;
            end case;
         end;
      end if;
      Stream (Compressed, Header, Keep'Access, Ok);
      Last := (if Ok then Kept else Output'First - 1);
   end Inflate;

   procedure Inflate
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Max_Output : Natural;
      Result     : out Imagelib.Buffers.Byte_Array_Access;
      Ok         : out Boolean)
   is
      Store : Imagelib.Buffers.Byte_Array_Access := new Byte_Array (1 .. Offset (Natural'Min (Max_Output, Chunk)));
      Kept  : Offset := 0;

      --  Keep Piece, the store growing (doubling, up to Max_Output) to hold
      --  it; False when that passes Max_Output.
      function Keep (Piece : Byte_Array) return Boolean is
      begin
         if Piece'Length > Offset (Max_Output) - Kept then
            return False;
         end if;
         if Piece'Length > Store'Last - Kept then
            declare
               Grown : constant Imagelib.Buffers.Byte_Array_Access :=
                 new Byte_Array
                   (1 .. Offset'Min (Offset (Max_Output), Offset'Max (2 * Store'Length, Kept + Piece'Length)));
            begin
               Grown (1 .. Kept) := Store (1 .. Kept);
               Imagelib.Buffers.Free (Store);
               Store := Grown;
            end;
         end if;
         Store (Kept + 1 .. Kept + Piece'Length) := Piece;
         Kept := Kept + Piece'Length;
         return True;
      end Keep;
   begin
      Result := null;
      Stream (Compressed, Header, Keep'Access, Ok);
      if Ok then
         Result := new Byte_Array'(Store (1 .. Kept));
      end if;
      Imagelib.Buffers.Free (Store);
   exception
      --  No result; out of memory goes on to the decode's handler.
      when Error : others =>
         Imagelib.Buffers.Free (Store);
         Imagelib.Buffers.Free (Result);
         Ok := False;
         Imagelib.Failures.Reraise_Out_Of_Memory (Error);
   end Inflate;

begin
   declare
      Lengths : Length_Array (0 .. 287);
   begin
      Lengths (0 .. 143) := [others => 8];
      Lengths (144 .. 255) := [others => 9];
      Lengths (256 .. 279) := [others => 7];
      Lengths (280 .. 287) := [others => 8];
      Build (Fixed_Literal, Lengths);
      Build (Fixed_Distance, Length_Array'(0 .. 29 => 5));
   end;
end Imagelib.Inflation;
