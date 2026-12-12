with Zlib;

--  Deflate decompression bounded as it goes: a stream that expands past
--  Max_Output is refused the moment it does, so a small hostile file cannot
--  make a large allocation. PNG's IDAT, TIFF's Deflate strips, WebP has its
--  own coding; SVGZ is a gzip stream.
private package Imagelib.Inflation is

   --  Inflate Compressed, keeping at most Max_Output bytes.
   --
   --  @param Compressed The compressed stream, whole.
   --  @param Header Its wrapper: Zlib_Header (PNG, TIFF), GZip (SVGZ) or Raw_Deflate.
   --  @param Max_Output The most bytes it may inflate to.
   --  @param Result The inflated bytes when Ok.
   --  @param Ok True when the stream ended cleanly within Max_Output, with
   --  no bytes after its end.
   procedure Inflate
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Max_Output : Natural;
      Result     : out Byte_Vectors.Vector;
      Ok         : out Boolean);

end Imagelib.Inflation;
