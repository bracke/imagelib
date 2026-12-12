--  Fonts for SVG text, without fontconfig: the font directories of Linux,
--  macOS and Windows scanned once per process (behind a protected object,
--  as decoding runs on background tasks), a CSS family list matched to a
--  face as fontconfig would match it (the generic families and the common
--  metric aliases mapped to fonts usually installed), and glyph outlines
--  read from TrueType glyf data through textrender. Faces without glyf
--  outlines (CFF) are not offered.

with Ada.Finalization;

with Imagelib.Codecs.SVG.Geometry;

private with Textrender.Fonts;

private package Imagelib.Codecs.SVG.Fonts is

   use Imagelib.Codecs.SVG.Geometry;

   --  The file of the face best matching a font-family list.
   --
   --  @param Families The font-family value (names and generic families,
   --  comma-separated, quoted or not).
   --  @param Weight The font-weight, 100 to 900.
   --  @param Italic True for italic or oblique.
   --  @return The face's path, or "" when no font is installed.
   function Find (Families : String; Weight : Positive; Italic : Boolean) return String;

   --  An open face.
   type Face is new Ada.Finalization.Limited_Controlled with private;

   --  Open the face of a font file (the first of a collection).
   --
   --  @param F The face.
   --  @param Path The file.
   --  @param Ok False when it cannot be read as a TrueType font.
   procedure Open (F : in out Face; Path : String; Ok : out Boolean);

   --  The face's design units in an em.
   --
   --  @param F An open face.
   --  @return Units per em.
   function Units_Per_Em (F : Face) return Positive;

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

   overriding procedure Finalize (F : in out Face);

private

   type Face is new Ada.Finalization.Limited_Controlled with record
      Font    : Textrender.Fonts.Font;
      Is_Open : Boolean := False;
      --  The offsets of the GPOS and kern tables, 0 when absent.
      Gpos    : Natural := 0;
      Kern    : Natural := 0;
   end record;

end Imagelib.Codecs.SVG.Fonts;
