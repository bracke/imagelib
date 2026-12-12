with Ada.Containers.Vectors;
with Ada.Finalization;

with Imagelib.Codecs.SVG.Geometry;

--  The scan converter: polygons in device space to anti-aliased coverage,
--  as cairo's makes it. A pixel row is cut into strips, the fill rule
--  (non-zero or even-odd) picks the spans inside each, and the two edges
--  bounding a span add their exact trapezoid areas to the row's cells. A
--  polygon of vertical edges alone is cut where edges start and end, so its
--  coverage is exact, as cairo's for boxes is; any other is cut into
--  fifteenths with its edges' ends moved onto them, as cairo's tor scan
--  converter places them.
private package Imagelib.Codecs.SVG.Raster is

   use Imagelib.Codecs.SVG.Geometry;

   type Fill_Rule is (Non_Zero, Even_Odd);

   type Float_Array is array (Natural range <>) of Float;

   type Float_Array_Access is access Float_Array;

   --  A heap array of floats, freed with its holder.
   type Buffer is new Ada.Finalization.Limited_Controlled with record
      Data : Float_Array_Access;
   end record;

   overriding procedure Finalize (B : in out Buffer);

   --  Give a buffer Length zeroed floats.
   --
   --  @param B The buffer.
   --  @param Length How many.
   procedure Allocate (B : in out Buffer; Length : Natural);

   --  A polygon edge, top to bottom, with the winding it adds.
   type Edge is record
      X0, Y0, X1, Y1 : Real;
      Winding        : Integer;
   end record;

   package Edge_Vectors is new Ada.Containers.Vectors (Positive, Edge);

   --  Add a line of a polygon.
   --
   --  @param Edges The polygon's edges.
   --  @param From Where the line starts.
   --  @param To Where it ends.
   procedure Add_Line (Edges : in out Edge_Vectors.Vector; From, To : Point);

   --  Add polylines, each closed, as a polygon's edges.
   --
   --  @param Edges The polygon's edges.
   --  @param Lines The polylines.
   procedure Add_Polylines (Edges : in out Edge_Vectors.Vector; Lines : Polylines);

   --  The pixels a coverage touches: columns X0 .. X1, rows Y0 .. Y1; empty
   --  when X0 > X1.
   type Pixel_Box is record
      X0, Y0, X1, Y1 : Integer;
   end record;

   Empty_Box : constant Pixel_Box := (0, 0, -1, -1);

   --  Scan-convert a polygon into a coverage plane of Width x Height
   --  floats (0 .. 1), which must be zero within the box returned; the
   --  caller clears it there after use.
   --
   --  @param Edges The polygon.
   --  @param Rule Its fill rule.
   --  @param Width The plane's width.
   --  @param Height The plane's height.
   --  @param Coverage The plane.
   --  @param Box The pixels written.
   procedure Rasterize
     (Edges    : Edge_Vectors.Vector;
      Rule     : Fill_Rule;
      Width    : Positive;
      Height   : Positive;
      Coverage : in out Float_Array;
      Box      : out Pixel_Box);

end Imagelib.Codecs.SVG.Raster;
