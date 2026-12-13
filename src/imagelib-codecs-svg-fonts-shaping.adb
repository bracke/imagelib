with Ada.Containers.Vectors;
with Ada.Unchecked_Deallocation;

with Imagelib.Codecs.SVG.Unicode;
with Imagelib.Failures;

package body Imagelib.Codecs.SVG.Fonts.Shaping is

   package U renames Imagelib.Codecs.SVG.Unicode;

   use type U.Script;
   use type U.Joining_Type;

   procedure Deallocate is new Ada.Unchecked_Deallocation (Shaped_Array, Shaped_Access);

   procedure Free (Glyphs : in out Shaped_Access) is
   begin
      Deallocate (Glyphs);
   end Free;

   --  Joining form masks: a lookup of the isol, fina, medi or init feature
   --  applies to the glyphs of its form only.
   Isol : constant := 1;
   Fina : constant := 2;
   Medi : constant := 4;
   Init : constant := 8;

   Base_Class     : constant := 1;
   Ligature_Class : constant := 2;
   Mark_Class     : constant := 3;

   --  How deep contextual lookups nest; the most lookups a stage holds.
   Max_Nesting : constant := 8;
   Max_Stage   : constant := 512;

   --  A glyph in the buffer.
   type Slot is record
      Glyph     : Natural := 0;
      Code      : Natural := 0;
      Cluster   : Positive := 1;
      Mask      : Natural := 0;
      Class     : Natural := Base_Class;
      Attach_Class : Natural := 0;
      Lig_Id    : Natural := 0;
      Lig_Comp  : Natural := 0;
      Lig_Count : Natural := 0;
      Advance   : Integer := 0;
      X_Place   : Integer := 0;
      Y_Place   : Integer := 0;
      Attach    : Natural := 0;
      Attach_DX : Integer := 0;
      Attach_DY : Integer := 0;
   end record;

   package Slot_Vectors is new Ada.Containers.Vectors (Positive, Slot);

   type Tag is new String (1 .. 4);
   type Tag_List is array (Positive range <>) of Tag;

   --  The OpenType script tags of a script, the newer first.
   function Script_Tags (S : U.Script) return String is
     (case S is
         when U.Latin => "latn", when U.Greek => "grek", when U.Cyrillic => "cyrl", when U.Armenian => "armn",
         when U.Hebrew => "hebr", when U.Arabic => "arab", when U.Syriac => "syrc", when U.Thaana => "thaa",
         when U.Nko => "nko ", when U.Devanagari => "dev2deva", when U.Bengali => "bng2beng",
         when U.Gurmukhi => "gur2guru", when U.Gujarati => "gjr2gujr", when U.Oriya => "ory2orya",
         when U.Tamil => "tml2taml", when U.Telugu => "tel2telu", when U.Kannada => "knd2knda",
         when U.Malayalam => "mlm2mlym", when U.Sinhala => "sinh", when U.Thai => "thai", when U.Lao => "lao ",
         when U.Tibetan => "tibt", when U.Myanmar => "mym2mymr", when U.Georgian => "geor", when U.Hangul => "hang",
         when U.Ethiopic => "ethi", when U.Khmer => "khmr", when U.Mongolian => "mong",
         when U.Hiragana | U.Katakana => "kana", when U.Bopomofo => "bopo", when U.Han => "hani",
         when others => "");

   function Shape
     (F : Face; Codes : Code_Array; Right_To_Left : Boolean; Ligatures : Boolean; Budget : in out Natural)
      return Shaped_Access
   is
      B       : Slot_Vectors.Vector;
      Script  : U.Script := U.Common;
      Joining : Boolean;
      GDEF    : constant Natural := Table (F, "GDEF");
      Glyph_Classes : Natural := 0;
      Attach_Classes : Natural := 0;
      Mark_Sets : Natural := 0;
      Max_Length : constant Natural := 4 * Codes'Length + 64;
      Next_Lig : Natural := 0;

      function Spend return Boolean is
      begin
         if Budget = 0 then
            return False;
         end if;
         Budget := Budget - 1;
         return True;
      end Spend;

      function Has_Glyph (Code : Natural) return Boolean is (Glyph_Of (F, Code) > 0);

      function Class_Of_Glyph (Glyph, Code : Natural) return Natural is
      begin
         if Glyph_Classes > 0 then
            declare
               C : constant Natural := Class_Of (F, Glyph_Classes, Glyph);
            begin
               if C in 1 .. 3 then
                  return C;
               elsif C = 4 then
                  return Base_Class;
               end if;
               return (if U.Is_Mark (Code) then Mark_Class else Base_Class);
            end;
         end if;
         return (if Code > 0 and then U.Is_Mark (Code) then Mark_Class else Base_Class);
      end Class_Of_Glyph;

      procedure Set_Glyph (S : in out Slot; Glyph : Natural; Produced_Ligature : Boolean := False) is
      begin
         S.Glyph := Glyph;
         S.Class := Class_Of_Glyph (Glyph, S.Code);
         if Produced_Ligature and then Glyph_Classes = 0 then
            S.Class := Ligature_Class;
         end if;
         S.Attach_Class := (if Attach_Classes > 0 then Class_Of (F, Attach_Classes, Glyph) else 0);
      end Set_Glyph;

      -----------------------------------------------------------------------
      --  Characters
      -----------------------------------------------------------------------

      procedure Prepare is
         type Char is record
            Code    : Natural;
            Cluster : Positive;
         end record;
         package Char_Vectors is new Ada.Containers.Vectors (Positive, Char);
         Chars : Char_Vectors.Vector;

         procedure Add_Decomposed (Code : Natural; Cluster : Positive; Depth : Natural) is
            First, Second : Natural;
         begin
            if Depth < 4 and then not Has_Glyph (Code) then
               U.Decompose (Code, First, Second);
               if First > 0 then
                  Add_Decomposed (First, Cluster, Depth + 1);
                  Chars.Append (Char'(Second, Cluster));
                  return;
               end if;
            end if;
            Chars.Append (Char'(Code, Cluster));
         end Add_Decomposed;
      begin
         for I in Codes'Range loop
            Add_Decomposed (Codes (I), I, 0);
            if Script in U.Common | U.Inherited | U.Unknown then
               declare
                  S : constant U.Script := U.Script_Of (Codes (I));
               begin
                  if S not in U.Common | U.Inherited | U.Unknown then
                     Script := S;
                  end if;
               end;
            end if;
         end loop;
         --  Marks in canonical order (a stable insertion sort per run of marks).
         for I in 2 .. Chars.Last_Index loop
            declare
               Item : constant Char := Chars (I);
               CCC  : constant Natural := U.Combining_Class (Item.Code);
               J    : Natural := I - 1;
            begin
               if CCC > 0 then
                  while J >= 1 and then U.Combining_Class (Chars (J).Code) > CCC loop
                     Chars.Replace_Element (J + 1, Chars (J));
                     J := J - 1;
                  end loop;
                  Chars.Replace_Element (J + 1, Item);
               end if;
            end;
         end loop;
         --  Compose a starter with the marks after it, where the face has
         --  the composition.
         declare
            I : Positive := 1;
         begin
            while I <= Chars.Last_Index loop
               if U.Combining_Class (Chars (I).Code) = 0 then
                  declare
                     Starter : constant Positive := I;
                     Last_CCC : Integer := -1;
                     J : Positive := I + 1;
                  begin
                     while J <= Chars.Last_Index loop
                        declare
                           CCC : constant Natural := U.Combining_Class (Chars (J).Code);
                           Composed : constant Natural :=
                             (if Last_CCC < 0 or else (CCC > 0 and then Last_CCC < CCC)
                              then U.Compose (Chars (Starter).Code, Chars (J).Code) else 0);
                        begin
                           if Composed > 0 and then Has_Glyph (Composed) then
                              Chars.Replace_Element (Starter, Char'(Composed, Chars (Starter).Cluster));
                              Chars.Delete (J);
                           else
                              exit when CCC = 0;
                              Last_CCC := CCC;
                              J := J + 1;
                           end if;
                        end;
                     end loop;
                     I := J;
                  end;
               else
                  I := I + 1;
               end if;
            end loop;
         end;
         Joining := Script in U.Arabic | U.Syriac | U.Nko;
         for C of Chars loop
            declare
               S : Slot;
               Code : Natural := C.Code;
            begin
               if Right_To_Left and then U.Mirror_Of (Code) /= Code and then Has_Glyph (U.Mirror_Of (Code)) then
                  Code := U.Mirror_Of (Code);
               end if;
               S.Code := Code;
               S.Cluster := C.Cluster;
               Set_Glyph (S, Glyph_Of (F, Code));
               B.Append (S);
            end;
         end loop;
         --  Joining forms, ignorables included (a joiner joins).
         if Joining then
            for I in 1 .. B.Last_Index loop
               declare
                  T : constant U.Joining_Type := U.Joining_Of (B (I).Code);

                  function Neighbour (Step : Integer) return U.Joining_Type is
                     K : Integer := I + Step;
                  begin
                     while K in 1 .. B.Last_Index loop
                        if U.Joining_Of (B (K).Code) /= U.Transparent then
                           return U.Joining_Of (B (K).Code);
                        end if;
                        K := K + Step;
                     end loop;
                     return U.Non_Joining;
                  end Neighbour;

                  Joins_Previous : constant Boolean :=
                    T in U.Right_Joining | U.Dual_Joining
                    and then Neighbour (-1) in U.Dual_Joining | U.Left_Joining | U.Join_Causing;
                  Joins_Next : constant Boolean :=
                    T in U.Left_Joining | U.Dual_Joining
                    and then Neighbour (1) in U.Dual_Joining | U.Right_Joining | U.Join_Causing;
               begin
                  if T in U.Right_Joining | U.Dual_Joining | U.Left_Joining then
                     B.Reference (I).Mask :=
                       (if Joins_Previous and then Joins_Next then Medi
                        elsif Joins_Previous then Fina
                        elsif Joins_Next then Init
                        else Isol);
                  end if;
               end;
            end loop;
         end if;
         --  Default ignorables are drawn as nothing.
         for I in reverse 1 .. B.Last_Index loop
            if U.Is_Default_Ignorable (B (I).Code) then
               B.Delete (I);
            end if;
         end loop;
      end Prepare;

      -----------------------------------------------------------------------
      --  Layout tables
      -----------------------------------------------------------------------

      --  The language system of a layout table for the script: its default
      --  one, of the script's tag, else DFLT, dflt or latn.
      procedure Find_Lang_Sys (T : Natural; Lang_Sys : out Natural; Found_Script : out Boolean) is
         Scripts : constant Natural := T + U16 (F, T + 4);
         Count   : constant Natural := Natural'Min (U16 (F, Scripts), 512);
         Tags    : constant String := Script_Tags (Script);

         function Find (Want : String) return Natural is
         begin
            for I in 0 .. Count - 1 loop
               declare
                  R : constant Natural := Scripts + 2 + 6 * I;
               begin
                  if U8 (F, R) = Character'Pos (Want (Want'First))
                    and then U8 (F, R + 1) = Character'Pos (Want (Want'First + 1))
                    and then U8 (F, R + 2) = Character'Pos (Want (Want'First + 2))
                    and then U8 (F, R + 3) = Character'Pos (Want (Want'First + 3))
                  then
                     declare
                        S : constant Natural := Scripts + U16 (F, R + 4);
                     begin
                        return (if U16 (F, S) = 0 then 0 else S + U16 (F, S));
                     end;
                  end if;
               end;
            end loop;
            return 0;
         end Find;
      begin
         Lang_Sys := 0;
         Found_Script := False;
         if T = 0 then
            return;
         end if;
         for K in 0 .. Tags'Length / 4 - 1 loop
            Lang_Sys := Find (Tags (Tags'First + 4 * K .. Tags'First + 4 * K + 3));
            if Lang_Sys > 0 then
               Found_Script := True;
               return;
            end if;
         end loop;
         for Fallback of Tag_List'["DFLT", "dflt", "latn"] loop
            Lang_Sys := Find (String (Fallback));
            exit when Lang_Sys > 0;
         end loop;
      end Find_Lang_Sys;

      type Stage_Item is record
         Lookup : Natural;
         Mask   : Natural;
      end record;
      type Stage_Items is array (1 .. Max_Stage) of Stage_Item;
      type Stage is record
         Items : Stage_Items;
         Count : Natural := 0;
      end record;

      --  The lookups of the features named (four characters each) in a
      --  table's language system, by lookup index.
      procedure Collect (T, Lang_Sys : Natural; Features : String; Mask : Natural; Into : in out Stage) is
         Feature_List : constant Natural := T + U16 (F, T + 6);
         Required     : constant Natural := U16 (F, Lang_Sys + 2);
         Count        : constant Natural := Natural'Min (U16 (F, Lang_Sys + 4), 1_024);

         procedure Take (Index : Natural; Any_Tag : Boolean) is
            R : constant Natural := Feature_List + 2 + 6 * Index;
            Name : String (1 .. 4);
            Wanted : Boolean := Any_Tag;
         begin
            if Index >= U16 (F, Feature_List) then
               return;
            end if;
            for K in 0 .. 3 loop
               Name (K + 1) := Character'Val (U8 (F, R + K));
            end loop;
            for K in 0 .. Features'Length / 4 - 1 loop
               if Features (Features'First + 4 * K .. Features'First + 4 * K + 3) = Name then
                  Wanted := True;
               end if;
            end loop;
            if not Wanted then
               return;
            end if;
            declare
               Feature : constant Natural := Feature_List + U16 (F, R + 4);
               Lookups : constant Natural := Natural'Min (U16 (F, Feature + 2), 1_024);
            begin
               for K in 0 .. Lookups - 1 loop
                  declare
                     L : constant Natural := U16 (F, Feature + 4 + 2 * K);
                     J : Natural := Into.Count;
                     Present : Boolean := False;
                  begin
                     for Item of Into.Items (1 .. Into.Count) loop
                        Present := Present or else (Item.Lookup = L and then Item.Mask = Mask);
                     end loop;
                     if not Present and then Into.Count < Max_Stage then
                        while J >= 1 and then Into.Items (J).Lookup > L loop
                           Into.Items (J + 1) := Into.Items (J);
                           J := J - 1;
                        end loop;
                        Into.Items (J + 1) := (L, Mask);
                        Into.Count := Into.Count + 1;
                     end if;
                  end;
               end loop;
            end;
         end Take;
      begin
         if Lang_Sys = 0 then
            return;
         end if;
         if Required /= 16#FFFF# and then Mask = 0 then
            Take (Required, True);
         end if;
         for I in 0 .. Count - 1 loop
            Take (U16 (F, Lang_Sys + 6 + 2 * I), False);
         end loop;
      end Collect;

      --  Whether a glyph is in a GDEF mark glyph set.
      function In_Mark_Set (Set_Index, Glyph : Natural) return Boolean is
      begin
         if Mark_Sets = 0 or else Set_Index >= U16 (F, Mark_Sets + 2) then
            return False;
         end if;
         return Coverage_Index (F, Mark_Sets + U32 (F, Mark_Sets + 4 + 4 * Set_Index), Glyph) >= 0;
      end In_Mark_Set;

      --  Whether a lookup's flags skip a glyph.
      function Skipped (S : Slot; Flags, Set_Index : Natural) return Boolean is
      begin
         case S.Class is
            when Base_Class =>
               return (Flags / 2) mod 2 = 1;
            when Ligature_Class =>
               return (Flags / 4) mod 2 = 1;
            when Mark_Class =>
               if (Flags / 8) mod 2 = 1 then
                  return True;
               elsif (Flags / 16) mod 2 = 1 then
                  return not In_Mark_Set (Set_Index, S.Glyph);
               elsif Flags / 256 > 0 then
                  return S.Attach_Class /= Flags / 256;
               end if;
               return False;
            when others =>
               return False;
         end case;
      end Skipped;

      Is_GPOS : Boolean := False;
      Layout  : Natural := 0;

      --  A lookup's offset, type (extension resolved per subtable later),
      --  flags and mark filtering set.
      procedure Lookup_Info (L : Natural; At_Offset, Kind, Flags, Set_Index : out Natural) is
         List : constant Natural := Layout + U16 (F, Layout + 8);
      begin
         At_Offset := 0;
         Kind := 0;
         Flags := 0;
         Set_Index := 0;
         if L >= U16 (F, List) then
            return;
         end if;
         At_Offset := List + U16 (F, List + 2 + 2 * L);
         Kind := U16 (F, At_Offset);
         Flags := U16 (F, At_Offset + 2);
         if (Flags / 16) mod 2 = 1 then
            Set_Index := U16 (F, At_Offset + 6 + 2 * U16 (F, At_Offset + 4));
         end if;
      end Lookup_Info;

      function Next (I, Flags, Set_Index : Natural) return Natural is
         K : Natural := I + 1;
      begin
         while K <= B.Last_Index loop
            if not Skipped (B (K), Flags, Set_Index) then
               return K;
            end if;
            K := K + 1;
         end loop;
         return 0;
      end Next;

      function Previous (I, Flags, Set_Index : Natural) return Natural is
         K : Integer := I - 1;
      begin
         while K >= 1 loop
            if not Skipped (B (K), Flags, Set_Index) then
               return K;
            end if;
            K := K - 1;
         end loop;
         return 0;
      end Previous;

      type Match_Kind is (By_Glyph, By_Class, By_Coverage);

      function Item_Matches (Kind : Match_Kind; Sub, Items, K, Class_Def, Glyph : Natural) return Boolean is
        (case Kind is
            when By_Glyph => U16 (F, Items + 2 * K) = Glyph,
            when By_Class => (if Class_Def = 0 then 0 else Class_Of (F, Class_Def, Glyph)) = U16 (F, Items + 2 * K),
            when By_Coverage => Coverage_Index (F, Sub + U16 (F, Items + 2 * K), Glyph) >= 0);

      Max_Input : constant := 64;
      type Position_Array is array (1 .. Max_Input) of Natural;

      function Apply_At (L, I, Depth : Natural; After : out Natural) return Boolean;

      --  Match a context's input (Count glyphs, the first at I; Items holds
      --  the rest, or all of them when First_Too) and its backtrack and
      --  lookahead, then apply its lookup records.
      function Context
        (I, Flags, Set_Index : Natural;
         Kind : Match_Kind; Sub : Natural;
         Back_Count, Back_Items, Back_Classes : Natural;
         Count, Items, Classes : Natural; First_Too : Boolean;
         Ahead_Count, Ahead_Items, Ahead_Classes : Natural;
         Record_Count, Records : Natural; Depth : Natural; After : out Natural) return Boolean
      is
         Positions : Position_Array := [others => 0];
         K : Natural := I;
      begin
         After := I + 1;
         if Count = 0 or else Count > Max_Input then
            return False;
         end if;
         if First_Too and then not Item_Matches (Kind, Sub, Items, 0, Classes, B (I).Glyph) then
            return False;
         end if;
         Positions (1) := I;
         for N in 2 .. Count loop
            K := Next (K, Flags, Set_Index);
            if K = 0
              or else not Item_Matches (Kind, Sub, Items, (if First_Too then N - 1 else N - 2), Classes, B (K).Glyph)
            then
               return False;
            end if;
            Positions (N) := K;
         end loop;
         declare
            P : Natural := I;
         begin
            for N in 0 .. Back_Count - 1 loop
               P := Previous (P, Flags, Set_Index);
               if P = 0 or else not Item_Matches (Kind, Sub, Back_Items, N, Back_Classes, B (P).Glyph) then
                  return False;
               end if;
            end loop;
         end;
         declare
            P : Natural := K;
         begin
            for N in 0 .. Ahead_Count - 1 loop
               P := Next (P, Flags, Set_Index);
               if P = 0 or else not Item_Matches (Kind, Sub, Ahead_Items, N, Ahead_Classes, B (P).Glyph) then
                  return False;
               end if;
            end loop;
         end;
         --  Matched: the records, each at its input position, the
         --  positions after it moved as the buffer grows or shrinks.
         declare
            Last : Integer := Positions (Count);
         begin
            for R in 0 .. Natural'Min (Record_Count, 64) - 1 loop
               declare
                  Seq    : constant Natural := U16 (F, Records + 4 * R);
                  Lookup : constant Natural := U16 (F, Records + 4 * R + 2);
                  Before : constant Natural := Natural (B.Length);
                  Unused : Natural;
               begin
                  if Seq < Count and then Positions (Seq + 1) in 1 .. B.Last_Index then
                     if Apply_At (Lookup, Positions (Seq + 1), Depth + 1, Unused) then
                        declare
                           Delta_N : constant Integer := Integer (B.Length) - Before;
                        begin
                           if Delta_N /= 0 then
                              for N in Seq + 2 .. Count loop
                                 Positions (N) := Natural'Max (1, Positions (N) + Delta_N);
                              end loop;
                              Last := Last + Delta_N;
                           end if;
                        end;
                     end if;
                  end if;
               end;
            end loop;
            After := Natural'Max (I + 1, Last + 1);
         end;
         return True;
      end Context;

      --  Contextual lookups (GSUB 5 and 6, GPOS 7 and 8) at I.
      function Contextual
        (Sub, Chained : Natural; I, Flags, Set_Index, Depth : Natural; After : out Natural) return Boolean
      is
         Format : constant Natural := U16 (F, Sub);
         G      : constant Natural := B (I).Glyph;
      begin
         After := I + 1;
         if Chained = 0 then
            case Format is
               when 1 | 2 =>
                  declare
                     Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
                     Classes : constant Natural := (if Format = 2 then Sub + U16 (F, Sub + 4) else 0);
                     Sets_At : constant Natural := (if Format = 2 then Sub + 8 else Sub + 6);
                     Sets    : constant Natural := U16 (F, Sets_At - 2);
                     Index   : constant Integer := (if Format = 2 then Class_Of (F, Classes, G) else Covered);
                  begin
                     if Covered < 0 or else Index >= Sets or else U16 (F, Sets_At + 2 * Index) = 0 then
                        return False;
                     end if;
                     declare
                        Set   : constant Natural := Sub + U16 (F, Sets_At + 2 * Index);
                        Rules : constant Natural := Natural'Min (U16 (F, Set), 1_024);
                     begin
                        for R in 0 .. Rules - 1 loop
                           declare
                              Rule  : constant Natural := Set + U16 (F, Set + 2 + 2 * R);
                              Count : constant Natural := U16 (F, Rule);
                              Recs  : constant Natural := U16 (F, Rule + 2);
                           begin
                              if Count >= 1 and then Context
                                (I, Flags, Set_Index, (if Format = 2 then By_Class else By_Glyph), Sub,
                                 0, 0, 0, Count, Rule + 4, Classes, False, 0, 0, 0,
                                 Recs, Rule + 4 + 2 * (Count - 1), Depth, After)
                              then
                                 return True;
                              end if;
                           end;
                        end loop;
                     end;
                     return False;
                  end;
               when 3 =>
                  declare
                     Count : constant Natural := U16 (F, Sub + 2);
                     Recs  : constant Natural := U16 (F, Sub + 4);
                  begin
                     return Context (I, Flags, Set_Index, By_Coverage, Sub, 0, 0, 0, Count, Sub + 6, 0, True,
                                     0, 0, 0, Recs, Sub + 6 + 2 * Count, Depth, After);
                  end;
               when others =>
                  return False;
            end case;
         end if;
         case Format is
            when 1 | 2 =>
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
                  Back_C  : constant Natural :=
                    (if Format = 2 and then U16 (F, Sub + 4) > 0 then Sub + U16 (F, Sub + 4) else 0);
                  Input_C : constant Natural :=
                    (if Format = 2 and then U16 (F, Sub + 6) > 0 then Sub + U16 (F, Sub + 6) else 0);
                  Ahead_C : constant Natural :=
                    (if Format = 2 and then U16 (F, Sub + 8) > 0 then Sub + U16 (F, Sub + 8) else 0);
                  Sets_At : constant Natural := (if Format = 2 then Sub + 12 else Sub + 6);
                  Sets    : constant Natural := U16 (F, Sets_At - 2);
                  Index   : constant Integer :=
                    (if Format = 2 then (if Input_C = 0 then 0 else Class_Of (F, Input_C, G)) else Covered);
                  Kind    : constant Match_Kind := (if Format = 2 then By_Class else By_Glyph);
               begin
                  if Covered < 0 or else Index >= Sets or else U16 (F, Sets_At + 2 * Index) = 0 then
                     return False;
                  end if;
                  declare
                     Set   : constant Natural := Sub + U16 (F, Sets_At + 2 * Index);
                     Rules : constant Natural := Natural'Min (U16 (F, Set), 1_024);
                  begin
                     for R in 0 .. Rules - 1 loop
                        declare
                           Rule   : constant Natural := Set + U16 (F, Set + 2 + 2 * R);
                           Backs  : constant Natural := U16 (F, Rule);
                           In_At  : constant Natural := Rule + 2 + 2 * Backs;
                           Count  : constant Natural := U16 (F, In_At);
                           Ah_At  : constant Natural := In_At + 2 + 2 * Natural'Max (Count, 1) - 2;
                           Aheads : constant Natural := U16 (F, Ah_At);
                           Rec_At : constant Natural := Ah_At + 2 + 2 * Aheads;
                        begin
                           if Count >= 1 and then Context
                             (I, Flags, Set_Index, Kind, Sub, Backs, Rule + 2, Back_C, Count, In_At + 2, Input_C,
                              False, Aheads, Ah_At + 2, Ahead_C, U16 (F, Rec_At), Rec_At + 2, Depth, After)
                           then
                              return True;
                           end if;
                        end;
                     end loop;
                  end;
                  return False;
               end;
            when 3 =>
               declare
                  Backs  : constant Natural := U16 (F, Sub + 2);
                  In_At  : constant Natural := Sub + 4 + 2 * Backs;
                  Count  : constant Natural := U16 (F, In_At);
                  Ah_At  : constant Natural := In_At + 2 + 2 * Count;
                  Aheads : constant Natural := U16 (F, Ah_At);
                  Rec_At : constant Natural := Ah_At + 2 + 2 * Aheads;
               begin
                  return Context (I, Flags, Set_Index, By_Coverage, Sub, Backs, Sub + 4, 0, Count, In_At + 2, 0,
                                  True, Aheads, Ah_At + 2, 0, U16 (F, Rec_At), Rec_At + 2, Depth, After);
               end;
            when others =>
               return False;
         end case;
      end Contextual;

      -----------------------------------------------------------------------
      --  GSUB
      -----------------------------------------------------------------------

      function Substitute (Kind, Sub, I, Flags, Set_Index, Depth : Natural; After : out Natural) return Boolean is
         G : constant Natural := B (I).Glyph;
      begin
         After := I + 1;
         case Kind is
            when 1 =>
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
               begin
                  if Covered < 0 then
                     return False;
                  elsif U16 (F, Sub) = 1 then
                     Set_Glyph (B.Reference (I), (G + U16 (F, Sub + 4)) mod 65_536);
                     return True;
                  elsif U16 (F, Sub) = 2 and then Covered < U16 (F, Sub + 4) then
                     Set_Glyph (B.Reference (I), U16 (F, Sub + 6 + 2 * Covered));
                     return True;
                  end if;
                  return False;
               end;
            when 2 | 3 =>
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
               begin
                  if Covered < 0 or else Covered >= U16 (F, Sub + 4) then
                     return False;
                  end if;
                  declare
                     Seq   : constant Natural := Sub + U16 (F, Sub + 6 + 2 * Covered);
                     Count : constant Natural := U16 (F, Seq);
                  begin
                     if Kind = 3 then
                        if Count = 0 then
                           return False;
                        end if;
                        Set_Glyph (B.Reference (I), U16 (F, Seq + 2));
                        return True;
                     elsif Count = 0 then
                        B.Delete (I);
                        After := I;
                        return True;
                     elsif Natural (B.Length) + Count - 1 > Max_Length then
                        return False;
                     end if;
                     declare
                        Original : constant Slot := B (I);
                     begin
                        for K in reverse 1 .. Count - 1 loop
                           declare
                              S : Slot := Original;
                           begin
                              Set_Glyph (S, U16 (F, Seq + 2 + 2 * K));
                              B.Insert (I + 1, S);
                           end;
                        end loop;
                        Set_Glyph (B.Reference (I), U16 (F, Seq + 2));
                        After := I + Count;
                     end;
                     return True;
                  end;
               end;
            when 4 =>
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
               begin
                  if Covered < 0 or else Covered >= U16 (F, Sub + 4) then
                     return False;
                  end if;
                  declare
                     Set   : constant Natural := Sub + U16 (F, Sub + 6 + 2 * Covered);
                     Count : constant Natural := Natural'Min (U16 (F, Set), 1_024);
                  begin
                     for L in 0 .. Count - 1 loop
                        declare
                           Lig        : constant Natural := Set + U16 (F, Set + 2 + 2 * L);
                           Components : constant Natural := U16 (F, Lig + 2);
                           Positions  : Position_Array := [others => 0];
                           K          : Natural := I;
                           Ok         : Boolean := Components in 1 .. Max_Input;
                        begin
                           if Ok then
                              Positions (1) := I;
                              for N in 2 .. Components loop
                                 K := Next (K, Flags, Set_Index);
                                 if K = 0 or else B (K).Glyph /= U16 (F, Lig + 4 + 2 * (N - 2)) then
                                    Ok := False;
                                    exit;
                                 end if;
                                 Positions (N) := K;
                              end loop;
                           end if;
                           if Ok then
                              Next_Lig := Next_Lig + 1;
                              --  Marks between the components belong to
                              --  the component before them.
                              for N in 1 .. Components - 1 loop
                                 for M in Positions (N) + 1 .. Positions (N + 1) - 1 loop
                                    B.Reference (M).Lig_Id := Next_Lig;
                                    B.Reference (M).Lig_Comp := N;
                                 end loop;
                              end loop;
                              declare
                                 M : Natural := Positions (Components) + 1;
                              begin
                                 while M <= B.Last_Index and then B (M).Class = Mark_Class loop
                                    B.Reference (M).Lig_Id := Next_Lig;
                                    B.Reference (M).Lig_Comp := Components;
                                    M := M + 1;
                                 end loop;
                              end;
                              for N in reverse 2 .. Components loop
                                 B.Delete (Positions (N));
                              end loop;
                              Set_Glyph (B.Reference (I), U16 (F, Lig), Produced_Ligature => Components > 1);
                              B.Reference (I).Lig_Id := Next_Lig;
                              B.Reference (I).Lig_Count := Components;
                              return True;
                           end if;
                        end;
                     end loop;
                  end;
                  return False;
               end;
            when 5 =>
               return Contextual (Sub, 0, I, Flags, Set_Index, Depth, After);
            when 6 =>
               return Contextual (Sub, 1, I, Flags, Set_Index, Depth, After);
            when others =>
               return False;
         end case;
      end Substitute;

      -----------------------------------------------------------------------
      --  GPOS
      -----------------------------------------------------------------------

      function Value_Size (Format : Natural) return Natural is
         Size : Natural := 0;
         Bits : Natural := Format mod 256;
      begin
         while Bits > 0 loop
            Size := Size + 2 * (Bits mod 2);
            Bits := Bits / 2;
         end loop;
         return Size;
      end Value_Size;

      procedure Apply_Value (S : in out Slot; Record_At, Format : Natural) is
         P : Natural := Record_At;
      begin
         if Format mod 2 = 1 then
            S.X_Place := S.X_Place + I16 (F, P);
            P := P + 2;
         end if;
         if (Format / 2) mod 2 = 1 then
            S.Y_Place := S.Y_Place + I16 (F, P);
            P := P + 2;
         end if;
         if (Format / 4) mod 2 = 1 then
            S.Advance := S.Advance + I16 (F, P);
         end if;
      end Apply_Value;

      procedure Anchor (At_Offset : Natural; X, Y : out Integer) is
      begin
         X := I16 (F, At_Offset + 2);
         Y := I16 (F, At_Offset + 4);
      end Anchor;

      --  Attach the mark at I to the glyph at Base, by the mark's class in
      --  Mark_Array and the base's anchor at Base_Anchor.
      function Attach (I, Base, Mark_Array, Mark_Index, Base_Anchor_Of : Natural) return Boolean is
         Mark_At    : constant Natural := Mark_Array + U16 (F, Mark_Array + 4 + 4 * Mark_Index);
         MX, MY, BX, BY : Integer;
      begin
         if Base_Anchor_Of = 0 then
            return False;
         end if;
         Anchor (Mark_At, MX, MY);
         Anchor (Base_Anchor_Of, BX, BY);
         B.Reference (I).Attach := Base;
         B.Reference (I).Attach_DX := BX - MX;
         B.Reference (I).Attach_DY := BY - MY;
         return True;
      end Attach;

      function Position (Kind, Sub, I, Flags, Set_Index, Depth : Natural; After : out Natural) return Boolean is
         G : constant Natural := B (I).Glyph;
      begin
         After := I + 1;
         case Kind is
            when 1 =>
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
                  Format  : constant Natural := U16 (F, Sub + 4);
               begin
                  if Covered < 0 then
                     return False;
                  elsif U16 (F, Sub) = 1 then
                     Apply_Value (B.Reference (I), Sub + 6, Format);
                     return True;
                  elsif U16 (F, Sub) = 2 and then Covered < U16 (F, Sub + 6) then
                     Apply_Value (B.Reference (I), Sub + 8 + Covered * Value_Size (Format), Format);
                     return True;
                  end if;
                  return False;
               end;
            when 2 =>
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
                  Format1 : constant Natural := U16 (F, Sub + 4);
                  Format2 : constant Natural := U16 (F, Sub + 6);
                  J       : constant Natural := Next (I, Flags, Set_Index);
               begin
                  if Covered < 0 or else J = 0 then
                     return False;
                  end if;
                  declare
                     Right : constant Natural := B (J).Glyph;
                  begin
                     if U16 (F, Sub) = 1 then
                        if Covered >= U16 (F, Sub + 8) then
                           return False;
                        end if;
                        declare
                           Set   : constant Natural := Sub + U16 (F, Sub + 10 + 2 * Covered);
                           Count : constant Natural := U16 (F, Set);
                           Size  : constant Natural := 2 + Value_Size (Format1) + Value_Size (Format2);
                           Low   : Integer := 0;
                           High  : Integer := Count - 1;
                        begin
                           while Low <= High loop
                              declare
                                 Mid : constant Integer := (Low + High) / 2;
                                 R   : constant Natural := Set + 2 + Size * Mid;
                                 Second : constant Natural := U16 (F, R);
                              begin
                                 if Second = Right then
                                    Apply_Value (B.Reference (I), R + 2, Format1);
                                    Apply_Value (B.Reference (J), R + 2 + Value_Size (Format1), Format2);
                                    After := (if Format2 = 0 then J else J + 1);
                                    return True;
                                 elsif Second < Right then
                                    Low := Mid + 1;
                                 else
                                    High := Mid - 1;
                                 end if;
                              end;
                           end loop;
                        end;
                     elsif U16 (F, Sub) = 2 then
                        declare
                           Class1 : constant Natural := Class_Of (F, Sub + U16 (F, Sub + 8), G);
                           Class2 : constant Natural := Class_Of (F, Sub + U16 (F, Sub + 10), Right);
                           Count1 : constant Natural := U16 (F, Sub + 12);
                           Count2 : constant Natural := U16 (F, Sub + 14);
                           Size   : constant Natural := Value_Size (Format1) + Value_Size (Format2);
                           R      : constant Natural := Sub + 16 + (Class1 * Count2 + Class2) * Size;
                        begin
                           if Class1 < Count1 and then Class2 < Count2 then
                              Apply_Value (B.Reference (I), R, Format1);
                              Apply_Value (B.Reference (J), R + Value_Size (Format1), Format2);
                              After := (if Format2 = 0 then J else J + 1);
                              return True;
                           end if;
                        end;
                     end if;
                  end;
                  return False;
               end;
            when 4 | 5 | 6 =>
               declare
                  Mark_Index : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), G);
                  Classes    : constant Natural := U16 (F, Sub + 6);
                  Mark_Array : constant Natural := Sub + U16 (F, Sub + 8);
                  Target_Array : constant Natural := Sub + U16 (F, Sub + 10);
                  Target     : Natural := 0;
                  Target_Index : Integer;
                  Class      : Natural;
               begin
                  if Mark_Index < 0 or else B (I).Class /= Mark_Class or else Classes = 0
                    or else Mark_Index >= U16 (F, Mark_Array)
                  then
                     return False;
                  end if;
                  Class := U16 (F, Mark_Array + 2 + 4 * Mark_Index);
                  if Class >= Classes then
                     return False;
                  end if;
                  if Kind = 6 then
                     Target := Previous (I, Flags, Set_Index);
                     if Target = 0 or else B (Target).Class /= Mark_Class then
                        return False;
                     end if;
                  else
                     --  The base: the glyph before, past the marks.
                     Target := I - 1;
                     while Target >= 1 and then B (Target).Class = Mark_Class loop
                        Target := Target - 1;
                     end loop;
                     if Target = 0 then
                        return False;
                     end if;
                  end if;
                  Target_Index := Coverage_Index (F, Sub + U16 (F, Sub + 4), B (Target).Glyph);
                  if Target_Index < 0 or else Target_Index >= U16 (F, Target_Array) then
                     return False;
                  end if;
                  if Kind = 5 then
                     declare
                        Attach_At  : constant Natural :=
                          Target_Array + U16 (F, Target_Array + 2 + 2 * Target_Index);
                        Components : constant Natural := U16 (F, Attach_At);
                        Component  : Natural;
                        Offset     : Natural;
                     begin
                        if Components = 0 then
                           return False;
                        end if;
                        Component :=
                          (if B (I).Lig_Id = B (Target).Lig_Id and then B (I).Lig_Comp in 1 .. Components
                           then B (I).Lig_Comp - 1 else Components - 1);
                        Offset := U16 (F, Attach_At + 2 + 2 * (Component * Classes + Class));
                        return Attach (I, Target, Mark_Array, Mark_Index,
                                       (if Offset = 0 then 0 else Attach_At + Offset));
                     end;
                  else
                     declare
                        Offset : constant Natural := U16 (F, Target_Array + 2 + 2 * (Target_Index * Classes + Class));
                     begin
                        return Attach (I, Target, Mark_Array, Mark_Index,
                                       (if Offset = 0 then 0 else Target_Array + Offset));
                     end;
                  end if;
               end;
            when 7 =>
               return Contextual (Sub, 0, I, Flags, Set_Index, Depth, After);
            when 8 =>
               return Contextual (Sub, 1, I, Flags, Set_Index, Depth, After);
            when others =>
               return False;
         end case;
      end Position;

      -----------------------------------------------------------------------
      --  Applying lookups
      -----------------------------------------------------------------------

      Extension_Kind : Natural := 7;

      function Apply_At (L, I, Depth : Natural; After : out Natural) return Boolean is
         At_Offset, Kind, Flags, Set_Index : Natural;
      begin
         After := I + 1;
         if Depth > Max_Nesting or else I not in 1 .. B.Last_Index then
            return False;
         end if;
         Lookup_Info (L, At_Offset, Kind, Flags, Set_Index);
         if At_Offset = 0 or else Skipped (B (I), Flags, Set_Index) then
            return False;
         end if;
         for S in 0 .. Natural'Min (U16 (F, At_Offset + 4), 256) - 1 loop
            if not Spend then
               return False;
            end if;
            declare
               Sub       : Natural := At_Offset + U16 (F, At_Offset + 6 + 2 * S);
               Real_Kind : Natural := Kind;
               Applied   : Boolean;
            begin
               if Kind = Extension_Kind then
                  Real_Kind := U16 (F, Sub + 2);
                  Sub := Sub + U32 (F, Sub + 4);
               end if;
               Applied :=
                 (if Is_GPOS then Position (Real_Kind, Sub, I, Flags, Set_Index, Depth, After)
                  else Substitute (Real_Kind, Sub, I, Flags, Set_Index, Depth, After));
               if Applied then
                  return True;
               end if;
            end;
         end loop;
         return False;
      end Apply_At;

      --  GSUB 8: reverse chaining single substitution, end to start.
      procedure Reverse_Chain (Sub, Flags, Set_Index, Mask : Natural) is
         Backs  : constant Natural := U16 (F, Sub + 4);
         Ah_At  : constant Natural := Sub + 6 + 2 * Backs;
         Aheads : constant Natural := U16 (F, Ah_At);
         Subs_At : constant Natural := Ah_At + 2 + 2 * Aheads;
      begin
         for I in reverse 1 .. B.Last_Index loop
            exit when not Spend;
            if (Mask = 0 or else B (I).Mask = Mask) and then not Skipped (B (I), Flags, Set_Index) then
               declare
                  Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), B (I).Glyph);
                  Ok      : Boolean := Covered >= 0 and then Covered < U16 (F, Subs_At);
                  P       : Natural := I;
               begin
                  for N in 0 .. Backs - 1 loop
                     exit when not Ok;
                     P := Previous (P, Flags, Set_Index);
                     Ok := P > 0 and then Item_Matches (By_Coverage, Sub, Sub + 6, N, 0, B (P).Glyph);
                  end loop;
                  P := I;
                  for N in 0 .. Aheads - 1 loop
                     exit when not Ok;
                     P := Next (P, Flags, Set_Index);
                     Ok := P > 0 and then Item_Matches (By_Coverage, Sub, Ah_At + 2, N, 0, B (P).Glyph);
                  end loop;
                  if Ok then
                     Set_Glyph (B.Reference (I), U16 (F, Subs_At + 2 + 2 * Covered));
                  end if;
               end;
            end if;
         end loop;
      end Reverse_Chain;

      procedure Apply_Stage (S : Stage) is
      begin
         for Item of S.Items (1 .. S.Count) loop
            declare
               At_Offset, Kind, Flags, Set_Index : Natural;
               I : Positive := 1;
               After : Natural;
            begin
               Lookup_Info (Item.Lookup, At_Offset, Kind, Flags, Set_Index);
               if At_Offset > 0 and then not Is_GPOS and then Kind = 8 then
                  for K in 0 .. Natural'Min (U16 (F, At_Offset + 4), 256) - 1 loop
                     Reverse_Chain (At_Offset + U16 (F, At_Offset + 6 + 2 * K), Flags, Set_Index, Item.Mask);
                  end loop;
               elsif At_Offset > 0 then
                  while I <= B.Last_Index and then Budget > 0 loop
                     if (Item.Mask = 0 or else B (I).Mask = Item.Mask) and then Apply_At (Item.Lookup, I, 0, After)
                     then
                        --  Past what it made; a deletion moves nothing on but shrinks the buffer.
                        I := Natural'Max (After, 1);
                     else
                        I := I + 1;
                     end if;
                  end loop;
               end if;
            end;
         end loop;
      end Apply_Stage;

      procedure Substitute_All is
         Lang_Sys : Natural;
         Found    : Boolean;
         Common   : constant String :=
           "ccmplocl" & (if Right_To_Left then "rtlartlm" else "ltraltrm");
         Last     : constant String := "rligcaltrclt" & (if Ligatures then "ligaclig" else "");
      begin
         Layout := Table (F, "GSUB");
         Is_GPOS := False;
         Extension_Kind := 7;
         Find_Lang_Sys (Layout, Lang_Sys, Found);
         if Joining and then Script = U.Arabic and then not Found then
            --  No Arabic in GSUB: the presentation forms, and lam-alef.
            declare
               I : Positive := 1;
            begin
               while I <= B.Last_Index loop
                  declare
                     S : Slot renames B.Reference (I);
                     Form : constant U.Arabic_Form :=
                       (case S.Mask is when Fina => U.Final, when Medi => U.Medial, when Init => U.Initial,
                                       when others => U.Isolated);
                  begin
                     if S.Code = 16#0644# and then I < B.Last_Index
                       and then U.Lam_Alef (B (I + 1).Code, S.Mask in Fina | Medi) > 0
                       and then Has_Glyph (U.Lam_Alef (B (I + 1).Code, S.Mask in Fina | Medi))
                     then
                        Set_Glyph (S, Glyph_Of (F, U.Lam_Alef (B (I + 1).Code, S.Mask in Fina | Medi)));
                        B.Delete (I + 1);
                     elsif S.Mask > 0 and then U.Presentation_Form (S.Code, Form) > 0
                       and then Has_Glyph (U.Presentation_Form (S.Code, Form))
                     then
                        Set_Glyph (S, Glyph_Of (F, U.Presentation_Form (S.Code, Form)));
                     end if;
                  end;
                  I := I + 1;
               end loop;
            end;
         end if;
         if Lang_Sys = 0 then
            return;
         end if;
         if Joining then
            declare
               S : Stage;
            begin
               Collect (Layout, Lang_Sys, Common, 0, S);
               Apply_Stage (S);
            end;
            for Form in 1 .. 4 loop
               declare
                  S    : Stage;
                  Bit  : constant Natural := (case Form is when 1 => Isol, when 2 => Fina, when 3 => Medi,
                                                 when others => Init);
                  Name : constant String := (case Form is when 1 => "isol", when 2 => "fina", when 3 => "medi",
                                                when others => "init");
               begin
                  Collect (Layout, Lang_Sys, Name, Bit, S);
                  Apply_Stage (S);
               end;
            end loop;
            declare
               S1, S2, S3 : Stage;
            begin
               Collect (Layout, Lang_Sys, "rlig", 0, S1);
               Apply_Stage (S1);
               Collect (Layout, Lang_Sys, "calt", 0, S2);
               Apply_Stage (S2);
               Collect (Layout, Lang_Sys, "rclt" & (if Ligatures then "ligaclig" else ""), 0, S3);
               Apply_Stage (S3);
            end;
         else
            declare
               S : Stage;
            begin
               Collect (Layout, Lang_Sys, Common & Last, 0, S);
               Apply_Stage (S);
            end;
         end if;
      end Substitute_All;

      --  A glyph's horizontal extent (design units), for marks without GPOS.
      procedure Extent (Glyph : Natural; X0, X1 : out Real) is
         P : Path;
         Points : Natural := 4_096;
         R : Rectangle;
      begin
         Outline (F, Glyph, Identity, P, Points);
         R := Bounds (P, Identity);
         if Is_Empty (R) then
            X0 := 0.0;
            X1 := 0.0;
         else
            X0 := R.X0;
            X1 := R.X1;
         end if;
      end Extent;

      procedure Position_All is
         Lang_Sys : Natural;
         Found    : Boolean;
         Marks_Positioned : Boolean := False;
      begin
         for I in 1 .. B.Last_Index loop
            B.Reference (I).Advance := Advance (F, B (I).Glyph);
         end loop;
         Layout := Table (F, "GPOS");
         Is_GPOS := True;
         Extension_Kind := 9;
         Find_Lang_Sys (Layout, Lang_Sys, Found);
         if Lang_Sys > 0 then
            declare
               S : Stage;
            begin
               Collect (Layout, Lang_Sys, "kerndistabvmblwmmarkmkmk", 0, S);
               Apply_Stage (S);
            end;
            Marks_Positioned := True;
         elsif F.Kern > 0 then
            for I in 1 .. B.Last_Index loop
               if B (I).Class /= Mark_Class then
                  declare
                     J : Natural := I + 1;
                  begin
                     while J <= B.Last_Index and then B (J).Class = Mark_Class loop
                        J := J + 1;
                     end loop;
                     if J <= B.Last_Index then
                        B.Reference (I).Advance := B (I).Advance + Kerning (F, B (I).Glyph, B (J).Glyph);
                     end if;
                  end;
               end if;
            end loop;
         end if;
         --  Marks take no room; without GPOS, one is centred on its base.
         for I in 1 .. B.Last_Index loop
            if B (I).Class = Mark_Class then
               if not Marks_Positioned and then B (I).Attach = 0 and then I > 1 then
                  declare
                     Base : Natural := I - 1;
                     BX0, BX1, MX0, MX1 : Real;
                  begin
                     while Base > 1 and then B (Base).Class = Mark_Class loop
                        Base := Base - 1;
                     end loop;
                     if B (Base).Class /= Mark_Class then
                        Extent (B (Base).Glyph, BX0, BX1);
                        Extent (B (I).Glyph, MX0, MX1);
                        if MX1 > MX0 then
                           B.Reference (I).Attach := Base;
                           B.Reference (I).Attach_DX := Integer ((BX0 + BX1) / 2.0 - (MX0 + MX1) / 2.0);
                           B.Reference (I).Attach_DY := 0;
                        end if;
                     end if;
                  end;
               end if;
               B.Reference (I).Advance := 0;
            end if;
         end loop;
      end Position_All;

      Result : Shaped_Access;
   begin
      if GDEF > 0 then
         Glyph_Classes := (if U16 (F, GDEF + 4) > 0 then GDEF + U16 (F, GDEF + 4) else 0);
         Attach_Classes := (if U16 (F, GDEF + 10) > 0 then GDEF + U16 (F, GDEF + 10) else 0);
         if U16 (F, GDEF + 2) >= 2 and then U16 (F, GDEF + 12) > 0 then
            Mark_Sets := GDEF + U16 (F, GDEF + 12);
         end if;
      end if;
      Prepare;
      begin
         Substitute_All;
      exception
         when others =>
            null;
      end;
      Position_All;
      --  Visual order, pen positions, and attached marks placed by their
      --  bases (in logical order, so a base is placed before its marks).
      declare
         type Integers is array (Positive range <>) of Integer;
         type Integers_Access is access Integers;
         procedure Free is new Ada.Unchecked_Deallocation (Integers, Integers_Access);
         N     : constant Natural := Natural (B.Length);
         Pen   : Integers_Access := new Integers (1 .. N);
         Abs_X : Integers_Access := new Integers (1 .. N);
         Abs_Y : Integers_Access := new Integers (1 .. N);
         Visual : Integers_Access := new Integers (1 .. N);
         X     : Integer := 0;
      begin
         for K in 1 .. N loop
            Visual (K) := (if Right_To_Left then N + 1 - K else K);
         end loop;
         for K in 1 .. N loop
            Pen (Visual (K)) := X;
            X := X + B (Visual (K)).Advance;
         end loop;
         for I in 1 .. N loop
            if B (I).Attach in 1 .. I - 1 then
               Abs_X (I) := Abs_X (B (I).Attach) + B (I).Attach_DX;
               Abs_Y (I) := Abs_Y (B (I).Attach) + B (I).Attach_DY;
            else
               Abs_X (I) := Pen (I) + B (I).X_Place;
               Abs_Y (I) := B (I).Y_Place;
            end if;
         end loop;
         Result := new Shaped_Array (1 .. N);
         for K in 1 .. N loop
            declare
               I : constant Positive := Visual (K);
            begin
               Result (K) := (Glyph => B (I).Glyph, Cluster => B (I).Cluster, Advance => B (I).Advance,
                              X_Offset => Abs_X (I) - Pen (I), Y_Offset => Abs_Y (I));
            end;
         end loop;
         Free (Pen);
         Free (Abs_X);
         Free (Abs_Y);
         Free (Visual);
      end;
      return Result;
   exception
      when Error : others =>
         Deallocate (Result);
         Imagelib.Failures.Reraise_Out_Of_Memory (Error);
         return new Shaped_Array (1 .. 0);
   end Shape;

end Imagelib.Codecs.SVG.Fonts.Shaping;
