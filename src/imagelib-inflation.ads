with Zlib;

with Imagelib.Buffers;

--  Deflate decompression bounded as it goes: a stream that expands past
--  what it may is refused the moment it does, so a small hostile file cannot
--  make a large allocation. PNG's IDAT, TIFF's Deflate strips, WebP has its
--  own coding; SVGZ is a gzip stream.
private package Imagelib.Inflation is

   --  Inflate Compressed into Output, which bounds it: a stream that would
   --  give more than Output'Length bytes is refused.
   --
   --  @param Compressed The compressed stream, whole.
   --  @param Header Its wrapper: Zlib_Header (PNG, TIFF), GZip (SVGZ) or Raw_Deflate.
   --  @param Output Where the inflated bytes go, from Output'First.
   --  @param Last The last byte of Output written when Ok (Output'First - 1
   --  when the stream held none).
   --  @param Ok True when the stream ended cleanly within Output, with no
   --  bytes after its end.
   procedure Inflate
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Output     : out Byte_Array;
      Last       : out Ada.Streams.Stream_Element_Offset;
      Ok         : out Boolean);

   --  Inflate Compressed, keeping at most Max_Output bytes.
   --
   --  @param Compressed The compressed stream, whole.
   --  @param Header Its wrapper: Zlib_Header (PNG, TIFF), GZip (SVGZ) or Raw_Deflate.
   --  @param Max_Output The most bytes it may inflate to.
   --  @param Result The inflated bytes when Ok, indexed from 1 (null otherwise).
   --  @param Ok True when the stream ended cleanly within Max_Output, with
   --  no bytes after its end.
   procedure Inflate
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Max_Output : Natural;
      Result     : out Imagelib.Buffers.Byte_Array_Access;
      Ok         : out Boolean);

end Imagelib.Inflation;
