with Imagelib.Codecs.WebP.Buffers;

--  WebP lossless (VP8L, RFC 9649): canonical prefix codes, LZ77 backward
--  references with the colour cache, meta prefix codes, and the four
--  transforms (predictor, colour, subtract-green, colour indexing). Bad data
--  raises Buffers.Malformed_Data.
private package Imagelib.Codecs.WebP.Lossless is

   --  The size a VP8L chunk declares, from its five-byte header.
   --
   --  @param Data The chunk's payload.
   --  @param Width The width when Valid.
   --  @param Height The height when Valid.
   --  @param Valid Whether the header is a VP8L one.
   procedure Read_Header (Data : Byte_Array; Width, Height : out Natural; Valid : out Boolean);

   --  Decode a VP8L chunk's payload, header included, to ARGB words.
   --
   --  @param Data The chunk's payload.
   --  @param Width The width its header declares (Read_Header).
   --  @param Height The height its header declares.
   --  @return Width * Height ARGB words, row-major; the caller frees them.
   function Decode (Data : Byte_Array; Width, Height : Positive) return Buffers.Word_Array_Access;

   --  Decode a headerless VP8L image stream of a known size, as an ALPH
   --  chunk holds, to ARGB words.
   --
   --  @param Data The stream.
   --  @param Width Its width.
   --  @param Height Its height.
   --  @return Width * Height ARGB words, row-major; the caller frees them.
   function Decode_Stream (Data : Byte_Array; Width, Height : Positive) return Buffers.Word_Array_Access;

end Imagelib.Codecs.WebP.Lossless;
