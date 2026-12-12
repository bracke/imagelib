with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Ordered_Maps;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Unchecked_Deallocation;

package body Imagelib.Codecs.SVG.Fonts is

   use Ada.Strings.Unbounded;
   use type Textrender.Fonts.Load_Result;
   use type Textrender.Fonts.Outline_Format;

   --  The largest font file read.
   Max_File : constant := 256 * 1024 * 1024;

   ---------------------------------------------------------------------------
   --  Bytes of an open face
   ---------------------------------------------------------------------------

   function U8 (F : Face; Offset : Natural) return Natural is
     (if Has (F, Offset, 1) then Textrender.Fonts.Byte_At (F.Font, Offset) else 0);

   function U16 (F : Face; Offset : Natural) return Natural is
     (if Has (F, Offset, 2) then Textrender.Fonts.U16 (F.Font, Offset) else 0);

   function I16 (F : Face; Offset : Natural) return Integer is
     (if U16 (F, Offset) >= 32_768 then U16 (F, Offset) - 65_536 else U16 (F, Offset));

   function U32 (F : Face; Offset : Natural) return Natural is
     (if U16 (F, Offset) >= 32_768 then 0 else U16 (F, Offset) * 65_536 + U16 (F, Offset + 2));

   function Table (F : Face; Tag : String) return Natural is
     (if F.Is_Open then Textrender.Fonts.Table_Offset (F.Font, Tag) else 0);

   ---------------------------------------------------------------------------
   --  Parts of font files, for the scan: a face's names and style, and its
   --  character map alone, read without reading the whole file
   ---------------------------------------------------------------------------

   type Font_Data is array (Natural range <>) of Byte;
   type Font_Data_Access is access Font_Data;

   procedure Free is new Ada.Unchecked_Deallocation (Font_Data, Font_Data_Access);

   --  Bytes of a file from an offset, as the file's own offsets count them.
   type Part is new Ada.Finalization.Limited_Controlled with record
      Data        : Font_Data_Access;
      --  The file offset of Data's first byte.
      Origin      : Natural := 0;
      --  The character map subtable chosen, for a part holding the map.
      Cmap_Sub    : Natural := 0;
      Cmap_Format : Natural := 0;
      Symbol      : Boolean := False;
   end record;

   overriding procedure Finalize (P : in out Part);

   overriding procedure Finalize (P : in out Part) is
   begin
      Free (P.Data);
   end Finalize;

   function Has (P : Part; Offset, Count : Natural) return Boolean is
     (P.Data /= null and then Offset >= P.Origin and then Offset - P.Origin <= P.Data'Length
      and then Count <= P.Data'Length - (Offset - P.Origin));

   function U8 (P : Part; Offset : Natural) return Natural is
     (if Has (P, Offset, 1) then Natural (P.Data (Offset - P.Origin)) else 0);

   function U16 (P : Part; Offset : Natural) return Natural is
     (if Has (P, Offset, 2) then Natural (P.Data (Offset - P.Origin)) * 256 + Natural (P.Data (Offset - P.Origin + 1))
      else 0);

   function U32 (P : Part; Offset : Natural) return Natural is
     (if U16 (P, Offset) >= 32_768 then 0 else U16 (P, Offset) * 65_536 + U16 (P, Offset + 2));

   --  Count bytes of a file from an offset, or null.
   function Load (Path : String; From : Natural; Count : Natural) return Font_Data_Access is
      use Ada.Streams;
      use Ada.Streams.Stream_IO;
      File  : File_Type;
      Into  : Font_Data_Access;
      Chunk : Stream_Element_Array (1 .. 65_536);
      Last  : Stream_Element_Offset;
      Pos   : Natural := 0;
      Size  : Natural;
      N     : Natural;
   begin
      Open (File, In_File, Path);
      Size := Natural (Stream_IO.Count'Min (Stream_IO.Size (File), Stream_IO.Count (Natural'Last)));
      if From >= Size then
         Close (File);
         return null;
      end if;
      N := Natural'Min (Count, Size - From);
      if N > Max_File then
         Close (File);
         return null;
      end if;
      Into := new Font_Data (0 .. N - 1);
      Set_Index (File, Positive_Count (From + 1));
      while Pos < N loop
         Read (File, Chunk (1 .. Stream_Element_Offset (Natural'Min (Chunk'Length, N - Pos))), Last);
         exit when Last < 1;
         Into (Pos .. Pos + Natural (Last) - 1) := Font_Data (Chunk (1 .. Last));
         Pos := Pos + Natural (Last);
      end loop;
      Close (File);
      if Pos < N then
         Free (Into);
      end if;
      return Into;
   exception
      when others =>
         if Is_Open (File) then
            Close (File);
         end if;
         Free (Into);
         return null;
   end Load;

   --  The offset and length of a table of the face that starts at Base.
   procedure Find_Table (P : Part; Base : Natural; Tag : String; Offset, Length : out Natural) is
      Count : constant Natural := Natural'Min (U16 (P, Base + 4), 512);
   begin
      Offset := 0;
      Length := 0;
      if Tag'Length /= 4 then
         return;
      end if;
      for I in 0 .. Count - 1 loop
         declare
            R : constant Natural := Base + 12 + 16 * I;
         begin
            exit when not Has (P, R, 16);
            if U8 (P, R) = Character'Pos (Tag (Tag'First))
              and then U8 (P, R + 1) = Character'Pos (Tag (Tag'First + 1))
              and then U8 (P, R + 2) = Character'Pos (Tag (Tag'First + 2))
              and then U8 (P, R + 3) = Character'Pos (Tag (Tag'First + 3))
            then
               Offset := U32 (P, R + 8);
               Length := U32 (P, R + 12);
               return;
            end if;
         end;
      end loop;
   end Find_Table;

   --  Where the Index'th face of a file starts, or Natural'Last when it has
   --  no such face.
   function Face_Base (P : Part; Index : Natural) return Natural is
   begin
      if U8 (P, 0) = Character'Pos ('t') and then U8 (P, 1) = Character'Pos ('t')
        and then U8 (P, 2) = Character'Pos ('c')
        and then U8 (P, 3) = Character'Pos ('f')
      then
         return (if Index < U32 (P, 8) then U32 (P, 12 + 4 * Index) else Natural'Last);
      end if;
      return (if Index = 0 then 0 else Natural'Last);
   end Face_Base;

   --  Choose the character map's subtable: Unicode full repertoire, then
   --  Unicode BMP, then a symbol map, then Macintosh Roman.
   procedure Choose_Map (P : in out Part; Cmap : Natural) is
      Count : constant Natural := Natural'Min (U16 (P, Cmap + 2), 256);
      Best  : Natural := Natural'Last;
   begin
      P.Cmap_Sub := 0;
      P.Cmap_Format := 0;
      P.Symbol := False;
      for I in 0 .. Count - 1 loop
         declare
            R        : constant Natural := Cmap + 4 + 8 * I;
            Platform : constant Natural := U16 (P, R);
            Encoding : constant Natural := U16 (P, R + 2);
            Sub      : constant Natural := Cmap + U32 (P, R + 4);
            Format   : constant Natural := U16 (P, Sub);
            Unicode  : constant Boolean := Platform = 0 or else (Platform = 3 and then Encoding in 1 | 10);
            Score    : Natural := Natural'Last;
         begin
            if Format = 12 and then Unicode then
               Score := 1;
            elsif Format in 4 | 6 and then Unicode then
               Score := 2;
            elsif Format in 0 | 4 | 6 | 12 and then Platform = 3 and then Encoding = 0 then
               Score := 3;
            elsif Format in 0 | 6 and then Platform = 1 and then Encoding = 0 then
               Score := 4;
            end if;
            if Score < Best then
               Best := Score;
               P.Cmap_Sub := Sub;
               P.Cmap_Format := Format;
               P.Symbol := Score = 3;
            end if;
         end;
      end loop;
   end Choose_Map;

   function Map_Lookup (P : Part; Code : Natural) return Natural is
      Sub : constant Natural := P.Cmap_Sub;
   begin
      case P.Cmap_Format is
         when 0 =>
            return (if Code < 256 then U8 (P, Sub + 6 + Code) else 0);
         when 4 =>
            if Code > 65_535 then
               return 0;
            end if;
            declare
               Seg_X2 : constant Natural := U16 (P, Sub + 6);
               Ends   : constant Natural := Sub + 14;
               Starts : constant Natural := Ends + Seg_X2 + 2;
               Deltas : constant Natural := Starts + Seg_X2;
               Ranges : constant Natural := Deltas + Seg_X2;
               Low    : Integer := 0;
               High   : Integer := Seg_X2 / 2 - 1;
            begin
               while Low < High loop
                  declare
                     Mid : constant Integer := (Low + High) / 2;
                  begin
                     if U16 (P, Ends + 2 * Mid) < Code then
                        Low := Mid + 1;
                     else
                        High := Mid;
                     end if;
                  end;
               end loop;
               if Low > High or else U16 (P, Ends + 2 * Low) < Code or else U16 (P, Starts + 2 * Low) > Code then
                  return 0;
               end if;
               declare
                  Start  : constant Natural := U16 (P, Starts + 2 * Low);
                  Delta_V : constant Natural := U16 (P, Deltas + 2 * Low);
                  Range_Offset : constant Natural := U16 (P, Ranges + 2 * Low);
                  G : Natural;
               begin
                  if Range_Offset = 0 then
                     return (Code + Delta_V) mod 65_536;
                  end if;
                  G := U16 (P, Ranges + 2 * Low + Range_Offset + 2 * (Code - Start));
                  return (if G = 0 then 0 else (G + Delta_V) mod 65_536);
               end;
            end;
         when 6 =>
            declare
               First : constant Natural := U16 (P, Sub + 6);
               Count : constant Natural := U16 (P, Sub + 8);
            begin
               return (if Code >= First and then Code - First < Count then U16 (P, Sub + 10 + 2 * (Code - First))
                       else 0);
            end;
         when 12 =>
            declare
               Groups : constant Natural := Natural'Min (U32 (P, Sub + 12), 1_000_000);
               Low    : Integer := 0;
               High   : Integer := Groups - 1;
            begin
               while Low <= High loop
                  declare
                     Mid   : constant Integer := (Low + High) / 2;
                     R     : constant Natural := Sub + 16 + 12 * Mid;
                     Start : constant Natural := U32 (P, R);
                     Stop  : constant Natural := U32 (P, R + 4);
                  begin
                     if Code < Start then
                        High := Mid - 1;
                     elsif Code > Stop then
                        Low := Mid + 1;
                     else
                        return U32 (P, R + 8) + (Code - Start);
                     end if;
                  end;
               end loop;
               return 0;
            end;
         when others =>
            return 0;
      end case;
   end Map_Lookup;

   --  Whether a part holding a character map maps a character.
   function Maps (P : Part; Code : Natural) return Boolean is
   begin
      return Code <= 16#10_FFFF#
        and then (Map_Lookup (P, Code) > 0
                  or else (P.Symbol and then Code < 256 and then Map_Lookup (P, Code + 16#F000#) > 0));
   exception
      when others =>
         return False;
   end Maps;

   ---------------------------------------------------------------------------
   --  Faces
   ---------------------------------------------------------------------------

   procedure Open (F : in out Face; Ref : Face_Ref; Ok : out Boolean) is
      use Textrender.Fonts;
      use type Ada.Directories.File_Size;
      Path : constant String := To_String (Ref.Path);
   begin
      Ok := False;
      Finalize (F);
      if Path = "" or else not Ada.Directories.Exists (Path) or else Ada.Directories.Size (Path) > Max_File
        or else Load (F.Font, Path, Ref.Index) /= Loaded
      then
         Reset (F.Font);
         return;
      end if;
      --  Outlines to draw, and a size of em they can be drawn at.
      if Outlines (F.Font) = No_Outlines or else Units_Per_Em (F.Font) not in 16 .. 16_384 then
         Reset (F.Font);
         return;
      end if;
      F.Upem := Units_Per_Em (F.Font);
      F.Glyphs := Num_Glyphs (F.Font);
      F.Gpos := Table_Offset (F.Font, "GPOS");
      F.Kern := Table_Offset (F.Font, "kern");
      F.Is_Open := True;
      Ok := True;
   exception
      when others =>
         Finalize (F);
         Ok := False;
   end Open;

   function Units_Per_Em (F : Face) return Positive is (F.Upem);

   function Glyph_Count (F : Face) return Natural is (F.Glyphs);

   function Glyph_Of (F : Face; Code : Natural) return Natural is
      G : Natural;
   begin
      if not F.Is_Open or else Code > 16#10_FFFF# then
         return 0;
      end if;
      return (if Textrender.Fonts.Glyph_Index_Of (F.Font, Code, G) and then G < F.Glyphs then G else 0);
   exception
      when others =>
         return 0;
   end Glyph_Of;

   function Advance (F : Face; Glyph : Natural) return Natural is
     (if F.Is_Open then Textrender.Fonts.Advance_Width (F.Font, Glyph) else 0);

   ---------------------------------------------------------------------------
   --  The catalogue of installed faces
   ---------------------------------------------------------------------------

   type Slant is (Slant_Upright, Slant_Italic, Slant_Oblique);

   type Face_Info is record
      Path   : Unbounded_String;
      Index  : Natural := 0;
      --  Its family names, folded (lower case, no blanks), each between
      --  bars: "|dejavusans|dejavusanscondensed|".
      Names  : Unbounded_String;
      Weight : Natural := 400;
      Width  : Natural := 5;
      Style  : Slant := Slant_Upright;
   end record;

   package Info_Vectors is new Ada.Containers.Vectors (Positive, Face_Info);
   package Ref_Maps is new Ada.Containers.Indefinite_Hashed_Maps (String, Face_Ref, Ada.Strings.Hash, "=");

   --  How many directory entries the scan visits, and how deep; how many
   --  faces of a collection it reads.
   Max_Entries     : constant := 50_000;
   Max_Depth       : constant := 8;
   Max_Collection  : constant := 64;
   --  How many faces a fallback search reads the character maps of.
   Max_Map_Reads   : constant := 400;
   --  The most fallback answers remembered.
   Max_Remembered  : constant := 4_096;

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

   --  How well a face meets a style: lower is better.
   function Style_Score (F : Face_Info; Weight : Positive; Italic : Boolean) return Natural is
      Style_Key : constant Natural :=
        (if Italic then
           (case F.Style is when Slant_Italic => 0, when Slant_Oblique => 1, when Slant_Upright => 2)
         else
           (case F.Style is when Slant_Upright => 0, when Slant_Oblique => 1, when Slant_Italic => 2));
   begin
      return abs (F.Width - 5) * 100_000 + Style_Key * 10_000 + Weight_Key (Weight, F.Weight);
   end Style_Score;

   protected Catalogue is
      --  Must_Scan True for the one caller that scans; others wait for it.
      entry Claim (Must_Scan : out Boolean);
      procedure Publish (Faces : Info_Vectors.Vector);
      function Pick (Family : String; Weight : Positive; Italic : Boolean) return Face_Ref;
      function Count return Natural;
      function Item (I : Positive) return Face_Info;
      function Recall (Key : String) return Face_Ref;
      procedure Remember (Key : String; Ref : Face_Ref);
   private
      Busy  : Boolean := False;
      Done  : Boolean := False;
      List  : Info_Vectors.Vector;
      Known : Ref_Maps.Map;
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

      function Pick (Family : String; Weight : Positive; Italic : Boolean) return Face_Ref is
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
                     Score : constant Natural := Style_Score (F, Weight, Italic);
                  begin
                     if Score < Best_Score then
                        Best := I;
                        Best_Score := Score;
                     end if;
                  end;
               end if;
            end;
         end loop;
         return (if Best = 0 then No_Face else (List (Best).Path, List (Best).Index));
      end Pick;

      function Count return Natural is (Natural (List.Length));

      function Item (I : Positive) return Face_Info is (List (I));

      function Recall (Key : String) return Face_Ref is
        (if Known.Contains (Key) then Known.Element (Key) else (Null_Unbounded_String, Natural'Last));

      procedure Remember (Key : String; Ref : Face_Ref) is
      begin
         if Natural (Known.Length) < Max_Remembered then
            Known.Include (Key, Ref);
         end if;
      end Remember;

   end Catalogue;

   --  Part of a file, its bytes starting at the part's offset.
   procedure Read_Part (Into : in out Part; Path : String; From, Count : Natural) is
   begin
      Free (Into.Data);
      Into.Data := Load (Path, From, Count);
      Into.Origin := From;
   end Read_Part;

   --  Read what the catalogue needs of each face of a font file with
   --  outlines: its names, weight, width and slant.
   procedure Read_Faces (Path : String; Faces : in out Info_Vectors.Vector) is
      type Tags is array (Positive range <>) of String (1 .. 4);
      Header : Part;
      Faces_In : Natural := 1;
   begin
      Read_Part (Header, Path, 0, 16);
      if U8 (Header, 0) = Character'Pos ('t') and then U8 (Header, 1) = Character'Pos ('t')
        and then U8 (Header, 2) = Character'Pos ('c') and then U8 (Header, 3) = Character'Pos ('f')
      then
         Faces_In := Natural'Min (U32 (Header, 8), Max_Collection);
         Read_Part (Header, Path, 0, 12 + 4 * Faces_In);
      end if;
      for Index in 0 .. Faces_In - 1 loop
         declare
            Base    : constant Natural := Face_Base (Header, Index);
            Dir     : Fonts.Part;
            Names   : Fonts.Part;
            Info    : Face_Info;
            Name_At, Name_Length, OS2_At, OS2_Length, Head_At, Unused : Natural;
            Outlines : Boolean := False;
         begin
            exit when Base = Natural'Last;
            Read_Part (Dir, Path, Base, 12);
            Read_Part (Dir, Path, Base, 12 + 16 * Natural'Min (U16 (Dir, Base + 4), 512));
            Find_Table (Dir, Base, "name", Name_At, Name_Length);
            Find_Table (Dir, Base, "OS/2", OS2_At, OS2_Length);
            Find_Table (Dir, Base, "head", Head_At, Unused);
            for Tag of Tags'["glyf", "CFF ", "CFF2"] loop
               declare
                  At_Offset, Length : Natural;
               begin
                  Find_Table (Dir, Base, Tag, At_Offset, Length);
                  Outlines := Outlines or else Length > 0;
               end;
            end loop;
            if Outlines and then Name_Length > 0 then
               --  The family names (1) and typographic family names (16).
               Read_Part (Names, Path, Name_At, Natural'Min (Name_Length, 262_144));
               declare
                  Count : constant Natural := U16 (Names, Name_At + 2);
                  Store : constant Natural := Name_At + U16 (Names, Name_At + 4);
               begin
                  Append (Info.Names, "|");
                  for I in 0 .. Natural'Min (Count, 4_096) - 1 loop
                     declare
                        R        : constant Natural := Name_At + 6 + 12 * I;
                        Platform : constant Natural := U16 (Names, R);
                        Encoding : constant Natural := U16 (Names, R + 2);
                        Id       : constant Natural := U16 (Names, R + 6);
                        Length   : constant Natural := U16 (Names, R + 8);
                        At_Text  : constant Natural := Store + U16 (Names, R + 10);
                        Wide     : constant Boolean :=
                          Platform = 0 or else (Platform = 3 and then Encoding in 0 | 1 | 10);
                        Name     : Unbounded_String;
                     begin
                        exit when not Has (Names, R, 12);
                        if Id in 1 | 16 and then (Wide or else (Platform = 1 and then Encoding = 0))
                          and then Has (Names, At_Text, Length)
                        then
                           if Wide then
                              for K in 0 .. Length / 2 - 1 loop
                                 declare
                                    C : constant Natural := U16 (Names, At_Text + 2 * K);
                                 begin
                                    Append (Name, (if C < 128 then Character'Val (C) else '?'));
                                 end;
                              end loop;
                           else
                              for K in 0 .. Length - 1 loop
                                 declare
                                    C : constant Natural := U8 (Names, At_Text + K);
                                 begin
                                    Append (Name, (if C < 128 then Character'Val (C) else '?'));
                                 end;
                              end loop;
                           end if;
                           declare
                              Key : constant String := Fold (To_String (Name));
                           begin
                              if Key'Length > 0
                                and then Ada.Strings.Unbounded.Index (Info.Names, "|" & Key & "|") = 0
                              then
                                 Append (Info.Names, Key & "|");
                              end if;
                           end;
                        end if;
                     end;
                  end loop;
               end;
               if OS2_Length >= 64 then
                  Read_Part (Names, Path, OS2_At, 64);
                  declare
                     Selection : constant Natural := U16 (Names, OS2_At + 62);
                  begin
                     Info.Weight := Natural'Max (1, Natural'Min (1_000, U16 (Names, OS2_At + 4)));
                     Info.Width := Natural'Max (1, Natural'Min (9, U16 (Names, OS2_At + 6)));
                     if Selection mod 2 = 1 then
                        Info.Style := Slant_Italic;
                     elsif (Selection / 512) mod 2 = 1 then
                        Info.Style := Slant_Oblique;
                     end if;
                  end;
               elsif Head_At > 0 then
                  Read_Part (Names, Path, Head_At, 54);
                  declare
                     Mac_Style : constant Natural := U16 (Names, Head_At + 44);
                  begin
                     if Mac_Style mod 2 = 1 then
                        Info.Weight := 700;
                     end if;
                     if (Mac_Style / 2) mod 2 = 1 then
                        Info.Style := Slant_Italic;
                     end if;
                  end;
               end if;
               if Length (Info.Names) > 1 then
                  Info.Path := To_Unbounded_String (Path);
                  Info.Index := Index;
                  Faces.Append (Info);
               end if;
            end if;
         end;
      end loop;
   exception
      when others =>
         null;
   end Read_Faces;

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
                  Read_Faces (Full_Name (Item), Faces);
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
      --  The user's fonts where fontconfig looks for them.
      if Data /= "" then
         Walk (Data & "/fonts", 0);
      elsif Home /= "" then
         Walk (Home & "/.local/share/fonts", 0);
      end if;
      if Home /= "" then
         Walk (Home & "/.fonts", 0);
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

   --  Call Each for every face a name list names, in order, the best of
   --  each family for the style; stop when it says so.
   procedure For_Each_Of
     (List : String; Weight : Positive; Italic : Boolean; Each : not null access procedure (Ref : Face_Ref;
                                                                                            Stop : out Boolean))
   is
      Start : Positive := List'First;
      Stop  : Boolean := False;
   begin
      for I in List'Range loop
         if List (I) = '|' then
            if I > Start then
               declare
                  Ref : constant Face_Ref := Catalogue.Pick (List (Start .. I - 1), Weight, Italic);
               begin
                  if Ref /= No_Face then
                     Each (Ref, Stop);
                     exit when Stop;
                  end if;
               end;
            end if;
            Start := I + 1;
         end if;
      end loop;
   end For_Each_Of;

   --  The first face of a name list that is installed.
   function First_Of (List : String; Weight : Positive; Italic : Boolean) return Face_Ref is
      Found : Face_Ref := No_Face;

      procedure Take (Ref : Face_Ref; Stop : out Boolean) is
      begin
         Found := Ref;
         Stop := True;
      end Take;
   begin
      For_Each_Of (List, Weight, Italic, Take'Access);
      return Found;
   end First_Of;

   --  The names of a family list, each as Candidates expands it.
   function Expanded (Families : String) return String is
      Result : Unbounded_String;
      First  : Positive := Families'First;
   begin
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
                  Append (Result, Candidates (Bare));
               end if;
            end;
            First := Comma + 1;
         end;
      end loop;
      return To_String (Result);
   end Expanded;

   function Find (Families : String; Weight : Positive; Italic : Boolean) return Face_Ref is
      Found : Face_Ref;
   begin
      Ensure_Scanned;
      Found := First_Of (Expanded (Families), Weight, Italic);
      --  Unknown families, as fontconfig has them: the default sans-serif.
      return (if Found /= No_Face then Found else First_Of (Sans, Weight, Italic));
   exception
      when others =>
         return No_Face;
   end Find;

   --  The fonts made for a character's script, as fontconfig's
   --  configuration prefers them.
   function Script_Fonts (Code : Natural; Serif : Boolean) return String is
   begin
      case Code is
         when 16#0600# .. 16#06FF# | 16#0750# .. 16#077F# | 16#0870# .. 16#08FF# | 16#FB50# .. 16#FDFF#
            | 16#FE70# .. 16#FEFF# =>
            return (if Serif then "notonaskharabic|notonaskharabicui|notoserifarabic|" else "")
              & "notosansarabicui|notosansarabic|notonaskharabicui|notonaskharabic|notokufiarabic|dejavusans|"
              & "kacstone|kacstbook|amiri|scheherazade|freeserif|";
         when 16#0590# .. 16#05FF# | 16#FB1D# .. 16#FB4F# =>
            return (if Serif then "notoserifhebrew|" else "")
              & "notosanshebrew|notoserifhebrew|dejavusans|freesans|culmus|";
         when 16#0900# .. 16#097F# =>
            return "notosansdevanagari|lohitdevanagari|freesans|";
         when 16#0E00# .. 16#0E7F# =>
            return "notosansthai|notosansthaiui|tlwgtypist|freeserif|";
         when 16#1100# .. 16#11FF# | 16#2E80# .. 16#9FFF# | 16#A960# .. 16#A97F# | 16#AC00# .. 16#D7FF#
            | 16#F900# .. 16#FAFF# | 16#FE30# .. 16#FE4F# | 16#FF00# .. 16#FFEF# | 16#20000# .. 16#3FFFF# =>
            return (if Serif then "notoserifcjkjp|notoserifcjksc|notoserifcjk|sourcehanserif|" else "")
              & "notosanscjkjp|notosanscjksc|notosanscjktc|notosanscjkkr|notosanscjkhk|notosanscjk|"
              & "sourcehansans|droidsansfallback|wenquanyizenhei|wenquanyimicrohei|";
         when others =>
            return "dejavusans|freesans|freeserif|";
      end case;
   end Script_Fonts;

   --  Whether a face's character map has a character, reading the map
   --  alone.
   function Covers (Ref : Face_Ref; Code : Natural) return Boolean is
      Path   : constant String := To_String (Ref.Path);
      Header : Part;
      Dir    : Part;
      Map    : Part;
      Base   : Natural;
      Cmap, Length : Natural;
   begin
      Read_Part (Header, Path, 0, 16);
      if U8 (Header, 0) = Character'Pos ('t') and then U8 (Header, 1) = Character'Pos ('t') then
         Read_Part (Header, Path, 0, 12 + 4 * Natural'Min (Ref.Index + 1, Max_Collection));
      end if;
      Base := Face_Base (Header, Ref.Index);
      if Base = Natural'Last then
         return False;
      end if;
      Read_Part (Dir, Path, Base, 12);
      Read_Part (Dir, Path, Base, 12 + 16 * Natural'Min (U16 (Dir, Base + 4), 512));
      Find_Table (Dir, Base, "cmap", Cmap, Length);
      if Length = 0 then
         return False;
      end if;
      Read_Part (Map, Path, Cmap, Natural'Min (Length, 16 * 1024 * 1024));
      Choose_Map (Map, Cmap);
      return Maps (Map, Code);
   exception
      when others =>
         return False;
   end Covers;

   --  The folded names of a family list, each followed by a bar, generic
   --  ones as written.
   function Expanded_Names (Families : String) return String is
      Result : Unbounded_String;
      First  : Positive := Families'First;
   begin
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
               if Bare in "serif" | "monospace" | "sans-serif" then
                  Append (Result, Bare & "|");
               elsif Bare'Length > 0 then
                  Append (Result, Fold (Bare) & "|");
               end if;
            end;
            First := Comma + 1;
         end;
      end loop;
      return To_String (Result);
   end Expanded_Names;

   --  Whether a bar-separated list of names (starting with a bar) has one
   --  of List's names.
   function Listed (Names, List : String) return Boolean is
      Start : Positive := List'First;
   begin
      for I in List'Range loop
         if List (I) = '|' then
            if I > Start and then Ada.Strings.Fixed.Index (Names, "|" & List (Start .. I - 1) & "|") > 0 then
               return True;
            end if;
            Start := I + 1;
         end if;
      end loop;
      return False;
   end Listed;

   --  The families fontconfig classifies as serif (45-latin.conf).
   Serif_Classified : constant String :=
     "dejavuserif|timesnewroman|liberationserif|tinos|nimbusroman|nimbusromanno9l|times|georgia|droidserif|"
     & "freeserif|bitstreamveraserif|c059|p052|urwbookman|centuryschoolbook|palatino|bookman|garamond|"
     & "cambria|caladea|";

   function Fallback (Families : String; Weight : Positive; Italic : Boolean; Code : Natural; Nth : Positive)
      return Face_Ref
   is
      Key   : constant String := Families & "|" & Weight'Image & Italic'Image & Code'Image & Nth'Image;
      Known : constant Face_Ref := Catalogue.Recall (Key);
      Found : Face_Ref := No_Face;
      Seen  : Natural := 0;
      Reads : Natural := 0;

      --  Count a face that has the character; stop at the Nth.
      procedure Try (Ref : Face_Ref; Stop : out Boolean) is
      begin
         Stop := False;
         if Reads >= Max_Map_Reads then
            Stop := True;
            return;
         end if;
         Reads := Reads + 1;
         if Covers (Ref, Code) then
            Seen := Seen + 1;
            if Seen = Nth then
               Found := Ref;
               Stop := True;
            end if;
         end if;
      end Try;

      --  The generic family a list falls back on, as fontconfig's
      --  configuration has it: the generic named, or the one of a family
      --  it classifies; sans-serif for the rest (Noto Serif among them).
      Folded_List : constant String := "|" & Expanded_Names (Families);
      Generic_List : constant String :=
        (if Ada.Strings.Fixed.Index (Folded_List, "|monospace|") > 0 or else Listed (Folded_List, Mono) then Mono
         elsif Ada.Strings.Fixed.Index (Folded_List, "|serif|") > 0 or else Listed (Folded_List, Serif_Classified)
         then Serif
         else Sans);
      Stop : Boolean := False;
   begin
      if Known.Index /= Natural'Last then
         return Known;
      end if;
      Ensure_Scanned;
      if Nth > Max_Fallbacks then
         return No_Face;
      end if;
      --  The same face may come up under several names: each counts once,
      --  as the first list it is met in has it.
      declare
         Tried : Ref_Maps.Map;

         procedure Once (Ref : Face_Ref; Stop : out Boolean) is
            Id : constant String := To_String (Ref.Path) & Ref.Index'Image;
         begin
            Stop := False;
            if not Tried.Contains (Id) then
               Tried.Insert (Id, Ref);
               Try (Ref, Stop);
            end if;
         end Once;
         --  The first installed name of a list.
         function Primary (List : String) return String is
            Start : Positive := List'First;
         begin
            for I in List'Range loop
               if List (I) = '|' then
                  if I > Start and then Catalogue.Pick (List (Start .. I - 1), Weight, Italic) /= No_Face then
                     return List (Start .. I - 1);
                  end if;
                  Start := I + 1;
               end if;
            end loop;
            return "";
         end Primary;

         --  A family's sub-families (Noto Sans: Noto Sans Arabic UI, Noto
         --  Sans Hebrew and so on), alphabetically, as fontconfig's Noto
         --  configuration lists them after it: each family's best face.
         procedure Siblings (Name : String) is
            type Choice is record
               Item  : Positive;
               Score : Natural;
            end record;
            package Choice_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Choice);
            Families_Of : Choice_Maps.Map;
         begin
            if Name = "" then
               return;
            end if;
            for I in 1 .. Catalogue.Count loop
               declare
                  Info  : constant Face_Info := Catalogue.Item (I);
                  Names : constant String := To_String (Info.Names);
                  At_N  : constant Natural := Ada.Strings.Fixed.Index (Names, "|" & Name);
               begin
                  if At_N > 0 then
                     declare
                        Stop_At : constant Natural :=
                          Ada.Strings.Fixed.Index (Names (At_N + 1 .. Names'Last), "|");
                        Family  : constant String :=
                          Names (At_N + 1 .. (if Stop_At = 0 then Names'Last else Stop_At - 1));
                        Score   : constant Natural := Style_Score (Info, Weight, Italic);
                     begin
                        --  CJK families are configured apart, after the others.
                        if Family'Length > Name'Length and then Ada.Strings.Fixed.Index (Family, "cjk") = 0
                          and then (not Families_Of.Contains (Family) or else Families_Of (Family).Score > Score)
                        then
                           Families_Of.Include (Family, (I, Score));
                        end if;
                     end;
                  end if;
               end;
            end loop;
            --  The families whose best face meets the style best first
            --  (as fontconfig weighs style over these weakly bound
            --  families), then by name.
            declare
               package Order_Maps is new Ada.Containers.Indefinite_Ordered_Maps (String, Positive);
               Order : Order_Maps.Map;
            begin
               for Position in Families_Of.Iterate loop
                  declare
                     C      : constant Choice := Choice_Maps.Element (Position);
                     Key    : constant String := C.Score'Image;
                     Family : constant String := Choice_Maps.Key (Position);
                     --  A UI variant just before its family, as the
                     --  distributions' configurations list them.
                     UI     : constant Boolean :=
                       Family'Length > 2 and then Family (Family'Last - 1 .. Family'Last) = "ui";
                     Name   : constant String :=
                       (if UI then Family (Family'First .. Family'Last - 2) & "0" else Family & "1");
                  begin
                     Order.Include ([1 .. 12 - Key'Length => '0'] & Key & "|" & Name, C.Item);
                  end;
               end loop;
               for Item of Order loop
                  declare
                     Info : constant Face_Info := Catalogue.Item (Item);
                  begin
                     Once ((Info.Path, Info.Index), Stop);
                     exit when Stop;
                  end;
               end loop;
            end;
         end Siblings;

         List_Primary    : constant String := Primary (Expanded (Families));
         Generic_Primary : constant String := Primary (Generic_List);
      begin
         if List_Primary /= "" then
            Once (Catalogue.Pick (List_Primary, Weight, Italic), Stop);
            --  A generic family's sub-families come straight after it.
            if Found = No_Face and then List_Primary = Generic_Primary then
               Siblings (List_Primary);
            end if;
         end if;
         if Found = No_Face then
            For_Each_Of (Expanded (Families), Weight, Italic, Once'Access);
         end if;
         if Found = No_Face and then Generic_Primary /= "" and then Reads < Max_Map_Reads then
            Once (Catalogue.Pick (Generic_Primary, Weight, Italic), Stop);
            if Found = No_Face then
               Siblings (Generic_Primary);
            end if;
         end if;
         if Found = No_Face and then Reads < Max_Map_Reads then
            For_Each_Of (Generic_List & Script_Fonts (Code, Generic_List = Serif), Weight, Italic, Once'Access);
         end if;
         --  Then every face, the nearest in style first.
         if Found = No_Face and then Reads < Max_Map_Reads then
            declare
               type Entry_Score is record
                  Score : Natural;
                  Item  : Positive;
               end record;
               package Score_Vectors is new Ada.Containers.Vectors (Positive, Entry_Score);
               function Less (L, R : Entry_Score) return Boolean is
                 (L.Score < R.Score or else (L.Score = R.Score and then L.Item < R.Item));
               package Sorting is new Score_Vectors.Generic_Sorting (Less);
               Order : Score_Vectors.Vector;
            begin
               for I in 1 .. Catalogue.Count loop
                  Order.Append (Entry_Score'(Style_Score (Catalogue.Item (I), Weight, Italic), I));
               end loop;
               Sorting.Sort (Order);
               for E of Order loop
                  declare
                     Info : constant Face_Info := Catalogue.Item (E.Item);
                  begin
                     Once ((Info.Path, Info.Index), Stop);
                     exit when Stop;
                  end;
               end loop;
            end;
         end if;
      end;
      Catalogue.Remember (Key, Found);
      return Found;
   exception
      when others =>
         return No_Face;
   end Fallback;

   ---------------------------------------------------------------------------
   --  Layout tables: kerning
   ---------------------------------------------------------------------------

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
                  if Has (F, R, 6) and then U8 (F, R) = Character'Pos ('k')
                    and then U8 (F, R + 1) = Character'Pos ('e')
                    and then U8 (F, R + 2) = Character'Pos ('r')
                    and then U8 (F, R + 3) = Character'Pos ('n')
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

   ---------------------------------------------------------------------------
   --  Outlines
   ---------------------------------------------------------------------------

   procedure Outline (F : Face; Glyph : Natural; M : Matrix; P : in out Path; Budget : in out Natural) is
      use Textrender.Fonts;

      --  Where the outline is, for a quadratic's cubic.
      Current : Point;

      procedure Each (Segment : Outline_Segment) is
         To : constant Point := (Segment.To.X, Segment.To.Y);
      begin
         case Segment.Kind is
            when Move_To =>
               Move_To (P, To);
               Current := To;
            when Line_To =>
               Line_To (P, To);
               Current := To;
            when Quadratic_To =>
               --  The cubic drawing the same curve.
               declare
                  Ctrl : constant Point := (Segment.Control_1.X, Segment.Control_1.Y);
               begin
                  Curve_To (P, (Current.X + 2.0 / 3.0 * (Ctrl.X - Current.X),
                                Current.Y + 2.0 / 3.0 * (Ctrl.Y - Current.Y)),
                            (To.X + 2.0 / 3.0 * (Ctrl.X - To.X), To.Y + 2.0 / 3.0 * (Ctrl.Y - To.Y)),
                            To);
               end;
               Current := To;
            when Cubic_To =>
               Curve_To (P, (Segment.Control_1.X, Segment.Control_1.Y), (Segment.Control_2.X, Segment.Control_2.Y),
                         To);
               Current := To;
            when Close_Path =>
               Close_Path (P);
         end case;
      end Each;
   begin
      if F.Is_Open then
         Glyph_Outline (F.Font, Glyph, Budget, Each'Access, (M.A, M.B, M.C, M.D, M.E, M.F));
      end if;
   exception
      when others =>
         null;
   end Outline;

   overriding procedure Finalize (F : in out Face) is
   begin
      Textrender.Fonts.Reset (F.Font);
      F.Is_Open := False;
   end Finalize;

end Imagelib.Codecs.SVG.Fonts;
