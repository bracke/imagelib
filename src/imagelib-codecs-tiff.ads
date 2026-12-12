--  TIFF 6.0 baseline and the common extensions, the first image of the
--  file: strips and tiles, chunky or planar; uncompressed, PackBits, LZW
--  (and its old LSB-first variant) and Deflate, with the horizontal
--  predictor; bilevel and grey of 1 to 16 bits, palette of 1 to 8, RGB,
--  CMYK and subsampled YCbCr, with associated or unassociated alpha;
--  either byte order and fill order. A 16-bit sample keeps its high byte.
--  The Orientation tag is not applied: the image comes back as stored,
--  as PIL gives it. JPEG, CCITT and other compressions, the floating-point
--  predictor, sample formats other than unsigned integers, CIELab and
--  BigTIFF are Unsupported.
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
