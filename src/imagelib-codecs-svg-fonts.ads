--  Fonts for SVG text, without fontconfig or FreeType: the font directories
--  of Linux, macOS and Windows scanned once per process (behind a protected
--  object, as decoding runs on background tasks), every face of every
--  TrueType, OpenType and collection file catalogued by its names, weight,
--  width, slant and Unicode ranges; a CSS family list matched to a face as
--  fontconfig would match it (the generic families and the common metric
--  aliases mapped to fonts usually installed), and the faces to try for a
--  character the chosen one lacks.
--
--  A face is read whole and parsed here: its character map (formats 0, 4,
--  6 and 12), metrics, and outlines -- TrueType glyf quadratics, or CFF and
--  CFF2 Type 2 charstrings (subroutines, seac accents, CID-keyed fonts with
--  FDSelect, CFF2 blends at the default instance) as cubic curves. Hints are
--  ignored. Every read is bounded: a hostile font draws less, or nothing.

with Ada.Finalization;
with Ada.Strings.Unbounded;

with Imagelib.Codecs.SVG.Geometry;

private package Imagelib.Codecs.SVG.Fonts is

   use Imagelib.Codecs.SVG.Geometry;

   --  A face of a font file: the file and the face's place in it.
   type Face_Ref is record
      Path  : Ada.Strings.Unbounded.Unbounded_String;
      Index : Natural := 0;
   end record;

   No_Face : constant Face_Ref := (Ada.Strings.Unbounded.Null_Unbounded_String, 0);

   --  The face best matching a font-family list.
   --
   --  @param Families The font-family value (names and generic families,
   --  comma-separated, quoted or not).
   --  @param Weight The font-weight, 100 to 900.
   --  @param Italic True for italic or oblique.
   --  @return The face, or No_Face when no font is installed.
   function Find (Families : String; Weight : Positive; Italic : Boolean) return Face_Ref;

   --  Candidates for a character the face found for a family list lacks,
   --  best first, as fontconfig's sorted list orders them: the list's other
   --  families, the generic sans-serif ones, fonts made for the character's
   --  script, then every face whose Unicode ranges claim it, the nearest in
   --  weight and slant first. Whether a candidate really has the character
   --  is for its character map to say.
   --
   --  @param Families The font-family value.
   --  @param Weight The font-weight.
   --  @param Italic True for italic or oblique.
   --  @param Code The character.
   --  @param Nth Which candidate, from 1.
   --  @return The Nth candidate, or No_Face past the last.
   function Fallback (Families : String; Weight : Positive; Italic : Boolean; Code : Natural; Nth : Positive)
      return Face_Ref;

   --  The most candidates Fallback gives.
   Max_Fallbacks : constant := 24;

   --  An open face.
   type Face is new Ada.Finalization.Limited_Controlled with private;

   --  Open a face of a font file.
   --
   --  @param F The face.
   --  @param Ref The file and face.
   --  @param Ok False when it cannot be read as a font with outlines.
   procedure Open (F : in out Face; Ref : Face_Ref; Ok : out Boolean);

   --  The face's design units in an em.
   --
   --  @param F An open face.
   --  @return Units per em.
   function Units_Per_Em (F : Face) return Positive;

   --  The number of glyphs in the face.
   --
   --  @param F An open face.
   --  @return The glyph count.
   function Glyph_Count (F : Face) return Natural;

   --  The glyph of a character.
   --
   --  @param F An open face.
   --  @param Code The character's code point.
   --  @return Its glyph, or 0 (the missing glyph).
   function Glyph_Of (F : Face; Code : Natural) return Natural;

   --  A glyph's advance.
   --
   --  @param F An open face.
   --  @param Glyph The glyph.
   --  @return Its advance, in design units.
   function Advance (F : Face; Glyph : Natural) return Natural;

   --  The kerning between two glyphs, from the GPOS kern feature's pair
   --  adjustments or the kern table.
   --
   --  @param F An open face.
   --  @param Left The first glyph.
   --  @param Right The glyph after it.
   --  @return The adjustment to the first glyph's advance, in design units.
   function Kerning (F : Face; Left, Right : Natural) return Integer;

   --  Append a glyph's outline to a path.
   --
   --  @param F An open face.
   --  @param Glyph The glyph.
   --  @param M Design units (y up) to the path's space.
   --  @param P The path.
   --  @param Budget Points that may still be read; spent.
   procedure Outline (F : Face; Glyph : Natural; M : Matrix; P : in out Path; Budget : in out Natural);

   --  The offset of one of the face's tables, for the layout tables
   --  (GSUB, GPOS, GDEF, kern) shaping reads.
   --
   --  @param F An open face.
   --  @param Tag The table's tag, four characters.
   --  @return Its offset in the face's bytes, 0 when it has none.
   function Table (F : Face; Tag : String) return Natural;

   --  A byte of the face's file.
   --
   --  @param F An open face.
   --  @param Offset Where.
   --  @return The byte, 0 beyond the file.
   function U8 (F : Face; Offset : Natural) return Natural;

   --  A big-endian 16-bit number of the face's file.
   --
   --  @param F An open face.
   --  @param Offset Where.
   --  @return The number, 0 beyond the file.
   function U16 (F : Face; Offset : Natural) return Natural;

   --  A big-endian signed 16-bit number.
   --
   --  @param F An open face.
   --  @param Offset Where.
   --  @return The number, 0 beyond the file.
   function I16 (F : Face; Offset : Natural) return Integer;

   --  A big-endian 32-bit number, 0 when beyond the file or above Natural.
   --
   --  @param F An open face.
   --  @param Offset Where.
   --  @return The number.
   function U32 (F : Face; Offset : Natural) return Natural;

   overriding procedure Finalize (F : in out Face);

