with Imagelib.Codecs.WebP.Buffers;

--  WebP lossy: a VP8 key frame (RFC 6386) -- the boolean entropy decoder,
--  segmentation, token partitions, dequantisation, the inverse DCT and WHT,
--  intra prediction and the loop filter -- converted from YUV 4:2:0 to RGB
--  with libwebp's bilinear ("fancy") chroma upsampling and fixed-point
--  colour conversion, so that it matches libwebp. Bad data raises
--  Buffers.Malformed_Data; a valid but unhandled frame Unsupported_Data.
private package Imagelib.Codecs.WebP.Lossy is

   --  The size a VP8 chunk declares, from its ten-byte frame header.
   --
   --  @param Data The chunk's payload.
   --  @param Width The width when Valid.
   --  @param Height The height when Valid.
   --  @param Valid Whether the header is a VP8 key frame's.
   procedure Read_Header (Data : Byte_Array; Width, Height : out Natural; Valid : out Boolean);

   --  Decode a VP8 chunk's payload into RGBA pixels, alpha opaque.
   --
   --  @param Data The chunk's payload.
   --  @param Width The width its header declares (Read_Header).
   --  @param Height The height its header declares.
   --  @param Pixels Width * Height * 4 bytes, written.
   procedure Decode (Data : Byte_Array; Width, Height : Positive; Pixels : in out Buffers.Byte_Buffer);

end Imagelib.Codecs.WebP.Lossy;
