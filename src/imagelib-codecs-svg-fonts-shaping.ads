--  Shaping a run of text in one face, one direction and one script, as
--  HarfBuzz does it for the scripts covered here:
--
--  * normalisation: a character the face lacks decomposed canonically, and
--    a base and its marks composed where the face has the composition,
--    marks put in canonical order;
--  * mirrored characters in right-to-left runs;
--  * Arabic (and the other joining scripts): each letter's joining form
--    from its joining type and its neighbours', through the face's isol,
--    fina, medi and init features, or the Arabic Presentation Forms and
--    lam-alef ligatures when the face has no GSUB for the script;
--  * GSUB: ccmp, locl, rlig, calt, liga and clig (liga and clig left out
--    when letters are spaced), lookup types 1 to 8 with lookup flags, mark
--    filtering sets and GDEF classes;
--  * GPOS: single and pair adjustment (kern), mark-to-base, mark-to-ligature
--    and mark-to-mark attachment (mark, mkmk), and contextual positioning;
--    without GPOS, the kern table, and marks centred on their base;
--  * default ignorable characters (bidi controls, joiners) drawn as nothing.
--
--  Not covered: the Indic, Khmer, Myanmar, Hangul jamo, Thai and Universal
--  shapers' reordering and their features, cursive attachment, vertical
--  text and variation fonts' feature variations. Work is bounded by a
--  budget, past which glyphs are left as the character map gives them.
package Imagelib.Codecs.SVG.Fonts.Shaping is

   type Code_Array is array (Positive range <>) of Natural;

   --  A shaped glyph: its advance and its offset from the pen (design
   --  units, y up), and the index of the first character it comes from.
   type Shaped_Glyph is record
      Glyph     : Natural := 0;
      Cluster   : Positive := 1;
      Advance   : Integer := 0;
      X_Offset  : Integer := 0;
      Y_Offset  : Integer := 0;
   end record;
   type Shaped_Array is array (Positive range <>) of Shaped_Glyph;
   type Shaped_Access is access Shaped_Array;

   --  Free shaped glyphs.
   --
   --  @param Glyphs The glyphs; null after.
   procedure Free (Glyphs : in out Shaped_Access);

   --  Shape a run.
   --
   --  @param F An open face.
   --  @param Codes The run's characters, in logical order.
   --  @param Right_To_Left True for a run at an odd bidi level.
   --  @param Ligatures False to leave liga and clig out (letter-spaced text).
   --  @param Budget Work that may still be done; spent.
   --  @return The glyphs, in visual order (left to right); never null.
   function Shape
     (F : Face; Codes : Code_Array; Right_To_Left : Boolean; Ligatures : Boolean; Budget : in out Natural)
      return Shaped_Access;

end Imagelib.Codecs.SVG.Fonts.Shaping;
