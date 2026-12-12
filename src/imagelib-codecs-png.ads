--  PNG (ISO/IEC 15948): every colour type and bit depth, palette and tRNS
--  transparency, Adam7 interlacing, 16-bit channels reduced to 8; APNG gives
--  its default image.
package Imagelib.Codecs.PNG is

   --  The size the image declares, from its header alone.
   --
   --  @param Data The encoded image.
   --  @param Width The declared width when True.
   --  @param Height The declared height when True.
   --  @return True when the header was read.
   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean;

   --  Decode the image at its own size to RGBA (Imagelib.Image's layout).
   --  A header over Bounds is Over_Limit before anything is allocated.
   --
   --  @param Data The encoded image.
   --  @param Bounds What the decode may cost.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went.
   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome);

end Imagelib.Codecs.PNG;
