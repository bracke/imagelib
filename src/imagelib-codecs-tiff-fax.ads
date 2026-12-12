--  TIFF's CCITT fax compressions of bilevel strips and tiles: modified
--  Huffman (compression 2, each row's runs one-dimensionally coded and
--  begun on a byte), ITU-T T.4 (3, each row begun by an EOL, which with the
--  two-dimensional option is followed by a bit choosing the row's coding;
--  fill bits before an EOL are skipped) and T.6 (4, every row coded against
--  the row above, the first against a white one). The decoded bits are the
--  samples as stored: a white run's are 0, a black run's 1, and the
--  photometric tag says which colour each is, as libtiff reads them.
--
--  Uncompressed mode (the extension code) is not decoded.
private package Imagelib.Codecs.TIFF.Fax is

   --  The coding of a chunk.
   type Coding is (Modified_Huffman, T4, T6);

   --  Decompress one strip or tile of Output'Length / ((Width + 7) / 8)
   --  rows, packed eight pixels a byte, most significant bit first, each
   --  row begun on a byte. Data that does not code exactly that many rows
   --  of Width pixels (a run past a row's end, a missing EOL, an unknown
   --  code, data ending early) is refused; whatever follows the last row
   --  (an RTC or EOFB, padding) is ignored.
   --
   --  @param Input The compressed bytes, most significant bit first.
   --  @param Scheme The coding.
   --  @param Two_D T.4's two-dimensional option (T4Options bit 0).
   --  @param Width The chunk's width in pixels.
   --  @param Output Where the rows go; its length a whole number of rows.
   --  @param Ok False when Input does not code those rows.
   procedure Decompress
     (Input  : Byte_Array;
      Scheme : Coding;
      Two_D  : Boolean;
      Width  : Positive;
      Output : out Byte_Array;
      Ok     : out Boolean);

end Imagelib.Codecs.TIFF.Fax;
