--  CFF and CFF2 outlines: the table's INDEXes and DICTs read when a face
--  opens (CID-keyed fonts' font dicts and FDSelect, CFF2's variation store
--  for counting blend deltas), and a glyph's Type 2 charstring run into
--  cubic curves -- every path operator, flex, subroutines local and global,
--  the arithmetic operators, seac-style accents through endchar, and CFF2's
--  blend and vsindex at the default instance. Hints are counted, for
--  hintmask's length, and ignored.
--
--  A charstring is bounded as hostile fonts need it to be: subroutines
--  nest at most ten deep, the argument stack holds what the format allows,
--  a glyph runs at most so many operators, and the points drawn come from
--  the caller's budget.
private package Imagelib.Codecs.SVG.Fonts.CFF is

   --  Read a face's CFF or CFF2 table, setting F.CFF (Present stays False
   --  when there is none or it cannot be read).
   --
   --  @param F The face being opened.
   procedure Parse (F : in out Face);

   --  Append a glyph's outline to a path.
   --
   --  @param F An open face with a CFF or CFF2 table.
   --  @param Glyph The glyph.
   --  @param M Design units (y up) to the path's space.
   --  @param P The path.
   --  @param Budget Points that may still be drawn; spent.
   procedure Outline (F : Face; Glyph : Natural; M : Matrix; P : in out Path; Budget : in out Natural);

   --  The most operators one glyph's charstrings run, subroutines included.
   Max_Operators : constant := 50_000;

   --  How deep subroutine calls nest.
   Max_Nesting : constant := 10;

end Imagelib.Codecs.SVG.Fonts.CFF;
