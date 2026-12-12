--  TIFF's LZW: the codes of 9 to 12 bits that TIFF 6.0 writes most
--  significant bit first, switching width one code early, and the older
--  variant (libtiff before 5.0, some scanners) that packed them least
--  significant bit first and switched on time. Which one a strip holds is
--  told from its first two bytes, as libtiff does: both begin with a Clear
--  code, and only the old order puts its low bit in the second byte.
private package Imagelib.Codecs.TIFF.LZW is

   --  Decompress one strip or tile into Output, stopping when Output is
   --  full: a strip may end without its End_Of_Information code, and one
   --  that goes on past what its image needs has its surplus ignored.
   --
   --  @param Input The compressed bytes.
   --  @param Output Where the bytes go; its length is the most kept.
   --  @param Last The index of the last byte written (Output'First - 1 for none).
   --  @param Ok False when the codes are not a valid LZW stream.
   procedure Decompress
     (Input  : Byte_Array;
      Output : out Byte_Array;
      Last   : out Ada.Streams.Stream_Element_Offset;
      Ok     : out Boolean);

end Imagelib.Codecs.TIFF.LZW;