private

   type Font_Data is array (Natural range <>) of Byte;
   type Font_Data_Access is access Font_Data;

   --  A CFF INDEX: its count, offset size, where its offsets start and
   --  where its data starts (one byte before the first item, as offsets
   --  count from 1).
   type Index_Info is record
      Count      : Natural := 0;
      Off_Size   : Natural := 0;
      Offsets_At : Natural := 0;
      Data_At    : Natural := 0;
   end record;

   Max_Font_Dicts : constant := 256;
   Max_Regions    : constant := 64;

   type Subrs_Array is array (0 .. Max_Font_Dicts - 1) of Index_Info;
   type Natural_Array is array (Natural range <>) of Natural;

   --  What a CFF or CFF2 table's outlines need, parsed when the face opens.
   type CFF_Info is record
      Present      : Boolean := False;
      Version_2    : Boolean := False;
      Char_Strings : Index_Info;
      Global_Subrs : Index_Info;
      --  The local subroutines of each font dict (a font that is not
      --  CID-keyed has one), and each one's default vsindex (CFF2).
      Local_Subrs  : Subrs_Array;
      VS_Index     : Natural_Array (0 .. Max_Font_Dicts - 1) := [others => 0];
      FD_Count     : Natural := 1;
      FD_Select    : Natural := 0;
      --  The charset's offset (0, 1, 2 for the predefined ones), for seac.
      Charset      : Natural := 0;
      --  CFF2: the regions of each item variation data, what a blend's
      --  deltas are counted by.
      Regions      : Natural_Array (0 .. Max_Regions - 1) := [others => 0];
      Region_Sets  : Natural := 0;
   end record;

   type Face is new Ada.Finalization.Limited_Controlled with record
      Data         : Font_Data_Access;
      --  The file offset of Data's first byte: a face read whole starts at
      --  0, one read for its character map alone at the map.
      Origin       : Natural := 0;
      Is_Open      : Boolean := False;
      Base         : Natural := 0;
      Upem         : Positive := 1_000;
      Glyphs       : Natural := 0;
      H_Metrics    : Natural := 0;
      Hmtx         : Natural := 0;
      Loca         : Natural := 0;
      Long_Loca    : Boolean := False;
      Glyf         : Natural := 0;
      Glyf_Length  : Natural := 0;
      Cmap_Sub     : Natural := 0;
      Cmap_Format  : Natural := 0;
      Symbol       : Boolean := False;
      CFF          : CFF_Info;
      Gpos         : Natural := 0;
      Kern         : Natural := 0;
   end record;

   --  The coverage index of a glyph in an OpenType coverage table, or -1.
   function Coverage_Index (F : Face; Table : Natural; Glyph : Natural) return Integer;

   --  The class of a glyph in an OpenType class definition table (0 when none).
   function Class_Of (F : Face; Table : Natural; Glyph : Natural) return Natural;

   --  Whether Count bytes from Offset are in the face's data.
   function Has (F : Face; Offset, Count : Natural) return Boolean is
     (F.Data /= null and then Offset >= F.Origin and then Offset - F.Origin <= F.Data'Length
      and then Count <= F.Data'Length - (Offset - F.Origin));

end Imagelib.Codecs.SVG.Fonts;
