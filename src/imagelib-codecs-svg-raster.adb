with Ada.Containers.Generic_Array_Sort;
with Ada.Unchecked_Deallocation;

package body Imagelib.Codecs.SVG.Raster is

   --  Sub-rows a pixel row's edge ends are placed on (cairo's GRID_Y).
   Grid : constant := 15.0;

   procedure Free is new Ada.Unchecked_Deallocation (Float_Array, Float_Array_Access);

   overriding procedure Finalize (B : in out Buffer) is
   begin
      Free (B.Data);
   end Finalize;

   procedure Allocate (B : in out Buffer; Length : Natural) is
   begin
      Free (B.Data);
      B.Data := new Float_Array'(0 .. Length - 1 => 0.0);
   end Allocate;

   procedure Add_Line (Edges : in out Edge_Vectors.Vector; From, To : Point) is
   begin
      if not (From.X'Valid and then From.Y'Valid and then To.X'Valid and then To.Y'Valid)
        or else From.Y = To.Y
      then
         return;
      end if;
      if From.Y < To.Y then
         Edges.Append (Edge'(From.X, From.Y, To.X, To.Y, 1));
      else
         Edges.Append (Edge'(To.X, To.Y, From.X, From.Y, -1));
      end if;
   end Add_Line;

   procedure Add_Polylines (Edges : in out Edge_Vectors.Vector; Lines : Polylines) is
      First, Last : Natural;
   begin
      for K in 1 .. Natural (Lines.Starts.Length) loop
         Bounds_Of (Lines, K, First, Last);
         for I in First .. Last - 1 loop
            Add_Line (Edges, Lines.Points (I), Lines.Points (I + 1));
         end loop;
         if Last > First then
            Add_Line (Edges, Lines.Points (Last), Lines.Points (First));
         end if;
      end loop;
   end Add_Polylines;

   type Edge_Array is array (Positive range <>) of Edge;
   type Edge_Array_Access is access Edge_Array;
   type Real_Array is array (Positive range <>) of Real;
   type Real_Array_Access is access Real_Array;
   type Index_Array is array (Positive range <>) of Positive;
   type Index_Array_Access is access Index_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Edge_Array, Edge_Array_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Real_Array, Real_Array_Access);
   procedure Free is new Ada.Unchecked_Deallocation (Index_Array, Index_Array_Access);

   function Earlier (L, R : Edge) return Boolean is (L.Y0 < R.Y0);

   procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Edge, Edge_Array, Earlier);

   procedure Rasterize
     (Edges    : Edge_Vectors.Vector;
      Rule     : Fill_Rule;
      Width    : Positive;
      Height   : Positive;
      Coverage : in out Float_Array;
      Box      : out Pixel_Box)
   is
      N      : Natural := Natural (Edges.Length);
      Sorted : Edge_Array_Access;
      Slope  : Real_Array_Access;
      X_Top  : Real_Array_Access;
      X_Bot  : Real_Array_Access;
      Active : Index_Array_Access;
      Spare  : Index_Array_Access;
      Events : Real_Array_Access;
      Acc    : Float_Array_Access;
      Count  : Natural := 0;
      Next   : Positive := 1;
      Y_Min  : Real := Real'Last;
      Y_Max  : Real := Real'First;
      W      : constant Real := Real (Width);
      Lo, Hi : Integer;
      Rectilinear : constant Boolean := (for all E of Edges => abs (E.X1 - E.X0) < 1.0E-9);

      --  Add D of coverage from X rightwards: the part of cell floor (X)
      --  right of X, and every cell after it.
      procedure Step (X : Real; D : Real) is
      begin
         if X <= 0.0 then
            Acc (0) := Acc (0) + Float (D);
            Lo := 0;
            Hi := Integer'Max (Hi, 0);
         elsif X < W then
            declare
               I : constant Natural := Natural (Real'Floor (X));
               F : constant Real := X - Real (I);
            begin
               Acc (I) := Acc (I) + Float (D * (1.0 - F));
               Acc (I + 1) := Acc (I + 1) + Float (D * F);
               Lo := Integer'Min (Lo, I);
               Hi := Integer'Max (Hi, I + 1);
            end;
         else
            Hi := Width;
         end if;
      end Step;

      --  Add the coverage right of an edge running from X0 to X1 down a
      --  strip of height D: exact, piece by piece through the cells it
      --  crosses, each piece as tall as its share of the edge's x extent.
      procedure Accumulate (X0, X1 : Real; D : Real) is
         L : constant Real := Real'Min (X0, X1);
         R : constant Real := Real'Max (X0, X1);
      begin
         if R - L < 1.0E-9 or else Real'Floor (L) = Real'Floor (R) or else R <= 0.0 or else L >= W then
            Step ((L + R) / 2.0, D);
            return;
         end if;
         declare
            Per_X : constant Real := D / (R - L);
            P     : Real := L;
         begin
            if P < 0.0 then
               Step (0.0, Per_X * (0.0 - P));
               P := 0.0;
            end if;
            while P < R and then P < W loop
               declare
                  Q : constant Real := Real'Min (R, Real'Floor (P) + 1.0);
               begin
                  Step ((P + Q) / 2.0, Per_X * (Q - P));
                  P := Q;
               end;
            end loop;
            if P < R then
               Hi := Width;
            end if;
         end;
      end Accumulate;

      --  Order the active edges by x at the middle of the strip (X_Top + X_Bot
      --  set), stably. By insertion, which is linear when they are in the order
      --  the last strip left them; but an edge joins at the end, and on a long
      --  row of glyphs each one joining would walk past all the edges right of
      --  it, so once insertion has moved more than a few times as many edges as
      --  there are, the rest is merged. A stable sort gives the same order
      --  however it gets there.
      procedure Sort_Active is
         function Key (K : Positive) return Real is (X_Top (K) + X_Bot (K));

         Allowed : constant Natural := 4 * Count + 64;
         Moves   : Natural := 0;

         --  Bottom-up merging, from Active into Spare and back.
         procedure Merge_All is
            From : Index_Array_Access := Active;
            Into : Index_Array_Access := Spare;
            Run  : Positive := 1;
         begin
            while Run < Count loop
               declare
                  Lo : Positive := 1;
               begin
                  while Lo <= Count loop
                     declare
                        Mid : constant Positive := Natural'Min (Lo + Run, Count + 1);
                        Hi  : constant Positive := Natural'Min (Lo + 2 * Run, Count + 1);
                        L   : Positive := Lo;
                        R   : Positive := Mid;
                     begin
                        for At_Index in Lo .. Hi - 1 loop
                           if R >= Hi or else (L < Mid and then Key (From (L)) <= Key (From (R))) then
                              Into (At_Index) := From (L);
                              L := L + 1;
                           else
                              Into (At_Index) := From (R);
                              R := R + 1;
                           end if;
                        end loop;
                        Lo := Hi;
                     end;
                  end loop;
               end;
               declare
                  Swap : constant Index_Array_Access := From;
               begin
                  From := Into;
                  Into := Swap;
               end;
               Run := 2 * Run;
            end loop;
            if From /= Active then
               Active (1 .. Count) := From (1 .. Count);
            end if;
         end Merge_All;
      begin
         for I in 2 .. Count loop
            declare
               K  : constant Positive := Active (I);
               XM : constant Real := Key (K);
               J  : Natural := I - 1;
            begin
               while J >= 1 and then Key (Active (J)) > XM loop
                  Active (J + 1) := Active (J);
                  J := J - 1;
                  Moves := Moves + 1;
               end loop;
               Active (J + 1) := K;
            end;
            if Moves > Allowed then
               Merge_All;
               return;
            end if;
         end loop;
      end Sort_Active;

      --  The strip A .. B of a pixel row, no edge starting or ending inside
      --  it: split where edges cross, then its spans by the fill rule, each
      --  bounded by two edges whose coverage is accumulated exactly.
      procedure Strip (A, B : Real; Depth : Natural) is
         D : constant Real := B - A;
      begin
         if D <= 0.0 or else Count = 0 then
            return;
         end if;
         for I in 1 .. Count loop
            declare
               E : Edge renames Sorted (Active (I));
            begin
               X_Top (Active (I)) := E.X0 + (A - E.Y0) * Slope (Active (I));
               X_Bot (Active (I)) := E.X0 + (B - E.Y0) * Slope (Active (I));
            end;
         end loop;
         --  By x at the middle of the strip.
         Sort_Active;
         --  Edges crossing inside the strip: split it at the first crossing.
         if Rectilinear and then Depth < 12 and then D > 1.0 / 1024.0 then
            declare
               Cross : Real := B;
            begin
               for I in 1 .. Count - 1 loop
                  declare
                     P : constant Positive := Active (I);
                     Q : constant Positive := Active (I + 1);
                     Top : constant Real := X_Top (Q) - X_Top (P);
                     Bot : constant Real := X_Bot (Q) - X_Bot (P);
                  begin
                     if (Top < -1.0E-6 and then Bot > 1.0E-6) or else (Top > 1.0E-6 and then Bot < -1.0E-6) then
                        Cross := Real'Min (Cross, A + D * Top / (Top - Bot));
                     end if;
                  end;
               end loop;
               if Cross > A + 1.0E-9 and then Cross < B - 1.0E-9 then
                  Strip (A, Cross, Depth + 1);
                  Strip (Cross, B, Depth + 1);
                  return;
               end if;
            end;
         end if;
         declare
            Winding : Integer := 0;
            Inside  : Boolean := False;
            Left    : Positive := 1;
         begin
            for I in 1 .. Count loop
               Winding := Winding + Sorted (Active (I)).Winding;
               declare
                  Now_In : constant Boolean :=
                    (if Rule = Non_Zero then Winding /= 0 else Winding mod 2 /= 0);
               begin
                  if Now_In and then not Inside then
                     Left := Active (I);
                  elsif Inside and then not Now_In then
                     Accumulate (X_Top (Left), X_Bot (Left), D);
                     Accumulate (X_Top (Active (I)), X_Bot (Active (I)), -D);
                  end if;
                  Inside := Now_In;
               end;
            end loop;
         end;
      end Strip;

      procedure Release is
      begin
         Free (Sorted);
         Free (Slope);
         Free (X_Top);
         Free (X_Bot);
         Free (Active);
         Free (Spare);
         Free (Events);
         Free (Acc);
      end Release;
   begin
      Box := Empty_Box;
      if N = 0 then
         return;
      end if;
      Sorted := new Edge_Array (1 .. N);
      --  A polygon of slanted edges has its edges' ends moved to the nearest
      --  fifteenth of a row, as cairo's scan converter places them, so a
      --  sliver it leaves out is left out here too; one of vertical edges
      --  alone (rectangles) cairo covers exactly, and so does this.
      declare
         Kept : Natural := 0;
      begin
         for I in 1 .. N loop
            declare
               E : Edge := Edges (I);
            begin
               if not Rectilinear then
                  E.Y0 := Real'Rounding (E.Y0 * Grid) / Grid;
                  E.Y1 := Real'Rounding (E.Y1 * Grid) / Grid;
               end if;
               if E.Y1 > E.Y0 then
                  Kept := Kept + 1;
                  Sorted (Kept) := E;
                  Y_Min := Real'Min (Y_Min, E.Y0);
                  Y_Max := Real'Max (Y_Max, E.Y1);
               end if;
            end;
         end loop;
         N := Kept;
      end;
      if N = 0 or else Y_Max <= 0.0 or else Y_Min >= Real (Height) then
         Free (Sorted);
         return;
      end if;
      Sort (Sorted (1 .. N));
      Slope := new Real_Array (1 .. N);
      for I in 1 .. N loop
         Slope (I) := (Sorted (I).X1 - Sorted (I).X0) / (Sorted (I).Y1 - Sorted (I).Y0);
      end loop;
      X_Top := new Real_Array (1 .. N);
      X_Bot := new Real_Array (1 .. N);
      Active := new Index_Array (1 .. N);
      Spare := new Index_Array (1 .. N);
      Events := new Real_Array (1 .. 2 * N + 32);
      Acc := new Float_Array'(0 .. Width + 1 => 0.0);
      declare
         First_Row : constant Natural := Natural (Real'Max (0.0, Real'Floor (Y_Min)));
         Last_Row  : constant Integer := Integer (Real'Min (Real (Height), Real'Ceiling (Y_Max))) - 1;
      begin
         --  Edges wholly above the canvas never join.
         while Next <= N and then Sorted (Next).Y1 <= Real (First_Row) and then Sorted (Next).Y0 <= Real (First_Row)
         loop
            Next := Next + 1;
         end loop;
         for Row in First_Row .. Last_Row loop
            declare
               Top    : constant Real := Real (Row);
               Bottom : constant Real := Real (Row + 1);
               Event_Count : Natural := 0;

               procedure Add_Event (Y : Real) is
               begin
                  if Y > Top and then Y < Bottom then
                     Event_Count := Event_Count + 1;
                     Events (Event_Count) := Y;
                  end if;
               end Add_Event;

               Y : Real := Top;
            begin
               Lo := Width + 1;
               Hi := -1;
               --  Where edges start or end inside the row; for a slanted
               --  polygon, every fifteenth of it (its ends are there too).
               if not Rectilinear then
                  for K in 1 .. Natural (Grid) - 1 loop
                     Add_Event (Top + Real (K) / Grid);
                  end loop;
               end if;
               for I in 1 .. Count loop
                  exit when not Rectilinear;
                  Add_Event (Sorted (Active (I)).Y1);
               end loop;
               declare
                  K : Positive := Next;
               begin
                  while Rectilinear and then K <= N and then Sorted (K).Y0 < Bottom loop
                     Add_Event (Sorted (K).Y0);
                     Add_Event (Sorted (K).Y1);
                     K := K + 1;
                  end loop;
               end;
               --  Sorted, with the row's bottom last.
               for I in 2 .. Event_Count loop
                  declare
                     V : constant Real := Events (I);
                     J : Natural := I - 1;
                  begin
                     while J >= 1 and then Events (J) > V loop
                        Events (J + 1) := Events (J);
                        J := J - 1;
                     end loop;
                     Events (J + 1) := V;
                  end;
               end loop;
               Event_Count := Event_Count + 1;
               Events (Event_Count) := Bottom;
               for E in 1 .. Event_Count loop
                  declare
                     B    : constant Real := Events (E);
                     Kept : Natural := 0;
                  begin
                     if B > Y then
                        --  The edges spanning Y .. B.
                        while Next <= N and then Sorted (Next).Y0 <= Y loop
                           if Sorted (Next).Y1 > Y then
                              Count := Count + 1;
                              Active (Count) := Next;
                           end if;
                           Next := Next + 1;
                        end loop;
                        for I in 1 .. Count loop
                           if Sorted (Active (I)).Y1 > Y then
                              Kept := Kept + 1;
                              Active (Kept) := Active (I);
                           end if;
                        end loop;
                        Count := Kept;
                        Strip (Y, B, 0);
                        Y := B;
                     end if;
                  end;
               end loop;
            end;
            if Hi >= 0 then
               declare
                  Sum  : Float := 0.0;
                  Base : constant Natural := Row * Width;
                  Last : constant Natural := Natural'Min (Hi, Width - 1);
               begin
                  for I in Lo .. Last loop
                     Sum := Sum + Acc (I);
                     Coverage (Base + I) := Float'Min (1.0, Float'Max (0.0, Sum));
                  end loop;
                  for I in Lo .. Hi loop
                     Acc (I) := 0.0;
                  end loop;
                  if Lo <= Last then
                     if Box.X0 > Box.X1 then
                        Box := (Lo, Row, Last, Row);
                     else
                        Box.X0 := Integer'Min (Box.X0, Lo);
                        Box.X1 := Integer'Max (Box.X1, Last);
                        Box.Y1 := Row;
                     end if;
                  end if;
               end;
            end if;
         end loop;
      end;
      Release;
   exception
      when others =>
         Release;
         raise;
   end Rasterize;

end Imagelib.Codecs.SVG.Raster;
