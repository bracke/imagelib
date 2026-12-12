with Imagelib.Codecs.SVG.Geometry;
with Imagelib.Codecs.SVG.Raster;
with Imagelib.Codecs.SVG.Styles;
with Imagelib.Codecs.SVG.XML;

--  Filter effects: a filter element's primitives run as a graph over the
--  drawn element, as librsvg runs them -- the filter region and each
--  primitive's subregion (filterUnits, primitiveUnits), in, in2 and result
--  chaining, SourceGraphic, SourceAlpha, FillPaint and StrokePaint, and
--  color-interpolation-filters (linearRGB by default).
--
--  Primitives: feGaussianBlur, feOffset, feFlood, feComposite (every
--  operator, arithmetic too), feMerge, feBlend (every mode), feColorMatrix,
--  feComponentTransfer (table, discrete, linear, gamma), feMorphology,
--  feConvolveMatrix, feTile, feDropShadow, feImage of an element in the
--  document or a data: URI, feTurbulence (the specification's Perlin noise,
--  stitching too), feDisplacementMap, and feDiffuseLighting and
--  feSpecularLighting under a distant, point or spot light. A filter with no
--  primitive at all draws nothing, as librsvg's. BackgroundImage and
--  BackgroundAlpha are what lies under the element, as librsvg's snapshot of
--  its layers has it.
--
--  Where librsvg refuses a filter this does too: a lighting primitive
--  without exactly one light leaves the element unfiltered, and a specular
--  exponent outside 1 .. 128 leaves it out.
private package Imagelib.Codecs.SVG.Filters is

   use Imagelib.Codecs.SVG.Geometry;

   --  What the filtering may still spend, in pixels processed, over a whole
   --  drawing: each primitive costs at least the canvas's pixel count, a
   --  blur six times it; a canvas of a million pixels gets some eight
   --  blurs, half a second or so of work.
   Max_Work : constant := 50_000_000;

   --  Run a filter over an element's layer.
   --
   --  @param Doc The document.
   --  @param Filter_Node The filter element.
   --  @param Layer The element drawn (premultiplied floats, 4 a pixel), its
   --    filtered result on return.
   --  @param Width The canvas width.
   --  @param Height The canvas height.
   --  @param CTM The element's user space to device space.
   --  @param Box The element's bounding box in user space.
   --  @param VP_W The viewport width percentages refer to.
   --  @param VP_H The viewport height.
   --  @param Bounds What decoding an embedded picture may cost.
   --  @param Work The work budget left; spent.
   --  @param Style_Of The computed style of an element where it stands.
   --  @param Lookup The element an id names, or XML.No_Node.
   --  @param Draw_Element Draw an element (feImage) with the given user
   --    space, its style inherited from a parent element's, into a layer.
   --  @param Paint_Layer Fill a layer with the element's fill (True) or
   --    stroke paint.
   --  @param Backdrop Fill a layer with what lies under the element's
   --    (BackgroundImage).
   procedure Apply
     (Doc          : XML.Document;
      Filter_Node  : XML.Node_Id;
      Layer        : in out Raster.Float_Array;
      Width        : Positive;
      Height       : Positive;
      CTM          : Matrix;
      Box          : Rectangle;
      VP_W, VP_H   : Real;
      Bounds       : Limits;
      Work         : in out Natural;
      Style_Of     : not null access function (N : XML.Node_Id) return Styles.Style;
      Lookup       : not null access function (Id : String) return XML.Node_Id;
      Draw_Element : not null access procedure
        (N : XML.Node_Id; Parent : XML.Node_Id; M : Matrix; Into : Raster.Float_Array_Access);
      Paint_Layer  : not null access procedure (Fill : Boolean; Into : Raster.Float_Array_Access);
      Backdrop     : not null access procedure (Into : Raster.Float_Array_Access));

end Imagelib.Codecs.SVG.Filters;
