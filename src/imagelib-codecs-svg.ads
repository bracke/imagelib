--  SVG at icon grade: what freedesktop icon themes draw with -- paths and
--  the basic shapes, fill and stroke (with joins, caps, miter limits and
--  dashes), linear and radial gradients (focal points, spread methods, href
--  inheritance), transforms, viewBox and preserveAspectRatio, nested svg,
--  groups, use/defs/symbol, switch, opacity, clip paths and luminance masks,
--  presentation attributes, style attributes and a <style> sheet (type,
--  class, id, attribute and descendant selectors), and rasters embedded as
--  data: URIs -- rendered anti-aliased at any size, to match librsvg.
--
--  Patterns (patternUnits, patternContentUnits, patternTransform, viewBox,
--  href inheritance) paint fills and strokes: the tile drawn at device
--  resolution and repeated through cairo's Catmull-Rom filter. Markers
--  (marker-start, -mid, -end and the marker shorthand in CSS) go on paths,
--  lines, polylines and polygons as librsvg places them, with markerUnits,
--  refX/refY, orient (auto, auto-start-reverse, an angle), viewBox and
--  overflow clipping.
--
--  Filters run as librsvg runs them, on 8-bit premultiplied surfaces in
--  linearRGB or sRGB: feGaussianBlur, feOffset, feFlood, feComposite (with
--  arithmetic), feMerge, feBlend (every mode), feColorMatrix,
--  feComponentTransfer, feMorphology, feConvolveMatrix, feTile, feImage (an
--  element of the document or a data: URI), feDropShadow, feTurbulence (the
--  specification's Perlin noise), feDisplacementMap, and feDiffuseLighting
--  and feSpecularLighting (distant, point and spot lights, surfaceScale,
--  kernelUnitLength), with filter and primitive regions and units and result
--  chaining. BackgroundImage and BackgroundAlpha show what lies under the
--  element, as librsvg's snapshot of its layers does.
--
--  Text: text, tspan and a, with x, y, dx, dy and rotate lists (as the
--  specification has them; librsvg takes only a list's first value and
--  ignores rotate), text-anchor per chunk, font-family (generic families
--  and common metric aliases mapped as fontconfig maps them), font-size,
--  font-weight, font-style, letter-spacing, word-spacing (which librsvg
--  ignores), xml:space, kerning from GPOS or kern, and fill and stroke on
--  the glyph outlines through the same paths as shapes. Fonts come from
--  Fonts (TrueType glyf, CFF and CFF2 outlines, CID-keyed fonts included);
--  text with no font installed is left out.
--  No textPath (librsvg draws none), no bidi or complex shaping, no
--  ligatures and no font fallback per character.
--
--  No scripting or animation: an element it cannot draw is left out, the
--  rest is drawn.
--
--  The work lives in private children: XML (the parser), CSS, Styles (the
--  cascade), Geometry (paths, transforms), Stroker, Raster (the scan
--  converter), Images (data: URIs), Surfaces and Filters (filter effects),
--  Fonts (font discovery and glyph outlines) and Drawing (the tree walk and
--  paint).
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
