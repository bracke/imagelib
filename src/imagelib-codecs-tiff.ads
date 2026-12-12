--  TIFF 6.0 baseline and the common extensions, and BigTIFF, the first image
--  of the file: strips and tiles, chunky or planar; uncompressed, PackBits,
--  LZW (and its old LSB-first variant), Deflate and JPEG, with the
--  horizontal predictor, and for bilevel images CCITT modified Huffman,
--  T.4 (one- and two-dimensional) and T.6 fax coding; bilevel and grey of
--  1 to 16 bits, palette of 1 to 8, RGB, CMYK and subsampled YCbCr, with
--  associated or unassociated alpha; either byte order and fill order. A 16-bit sample keeps its high byte.
--
--  JPEG is compression 7, each strip or tile a JPEG stream completed by the
--  JPEGTables tag's, 8-bit grey, RGB or YCbCr (the photometric tag, not the
--  stream, saying which), interleaved and with no extra samples; and the
--  common old-style JPEG (6), whose JPEGInterchangeFormat tag points at one
--  whole JPEG stream for the image, or whose strips are each a whole stream.
--
--  The Orientation tag is given (Turn), not applied: Imagelib applies it.
--  Fax's uncompressed mode, other compressions, old-style JPEG held as bare
--  tables and entropy-coded strips, the floating-point predictor, sample formats other
--  than unsigned integers and CIELab are Unsupported.
package Imagelib.Codecs.TIFF is

   --  The size the image declares, from its header alone, as stored.
   --
   --  @param Data The encoded image.
   --  @param Width The declared width when True.
   --  @param Height The declared height when True.
   --  @param Turn The Orientation tag's value, 1 when it is absent.
   --  @return True when the header was read.
   function Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Turn   : out Orientation) return Boolean;

   --  Decode the image at its own size to RGBA (Imagelib.Image's layout),
   --  as stored. A header over Bounds is Over_Limit before anything is
   --  allocated.
   --
   --  @param Data The encoded image.
   --  @param Bounds What the decode may cost.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went.
   --  @param Turn The Orientation tag's value, 1 when it is absent.
   procedure Decode
     (Data   : Byte_Array;
      Bounds : Limits;
      Result : out Image;
      Status : out Outcome;
      Turn   : out Orientation);

end Imagelib.Codecs.TIFF;
