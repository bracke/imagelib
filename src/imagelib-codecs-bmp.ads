--  Windows BMP/DIB: BITMAPCOREHEADER to BITMAPV5HEADER, 1/4/8/16/24/32 bits,
--  RLE4/RLE8, BITFIELDS masks, bottom-up and top-down.
package Imagelib.Codecs.BMP is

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

   --  What an ICO or CUR entry's DIB declares, from its header: its size
   --  (the header's height is doubled, to cover the AND mask; this is the
   --  image's) and bits a pixel, for choosing among an icon's entries.
   --
   --  @param Data The DIB: a BITMAPINFOHEADER or later, no file header.
   --  @param Width The image's width when True.
   --  @param Height The image's height when True.
   --  @param Depth Its bits a pixel when True.
   --  @return True when the header was read.
   function Icon_Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Depth  : out Natural) return Boolean;

   --  Decode an ICO or CUR entry's DIB: a BITMAPINFOHEADER or later with no
   --  file header, its palette and colour rows after it, then a 1-bit AND
   --  mask, the header's height being the two together. Where the colours
   --  carry no alpha (all but a 32-bit image with some non-zero alpha), the
   --  mask's set bits are the transparent pixels.
   --
   --  @param Data The DIB.
   --  @param Bounds What the decode may cost.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went.
   procedure Decode_Icon (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome);

end Imagelib.Codecs.BMP;
