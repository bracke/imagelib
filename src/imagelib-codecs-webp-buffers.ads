with Ada.Finalization;
with Ada.Unchecked_Deallocation;
with Interfaces;

--  What the WebP decoders share: heap buffers for planes and pixels (an
--  image is too large for a stack), the 32-bit ARGB word the lossless format
--  works in, and the exceptions a decoder raises internally on bad data.
--  Nothing raised here leaves Imagelib.Codecs.WebP: its Decode turns them
--  into an Outcome.
private package Imagelib.Codecs.WebP.Buffers is

   --  An ARGB pixel: alpha in the top byte, then red, green, and blue in
   --  the bottom one.
   subtype Word is Interfaces.Unsigned_32;

   --  Pixels as ARGB words, row-major.
   type Word_Array is array (Natural range <>) of Word;

   --  Pixels on the heap.
   type Word_Array_Access is access Word_Array;

   --  Bytes: an encoded chunk, a plane, or RGBA pixels.
   type Byte_Buffer is array (Natural range <>) of Byte;

   --  Bytes on the heap.
   type Byte_Buffer_Access is access Byte_Buffer;

   --  Release a word buffer; null afterwards.
   --
   --  @param X The buffer.
   procedure Free is new Ada.Unchecked_Deallocation (Word_Array, Word_Array_Access);

   --  Release a byte buffer; null afterwards.
   --
   --  @param X The buffer.
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Buffer, Byte_Buffer_Access);

   --  A word buffer released when its holder goes out of scope, so that a
   --  decode abandoned by an exception leaks nothing. To hand the buffer on,
   --  take Data and set it to null.
   type Word_Holder is new Ada.Finalization.Limited_Controlled with record
      --  The buffer held, or null.
      Data : Word_Array_Access;
   end record;

   --  Release the buffer held.
   --
   --  @param Holder The holder.
   overriding procedure Finalize (Holder : in out Word_Holder);

   --  A byte buffer released when its holder goes out of scope.
   type Byte_Holder is new Ada.Finalization.Limited_Controlled with record
      --  The buffer held, or null.
      Data : Byte_Buffer_Access;
   end record;

   --  Release the buffer held.
   --
   --  @param Holder The holder.
   overriding procedure Finalize (Holder : in out Byte_Holder);

   --  The data breaks the format: truncated, out of range, inconsistent.
   Malformed_Data : exception;

   --  The data is valid, but uses a feature this decoder does not handle.
   Unsupported_Data : exception;

   --  Bytes as a heap buffer indexed from 0, for a decoder to keep a
   --  reference to.
   --
   --  @param Data The bytes.
   --  @return A copy of them.
   function Copy (Data : Byte_Array) return Byte_Buffer_Access;

end Imagelib.Codecs.WebP.Buffers;
