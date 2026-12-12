with Imagelib.Codecs.SVG.Geometry;
with Imagelib.Codecs.SVG.Raster;

--  Strokes as polygons: a flattened path, in user space, outlined into the
--  pieces its stroke covers -- a quadrilateral for each segment, a wedge for
--  each join, a cap at each open end -- all wound the same way, so filling
--  them together by the non-zero rule paints their union, anti-aliased in
--  one pass with no seams. Dashes cut the path first.
private package Imagelib.Codecs.SVG.Stroker is

   use Imagelib.Codecs.SVG.Geometry;

   type Line_Join is (Miter_Join, Round_Join, Bevel_Join);
   type Line_Cap is (Butt_Cap, Round_Cap, Square_Cap);

   type Real_Array is array (Positive range <>) of Real;

   --  How a stroke is drawn, in user units.
   type Stroke_Style (Dash_Count : Natural) is record
      Width       : Real;
      Join        : Line_Join;
      Cap         : Line_Cap;
      Miter_Limit : Real;
      Dashes      : Real_Array (1 .. Dash_Count);
      Dash_Offset : Real;
   end record;

   --  Outline a stroke and add its polygons, mapped to device space.
   --
   --  @param Lines The path flattened in user space.
   --  @param Style The stroke's style.
   --  @param M The map from user to device space.
   --  @param Tolerance How far, in user units, a round join or cap may stray
   --    from its true arc.
   --  @param Edges Where the polygons go.
   procedure Stroke
     (Lines     : Polylines;
      Style     : Stroke_Style;
      M         : Matrix;
      Tolerance : Real;
      Edges     : in out Raster.Edge_Vectors.Vector);

end Imagelib.Codecs.SVG.Stroker;
