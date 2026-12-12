with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Directories;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Unchecked_Deallocation;

with Imagelib.Codecs.SVG.Font_Config;
with Imagelib.Codecs.SVG.Languages;

package body Imagelib.Codecs.SVG.Fonts is

   use Ada.Strings.Unbounded;
   use type Textrender.Fonts.Load_Result;
   use type Textrender.Fonts.Outline_Format;
   use type Languages.Language;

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
      --  The CJK language its code pages name alone.
      Exclusive   : Languages.Language := Languages.No_Language;
      --  The languages it supports, once its character map is read.
      Langs       : Languages.Language_Set := Languages.No_Languages;
      Langs_Known : Boolean := False;
      --  Its revision (head's fontRevision), which fontconfig prefers the
      --  higher of when all else is equal.
      Version     : Natural := 0;
   end record;

   package Info_Vectors is new Ada.Containers.Vectors (Positive, Face_Info);
   package Ref_Maps is new Ada.Containers.Indefinite_Hashed_Maps (String, Face_Ref, Ada.Strings.Hash, "=");
   package Index_Vectors is new Ada.Containers.Vectors (Positive, Positive);
   package Order_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Index_Vectors.Vector, Ada.Strings.Hash, "=", Index_Vectors."=");

   --  How many directory entries the scan visits, and how deep; how many
   --  faces of a collection it reads.
   Max_Entries     : constant := 50_000;
   Max_Depth       : constant := 8;
   Max_Collection  : constant := 64;
   --  How many faces a fallback search reads the character maps of.
   Max_Map_Reads   : constant := 400;
   --  The most fallback answers remembered.
   Max_Remembered  : constant := 4_096;
   --  The most font orders remembered.
   Max_Orders      : constant := 256;
   --  How many faces an order reads the character maps of, for the
   --  languages they support.
   Max_Language_Reads : constant := 4_000;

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

   --  An OpenType weight (usWeightClass, CSS font-weight) on fontconfig's
   --  scale, in tenths, as FcWeightFromOpenTypeDouble maps it.
   function Fontconfig_Weight (Weight : Natural) return Natural is
      type Point is record
         Open_Type, Fontconfig : Natural;
      end record;
      Map : constant array (Positive range <>) of Point :=
        [(0, 0), (100, 0), (200, 400), (300, 500), (350, 550), (380, 750), (400, 800), (500, 1_000), (600, 1_800),
         (700, 2_000), (800, 2_050), (900, 2_100), (1_000, 2_150)];
   begin
      for I in Map'First + 1 .. Map'Last loop
         if Weight <= Map (I).Open_Type then
            return Map (I - 1).Fontconfig
              + (Map (I).Fontconfig - Map (I - 1).Fontconfig) * (Weight - Map (I - 1).Open_Type)
                / (Map (I).Open_Type - Map (I - 1).Open_Type);
         end if;
      end loop;
      return 2_150;
   end Fontconfig_Weight;

   --  How well a face meets a style, as fontconfig weighs it: the slant
   --  (italic 100, oblique 110, roman 0) first, then the weight, then the
   --  width, each by its distance on fontconfig's scales; lower is better.
   function Style_Score (F : Face_Info; Weight : Positive; Italic : Boolean) return Natural is
      Widths : constant array (1 .. 9) of Natural := [500, 625, 750, 875, 1_000, 1_125, 1_250, 1_500, 2_000];
      Slant_Value : constant Natural :=
        (case F.Style is when Slant_Upright => 0, when Slant_Italic => 100, when Slant_Oblique => 110);
   begin
      return abs (Slant_Value - (if Italic then 100 else 0)) * 10_000_000
        + abs (Fontconfig_Weight (F.Weight) - Fontconfig_Weight (Weight)) * 1_000
        + abs (Widths (Natural'Max (1, Natural'Min (9, F.Width))) - 1_000);
   end Style_Score;

   protected Catalogue is
      --  Must_Scan True for the one caller that scans; others wait for it.
      entry Claim (Must_Scan : out Boolean);
      procedure Publish (Faces : Info_Vectors.Vector; Config : Font_Config.Configuration);
      function Count return Natural;
      function Item (I : Positive) return Face_Info;
      --  A pattern as the configuration substitutes it.
      function Substituted (P : Font_Config.Pattern) return Font_Config.Pattern;
      procedure Set_Languages (I : Positive; Langs : Languages.Language_Set);
      function Recall (Key : String) return Face_Ref;
      procedure Remember (Key : String; Ref : Face_Ref);
      function Has_Order (Key : String) return Boolean;
      function Recall_Order (Key : String) return Index_Vectors.Vector;
      procedure Remember_Order (Key : String; Order : Index_Vectors.Vector);
   private
      Busy   : Boolean := False;
      Done   : Boolean := False;
      List   : Info_Vectors.Vector;
      Rules  : Font_Config.Configuration;
      Known  : Ref_Maps.Map;
      Orders : Order_Maps.Map;
   end Catalogue;

   protected body Catalogue is

      entry Claim (Must_Scan : out Boolean) when not Busy is
      begin
         Must_Scan := not Done;
         Busy := not Done;
      end Claim;

      procedure Publish (Faces : Info_Vectors.Vector; Config : Font_Config.Configuration) is
      begin
         List := Faces;
         Rules := Config;
         Done := True;
         Busy := False;
      end Publish;

      function Count return Natural is (Natural (List.Length));

      function Item (I : Positive) return Face_Info is (List (I));

      function Substituted (P : Font_Config.Pattern) return Font_Config.Pattern is
         Result : Font_Config.Pattern := P;
      begin
         Font_Config.Substitute (Rules, Result);
         return Result;
      end Substituted;

      procedure Set_Languages (I : Positive; Langs : Languages.Language_Set) is
      begin
         List (I).Langs := Langs;
         List (I).Langs_Known := True;
      end Set_Languages;

      function Recall (Key : String) return Face_Ref is
        (if Known.Contains (Key) then Known.Element (Key) else (Null_Unbounded_String, Natural'Last));

      procedure Remember (Key : String; Ref : Face_Ref) is
      begin
         if Natural (Known.Length) < Max_Remembered then
            Known.Include (Key, Ref);
         end if;
      end Remember;

      function Has_Order (Key : String) return Boolean is (Orders.Contains (Key));

      function Recall_Order (Key : String) return Index_Vectors.Vector is (Orders.Element (Key));

      procedure Remember_Order (Key : String; Order : Index_Vectors.Vector) is
      begin
         if Natural (Orders.Length) < Max_Orders then
            Orders.Include (Key, Order);
         end if;
      end Remember_Order;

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
                              --  UTF-16 as UTF-8 (a lone surrogate left out).
                              for K in 0 .. Length / 2 - 1 loop
                                 declare
                                    C : constant Natural := U16 (Names, At_Text + 2 * K);
                                 begin
                                    if C < 16#80# then
                                       Append (Name, Character'Val (C));
                                    elsif C < 16#800# then
                                       Append (Name, Character'Val (16#C0# + C / 64));
                                       Append (Name, Character'Val (16#80# + C mod 64));
                                    elsif C not in 16#D800# .. 16#DFFF# then
                                       Append (Name, Character'Val (16#E0# + C / 4096));
                                       Append (Name, Character'Val (16#80# + (C / 64) mod 64));
                                       Append (Name, Character'Val (16#80# + C mod 64));
                                    end if;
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
                  Read_Part (Names, Path, OS2_At, Natural'Min (OS2_Length, 86));
                  declare
                     Selection : constant Natural := U16 (Names, OS2_At + 62);
                  begin
                     --  The code pages (version 1 on), for the CJK language
                     --  they may name alone.
                     if OS2_Length >= 86 and then U16 (Names, OS2_At) >= 1 then
                        Info.Exclusive := Languages.Exclusive_Of (U16 (Names, OS2_At + 78));
                     end if;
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
               if Head_At > 0 then
                  Read_Part (Names, Path, Head_At, 8);
                  Info.Version := U32 (Names, Head_At + 4);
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

   --  Scan the font directories as fontconfig does: each directory's
   --  entries in name order, its subdirectories after every directory
   --  listed before them (breadth first), each directory once.
   procedure Scan (Directories : Font_Config.String_Vectors.Vector; Faces : in out Info_Vectors.Vector) is
      use Ada.Directories;

      type Pending is record
         Path  : Unbounded_String;
         Depth : Natural;
      end record;
      package Pending_Vectors is new Ada.Containers.Vectors (Positive, Pending);
      package Name_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);
      package Name_Sorting is new Name_Vectors.Generic_Sorting;

      Queue   : Pending_Vectors.Vector;
      Seen    : Ref_Maps.Map;
      Next    : Positive := 1;
      Visited : Natural := 0;

      function Is_Font (Name : String) return Boolean is
         Lower : constant String := Ada.Characters.Handling.To_Lower (Name);
      begin
         return Lower'Length > 4
           and then Lower (Lower'Last - 3 .. Lower'Last) in ".ttf" | ".otf" | ".ttc" | ".otc";
      end Is_Font;

      procedure Add (Dir : String; Depth : Natural) is
      begin
         if Depth <= Max_Depth and then Dir /= "" and then Exists (Dir) and then Kind (Dir) = Directory
           and then not Seen.Contains (Full_Name (Dir))
         then
            Seen.Insert (Full_Name (Dir), No_Face);
            Queue.Append (Pending'(To_Unbounded_String (Full_Name (Dir)), Depth));
         end if;
      exception
         when others =>
            null;
      end Add;

      procedure Walk (Dir : String; Depth : Natural) is
         Search : Search_Type;
         Item   : Directory_Entry_Type;
         Files  : Name_Vectors.Vector;
         Subdirectories : Name_Vectors.Vector;
      begin
         Start_Search (Search, Dir, "", [Directory => True, Ordinary_File => True, Special_File => False]);
         while More_Entries (Search) and then Visited < Max_Entries loop
            Get_Next_Entry (Search, Item);
            Visited := Visited + 1;
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Kind (Item) = Directory then
                  if Name /= "." and then Name /= ".." then
                     Subdirectories.Append (Full_Name (Item));
                  end if;
               elsif Is_Font (Name) then
                  Files.Append (Full_Name (Item));
               end if;
            exception
               when others =>
                  null;
            end;
         end loop;
         End_Search (Search);
         Name_Sorting.Sort (Files);
         Name_Sorting.Sort (Subdirectories);
         for File of Files loop
            Read_Faces (File, Faces);
         end loop;
         for Subdirectory of Subdirectories loop
            Add (Subdirectory, Depth + 1);
         end loop;
      exception
         when others =>
            null;
      end Walk;
   begin
      for Dir of Directories loop
         Add (Dir, 0);
      end loop;
      while Next <= Queue.Last_Index and then Visited < Max_Entries loop
         declare
            --  Copied, as walking it adds to the queue.
            Item : constant Pending := Queue.Element (Next);
         begin
            Walk (To_String (Item.Path), Item.Depth);
         end;
         Next := Next + 1;
      end loop;
   end Scan;

   procedure Ensure_Scanned is
      Must   : Boolean;
      Faces  : Info_Vectors.Vector;
      Config : Font_Config.Configuration;
   begin
      Catalogue.Claim (Must);
      if Must then
         begin
            Font_Config.Load (Config, Font_Config.Main_File);
            if not Font_Config.Found (Config) then
               Font_Config.Load_Built_In (Config);
            end if;
            Scan (Font_Config.Directories (Config), Faces);
         exception
            when others =>
               null;
         end;
         Catalogue.Publish (Faces, Config);
      end if;
   end Ensure_Scanned;

   --  A face's character map, read alone.
   procedure Read_Map (Ref : Face_Ref; Map : in out Part; Ok : out Boolean) is
      Path   : constant String := To_String (Ref.Path);
      Header : Part;
      Dir    : Part;
      Base   : Natural;
      Cmap, Length : Natural;
   begin
      Ok := False;
      Read_Part (Header, Path, 0, 16);
      if U8 (Header, 0) = Character'Pos ('t') and then U8 (Header, 1) = Character'Pos ('t') then
         Read_Part (Header, Path, 0, 12 + 4 * Natural'Min (Ref.Index + 1, Max_Collection));
      end if;
      Base := Face_Base (Header, Ref.Index);
      if Base = Natural'Last then
         return;
      end if;
      Read_Part (Dir, Path, Base, 12);
      Read_Part (Dir, Path, Base, 12 + 16 * Natural'Min (U16 (Dir, Base + 4), 512));
      Find_Table (Dir, Base, "cmap", Cmap, Length);
      if Length = 0 then
         return;
      end if;
      Read_Part (Map, Path, Cmap, Natural'Min (Length, 16 * 1024 * 1024));
      Choose_Map (Map, Cmap);
      Ok := True;
   exception
      when others =>
         Ok := False;
   end Read_Map;

   --  Whether a face's character map has a character.
   function Covers (Ref : Face_Ref; Code : Natural) return Boolean is
      Map : Part;
      Ok  : Boolean;
   begin
      Read_Map (Ref, Map, Ok);
      return Ok and then Maps (Map, Code);
   exception
      when others =>
         return False;
   end Covers;

   --  The languages a face supports, from its character map.
   function Languages_Of (Info : Face_Info) return Languages.Language_Set is
      Map : Part;
      Ok  : Boolean;

      function Has (Code : Natural) return Boolean is (Maps (Map, Code));
   begin
      Read_Map ((Info.Path, Info.Index), Map, Ok);
      return (if Ok then Languages.Supported (Has'Access, Info.Exclusive) else Languages.No_Languages);
   exception
      when others =>
         return Languages.No_Languages;
   end Languages_Of;

   --  The most languages of a pattern weighed.
   Max_Pattern_Languages : constant := 16;

   --  Every face, in the order fontconfig's FcFontSort gives for a pattern
   --  of a family list, a style and a language (with the languages
   --  fontconfig adds), substituted by the configuration's rules: first the
   --  faces of the families bound strongly, by their place in the list;
   --  then, for each of the pattern's languages, the first face that
   --  supports it, in the order of the language's place, family and style
   --  (FcFontSetSort lets one face satisfy a language, and weighs the
   --  others' languages no more); then the rest by their families' places
   --  in the weakly bound list; each of these by style, then as scanned.
   function Order (Families : String; Weight : Positive; Italic : Boolean; Language : String)
     return Index_Vectors.Vector
   is
      Key  : constant String := Families & "|" & Weight'Image & Italic'Image & "|" & Language;
      None : constant Natural := Natural'Last;
      P    : Font_Config.Pattern;
   begin
      if Catalogue.Has_Order (Key) then
         return Catalogue.Recall_Order (Key);
      end if;
      --  The family list, bound strongly, and the languages.
      declare
         First : Positive := Families'First;
      begin
         while First <= Families'Last loop
            declare
               Comma : Natural := Ada.Strings.Fixed.Index (Families (First .. Families'Last), ",");
            begin
               if Comma = 0 then
                  Comma := Families'Last + 1;
               end if;
               declare
                  Name : constant String := Ada.Strings.Fixed.Trim (Families (First .. Comma - 1), Ada.Strings.Both);
                  Bare : constant String :=
                    (if Name'Length >= 2 and then Name (Name'First) in '"' | ''' then
                        Name (Name'First + 1 .. Name'Last - 1) else Name);
               begin
                  if Bare'Length > 0 and then Natural (P.Families.Length) < Font_Config.Max_Values then
                     P.Families.Append (Font_Config.Value'(To_Unbounded_String (Bare), True));
                  end if;
               end;
               First := Comma + 1;
            end;
         end loop;
      end;
      P.Languages.Append (Font_Config.Value'(To_Unbounded_String (Language), True));
      declare
         Added : constant String := Languages.Configured_Languages;
         First : Positive := Added'First;
      begin
         for I in Added'Range loop
            if Added (I) = ':' or else I = Added'Last then
               declare
                  Tag : constant String := Added (First .. (if Added (I) = ':' then I - 1 else I));
               begin
                  if Tag /= "" then
                     P.Languages.Append (Font_Config.Value'(To_Unbounded_String (Tag), False));
                  end if;
               end;
               First := I + 1;
            end if;
         end loop;
      end;
      P := Catalogue.Substituted (P);

      declare
         type Position is record
            Strong, Weak : Natural := None;
         end record;
         package Position_Maps is new Ada.Containers.Indefinite_Hashed_Maps
           (String, Position, Ada.Strings.Hash, "=");

         type Face_Key is record
            Strong, Weak, Style : Natural := None;
            Version             : Natural := 0;
            --  The language score before and after the languages are
            --  satisfied.
            Level, Score        : Natural := 10_000;
            Read                : Boolean := False;
            Langs               : Languages.Language_Set := Languages.No_Languages;
         end record;

         Count     : constant Natural := Catalogue.Count;
         Positions : Position_Maps.Map;
         Keys      : array (1 .. Count) of Face_Key;
         Wanted    : array (1 .. Max_Pattern_Languages) of Languages.Language := [others => Languages.No_Language];
         Exact     : array (1 .. Max_Pattern_Languages) of Boolean := [others => True];
         Satisfied : array (1 .. Max_Pattern_Languages) of Boolean := [others => True];
         Reads     : Natural := 0;
         Result    : Index_Vectors.Vector;

         --  The languages a face supports, read once.
         procedure Ensure_Languages (I : Positive) is
            Info : Face_Info;
         begin
            if Keys (I).Read then
               return;
            end if;
            Keys (I).Read := True;
            Info := Catalogue.Item (I);
            if Info.Langs_Known then
               Keys (I).Langs := Info.Langs;
            elsif Reads < Max_Language_Reads then
               Reads := Reads + 1;
               Keys (I).Langs := Languages_Of (Info);
               Catalogue.Set_Languages (I, Keys (I).Langs);
            end if;
            Keys (I).Level := 2_000;
            for J in Wanted'Range loop
               if Wanted (J) /= Languages.No_Language and then Keys (I).Langs (Wanted (J)) then
                  Keys (I).Level := Natural'Min (Keys (I).Level, (if Exact (J) then 0 else 1_000) + 100 * (J - 1));
               end if;
            end loop;
         end Ensure_Languages;

         function Before_Base (L, R : Positive) return Boolean is
           (Keys (L).Strong < Keys (R).Strong
            or else (Keys (L).Strong = Keys (R).Strong
                     and then (Keys (L).Weak < Keys (R).Weak
                               or else (Keys (L).Weak = Keys (R).Weak
                                        and then (Keys (L).Style < Keys (R).Style
                                                  or else (Keys (L).Style = Keys (R).Style
                                                           and then (Keys (L).Version > Keys (R).Version
                                                                     or else (Keys (L).Version = Keys (R).Version
                                                                              and then L < R))))))));

         function Before_Final (L, R : Positive) return Boolean is
           (Keys (L).Strong < Keys (R).Strong
            or else (Keys (L).Strong = Keys (R).Strong
                     and then (Keys (L).Score < Keys (R).Score
                               or else (Keys (L).Score = Keys (R).Score and then Before_Base (L, R)))));

         package Base_Sorting is new Index_Vectors.Generic_Sorting (Before_Base);
         package Final_Sorting is new Index_Vectors.Generic_Sorting (Before_Final);

         function All_Satisfied return Boolean is (for all S of Satisfied => S);
      begin
         --  Each family's first places among the strong and the weak values.
         for I in 1 .. P.Families.Last_Index loop
            declare
               Name : constant String := Fold (To_String (P.Families (I).Text));
               Pos  : Position := (if Positions.Contains (Name) then Positions.Element (Name) else (None, None));
            begin
               if P.Families (I).Strong then
                  Pos.Strong := Natural'Min (Pos.Strong, I);
               else
                  Pos.Weak := Natural'Min (Pos.Weak, I);
               end if;
               Positions.Include (Name, Pos);
            end;
         end loop;
         for J in 1 .. Natural'Min (P.Languages.Last_Index, Max_Pattern_Languages) loop
            Languages.Lookup (To_String (P.Languages (J).Text), Wanted (J), Exact (J));
            Satisfied (J) := Wanted (J) = Languages.No_Language;
         end loop;
         for I in Keys'Range loop
            declare
               Info  : constant Face_Info := Catalogue.Item (I);
               Names : constant String := To_String (Info.Names);
               Start : Positive := Names'First + 1;
            begin
               Keys (I).Style := Style_Score (Info, Weight, Italic);
               Keys (I).Version := Info.Version;
               for K in Start .. Names'Last loop
                  if Names (K) = '|' then
                     if K > Start and then Positions.Contains (Names (Start .. K - 1)) then
                        declare
                           Pos : constant Position := Positions.Element (Names (Start .. K - 1));
                        begin
                           Keys (I).Strong := Natural'Min (Keys (I).Strong, Pos.Strong);
                           Keys (I).Weak := Natural'Min (Keys (I).Weak, Pos.Weak);
                        end;
                     end if;
                     Start := K + 1;
                  end if;
               end loop;
               Result.Append (I);
            end;
         end loop;
         Base_Sorting.Sort (Result);
         --  The faces that satisfy the languages: in each group of equal
         --  strong place, the faces in the order of their language score
         --  (a pass for each score a language can give, read lazily), the
         --  first that supports a language still unsatisfied satisfying it.
         declare
            Group : Positive := 1;
         begin
            while Group <= Result.Last_Index and then not All_Satisfied loop
               declare
                  Last : Positive := Group;
               begin
                  while Last < Result.Last_Index and then Keys (Result (Last + 1)).Strong = Keys (Result (Group)).Strong
                  loop
                     Last := Last + 1;
                  end loop;
                  Levels :
                  for Territory in Boolean loop
                     for J in Wanted'Range loop
                        for K in Group .. Last loop
                           exit Levels when All_Satisfied;
                           declare
                              I : constant Positive := Result (K);
                           begin
                              Ensure_Languages (I);
                              if Keys (I).Level = (if Territory then 1_000 else 0) + 100 * (J - 1) then
                                 for S in Wanted'Range loop
                                    if not Satisfied (S) and then Keys (I).Langs (Wanted (S)) then
                                       Satisfied (S) := True;
                                       Keys (I).Score := Keys (I).Level;
                                       exit;
                                    end if;
                                 end loop;
                              end if;
                           end;
                        end loop;
                     end loop;
                  end loop Levels;
                  Group := Last + 1;
               end;
            end loop;
         end;
         Final_Sorting.Sort (Result);
         Catalogue.Remember_Order (Key, Result);
         return Result;
      end;
   end Order;

   function Candidates (Families : String; Weight : Positive; Italic : Boolean; Language : String; Count : Positive)
      return String
   is
      Result : Unbounded_String;
      Listed : Natural := 0;
   begin
      Ensure_Scanned;
      for I of Order (Families, Weight, Italic, Language) loop
         exit when Listed = Count;
         Listed := Listed + 1;
         declare
            Info : constant Face_Info := Catalogue.Item (I);
         begin
            Append (Result, To_String (Info.Path) & Info.Index'Image & ASCII.LF);
         end;
      end loop;
      return To_String (Result);
   end Candidates;

   function Find (Families : String; Weight : Positive; Italic : Boolean) return Face_Ref is
   begin
      Ensure_Scanned;
      declare
         Faces : constant Index_Vectors.Vector := Order (Families, Weight, Italic, Languages.Default_Language);
      begin
         if Faces.Is_Empty then
            return No_Face;
         end if;
         declare
            Info : constant Face_Info := Catalogue.Item (Faces.First_Element);
         begin
            return (Info.Path, Info.Index);
         end;
      end;
   exception
      when others =>
         return No_Face;
   end Find;

   function Fallback (Families : String; Weight : Positive; Italic : Boolean; Code : Natural; Nth : Positive)
      return Face_Ref
   is
      Key   : constant String := Families & "|" & Weight'Image & Italic'Image & Code'Image & Nth'Image;
      Known : constant Face_Ref := Catalogue.Recall (Key);
      Found : Face_Ref := No_Face;
      Seen  : Natural := 0;
      Reads : Natural := 0;
   begin
      if Known.Index /= Natural'Last then
         return Known;
      end if;
      Ensure_Scanned;
      if Nth > Max_Fallbacks then
         return No_Face;
      end if;
      for I of Order (Families, Weight, Italic, Languages.Run_Language (Code)) loop
         exit when Reads >= Max_Map_Reads;
         Reads := Reads + 1;
         declare
            Info : constant Face_Info := Catalogue.Item (I);
            Ref  : constant Face_Ref := (Info.Path, Info.Index);
         begin
            if Covers (Ref, Code) then
               Seen := Seen + 1;
               if Seen = Nth then
                  Found := Ref;
                  exit;
               end if;
            end if;
         end;
      end loop;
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
