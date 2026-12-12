--  The pictures an <image> element may embed: a raster in a data: URI,
--  base64-encoded, decoded through Imagelib itself. An SVG in an image, or a
--  link to a file, is not loaded (the first could recurse without end, the
--  second reach outside the document).
private package Imagelib.Codecs.SVG.Images is

   --  Decode the picture a data: URI holds.
   --
   --  @param Href The image element's href.
   --  @param Bounds What the decode may cost.
   --  @param Result The picture when Ok.
   --  @param Ok False when there is no raster picture to draw.
   procedure Load (Href : String; Bounds : Limits; Result : out Image; Ok : out Boolean);

end Imagelib.Codecs.SVG.Images;
