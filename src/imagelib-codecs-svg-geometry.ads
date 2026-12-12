with Ada.Containers.Vectors;

--  Points, affine matrices, paths of lines and cubic Béziers, and the
--  parsers for SVG's number lists, path data and transform lists. Every
--  curve SVG has -- quadratics, smooth curves, elliptical arcs -- becomes a
--  cubic here, so the rest of the renderer knows lines and cubics alone.
private package Imagelib.Codecs.SVG.Geometry is

   subtype Real is Long_Float;

   type Point is record
      X, Y : Real := 0.0;
   end record;

   --  An affine map: x' = A x + C y + E, y' = B x + D y + F.
   type Matrix is record
      A, B, C, D, E, F : Real;
   end record;

   Identity : constant Matrix := (1.0, 0.0, 0.0, 1.0, 0.0, 0.0);

   --  The map applying R first, then L.
   --
   --  @param L The outer map.
   --  @param R The inner map.
   --  @return L after R.
   function "*" (L, R : Matrix) return Matrix;

   --  A point mapped.
   --
   --  @param M The map.
   --  @param P The point.
   --  @return M (P).
   function Apply (M : Matrix; P : Point) return Point;

   --  A map's inverse.
   --
   --  @param M The map.
   --  @param Inverse Its inverse when Ok.
   --  @param Ok False when M is singular.
   procedure Invert (M : Matrix; Inverse : out Matrix; Ok : out Boolean);

   --  A translation.
   --
   --  @param X Along x.
   --  @param Y Along y.
   --  @return The map.
   function Translation (X, Y : Real) return Matrix is (1.0, 0.0, 0.0, 1.0, X, Y);

   --  A scaling.
   --
   --  @param X Along x.
   --  @param Y Along y.
   --  @return The map.
   function Scaling (X, Y : Real) return Matrix is (X, 0.0, 0.0, Y, 0.0, 0.0);

   --  How much a map enlarges lengths at most: the larger of its columns'
   --  norms, for choosing a flattening tolerance.
   --
   --  @param M The map.
   --  @return The factor.
   function Expansion (M : Matrix) return Real;

   type Rectangle is record
      X0, Y0, X1, Y1 : Real;
   end record;

   --  No points yet: every union with it gives the other operand.
   Empty_Rectangle : constant Rectangle := (Real'Last, Real'Last, Real'First, Real'First);

   --  Whether a rectangle holds no point.
   --
   --  @param R The rectangle.
   --  @return True when empty.
   function Is_Empty (R : Rectangle) return Boolean is (R.X0 > R.X1 or else R.Y0 > R.Y1);

   --  A rectangle grown to hold a point.
   --
   --  @param R The rectangle.
   --  @param P The point.
   procedure Include (R : in out Rectangle; P : Point);

   type Segment_Kind is (Move, Line, Cubic, Close);

   --  One step of a path: Move and Line go to P3; Cubic has controls P1, P2
   --  and ends at P3; Close returns to the subpath's start.
   type Segment is record
      Kind       : Segment_Kind;
      P1, P2, P3 : Point;
      --  A cubic continuing the arc the segment before began: an arc is
      --  one segment to markers.
      Arc_Part   : Boolean := False;
   end record;

   package Segment_Vectors is new Ada.Containers.Vectors (Positive, Segment);

   subtype Path is Segment_Vectors.Vector;

   --  Add a move.
   --
   --  @param P The path.
   --  @param To Where to.
   procedure Move_To (P : in out Path; To : Point);

   --  Add a line.
   --
   --  @param P The path.
   --  @param To Where to.
   procedure Line_To (P : in out Path; To : Point);

   --  Add a cubic.
   --
   --  @param P The path.
   --  @param C1 The first control point.
   --  @param C2 The second control point.
   --  @param To Where to.
   procedure Curve_To (P : in out Path; C1, C2, To : Point);

   --  Close the current subpath.
   --
   --  @param P The path.
   procedure Close_Path (P : in out Path);

   --  Add an elliptical arc as cubics, from From to To, as SVG's "A"
   --  command describes it (its implementation notes, F.6.5 and F.6.6).
   --
   --  @param P The path.
   --  @param From The current point.
   --  @param RX The x radius.
   --  @param RY The y radius.
   --  @param Rotation The ellipse's rotation, degrees.
   --  @param Large The large-arc flag.
   --  @param Sweep The sweep flag.
   --  @param To The end point.
   procedure Arc_To (P : in out Path; From : Point; RX, RY, Rotation : Real; Large, Sweep : Boolean; To : Point);

   --  Parse SVG path data. On an error the path keeps what came before it,
   --  as SVG says to render it.
   --
   --  @param Data The "d" attribute.
   --  @param Result The path.
   --  @param Budget Segments that may still be made; spent as they are.
   procedure Parse_Path (Data : String; Result : out Path; Budget : in out Natural);

   --  Parse a transform list.
   --
   --  @param Data The attribute.
   --  @param Result The map when Ok, Identity otherwise.
   --  @param Ok False when the list is malformed.
   procedure Parse_Transform (Data : String; Result : out Matrix; Ok : out Boolean);

   --  A number at Pos in Text, skipping white space before it.
   --
   --  @param Text The text.
   --  @param Pos Where to start; past the number when Ok.
   --  @param Value The number.
   --  @param Ok False when no number is there.
   procedure Read_Number (Text : String; Pos : in out Natural; Value : out Real; Ok : out Boolean);

   --  Skip white space and at most one comma.
   --
   --  @param Text The text.
   --  @param Pos Moved past them.
   procedure Skip_Separator (Text : String; Pos : in out Natural);

   --  A viewBox: four numbers, width and height positive when Valid.
   type View_Box is record
      X, Y, W, H : Real := 0.0;
      --  Four numbers, width and height positive.
      Valid      : Boolean := False;
      --  A zero width or height: nothing is drawn.
      Empty      : Boolean := False;
   end record;

   --  Where a fitted viewBox is placed along an axis.
   type Align is (Align_Min, Align_Mid, Align_Max);

   --  A preserveAspectRatio value.
   type Aspect is record
      None  : Boolean := False;
      X, Y  : Align := Align_Mid;
      Slice : Boolean := False;
   end record;

   --  Parse a viewBox attribute.
   --
   --  @param Text The attribute.
   --  @return The box (Valid False when it does not parse).
   function Parse_View_Box (Text : String) return View_Box;

   --  Parse a preserveAspectRatio attribute.
   --
   --  @param Text The attribute.
   --  @return The value (xMidYMid meet when it does not parse).
   function Parse_Aspect (Text : String) return Aspect;

   --  The map fitting a viewBox into the viewport X, Y, W, H.
   --
   --  @param VB The viewBox.
   --  @param X The viewport's left.
   --  @param Y The viewport's top.
   --  @param W The viewport's width.
   --  @param H The viewport's height.
   --  @param A How the box is fitted.
   --  @return The map.
   function Fit_Box (VB : View_Box; X, Y, W, H : Real; A : Aspect) return Matrix;

   package Point_Vectors is new Ada.Containers.Vectors (Natural, Point);
   package Natural_Vectors is new Ada.Containers.Vectors (Positive, Natural);
   package Boolean_Vectors is new Ada.Containers.Vectors (Positive, Boolean);

   --  Polylines: subpath K is Points (Starts (K) .. Starts (K + 1) - 1), the
   --  last running to the end, closed when Closed (K).
   type Polylines is record
      Points : Point_Vectors.Vector;
      Starts : Natural_Vectors.Vector;
      Closed : Boolean_Vectors.Vector;
   end record;

   --  The points of subpath K: its first and last index.
   --
   --  @param Lines The polylines.
   --  @param K The subpath.
   --  @param First Its first point's index.
   --  @param Last Its last point's index.
   procedure Bounds_Of (Lines : Polylines; K : Positive; First, Last : out Natural);

   --  A path mapped by M and flattened into polylines, each curve split into
   --  as many lines as keep it within Tolerance of the true curve.
   --
   --  @param P The path.
   --  @param M The map applied first.
   --  @param Tolerance The largest distance from the curve allowed.
   --  @param Result The polylines.
   procedure Flatten (P : Path; M : Matrix; Tolerance : Real; Result : out Polylines);

   --  The bounds of a path mapped by M, curves at their true extent.
   --
   --  @param P The path.
   --  @param M The map.
   --  @return The bounding box (empty for an empty path).
   function Bounds (P : Path; M : Matrix) return Rectangle;

end Imagelib.Codecs.SVG.Geometry;
