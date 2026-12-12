with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Numerics.Long_Elementary_Functions;
with Ada.Strings.Hash;

with Imagelib.Codecs.SVG.Images;
with Imagelib.Codecs.SVG.Surfaces;

package body Imagelib.Codecs.SVG.Filters is

   use Ada.Numerics.Long_Elementary_Functions;
   use Imagelib.Codecs.SVG.Surfaces;
   use type XML.Node_Id;
   use type Styles.Unit;
   use type Styles.Interpolation;
   use type Styles.Paint_Kind;

   subtype Node_Id is XML.Node_Id;

   --  What the results a filter keeps by name may hold, in bytes.
   Max_Kept_Bytes : constant := 256 * 1024 * 1024;

   --  A primitive's result: its surface and its subregion.
   type Output is record
      S   : Surface;
      Box : Pixel_Rect;
   end record;

   package Output_Maps is new Ada.Containers.Indefinite_Hashed_Maps (String, Output, Ada.Strings.Hash, "=");

   type Input_Kind is
     (In_Unspecified, In_Source_Graphic, In_Source_Alpha, In_Background_Image, In_Background_Alpha, In_Fill_Paint,
      In_Stroke_Paint, In_Named);

   --  Filtering gives up: over budget, or a transform that cannot be undone.
   Abandon : exception;

   --  The filter is refused, and the element drawn as if it had none.
   Unfiltered : exception;

   function Trim (Text : String) return String renames Styles.Trim;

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
      Backdrop     : not null access procedure (Into : Raster.Float_Array_Access))
   is
      Pixels : constant Natural := Width * Height;

      function Get (N : Node_Id; Attribute : String) return String is (XML.Get (Doc, N, Attribute));
      function Has (N : Node_Id; Attribute : String) return Boolean is (XML.Has (Doc, N, Attribute));
      function Name (N : Node_Id) return String is (XML.Name (Doc, N));

      function Is_SVG (N : Node_Id; Element : String) return Boolean is
        (N /= XML.No_Node and then not XML.Is_Foreign (Doc, N) and then XML.Name (Doc, N) = Element);

      Filter_Bounding    : constant Boolean := Trim (Get (Filter_Node, "filterUnits")) /= "userSpaceOnUse";
      Primitive_Bounding : constant Boolean := Trim (Get (Filter_Node, "primitiveUnits")) = "objectBoundingBox";

      Bbox : constant Rectangle := (if Is_Empty (Box) then (0.0, 0.0, 0.0, 0.0) else Box);
      Bbox_Matrix : constant Matrix := (Bbox.X1 - Bbox.X0, 0.0, 0.0, Bbox.Y1 - Bbox.Y0, Bbox.X0, Bbox.Y0);

      Affine  : constant Matrix := (if Filter_Bounding then CTM * Bbox_Matrix else CTM);
      PAffine : constant Matrix := (if Primitive_Bounding then CTM * Bbox_Matrix else CTM);
      PInverse : Matrix;

      Source  : Surface;
      Region  : Real_Rect;
      Region_Box : Pixel_Rect;
      Results : Output_Maps.Map;
      Kept    : Natural := 0;
      Last    : Output;
      Has_Last : Boolean := False;

      procedure Spend (Factor : Positive := 1) is
         Cost : constant Natural := Natural'Max (1, Pixels) * Factor;
      begin
         if Work < Cost then
            Work := 0;
            raise Abandon;
         end if;
         Work := Work - Cost;
      end Spend;

      function Diagonal return Real is (Sqrt ((VP_W * VP_W + VP_H * VP_H) / 2.0));

      --  A length of a filter or primitive attribute in its units' space.
      function Single (V : Real) return Real is (Real (Float (V)));

      function Measure (N : Node_Id; Attribute : String; Bounding : Boolean; Axis : Character;
                        Value : out Real) return Boolean
      is
         L  : Styles.Length;
         Ok : Boolean;
      begin
         Value := 0.0;
         if not Has (N, Attribute) then
            return False;
         end if;
         Styles.Parse_Length (Get (N, Attribute), L, Ok);
         if not Ok then
            return False;
         end if;
         --  librsvg reads lengths as single precision: a region at -10%
         --  lies a hair outside a whole pixel, and takes the pixel in.
         if L.Unit = Styles.Percent then
            Value := Single (L.Value / 100.0)
              * (if Bounding then 1.0 else (case Axis is when 'x' => VP_W, when 'y' => VP_H, when others => Diagonal));
         else
            L.Value := Single (L.Value);
            Value := Styles.Resolve
              (L, (if Bounding then 1.0
                   else (case Axis is when 'x' => VP_W, when 'y' => VP_H, when others => Diagonal)),
               Style_Of (N).Font_Size);
         end if;
         return True;
      end Measure;

      --  The bounding box of a rectangle mapped.
      function Map (M : Matrix; R : Real_Rect) return Real_Rect is
         Result : Rectangle := Empty_Rectangle;
      begin
         Include (Result, Apply (M, (R.X0, R.Y0)));
         Include (Result, Apply (M, (R.X1, R.Y0)));
         Include (Result, Apply (M, (R.X0, R.Y1)));
         Include (Result, Apply (M, (R.X1, R.Y1)));
         return (Result.X0, Result.Y0, Result.X1, Result.Y1);
      end Map;

      function Intersection (L, R : Real_Rect) return Real_Rect is
         Result : constant Real_Rect :=
           (Real'Max (L.X0, R.X0), Real'Max (L.Y0, R.Y0), Real'Min (L.X1, R.X1), Real'Min (L.Y1, R.Y1));
      begin
         return (if Result.X0 > Result.X1 or else Result.Y0 > Result.Y1 then (0.0, 0.0, 0.0, 0.0) else Result);
      end Intersection;

      ------------------------------------------------------------------------
      --  Inputs
      ------------------------------------------------------------------------

      type Input is record
         Kind : Input_Kind := In_Unspecified;
         Id   : Natural := 0;
         --  In_Named: the node whose attribute names it, and which.
         From : Node_Id := XML.No_Node;
         Attr : Natural := 0;
      end record;

      function Input_Of (N : Node_Id; Attribute : String) return Input is
         T : constant String := Trim (Get (N, Attribute));
      begin
         if T = "" then
            return (others => <>);
         elsif T = "SourceGraphic" then
            return (Kind => In_Source_Graphic, others => <>);
         elsif T = "SourceAlpha" then
            return (Kind => In_Source_Alpha, others => <>);
         elsif T = "BackgroundImage" then
            return (Kind => In_Background_Image, others => <>);
         elsif T = "BackgroundAlpha" then
            return (Kind => In_Background_Alpha, others => <>);
         elsif T = "FillPaint" then
            return (Kind => In_Fill_Paint, others => <>);
         elsif T = "StrokePaint" then
            return (Kind => In_Stroke_Paint, others => <>);
         end if;
         return (Kind => In_Named, From => N, Attr => (if Attribute = "in" then 1 else 2), others => <>);
      end Input_Of;

      --  A resolved input: its surface, subregion, and whether it is a
      --  standard one (whose subregion is the filter region).
      type Resolved is record
         O        : Output;
         Standard : Boolean := True;
      end record;

      function Fill_Paint (Fill : Boolean) return Surface is
         Into : Raster.Buffer;
      begin
         Raster.Allocate (Into, 4 * Pixels);
         Paint_Layer (Fill, Into.Data);
         return From_Layer (Into.Data.all, Width, Height);
      end Fill_Paint;

      Background      : Surface;
      Background_Made : Boolean := False;

      --  BackgroundImage: what lies under the element, made when first asked.
      function Background_Image return Surface is
      begin
         if not Background_Made then
            declare
               Into : Raster.Buffer;
            begin
               Spend;
               Raster.Allocate (Into, 4 * Pixels);
               Backdrop (Into.Data);
               Background := From_Layer (Into.Data.all, Width, Height);
               Background_Made := True;
            end;
         end if;
         return Background;
      end Background_Image;

      function Get_Input (I : Input; Space : Styles.Interpolation; Named : String := "") return Resolved is
         R : Resolved;
      begin
         case I.Kind is
            when In_Unspecified =>
               if Has_Last then
                  R := (Last, False);
               else
                  R := ((Source, Region_Box), True);
               end if;
            when In_Source_Graphic =>
               R := ((Source, Region_Box), True);
            when In_Source_Alpha =>
               R := ((Extract_Alpha (Source, Region_Box), Region_Box), True);
            when In_Background_Image =>
               R := ((Background_Image, Region_Box), True);
            when In_Background_Alpha =>
               R := ((Extract_Alpha (Background_Image, Region_Box), Region_Box), True);
            when In_Fill_Paint | In_Stroke_Paint =>
               R := ((Fill_Paint (I.Kind = In_Fill_Paint), Region_Box), True);
            when In_Named =>
               if Results.Contains (Named) then
                  R := (Results.Element (Named), False);
               else
                  return Get_Input ((others => <>), Space);
               end if;
         end case;
         case Space is
            when Styles.Interpolation_Auto => null;
            when Styles.Interpolation_Linear => R.O.S := To_Linear (R.O.S, R.O.Box);
            when Styles.Interpolation_SRGB => R.O.S := To_SRGB (R.O.S, R.O.Box);
         end case;
         return R;
      end Get_Input;

      function Input_Name (I : Input) return String is
        (if I.Kind = In_Named then Trim (Get (I.From, (if I.Attr = 1 then "in" else "in2"))) else "");

      function Fetch (N : Node_Id; Attribute : String; Space : Styles.Interpolation) return Resolved is
         I : constant Input := Input_Of (N, Attribute);
      begin
         return Get_Input (I, Space, Input_Name (I));
      end Fetch;

      ------------------------------------------------------------------------
      --  Subregions
      ------------------------------------------------------------------------

      --  librsvg's BoundsBuilder: the union of the inputs' subregions (the
      --  filter region if a standard input is among them, or none is), with
      --  x, y, width and height put in where given, cut to the filter region.
      type Bounds_Builder is record
         Standard : Boolean := False;
         Any      : Boolean := False;
         Rect     : Real_Rect;
      end record;

      procedure Add (B : in out Bounds_Builder; R : Resolved) is
      begin
         if B.Standard then
            return;
         end if;
         if R.Standard then
            B.Standard := True;
         else
            declare
               Input_Rect : constant Real_Rect :=
                 Map (PInverse, (Real (R.O.Box.X0), Real (R.O.Box.Y0), Real (R.O.Box.X1), Real (R.O.Box.Y1)));
            begin
               if B.Any then
                  B.Rect := (Real'Min (B.Rect.X0, Input_Rect.X0), Real'Min (B.Rect.Y0, Input_Rect.Y0),
                             Real'Max (B.Rect.X1, Input_Rect.X1), Real'Max (B.Rect.Y1, Input_Rect.Y1));
               else
                  B.Rect := Input_Rect;
                  B.Any := True;
               end if;
            end;
         end if;
      end Add;

      --  The subregion, device space, before it is cut to the filter region.
      function Unclipped (B : Bounds_Builder; N : Node_Id) return Real_Rect is
         R : Real_Rect := (if B.Any and then not B.Standard then B.Rect else Map (PInverse, Region));
         V : Real;
      begin
         if N /= XML.No_Node then
            if Measure (N, "x", Primitive_Bounding, 'x', V) then
               R := (V, R.Y0, V + (R.X1 - R.X0), R.Y1);
            end if;
            if Measure (N, "y", Primitive_Bounding, 'y', V) then
               R := (R.X0, V, R.X1, V + (R.Y1 - R.Y0));
            end if;
            if Measure (N, "width", Primitive_Bounding, 'x', V) and then V >= 0.0 then
               R.X1 := R.X0 + V;
            end if;
            if Measure (N, "height", Primitive_Bounding, 'y', V) and then V >= 0.0 then
               R.Y1 := R.Y0 + V;
            end if;
         end if;
         return Map (PAffine, R);
      end Unclipped;

      --  The subregion, device space, cut to the filter region.
      function Compute (B : Bounds_Builder; N : Node_Id) return Real_Rect is
        (Intersection (Unclipped (B, N), Region));

      ------------------------------------------------------------------------
      --  Attribute values
      ------------------------------------------------------------------------

      --  One number, or two ("a b"); the second is the first when absent.
      procedure Number_Pair (N : Node_Id; Attribute : String; A, B : in out Real) is
         T   : constant String := Get (N, Attribute);
         Pos : Natural := T'First;
         V1, V2 : Real;
         Ok  : Boolean;
      begin
         if not Has (N, Attribute) then
            return;
         end if;
         Read_Number (T, Pos, V1, Ok);
         if not Ok then
            return;
         end if;
         Skip_Separator (T, Pos);
         if Pos > T'Last then
            A := V1;
            B := V1;
            return;
         end if;
         Read_Number (T, Pos, V2, Ok);
         Skip_Separator (T, Pos);
         if Ok and then Pos > T'Last then
            A := V1;
            B := V2;
         end if;
      end Number_Pair;

      function Number (N : Node_Id; Attribute : String; Default : Real) return Real is
         T   : constant String := Trim (Get (N, Attribute));
         Pos : Natural := T'First;
         V   : Real;
         Ok  : Boolean;
      begin
         Read_Number (T, Pos, V, Ok);
         return (if Ok and then Pos > T'Last then V else Default);
      end Number;

      --  A number kept far from overflow when squared or multiplied.
      function Bounded (N : Node_Id; Attribute : String; Default : Real) return Real is
        (Real'Max (-1.0E100, Real'Min (1.0E100, Number (N, Attribute, Default))));

      --  A distance in primitive units, in device pixels along each axis.
      procedure Distance (DX, DY : Real; X, Y : out Real) is
      begin
         X := PAffine.A * DX + PAffine.C * DY;
         Y := PAffine.B * DX + PAffine.D * DY;
      end Distance;

      ------------------------------------------------------------------------
      --  The primitives
      ------------------------------------------------------------------------

      procedure Store (N : Node_Id; O : Output) is
         Result_Name : constant String := (if N = XML.No_Node then "" else Trim (Get (N, "result")));
      begin
         if Result_Name /= "" then
            if not Results.Contains (Result_Name) then
               Kept := Kept + 4 * Pixels;
               if Kept > Max_Kept_Bytes then
                  raise Abandon;
               end if;
            end if;
            Results.Include (Result_Name, O);
         end if;
         Last := O;
         Has_Last := True;
      end Store;

      function Space_Of (N : Node_Id) return Styles.Interpolation is (Style_Of (N).Filter_Space);

      procedure Blur (N : Node_Id; In1 : Resolved; Std_X0, Std_Y0 : Real; Edges : Edge_Mode; Store_At : Node_Id) is
         B : Bounds_Builder;
         Std_X, Std_Y : Real;
      begin
         Add (B, In1);
         declare
            Sub : constant Pixel_Rect := Outward (Compute (B, N));
         begin
            if Std_X0 <= 0.0 and then Std_Y0 <= 0.0 then
               Store (Store_At, (In1.O.S, Sub));
               return;
            end if;
            Distance (Std_X0, Std_Y0, Std_X, Std_Y);
            Spend (6);
            Store (Store_At, (Gaussian_Blur (In1.O.S, Sub, abs Std_X, abs Std_Y, Edges), Sub));
         end;
      end Blur;

      procedure Move (N : Node_Id; In1 : Resolved; DX0, DY0 : Real; Store_At : Node_Id) is
         B : Bounds_Builder;
         DX, DY : Real;
      begin
         Add (B, In1);
         declare
            Sub : constant Real_Rect := Compute (B, N);
         begin
            Distance (DX0, DY0, DX, DY);
            Store (Store_At, (Offset (In1.O.S, Sub, DX, DY), Outward (Sub)));
         end;
      end Move;

      procedure Flood_Color (N : Node_Id; R, G, B, A : Real; Store_At : Node_Id) is
         Builder : constant Bounds_Builder := (others => <>);
         Sub : constant Pixel_Rect := Outward (Compute (Builder, N));
      begin
         Store (Store_At, (Flood (Width, Height, Sub, R, G, B, A), Sub));
      end Flood_Color;

      procedure Composite (N : Node_Id; In1, In2 : Resolved; Op : Operator; Store_At : Node_Id) is
         B : Bounds_Builder;
      begin
         Add (B, In1);
         Add (B, In2);
         declare
            Sub : constant Pixel_Rect := Outward (Compute (B, N));
         begin
            Store (Store_At, (Compose (In1.O.S, In2.O.S, Sub, Op), Sub));
         end;
      end Composite;

      --  feMerge: its nodes' inputs over one another.
      procedure Merge (N : Node_Id; Nodes : Node_Id; Extra : Boolean) is
         B   : Bounds_Builder;
         C   : Node_Id;
         Sub : Pixel_Rect;
         Result : Surface;
         First  : Boolean := True;
      begin
         --  Extra: feDropShadow's merge, of the last result and SourceGraphic.
         if Extra then
            Add (B, Get_Input ((others => <>), Styles.Interpolation_Linear));
            Add (B, Get_Input ((Kind => In_Source_Graphic, others => <>), Styles.Interpolation_Linear));
         else
            C := XML.First_Child (Doc, Nodes);
            while C /= XML.No_Node loop
               if Is_SVG (C, "feMergeNode") then
                  Add (B, Fetch (C, "in", Space_Of (C)));
               end if;
               C := XML.Next_Sibling (Doc, C);
            end loop;
         end if;
         Sub := Outward (Compute (B, N));

         declare
            procedure One (R : Resolved) is
            begin
               if First then
                  Result := R.O.S;
                  First := False;
               else
                  Result := Compose (R.O.S, Result, Sub, Op_Over);
               end if;
            end One;
         begin
            if Extra then
               One (Get_Input ((others => <>), Styles.Interpolation_Linear));
               One (Get_Input ((Kind => In_Source_Graphic, others => <>), Styles.Interpolation_Linear));
            else
               C := XML.First_Child (Doc, Nodes);
               while C /= XML.No_Node loop
                  if Is_SVG (C, "feMergeNode") then
                     One (Fetch (C, "in", Space_Of (C)));
                  end if;
                  C := XML.Next_Sibling (Doc, C);
               end loop;
            end if;
         end;
         if First then
            Result := Blank (Width, Height, Alpha_Only);
         end if;
         Store ((if Extra then XML.No_Node else N), (Result, Sub));
      end Merge;

      procedure Color_Matrix_Primitive (N : Node_Id) is
         Kind   : constant String := Trim (Get (N, "type"));
         Values : constant String := Get (N, "values");
         M      : Color_Matrix :=
           [0 => [1.0, 0.0, 0.0, 0.0, 0.0], 1 => [0.0, 1.0, 0.0, 0.0, 0.0],
            2 => [0.0, 0.0, 1.0, 0.0, 0.0], 3 => [0.0, 0.0, 0.0, 1.0, 0.0]];
         Pos    : Natural := Values'First;
         V      : Real;
         Ok     : Boolean;

         function Single return Boolean is
         begin
            Read_Number (Values, Pos, V, Ok);
            Skip_Separator (Values, Pos);
            return Ok and then Pos > Values'Last;
         end Single;
      begin
         if Kind = "saturate" then
            if not (Has (N, "values") and then Single) then
               V := 1.0;
            end if;
            M := [0 => [0.213 + 0.787 * V, 0.715 - 0.715 * V, 0.072 - 0.072 * V, 0.0, 0.0],
                  1 => [0.213 - 0.213 * V, 0.715 + 0.285 * V, 0.072 - 0.072 * V, 0.0, 0.0],
                  2 => [0.213 - 0.213 * V, 0.715 - 0.715 * V, 0.072 + 0.928 * V, 0.0, 0.0],
                  3 => [0.0, 0.0, 0.0, 1.0, 0.0]];
         elsif Kind = "hueRotate" then
            if not (Has (N, "values") and then Single) then
               V := 0.0;
            end if;
            declare
               A  : constant Real := V * Ada.Numerics.Pi / 180.0;
               CA : constant Real := Cos (A);
               SA : constant Real := Sin (A);
            begin
               M := [0 => [0.213 + CA * 0.787 - SA * 0.213, 0.715 - CA * 0.715 - SA * 0.715,
                           0.072 - CA * 0.072 + SA * 0.928, 0.0, 0.0],
                     1 => [0.213 - CA * 0.213 + SA * 0.143, 0.715 + CA * 0.285 + SA * 0.140,
                           0.072 - CA * 0.072 - SA * 0.283, 0.0, 0.0],
                     2 => [0.213 - CA * 0.213 - SA * 0.787, 0.715 - CA * 0.715 + SA * 0.715,
                           0.072 + CA * 0.928 + SA * 0.072, 0.0, 0.0],
                     3 => [0.0, 0.0, 0.0, 1.0, 0.0]];
            end;
         elsif Kind = "luminanceToAlpha" then
            M := [0 => [0.0, 0.0, 0.0, 0.0, 0.0], 1 => [0.0, 0.0, 0.0, 0.0, 0.0],
                  2 => [0.0, 0.0, 0.0, 0.0, 0.0], 3 => [0.2126, 0.7152, 0.0722, 0.0, 0.0]];
         elsif Has (N, "values") then
            declare
               Got : Color_Matrix;
            begin
               for Row in 0 .. 3 loop
                  for Col in 0 .. 4 loop
                     Skip_Separator (Values, Pos);
                     Read_Number (Values, Pos, Got (Row, Col), Ok);
                     exit when not Ok;
                  end loop;
                  exit when not Ok;
               end loop;
               Skip_Separator (Values, Pos);
               if Ok and then Pos > Values'Last then
                  M := Got;
               end if;
            end;
         end if;
         declare
            In1 : constant Resolved := Fetch (N, "in", Space_Of (N));
            B   : Bounds_Builder;
         begin
            Add (B, In1);
            declare
               Sub : constant Pixel_Rect := Outward (Compute (B, N));
            begin
               Store (N, (Apply_Matrix (In1.O.S, Sub, M), Sub));
            end;
         end;
      end Color_Matrix_Primitive;

      function Transfer_Of (F : Node_Id) return Transfer is
         Result : Transfer;
         Kind   : constant String := Trim (Get (F, "type"));
      begin
         if Kind = "table" then
            Result.Kind := Transfer_Table;
         elsif Kind = "discrete" then
            Result.Kind := Transfer_Discrete;
         elsif Kind = "linear" then
            Result.Kind := Transfer_Linear;
         elsif Kind = "gamma" then
            Result.Kind := Transfer_Gamma;
         end if;
         declare
            T   : constant String := Get (F, "tableValues");
            Pos : Natural := T'First;
            V   : Real;
            Ok  : Boolean;
            Count : Natural := 0;
         begin
            loop
               Skip_Separator (T, Pos);
               exit when Pos > T'Last or else Count = Max_Table;
               Read_Number (T, Pos, V, Ok);
               if not Ok then
                  Count := 0;
                  exit;
               end if;
               Count := Count + 1;
               Result.Table (Count) := V;
            end loop;
            Result.Count := Count;
         end;
         Result.Slope := Number (F, "slope", 1.0);
         Result.Intercept := Number (F, "intercept", 0.0);
         Result.Amplitude := Number (F, "amplitude", 1.0);
         Result.Exponent := Number (F, "exponent", 1.0);
         Result.Offset := Number (F, "offset", 0.0);
         if Result.Kind in Transfer_Table | Transfer_Discrete and then Result.Count = 0 then
            Result.Kind := Transfer_Identity;
         end if;
         return Result;
      end Transfer_Of;

      procedure Transfer_Primitive (N : Node_Id) is
         Functions : Transfer_Array;
         C : Node_Id := XML.First_Child (Doc, N);
      begin
         --  The last of each kind counts.
         while C /= XML.No_Node loop
            if not XML.Is_Foreign (Doc, C) then
               if Name (C) = "feFuncR" then
                  Functions (0) := Transfer_Of (C);
               elsif Name (C) = "feFuncG" then
                  Functions (1) := Transfer_Of (C);
               elsif Name (C) = "feFuncB" then
                  Functions (2) := Transfer_Of (C);
               elsif Name (C) = "feFuncA" then
                  Functions (3) := Transfer_Of (C);
               end if;
            end if;
            C := XML.Next_Sibling (Doc, C);
         end loop;
         declare
            In1 : constant Resolved := Fetch (N, "in", Space_Of (N));
            B   : Bounds_Builder;
         begin
            Add (B, In1);
            declare
               Sub : constant Pixel_Rect := Outward (Compute (B, N));
            begin
               Store (N, (Component_Transfer (In1.O.S, Sub, Functions), Sub));
            end;
         end;
      end Transfer_Primitive;

      procedure Morphology_Primitive (N : Node_Id) is
         In1 : constant Resolved := Fetch (N, "in", Styles.Interpolation_Auto);
         B   : Bounds_Builder;
         RX, RY : Real := 0.0;
         DX, DY : Real;
      begin
         Add (B, In1);
         Number_Pair (N, "radius", RX, RY);
         declare
            Sub : constant Pixel_Rect := Outward (Compute (B, N));
         begin
            if RX <= 0.0 and then RY <= 0.0 then
               Store (N, (In1.O.S, Sub));
               return;
            end if;
            Distance (RX, RY, DX, DY);
            Spend (4);
            Store (N, (Morphology (In1.O.S, Sub, Trim (Get (N, "operator")) = "dilate", abs DX, abs DY), Sub));
         end;
      end Morphology_Primitive;

      function Edges_Of (N : Node_Id) return Edge_Mode is
        (if Trim (Get (N, "edgeMode")) = "duplicate" then Edge_Duplicate
         elsif Trim (Get (N, "edgeMode")) = "wrap" then Edge_Wrap else Edge_None);

      procedure Convolve_Primitive (N : Node_Id) is
         In1 : constant Resolved := Fetch (N, "in", Space_Of (N));
         B   : Bounds_Builder;
         OX, OY : Real := 3.0;
         Text  : constant String := Get (N, "kernelMatrix");
         Pos   : Natural := Text'First;
         Count : Natural := 0;
         Kernel : Kernel_Array (1 .. 400);
         V     : Real;
         Ok    : Boolean;
         Sub   : Pixel_Rect;
      begin
         Add (B, In1);
         Sub := Outward (Compute (B, N));
         Number_Pair (N, "order", OX, OY);
         if OX < 1.0 or else OY < 1.0 or else OX /= Real'Floor (OX) or else OY /= Real'Floor (OY)
           or else OX * OY > 400.0
         then
            OX := 3.0;
            OY := 3.0;
         end if;
         loop
            Skip_Separator (Text, Pos);
            exit when Pos > Text'Last;
            Read_Number (Text, Pos, V, Ok);
            if not Ok or else Count = Kernel'Last then
               Count := 0;
               exit;
            end if;
            Count := Count + 1;
            Kernel (Count) := V;
         end loop;
         declare
            Columns : constant Positive := Positive (OX);
            Rows    : constant Positive := Positive (OY);
            TX      : Real := Real (Columns / 2);
            TY      : Real := Real (Rows / 2);
            Divisor : Real := Number (N, "divisor", 0.0);
         begin
            if Count /= Columns * Rows then
               --  A kernel of the wrong size: the input, as librsvg gives it.
               Store (N, (In1.O.S, Sub));
               return;
            end if;
            if Has (N, "targetX") then
               TX := Number (N, "targetX", -1.0);
            end if;
            if Has (N, "targetY") then
               TY := Number (N, "targetY", -1.0);
            end if;
            if TX < 0.0 or else TY < 0.0 or else TX >= OX or else TY >= OY
              or else TX /= Real'Floor (TX) or else TY /= Real'Floor (TY)
            then
               return;
            end if;
            if Divisor = 0.0 then
               for I in 1 .. Count loop
                  Divisor := Divisor + Kernel (I);
               end loop;
               if Divisor = 0.0 then
                  Divisor := 1.0;
               end if;
            end if;
            Spend (Count);
            Store (N, (Convolve (In1.O.S, Sub, Columns, Rows, Kernel (1 .. Count), Divisor, Number (N, "bias", 0.0),
                                 Natural (TX), Natural (TY),
                                 (if Has (N, "edgeMode") then Edges_Of (N) else Edge_Duplicate),
                                 Trim (Get (N, "preserveAlpha")) = "true"), Sub));
         end;
      end Convolve_Primitive;

      procedure Tile_Primitive (N : Node_Id) is
         In1 : constant Resolved := Fetch (N, "in", Styles.Interpolation_Auto);
         Builder : constant Bounds_Builder := (others => <>);
         Sub : constant Pixel_Rect := Outward (Compute (Builder, N));
      begin
         if In1.Standard or else Is_Empty (In1.O.Box) then
            Store (N, (In1.O.S, Sub));
         else
            Store (N, (Tile (In1.O.S, In1.O.Box, Sub), Sub));
         end if;
      end Tile_Primitive;

      procedure Image_Primitive (N : Node_Id) is
         Builder : constant Bounds_Builder := (others => <>);
         Sub     : constant Real_Rect := Compute (Builder, N);
         Href    : constant String := Trim (Get (N, "href"));
      begin
         if Href'Length >= 2 and then Href (Href'First) = '#' then
            declare
               Ref : constant Node_Id := Lookup (Href (Href'First + 1 .. Href'Last));
               Drawn : Raster.Buffer;
            begin
               if Ref = XML.No_Node then
                  return;
               end if;
               Raster.Allocate (Drawn, 4 * Pixels);
               Draw_Element (Ref, N, PAffine, Drawn.Data);
               Store (N, (Cut (From_Layer (Drawn.Data.all, Width, Height), Sub), Outward (Sub)));
            end;
         else
            --  A picture, fitted into the subregion before it is cut.
            declare
               Img : Image;
               Ok  : Boolean;
               Full : Real_Rect;
            begin
               Images.Load (Href, Bounds, Img, Ok);
               if not Ok then
                  return;
               end if;
               Full := Unclipped (Builder, N);
               declare
                  Fit : constant Matrix :=
                    Fit_Box ((0.0, 0.0, Real (Img.Width), Real (Img.Height), True, False), Full.X0, Full.Y0,
                             Full.X1 - Full.X0, Full.Y1 - Full.Y0, Parse_Aspect (Get (N, "preserveAspectRatio")));
                  Inverse : Matrix;
                  Got     : Boolean;
                  Drawn   : Raster.Buffer;
                  Box     : constant Pixel_Rect := Outward (Sub);
               begin
                  Invert (Fit, Inverse, Got);
                  if not Got then
                     return;
                  end if;
                  Raster.Allocate (Drawn, 4 * Pixels);
                  for Y in Integer'Max (0, Box.Y0) .. Integer'Min (Height, Box.Y1) - 1 loop
                     for X in Integer'Max (0, Box.X0) .. Integer'Min (Width, Box.X1) - 1 loop
                        declare
                           P   : constant Point := Apply (Inverse, (Real (X) + 0.5, Real (Y) + 0.5));
                           U   : constant Real := P.X - 0.5;
                           V   : constant Real := P.Y - 0.5;
                           X0  : constant Integer := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Floor (U))));
                           Y0  : constant Integer := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Floor (V))));
                           FX  : constant Real := U - Real (X0);
                           FY  : constant Real := V - Real (Y0);
                           K   : constant Natural := 4 * (Y * Width + X);
                        begin
                           for DY in 0 .. 1 loop
                              for DX in 0 .. 1 loop
                                 if X0 + DX in 0 .. Img.Width - 1 and then Y0 + DY in 0 .. Img.Height - 1 then
                                    declare
                                       Q  : constant Natural := 4 * ((Y0 + DY) * Img.Width + X0 + DX);
                                       WT : constant Real :=
                                         (if DX = 0 then 1.0 - FX else FX) * (if DY = 0 then 1.0 - FY else FY);
                                       A  : constant Real := Real (Img.Pixels.Element (Q + 3)) / 255.0;
                                    begin
                                       for C in 0 .. 2 loop
                                          Drawn.Data (K + C) := Drawn.Data (K + C)
                                            + Float (WT * A * Real (Img.Pixels.Element (Q + C)) / 255.0);
                                       end loop;
                                       Drawn.Data (K + 3) := Drawn.Data (K + 3) + Float (WT * A);
                                    end;
                                 end if;
                              end loop;
                           end loop;
                        end;
                     end loop;
                  end loop;
                  Store (N, (Cut (From_Layer (Drawn.Data.all, Width, Height), Sub), Box));
               end;
            end;
         end if;
      end Image_Primitive;

      function Operator_Of (Text : String) return Operator is
        (if Text = "in" then Op_In elsif Text = "out" then Op_Out elsif Text = "atop" then Op_Atop
         elsif Text = "xor" then Op_Xor else Op_Over);

      function Mode_Of (Text : String) return Operator is
        (if Text = "multiply" then Op_Multiply elsif Text = "screen" then Op_Screen
         elsif Text = "darken" then Op_Darken elsif Text = "lighten" then Op_Lighten
         elsif Text = "overlay" then Op_Overlay elsif Text = "color-dodge" then Op_Color_Dodge
         elsif Text = "color-burn" then Op_Color_Burn elsif Text = "hard-light" then Op_Hard_Light
         elsif Text = "soft-light" then Op_Soft_Light elsif Text = "difference" then Op_Difference
         elsif Text = "exclusion" then Op_Exclusion elsif Text = "hue" then Op_Hue
         elsif Text = "saturation" then Op_Saturation elsif Text = "color" then Op_Color
         elsif Text = "luminosity" then Op_Luminosity else Op_Over);

      --  The flood colour of a primitive, straight, its opacity applied.
      procedure Flood_Of (N : Node_Id; R, G, B, A : out Real) is
         S : constant Styles.Style := Style_Of (N);
         C : constant Styles.Color :=
           (if S.Flood_Color.Kind = Styles.Current_Color then S.Current else S.Flood_Color.Value);
      begin
         R := C.R;
         G := C.G;
         B := C.B;
         A := C.A * S.Flood_Opacity;
      end Flood_Of;

      procedure Turbulence_Primitive (N : Node_Id) is
         Builder : constant Bounds_Builder := (others => <>);
         Sub     : constant Pixel_Rect := Outward (Compute (Builder, N));
         P       : Turbulence_Parameters;
         FX, FY  : Real := 0.0;
         Octaves : constant Real := Number (N, "numOctaves", 1.0);
         Seed    : constant Real := Number (N, "seed", 0.0);
         Kind    : constant String := Trim (Get (N, "type"));
      begin
         Number_Pair (N, "baseFrequency", FX, FY);
         if FX >= 0.0 and then FY >= 0.0 then
            P.Base_X := FX;
            P.Base_Y := FY;
         end if;
         if Octaves = Real'Floor (Octaves) then
            P.Octaves := Integer (Real'Max (-1.0E9, Real'Min (1.0E9, Octaves)));
         end if;
         P.Seed := Integer (Real'Truncation (Real'Max (-2.0 ** 31, Real'Min (2.0 ** 31 - 1.0, Seed))));
         P.Fractal := Kind = "fractalNoise";
         P.Stitch := Trim (Get (N, "stitchTiles")) = "stitch";
         --  An octave of four channels costs some nine blur passes' worth.
         Spend (9 * Natural'Max (1, Integer'Min (P.Octaves, Max_Octaves)));
         Store (N, (Turbulence (Width, Height,
                                (if Space_Of (N) = Styles.Interpolation_Linear then Linear_RGB else SRGB),
                                Sub, PInverse, P), Sub));
      end Turbulence_Primitive;

      function Channel_Of (N : Node_Id; Attribute : String) return Natural is
         T : constant String := Trim (Get (N, Attribute));
      begin
         return (if T = "R" then 0 elsif T = "G" then 1 elsif T = "B" then 2 else 3);
      end Channel_Of;

      procedure Displacement_Primitive (N : Node_Id) is
         In1 : constant Resolved := Fetch (N, "in", Styles.Interpolation_Auto);
         In2 : constant Resolved := Fetch (N, "in2", Space_Of (N));
         B   : Bounds_Builder;
         SX, SY : Real;
         Scale : constant Real := Number (N, "scale", 0.0);
      begin
         Add (B, In1);
         Add (B, In2);
         Distance (Scale, Scale, SX, SY);
         Spend (4);
         declare
            Sub : constant Pixel_Rect := Outward (Compute (B, N));
         begin
            Store (N, (Displace (In1.O.S, In2.O.S, Sub, SX, SY, Channel_Of (N, "xChannelSelector"),
                                 Channel_Of (N, "yChannelSelector")), Sub));
         end;
      end Displacement_Primitive;

      procedure Lighting_Primitive (N : Node_Id; Specular : Boolean) is
         P      : Lighting_Parameters;
         Source : Node_Id := XML.No_Node;
         Count  : Natural := 0;
         C      : Node_Id := XML.First_Child (Doc, N);
         Ok     : Boolean;

         --  A distance along z, as librsvg scales it.
         function Depth (D : Real) return Real is (D * Sqrt (PAffine.A ** 2 + PAffine.D ** 2) / Sqrt (2.0));
      begin
         while C /= XML.No_Node loop
            if Is_SVG (C, "feDistantLight") or else Is_SVG (C, "fePointLight") or else Is_SVG (C, "feSpotLight") then
               Source := C;
               Count := Count + 1;
            end if;
            C := XML.Next_Sibling (Doc, C);
         end loop;
         if Count /= 1 then
            --  librsvg refuses a filter with a lighting primitive without
            --  exactly one light, and draws the element unfiltered.
            raise Unfiltered;
         end if;
         P.Specular := Specular;
         P.Surface_Scale := Bounded (N, "surfaceScale", 1.0);
         P.Constant_K := Bounded (N, (if Specular then "specularConstant" else "diffuseConstant"), 1.0);
         if P.Constant_K < 0.0 then
            P.Constant_K := 1.0;
         end if;
         if Specular then
            P.Exponent := Bounded (N, "specularExponent", 1.0);
            if P.Exponent < 1.0 or else P.Exponent > 128.0 then
               --  As librsvg: the filter in error, the element not drawn.
               raise Abandon;
            end if;
         end if;
         declare
            KX, KY : Real := 0.0;
            DX, DY : Real;
         begin
            Number_Pair (N, "kernelUnitLength", KX, KY);
            if KX > 0.0 and then KY > 0.0 then
               Distance (KX, KY, DX, DY);
               if abs DX > 1.0E-3 and then abs DY > 1.0E-3 and then abs DX < 1.0E4 and then abs DY < 1.0E4 then
                  P.Has_Kernel_Unit := True;
                  P.Unit_X := abs DX;
                  P.Unit_Y := abs DY;
               end if;
            end if;
         end;
         declare
            S  : constant Styles.Style := Style_Of (N);
            LC : constant Styles.Color :=
              (if S.Lighting_Color.Kind = Styles.Current_Color then S.Current else S.Lighting_Color.Value);
         begin
            P.R := Real'Rounding (LC.R * 255.0);
            P.G := Real'Rounding (LC.G * 255.0);
            P.B := Real'Rounding (LC.B * 255.0);
         end;
         if Is_SVG (Source, "feDistantLight") then
            P.Source := (Kind => Distant_Light, Azimuth => Bounded (Source, "azimuth", 0.0),
                         Elevation => Bounded (Source, "elevation", 0.0), others => <>);
         else
            declare
               Origin : constant Point := Apply (PAffine, (Bounded (Source, "x", 0.0), Bounded (Source, "y", 0.0)));
            begin
               P.Source := (Kind => Point_Light, X => Origin.X, Y => Origin.Y, Z => Depth (Bounded (Source, "z", 0.0)),
                            others => <>);
            end;
            if Is_SVG (Source, "feSpotLight") then
               declare
                  At_Point : constant Point :=
                    Apply (PAffine, (Bounded (Source, "pointsAtX", 0.0), Bounded (Source, "pointsAtY", 0.0)));
                  DX : constant Real := At_Point.X - P.Source.X;
                  DY : constant Real := At_Point.Y - P.Source.Y;
                  DZ : constant Real := Depth (Bounded (Source, "pointsAtZ", 0.0)) - P.Source.Z;
                  L  : constant Real := Sqrt (DX * DX + DY * DY + DZ * DZ);
               begin
                  P.Source.Kind := Spot_Light;
                  if L > 0.0 then
                     P.Source.DX := DX / L;
                     P.Source.DY := DY / L;
                     P.Source.DZ := DZ / L;
                  end if;
                  P.Source.Spot_Exponent := Bounded (Source, "specularExponent", 1.0);
                  if Has (Source, "limitingConeAngle") then
                     P.Source.Has_Cone := True;
                     P.Source.Cone := Bounded (Source, "limitingConeAngle", 0.0);
                  end if;
               end;
            end if;
         end if;
         declare
            In1 : constant Resolved := Fetch (N, "in", Space_Of (N));
            B   : Bounds_Builder;
         begin
            Add (B, In1);
            declare
               Sub    : constant Pixel_Rect := Outward (Compute (B, N));
               Input  : Surface := In1.O.S;
               Result : Surface;
            begin
               --  librsvg converts an alpha-only input as any other, and the
               --  light's colours come out in the space it is then tagged.
               if Kind_Of (Input) = Alpha_Only then
                  case Space_Of (N) is
                     when Styles.Interpolation_Auto => null;
                     when Styles.Interpolation_Linear => Input := Retag (Input, Linear_RGB);
                     when Styles.Interpolation_SRGB => Input := Retag (Input, SRGB);
                  end case;
               end if;
               Spend (9);
               Result := Lighting (Input, Sub, P, Ok);
               if Ok then
                  Store (N, (Result, Sub));
               end if;
            end;
         end;
      end Lighting_Primitive;

      procedure Run (N : Node_Id) is
         Kind : constant String := Name (N);
      begin
         Spend;
         if Kind = "feGaussianBlur" then
            declare
               SX, SY : Real := 0.0;
            begin
               Number_Pair (N, "stdDeviation", SX, SY);
               Blur (N, Fetch (N, "in", Space_Of (N)), SX, SY, Edges_Of (N), N);
            end;
         elsif Kind = "feOffset" then
            Move (N, Fetch (N, "in", Styles.Interpolation_Auto), Number (N, "dx", 0.0), Number (N, "dy", 0.0), N);
         elsif Kind = "feFlood" then
            declare
               R, G, B, A : Real;
            begin
               Flood_Of (N, R, G, B, A);
               Flood_Color (N, R, G, B, A, N);
            end;
         elsif Kind = "feComposite" then
            declare
               Op  : constant String := Trim (Get (N, "operator"));
               In1 : constant Resolved := Fetch (N, "in", Space_Of (N));
               In2 : constant Resolved := Fetch (N, "in2", Space_Of (N));
            begin
               if Op = "arithmetic" then
                  declare
                     B : Bounds_Builder;
                  begin
                     Add (B, In1);
                     Add (B, In2);
                     declare
                        Sub : constant Pixel_Rect := Outward (Compute (B, N));
                     begin
                        Store (N, (Arithmetic (In1.O.S, In2.O.S, Sub, Number (N, "k1", 0.0), Number (N, "k2", 0.0),
                                               Number (N, "k3", 0.0), Number (N, "k4", 0.0)), Sub));
                     end;
                  end;
               else
                  Composite (N, In1, In2, Operator_Of (Op), N);
               end if;
            end;
         elsif Kind = "feBlend" then
            Composite (N, Fetch (N, "in", Space_Of (N)), Fetch (N, "in2", Space_Of (N)),
                       Mode_Of (Trim (Get (N, "mode"))), N);
         elsif Kind = "feMerge" then
            Merge (N, N, False);
         elsif Kind = "feColorMatrix" then
            Color_Matrix_Primitive (N);
         elsif Kind = "feComponentTransfer" then
            Transfer_Primitive (N);
         elsif Kind = "feMorphology" then
            Morphology_Primitive (N);
         elsif Kind = "feConvolveMatrix" then
            Convolve_Primitive (N);
         elsif Kind = "feTile" then
            Tile_Primitive (N);
         elsif Kind = "feImage" then
            Image_Primitive (N);
         elsif Kind = "feTurbulence" then
            Turbulence_Primitive (N);
         elsif Kind = "feDisplacementMap" then
            Displacement_Primitive (N);
         elsif Kind = "feDiffuseLighting" then
            Lighting_Primitive (N, Specular => False);
         elsif Kind = "feSpecularLighting" then
            Lighting_Primitive (N, Specular => True);
         elsif Kind = "feDropShadow" then
            --  As librsvg resolves it: a blur of SourceAlpha, offset, the
            --  flood colour in it, merged under SourceGraphic.
            declare
               SX, SY : Real := 2.0;
               R, G, B, A : Real;
               Blurred : Resolved;
            begin
               Number_Pair (N, "stdDeviation", SX, SY);
               Blur (XML.No_Node, Get_Input ((Kind => In_Source_Alpha, others => <>), Styles.Interpolation_Linear),
                     SX, SY, Edge_None, XML.No_Node);
               Spend;
               Move (XML.No_Node, Get_Input ((others => <>), Styles.Interpolation_Auto), Number (N, "dx", 2.0),
                     Number (N, "dy", 2.0), XML.No_Node);
               Blurred := (Last, False);
               Flood_Of (N, R, G, B, A);
               Flood_Color (XML.No_Node, R, G, B, A, XML.No_Node);
               Composite (XML.No_Node, Get_Input ((others => <>), Styles.Interpolation_Linear),
                          (Blurred with delta O => (To_Linear (Blurred.O.S, Blurred.O.Box), Blurred.O.Box)),
                          Op_In, XML.No_Node);
               Spend;
               Merge (XML.No_Node, XML.No_Node, True);
            end;
         end if;
      end Run;

      function Is_Primitive (N : Node_Id) return Boolean is
        (not XML.Is_Foreign (Doc, N)
         and then Name (N) in "feBlend" | "feColorMatrix" | "feComponentTransfer" | "feComposite"
           | "feConvolveMatrix" | "feDiffuseLighting" | "feDisplacementMap" | "feDropShadow" | "feFlood"
           | "feGaussianBlur" | "feImage" | "feMerge" | "feMorphology" | "feOffset" | "feSpecularLighting"
           | "feTile" | "feTurbulence");

      Ok : Boolean;
   begin
      declare
         Unused : Matrix;
      begin
         Invert (Affine, Unused, Ok);
      end;
      if not Ok then
         raise Abandon;
      end if;
      Invert (PAffine, PInverse, Ok);
      if not Ok then
         raise Abandon;
      end if;
      --  The filter region, device space, cut to the canvas.
      declare
         X  : Real := Single (-0.1);
         Y  : Real := Single (-0.1);
         FW : Real := Single (1.2);
         FH : Real := Single (1.2);
         V  : Real;
      begin
         if not Filter_Bounding then
            X := X * VP_W;
            Y := Y * VP_H;
            FW := FW * VP_W;
            FH := FH * VP_H;
         end if;
         if Measure (Filter_Node, "x", Filter_Bounding, 'x', V) then
            X := V;
         end if;
         if Measure (Filter_Node, "y", Filter_Bounding, 'y', V) then
            Y := V;
         end if;
         if Measure (Filter_Node, "width", Filter_Bounding, 'x', V) and then V >= 0.0 then
            FW := V;
         end if;
         if Measure (Filter_Node, "height", Filter_Bounding, 'y', V) and then V >= 0.0 then
            FH := V;
         end if;
         Region := Intersection (Map (Affine, (X, Y, X + FW, Y + FH)), (0.0, 0.0, Real (Width), Real (Height)));
         Region_Box := Outward (Region);
      end;
      Spend;
      Source := From_Layer (Layer, Width, Height);
      declare
         C : Node_Id := XML.First_Child (Doc, Filter_Node);
      begin
         while C /= XML.No_Node loop
            if Is_Primitive (C) then
               Run (C);
            end if;
            C := XML.Next_Sibling (Doc, C);
         end loop;
      end;
      if Has_Last then
         To_Layer (To_SRGB (Last.S, Last.Box), Layer);
      else
         Layer := [others => 0.0];
      end if;
   exception
      when Abandon =>
         Layer := [others => 0.0];
      when Unfiltered =>
         null;
   end Apply;

end Imagelib.Codecs.SVG.Filters;
