with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Containers.Vectors;
with Ada.Environment_Variables;
with Ada.Numerics.Long_Elementary_Functions;
with Ada.Strings.Fixed;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;
with Ada.Unchecked_Deallocation;

with Imagelib.Buffers;
with Imagelib.Codecs.SVG.Bidi;
with Imagelib.Codecs.SVG.CSS;
with Imagelib.Codecs.SVG.Filters;
with Imagelib.Codecs.SVG.Fonts;
with Imagelib.Codecs.SVG.Fonts.Shaping;
with Imagelib.Codecs.SVG.Geometry;
with Imagelib.Codecs.SVG.Images;
with Imagelib.Codecs.SVG.Raster;
with Imagelib.Codecs.SVG.Stroker;
with Imagelib.Codecs.SVG.Styles;
with Imagelib.Codecs.SVG.Unicode;

package body Imagelib.Codecs.SVG.Drawing is

   use Ada.Numerics.Long_Elementary_Functions;
   use Imagelib.Codecs.SVG.Geometry;
   use type XML.Node_Id;
   use type Raster.Float_Array_Access;
   use type Styles.Paint_Kind;
   use type Styles.Unit;
   use type Styles.Overflow_Kind;

   subtype Node_Id is XML.Node_Id;
   No_Node : constant Node_Id := XML.No_Node;

   function US (S : Ada.Strings.Unbounded.Unbounded_String) return String renames Ada.Strings.Unbounded.To_String;

   --  How many elements one drawing may visit, use instances included: a
   --  document whose uses multiply out past this is cut short.
   Max_Visits : constant := 250_000;

   --  How many path segments one drawing may parse in all.
   Max_Segments : constant := 2_000_000;

   --  How deep uses may nest.
   Max_Use_Depth : constant := 24;

   --  Patterns painting with patterns, at most this deep.
   Max_Pattern_Depth : constant := 8;

   --  How far a curve's flattening may stray, in device pixels (cairo's).
   Tolerance : constant := 0.1;

   ---------------------------------------------------------------------------
   --  Viewports
   ---------------------------------------------------------------------------

   --  A root size attribute in user units, when it is absolute.
   function Absolute (Doc : XML.Document; N : Node_Id; Name : String; Value : out Real) return Boolean is
      L  : Styles.Length;
      Ok : Boolean;
   begin
      Value := 0.0;
      if not XML.Has (Doc, N, Name) then
         return False;
      end if;
      Styles.Parse_Length (XML.Get (Doc, N, Name), L, Ok);
      if not Ok or else L.Unit = Styles.Percent or else L.Value <= 0.0 then
         return False;
      end if;
      Value := Styles.Resolve (L, 0.0);
      return Value'Valid and then Value > 0.0;
   end Absolute;

   function Intrinsic_Size (Doc : XML.Document; Width, Height : out Long_Float) return Boolean is
      Root : constant Node_Id := XML.Root (Doc);
      Has_W, Has_H : Boolean;
      VB : View_Box;
   begin
      Width := 0.0;
      Height := 0.0;
      if Root = No_Node then
         return False;
      end if;
      Has_W := Absolute (Doc, Root, "width", Width);
      Has_H := Absolute (Doc, Root, "height", Height);
      VB := Parse_View_Box (XML.Get (Doc, Root, "viewBox"));
      if Has_W and then Has_H then
         return True;
      elsif VB.Valid then
         if Has_W then
            Height := Width * VB.H / VB.W;
         elsif Has_H then
            Width := Height * VB.W / VB.H;
         else
            Width := VB.W;
            Height := VB.H;
         end if;
         return True;
      end if;
      return False;
   end Intrinsic_Size;

   --  The user's language, for systemLanguage: its first two letters.
   function User_Language return String is
      use Ada.Environment_Variables;

      function Usable (Name : String) return Boolean is
        (Exists (Name) and then Value (Name)'Length >= 2 and then Value (Name) /= "POSIX");

      function First_Two (Name : String) return String is
        (Ada.Characters.Handling.To_Lower (Value (Name) (Value (Name)'First .. Value (Name)'First + 1)));
   begin
      if Usable ("LANGUAGE") then
         return First_Two ("LANGUAGE");
      elsif Usable ("LC_ALL") then
         return First_Two ("LC_ALL");
      elsif Usable ("LC_MESSAGES") then
         return First_Two ("LC_MESSAGES");
      elsif Usable ("LANG") then
         return First_Two ("LANG");
      end if;
      return "en";
   end User_Language;

   ---------------------------------------------------------------------------
   --  Paint sources
   ---------------------------------------------------------------------------

   type Source_Kind is (Flat, Linear, Radial, Bitmap, Tiled);

   type Image_Access is access constant Image;
   type Spread_Kind is (Pad, Reflect, Repeat);

   Max_Stops : constant := 256;

   type Stop is record
      Offset : Real := 0.0;
      C      : Styles.Color;
   end record;

   type Stop_Array is array (1 .. Max_Stops) of Stop;

   --  What a fill or stroke paints each pixel with.
   type Paint_Source is record
      Kind       : Source_Kind := Flat;
      --  Flat: the premultiplied colour, opacity applied.
      R, G, B, A : Float := 0.0;
      --  Gradients: device space to gradient space.
      Inverse    : Matrix := Identity;
      P1, P2     : Point;
      Focus      : Point;
      Focus_R    : Real := 0.0;
      Center     : Point;
      Radius     : Real := 0.0;
      Spread     : Spread_Kind := Pad;
      Count      : Natural := 0;
      Stops      : Stop_Array;
      Opacity    : Real := 1.0;
      --  Bitmap: the picture, device space mapped to its pixels.
      Picture    : Image_Access;
      --  Tiled: a pattern's tile, premultiplied, Tile_W x Tile_H pixels at
      --  the top left of a layer Stride pixels wide, device space mapped
      --  to its pixels.
      Tile       : Raster.Float_Array_Access;
      Tile_W     : Positive := 1;
      Tile_H     : Positive := 1;
      Stride     : Positive := 1;
   end record;

   procedure Flat_Color (Src : in out Paint_Source; C : Styles.Color; Opacity : Real) is
      A : constant Real := C.A * Opacity;
   begin
      Src.Kind := Flat;
      Src.R := Float (C.R * A);
      Src.G := Float (C.G * A);
      Src.B := Float (C.B * A);
      Src.A := Float (A);
   end Flat_Color;

   --  A gradient's colour at T, premultiplied, opacity applied.
   procedure Color_At (Src : Paint_Source; T0 : Real; R, G, B, A : out Float) is
      T : Real := T0;
      C : Styles.Color;
   begin
      case Src.Spread is
         when Pad => null;
         when Repeat => T := T - Real'Floor (T);
         when Reflect =>
            T := T - 2.0 * Real'Floor (T / 2.0);
            if T > 1.0 then
               T := 2.0 - T;
            end if;
      end case;
      if T <= Src.Stops (1).Offset then
         C := Src.Stops (1).C;
      elsif T >= Src.Stops (Src.Count).Offset then
         C := Src.Stops (Src.Count).C;
      else
         declare
            K : Positive := 1;
         begin
            while K < Src.Count - 1 and then T >= Src.Stops (K + 1).Offset loop
               K := K + 1;
            end loop;
            declare
               S0 : Stop renames Src.Stops (K);
               S1 : Stop renames Src.Stops (K + 1);
               Span : constant Real := S1.Offset - S0.Offset;
               F : constant Real := (if Span <= 0.0 then 1.0 else (T - S0.Offset) / Span);
            begin
               C := (S0.C.R + (S1.C.R - S0.C.R) * F, S0.C.G + (S1.C.G - S0.C.G) * F,
                     S0.C.B + (S1.C.B - S0.C.B) * F, S0.C.A + (S1.C.A - S0.C.A) * F);
            end;
         end;
      end if;
      declare
         Alpha : constant Real := C.A * Src.Opacity;
      begin
         R := Float (C.R * Alpha);
         G := Float (C.G * Alpha);
         B := Float (C.B * Alpha);
         A := Float (Alpha);
      end;
   end Color_At;

   --  A paint source's colour at a device point.
   procedure Sample (Src : Paint_Source; X, Y : Real; R, G, B, A : out Float) is
      P : constant Point := Apply (Src.Inverse, (X, Y));
   begin
      case Src.Kind is
         when Flat =>
            R := Src.R;
            G := Src.G;
            B := Src.B;
            A := Src.A;
         when Linear =>
            declare
               DX : constant Real := Src.P2.X - Src.P1.X;
               DY : constant Real := Src.P2.Y - Src.P1.Y;
               T  : constant Real := ((P.X - Src.P1.X) * DX + (P.Y - Src.P1.Y) * DY) / (DX * DX + DY * DY);
            begin
               Color_At (Src, T, R, G, B, A);
            end;
         when Tiled =>
            --  Catmull-Rom between the sixteen nearest pixels of the tile
            --  repeated: cairo's best filter at the scale the tile was
            --  drawn at.
            declare
               U   : constant Real := P.X - 0.5;
               V   : constant Real := P.Y - 0.5;
               FU  : constant Real := Real'Floor (U);
               FV  : constant Real := Real'Floor (V);
               X0  : constant Integer :=
                 Integer (FU - Real (Src.Tile_W) * Real'Floor (FU / Real (Src.Tile_W)));
               Y0  : constant Integer :=
                 Integer (FV - Real (Src.Tile_H) * Real'Floor (FV / Real (Src.Tile_H)));
               FX  : constant Float := Float (U - FU);
               FY  : constant Float := Float (V - FV);
               Sum : array (0 .. 3) of Float := [others => 0.0];

               --  The Catmull-Rom weight of a pixel at distance D.
               function Cubic (D : Float) return Float is
                 (if D < 1.0 then (1.5 * D - 2.5) * D * D + 1.0
                  elsif D < 2.0 then ((-0.5 * D + 2.5) * D - 4.0) * D + 2.0
                  else 0.0);
            begin
               for DY in -1 .. 2 loop
                  declare
                     WY : constant Float := Cubic (abs (Float (DY) - FY));
                     PY : constant Natural := (Y0 + DY) mod Src.Tile_H;
                  begin
                     if WY /= 0.0 then
                        for DX in -1 .. 2 loop
                           declare
                              WT : constant Float := WY * Cubic (abs (Float (DX) - FX));
                              K  : constant Natural := 4 * (PY * Src.Stride + (X0 + DX) mod Src.Tile_W);
                           begin
                              for C in 0 .. 3 loop
                                 Sum (C) := Sum (C) + WT * Src.Tile (K + C);
                              end loop;
                           end;
                        end loop;
                     end if;
                  end;
               end loop;
               for C in 0 .. 3 loop
                  Sum (C) := Float'Max (0.0, Float'Min (1.0, Sum (C))) * Float (Src.Opacity);
               end loop;
               R := Sum (0);
               G := Sum (1);
               B := Sum (2);
               A := Sum (3);
            end;
         when Bitmap =>
            --  Bilinear between the four nearest pixels, premultiplied.
            declare
               Img : Image renames Src.Picture.all;
               U   : constant Real := P.X - 0.5;
               V   : constant Real := P.Y - 0.5;
               X0  : constant Integer := Integer (Real'Floor (U));
               Y0  : constant Integer := Integer (Real'Floor (V));
               FX  : constant Float := Float (U - Real (X0));
               FY  : constant Float := Float (V - Real (Y0));
               Sum : array (0 .. 3) of Float := [others => 0.0];
            begin
               for DY in 0 .. 1 loop
                  for DX in 0 .. 1 loop
                     declare
                        PX : constant Natural := Integer'Max (0, Integer'Min (Img.Width - 1, X0 + DX));
                        PY : constant Natural := Integer'Max (0, Integer'Min (Img.Height - 1, Y0 + DY));
                        K  : constant Natural := 4 * (PY * Img.Width + PX);
                        WT : constant Float := (if DX = 0 then 1.0 - FX else FX) * (if DY = 0 then 1.0 - FY else FY);
                        A  : constant Float := Float (Img.Pixels.Element (K + 3)) / 255.0;
                     begin
                        for C in 0 .. 2 loop
                           Sum (C) := Sum (C) + WT * A * Float (Img.Pixels.Element (K + C)) / 255.0;
                        end loop;
                        Sum (3) := Sum (3) + WT * A;
                     end;
                  end loop;
               end loop;
               R := Sum (0) * Float (Src.Opacity);
               G := Sum (1) * Float (Src.Opacity);
               B := Sum (2) * Float (Src.Opacity);
               A := Sum (3) * Float (Src.Opacity);
            end;
         when Radial =>
            --  The two-circle gradient as pixman draws it: the largest t
            --  whose circle, interpolated from the focal circle to the end
            --  circle, passes through P with a radius not negative.
            declare
               CDX : constant Real := Src.Center.X - Src.Focus.X;
               CDY : constant Real := Src.Center.Y - Src.Focus.Y;
               DR  : constant Real := Src.Radius - Src.Focus_R;
               PDX : constant Real := P.X - Src.Focus.X;
               PDY : constant Real := P.Y - Src.Focus.Y;
               QA  : constant Real := CDX * CDX + CDY * CDY - DR * DR;
               QB  : constant Real := PDX * CDX + PDY * CDY + Src.Focus_R * DR;
               QC  : constant Real := PDX * PDX + PDY * PDY - Src.Focus_R * Src.Focus_R;
               T   : Real;
               Found : Boolean := False;
            begin
               if abs QA < 1.0E-9 then
                  if abs QB > 1.0E-12 then
                     T := QC / (2.0 * QB);
                     Found := Src.Focus_R + T * DR >= 0.0;
                  end if;
               else
                  declare
                     Disc : constant Real := QB * QB - QA * QC;
                  begin
                     if Disc >= 0.0 then
                        declare
                           SD : constant Real := Sqrt (Disc);
                           T1 : constant Real := (QB + SD) / QA;
                           T2 : constant Real := (QB - SD) / QA;
                           Hi : constant Real := Real'Max (T1, T2);
                           Lo : constant Real := Real'Min (T1, T2);
                        begin
                           if Src.Focus_R + Hi * DR >= 0.0 then
                              T := Hi;
                              Found := True;
                           elsif Src.Focus_R + Lo * DR >= 0.0 then
                              T := Lo;
                              Found := True;
                           end if;
                        end;
                     end if;
                  end;
               end if;
               if Found then
                  Color_At (Src, T, R, G, B, A);
               else
                  R := 0.0;
                  G := 0.0;
                  B := 0.0;
                  A := 0.0;
               end if;
            end;
      end case;
   end Sample;

   ---------------------------------------------------------------------------
   --  Drawing
   ---------------------------------------------------------------------------

   package Id_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (String, Node_Id, Ada.Strings.Hash, "=", XML."=");

   package Flag_Vectors is new Ada.Containers.Vectors (Positive, Boolean);
   package Face_Maps is new Ada.Containers.Indefinite_Hashed_Maps (String, Natural, Ada.Strings.Hash, "=");
   package Declaration_Lists is new Ada.Containers.Vectors
     (Positive, CSS.Declaration_Vectors.Vector, CSS.Declaration_Vectors."=");
   package Style_Vectors is new Ada.Containers.Vectors (Positive, Styles.Style, Styles."=");
   package Target_Vectors is new Ada.Containers.Vectors (Positive, Raster.Float_Array_Access, Raster."=");

   procedure Draw
     (Doc : XML.Document; Width, Height : Positive; Bounds : Limits; Result : out Image; Status : out Outcome;
      Links : out Link_Areas.Vector)
   is
      W      : constant Natural := Width;
      H      : constant Natural := Height;
      Pixels : constant Natural := W * H;

      Canvas  : Raster.Buffer;
      Scratch : Raster.Buffer;
      Target  : Raster.Float_Array_Access;
      Clip    : Raster.Float_Array_Access;
      --  The layers under the one being drawn, bottom first: what a filter's
      --  BackgroundImage shows, as librsvg's snapshot of its stack.
      Under   : Target_Vectors.Vector;

      Ids        : Id_Maps.Map;
      Sheet      : CSS.Sheet;
      Decls      : Declaration_Lists.Vector;
      Decls_Done : Flag_Vectors.Vector;
      Tree       : Style_Vectors.Vector;
      Tree_Done  : Flag_Vectors.Vector;
      Active     : Flag_Vectors.Vector;
      Visits     : Natural := Max_Visits;
      Segments   : Natural := Max_Segments;
      Use_Depth  : Natural := 0;
      --  Filters, pattern tiles and clipped markers spend from this.
      Filter_Work : Natural := Filters.Max_Work;
      Pattern_Depth : Natural := 0;
      VP_W, VP_H : Real := 100.0;
      Language   : constant String := User_Language;

      Default_Style : Styles.Style;

      function Name (N : Node_Id) return String is (XML.Name (Doc, N));
      function Get (N : Node_Id; Attribute : String) return String is (XML.Get (Doc, N, Attribute));
      function Has (N : Node_Id; Attribute : String) return Boolean is (XML.Has (Doc, N, Attribute));

      function Is_SVG (N : Node_Id; Element : String) return Boolean is
        (N /= No_Node and then not XML.Is_Foreign (Doc, N) and then XML.Name (Doc, N) = Element);

      function Lookup (Id : String) return Node_Id is
        (if Id'Length > 0 and then Ids.Contains (Id) then Ids.Element (Id) else No_Node);

      --  The element an href ("#id") names.
      function Referenced (N : Node_Id) return Node_Id is
         Ref : constant String := Styles.Trim (Get (N, "href"));
      begin
         if Ref'Length >= 2 and then Ref (Ref'First) = '#' then
            return Lookup (Ref (Ref'First + 1 .. Ref'Last));
         end if;
         return No_Node;
      end Referenced;

      function Transform_Of (N : Node_Id; Attribute : String := "transform") return Matrix is
         M  : Matrix;
         Ok : Boolean;
      begin
         if not Has (N, Attribute) then
            return Identity;
         end if;
         Parse_Transform (Get (N, Attribute), M, Ok);
         return M;
      end Transform_Of;

      function Length_Of (N : Node_Id; Attribute : String; Default : Styles.Length) return Styles.Length is
         L  : Styles.Length;
         Ok : Boolean;
      begin
         if not Has (N, Attribute) then
            return Default;
         end if;
         Styles.Parse_Length (Get (N, Attribute), L, Ok);
         return (if Ok then L else Default);
      end Length_Of;

      function Diagonal return Real is (Sqrt ((VP_W * VP_W + VP_H * VP_H) / 2.0));

      function Horizontal (N : Node_Id; Attribute : String; Default : Real := 0.0) return Real is
        (Styles.Resolve (Length_Of (N, Attribute, (Default, Styles.User)), VP_W));

      function Vertical (N : Node_Id; Attribute : String; Default : Real := 0.0) return Real is
        (Styles.Resolve (Length_Of (N, Attribute, (Default, Styles.User)), VP_H));

      function Other (N : Node_Id; Attribute : String; Default : Real := 0.0) return Real is
        (Styles.Resolve (Length_Of (N, Attribute, (Default, Styles.User)), Diagonal));

      ------------------------------------------------------------------------
      --  The cascade
      ------------------------------------------------------------------------

      function Declarations (N : Node_Id) return CSS.Declaration_Vectors.Vector is
      begin
         if Decls_Done (Positive (N)) then
            return Decls (Positive (N));
         end if;
         declare
            Result  : CSS.Declaration_Vectors.Vector;
            Matched : CSS.Declaration_Vectors.Vector;
            Inline  : CSS.Declaration_Vectors.Vector;
         begin
            for I in 1 .. XML.Attribute_Count (Doc, N) loop
               declare
                  Attribute : constant String := XML.Attribute_Name (Doc, N, I);
               begin
                  if Styles.Is_Property (Attribute) then
                     Result.Append (CSS.Declaration'(Ada.Strings.Unbounded.To_Unbounded_String (Attribute),
                                     Ada.Strings.Unbounded.To_Unbounded_String (XML.Attribute_Value (Doc, N, I)),
                                     False));
                  end if;
               end;
            end loop;
            if not CSS.Is_Empty (Sheet) then
               CSS.Match (Sheet, Doc, N, Matched);
            end if;
            if Has (N, "style") then
               CSS.Parse_Declarations (Get (N, "style"), Inline);
            end if;
            for Important in Boolean loop
               for D of Matched loop
                  if D.Important = Important then
                     Result.Append (D);
                  end if;
               end loop;
               for D of Inline loop
                  if D.Important = Important then
                     Result.Append (D);
                  end if;
               end loop;
            end loop;
            Decls.Replace_Element (Positive (N), Result);
            Decls_Done.Replace_Element (Positive (N), True);
            return Result;
         end;
      end Declarations;

      function Cascade (N : Node_Id; Parent : Styles.Style) return Styles.Style is
         S : Styles.Style := Styles.Inherit (Parent);
      begin
         Styles.Apply (S, Parent, Declarations (N));
         return S;
      end Cascade;

      --  An element's style inherited through the document tree (for what is
      --  used where it is defined: stops, clip paths, masks).
      function Tree_Style (N : Node_Id) return Styles.Style is
      begin
         if Tree_Done (Positive (N)) then
            return Tree (Positive (N));
         end if;
         declare
            P : constant Node_Id := XML.Parent (Doc, N);
            S : constant Styles.Style := Cascade (N, (if P = No_Node then Default_Style else Tree_Style (P)));
         begin
            Tree.Replace_Element (Positive (N), S);
            Tree_Done.Replace_Element (Positive (N), True);
            return S;
         end;
      end Tree_Style;

      ------------------------------------------------------------------------
      --  Geometry of shapes
      ------------------------------------------------------------------------

      Kappa : constant := 0.552_284_749_830_793_6;

      procedure Ellipse (P : in out Path; CX, CY, RX, RY : Real) is
      begin
         Move_To (P, (CX + RX, CY));
         Curve_To (P, (CX + RX, CY + Kappa * RY), (CX + Kappa * RX, CY + RY), (CX, CY + RY));
         Curve_To (P, (CX - Kappa * RX, CY + RY), (CX - RX, CY + Kappa * RY), (CX - RX, CY));
         Curve_To (P, (CX - RX, CY - Kappa * RY), (CX - Kappa * RX, CY - RY), (CX, CY - RY));
         Curve_To (P, (CX + Kappa * RX, CY - RY), (CX + RX, CY - Kappa * RY), (CX + RX, CY));
         Close_Path (P);
      end Ellipse;

      procedure Rectangle_Path (P : in out Path; X, Y, RW, RH : Real) is
      begin
         Move_To (P, (X, Y));
         Line_To (P, (X + RW, Y));
         Line_To (P, (X + RW, Y + RH));
         Line_To (P, (X, Y + RH));
         Close_Path (P);
      end Rectangle_Path;

      function Is_Shape (N : Node_Id) return Boolean is
        (not XML.Is_Foreign (Doc, N)
         and then (Name (N) = "path" or else Name (N) = "rect" or else Name (N) = "circle"
                   or else Name (N) = "ellipse" or else Name (N) = "line" or else Name (N) = "polyline"
                   or else Name (N) = "polygon"));

      procedure Build_Path (N : Node_Id; P : out Path) is
         Kind : constant String := Name (N);
      begin
         P.Clear;
         if Kind = "path" then
            Parse_Path (Get (N, "d"), P, Segments);
         elsif Kind = "rect" then
            declare
               X  : constant Real := Horizontal (N, "x");
               Y  : constant Real := Vertical (N, "y");
               RW : constant Real := Horizontal (N, "width");
               RH : constant Real := Vertical (N, "height");
               Has_RX : constant Boolean := Has (N, "rx") and then Horizontal (N, "rx", -1.0) >= 0.0;
               Has_RY : constant Boolean := Has (N, "ry") and then Vertical (N, "ry", -1.0) >= 0.0;
               RX : Real := (if Has_RX then Horizontal (N, "rx") else 0.0);
               RY : Real := (if Has_RY then Vertical (N, "ry") else 0.0);
            begin
               if not (RW > 0.0 and then RH > 0.0) then
                  return;
               end if;
               if Has_RX and then not Has_RY then
                  RY := RX;
               elsif Has_RY and then not Has_RX then
                  RX := RY;
               end if;
               RX := Real'Min (RX, RW / 2.0);
               RY := Real'Min (RY, RH / 2.0);
               if RX <= 0.0 or else RY <= 0.0 then
                  Rectangle_Path (P, X, Y, RW, RH);
               else
                  Move_To (P, (X + RX, Y));
                  Line_To (P, (X + RW - RX, Y));
                  Curve_To (P, (X + RW - RX + Kappa * RX, Y), (X + RW, Y + RY - Kappa * RY), (X + RW, Y + RY));
                  Line_To (P, (X + RW, Y + RH - RY));
                  Curve_To (P, (X + RW, Y + RH - RY + Kappa * RY), (X + RW - RX + Kappa * RX, Y + RH),
                            (X + RW - RX, Y + RH));
                  Line_To (P, (X + RX, Y + RH));
                  Curve_To (P, (X + RX - Kappa * RX, Y + RH), (X, Y + RH - RY + Kappa * RY), (X, Y + RH - RY));
                  Line_To (P, (X, Y + RY));
                  Curve_To (P, (X, Y + RY - Kappa * RY), (X + RX - Kappa * RX, Y), (X + RX, Y));
                  Close_Path (P);
               end if;
            end;
         elsif Kind = "circle" then
            declare
               R : constant Real := Other (N, "r");
            begin
               if R > 0.0 then
                  Ellipse (P, Horizontal (N, "cx"), Vertical (N, "cy"), R, R);
               end if;
            end;
         elsif Kind = "ellipse" then
            declare
               Has_RX : constant Boolean := Has (N, "rx") and then Horizontal (N, "rx", -1.0) >= 0.0;
               Has_RY : constant Boolean := Has (N, "ry") and then Vertical (N, "ry", -1.0) >= 0.0;
               RX : Real := (if Has_RX then Horizontal (N, "rx") else 0.0);
               RY : Real := (if Has_RY then Vertical (N, "ry") else 0.0);
            begin
               if not Has_RX then
                  RX := RY;
               elsif not Has_RY then
                  RY := RX;
               end if;
               if RX > 0.0 and then RY > 0.0 then
                  Ellipse (P, Horizontal (N, "cx"), Vertical (N, "cy"), RX, RY);
               end if;
            end;
         elsif Kind = "line" then
            Move_To (P, (Horizontal (N, "x1"), Vertical (N, "y1")));
            Line_To (P, (Horizontal (N, "x2"), Vertical (N, "y2")));
         elsif Kind = "polyline" or else Kind = "polygon" then
            declare
               Text  : constant String := Get (N, "points");
               Pos   : Natural := Text'First;
               X, Y  : Real;
               Ok    : Boolean;
               First : Boolean := True;
            begin
               loop
                  Skip_Separator (Text, Pos);
                  Read_Number (Text, Pos, X, Ok);
                  exit when not Ok;
                  Skip_Separator (Text, Pos);
                  Read_Number (Text, Pos, Y, Ok);
                  exit when not Ok or else Segments = 0;
                  Segments := Segments - 1;
                  if First then
                     Move_To (P, (X, Y));
                     First := False;
                  else
                     Line_To (P, (X, Y));
                  end if;
               end loop;
               if Kind = "polygon" and then not First then
                  Close_Path (P);
               end if;
            end;
         end if;
      end Build_Path;

      function Box_Matrix (Box : Rectangle) return Matrix is
        ((Box.X1 - Box.X0, 0.0, 0.0, Box.Y1 - Box.Y0, Box.X0, Box.Y0));

      function Has_Area (Box : Rectangle) return Boolean is
        (not Is_Empty (Box) and then Box.X1 - Box.X0 > 1.0E-12 and then Box.Y1 - Box.Y0 > 1.0E-12);

      function Union (L, R : Rectangle) return Rectangle is
        (if Is_Empty (L) then R elsif Is_Empty (R) then L
         else (Real'Min (L.X0, R.X0), Real'Min (L.Y0, R.Y0), Real'Max (L.X1, R.X1), Real'Max (L.Y1, R.Y1)));

      function Node_Bounds (N : Node_Id; M : Matrix; Depth : Natural) return Rectangle;

      --  The bounds of a text element's glyphs, mapped by M.
      function Text_Bounds (N : Node_Id; M : Matrix) return Rectangle;

      --  The bounds of an element's content in the space M maps from: its
      --  own user space (its transform already applied).
      function Content_Bounds (N : Node_Id; M : Matrix; Depth : Natural) return Rectangle is
         Result : Rectangle := Empty_Rectangle;
      begin
         if Depth > Max_Use_Depth or else XML.Is_Foreign (Doc, N) then
            return Result;
         end if;
         if Is_Shape (N) then
            declare
               P : Path;
            begin
               Build_Path (N, P);
               return Geometry.Bounds (P, M);
            end;
         elsif Name (N) = "use" then
            declare
               Ref : constant Node_Id := Referenced (N);
            begin
               if Ref /= No_Node and then not Active (Positive (Ref)) then
                  Active.Replace_Element (Positive (Ref), True);
                  Result := Node_Bounds
                    (Ref, M * Translation (Horizontal (N, "x"), Vertical (N, "y")), Depth + 1);
                  Active.Replace_Element (Positive (Ref), False);
               end if;
               return Result;
            end;
         elsif Name (N) = "text" then
            return Text_Bounds (N, M);
         elsif Name (N) in "g" | "a" | "svg" | "switch" | "symbol" then
            declare
               C : Node_Id := XML.First_Child (Doc, N);
            begin
               while C /= No_Node loop
                  Result := Union (Result, Node_Bounds (C, M, Depth + 1));
                  C := XML.Next_Sibling (Doc, C);
               end loop;
            end;
         end if;
         return Result;
      end Content_Bounds;

      function Node_Bounds (N : Node_Id; M : Matrix; Depth : Natural) return Rectangle is
      begin
         if XML.Is_Foreign (Doc, N) or else not Tree_Style (N).Display then
            return Empty_Rectangle;
         end if;
         return Content_Bounds (N, M * Transform_Of (N), Depth);
      end Node_Bounds;

      ------------------------------------------------------------------------
      --  Paint
      ------------------------------------------------------------------------

      function Is_Gradient (N : Node_Id) return Boolean is
        (Is_SVG (N, "linearGradient") or else Is_SVG (N, "radialGradient"));

      procedure Gradient
        (G       : Node_Id;
         CTM     : Matrix;
         Box     : Rectangle;
         Opacity : Real;
         Src     : out Paint_Source;
         Ok      : out Boolean)
      is
         Chain  : array (1 .. 16) of Node_Id := [others => No_Node];
         Length : Natural := 0;
         Linear_Kind : constant Boolean := Is_SVG (G, "linearGradient");

         function Find (Attribute : String; Same_Kind : Boolean := False) return Node_Id is
         begin
            for I in 1 .. Length loop
               if Has (Chain (I), Attribute)
                 and then (not Same_Kind or else Name (Chain (I)) = Name (G))
               then
                  return Chain (I);
               end if;
            end loop;
            return No_Node;
         end Find;

         function Value (Attribute : String; Same_Kind : Boolean := False) return String is
            N : constant Node_Id := Find (Attribute, Same_Kind);
         begin
            return (if N = No_Node then "" else Get (N, Attribute));
         end Value;

         --  Set once the chain is known.
         Bounding : Boolean := True;

         --  A coordinate: a fraction of the box, or a length in user space.
         function Coordinate (Attribute : String; Default : Real; Axis : Character) return Real is
            Text : constant String := Value (Attribute, Same_Kind => True);
            L    : Styles.Length;
            Got  : Boolean;
         begin
            if Text = "" then
               L := (Default * 100.0, Styles.Percent);
            else
               Styles.Parse_Length (Text, L, Got);
               if not Got then
                  L := (Default * 100.0, Styles.Percent);
               end if;
            end if;
            if Bounding then
               return (if L.Unit = Styles.Percent then L.Value / 100.0 else Styles.Resolve (L, 1.0));
            end if;
            return Styles.Resolve (L, (case Axis is when 'x' => VP_W, when 'y' => VP_H, when others => Diagonal));
         end Coordinate;

         --  Paint the last stop's colour, as a gradient of no extent does.
         procedure Use_Last_Stop is
            Last : constant Styles.Color := Src.Stops (Src.Count).C;
         begin
            Flat_Color (Src, Last, Opacity);
         end Use_Last_Stop;
      begin
         Src := (others => <>);
         Src.Opacity := Opacity;
         Ok := False;
         --  The chain of gradients this one takes what it lacks from.
         declare
            N : Node_Id := G;
         begin
            while N /= No_Node and then Length < Chain'Last loop
               exit when (for some I in 1 .. Length => Chain (I) = N);
               Length := Length + 1;
               Chain (Length) := N;
               N := Referenced (N);
               exit when N /= No_Node and then not Is_Gradient (N);
            end loop;
         end;
         Bounding := Value ("gradientUnits") /= "userSpaceOnUse";
         --  The stops, from the first in the chain that has any.
         for I in 1 .. Length loop
            declare
               C : Node_Id := XML.First_Child (Doc, Chain (I));
            begin
               while C /= No_Node loop
                  if Is_SVG (C, "stop") and then Src.Count < Max_Stops then
                     declare
                        S      : constant Styles.Style := Tree_Style (C);
                        Offset : Real;
                        Got    : Boolean;
                        Color  : Styles.Color :=
                          (if S.Stop_Color.Kind = Styles.Current_Color then S.Current else S.Stop_Color.Value);
                     begin
                        Styles.Parse_Fraction (Get (C, "offset"), Offset, Got);
                        if not Got then
                           Offset := 0.0;
                        end if;
                        Offset := Real'Max (0.0, Real'Min (1.0, Offset));
                        if Src.Count > 0 then
                           Offset := Real'Max (Offset, Src.Stops (Src.Count).Offset);
                        end if;
                        Color.A := Color.A * S.Stop_Opacity;
                        Src.Count := Src.Count + 1;
                        Src.Stops (Src.Count) := (Offset, Color);
                     end;
                  end if;
                  C := XML.Next_Sibling (Doc, C);
               end loop;
            end;
            exit when Src.Count > 0;
         end loop;
         if Src.Count = 0 then
            return;
         elsif Src.Count = 1 then
            declare
               Only : constant Styles.Color := Src.Stops (1).C;
            begin
               Flat_Color (Src, Only, Opacity);
            end;
            Ok := True;
            return;
         end if;
         if Bounding and then not Has_Area (Box) then
            return;
         end if;
         declare
            Spread : constant String := Value ("spreadMethod");
            GT     : Matrix := Identity;
            Got    : Boolean;
            M      : Matrix;
         begin
            Src.Spread := (if Spread = "reflect" then Reflect elsif Spread = "repeat" then Repeat else Pad);
            if Find ("gradientTransform") /= No_Node then
               Parse_Transform (Value ("gradientTransform"), GT, Got);
            end if;
            M := CTM * (if Bounding then Box_Matrix (Box) else Identity) * GT;
            Invert (M, Src.Inverse, Got);
            if not Got then
               return;
            end if;
            if Linear_Kind then
               Src.Kind := Linear;
               Src.P1 := (Coordinate ("x1", 0.0, 'x'), Coordinate ("y1", 0.0, 'y'));
               Src.P2 := (Coordinate ("x2", 1.0, 'x'), Coordinate ("y2", 0.0, 'y'));
               if Src.P1 = Src.P2 then
                  Use_Last_Stop;
               end if;
            else
               Src.Kind := Radial;
               Src.Center := (Coordinate ("cx", 0.5, 'x'), Coordinate ("cy", 0.5, 'y'));
               Src.Radius := Coordinate ("r", 0.5, 'o');
               Src.Focus := Src.Center;
               if Find ("fx", True) /= No_Node then
                  Src.Focus.X := Coordinate ("fx", 0.5, 'x');
               end if;
               if Find ("fy", True) /= No_Node then
                  Src.Focus.Y := Coordinate ("fy", 0.5, 'y');
               end if;
               Src.Focus_R := Real'Max (0.0, Coordinate ("fr", 0.0, 'o'));
               if Src.Radius <= 0.0 then
                  Use_Last_Stop;
               else
                  --  A focus outside the end circle is moved onto it, as
                  --  librsvg does.
                  declare
                     DX : constant Real := Src.Focus.X - Src.Center.X;
                     DY : constant Real := Src.Focus.Y - Src.Center.Y;
                  begin
                     if DX * DX + DY * DY > Src.Radius * Src.Radius then
                        declare
                           Angle : constant Real := Arctan (DY, DX);
                        begin
                           Src.Focus := (Src.Center.X + Src.Radius * Cos (Angle),
                                         Src.Center.Y + Src.Radius * Sin (Angle));
                        end;
                     end if;
                  end;
               end if;
            end if;
         end;
         Ok := True;
      end Gradient;

      procedure Draw_Node (N : Node_Id; Parent_CTM : Matrix; Parent_Style : Styles.Style);

      function Is_Pattern (N : Node_Id) return Boolean is (Is_SVG (N, "pattern"));

      --  A pattern as librsvg paints one: its tile drawn at the device
      --  resolution its size comes to, then repeated. The tile is drawn at
      --  the top left of a canvas-sized layer in Holder.
      procedure Pattern
        (Pat     : Node_Id;
         CTM     : Matrix;
         Box     : Rectangle;
         Opacity : Real;
         Holder  : in out Raster.Buffer;
         Src     : out Paint_Source;
         Ok      : out Boolean)
      is
         Chain  : array (1 .. 16) of Node_Id := [others => No_Node];
         Length : Natural := 0;

         function Find (Attribute : String) return Node_Id is
         begin
            for I in 1 .. Length loop
               if Has (Chain (I), Attribute) then
                  return Chain (I);
               end if;
            end loop;
            return No_Node;
         end Find;

         function Value (Attribute : String) return String is
            N : constant Node_Id := Find (Attribute);
         begin
            return (if N = No_Node then "" else Get (N, Attribute));
         end Value;

         Bounding : Boolean;

         --  x, y, width or height: a fraction of the box, or a length.
         function Coordinate (Attribute : String; Axis : Character) return Real is
            L   : Styles.Length;
            Got : Boolean;
         begin
            Styles.Parse_Length (Value (Attribute), L, Got);
            if not Got then
               return 0.0;
            elsif Bounding then
               return (if L.Unit = Styles.Percent then L.Value / 100.0 else Styles.Resolve (L, 1.0));
            end if;
            return Styles.Resolve (L, (if Axis = 'x' then VP_W else VP_H));
         end Coordinate;

         Content : Node_Id := No_Node;
      begin
         Src := (others => <>);
         Ok := False;
         declare
            N : Node_Id := Pat;
         begin
            while N /= No_Node and then Length < Chain'Last loop
               exit when (for some I in 1 .. Length => Chain (I) = N);
               Length := Length + 1;
               Chain (Length) := N;
               N := Referenced (N);
               exit when N /= No_Node and then not Is_Pattern (N);
            end loop;
         end;
         --  The children of the first in the chain that has any.
         for I in 1 .. Length loop
            declare
               C : Node_Id := XML.First_Child (Doc, Chain (I));
            begin
               while C /= No_Node loop
                  if not XML.Is_Foreign (Doc, C) then
                     Content := Chain (I);
                     exit;
                  end if;
                  C := XML.Next_Sibling (Doc, C);
               end loop;
            end;
            exit when Content /= No_Node;
         end loop;
         if Content = No_Node or else Active (Positive (Pat)) or else Active (Positive (Content)) then
            return;
         end if;
         Bounding := Value ("patternUnits") /= "userSpaceOnUse";
         if Bounding and then not Has_Area (Box) then
            return;
         end if;
         declare
            X  : constant Real := Coordinate ("x", 'x');
            Y  : constant Real := Coordinate ("y", 'y');
            PW : Real := Coordinate ("width", 'x');
            PH : Real := Coordinate ("height", 'y');
            BW : constant Real := (if Bounding then Box.X1 - Box.X0 else 1.0);
            BH : constant Real := (if Bounding then Box.Y1 - Box.Y0 else 1.0);
            Coord : Matrix;
            Content_M : Matrix := Identity;
            Patt  : constant Matrix :=
              (if Find ("patternTransform") = No_Node then Identity
               else Transform_Of (Find ("patternTransform"), "patternTransform"));
            T     : Matrix;
            SW, SH : Real;
            IW, IH : Integer;
            VB    : View_Box;
         begin
            if Bounding then
               Coord := Translation (Box.X0 + X * BW, Box.Y0 + Y * BH);
               PW := PW * BW;
               PH := PH * BH;
            else
               Coord := Translation (X, Y);
            end if;
            if not (PW > 1.0E-9 and then PH > 1.0E-9) then
               return;
            end if;
            Coord := Patt * Coord;
            VB := Parse_View_Box (Value ("viewBox"));
            if VB.Valid then
               declare
                  Fit : constant Matrix := Fit_Box (VB, 0.0, 0.0, PW, PH, Parse_Aspect (Value ("preserveAspectRatio")));
               begin
                  --  librsvg scales the alignment's translation again.
                  Content_M := (Fit.A, 0.0, 0.0, Fit.D, Fit.E * Fit.A, Fit.F * Fit.D);
               end;
            elsif Value ("patternContentUnits") = "objectBoundingBox" then
               if not Has_Area (Box) then
                  return;
               end if;
               Content_M := (Box.X1 - Box.X0, 0.0, 0.0, Box.Y1 - Box.Y0, 0.0, 0.0);
            end if;
            T := CTM * Patt;
            SW := Sqrt (T.A * T.A + T.C * T.C);
            SH := Sqrt (T.B * T.B + T.D * T.D);
            --  Truncated, as librsvg sizes the tile; held to the canvas.
            IW := Integer (Real'Max (-1.0, Real'Min (Real (W), Real'Truncation (PW * SW))));
            IH := Integer (Real'Max (-1.0, Real'Min (Real (H), Real'Truncation (PH * SH))));
            if IW < 1 or else IH < 1 then
               return;
            end if;
            SW := Real (IW) / PW;
            SH := Real (IH) / PH;
            Coord := Coord * Scaling (1.0 / SW, 1.0 / SH);
            Content_M := Scaling (SW, SH) * Content_M;
            Invert (CTM * Coord, Src.Inverse, Ok);
            if not Ok then
               return;
            end if;
            Ok := False;
            --  Each tile is a layer the size of the canvas: their nesting
            --  and their number are bounded.
            if Pattern_Depth >= Max_Pattern_Depth or else Filter_Work < 4 * Pixels then
               return;
            end if;
            Filter_Work := Filter_Work - 4 * Pixels;
            Raster.Allocate (Holder, 4 * Pixels);
            declare
               Saved_Target : constant Raster.Float_Array_Access := Target;
               Saved_Clip   : constant Raster.Float_Array_Access := Clip;
               Saved_W      : constant Real := VP_W;
               Saved_H      : constant Real := VP_H;
               Style        : constant Styles.Style := Tree_Style (Content);
               C            : Node_Id := XML.First_Child (Doc, Content);

               procedure Restore is
               begin
                  Target := Saved_Target;
                  Clip := Saved_Clip;
                  VP_W := Saved_W;
                  VP_H := Saved_H;
                  Active.Replace_Element (Positive (Pat), False);
                  Active.Replace_Element (Positive (Content), False);
                  Pattern_Depth := Pattern_Depth - 1;
               end Restore;
            begin
               Target := Holder.Data;
               Clip := null;
               VP_W := PW;
               VP_H := PH;
               Active.Replace_Element (Positive (Pat), True);
               Active.Replace_Element (Positive (Content), True);
               Pattern_Depth := Pattern_Depth + 1;
               while C /= No_Node loop
                  Draw_Node (C, Content_M, Style);
                  C := XML.Next_Sibling (Doc, C);
               end loop;
               Restore;
            exception
               when others =>
                  Restore;
                  raise;
            end;
            Src.Kind := Tiled;
            Src.Tile := Holder.Data;
            Src.Tile_W := IW;
            Src.Tile_H := IH;
            Src.Stride := W;
            Src.Opacity := Opacity;
            Ok := Opacity > 0.0;
         end;
      end Pattern;

      procedure Resolve_Paint
        (P       : Styles.Paint;
         S       : Styles.Style;
         Opacity : Real;
         CTM     : Matrix;
         Box     : Rectangle;
         Holder  : in out Raster.Buffer;
         Src     : out Paint_Source;
         Ok      : out Boolean)
      is
         Kind  : Styles.Paint_Kind := P.Kind;
         Value : Styles.Color := P.Value;
      begin
         Src := (others => <>);
         Ok := False;
         if Kind = Styles.Server then
            declare
               G : constant Node_Id := Lookup (US (P.Reference));
            begin
               if Is_Gradient (G) then
                  Gradient (G, CTM, Box, Opacity, Src, Ok);
                  return;
               elsif Is_Pattern (G) then
                  --  A pattern that cannot be drawn gives way to the
                  --  fallback colour, as in librsvg.
                  Pattern (G, CTM, Box, Opacity, Holder, Src, Ok);
                  if Ok then
                     return;
                  end if;
                  Src := (others => <>);
               end if;
               Kind := P.Fallback;
               Value := P.Fallback_Value;
            end;
         end if;
         case Kind is
            when Styles.No_Paint | Styles.Server =>
               return;
            when Styles.Solid =>
               Flat_Color (Src, Value, Opacity);
            when Styles.Current_Color =>
               Flat_Color (Src, S.Current, Opacity);
         end case;
         Ok := Src.A > 0.0;
      end Resolve_Paint;

      --  Paint the coverage in Scratch (within Box) onto Target with Src,
      --  through the current clip, and clear Scratch there.
      procedure Composite (Box : Raster.Pixel_Box; Src : Paint_Source) is
         Cover : Raster.Float_Array renames Scratch.Data.all;
         Dest  : Raster.Float_Array renames Target.all;
      begin
         for Y in Box.Y0 .. Box.Y1 loop
            for X in Box.X0 .. Box.X1 loop
               declare
                  I : constant Natural := Y * W + X;
                  C : Float := Cover (I);
               begin
                  if C > 0.0 then
                     Cover (I) := 0.0;
                     if Clip /= null then
                        C := Float'Min (C, Clip (I));
                     end if;
                     if C > 0.0 then
                        declare
                           R, G, B, A : Float;
                           K : constant Natural := 4 * I;
                        begin
                           if Src.Kind = Flat then
                              R := Src.R;
                              G := Src.G;
                              B := Src.B;
                              A := Src.A;
                           else
                              Sample (Src, Real (X) + 0.5, Real (Y) + 0.5, R, G, B, A);
                           end if;
                           A := A * C;
                           if A > 0.0 then
                              declare
                                 Keep : constant Float := 1.0 - A;
                              begin
                                 Dest (K) := R * C + Dest (K) * Keep;
                                 Dest (K + 1) := G * C + Dest (K + 1) * Keep;
                                 Dest (K + 2) := B * C + Dest (K + 2) * Keep;
                                 Dest (K + 3) := A + Dest (K + 3) * Keep;
                              end;
                           end if;
                        end;
                     end if;
                  end if;
               end;
            end loop;
         end loop;
      end Composite;

      --  Fill a path (user space, mapped by M) into Scratch.
      procedure Fill_Coverage (P : Path; M : Matrix; Rule : Raster.Fill_Rule; Box : out Raster.Pixel_Box) is
         Lines : Polylines;
         Edges : Raster.Edge_Vectors.Vector;
      begin
         Flatten (P, M, Tolerance, Lines);
         Raster.Add_Polylines (Edges, Lines);
         Raster.Rasterize (Edges, Rule, W, H, Scratch.Data.all, Box);
      end Fill_Coverage;

      --  Stroke a path (user space, mapped by M) into Scratch.
      procedure Stroke_Coverage (P : Path; S : Styles.Style; M : Matrix; Box : out Raster.Pixel_Box) is
         Scale  : constant Real := Expansion (M);
         Width_U : constant Real := Styles.Resolve (S.Stroke_Width, Diagonal, S.Font_Size);
         Count  : Natural := S.Dash_Count;
         Lines  : Polylines;
         Edges  : Raster.Edge_Vectors.Vector;
      begin
         Box := Raster.Empty_Box;
         if not (Scale > 1.0E-12) or else not (Width_U > 0.0) then
            return;
         end if;
         declare
            Total : Real := 0.0;
         begin
            for I in 1 .. Count loop
               Total := Total + Styles.Resolve (S.Dashes (I), Diagonal, S.Font_Size);
            end loop;
            if not (Total > 0.0) then
               Count := 0;
            end if;
         end;
         declare
            Style : Stroker.Stroke_Style (Count);
         begin
            Style.Width := Width_U;
            Style.Join := S.Line_Join;
            Style.Cap := S.Line_Cap;
            Style.Miter_Limit := S.Miter_Limit;
            for I in 1 .. Count loop
               Style.Dashes (I) := Styles.Resolve (S.Dashes (I), Diagonal, S.Font_Size);
            end loop;
            Style.Dash_Offset := Styles.Resolve (S.Dash_Offset, Diagonal, S.Font_Size);
            Flatten (P, Identity, Tolerance / Scale, Lines);
            Stroker.Stroke (Lines, Style, M, Tolerance / Scale, Edges);
            Raster.Rasterize (Edges, Raster.Non_Zero, W, H, Scratch.Data.all, Box);
         end;
      end Stroke_Coverage;

      procedure Draw_Shape (N : Node_Id; S : Styles.Style; CTM : Matrix) is
         Holder : Raster.Buffer;
         P   : Path;
         Box : Raster.Pixel_Box;
         Src : Paint_Source;
         Ok  : Boolean;
         Object_Box : Rectangle;
      begin
         if not S.Visible then
            return;
         end if;
         Build_Path (N, P);
         if P.Is_Empty then
            return;
         end if;
         Object_Box := Geometry.Bounds (P, Identity);
         if S.Fill.Kind /= Styles.No_Paint then
            Resolve_Paint (S.Fill, S, S.Fill_Opacity, CTM, Object_Box, Holder, Src, Ok);
            if Ok then
               Fill_Coverage (P, CTM, S.Fill_Rule, Box);
               Composite (Box, Src);
            end if;
         end if;
         if S.Stroke.Kind /= Styles.No_Paint then
            Resolve_Paint (S.Stroke, S, S.Stroke_Opacity, CTM, Object_Box, Holder, Src, Ok);
            if Ok then
               Stroke_Coverage (P, S, CTM, Box);
               Composite (Box, Src);
            end if;
         end if;
      end Draw_Shape;

      ------------------------------------------------------------------------
      --  Text
      ------------------------------------------------------------------------

      --  The faces opened for this drawing, by file.
      Max_Faces  : constant := 16;
      Faces      : array (1 .. Max_Faces) of Fonts.Face;
      Face_Refs  : array (1 .. Max_Faces) of Fonts.Face_Ref;
      Face_Count : Natural := 0;
      Face_Cache : Face_Maps.Map;
      --  Shaping work left for this drawing.
      Shape_Budget : Natural := 4_000_000;

      function Find_Face (S : Styles.Style) return Natural;
      function Open_Face (Ref : Fonts.Face_Ref) return Natural;

      --  The face a style's font comes from: a slot of Faces, or 0.
      function Face_For (S : Styles.Style) return Natural is
         Key : constant String :=
           US (S.Font_Family) & "|" & S.Font_Weight'Image & "|" & Styles.Font_Slant'Image (S.Font_Style);
         Slot : Natural;
      begin
         if Face_Cache.Contains (Key) then
            return Face_Cache.Element (Key);
         end if;
         Slot := Find_Face (S);
         Face_Cache.Insert (Key, Slot);
         return Slot;
      end Face_For;

      function Find_Face (S : Styles.Style) return Natural is
         Ref : constant Fonts.Face_Ref :=
           Fonts.Find (US (S.Font_Family), S.Font_Weight, Styles."/=" (S.Font_Style, Styles.Upright));
      begin
         return Open_Face (Ref);
      end Find_Face;

      --  The slot of a face, opened when it is not yet: 0 when it cannot be.
      function Open_Face (Ref : Fonts.Face_Ref) return Natural is
         Ok : Boolean;
      begin
         if Fonts."=" (Ref, Fonts.No_Face) then
            return 0;
         end if;
         for I in 1 .. Face_Count loop
            if Fonts."=" (Face_Refs (I), Ref) then
               return I;
            end if;
         end loop;
         if Face_Count = Max_Faces then
            return 0;
         end if;
         Fonts.Open (Faces (Face_Count + 1), Ref, Ok);
         if not Ok then
            return 0;
         end if;
         Face_Count := Face_Count + 1;
         Face_Refs (Face_Count) := Ref;
         return Face_Count;
      end Open_Face;

      --  A glyph placed: its face and glyph, its origin on the baseline and
      --  its rotation (degrees), its size, and the style it is painted with.
      type Placed_Glyph is record
         Face   : Natural := 0;
         Glyph  : Natural := 0;
         X, Y   : Real := 0.0;
         Rotate : Real := 0.0;
         Size   : Real := 0.0;
         Style  : Positive := 1;
      end record;
      package Glyph_Vectors is new Ada.Containers.Vectors (Positive, Placed_Glyph);

      --  The most characters one text element lays out.
      Max_Characters : constant := 100_000;

      --  The element each style of the last text laid out came from, by the
      --  style's index (Layout_Text's Styles_Used): what a glyph is in.
      package Node_Vectors is new Ada.Containers.Vectors (Positive, Node_Id);
      Text_Elements : Node_Vectors.Vector;

      --  What a screen reader may call a link: its aria-label, else the
      --  character data it holds, white space collapsed, at most 256 bytes.
      function Link_Name (A : Node_Id) return String is
         Label  : constant String := Styles.Trim (XML.Get (Doc, A, "aria-label"));
         Result : Ada.Strings.Unbounded.Unbounded_String;
         Space  : Boolean := False;
         procedure Gather (N : Node_Id; Depth : Natural) is
            C : Node_Id := XML.First_Child (Doc, N);
         begin
            while C /= No_Node and then Depth < 32 loop
               if XML.Is_Text (Doc, C) then
                  for Ch of XML.Text (Doc, C) loop
                     exit when Ada.Strings.Unbounded.Length (Result) >= 256;
                     if Ch in ' ' | ASCII.HT | ASCII.LF | ASCII.CR then
                        Space := Ada.Strings.Unbounded.Length (Result) > 0;
                     else
                        if Space then
                           Ada.Strings.Unbounded.Append (Result, ' ');
                           Space := False;
                        end if;
                        Ada.Strings.Unbounded.Append (Result, Ch);
                     end if;
                  end loop;
               elsif not XML.Is_Foreign (Doc, C) and then XML.Name (Doc, C) in "text" | "tspan" | "textPath" | "a" | "g"
               then
                  Gather (C, Depth + 1);
               end if;
               C := XML.Next_Sibling (Doc, C);
            end loop;
         end Gather;
      begin
         if Label /= "" then
            return (if Label'Length > 256 then Label (Label'First .. Label'First + 255) else Label);
         end if;
         Gather (A, 0);
         return Ada.Strings.Unbounded.To_String (Result);
      end Link_Name;

      --  Lay a text element out as librsvg does: its character data,
      --  white space normalised per xml:space, cut into chunks where a
      --  character is positioned absolutely, each chunk anchored by
      --  text-anchor; glyph advances, kerning, letter- and word-spacing,
      --  and the x, y, dx, dy and rotate lists of the text and its tspans.
      procedure Layout_Text
        (T      : Node_Id;
         S      : Styles.Style;
         Glyphs : out Glyph_Vectors.Vector;
         Styles_Used : out Style_Vectors.Vector)
      is
         type Char_Info is record
            Code       : Natural := 0;
            Style      : Positive := 1;
            Run        : Node_Id := No_Node;
            Has_X, Has_Y : Boolean := False;
            X, Y, DX, DY : Real := 0.0;
            Rotate     : Real := 0.0;
            Anchor     : Styles.Anchor := Styles.Anchor_Start;
            Direction  : Styles.Text_Direction := Styles.Left_To_Right;
         end record;
         package Char_Vectors is new Ada.Containers.Vectors (Positive, Char_Info);
         Chars : Char_Vectors.Vector;

         --  The numbers of a list attribute, as lengths resolved on an axis.
         type Real_List is array (Positive range <>) of Real;

         function List_Of (N : Node_Id; Attribute : String; Axis : Character; Font_Size : Real) return Real_List is
            Text  : constant String := Get (N, Attribute);
            Pos   : Natural := Text'First;
            Out_L : Real_List (1 .. Text'Length / 2 + 1);
            Count : Natural := 0;
         begin
            loop
               Skip_Separator (Text, Pos);
               exit when Pos > Text'Last or else Count = Out_L'Last;
               declare
                  Start : constant Natural := Pos;
                  L     : Styles.Length;
                  Ok    : Boolean;
               begin
                  while Pos <= Text'Last and then Text (Pos) not in ' ' | ',' | ASCII.HT | ASCII.LF | ASCII.CR loop
                     Pos := Pos + 1;
                  end loop;
                  Styles.Parse_Length (Text (Start .. Pos - 1), L, Ok);
                  exit when not Ok;
                  Count := Count + 1;
                  Out_L (Count) :=
                    (if Axis = 'a' then L.Value
                     else Styles.Resolve (L, (if Axis = 'x' then VP_W else VP_H), Font_Size));
               end;
            end loop;
            return Out_L (1 .. Count);
         end List_Of;

         --  Whether xml:space="preserve" holds at a node.
         function Preserved (N : Node_Id) return Boolean is
            P : Node_Id := N;
         begin
            while P /= No_Node loop
               if Has (P, "xml:space") then
                  return Get (P, "xml:space") = "preserve";
               end if;
               P := XML.Parent (Doc, P);
            end loop;
            return False;
         end Preserved;

         --  Append the characters of a run of character data.
         procedure Add_Run (N : Node_Id; Style : Positive) is
            Raw  : constant String := XML.Text (Doc, N);
            Keep : constant Boolean := Preserved (N);
            First : Natural := Raw'First;
            Last  : Natural := Raw'Last;
            Was_Space : Boolean := False;
            I : Natural;

            function Space (C : Character) return Boolean is (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR);

            procedure Put (Code : Natural) is
            begin
               if Natural (Chars.Length) < Max_Characters then
                  Chars.Append (Char_Info'(Code => Code, Style => Style, Run => N, others => <>));
               end if;
            end Put;
         begin
            if not Keep then
               if XML.Previous_Sibling (Doc, N) = No_Node then
                  while First <= Last and then Space (Raw (First)) loop
                     First := First + 1;
                  end loop;
               end if;
               if XML.Next_Sibling (Doc, N) = No_Node then
                  while Last >= First and then Space (Raw (Last)) loop
                     Last := Last - 1;
                  end loop;
               end if;
            end if;
            I := First;
            while I <= Last loop
               declare
                  C    : constant Natural := Character'Pos (Raw (I));
                  Code : Natural := C;
                  Size : Positive := 1;
               begin
                  if C >= 16#F0# and then I + 3 <= Last then
                     Code := (C mod 8) * 2 ** 18 + (Character'Pos (Raw (I + 1)) mod 64) * 2 ** 12
                       + (Character'Pos (Raw (I + 2)) mod 64) * 64 + Character'Pos (Raw (I + 3)) mod 64;
                     Size := 4;
                  elsif C >= 16#E0# and then I + 2 <= Last then
                     Code := (C mod 16) * 2 ** 12 + (Character'Pos (Raw (I + 1)) mod 64) * 64
                       + Character'Pos (Raw (I + 2)) mod 64;
                     Size := 3;
                  elsif C >= 16#C0# and then I + 1 <= Last then
                     Code := (C mod 32) * 64 + Character'Pos (Raw (I + 1)) mod 64;
                     Size := 2;
                  end if;
                  I := I + Size;
                  if Keep then
                     Put ((if Code in 9 | 10 | 13 then 32 else Code));
                  elsif Code in 10 | 13 then
                     null;
                  elsif Code in 9 | 32 then
                     if not Was_Space then
                        Put (32);
                     end if;
                     Was_Space := True;
                  else
                     Put (Code);
                     Was_Space := False;
                  end if;
               end;
            end loop;
         end Add_Run;

         --  The characters of an element and its descendants, then its
         --  position lists applied to them (an inner list's values already
         --  set stand).
         procedure Walk (N : Node_Id; Parent_Style : Styles.Style; Depth : Natural) is
            NS    : constant Styles.Style := (if N = T then Parent_Style else Cascade (N, Parent_Style));
            First : constant Positive := Natural (Chars.Length) + 1;
            Index : Positive;
            C     : Node_Id := XML.First_Child (Doc, N);
         begin
            if Depth > 32 or else not NS.Display or else Visits = 0 then
               return;
            end if;
            Visits := Visits - 1;
            Styles_Used.Append (NS);
            Text_Elements.Append (N);
            Index := Positive (Styles_Used.Length);
            while C /= No_Node loop
               if XML.Is_Text (Doc, C) then
                  Add_Run (C, Index);
               elsif not XML.Is_Foreign (Doc, C) and then Name (C) in "tspan" | "a" then
                  Walk (C, NS, Depth + 1);
               end if;
               C := XML.Next_Sibling (Doc, C);
            end loop;
            declare
               Last : constant Natural := Natural (Chars.Length);
               XS   : constant Real_List := List_Of (N, "x", 'x', NS.Font_Size);
               YS   : constant Real_List := List_Of (N, "y", 'y', NS.Font_Size);
               DXS  : constant Real_List := List_Of (N, "dx", 'x', NS.Font_Size);
               DYS  : constant Real_List := List_Of (N, "dy", 'y', NS.Font_Size);
               RS   : constant Real_List := List_Of (N, "rotate", 'a', NS.Font_Size);
            begin
               --  Applied outermost last, so the inner lists, applied
               --  first, are what a character keeps; recorded as set by
               --  marking, outer lists fill only what is unset.
               for K in First .. Last loop
                  declare
                     Ch : Char_Info renames Chars.Reference (K);
                     I  : constant Positive := K - First + 1;
                  begin
                     if I <= XS'Last and then not Ch.Has_X then
                        Ch.Has_X := True;
                        Ch.X := XS (I);
                        Ch.Anchor := NS.Text_Anchor;
                        Ch.Direction := NS.Direction;
                     end if;
                     if I <= YS'Last and then not Ch.Has_Y then
                        Ch.Has_Y := True;
                        Ch.Y := YS (I);
                        if I > XS'Last then
                           Ch.Anchor := NS.Text_Anchor;
                           Ch.Direction := NS.Direction;
                        end if;
                     end if;
                     if I <= DXS'Last and then Ch.DX = 0.0 then
                        Ch.DX := DXS (I);
                     end if;
                     if I <= DYS'Last and then Ch.DY = 0.0 then
                        Ch.DY := DYS (I);
                     end if;
                  end;
               end loop;
               if RS'Length > 0 then
                  for K in First .. Last loop
                     declare
                        Ch : Char_Info renames Chars.Reference (K);
                     begin
                        if Ch.Style = Index or else Ch.Rotate = 0.0 then
                           Ch.Rotate := RS (Integer'Min (RS'Last, K - First + 1));
                        end if;
                     end;
                  end loop;
               end if;
            end;
         end Walk;

         --  Shape a span (From .. To, one run of character data, its dx
         --  and dy summed from the chunk's start at Chunk_First) as Pango
         --  lays out a span for librsvg: wrapped in the bidi controls its
         --  unicode-bidi and direction call for, at its direction's level,
         --  each character in the first face that has it, cut into runs of
         --  one level, face and script, shaped, and the runs put in visual
         --  order. Its glyphs are appended at x from the span's left edge.
         procedure Shape_Span (Chunk_First, From, To : Positive; Width : out Real) is
            package SH renames Fonts.Shaping;
            use type Unicode.Script;
            CS      : constant Styles.Style := Styles_Used (Chars (From).Style);
            Size    : constant Real := CS.Font_Size;
            Primary : constant Natural := Face_For (CS);
            RTL     : constant Boolean := Styles."=" (CS.Direction, Styles.Right_To_Left);
            Spacing : constant Real := Styles.Resolve (CS.Letter_Spacing, VP_W, Size);
            Words   : constant Real := Styles.Resolve (CS.Word_Spacing, VP_W, Size);

            type Codes_Of is array (Positive range <>) of Natural;
            Opening : constant Codes_Of :=
              (case CS.Unicode_Bidi is
                  when Styles.Bidi_Normal => [1 .. 0 => 0],
                  when Styles.Bidi_Embed => [1 => (if RTL then 16#202B# else 16#202A#)],
                  when Styles.Bidi_Isolate => [1 => (if RTL then 16#2067# else 16#2066#)],
                  when Styles.Bidi_Override => [1 => (if RTL then 16#202E# else 16#202D#)],
                  when Styles.Bidi_Isolate_Override => [16#2068#, (if RTL then 16#202E# else 16#202D#)],
                  when Styles.Bidi_Plaintext => [1 => 16#2068#]);
            Closing : constant Codes_Of :=
              (case CS.Unicode_Bidi is
                  when Styles.Bidi_Normal => [1 .. 0 => 0],
                  when Styles.Bidi_Embed | Styles.Bidi_Override => [1 => 16#202C#],
                  when Styles.Bidi_Isolate | Styles.Bidi_Plaintext => [1 => 16#2069#],
                  when Styles.Bidi_Isolate_Override => [16#202C#, 16#2069#]);

            type Code_Access is access Bidi.Code_Array;
            type Level_Access is access Bidi.Level_Array;
            type Slot_Array is array (Positive range <>) of Natural;
            type Slot_Access is access Slot_Array;
            procedure Free is new Ada.Unchecked_Deallocation (Bidi.Code_Array, Code_Access);
            procedure Free is new Ada.Unchecked_Deallocation (Bidi.Level_Array, Level_Access);
            procedure Free is new Ada.Unchecked_Deallocation (Slot_Array, Slot_Access);

            N      : constant Positive := To - From + 1;
            Codes  : Code_Access := new Bidi.Code_Array (1 .. N + Opening'Length + Closing'Length);
            Levels : Level_Access := new Bidi.Level_Array (Codes'Range);
            Faces_Of : Slot_Access := new Slot_Array (From .. To);
            Pen    : Real := 0.0;

            function Level_Of (K : Positive) return Natural is (Levels (Opening'Length + K - From + 1));

            --  The face a character is drawn in.
            function Face_Of_Char (K : Positive) return Natural is
               Code : constant Natural := Chars (K).Code;
            begin
               --  Marks and spaces stay in the face of the character before
               --  them when it has them, as Pango keeps them.
               if (Unicode.Script_Of (Code) = Unicode.Inherited or else Unicode.Is_Mark (Code)
                   or else Code in 16#20# | 16#A0# | 16#2000# .. 16#200A# | 16#3000#)
                 and then K > From
                 and then Faces_Of (K - 1) > 0
                 and then Fonts.Glyph_Of (Faces (Faces_Of (K - 1)), Code) > 0
               then
                  return Faces_Of (K - 1);
               elsif Fonts.Glyph_Of (Faces (Primary), Code) > 0 or else Unicode.Is_Default_Ignorable (Code)
                 or else Code < 32
               then
                  return Primary;
               end if;
               for Nth in 1 .. 3 loop
                  declare
                     Ref  : constant Fonts.Face_Ref :=
                       Fonts.Fallback (US (CS.Font_Family), CS.Font_Weight,
                                       Styles."/=" (CS.Font_Style, Styles.Upright), Code, Nth);
                     Slot : Natural;
                  begin
                     exit when Fonts."=" (Ref, Fonts.No_Face);
                     Slot := Open_Face (Ref);
                     if Slot > 0 and then Fonts.Glyph_Of (Faces (Slot), Code) > 0 then
                        return Slot;
                     end if;
                  end;
               end loop;
               return Primary;
            end Face_Of_Char;

            --  The runs, in logical order.
            type Item is record
               First, Last : Positive;
               Level       : Natural;
               Face        : Natural;
            end record;
            package Item_Vectors is new Ada.Containers.Vectors (Positive, Item);
            Items  : Item_Vectors.Vector;
            Script : Unicode.Script := Unicode.Common;
         begin
            Width := 0.0;
            if Primary = 0 then
               Free (Codes);
               Free (Levels);
               Free (Faces_Of);
               return;
            end if;
            for K in Opening'Range loop
               Codes (K) := Opening (K);
            end loop;
            for K in From .. To loop
               Codes (Opening'Length + K - From + 1) := Chars (K).Code;
            end loop;
            for K in Closing'Range loop
               Codes (Opening'Length + N + K) := Closing (K);
            end loop;
            Bidi.Resolve (Codes.all, (if RTL then 1 else 0), Levels.all);
            for K in From .. To loop
               Faces_Of (K) := Face_Of_Char (K);
               if Level_Of (K) /= Bidi.Removed then
                  declare
                     S : constant Unicode.Script := Unicode.Script_Of (Chars (K).Code);
                     Strong : constant Boolean :=
                       S /= Unicode.Common and then S /= Unicode.Inherited and then S /= Unicode.Unknown;
                  begin
                     if Items.Is_Empty or else Items.Last_Element.Level /= Level_Of (K)
                       or else Items.Last_Element.Face /= Faces_Of (K)
                       or else (Strong and then Script /= Unicode.Common and then S /= Script)
                     then
                        Items.Append (Item'(K, K, Level_Of (K), Faces_Of (K)));
                        Script := Unicode.Common;
                     else
                        Items.Reference (Items.Last_Index).Last := K;
                     end if;
                     if Strong then
                        Script := S;
                     end if;
                  end;
               end if;
            end loop;
            if not Items.Is_Empty then
               declare
                  Item_Levels : Bidi.Level_Array (1 .. Items.Last_Index);
                  Order       : Bidi.Index_Array (1 .. Items.Last_Index);
               begin
                  for I in Item_Levels'Range loop
                     Item_Levels (I) := Items (I).Level;
                  end loop;
                  Bidi.Reorder (Item_Levels, Order);
                  for V of Order loop
                     declare
                        It     : constant Item := Items (V);
                        Run    : SH.Code_Array (1 .. It.Last - It.First + 1);
                        Shaped : SH.Shaped_Access;
                        Scale  : constant Real := Size / Real (Fonts.Units_Per_Em (Faces (It.Face)));
                     begin
                        for K in Run'Range loop
                           Run (K) := Chars (It.First + K - 1).Code;
                        end loop;
                        Shaped := SH.Shape
                          (Faces (It.Face), Run, It.Level mod 2 = 1, CS.Common_Ligatures and then Spacing = 0.0,
                           Shape_Budget);
                        for G of Shaped.all loop
                           declare
                              K  : constant Positive := It.First + G.Cluster - 1;
                              DX : constant Real := (if K = Chunk_First then 0.0 else Chars (K).DX);
                              DY : constant Real := (if K = Chunk_First then 0.0 else Chars (K).DY);
                           begin
                              Glyphs.Append
                                (Placed_Glyph'(It.Face, G.Glyph, Pen + Real (G.X_Offset) * Scale + DX,
                                               DY - Real (G.Y_Offset) * Scale, Chars (K).Rotate, Size,
                                               Chars (K).Style));
                              if G.Advance /= 0 then
                                 Pen := Pen + Real (G.Advance) * Scale + Spacing;
                                 if Chars (K).Code = 32 then
                                    Pen := Pen + Words;
                                 end if;
                              end if;
                           end;
                        end loop;
                        SH.Free (Shaped);
                     end;
                  end loop;
               end;
            end if;
            Width := Pen;
            Free (Codes);
            Free (Levels);
            Free (Faces_Of);
         exception
            when others =>
               Free (Codes);
               Free (Levels);
               Free (Faces_Of);
               raise;
         end Shape_Span;
      begin
         Glyphs.Clear;
         Styles_Used.Clear;
         Text_Elements.Clear;
         Walk (T, S, 0);
         if Chars.Is_Empty then
            return;
         end if;
         --  A text without x or y starts at 0, 0.
         if not Chars (1).Has_X then
            Chars.Reference (1).Has_X := True;
            Chars.Reference (1).Anchor := S.Text_Anchor;
            Chars.Reference (1).Direction := S.Direction;
         end if;
         if not Chars (1).Has_Y then
            Chars.Reference (1).Has_Y := True;
         end if;
         declare
            Pen_X, Pen_Y : Real := 0.0;
            First : Positive := 1;
         begin
            while First <= Chars.Last_Index loop
               declare
                  Last : Positive := First;
                  Start_X : constant Real := (if Chars (First).Has_X then Chars (First).X else Pen_X);
                  Start_Y : constant Real := (if Chars (First).Has_Y then Chars (First).Y else Pen_Y);
                  RTL     : constant Boolean := Styles."=" (Chars (First).Direction, Styles.Right_To_Left);
                  --  The pen, advances only; dx and dy are added per character.
                  X : Real := 0.0;
                  DX_Sum, DY_Sum : Real := 0.0;
                  Chunk_Start : constant Natural := Natural (Glyphs.Length);
                  Shift, X0, X1, Stop : Real;
                  Span_First : Positive;
               begin
                  while Last < Chars.Last_Index
                    and then not (Chars (Last + 1).Has_X or else Chars (Last + 1).Has_Y)
                  loop
                     Last := Last + 1;
                  end loop;
                  --  Each character's dx and dy, summed from the chunk's start.
                  for K in First + 1 .. Last loop
                     DX_Sum := DX_Sum + Chars (K).DX;
                     DY_Sum := DY_Sum + Chars (K).DY;
                     Chars.Reference (K).DX := DX_Sum;
                     Chars.Reference (K).DY := DY_Sum;
                  end loop;
                  --  The chunk's spans, each a run of character data shaped
                  --  alone, placed in the chunk's direction.
                  Span_First := First;
                  while Span_First <= Last loop
                     declare
                        Span_Last : Positive := Span_First;
                        Width     : Real;
                        Origin    : constant Natural := Natural (Glyphs.Length);
                     begin
                        while Span_Last < Last and then Chars (Span_Last + 1).Run = Chars (Span_First).Run loop
                           Span_Last := Span_Last + 1;
                        end loop;
                        Shape_Span (First, Span_First, Span_Last, Width);
                        if RTL then
                           X := X - Width;
                        end if;
                        for G in Origin + 1 .. Natural (Glyphs.Length) loop
                           Glyphs.Reference (G).X := Glyphs (G).X + X;
                        end loop;
                        if not RTL then
                           X := X + Width;
                        end if;
                        Span_First := Span_Last + 1;
                     end;
                  end loop;
                  Stop := X + (if Last > First then Chars (Last).DX else 0.0);
                  X0 := Real'Min (0.0, Stop);
                  X1 := Real'Max (0.0, Stop);
                  Shift := (case Chars (First).Anchor is
                               when Styles.Anchor_Start => (if RTL then -X1 else -X0),
                               when Styles.Anchor_Middle => -(X0 + X1) / 2.0,
                               when Styles.Anchor_End => (if RTL then -X0 else -X1));
                  for G in Chunk_Start + 1 .. Natural (Glyphs.Length) loop
                     declare
                        P : Placed_Glyph renames Glyphs.Reference (G);
                     begin
                        P.X := P.X + Start_X + Shift + Chars (First).DX;
                        P.Y := P.Y + Start_Y + Chars (First).DY;
                     end;
                  end loop;
                  Pen_X := Start_X + Stop + Shift + Chars (First).DX;
                  Pen_Y := Start_Y + (if Last > First then Chars (Last).DY else 0.0) + Chars (First).DY;
                  First := Last + 1;
               end;
            end loop;
         end;
      end Layout_Text;

      --  A placed glyph's outline, in the text's user space.
      procedure Glyph_Path (G : Placed_Glyph; P : in out Path) is
         Scale : constant Real := G.Size / Real (Fonts.Units_Per_Em (Faces (G.Face)));
         R     : constant Real := G.Rotate * Ada.Numerics.Pi / 180.0;
      begin
         Fonts.Outline
           (Faces (G.Face), G.Glyph,
            Translation (G.X, G.Y) * (Cos (R), Sin (R), -Sin (R), Cos (R), 0.0, 0.0) * Scaling (Scale, -Scale),
            P, Segments);
      end Glyph_Path;

      function Text_Bounds (N : Node_Id; M : Matrix) return Rectangle is
         Glyphs : Glyph_Vectors.Vector;
         Used   : Style_Vectors.Vector;
         P      : Path;
      begin
         Layout_Text (N, Tree_Style (N), Glyphs, Used);
         for G of Glyphs loop
            Glyph_Path (G, P);
         end loop;
         return Geometry.Bounds (P, M);
      end Text_Bounds;

      --  Draw a text element: each run of glyphs of one style filled, then
      --  stroked, its paint's box the whole text's.
      procedure Draw_Text (N : Node_Id; S : Styles.Style; CTM : Matrix) is
         Glyphs : Glyph_Vectors.Vector;
         Used   : Style_Vectors.Vector;
         Whole  : Path;
         Box    : Rectangle;
      begin
         Layout_Text (N, S, Glyphs, Used);
         if Glyphs.Is_Empty then
            return;
         end if;
         for G of Glyphs loop
            Glyph_Path (G, Whole);
         end loop;
         Box := Geometry.Bounds (Whole, Identity);
         declare
            First : Positive := 1;
         begin
            while First <= Glyphs.Last_Index loop
               declare
                  Last   : Positive := First;
                  RS     : constant Styles.Style := Used (Glyphs (First).Style);
                  P      : Path;
                  Holder : Raster.Buffer;
                  Src    : Paint_Source;
                  Ok     : Boolean;
                  Cover  : Raster.Pixel_Box;
               begin
                  while Last < Glyphs.Last_Index and then Glyphs (Last + 1).Style = Glyphs (First).Style loop
                     Last := Last + 1;
                  end loop;
                  for K in First .. Last loop
                     Glyph_Path (Glyphs (K), P);
                  end loop;
                  if RS.Visible and then not P.Is_Empty then
                     if RS.Fill.Kind /= Styles.No_Paint then
                        Resolve_Paint (RS.Fill, RS, RS.Fill_Opacity, CTM, Box, Holder, Src, Ok);
                        if Ok then
                           Fill_Coverage (P, CTM, RS.Fill_Rule, Cover);
                           Composite (Cover, Src);
                        end if;
                     end if;
                     if RS.Stroke.Kind /= Styles.No_Paint then
                        Resolve_Paint (RS.Stroke, RS, RS.Stroke_Opacity, CTM, Box, Holder, Src, Ok);
                        if Ok then
                           Stroke_Coverage (P, RS, CTM, Cover);
                           Composite (Cover, Src);
                        end if;
                     end if;
                  end if;
                  First := Last + 1;
               end;
            end loop;
         end;
         --  Its links: each a with an href in it, around its glyphs.
         declare
            type Text_Link is record
               A    : Node_Id := No_Node;
               Area : Path;
            end record;
            package Text_Links is new Ada.Containers.Vectors (Positive, Text_Link);
            Found : Text_Links.Vector;
            function Link_Of (E : Node_Id) return Node_Id is
               C : Node_Id := E;
            begin
               while C /= No_Node and then C /= N loop
                  if not XML.Is_Foreign (Doc, C) and then XML.Name (Doc, C) = "a"
                    and then Styles.Trim (Get (C, "href")) /= ""
                  then
                     return C;
                  end if;
                  C := XML.Parent (Doc, C);
               end loop;
               return No_Node;
            end Link_Of;
         begin
            for G of Glyphs loop
               declare
                  A : constant Node_Id :=
                    (if G.Style <= Text_Elements.Last_Index then Link_Of (Text_Elements (G.Style)) else No_Node);
                  At_Link : Natural := 0;
               begin
                  if A /= No_Node then
                     for K in 1 .. Found.Last_Index loop
                        if Found (K).A = A then
                           At_Link := K;
                        end if;
                     end loop;
                     if At_Link = 0 then
                        Found.Append (Text_Link'(A, others => <>));
                        At_Link := Found.Last_Index;
                     end if;
                     Glyph_Path (G, Found (At_Link).Area);
                  end if;
               end;
            end loop;
            for L of Found loop
               declare
                  Area : constant Rectangle := Geometry.Bounds (L.Area, CTM);
               begin
                  if Has_Area (Area) then
                     Links.Append (Link_Area'(Ada.Strings.Unbounded.To_Unbounded_String
                                                (Styles.Trim (Get (L.A, "href"))),
                                              Float (Area.X0), Float (Area.Y0), Float (Area.X1), Float (Area.Y1),
                                              Ada.Strings.Unbounded.To_Unbounded_String (Link_Name (L.A))));
                  end if;
               end;
            end loop;
         end;
      end Draw_Text;

      ------------------------------------------------------------------------
      --  Clips, masks and layers
      ------------------------------------------------------------------------

      --  Clips meet as cairo intersects them, geometrically: where their
      --  edges coincide a pixel keeps one edge's coverage, not the product.
      procedure Intersect (Into : in out Raster.Float_Array; By : Raster.Float_Array) is
      begin
         for I in 0 .. Pixels - 1 loop
            Into (I) := Float'Min (Into (I), By (I));
         end loop;
      end Intersect;

      procedure Multiply (Into : in out Raster.Float_Array; By : Raster.Float_Array) is
      begin
         for I in 0 .. Pixels - 1 loop
            Into (I) := Into (I) * By (I);
         end loop;
      end Multiply;

      function Lookup_Element (Id : String; Element : String) return Node_Id is
         N : constant Node_Id := Lookup (Id);
      begin
         return (if Is_SVG (N, Element) then N else No_Node);
      end Lookup_Element;

      --  The coverage of a clip path, for an element whose user space CTM
      --  maps and whose bounding box there is Box, into Into (all of it).
      procedure Render_Clip (Clip_Node : Node_Id; CTM : Matrix; Box : Rectangle; Into : in out Raster.Float_Array) is
         Bounding : constant Boolean := Get (Clip_Node, "clipPathUnits") = "objectBoundingBox";
         M : Matrix := CTM * Transform_Of (Clip_Node);

         --  The children make one polygon, filled by the last one's clip
         --  rule, as librsvg appends them all to one cairo path. A
         --  clip-path on the clip path or on its children is not followed,
         --  as librsvg does not follow it either.
         Edges : Raster.Edge_Vectors.Vector;
         Rule  : Raster.Fill_Rule := Raster.Non_Zero;

         procedure Add_Shape (Shape : Node_Id; S : Styles.Style; SM : Matrix) is
            P     : Path;
            Lines : Polylines;
         begin
            Build_Path (Shape, P);
            if P.Is_Empty then
               return;
            end if;
            Flatten (P, SM, Tolerance, Lines);
            Raster.Add_Polylines (Edges, Lines);
            Rule := S.Clip_Rule;
         end Add_Shape;
      begin
         Into := [others => 0.0];
         if Active (Positive (Clip_Node)) then
            return;
         end if;
         if Bounding then
            if not Has_Area (Box) then
               return;
            end if;
            M := M * Box_Matrix (Box);
         end if;
         Active.Replace_Element (Positive (Clip_Node), True);
         declare
            C : Node_Id := XML.First_Child (Doc, Clip_Node);
         begin
            while C /= No_Node loop
               if not XML.Is_Foreign (Doc, C) then
                  declare
                     S : constant Styles.Style := Tree_Style (C);
                  begin
                     if S.Display and then S.Visible then
                        if Is_Shape (C) then
                           Add_Shape (C, S, M * Transform_Of (C));
                        elsif Name (C) = "use" then
                           declare
                              Ref : constant Node_Id := Referenced (C);
                           begin
                              if Ref /= No_Node and then Is_Shape (Ref) then
                                 declare
                                    RS : constant Styles.Style := Cascade (Ref, S);
                                 begin
                                    if RS.Display and then RS.Visible then
                                       Add_Shape (Ref, RS, M * Transform_Of (C)
                                                  * Translation (Horizontal (C, "x"), Vertical (C, "y"))
                                                  * Transform_Of (Ref));
                                    end if;
                                 end;
                              end if;
                           end;
                        end if;
                     end if;
                  end;
               end if;
               C := XML.Next_Sibling (Doc, C);
            end loop;
         end;
         Active.Replace_Element (Positive (Clip_Node), False);
         declare
            Cov : Raster.Pixel_Box;
         begin
            Raster.Rasterize (Edges, Rule, W, H, Scratch.Data.all, Cov);
            for Y in Cov.Y0 .. Cov.Y1 loop
               for X in Cov.X0 .. Cov.X1 loop
                  Into (Y * W + X) := Scratch.Data (Y * W + X);
                  Scratch.Data (Y * W + X) := 0.0;
               end loop;
            end loop;
         end;
      exception
         when others =>
            Active.Replace_Element (Positive (Clip_Node), False);
            raise;
      end Render_Clip;

      --  Coverage of a rectangle (user space, mapped by M), times the current
      --  clip, into Into.
      procedure Rectangle_Coverage (M : Matrix; X, Y, RW, RH : Real; Into : in out Raster.Float_Array) is
         P   : Path;
         Box : Raster.Pixel_Box;
      begin
         Into := [others => 0.0];
         Rectangle_Path (P, X, Y, RW, RH);
         Fill_Coverage (P, M, Raster.Non_Zero, Box);
         for Y_I in Box.Y0 .. Box.Y1 loop
            for X_I in Box.X0 .. Box.X1 loop
               declare
                  I : constant Natural := Y_I * W + X_I;
               begin
                  Into (I) := Scratch.Data (I);
                  Scratch.Data (I) := 0.0;
               end;
            end loop;
         end loop;
      end Rectangle_Coverage;

      --  The luminance coverage of a mask, for an element whose user space
      --  CTM maps and whose bounding box there is Box.
      procedure Render_Mask (Mask_Node : Node_Id; CTM : Matrix; Box : Rectangle; Into : in out Raster.Float_Array) is
         Bounding : constant Boolean := Get (Mask_Node, "maskUnits") /= "userSpaceOnUse";
         Content_Bounding : constant Boolean := Get (Mask_Node, "maskContentUnits") = "objectBoundingBox";
         X, Y, MW, MH : Real;

         function Fraction (Attribute : String; Default : Real) return Real is
            L : constant Styles.Length := Length_Of (Mask_Node, Attribute, (Default * 100.0, Styles.Percent));
         begin
            return (if L.Unit = Styles.Percent then L.Value / 100.0 else Styles.Resolve (L, 1.0));
         end Fraction;
      begin
         Into := [others => 0.0];
         if Active (Positive (Mask_Node)) or else ((Bounding or else Content_Bounding) and then not Has_Area (Box))
         then
            return;
         end if;
         if Bounding then
            X := Box.X0 + Fraction ("x", -0.1) * (Box.X1 - Box.X0);
            Y := Box.Y0 + Fraction ("y", -0.1) * (Box.Y1 - Box.Y0);
            MW := Fraction ("width", 1.2) * (Box.X1 - Box.X0);
            MH := Fraction ("height", 1.2) * (Box.Y1 - Box.Y0);
         else
            X := Styles.Resolve (Length_Of (Mask_Node, "x", (-10.0, Styles.Percent)), VP_W);
            Y := Styles.Resolve (Length_Of (Mask_Node, "y", (-10.0, Styles.Percent)), VP_H);
            MW := Styles.Resolve (Length_Of (Mask_Node, "width", (120.0, Styles.Percent)), VP_W);
            MH := Styles.Resolve (Length_Of (Mask_Node, "height", (120.0, Styles.Percent)), VP_H);
         end if;
         if not (MW > 0.0 and then MH > 0.0) then
            return;
         end if;
         declare
            Layer      : Raster.Buffer;
            Region     : Raster.Buffer;
            Saved_Target : constant Raster.Float_Array_Access := Target;
            Saved_Clip   : constant Raster.Float_Array_Access := Clip;
            Content_M  : constant Matrix := (if Content_Bounding then CTM * Box_Matrix (Box) else CTM);
            Parent     : constant Styles.Style := Tree_Style (Mask_Node);
            C          : Node_Id := XML.First_Child (Doc, Mask_Node);
         begin
            Raster.Allocate (Layer, 4 * Pixels);
            Raster.Allocate (Region, Pixels);
            Rectangle_Coverage (CTM, X, Y, MW, MH, Region.Data.all);
            Target := Layer.Data;
            Clip := Region.Data;
            Active.Replace_Element (Positive (Mask_Node), True);
            begin
               while C /= No_Node loop
                  Draw_Node (C, Content_M, Parent);
                  C := XML.Next_Sibling (Doc, C);
               end loop;
            exception
               when others =>
                  Target := Saved_Target;
                  Clip := Saved_Clip;
                  Active.Replace_Element (Positive (Mask_Node), False);
                  raise;
            end;
            Active.Replace_Element (Positive (Mask_Node), False);
            Target := Saved_Target;
            Clip := Saved_Clip;
            --  Luminance from premultiplied colour held in bytes, with
            --  librsvg's weights and its rounding down.
            for I in 0 .. Pixels - 1 loop
               declare
                  function Level (V : Float) return Long_Long_Integer is
                    (Long_Long_Integer (Float'Floor (Float'Max (0.0, Float'Min (1.0, V)) * 255.0 + 0.5)));
                  Sum : constant Long_Long_Integer :=
                    (Level (Layer.Data (4 * I)) * 14_042 + Level (Layer.Data (4 * I + 1)) * 47_240
                     + Level (Layer.Data (4 * I + 2)) * 4_769) * 255 / 2 ** 24;
               begin
                  Into (I) := Float (Long_Long_Integer'Min (255, Sum)) / 255.0;
               end;
            end loop;
         end;
      end Render_Mask;

      --  An element's bounding box as cairo's path extents give it to
      --  librsvg: its content's extents in device space, mapped back to its
      --  user space and boxed again (a rotated box comes back larger).
      function Cairo_Bounds (N : Node_Id; CTM : Matrix) return Rectangle is
         Device  : constant Rectangle := Content_Bounds (N, CTM, 0);
         Inverse : Matrix;
         Ok      : Boolean;
         Result  : Rectangle := Empty_Rectangle;
      begin
         Invert (CTM, Inverse, Ok);
         if not Ok or else Is_Empty (Device) then
            return Content_Bounds (N, Identity, 0);
         end if;
         Include (Result, Apply (Inverse, (Device.X0, Device.Y0)));
         Include (Result, Apply (Inverse, (Device.X1, Device.Y0)));
         Include (Result, Apply (Inverse, (Device.X0, Device.Y1)));
         Include (Result, Apply (Inverse, (Device.X1, Device.Y1)));
         return Result;
      end Cairo_Bounds;

      --  Draw an element into a layer of its own (feImage): user space M,
      --  its style inherited from Parent's.
      procedure Draw_Element (N : Node_Id; Parent : Node_Id; M : Matrix; Into : Raster.Float_Array_Access) is
         Saved_Target : constant Raster.Float_Array_Access := Target;
         Saved_Clip   : constant Raster.Float_Array_Access := Clip;
      begin
         Target := Into;
         Clip := null;
         Draw_Node (N, M, Tree_Style (Parent));
         Target := Saved_Target;
         Clip := Saved_Clip;
      exception
         when others =>
            Target := Saved_Target;
            Clip := Saved_Clip;
            raise;
      end Draw_Element;

      --  Run an element's filter over its layer.
      procedure Run_Filter
        (Filter_Node : Node_Id; S : Styles.Style; CTM : Matrix; Box : Rectangle; Layer : in out Raster.Float_Array)
      is
         --  FillPaint and StrokePaint: the paint over the whole canvas.
         procedure Paint_Layer (Fill : Boolean; Into : Raster.Float_Array_Access) is
            Holder : Raster.Buffer;
            Src : Paint_Source;
            Ok  : Boolean;
         begin
            if Fill then
               Resolve_Paint (S.Fill, S, S.Fill_Opacity, CTM, Box, Holder, Src, Ok);
            else
               Resolve_Paint (S.Stroke, S, S.Stroke_Opacity, CTM, Box, Holder, Src, Ok);
            end if;
            if not Ok then
               return;
            end if;
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  declare
                     K : constant Natural := 4 * (Y * W + X);
                  begin
                     Sample (Src, Real (X) + 0.5, Real (Y) + 0.5, Into (K), Into (K + 1), Into (K + 2), Into (K + 3));
                  end;
               end loop;
            end loop;
         end Paint_Layer;
         --  BackgroundImage: the layers under this one, each painted over
         --  those before it.
         procedure Backdrop (Into : Raster.Float_Array_Access) is
         begin
            for T of Under loop
               for I in 0 .. Pixels - 1 loop
                  declare
                     K    : constant Natural := 4 * I;
                     Keep : constant Float := 1.0 - T (K + 3);
                  begin
                     for C in 0 .. 3 loop
                        Into (K + C) := T (K + C) + Into (K + C) * Keep;
                     end loop;
                  end;
               end loop;
            end loop;
         end Backdrop;
      begin
         Filters.Apply
           (Doc, Filter_Node, Layer, W, H, CTM, Box, VP_W, VP_H, Bounds, Filter_Work, Tree_Style'Access,
            Lookup'Access, Draw_Element'Access, Paint_Layer'Access, Backdrop'Access);
      end Run_Filter;

      --  Draw an element's content (Content) with its filter (colour
      --  matrices only), opacity, clip path and mask: through a layer when
      --  it has a filter, opacity or a mask.
      procedure Effects
        (N       : Node_Id;
         S       : Styles.Style;
         CTM     : Matrix;
         Content : not null access procedure)
      is
         Clip_Node : constant Node_Id := Lookup_Element (US (S.Clip_Path), "clipPath");
         Mask_Node : constant Node_Id := Lookup_Element (US (S.Mask), "mask");
         Box       : Rectangle := Empty_Rectangle;
         Filter_Node : constant Node_Id := Lookup_Element (US (S.Filter), "filter");
         Filtered  : constant Boolean := Filter_Node /= No_Node;
      begin
         if S.Opacity <= 0.0 then
            return;
         end if;
         if Clip_Node /= No_Node or else Mask_Node /= No_Node then
            Box := Content_Bounds (N, Identity, 0);
         end if;
         if Mask_Node = No_Node and then S.Opacity >= 1.0 and then not Filtered then
            if Clip_Node = No_Node then
               Content.all;
               return;
            end if;
            declare
               Own   : Raster.Buffer;
               Saved : constant Raster.Float_Array_Access := Clip;
            begin
               Raster.Allocate (Own, Pixels);
               Render_Clip (Clip_Node, CTM, Box, Own.Data.all);
               if Saved /= null then
                  Intersect (Own.Data.all, Saved.all);
               end if;
               Clip := Own.Data;
               Content.all;
               Clip := Saved;
            exception
               when others =>
                  Clip := Saved;
                  raise;
            end;
            return;
         end if;
         declare
            Layer  : Raster.Buffer;
            Factor : Raster.Buffer;
            Saved_Target : constant Raster.Float_Array_Access := Target;
            Saved_Clip   : constant Raster.Float_Array_Access := Clip;
            Opacity : constant Float := Float (S.Opacity);
         begin
            Raster.Allocate (Layer, 4 * Pixels);
            Target := Layer.Data;
            Clip := null;
            Under.Append (Saved_Target);
            begin
               Content.all;
               Target := Saved_Target;
               Clip := Saved_Clip;
               if Filtered then
                  Run_Filter (Filter_Node, S, CTM, Cairo_Bounds (N, CTM), Layer.Data.all);
               end if;
            exception
               when others =>
                  Target := Saved_Target;
                  Clip := Saved_Clip;
                  Under.Delete_Last;
                  raise;
            end;
            Under.Delete_Last;
            if Clip_Node /= No_Node or else Mask_Node /= No_Node or else Clip /= null then
               Raster.Allocate (Factor, Pixels);
               Factor.Data.all := [others => 1.0];
               if Clip /= null then
                  Factor.Data.all := Clip.all;
               end if;
               if Clip_Node /= No_Node then
                  declare
                     Own : Raster.Buffer;
                  begin
                     Raster.Allocate (Own, Pixels);
                     Render_Clip (Clip_Node, CTM, Box, Own.Data.all);
                     Intersect (Factor.Data.all, Own.Data.all);
                  end;
               end if;
               if Mask_Node /= No_Node then
                  declare
                     Own : Raster.Buffer;
                  begin
                     Raster.Allocate (Own, Pixels);
                     Render_Mask (Mask_Node, CTM, Box, Own.Data.all);
                     Multiply (Factor.Data.all, Own.Data.all);
                  end;
               end if;
            end if;
            declare
               L    : Raster.Float_Array renames Layer.Data.all;
               Dest : Raster.Float_Array renames Target.all;
            begin
               for I in 0 .. Pixels - 1 loop
                  declare
                     K : constant Natural := 4 * I;
                  begin
                     if L (K + 3) > 0.0 then
                        declare
                           F : constant Float := (if Factor.Data = null then Opacity else Opacity * Factor.Data (I));
                           Keep : constant Float := 1.0 - L (K + 3) * F;
                        begin
                           if F > 0.0 then
                              Dest (K) := L (K) * F + Dest (K) * Keep;
                              Dest (K + 1) := L (K + 1) * F + Dest (K + 1) * Keep;
                              Dest (K + 2) := L (K + 2) * F + Dest (K + 2) * Keep;
                              Dest (K + 3) := L (K + 3) * F + Dest (K + 3) * Keep;
                           end if;
                        end;
                     end if;
                  end;
               end loop;
            end;
         end;
      end Effects;

      --  Draw Content clipped to a rectangle (user space, mapped by M).
      procedure With_Clip_Rectangle (M : Matrix; X, Y, RW, RH : Real; Content : not null access procedure) is
         D0 : constant Point := Apply (M, (X, Y));
         D1 : constant Point := Apply (M, (X + RW, Y + RH));
      begin
         --  A rectangle holding the whole canvas clips nothing.
         if M.B = 0.0 and then M.C = 0.0
           and then Real'Min (D0.X, D1.X) <= 0.0 and then Real'Min (D0.Y, D1.Y) <= 0.0
           and then Real'Max (D0.X, D1.X) >= Real (W) and then Real'Max (D0.Y, D1.Y) >= Real (H)
         then
            Content.all;
            return;
         end if;
         declare
            Own   : Raster.Buffer;
            Saved : constant Raster.Float_Array_Access := Clip;
         begin
            Raster.Allocate (Own, Pixels);
            Rectangle_Coverage (M, X, Y, RW, RH, Own.Data.all);
            if Saved /= null then
               Intersect (Own.Data.all, Saved.all);
            end if;
            Clip := Own.Data;
            Content.all;
            Clip := Saved;
         exception
            when others =>
               Clip := Saved;
               raise;
         end;
      end With_Clip_Rectangle;

      --  Draw the children of a viewport-making element (a nested svg, a
      --  symbol): its viewBox fitted into X, Y, VW, VH of the space M maps.
      procedure Draw_Viewport
        (N      : Node_Id;
         S      : Styles.Style;
         M      : Matrix;
         X, Y   : Real;
         VW, VH : Real)
      is
         VB    : constant View_Box := Parse_View_Box (Get (N, "viewBox"));
         Inner : constant Matrix :=
           (if VB.Valid then M * Fit_Box (VB, X, Y, VW, VH, Parse_Aspect (Get (N, "preserveAspectRatio")))
            else M * Translation (X, Y));

         procedure Children is
            Saved_W : constant Real := VP_W;
            Saved_H : constant Real := VP_H;
            C       : Node_Id := XML.First_Child (Doc, N);
         begin
            VP_W := (if VB.Valid then VB.W else VW);
            VP_H := (if VB.Valid then VB.H else VH);
            while C /= No_Node loop
               Draw_Node (C, Inner, S);
               C := XML.Next_Sibling (Doc, C);
            end loop;
            VP_W := Saved_W;
            VP_H := Saved_H;
         exception
            when others =>
               VP_W := Saved_W;
               VP_H := Saved_H;
               raise;
         end Children;

         procedure Clipped is
         begin
            if S.Overflow = Styles.Overflow_Visible then
               Children;
            else
               With_Clip_Rectangle (M, X, Y, VW, VH, Children'Access);
            end if;
         end Clipped;
      begin
         if VB.Empty or else not (VW > 0.0 and then VH > 0.0) then
            return;
         end if;
         Effects (N, S, M, Clipped'Access);
      end Draw_Viewport;

      --  Whether a child of a switch passes its conditions.
      function Passes (N : Node_Id) return Boolean is
      begin
         if Has (N, "requiredExtensions") then
            return False;
         end if;
         if Has (N, "systemLanguage") then
            declare
               List  : constant String := Get (N, "systemLanguage");
               Start : Natural := List'First;
            begin
               for I in List'First .. List'Last + 1 loop
                  if I > List'Last or else List (I) = ',' then
                     declare
                        Item : constant String :=
                          Ada.Characters.Handling.To_Lower (Styles.Trim (List (Start .. I - 1)));
                     begin
                        if Item'Length >= 2 and then Item (Item'First .. Item'First + 1) = Language then
                           return True;
                        end if;
                     end;
                     Start := I + 1;
                  end if;
               end loop;
               return False;
            end;
         end if;
         return True;
      end Passes;

      ------------------------------------------------------------------------
      --  Markers
      ------------------------------------------------------------------------

      --  A marker's orientation: auto, auto-start-reverse or an angle.
      type Orientation is (Orient_Angle, Orient_Auto, Orient_Auto_Reverse);

      --  Draw one marker at (X, Y) of a shape in user space CTM, turned to
      --  Angle (radians) when it orients itself, scaled by Stroke_Width.
      procedure Draw_Marker
        (Marker       : Node_Id;
         CTM          : Matrix;
         X, Y, Angle  : Real;
         Start        : Boolean;
         Stroke_Width : Real)
      is
         S        : constant Styles.Style := Tree_Style (Marker);
         MW       : constant Real := Styles.Resolve (Length_Of (Marker, "markerWidth", (3.0, Styles.User)), VP_W,
                                                     S.Font_Size);
         MH       : constant Real := Styles.Resolve (Length_Of (Marker, "markerHeight", (3.0, Styles.User)), VP_H,
                                                     S.Font_Size);
         VB       : constant View_Box := Parse_View_Box (Get (Marker, "viewBox"));
         Orient   : Orientation := Orient_Angle;
         Rotation : Real := 0.0;
         M        : Matrix;
         CW, CH   : Real;
      begin
         if abs MW < 1.0E-9 or else abs MH < 1.0E-9 or else VB.Empty then
            return;
         end if;
         declare
            Text : constant String := Ada.Strings.Fixed.Trim (Get (Marker, "orient"), Ada.Strings.Both);
            Pos  : Natural := Text'First;
            V    : Real;
            Ok   : Boolean;
         begin
            if Text = "auto" then
               Orient := Orient_Auto;
            elsif Text = "auto-start-reverse" then
               Orient := Orient_Auto_Reverse;
            elsif Text'Length > 0 then
               Read_Number (Text, Pos, V, Ok);
               if Ok then
                  declare
                     Unit : constant String := Text (Pos .. Text'Last);
                  begin
                     if Unit = "" or else Unit = "deg" then
                        Rotation := V * Ada.Numerics.Pi / 180.0;
                     elsif Unit = "grad" then
                        Rotation := V * Ada.Numerics.Pi / 200.0;
                     elsif Unit = "rad" then
                        Rotation := V;
                     elsif Unit = "turn" then
                        Rotation := V * 2.0 * Ada.Numerics.Pi;
                     end if;
                  end;
               end if;
            end if;
         end;
         case Orient is
            when Orient_Angle => null;
            when Orient_Auto => Rotation := Angle;
            when Orient_Auto_Reverse => Rotation := (if Start then Angle + Ada.Numerics.Pi else Angle);
         end case;
         M := CTM * Translation (X, Y) * (Cos (Rotation), Sin (Rotation), -Sin (Rotation), Cos (Rotation), 0.0, 0.0);
         if Get (Marker, "markerUnits") /= "userSpaceOnUse" then
            M := M * Scaling (Stroke_Width, Stroke_Width);
         end if;
         if VB.Valid then
            declare
               Fit : constant Matrix :=
                 Fit_Box (VB, 0.0, 0.0, MW, MH, Parse_Aspect (Get (Marker, "preserveAspectRatio")));
            begin
               --  The fit's scale alone: librsvg leaves out its alignment.
               M := M * Scaling (Fit.A, Fit.D);
            end;
            CW := VB.W;
            CH := VB.H;
         else
            CW := MW;
            CH := MH;
         end if;
         declare
            Saved_W : constant Real := VP_W;
            Saved_H : constant Real := VP_H;

            procedure Children is
               C : Node_Id := XML.First_Child (Doc, Marker);
            begin
               while C /= No_Node loop
                  Draw_Node (C, M, S);
                  C := XML.Next_Sibling (Doc, C);
               end loop;
            end Children;

            procedure Clipped is
            begin
               if S.Overflow = Styles.Overflow_Visible then
                  Children;
                  return;
               end if;
               --  Each clip is a layer the size of the canvas: a path of
               --  many vertices spends the work budget, and past it its
               --  markers are left out.
               if Filter_Work < Pixels then
                  return;
               end if;
               Filter_Work := Filter_Work - Pixels;
               if VB.Valid then
                  With_Clip_Rectangle (M, VB.X, VB.Y, VB.W, VB.H, Children'Access);
               else
                  With_Clip_Rectangle (M, 0.0, 0.0, MW, MH, Children'Access);
               end if;
            end Clipped;
         begin
            VP_W := CW;
            VP_H := CH;
            M := M * Translation (-Horizontal (Marker, "refX"), -Vertical (Marker, "refY"));
            Active.Replace_Element (Positive (Marker), True);
            Effects (Marker, S, M, Clipped'Access);
            Active.Replace_Element (Positive (Marker), False);
            VP_W := Saved_W;
            VP_H := Saved_H;
         exception
            when others =>
               Active.Replace_Element (Positive (Marker), False);
               VP_W := Saved_W;
               VP_H := Saved_H;
               raise;
         end;
      end Draw_Marker;

      --  The markers of a path, placed as librsvg places them: the path cut
      --  into segments (an arc one segment, a lone move a point), a start
      --  marker where each subpath begins, a middle one at every vertex
      --  after, an end one at the last; turned along the bisector of the
      --  directions in and out.
      procedure Draw_Markers (S : Styles.Style; CTM : Matrix; P : Path) is
         type Piece is record
            Point : Boolean := False;
            X1, Y1, X2, Y2, X3, Y3, X4, Y4 : Real := 0.0;
         end record;
         package Piece_Vectors is new Ada.Containers.Vectors (Positive, Piece);
         Pieces   : Piece_Vectors.Vector;
         --  The path's commands, an arc one, and whether each closes.
         Closes   : Flag_Vectors.Vector;
         Width    : constant Real := Styles.Resolve (S.Stroke_Width, Diagonal, S.Font_Size);
         Starts   : constant Node_Id := Lookup_Element (US (S.Marker_Start), "marker");
         Middles  : constant Node_Id := Lookup_Element (US (S.Marker_Mid), "marker");
         Ends     : constant Node_Id := Lookup_Element (US (S.Marker_End), "marker");

         function Same (X1, Y1, X2, Y2 : Real) return Boolean is
           (abs (X1 - X2) < 1.0 / 256.0 and then abs (Y1 - Y2) < 1.0 / 256.0);

         --  The directions in and out of a piece, when it has any.
         procedure Directions (C : Piece; Found : out Boolean; V1X, V1Y, V2X, V2Y : out Real) is
            C12 : constant Boolean := Same (C.X1, C.Y1, C.X2, C.Y2);
            C13 : constant Boolean := Same (C.X1, C.Y1, C.X3, C.Y3);
            C14 : constant Boolean := Same (C.X1, C.Y1, C.X4, C.Y4);
            C23 : constant Boolean := Same (C.X2, C.Y2, C.X3, C.Y3);
            C24 : constant Boolean := Same (C.X2, C.Y2, C.X4, C.Y4);
            C34 : constant Boolean := Same (C.X3, C.Y3, C.X4, C.Y4);
         begin
            Found := not C.Point and then not (C12 and then C13 and then C14);
            V1X := 0.0;
            V1Y := 0.0;
            V2X := 0.0;
            V2Y := 0.0;
            if not Found then
               return;
            elsif C12 and then C13 then
               V1X := C.X4 - C.X1;
               V1Y := C.Y4 - C.Y1;
               V2X := C.X4 - C.X3;
               V2Y := C.Y4 - C.Y3;
            elsif C12 and then C34 then
               V1X := C.X4 - C.X1;
               V1Y := C.Y4 - C.Y1;
               V2X := V1X;
               V2Y := V1Y;
            elsif C23 and then C24 then
               V1X := C.X2 - C.X1;
               V1Y := C.Y2 - C.Y1;
               V2X := C.X4 - C.X1;
               V2Y := C.Y4 - C.Y1;
            elsif C12 then
               V1X := C.X3 - C.X1;
               V1Y := C.Y3 - C.Y1;
               V2X := C.X4 - C.X3;
               V2Y := C.Y4 - C.Y3;
            elsif C34 then
               V1X := C.X2 - C.X1;
               V1Y := C.Y2 - C.Y1;
               V2X := C.X4 - C.X2;
               V2Y := C.Y4 - C.Y2;
            else
               V1X := C.X2 - C.X1;
               V1Y := C.Y2 - C.Y1;
               V2X := C.X4 - C.X3;
               V2Y := C.Y4 - C.Y3;
            end if;
         end Directions;

         function Normal (A : Real) return Real is
            Two_Pi : constant Real := 2.0 * Ada.Numerics.Pi;
            R      : constant Real := A - Two_Pi * Real'Truncation (A / Two_Pi);
         begin
            return (if abs R < 1.0E-12 then 0.0 elsif R < 0.0 then R + Two_Pi else R);
         end Normal;

         function Angle_Of (VX, VY : Real) return Real is
           (if VX = 0.0 and then VY = 0.0 then 0.0 else Normal (Arctan (VY, VX)));

         function Bisect (A, B : Real) return Real is
            Half : constant Real := (B - A) * 0.5;
         begin
            return (if abs Half > Ada.Numerics.Pi / 2.0 then Normal (A + Half - Ada.Numerics.Pi)
                    else Normal (A + Half));
         end Bisect;

         --  The direction into the piece at I, looking back.
         procedure Incoming (I : Natural; Found : out Boolean; Angle : out Real) is
            V1X, V1Y, V2X, V2Y : Real;
         begin
            Found := False;
            Angle := 0.0;
            for K in reverse 1 .. I loop
               exit when Pieces (K).Point;
               Directions (Pieces (K), Found, V1X, V1Y, V2X, V2Y);
               if Found then
                  Angle := Angle_Of (V2X, V2Y);
                  return;
               end if;
            end loop;
         end Incoming;

         procedure Outgoing (I : Positive; Found : out Boolean; Angle : out Real) is
            V1X, V1Y, V2X, V2Y : Real;
         begin
            Found := False;
            Angle := 0.0;
            for K in I .. Pieces.Last_Index loop
               exit when Pieces (K).Point;
               Directions (Pieces (K), Found, V1X, V1Y, V2X, V2Y);
               if Found then
                  Angle := Angle_Of (V1X, V1Y);
                  return;
               end if;
            end loop;
         end Outgoing;

         procedure Emit (Marker : Node_Id; X, Y, Angle : Real; Start : Boolean := False) is
         begin
            if Marker /= No_Node and then not Active (Positive (Marker)) and then Visits > 0 then
               Draw_Marker (Marker, CTM, X, Y, Angle, Start, Width);
            end if;
         end Emit;
      begin
         if (Starts = No_Node and then Middles = No_Node and then Ends = No_Node) or else abs Width < 1.0E-9 then
            return;
         end if;
         declare
            Cur, Last, Start : Point;
            State : Natural := 0;  --  0 initial, 1 new subpath, 2 in one, 3 closed
         begin
            for Seg of P loop
               Last := Cur;
               case Seg.Kind is
                  when Move =>
                     Closes.Append (False);
                     Cur := Seg.P3;
                     Start := Cur;
                     case State is
                        when 0 | 2 => State := 1;
                        when 1 =>
                           Pieces.Append (Piece'(Point => True, X1 => Last.X, Y1 => Last.Y, others => <>));
                        when others => State := 0;
                     end case;
                  when Line =>
                     Closes.Append (False);
                     Cur := Seg.P3;
                     Pieces.Append (Piece'(False, Last.X, Last.Y, Cur.X, Cur.Y, Last.X, Last.Y, Cur.X, Cur.Y));
                     State := 2;
                  when Cubic =>
                     Cur := Seg.P3;
                     if Seg.Arc_Part and then not Pieces.Is_Empty then
                        declare
                           Prior : Piece renames Pieces.Reference (Pieces.Last_Index);
                        begin
                           Prior.X3 := Seg.P2.X;
                           Prior.Y3 := Seg.P2.Y;
                           Prior.X4 := Cur.X;
                           Prior.Y4 := Cur.Y;
                        end;
                     else
                        Closes.Append (False);
                        Pieces.Append
                          (Piece'(False, Last.X, Last.Y, Seg.P1.X, Seg.P1.Y, Seg.P2.X, Seg.P2.Y, Cur.X, Cur.Y));
                     end if;
                     State := 2;
                  when Close =>
                     Closes.Append (True);
                     Cur := Start;
                     Pieces.Append (Piece'(False, Last.X, Last.Y, Cur.X, Cur.Y, Last.X, Last.Y, Cur.X, Cur.Y));
                     State := 3;
               end case;
            end loop;
            if State = 1 then
               Pieces.Append (Piece'(Point => True, X1 => Cur.X, Y1 => Cur.Y, others => <>));
            end if;
         end;
         declare
            In_Subpath : Boolean := False;
            Found_In, Found_Out : Boolean;
            A_In, A_Out : Real;
         begin
            for I in 1 .. Pieces.Last_Index loop
               declare
                  C : constant Piece := Pieces (I);
               begin
                  if C.Point then
                     if In_Subpath then
                        Incoming (I - 1, Found_In, A_In);
                        Emit (Ends, Pieces (I - 1).X4, Pieces (I - 1).Y4, A_In);
                     end if;
                     Emit (Middles, C.X1, C.Y1, 0.0);
                     In_Subpath := False;
                  elsif not In_Subpath then
                     Outgoing (I, Found_Out, A_Out);
                     Emit (Starts, C.X1, C.Y1, A_Out, Start => True);
                     In_Subpath := True;
                  else
                     Incoming (I - 1, Found_In, A_In);
                     Outgoing (I, Found_Out, A_Out);
                     Emit (Middles, C.X1, C.Y1,
                           (if Found_In and then Found_Out then Bisect (A_In, A_Out)
                            elsif Found_In then A_In elsif Found_Out then A_Out else 0.0));
                  end if;
               end;
            end loop;
            if not Pieces.Is_Empty and then not Pieces.Last_Element.Point then
               Incoming (Pieces.Last_Index, Found_In, A_In);
               --  librsvg looks for a closing command just past as many
               --  commands as there are pieces.
               if Natural (Closes.Length) > Natural (Pieces.Length) and then Closes (Pieces.Last_Index + 1) then
                  Outgoing (1, Found_Out, A_Out);
                  A_In := Bisect (A_In, A_Out);
               end if;
               Emit (Ends, Pieces.Last_Element.X4, Pieces.Last_Element.Y4, A_In);
            end if;
         end;
      end Draw_Markers;

      procedure Draw_Node (N : Node_Id; Parent_CTM : Matrix; Parent_Style : Styles.Style) is
      begin
         if XML.Is_Foreign (Doc, N) or else Visits = 0 or else Active (Positive (N)) then
            return;
         end if;
         declare
            Kind : constant String := Name (N);
         begin
            if not (Kind in "g" | "a" | "svg" | "use" | "switch" | "image" | "text" or else Is_Shape (N)) then
               return;
            end if;
            Visits := Visits - 1;
            declare
               S   : constant Styles.Style := Cascade (N, Parent_Style);
               CTM : constant Matrix := Parent_CTM * Transform_Of (N);

               procedure Children is
                  C : Node_Id := XML.First_Child (Doc, N);
               begin
                  while C /= No_Node loop
                     Draw_Node (C, CTM, S);
                     C := XML.Next_Sibling (Doc, C);
                  end loop;
               end Children;

               procedure First_Passing is
                  C : Node_Id := XML.First_Child (Doc, N);
               begin
                  while C /= No_Node loop
                     if not XML.Is_Foreign (Doc, C) and then Passes (C) then
                        Draw_Node (C, CTM, S);
                        return;
                     end if;
                     C := XML.Next_Sibling (Doc, C);
                  end loop;
               end First_Passing;

               procedure Text_Content is
               begin
                  Draw_Text (N, S, CTM);
               end Text_Content;

               procedure Shape is
               begin
                  Draw_Shape (N, S, CTM);
                  if S.Visible and then Kind in "path" | "line" | "polyline" | "polygon" then
                     declare
                        P : Path;
                     begin
                        Build_Path (N, P);
                        Draw_Markers (S, CTM, P);
                     end;
                  end if;
               end Shape;

               procedure Picture is
                  Img : aliased Image;
                  Ok  : Boolean;
               begin
                  if not S.Visible then
                     return;
                  end if;
                  Images.Load (Get (N, "href"), Bounds, Img, Ok);
                  if not Ok then
                     return;
                  end if;
                  declare
                     X  : constant Real := Horizontal (N, "x");
                     Y  : constant Real := Vertical (N, "y");
                     RW : constant Real :=
                       (if Has (N, "width") then Horizontal (N, "width") else Real (Img.Width));
                     RH : constant Real :=
                       (if Has (N, "height") then Vertical (N, "height") else Real (Img.Height));
                     A  : constant Aspect := Parse_Aspect (Get (N, "preserveAspectRatio"));
                     M  : constant Matrix :=
                       CTM * Fit_Box ((0.0, 0.0, Real (Img.Width), Real (Img.Height), True, False), X, Y, RW, RH, A);
                     Src : Paint_Source;
                     P   : Path;
                     Box : Raster.Pixel_Box;
                     Got : Boolean;
                  begin
                     if not (RW > 0.0 and then RH > 0.0) then
                        return;
                     end if;
                     Src.Kind := Bitmap;
                     Src.Picture := Img'Unchecked_Access;
                     Invert (M, Src.Inverse, Got);
                     if not Got then
                        return;
                     end if;
                     --  Sliced, the picture overflows its viewport and is cut
                     --  to it; met, it lies within.
                     if A.Slice then
                        Rectangle_Path (P, X, Y, RW, RH);
                        Fill_Coverage (P, CTM, Raster.Non_Zero, Box);
                     else
                        Rectangle_Path (P, 0.0, 0.0, Real (Img.Width), Real (Img.Height));
                        Fill_Coverage (P, M, Raster.Non_Zero, Box);
                     end if;
                     Composite (Box, Src);
                  end;
               end Picture;

               procedure Instance is
                  Ref : constant Node_Id := Referenced (N);
                  M   : constant Matrix := CTM * Translation (Horizontal (N, "x"), Vertical (N, "y"));
               begin
                  if Ref = No_Node or else Active (Positive (Ref)) or else Use_Depth >= Max_Use_Depth
                    or else XML.Is_Foreign (Doc, Ref)
                  then
                     return;
                  end if;
                  Use_Depth := Use_Depth + 1;
                  if Name (Ref) = "symbol" or else Name (Ref) = "svg" then
                     declare
                        RS : constant Styles.Style := Cascade (Ref, S);
                        Use_W : constant Styles.Length :=
                          Length_Of (N, "width", Length_Of (Ref, "width", (100.0, Styles.Percent)));
                        Use_H : constant Styles.Length :=
                          Length_Of (N, "height", Length_Of (Ref, "height", (100.0, Styles.Percent)));
                     begin
                        if RS.Display then
                           Active.Replace_Element (Positive (Ref), True);
                           Draw_Viewport (Ref, RS, M,
                                          (if Name (Ref) = "svg" then Horizontal (Ref, "x") else 0.0),
                                          (if Name (Ref) = "svg" then Vertical (Ref, "y") else 0.0),
                                          Styles.Resolve (Use_W, VP_W), Styles.Resolve (Use_H, VP_H));
                           Active.Replace_Element (Positive (Ref), False);
                        end if;
                     end;
                  else
                     Draw_Node (Ref, M, S);
                  end if;
                  Use_Depth := Use_Depth - 1;
               exception
                  when others =>
                     Use_Depth := Use_Depth - 1;
                     Active.Replace_Element (Positive (Ref), False);
                     raise;
               end Instance;
            begin
               if not S.Display then
                  return;
               end if;
               Active.Replace_Element (Positive (N), True);
               if Kind = "svg" then
                  Draw_Viewport (N, S, CTM, Horizontal (N, "x"), Vertical (N, "y"),
                                 Styles.Resolve (Length_Of (N, "width", (100.0, Styles.Percent)), VP_W),
                                 Styles.Resolve (Length_Of (N, "height", (100.0, Styles.Percent)), VP_H));
               elsif Kind = "use" then
                  Effects (N, S, CTM, Instance'Access);
               elsif Kind = "switch" then
                  Effects (N, S, CTM, First_Passing'Access);
               elsif Kind = "image" then
                  Effects (N, S, CTM, Picture'Access);
               elsif Kind = "text" then
                  Effects (N, S, CTM, Text_Content'Access);
               elsif Kind = "g" or else Kind = "a" then
                  --  A link: where what it draws is, in device pixels.
                  if Kind = "a" and then Styles.Trim (Get (N, "href")) /= "" then
                     declare
                        Box  : constant Rectangle := Content_Bounds (N, CTM, 0);
                        Href : constant String := Styles.Trim (Get (N, "href"));
                     begin
                        if Has_Area (Box) then
                           Links.Append (Link_Area'(Ada.Strings.Unbounded.To_Unbounded_String (Href),
                                                    Float (Box.X0), Float (Box.Y0), Float (Box.X1), Float (Box.Y1),
                                                    Ada.Strings.Unbounded.To_Unbounded_String (Link_Name (N))));
                        end if;
                     end;
                  end if;
                  Effects (N, S, CTM, Children'Access);
               else
                  Effects (N, S, CTM, Shape'Access);
               end if;
               Active.Replace_Element (Positive (N), False);
            exception
               when others =>
                  Active.Replace_Element (Positive (N), False);
                  raise;
            end;
         end;
      end Draw_Node;

      Root : constant Node_Id := XML.Root (Doc);
   begin
      Result := (others => <>);
      Links.Clear;
      Status := Malformed;
      if Root = No_Node or else not Is_SVG (Root, "svg") then
         return;
      end if;
      --  Ids (the first of a name wins) and style sheets.
      for I in 1 .. XML.Count (Doc) loop
         declare
            N : constant Node_Id := Node_Id (I);
         begin
            if Has (N, "id") and then not Ids.Contains (Get (N, "id")) then
               Ids.Insert (Get (N, "id"), N);
            end if;
            if Is_SVG (N, "style")
              and then (not Has (N, "type") or else Get (N, "type") = "text/css" or else Get (N, "type") = "")
            then
               CSS.Add (Sheet, XML.Text (Doc, N));
            end if;
         end;
      end loop;
      Decls.Set_Length (Ada.Containers.Count_Type (XML.Count (Doc)));
      Decls_Done := Flag_Vectors.To_Vector (False, Ada.Containers.Count_Type (XML.Count (Doc)));
      Tree.Set_Length (Ada.Containers.Count_Type (XML.Count (Doc)));
      Tree_Done := Flag_Vectors.To_Vector (False, Ada.Containers.Count_Type (XML.Count (Doc)));
      Active := Flag_Vectors.To_Vector (False, Ada.Containers.Count_Type (XML.Count (Doc)));

      Raster.Allocate (Canvas, 4 * Pixels);
      Raster.Allocate (Scratch, Pixels);
      Target := Canvas.Data;
      Clip := null;

      declare
         IW, IH : Real;
         VB     : constant View_Box := Parse_View_Box (Get (Root, "viewBox"));
         CTM    : Matrix;
      begin
         if not Intrinsic_Size (Doc, IW, IH) then
            IW := Real (W);
            IH := Real (H);
         end if;
         CTM := Scaling (Real (W) / IW, Real (H) / IH);
         if VB.Valid then
            CTM := CTM * Fit_Box (VB, 0.0, 0.0, IW, IH, Parse_Aspect (Get (Root, "preserveAspectRatio")));
            VP_W := VB.W;
            VP_H := VB.H;
         else
            VP_W := IW;
            VP_H := IH;
         end if;
         if not VB.Empty then
            declare
               S : constant Styles.Style := Cascade (Root, Default_Style);

               procedure Children is
                  C : Node_Id := XML.First_Child (Doc, Root);
               begin
                  while C /= No_Node loop
                     Draw_Node (C, CTM, S);
                     C := XML.Next_Sibling (Doc, C);
                  end loop;
               end Children;
            begin
               if S.Display then
                  Active.Replace_Element (Positive (Root), True);
                  Effects (Root, S, CTM, Children'Access);
               end if;
            end;
         end if;
      end;

      --  Out as straight alpha, through 8-bit premultiplied as cairo holds
      --  it, so edges round as librsvg's do.
      declare
         C : Raster.Float_Array renames Canvas.Data.all;

         procedure Copy (Data : in out Byte_Array) is
            use type Ada.Streams.Stream_Element_Offset;
            Base : constant Ada.Streams.Stream_Element_Offset := Data'First;
         begin
            for I in 0 .. Pixels - 1 loop
               declare
                  K : constant Natural := 4 * I;
                  O : constant Ada.Streams.Stream_Element_Offset := Base + Ada.Streams.Stream_Element_Offset (K);
                  A : constant Integer := Integer (Float'Min (1.0, Float'Max (0.0, C (K + 3))) * 255.0);
               begin
                  if A > 0 then
                     for Channel in 0 .. 2 loop
                        declare
                           V : constant Integer :=
                             Integer'Min (A, Integer (Float'Min (1.0, Float'Max (0.0, C (K + Channel))) * 255.0));
                        begin
                           Data (O + Ada.Streams.Stream_Element_Offset (Channel)) := Byte ((V * 255 + A / 2) / A);
                        end;
                     end loop;
                     Data (O + 3) := Byte (A);
                  end if;
               end;
            end loop;
         end Copy;
      begin
         Imagelib.Buffers.Fill (Result, W, H, Copy'Access);
      end;
      Status := Decoded;
   exception
      when Storage_Error =>
         Result := (others => <>);
         Status := Out_Of_Memory;
   end Draw;

end Imagelib.Codecs.SVG.Drawing;
