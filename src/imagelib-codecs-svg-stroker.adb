with Ada.Numerics.Long_Elementary_Functions;

package body Imagelib.Codecs.SVG.Stroker is

   use Ada.Numerics.Long_Elementary_Functions;

   Pi : constant := Ada.Numerics.Pi;

   --  The most dashes one stroke may cut into: a hostile pattern of tiny
   --  dashes on a long path stops here.
   Max_Pieces : constant := 200_000;

   function "+" (L, R : Point) return Point is ((L.X + R.X, L.Y + R.Y));
   function "-" (L, R : Point) return Point is ((L.X - R.X, L.Y - R.Y));
   function "*" (S : Real; P : Point) return Point is ((S * P.X, S * P.Y));
   function Length (P : Point) return Real is (Sqrt (P.X * P.X + P.Y * P.Y));

   procedure Stroke
     (Lines     : Polylines;
      Style     : Stroke_Style;
      M         : Matrix;
      Tolerance : Real;
      Edges     : in out Raster.Edge_Vectors.Vector)
   is
      HW     : constant Real := Style.Width / 2.0;
      --  Points closer than a 256th of a device pixel (Tolerance is a
      --  tenth) are one point, as in cairo's fixed-point coordinates: the
      --  direction of a sliver of a segment is noise, and its join a spike.
      Same   : constant Real := Tolerance / 25.6;
      Poly   : Point_Vectors.Vector;
      Pieces : Natural := 0;

      --  The angle a round join or cap steps by, keeping its chords within
      --  Tolerance of the arc.
      Arc_Step : constant Real :=
        (if Tolerance >= HW then Pi / 2.0
         else Real'Max (2.0 * Arccos (1.0 - Tolerance / HW), Pi / 1000.0));

      --  Add Poly's polygon, wound positively, and empty Poly.
      procedure Emit is
         Area : Real := 0.0;
         N    : constant Natural := Natural (Poly.Length);
      begin
         if N >= 3 then
            for I in 0 .. N - 1 loop
               declare
                  A : constant Point := Poly (I);
                  B : constant Point := Poly ((I + 1) mod N);
               begin
                  Area := Area + (A.X * B.Y - B.X * A.Y);
               end;
            end loop;
            if Area > 0.0 then
               for I in 0 .. N - 1 loop
                  Raster.Add_Line (Edges, Apply (M, Poly (I)), Apply (M, Poly ((I + 1) mod N)));
               end loop;
            elsif Area < 0.0 then
               for I in 0 .. N - 1 loop
                  Raster.Add_Line (Edges, Apply (M, Poly ((I + 1) mod N)), Apply (M, Poly (I)));
               end loop;
            end if;
         end if;
         Poly.Clear;
      end Emit;

      --  Arc points around C of radius HW, from angle A0 sweeping by Sweep,
      --  ends included.
      procedure Arc (C : Point; A0, Sweep : Real) is
         N : constant Positive := Positive'Max (1, Integer'Min (1000, Integer (Real'Ceiling (abs Sweep / Arc_Step))));
      begin
         for I in 0 .. N loop
            declare
               A : constant Real := A0 + Sweep * Real (I) / Real (N);
            begin
               Poly.Append (Point'(C.X + HW * Cos (A), C.Y + HW * Sin (A)));
            end;
         end loop;
      end Arc;

      function Normal (D : Point) return Point is ((-HW * D.Y, HW * D.X));

      procedure Dot (C : Point) is
      begin
         case Style.Cap is
            when Butt_Cap =>
               null;
            when Round_Cap =>
               Arc (C, 0.0, 2.0 * Pi);
               Emit;
            when Square_Cap =>
               Poly.Append (Point'(C.X - HW, C.Y - HW));
               Poly.Append (Point'(C.X + HW, C.Y - HW));
               Poly.Append (Point'(C.X + HW, C.Y + HW));
               Poly.Append (Point'(C.X - HW, C.Y + HW));
               Emit;
         end case;
      end Dot;

      --  A cap at P, the stroke leaving it along D (a unit vector).
      procedure Cap (P : Point; D : Point) is
         N : constant Point := Normal (D);
      begin
         case Style.Cap is
            when Butt_Cap =>
               null;
            when Round_Cap =>
               Arc (P, Arctan (N.Y, N.X), -Pi);
               Emit;
            when Square_Cap =>
               Poly.Append (P + N);
               Poly.Append (P + N + HW * D);
               Poly.Append (P - N + HW * D);
               Poly.Append (P - N);
               Emit;
         end case;
      end Cap;

      --  The join at P between a segment along D0 and the next along D1.
      procedure Join (P : Point; D0, D1 : Point) is
         Cross : constant Real := D0.X * D1.Y - D0.Y * D1.X;
         Dot_P : constant Real := D0.X * D1.X + D0.Y * D1.Y;
         O0, O1 : Point;
      begin
         if abs Cross < 1.0E-12 then
            if Dot_P > 0.0 then
               return;
            end if;
            --  A turn right back: only a round join adds anything.
            if Style.Join = Round_Join then
               Arc (P, 0.0, 2.0 * Pi);
               Emit;
            end if;
            return;
         end if;
         if Cross > 0.0 then
            O0 := (-1.0) * Normal (D0);
            O1 := (-1.0) * Normal (D1);
         else
            O0 := Normal (D0);
            O1 := Normal (D1);
         end if;
         case Style.Join is
            when Bevel_Join =>
               Poly.Append (P);
               Poly.Append (P + O0);
               Poly.Append (P + O1);
               Emit;
            when Miter_Join =>
               Poly.Append (P);
               Poly.Append (P + O0);
               if 1.0 + Dot_P > 0.0 and then 2.0 / (1.0 + Dot_P) <= Style.Miter_Limit * Style.Miter_Limit then
                  Poly.Append (P + (1.0 / (1.0 + Dot_P)) * (O0 + O1));
               end if;
               Poly.Append (P + O1);
               Emit;
            when Round_Join =>
               Poly.Append (P);
               declare
                  A0    : constant Real := Arctan (O0.Y, O0.X);
                  Sweep : constant Real := Arctan (O0.X * O1.Y - O0.Y * O1.X, O0.X * O1.X + O0.Y * O1.Y);
               begin
                  Arc (P, A0, Sweep);
               end;
               Emit;
         end case;
      end Join;

      function Direction (A, B : Point) return Point is
         L : constant Real := Length (B - A);
      begin
         return ((B.X - A.X) / L, (B.Y - A.Y) / L);
      end Direction;

      --  Stroke a polyline whose consecutive points differ.
      procedure Stroke_Points (Pts : Point_Vectors.Vector; Closed : Boolean; Had_Segment : Boolean) is
         N : constant Natural := Natural (Pts.Length);
      begin
         if N = 0 then
            return;
         elsif N = 1 then
            if Had_Segment then
               Dot (Pts (0));
            end if;
            return;
         end if;
         declare
            Segments : constant Natural := (if Closed then N else N - 1);
         begin
            for I in 0 .. Segments - 1 loop
               declare
                  A : constant Point := Pts (I);
                  B : constant Point := Pts ((I + 1) mod N);
                  D : constant Point := Direction (A, B);
                  Nm : constant Point := Normal (D);
               begin
                  Poly.Append (A + Nm);
                  Poly.Append (B + Nm);
                  Poly.Append (B - Nm);
                  Poly.Append (A - Nm);
                  Emit;
               end;
            end loop;
            for I in (if Closed then 0 else 1) .. (if Closed then N - 1 else N - 2) loop
               declare
                  Prev : constant Point := Pts ((I + N - 1) mod N);
                  P    : constant Point := Pts (I);
                  Next : constant Point := Pts ((I + 1) mod N);
               begin
                  Join (P, Direction (Prev, P), Direction (P, Next));
               end;
            end loop;
            if not Closed then
               Cap (Pts (0), Direction (Pts (1), Pts (0)));
               Cap (Pts (N - 1), Direction (Pts (N - 2), Pts (N - 1)));
            end if;
         end;
      end Stroke_Points;

      --  Add P to a polyline unless it repeats the last point.
      procedure Add_Point (Pts : in out Point_Vectors.Vector; P : Point) is
      begin
         if Pts.Is_Empty or else Length (P - Pts.Last_Element) > Same then
            Pts.Append (P);
         end if;
      end Add_Point;

      procedure Dash (Pts : Point_Vectors.Vector; Closed : Boolean) is
         Total : Real := 0.0;
         Index : Positive := 1;
         Remaining : Real;
         On    : Boolean := True;
         Piece : Point_Vectors.Vector;
         Had   : Boolean := False;
         N     : constant Natural := Natural (Pts.Length);
         Offset : Real;

         procedure Advance is
         begin
            Index := (if Index = Style.Dash_Count then 1 else Index + 1);
            Remaining := Style.Dashes (Index);
            On := not On;
         end Advance;

         procedure Finish_Piece is
         begin
            if Pieces < Max_Pieces then
               Pieces := Pieces + 1;
               Stroke_Points (Piece, False, Had);
            end if;
            Piece.Clear;
            Had := False;
         end Finish_Piece;
      begin
         for D of Style.Dashes loop
            Total := Total + D;
         end loop;
         Offset := Style.Dash_Offset - Real'Floor (Style.Dash_Offset / Total) * Total;
         Remaining := Style.Dashes (1);
         while Offset > Remaining loop
            Offset := Offset - Remaining;
            Advance;
         end loop;
         Remaining := Remaining - Offset;
         if N < 2 then
            return;
         end if;
         if On then
            Piece.Append (Pts (0));
         end if;
         for I in 0 .. (if Closed then N - 1 else N - 2) loop
            exit when Pieces >= Max_Pieces;
            declare
               A   : constant Point := Pts (I);
               B   : constant Point := Pts ((I + 1) mod N);
               L   : constant Real := Length (B - A);
               Pos : Real := 0.0;
            begin
               while L - Pos > Remaining and then Pieces < Max_Pieces loop
                  Pos := Pos + Remaining;
                  declare
                     Q : constant Point := A + (Pos / L) * (B - A);
                  begin
                     if On then
                        Add_Point (Piece, Q);
                        Had := True;
                        Finish_Piece;
                     else
                        Piece.Append (Q);
                     end if;
                  end;
                  Advance;
               end loop;
               Remaining := Remaining - (L - Pos);
               if On then
                  Add_Point (Piece, B);
                  Had := True;
               end if;
            end;
         end loop;
         if On and then Had then
            Finish_Piece;
         end if;
      end Dash;

      Dashing : Boolean := Style.Dash_Count > 0;
      First, Last : Natural;
   begin
      if Style.Width <= 0.0 or else not Style.Width'Valid then
         return;
      end if;
      if Dashing then
         declare
            Total : Real := 0.0;
         begin
            for D of Style.Dashes loop
               if D < 0.0 then
                  Dashing := False;
               end if;
               Total := Total + D;
            end loop;
            if Total <= 0.0 then
               Dashing := False;
            end if;
         end;
      end if;
      for K in 1 .. Natural (Lines.Starts.Length) loop
         Bounds_Of (Lines, K, First, Last);
         declare
            Pts    : Point_Vectors.Vector;
            Closed : Boolean := Lines.Closed (K);
         begin
            for I in First .. Last loop
               Add_Point (Pts, Lines.Points (I));
            end loop;
            if Closed and then Natural (Pts.Length) > 1
              and then Length (Pts.Last_Element - Pts.First_Element) <= Same
            then
               Pts.Delete_Last;
            end if;
            if Natural (Pts.Length) < 2 then
               Closed := False;
            end if;
            if Dashing then
               if Natural (Pts.Length) >= 2 then
                  Dash (Pts, Closed);
               end if;
            else
               Stroke_Points (Pts, Closed, Last > First);
            end if;
         end;
      end loop;
   end Stroke;

end Imagelib.Codecs.SVG.Stroker;
