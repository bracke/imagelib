with Ada.Unchecked_Deallocation;

--  Bytes in bulk: a heap array for a decoder's working buffers, and an
--  Image's pixel vector reached as one plain array, so that a decoder fills
--  it, and a reader reads it, with array operations rather than a call (and
--  a controlled reference) per byte.
private package Imagelib.Buffers is

   --  A heap array of bytes, for buffers too large for the stack.
   type Byte_Array_Access is access Byte_Array;

   --  Free a heap array (null stays null).
   --
   --  @param Item The array; null after.
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Array_Access);

   --  Give Process the vector's elements as one array, indexed from 0 like
   --  the vector, to read and write in place.
   --
   --  @param Pixels The vector; its length is not changed.
   --  @param Process Given the elements.
   procedure Update
     (Pixels  : in out Byte_Vectors.Vector;
      Process : not null access procedure (Data : in out Byte_Array));

   --  Give Process the vector's elements as one array, indexed from 0 like
   --  the vector, to read.
   --
   --  @param Pixels The vector.
   --  @param Process Given the elements.
   procedure Query (Pixels : Byte_Vectors.Vector; Process : not null access procedure (Data : Byte_Array));

   --  Make Pixels hold exactly Data.
   --
   --  @param Pixels The vector, replaced.
   --  @param Data The bytes it is to hold.
   procedure Store (Pixels : in out Byte_Vectors.Vector; Data : Byte_Array);

   --  An image Width x Height whose pixels Process writes: they start out
   --  zero (transparent black, as Blank's), and Process is given them as
   --  one array of 4 * Width * Height bytes, indexed from 0.
   --
   --  @param Result The image.
   --  @param Width Its width.
   --  @param Height Its height.
   --  @param Process Given the pixels to write.
   procedure Fill
     (Result  : out Image;
      Width   : Natural;
      Height  : Natural;
      Process : not null access procedure (Data : in out Byte_Array));

end Imagelib.Buffers;
