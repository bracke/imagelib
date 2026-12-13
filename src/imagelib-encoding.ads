--  Writing images: PNG, and the two icon containers an application ships --
--  Windows' .ico and macOS' .icns -- which here both hold PNGs. With Decode
--  drawing an SVG at any size, one drawing gives every icon a program needs.
package Imagelib.Encoding is

   --  Images of one picture at several sizes, each square.
   type Image_List is array (Positive range <>) of Image;

   --  An image as a PNG: 8-bit RGBA, not interlaced, zlib-compressed rows.
   --
   --  @param Source The image; at least 1 x 1.
   --  @return The PNG file's bytes.
   function To_PNG (Source : Image) return Byte_Array
     with Pre => Source.Width > 0 and then Source.Height > 0;

   --  A Windows icon (.ico) of these images, each stored as a PNG (read by
   --  Windows Vista and later, and by every icon editor since).
   --
   --  @param Sizes The images, square and at most 256 pixels a side.
   --  @return The .ico file's bytes.
   function To_ICO (Sizes : Image_List) return Byte_Array
     with Pre => Sizes'Length in 1 .. 255
       and then (for all S of Sizes => S.Width = S.Height and then S.Width in 1 .. 256);

   --  A macOS icon (.icns) of these images, stored as PNGs. A side of 16, 32,
   --  64, 128, 256, 512 or 1024 has an icon type; each image is also given
   --  as the Retina form of the size half its side (32 as 16@2x, ...). An
   --  image of another side is left out.
   --
   --  @param Sizes The images, square.
   --  @return The .icns file's bytes.
   function To_ICNS (Sizes : Image_List) return Byte_Array
     with Pre => (for all S of Sizes => S.Width = S.Height);

end Imagelib.Encoding;
