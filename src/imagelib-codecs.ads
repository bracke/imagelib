--  The decoders, one child per format, each giving its image at its own
--  size (an SVG at the size asked): Imagelib dispatches to them by Detect,
--  and fits what they give to the size its caller asked for.
private package Imagelib.Codecs is

   --  How an image is to be turned to be seen upright, as EXIF and TIFF's
   --  Orientation tag (274) say it: 1 as stored, 2 mirrored left to right,
   --  3 turned half round, 4 mirrored top to bottom, 5 transposed (mirrored
   --  about the top-left to bottom-right diagonal), 6 turned a quarter
   --  clockwise, 7 transversed (mirrored about the other diagonal), 8 turned
   --  a quarter anticlockwise. 5 to 8 swap the width and height.
   subtype Orientation is Positive range 1 .. 8;

   --  Whether an orientation swaps the width and height.
   --
   --  @param Turn The orientation.
   --  @return True for 5 to 8.
   function Swaps (Turn : Orientation) return Boolean is (Turn >= 5);

end Imagelib.Codecs;
