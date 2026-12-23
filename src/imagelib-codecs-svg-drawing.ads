with Imagelib.Codecs.SVG.XML;

--  A parsed SVG document drawn: the tree walked with styles cascaded, each
--  shape filled and stroked with its paint, through group layers for
--  opacity and masks and coverage planes for clips, into premultiplied
--  floating-point pixels, given back as straight-alpha RGBA bytes.
private package Imagelib.Codecs.SVG.Drawing is

   --  The size a document declares: its width and height in user units,
   --  or its viewBox's, one completing the other by the viewBox's aspect.
   --
   --  @param Doc The document.
   --  @param Width Its width when True.
   --  @param Height Its height when True.
   --  @return True when a size was found.
   function Intrinsic_Size (Doc : XML.Document; Width, Height : out Long_Float) return Boolean;

   --  Draw a document into Width x Height pixels, its intrinsic size
   --  stretched to fill them.
   --
   --  @param Doc The document.
   --  @param Width The width drawn at.
   --  @param Height The height drawn at.
   --  @param Bounds What decoding an embedded picture may cost.
   --  @param Result The pixels when Status is Decoded.
   --  @param Status How the drawing went.
   --  @param Links Each a element with an href that draws something, the
   --    box around what it draws in pixels, in document order.
   procedure Draw
     (Doc : XML.Document; Width, Height : Positive; Bounds : Limits; Result : out Image; Status : out Outcome;
      Links : out Link_Areas.Vector);

end Imagelib.Codecs.SVG.Drawing;
