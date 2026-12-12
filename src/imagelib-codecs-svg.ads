--  SVG at icon grade: what freedesktop icon themes draw with -- paths and
--  the basic shapes, fill and stroke (with joins, caps, miter limits and
--  dashes), linear and radial gradients, transforms, groups, use/defs/symbol,
--  opacity, clip paths and masks, presentation attributes, style attributes
--  and a simple <style> sheet (element, class and id selectors) -- rendered
--  anti-aliased at any size. No text, filters, scripting or animation: an
--  element it cannot draw is left out, the rest is drawn.
package Imagelib.Codecs.SVG is

   --  The size the document declares: its width and height (in px, or units
   --  converted at 96 dpi), else its viewBox's.
   --
   --  @param Data The SVG document (UTF-8 XML).
   --  @param Width The declared width when True, rounded up.
   --  @param Height The declared height when True, rounded up.
   --  @return True when a size was found.
   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean;

   --  Render the document into Width x Height pixels, its viewBox fitted
   --  as its preserveAspectRatio says (default xMidYMid meet).
   --
   --  @param Data The SVG document.
   --  @param Width The width drawn at.
   --  @param Height The height drawn at.
   --  @param Bounds What the render may cost.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the render went.
   procedure Render
     (Data   : Byte_Array;
      Width  : Positive;
      Height : Positive;
      Bounds : Limits;
      Result : out Image;
      Status : out Outcome);

end Imagelib.Codecs.SVG;
