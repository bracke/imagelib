with Ada.Characters.Handling;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Unbounded;

package body Imagelib.Codecs.SVG.Fonts is

   use Ada.Strings.Unbounded;
   package TF renames Textrender.Fonts;

   ---------------------------------------------------------------------------
   --  The catalogue of installed faces
   ---------------------------------------------------------------------------

   type Slant is (Slant_Upright, Slant_Italic, Slant_Oblique);

   type Face_Info is record
      Path   : Unbounded_String;
      --  Its family names, folded (lower case, no blanks), each between
      --  bars: "|dejavusans|dejavusanscondensed|".
      Names  : Unbounded_String;
      Weight : Natural := 400;
      Width  : Natural := 5;
      Style  : Slant := Slant_Upright;
   end record;

   package Info_Vectors is new Ada.Containers.Vectors (Positive, Face_Info);

   --  How many directory entries the scan visits, and how deep.
   Max_Entries : constant := 50_000;
   Max_Depth   : constant := 8;

   --  A family name folded as fontconfig compares them.
   function Fold (Name : String) return String is
      Result : String (1 .. Name'Length);
      Last   : Natural := 0;
   begin
      for C of Name loop
         if C /= ' ' and then C /= '"' and then C /= ''' then
            Last := Last + 1;
            Result (Last) := Ada.Characters.Handling.To_Lower (C);
         end if;
      end loop;
      return Result (1 .. Last);
   end Fold;

   --  How well a face's weight meets the one asked for, as CSS orders
   --  them: lower is better.
   function Weight_Key (Target, Weight : Natural) return Natural is
   begin
      if Weight = Target then
         return 0;
      elsif Target in 400 .. 500 then
         if Weight > Target and then Weight <= 500 then
            return Weight - Target;
         elsif Weight < Target then
            return 1_000 + Target - Weight;
         end if;
         return 2_000 + Weight - Target;
      elsif Target < 400 then
         return (if Weight < Target then Target - Weight else 1_000 + Weight - Target);
      end if;
      return (if Weight > Target then Weight - Target else 1_000 + Target - Weight);
   end Weight_Key;

   protected Catalogue is
      --  Must_Scan True for the one caller that scans; others wait for it.
      entry Claim (Must_Scan : out Boolean);
      procedure Publish (Faces : Info_Vectors.Vector);
      function Pick (Family : String; Weight : Positive; Italic : Boolean) return String;
   private
      Busy  : Boolean := False;
      Done  : Boolean := False;
      List  : Info_Vectors.Vector;
   end Catalogue;

   protected body Catalogue is

      entry Claim (Must_Scan : out Boolean) when not Busy is
      begin
         Must_Scan := not Done;
         Busy := not Done;
      end Claim;

      procedure Publish (Faces : Info_Vectors.Vector) is
      begin
         List := Faces;
         Done := True;
         Busy := False;
      end Publish;

      function Pick (Family : String; Weight : Positive; Italic : Boolean) return String is
         Key  : constant String := "|" & Family & "|";
         Best : Natural := 0;
         Best_Score : Natural := Natural'Last;
      begin
         for I in 1 .. List.Last_Index loop
            declare
               F : Face_Info renames List (I);
            begin
               if Ada.Strings.Fixed.Index (To_String (F.Names), Key) > 0 then
                  declare
                     Style_Key : constant Natural :=
                       (if Italic then
                          (case F.Style is when Slant_Italic => 0, when Slant_Oblique => 1, when Slant_Upright => 2)
                        else
                          (case F.Style is when Slant_Upright => 0, when Slant_Oblique => 1, when Slant_Italic => 2));
                     Score : constant Natural :=
                       abs (F.Width - 5) * 100_000 + Style_Key * 10_000 + Weight_Key (Weight, F.Weight);
                  begin
                     if Score < Best_Score then
                        Best := I;
                        Best_Score := Score;
                     end if;
                  end;
               end if;
            end;
         end loop;
         return (if Best = 0 then "" else To_String (List (Best).Path));
      end Pick;

   end Catalogue;

   --  Read what the catalogue needs of one font file: its names, weight,
   --  width and slant, from the first face of a collection with glyf
   --  outlines.
   procedure Read_Face (Path : String; Faces : in out Info_Vectors.Vector) is
      use Ada.Streams;
      use Ada.Streams.Stream_IO;

      File : File_Type;
      Size : Natural;

      Bad : exception;

      function Bytes (Offset, Count : Natural) return Stream_Element_Array is
         Result : Stream_Element_Array (1 .. Stream_Element_Offset (Count));
         Last   : Stream_Element_Offset;
      begin
         if Offset > Size or else Count > Size - Offset then
            raise Bad;
         end if;
         Set_Index (File, Positive_Count (Offset + 1));
         Read (File, Result, Last);
         if Last /= Result'Last then
            raise Bad;
         end if;
         return Result;
      end Bytes;

      function U16 (B : Stream_Element_Array; At_Offset : Natural) return Natural is
        (Natural (B (B'First + Stream_Element_Offset (At_Offset))) * 256
         + Natural (B (B'First + Stream_Element_Offset (At_Offset) + 1)));

      function U32 (B : Stream_Element_Array; At_Offset : Natural) return Natural is
         V : constant Long_Long_Integer :=
           Long_Long_Integer (U16 (B, At_Offset)) * 65_536 + Long_Long_Integer (U16 (B, At_Offset + 2));
      begin
         if V > Long_Long_Integer (Natural'Last) then
            raise Bad;
         end if;
         return Natural (V);
      end U32;

      Info : Face_Info;
      Base : Natural := 0;
      Name_At, Name_Length, OS2_At, OS2_Length, Head_At : Natural := 0;
      Has_Glyf : Boolean := False;
   begin
      Open (File, In_File, Path);
      begin
         Size := Natural (Ada.Streams.Stream_IO.Size (File));
         declare
            Header : constant Stream_Element_Array := Bytes (0, 12);
         begin
            if Character'Val (Header (1)) = 't' and then Character'Val (Header (2)) = 't'
              and then Character'Val (Header (3)) = 'c' and then Character'Val (Header (4)) = 'f'
            then
               Base := U32 (Bytes (12, 4), 0);
            end if;
         end;
         declare
            Count : constant Natural := U16 (Bytes (Base + 4, 2), 0);
            Dir   : constant Stream_Element_Array := Bytes (Base + 12, 16 * Natural'Min (Count, 256));
         begin
            for I in 0 .. Natural'Min (Count, 256) - 1 loop
               declare
                  Tag : constant String :=
                    [Character'Val (Dir (Dir'First + Stream_Element_Offset (16 * I))),
                     Character'Val (Dir (Dir'First + Stream_Element_Offset (16 * I + 1))),
                     Character'Val (Dir (Dir'First + Stream_Element_Offset (16 * I + 2))),
                     Character'Val (Dir (Dir'First + Stream_Element_Offset (16 * I + 3)))];
                  Offset : constant Natural := U32 (Dir, 16 * I + 8);
                  Length : constant Natural := U32 (Dir, 16 * I + 12);
               begin
                  if Tag = "name" then
                     Name_At := Offset;
                     Name_Length := Length;
                  elsif Tag = "OS/2" then
                     OS2_At := Offset;
                     OS2_Length := Length;
                  elsif Tag = "head" then
                     Head_At := Offset;
                  elsif Tag = "glyf" then
                     Has_Glyf := True;
                  end if;
               end;
            end loop;
         end;
         if not Has_Glyf or else Name_At = 0 then
            Close (File);
            return;
         end if;
         --  The family names (1) and typographic family names (16).
         declare
            Table : constant Stream_Element_Array := Bytes (Name_At, Natural'Min (Name_Length, 262_144));
            Count : constant Natural := U16 (Table, 2);
            Store : constant Natural := U16 (Table, 4);
         begin
            Append (Info.Names, "|");
            for I in 0 .. Count - 1 loop
               exit when 6 + 12 * I + 12 > Table'Length;
               declare
                  R        : constant Natural := 6 + 12 * I;
                  Platform : constant Natural := U16 (Table, R);
                  Encoding : constant Natural := U16 (Table, R + 2);
                  Id       : constant Natural := U16 (Table, R + 6);
                  Length   : constant Natural := U16 (Table, R + 8);
                  At_Text  : constant Natural := Store + U16 (Table, R + 10);
                  Wide     : constant Boolean := Platform = 0 or else (Platform = 3 and then Encoding in 0 | 1 | 10);
                  Name     : Unbounded_String;
               begin
                  if Id in 1 | 16 and then (Wide or else (Platform = 1 and then Encoding = 0))
                    and then At_Text + Length <= Table'Length
                  then
                     if Wide then
                        for K in 0 .. Length / 2 - 1 loop
                           declare
                              C : constant Natural := U16 (Table, At_Text + 2 * K);
                           begin
                              Append (Name, (if C < 128 then Character'Val (C) else '?'));
                           end;
                        end loop;
                     else
                        for K in 0 .. Length - 1 loop
                           declare
                              C : constant Natural :=
                                Natural (Table (Table'First + Stream_Element_Offset (At_Text + K)));
                           begin
                              Append (Name, (if C < 128 then Character'Val (C) else '?'));
                           end;
                        end loop;
                     end if;
                     declare
                        Key : constant String := Fold (To_String (Name));
                     begin
                        if Key'Length > 0 and then Index (Info.Names, "|" & Key & "|") = 0 then
                           Append (Info.Names, Key & "|");
                        end if;
                     end;
                  end if;
               end;
            end loop;
         end;
         if OS2_At > 0 and then OS2_Length >= 64 then
            declare
               OS2 : constant Stream_Element_Array := Bytes (OS2_At, 64);
               Selection : constant Natural := U16 (OS2, 62);
            begin
               Info.Weight := Natural'Max (1, Natural'Min (1_000, U16 (OS2, 4)));
               Info.Width := Natural'Max (1, Natural'Min (9, U16 (OS2, 6)));
               if Selection mod 2 = 1 then
                  Info.Style := Slant_Italic;
               elsif (Selection / 512) mod 2 = 1 then
                  Info.Style := Slant_Oblique;
               end if;
            end;
         elsif Head_At > 0 then
            declare
               Mac_Style : constant Natural := U16 (Bytes (Head_At + 44, 2), 0);
            begin
               if Mac_Style mod 2 = 1 then
                  Info.Weight := 700;
               end if;
               if (Mac_Style / 2) mod 2 = 1 then
                  Info.Style := Slant_Italic;
               end if;
            end;
         end if;
         Close (File);
      exception
         when others =>
            if Is_Open (File) then
               Close (File);
            end if;
            return;
      end;
      if Length (Info.Names) > 1 then
         Info.Path := To_Unbounded_String (Path);
         Faces.Append (Info);
      end if;
   exception
      when others =>
         null;
   end Read_Face;

   --  Scan the font directories.
   procedure Scan (Faces : in out Info_Vectors.Vector) is
      use Ada.Directories;
      package Env renames Ada.Environment_Variables;

      Visited : Natural := 0;

      function Value (Name : String) return String is (if Env.Exists (Name) then Env.Value (Name) else "");

      function Is_Font (Name : String) return Boolean is
         Lower : constant String := Ada.Characters.Handling.To_Lower (Name);
      begin
         return Lower'Length > 4
           and then Lower (Lower'Last - 3 .. Lower'Last) in ".ttf" | ".otf" | ".ttc" | ".otc";
      end Is_Font;

      procedure Walk (Dir : String; Depth : Natural) is
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         if Depth > Max_Depth or else Visited >= Max_Entries or else Dir = "" or else not Exists (Dir)
           or else Kind (Dir) /= Directory
         then
            return;
         end if;
         Start_Search (Search, Dir, "", [Directory => True, Ordinary_File => True, Special_File => False]);
         while More_Entries (Search) and then Visited < Max_Entries loop
            Get_Next_Entry (Search, Item);
            Visited := Visited + 1;
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Kind (Item) = Directory then
                  if Name /= "." and then Name /= ".." then
                     Walk (Full_Name (Item), Depth + 1);
                  end if;
               elsif Is_Font (Name) then
                  Read_Face (Full_Name (Item), Faces);
               end if;
            end;
         end loop;
         End_Search (Search);
      exception
         when others =>
            null;
      end Walk;

      Home : constant String := Value ("HOME");
      Data : constant String := Value ("XDG_DATA_HOME");
   begin
      if Data /= "" then
         Walk (Data & "/fonts", 0);
      end if;
      if Home /= "" then
         Walk (Home & "/.fonts", 0);
         if Data /= Home & "/.local/share" then
            Walk (Home & "/.local/share/fonts", 0);
         end if;
         Walk (Home & "/Library/Fonts", 0);
      end if;
      Walk ("/usr/share/fonts", 0);
      Walk ("/usr/local/share/fonts", 0);
      Walk ("/System/Library/Fonts", 0);
      Walk ("/Library/Fonts", 0);
      if Value ("WINDIR") /= "" then
         Walk (Value ("WINDIR") & "\Fonts", 0);
      end if;
   end Scan;

   procedure Ensure_Scanned is
      Must  : Boolean;
      Faces : Info_Vectors.Vector;
   begin
      Catalogue.Claim (Must);
      if Must then
         begin
            Scan (Faces);
         exception
            when others =>
               null;
         end;
         Catalogue.Publish (Faces);
      end if;
   end Ensure_Scanned;

   --  Name lists: folded names, each followed by a bar.
   Sans  : constant String :=
     "notosans|dejavusans|verdana|arial|liberationsans|arimo|nimbussans|nimbussansl|helvetica|opensans|"
     & "cantarell|ubuntu|droidsans|segoeui|freesans|";
   Serif : constant String :=
     "notoserif|dejavuserif|timesnewroman|liberationserif|tinos|nimbusroman|nimbusromanno9l|times|georgia|"
     & "droidserif|freeserif|";
   Mono  : constant String :=
     "dejavusansmono|notosansmono|notomono|liberationmono|cousine|nimbusmonops|couriernew|courier|consolas|"
     & "menlo|ubuntumono|droidsansmono|freemono|";

   --  The faces a family name may be met by, in order: a generic family's
   --  list, or the name and the fonts metric-compatible with it.
   function Candidates (Name : String) return String is
      Key : constant String := Fold (Name);
   begin
      if Name in "sans-serif" | "sans" | "system-ui" | "cursive" | "fantasy" then
         return Sans;
      elsif Name = "serif" then
         return Serif;
      elsif Name in "monospace" | "mono" then
         return Mono;
      elsif Key = "arial" then
         return Key & "|liberationsans|arimo|nimbussans|";
      elsif Key = "helvetica" then
         return Key & "|nimbussans|nimbussansl|liberationsans|arimo|";
      elsif Key = "timesnewroman" then
         return Key & "|liberationserif|tinos|nimbusroman|";
      elsif Key = "times" then
         return Key & "|nimbusroman|nimbusromanno9l|liberationserif|tinos|";
      elsif Key = "couriernew" then
         return Key & "|liberationmono|cousine|nimbusmonops|";
      elsif Key = "courier" then
         return Key & "|nimbusmonops|nimbusmonol|liberationmono|cousine|";
      elsif Key = "bitstreamverasans" then
         return Key & "|dejavusans|";
      elsif Key = "bitstreamveraserif" then
         return Key & "|dejavuserif|";
      elsif Key = "bitstreamverasansmono" then
         return Key & "|dejavusansmono|";
      elsif Key = "calibri" then
         return Key & "|carlito|";
      elsif Key = "cambria" then
         return Key & "|caladea|";
      end if;
      return Key & "|";
   end Candidates;

   --  The first face of a name list that is installed.
   function First_Of (List : String; Weight : Positive; Italic : Boolean) return String is
      Start : Positive := List'First;
   begin
      for I in List'Range loop
         if List (I) = '|' then
            if I > Start then
               declare
                  Path : constant String := Catalogue.Pick (List (Start .. I - 1), Weight, Italic);
               begin
                  if Path /= "" then
                     return Path;
                  end if;
               end;
            end if;
            Start := I + 1;
         end if;
      end loop;
      return "";
   end First_Of;

   function Find (Families : String; Weight : Positive; Italic : Boolean) return String is
      First : Positive := Families'First;
   begin
      Ensure_Scanned;
      while First <= Families'Last loop
         declare
            Comma : Natural := Ada.Strings.Fixed.Index (Families (First .. Families'Last), ",");
         begin
            if Comma = 0 then
               Comma := Families'Last + 1;
            end if;
            declare
               Name : constant String :=
                 Ada.Characters.Handling.To_Lower
                   (Ada.Strings.Fixed.Trim (Families (First .. Comma - 1), Ada.Strings.Both));
               Bare : constant String :=
                 (if Name'Length >= 2 and then Name (Name'First) in '"' | ''' then
                     Name (Name'First + 1 .. Name'Last - 1) else Name);
            begin
               if Bare'Length > 0 then
                  declare
                     Path : constant String := First_Of (Candidates (Bare), Weight, Italic);
                  begin
                     if Path /= "" then
                        return Path;
                     end if;
                  end;
               end if;
            end;
            First := Comma + 1;
         end;
      end loop;
      --  Unknown families, as fontconfig has them: the default sans-serif.
      return First_Of (Sans, Weight, Italic);
   end Find;

   ---------------------------------------------------------------------------
   --  Faces
   ---------------------------------------------------------------------------

   function U16 (F : Face; Offset : Natural) return Natural is
     (if TF.Has_Bytes (F.Font, Offset, 2) then TF.U16 (F.Font, Offset) else 0);

   function I16 (F : Face; Offset : Natural) return Integer is
     (if TF.Has_Bytes (F.Font, Offset, 2) then TF.I16 (F.Font, Offset) else 0);

   function U32 (F : Face; Offset : Natural) return Natural is
     (if U16 (F, Offset) >= 32_768 then 0 else U16 (F, Offset) * 65_536 + U16 (F, Offset + 2));

   procedure Open (F : in out Face; Path : String; Ok : out Boolean) is
      use type TF.Load_Result;
   begin
      Ok := False;
      F.Is_Open := False;
      if TF.Load (F.Font, Path) /= TF.Loaded then
         return;
      end if;
      F.Is_Open := True;
      Ok := True;
      --  Find GPOS and kern in the table directory.
      declare
         Base  : Natural := 0;
         Count : Natural;
      begin
         if TF.Has_Bytes (F.Font, 0, 16) and then TF.Byte_At (F.Font, 0) = Character'Pos ('t')
           and then TF.Byte_At (F.Font, 1) = Character'Pos ('t') and then TF.Byte_At (F.Font, 2) = Character'Pos ('c')
         then
            Base := U32 (F, 12);
         end if;
         Count := U16 (F, Base + 4);
         for I in 0 .. Natural'Min (Count, 256) - 1 loop
            declare
               R : constant Natural := Base + 12 + 16 * I;
               Tag : constant String :=
                 [Character'Val (TF.Byte_At (F.Font, R)), Character'Val (TF.Byte_At (F.Font, R + 1)),
                  Character'Val (TF.Byte_At (F.Font, R + 2)), Character'Val (TF.Byte_At (F.Font, R + 3))];
            begin
               exit when not TF.Has_Bytes (F.Font, R, 16);
               if Tag = "GPOS" then
                  F.Gpos := U32 (F, R + 8);
               elsif Tag = "kern" then
                  F.Kern := U32 (F, R + 8);
               end if;
            end;
         end loop;
      end;
   exception
      when others =>
         TF.Reset (F.Font);
         F.Is_Open := False;
         Ok := False;
   end Open;

   function Units_Per_Em (F : Face) return Positive is (TF.Units_Per_Em (F.Font));

   function Glyph_Of (F : Face; Code : Natural) return Natural is
      Index : Natural;
   begin
      if Code > TF.Codepoint'Last or else not TF.Glyph_Index_Of (F.Font, Code, Index) then
         return 0;
      end if;
      return Index;
   exception
      when others =>
         return 0;
   end Glyph_Of;

   function Advance (F : Face; Glyph : Natural) return Natural is
      use type TF.Glyph_Lookup_Result;
      G : TF.Glyph_Info;
   begin
      if TF.Lookup_Glyph_By_Index (F.Font, Glyph, G) = TF.Glyph_Not_Found then
         return 0;
      end if;
      return G.Advance_X;
   exception
      when others =>
         return 0;
   end Advance;

   --  The coverage index of a glyph in a coverage table, or -1.
   function Coverage_Index (F : Face; Table : Natural; Glyph : Natural) return Integer is
      Format : constant Natural := U16 (F, Table);
      Count  : constant Natural := U16 (F, Table + 2);
   begin
      if Format = 1 then
         declare
            Low  : Integer := 0;
            High : Integer := Count - 1;
         begin
            while Low <= High loop
               declare
                  Mid : constant Integer := (Low + High) / 2;
                  G   : constant Natural := U16 (F, Table + 4 + 2 * Mid);
               begin
                  if G = Glyph then
                     return Mid;
                  elsif G < Glyph then
                     Low := Mid + 1;
                  else
                     High := Mid - 1;
                  end if;
               end;
            end loop;
         end;
      elsif Format = 2 then
         for I in 0 .. Count - 1 loop
            declare
               R : constant Natural := Table + 4 + 6 * I;
            begin
               if Glyph >= U16 (F, R) and then Glyph <= U16 (F, R + 2) then
                  return U16 (F, R + 4) + Glyph - U16 (F, R);
               end if;
            end;
         end loop;
      end if;
      return -1;
   end Coverage_Index;

   --  The class of a glyph in a class definition table.
   function Class_Of (F : Face; Table : Natural; Glyph : Natural) return Natural is
      Format : constant Natural := U16 (F, Table);
   begin
      if Format = 1 then
         declare
            Start : constant Natural := U16 (F, Table + 2);
            Count : constant Natural := U16 (F, Table + 4);
         begin
            if Glyph >= Start and then Glyph < Start + Count then
               return U16 (F, Table + 6 + 2 * (Glyph - Start));
            end if;
         end;
      elsif Format = 2 then
         declare
            Count : constant Natural := U16 (F, Table + 2);
         begin
            for I in 0 .. Count - 1 loop
               declare
                  R : constant Natural := Table + 4 + 6 * I;
               begin
                  if Glyph >= U16 (F, R) and then Glyph <= U16 (F, R + 2) then
                     return U16 (F, R + 4);
                  end if;
               end;
            end loop;
         end;
      end if;
      return 0;
   end Class_Of;

   --  The size of a value record of a format.
   function Value_Size (Format : Natural) return Natural is
      Size : Natural := 0;
      Bits : Natural := Format;
   begin
      for I in 1 .. 8 loop
         Size := Size + 2 * (Bits mod 2);
         Bits := Bits / 2;
      end loop;
      return Size;
   end Value_Size;

   --  The x advance in a value record (0 when it has none).
   function X_Advance (F : Face; Record_At : Natural; Format : Natural) return Integer is
      Offset : Natural := 0;
   begin
      if (Format / 4) mod 2 = 0 then
         return 0;
      end if;
      Offset := 2 * (Format mod 2) + 2 * ((Format / 2) mod 2);
      return I16 (F, Record_At + Offset);
   end X_Advance;

   --  A pair adjustment subtable's adjustment of a pair, when it has one.
   procedure Pair_Adjustment (F : Face; Sub : Natural; Left, Right : Natural; Found : out Boolean;
                              Value : out Integer)
   is
      Format  : constant Natural := U16 (F, Sub);
      Covered : constant Integer := Coverage_Index (F, Sub + U16 (F, Sub + 2), Left);
      Format1 : constant Natural := U16 (F, Sub + 4);
      Format2 : constant Natural := U16 (F, Sub + 6);
   begin
      Found := False;
      Value := 0;
      if Covered < 0 then
         return;
      end if;
      if Format = 1 then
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
                  G   : constant Natural := U16 (F, R);
               begin
                  if G = Right then
                     Found := True;
                     Value := X_Advance (F, R + 2, Format1);
                     return;
                  elsif G < Right then
                     Low := Mid + 1;
                  else
                     High := Mid - 1;
                  end if;
               end;
            end loop;
         end;
      elsif Format = 2 then
         declare
            Class1  : constant Natural := Class_Of (F, Sub + U16 (F, Sub + 8), Left);
            Class2  : constant Natural := Class_Of (F, Sub + U16 (F, Sub + 10), Right);
            Count1  : constant Natural := U16 (F, Sub + 12);
            Count2  : constant Natural := U16 (F, Sub + 14);
            Size    : constant Natural := Value_Size (Format1) + Value_Size (Format2);
         begin
            if Class1 < Count1 and then Class2 < Count2 then
               Found := True;
               Value := X_Advance (F, Sub + 16 + (Class1 * Count2 + Class2) * Size, Format1);
            end if;
         end;
      end if;
   end Pair_Adjustment;

   function Kerning (F : Face; Left, Right : Natural) return Integer is
      Total : Integer := 0;
      Found_Gpos : Boolean := False;
   begin
      if F.Gpos > 0 then
         declare
            Features : constant Natural := F.Gpos + U16 (F, F.Gpos + 6);
            Lookups  : constant Natural := F.Gpos + U16 (F, F.Gpos + 8);
            Count    : constant Natural := Natural'Min (U16 (F, Features), 512);
            Done     : array (0 .. 1_023) of Boolean := [others => False];
         begin
            for I in 0 .. Count - 1 loop
               declare
                  R : constant Natural := Features + 2 + 6 * I;
               begin
                  if TF.Has_Bytes (F.Font, R, 6) and then TF.Byte_At (F.Font, R) = Character'Pos ('k')
                    and then TF.Byte_At (F.Font, R + 1) = Character'Pos ('e')
                    and then TF.Byte_At (F.Font, R + 2) = Character'Pos ('r')
                    and then TF.Byte_At (F.Font, R + 3) = Character'Pos ('n')
                  then
                     declare
                        Feature : constant Natural := Features + U16 (F, R + 4);
                        Indices : constant Natural := Natural'Min (U16 (F, Feature + 2), 256);
                     begin
                        for K in 0 .. Indices - 1 loop
                           declare
                              L : constant Natural := U16 (F, Feature + 4 + 2 * K);
                           begin
                              if L <= Done'Last and then not Done (L) then
                                 Done (L) := True;
                                 declare
                                    Lookup : constant Natural := Lookups + U16 (F, Lookups + 2 + 2 * L);
                                    Kind   : constant Natural := U16 (F, Lookup);
                                    Subs   : constant Natural := Natural'Min (U16 (F, Lookup + 4), 256);
                                 begin
                                    for S in 0 .. Subs - 1 loop
                                       declare
                                          Sub   : Natural := Lookup + U16 (F, Lookup + 6 + 2 * S);
                                          Found : Boolean := False;
                                          Value : Integer;
                                          Real_Kind : Natural := Kind;
                                       begin
                                          if Kind = 9 then
                                             Real_Kind := U16 (F, Sub + 2);
                                             Sub := Sub + U32 (F, Sub + 4);
                                          end if;
                                          if Real_Kind = 2 then
                                             Found_Gpos := True;
                                             Pair_Adjustment (F, Sub, Left, Right, Found, Value);
                                             if Found then
                                                Total := Total + Value;
                                                exit;
                                             end if;
                                          end if;
                                       end;
                                    end loop;
                                 end;
                              end if;
                           end;
                        end loop;
                     end;
                  end if;
               end;
            end loop;
         end;
      end if;
      if not Found_Gpos and then F.Kern > 0 and then U16 (F, F.Kern) = 0 then
         --  The kern table: its first subtable, of format 0.
         declare
            Sub   : constant Natural := F.Kern + 4;
            Pairs : constant Natural := U16 (F, Sub + 6);
            Key   : constant Natural := Left * 65_536 + Right;
            Low   : Integer := 0;
            High  : Integer := Pairs - 1;
         begin
            if U16 (F, F.Kern + 2) > 0 and then U16 (F, Sub + 4) / 256 = 0 then
               while Low <= High loop
                  declare
                     Mid : constant Integer := (Low + High) / 2;
                     R   : constant Natural := Sub + 14 + 6 * Mid;
                     K   : constant Natural := U16 (F, R) * 65_536 + U16 (F, R + 2);
                  begin
                     if K = Key then
                        return I16 (F, R + 4);
                     elsif K < Key then
                        Low := Mid + 1;
                     else
                        High := Mid - 1;
                     end if;
                  end;
               end loop;
            end if;
         end;
      end if;
      return Total;
   exception
      when others =>
         return 0;
   end Kerning;

   procedure Outline (F : Face; Glyph : Natural; M : Matrix; P : in out Path; Budget : in out Natural) is

      procedure Glyph_Outline (G : Natural; T : Matrix; Depth : Natural) is
         First, Last : Natural;
      begin
         if Depth > 8 or else not TF.Glyph_Data_Range (F.Font, G, First, Last) or else Last <= First
           or else not TF.Has_Bytes (F.Font, First, 10)
         then
            return;
         end if;
         declare
            Contours : constant Integer := I16 (F, First);
         begin
            if Contours >= 0 then
               declare
                  Ends_At : constant Natural := First + 10;
                  Count   : constant Natural := (if Contours = 0 then 0 else U16 (F, Ends_At + 2 * (Contours - 1)) + 1);
                  Code    : constant Natural := Ends_At + 2 * Contours;
                  Flags_At : Natural;
                  type Point_Data is record
                     X, Y : Integer := 0;
                     On   : Boolean := True;
                  end record;
                  type Point_Array is array (Natural range <>) of Point_Data;
               begin
                  if Count = 0 or else Count > Budget or else Count > 65_535 then
                     return;
                  end if;
                  Budget := Budget - Count;
                  Flags_At := Code + 2 + U16 (F, Code);
                  declare
                     Points : Point_Array (0 .. Count - 1);
                     Flags  : array (0 .. Count - 1) of Natural := [others => 0];
                     Pos    : Natural := Flags_At;
                     I      : Natural := 0;
                     V      : Integer := 0;
                  begin
                     while I < Count loop
                        declare
                           Flag   : constant Natural := TF.Byte_At (F.Font, Pos);
                           Repeat : Natural := 0;
                        begin
                           Pos := Pos + 1;
                           if (Flag / 8) mod 2 = 1 then
                              Repeat := TF.Byte_At (F.Font, Pos);
                              Pos := Pos + 1;
                           end if;
                           for K in 0 .. Repeat loop
                              exit when I >= Count;
                              Flags (I) := Flag;
                              I := I + 1;
                           end loop;
                        end;
                     end loop;
                     for K in 0 .. Count - 1 loop
                        declare
                           Flag : constant Natural := Flags (K);
                        begin
                           if (Flag / 2) mod 2 = 1 then
                              V := V + (if (Flag / 16) mod 2 = 1 then TF.Byte_At (F.Font, Pos)
                                        else -TF.Byte_At (F.Font, Pos));
                              Pos := Pos + 1;
                           elsif (Flag / 16) mod 2 = 0 then
                              V := V + I16 (F, Pos);
                              Pos := Pos + 2;
                           end if;
                           Points (K).X := V;
                           Points (K).On := Flag mod 2 = 1;
                        end;
                     end loop;
                     V := 0;
                     for K in 0 .. Count - 1 loop
                        declare
                           Flag : constant Natural := Flags (K);
                        begin
                           if (Flag / 4) mod 2 = 1 then
                              V := V + (if (Flag / 32) mod 2 = 1 then TF.Byte_At (F.Font, Pos)
                                        else -TF.Byte_At (F.Font, Pos));
                              Pos := Pos + 1;
                           elsif (Flag / 32) mod 2 = 0 then
                              V := V + I16 (F, Pos);
                              Pos := Pos + 2;
                           end if;
                           Points (K).Y := V;
                        end;
                     end loop;
                     --  Each contour: quadratic splines, a point midway
                     --  between two off-curve points implied.
                     declare
                        Start : Natural := 0;
                     begin
                        for C in 0 .. Contours - 1 loop
                           declare
                              Stop : constant Natural := Natural'Min (Count - 1, U16 (F, Ends_At + 2 * C));
                              N    : constant Integer := Stop - Start + 1;

                              function At_Index (K : Natural) return Point is
                                (Apply (T, (Real (Points (Start + K mod N).X), Real (Points (Start + K mod N).Y))));
                              function Is_On (K : Natural) return Boolean is (Points (Start + K mod N).On);

                              First_On : Integer := -1;
                              Begin_P  : Point;
                              Current  : Point;
                              Control  : Point;
                              Pending  : Boolean := False;

                              procedure Quad (Ctrl, To : Point) is
                              begin
                                 Curve_To (P, (Current.X + 2.0 / 3.0 * (Ctrl.X - Current.X),
                                               Current.Y + 2.0 / 3.0 * (Ctrl.Y - Current.Y)),
                                           (To.X + 2.0 / 3.0 * (Ctrl.X - To.X), To.Y + 2.0 / 3.0 * (Ctrl.Y - To.Y)),
                                           To);
                                 Current := To;
                              end Quad;
                           begin
                              if N >= 1 and then Stop >= Start then
                                 for K in 0 .. N - 1 loop
                                    if Is_On (K) then
                                       First_On := K;
                                       exit;
                                    end if;
                                 end loop;
                                 if First_On < 0 then
                                    --  All off-curve: start midway between
                                    --  the first two.
                                    Begin_P := ((At_Index (0).X + At_Index (1).X) / 2.0,
                                                (At_Index (0).Y + At_Index (1).Y) / 2.0);
                                    First_On := 0;
                                    Move_To (P, Begin_P);
                                    Current := Begin_P;
                                    Control := At_Index (1);
                                    Pending := True;
                                    for K in 2 .. N + 1 loop
                                       declare
                                          Q : constant Point := At_Index (K);
                                       begin
                                          Quad (Control, ((Control.X + Q.X) / 2.0, (Control.Y + Q.Y) / 2.0));
                                          Control := Q;
                                       end;
                                    end loop;
                                    Pending := False;
                                 else
                                    Begin_P := At_Index (First_On);
                                    Move_To (P, Begin_P);
                                    Current := Begin_P;
                                    for J in 1 .. N loop
                                       declare
                                          K : constant Natural := First_On + J;
                                          Q : constant Point := At_Index (K);
                                       begin
                                          if Is_On (K) then
                                             if Pending then
                                                Quad (Control, Q);
                                                Pending := False;
                                             elsif J < N then
                                                Line_To (P, Q);
                                                Current := Q;
                                             end if;
                                          elsif Pending then
                                             Quad (Control, ((Control.X + Q.X) / 2.0, (Control.Y + Q.Y) / 2.0));
                                             Control := Q;
                                          else
                                             Control := Q;
                                             Pending := True;
                                          end if;
                                       end;
                                    end loop;
                                    if Pending then
                                       Quad (Control, Begin_P);
                                    end if;
                                 end if;
                                 Close_Path (P);
                              end if;
                              Start := Stop + 1;
                           end;
                           exit when Start >= Count;
                        end loop;
                     end;
                  end;
               end;
            else
               --  A composite: its components, each placed and transformed.
               declare
                  Pos  : Natural := First + 10;
                  More : Boolean := True;
                  Components : Natural := 0;
               begin
                  while More and then Components < 64 loop
                     Components := Components + 1;
                     declare
                        Flags : constant Natural := U16 (F, Pos);
                        Index : constant Natural := U16 (F, Pos + 2);
                        DX, DY : Integer := 0;
                        A, B, C, D : Real := 1.0;
                        Is_XY : constant Boolean := (Flags / 2) mod 2 = 1;

                        function F2Dot14 (At_Offset : Natural) return Real is (Real (I16 (F, At_Offset)) / 16_384.0);
                     begin
                        B := 0.0;
                        C := 0.0;
                        Pos := Pos + 4;
                        if Flags mod 2 = 1 then
                           DX := I16 (F, Pos);
                           DY := I16 (F, Pos + 2);
                           Pos := Pos + 4;
                        else
                           DX := TF.Byte_At (F.Font, Pos);
                           DY := TF.Byte_At (F.Font, Pos + 1);
                           if DX >= 128 then
                              DX := DX - 256;
                           end if;
                           if DY >= 128 then
                              DY := DY - 256;
                           end if;
                           Pos := Pos + 2;
                        end if;
                        if not Is_XY then
                           --  Points matched rather than offsets: not placed.
                           DX := 0;
                           DY := 0;
                        end if;
                        if (Flags / 8) mod 2 = 1 then
                           A := F2Dot14 (Pos);
                           D := A;
                           Pos := Pos + 2;
                        elsif (Flags / 64) mod 2 = 1 then
                           A := F2Dot14 (Pos);
                           D := F2Dot14 (Pos + 2);
                           Pos := Pos + 4;
                        elsif (Flags / 128) mod 2 = 1 then
                           A := F2Dot14 (Pos);
                           B := F2Dot14 (Pos + 2);
                           C := F2Dot14 (Pos + 4);
                           D := F2Dot14 (Pos + 6);
                           Pos := Pos + 8;
                        end if;
                        Glyph_Outline (Index, T * (A, B, C, D, Real (DX), Real (DY)), Depth + 1);
                        More := (Flags / 32) mod 2 = 1;
                     end;
                  end loop;
               end;
            end if;
         end;
      end Glyph_Outline;

   begin
      if F.Is_Open then
         Glyph_Outline (Glyph, M, 0);
      end if;
   exception
      when others =>
         null;
   end Outline;

   overriding procedure Finalize (F : in out Face) is
   begin
      TF.Reset (F.Font);
      F.Is_Open := False;
   end Finalize;

end Imagelib.Codecs.SVG.Fonts;
