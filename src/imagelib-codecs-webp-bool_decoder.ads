with Interfaces;

with Imagelib.Codecs.WebP.Buffers;

--  VP8's boolean entropy decoder (RFC 6386, section 7), bit for bit as
--  libwebp reads it: each boolean is read with a probability out of 256 that
--  it is 0. Reading past the data feeds zeros and sets Past_End, which the
--  frame decoder checks.
private package Imagelib.Codecs.WebP.Bool_Decoder is

   --  A reader over one partition's bytes.
   type Decoder is private;

   --  Start reading Data (First .. Last); Last < First is no data.
   --
   --  @param D The decoder.
   --  @param Data The bytes, held by the caller for as long as D is used.
   --  @param First The first byte read.
   --  @param Last The last byte read.
   procedure Initialize (D : out Decoder; Data : Buffers.Byte_Buffer_Access; First, Last : Integer);

   --  The next boolean.
   --
   --  @param D The decoder.
   --  @param Probability The chance, out of 256, that it is 0 (0 .. 255).
   --  @return 0 or 1.
   function Get_Bit (D : in out Decoder; Probability : Natural) return Natural with Inline;

   --  An unsigned number of Bits booleans at even odds, most significant
   --  first.
   --
   --  @param D The decoder.
   --  @param Bits How many.
   --  @return The number.
   function Get_Value (D : in out Decoder; Bits : Natural) return Natural;

   --  A magnitude of Bits booleans then a sign boolean.
   --
   --  @param D The decoder.
   --  @param Bits The magnitude's booleans.
   --  @return The number.
   function Get_Signed_Value (D : in out Decoder; Bits : Natural) return Integer;

   --  V with a sign read at even odds.
   --
   --  @param D The decoder.
   --  @param V The magnitude.
   --  @return V or -V.
   function Get_Signed (D : in out Decoder; V : Integer) return Integer with Inline;

   --  Whether the decoder has needed bytes past its data.
   --
   --  @param D The decoder.
   --  @return True when it has.
   function Past_End (D : Decoder) return Boolean;

private

   type Decoder is record
      Data     : Buffers.Byte_Buffer_Access;
      Pos      : Integer := 0;
      Last     : Integer := -1;
      --  The bits not yet consumed; the current window starts at bit Bits.
      Value    : Interfaces.Unsigned_64 := 0;
      --  The range, less one: 127 .. 254 between reads.
      Range_M1 : Natural := 254;
      Bits     : Integer := -8;
      EOF      : Boolean := False;
   end record;

   function Past_End (D : Decoder) return Boolean is (D.EOF);

end Imagelib.Codecs.WebP.Bool_Decoder;
