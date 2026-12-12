--  The Unicode bidirectional algorithm (UAX #9, revision 48): explicit
--  embeddings, overrides and isolates (X1-X10), weak and neutral types with
--  paired brackets (W1-W7, N0-N2), implicit levels (I1-I2), the line's
--  trailing white space (L1) and the visual order (L2), for one paragraph
--  laid out as one line, as SVG text is.
private package Imagelib.Codecs.SVG.Bidi is

   type Code_Array is array (Positive range <>) of Natural;
   type Level_Array is array (Positive range <>) of Natural;
   type Index_Array is array (Positive range <>) of Positive;

   --  The embedding level of a character the algorithm removes (X9:
   --  embedding and override controls, boundary neutrals); they are drawn
   --  as nothing.
   Removed : constant Natural := 255;

   --  The levels of a paragraph's characters.
   --
   --  @param Codes The characters, in logical order.
   --  @param Paragraph The paragraph embedding level: 0 left to right, 1 right to left.
   --  @param Levels Each character's resolved level, or Removed.
   procedure Resolve (Codes : Code_Array; Paragraph : Natural; Levels : out Level_Array)
     with Pre => Levels'First = Codes'First and then Levels'Last = Codes'Last;

   --  The visual order of a line (L2): Order (K) is the logical index of the
   --  K'th character from the left.
   --
   --  @param Levels The resolved levels (Removed ones count as the level before them).
   --  @param Order The logical indices in visual order.
   procedure Reorder (Levels : Level_Array; Order : out Index_Array)
     with Pre => Order'First = Levels'First and then Order'Last = Levels'Last;

end Imagelib.Codecs.SVG.Bidi;
