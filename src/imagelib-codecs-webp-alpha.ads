with Imagelib.Codecs.WebP.Buffers;

--  The alpha of a lossy WebP (an ALPH chunk): raw or lossless-coded (the
--  green channel of a VP8L image stream), then unfiltered (none,
--  horizontal, vertical or gradient). Its pre-processing (level reduction)
--  needs nothing from a decoder. Bad data raises Buffers.Malformed_Data.
private package Imagelib.Codecs.WebP.Alpha is

   --  Decode an ALPH chunk's payload into the alpha bytes of RGBA pixels.
   --
   --  @param Data The chunk's payload.
   --  @param Width The image's width.
   --  @param Height The image's height.
   --  @param Pixels Width * Height * 4 bytes; every fourth (alpha) written.
   procedure Decode (Data : Byte_Array; Width, Height : Positive; Pixels : in out Buffers.Byte_Buffer);

end Imagelib.Codecs.WebP.Alpha;
