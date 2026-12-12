--  TIFF 6.0 baseline and the common extensions: strips and tiles,
--  uncompressed, PackBits, LZW and Deflate with the horizontal predictor,
--  bilevel, grey, palette, RGB(A) and CMYK, 1-16 bits; the first image of the
--  file.
package Imagelib.Codecs.TIFF is

   --  The size the image declares, from its header alone.
   --
   --  @param Data The encoded image.
   --  @param Width The declared width when True.
   --  @param Height The declared height when True.
   --  @return True when the header was read.
   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean;

   --  Decode the image at its own size to RGBA (Imagelib.Image's layout).
   --  A header over Bounds is Over_Limit before anything is allocated.
   --
   --  @param Data The encoded image.
   --  @param Bounds What the decode may cost.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went.
   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome);

end Imagelib.Codecs.TIFF;
