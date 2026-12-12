--  Fonts for SVG text, without linking fontconfig or FreeType: the font
--  directories fontconfig's configuration lists (Font_Config; a built-in
--  configuration where there is none) scanned once per process, as
--  fontconfig scans them (behind a protected object, as decoding runs on
--  background tasks), every face of every TrueType, OpenType and collection
--  file catalogued by its family names, weight, width, slant and revision,
--  the languages it supports read from its character map when first asked;
--  and a CSS family list matched to the faces in the order fontconfig's
--  FcFontSort gives for the pattern the configuration's rules make of it,
--  for the text's language (Languages), the first face for the text and the
--  next ones for a character it lacks.
--
--  A face is opened through textrender (Textrender.Fonts), which reads its
--  character map, metrics and outlines -- TrueType glyf quadratics, or CFF
--  and CFF2 Type 2 charstrings as cubic curves -- every read bounded, so a
--  hostile font draws less, or nothing. What is text layout stays here: the
--  font scan, matching and fallback, and the layout tables shaping reads.

with Ada.Finalization;
with Ada.Strings.Unbounded;

with Imagelib.Codecs.SVG.Geometry;

private with Textrender.Fonts;

private package Imagelib.Codecs.SVG.Fonts is

   use Imagelib.Codecs.SVG.Geometry;

   --  A face of a font file: the file and the face's place in it.
   type Face_Ref is record
      Path  : Ada.Strings.Unbounded.Unbounded_String;
      Index : Natural := 0;
   end record;

   No_Face : constant Face_Ref := (Ada.Strings.Unbounded.Null_Unbounded_String, 0);

   --  The face best matching a font-family list, for text in the user's language.
   --
   --  @param Families The font-family value (names and generic families,
   --  comma-separated, quoted or not).
   --  @param Weight The font-weight, 100 to 900.
   --  @param Italic True for italic or oblique.
   --  @return The face, or No_Face when no font is installed.
   function Find (Families : String; Weight : Positive; Italic : Boolean) return Face_Ref;

   --  Candidates for a character the face found for a family list lacks,
   --  best first, as fontconfig's sorted list orders them for the
   --  language Pango gives the character's run: the faces of the families
   --  named, the first face supporting each of the pattern's languages,
   --  then the faces of the families the configuration adds, then every
   --  other face, each group by style. Whether a candidate really has the
   --  character is for its character map to say.
   --
   --  @param Families The font-family value.
   --  @param Weight The font-weight.
   --  @param Italic True for italic or oblique.
   --  @param Code The character.
   --  @param Nth Which candidate, from 1.
   --  @return The Nth candidate, or No_Face past the last.
   function Fallback (Families : String; Weight : Positive; Italic : Boolean; Code : Natural; Nth : Positive)
      return Face_Ref;

   --  The first faces of the order Find and Fallback walk, for inspection
   --  (and comparison with fc-match -s).
   --
   --  @param Families The font-family value.
   --  @param Weight The font-weight.
   --  @param Italic True for italic or oblique.
   --  @param Language The pattern's language (a tag such as "ja").
   --  @param Count How many faces.
   --  @return A line for each face: its file, a space, its index.
   function Candidates (Families : String; Weight : Positive; Italic : Boolean; Language : String; Count : Positive)
      return String;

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

   type Face is new Ada.Finalization.Limited_Controlled with record
      Font    : Textrender.Fonts.Font;
      Is_Open : Boolean := False;
      Upem    : Positive := 1_000;
      Glyphs  : Natural := 0;
      Gpos    : Natural := 0;
      Kern    : Natural := 0;
   end record;

   --  The coverage index of a glyph in an OpenType coverage table, or -1.
   function Coverage_Index (F : Face; Table : Natural; Glyph : Natural) return Integer;

   --  The class of a glyph in an OpenType class definition table (0 when none).
   function Class_Of (F : Face; Table : Natural; Glyph : Natural) return Natural;

   --  Whether Count bytes from Offset are in the face's data.
   function Has (F : Face; Offset, Count : Natural) return Boolean is
     (Textrender.Fonts.Has_Bytes (F.Font, Offset, Count));

end Imagelib.Codecs.SVG.Fonts;
