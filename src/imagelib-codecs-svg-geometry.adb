with Ada.Numerics.Long_Elementary_Functions;

package body Imagelib.Codecs.SVG.Geometry is

   use Ada.Numerics.Long_Elementary_Functions;

   Pi : constant := Ada.Numerics.Pi;

   function "*" (L, R : Matrix) return Matrix is
     (A => L.A * R.A + L.C * R.B,
      B => L.B * R.A + L.D * R.B,
      C => L.A * R.C + L.C * R.D,
      D => L.B * R.C + L.D * R.D,
      E => L.A * R.E + L.C * R.F + L.E,
      F => L.B * R.E + L.D * R.F + L.F);

   function Apply (M : Matrix; P : Point) return Point is
     ((M.A * P.X + M.C * P.Y + M.E, M.B * P.X + M.D * P.Y + M.F));

   procedure Invert (M : Matrix; Inverse : out Matrix; Ok : out Boolean) is
      Det : constant Real := M.A * M.D - M.B * M.C;
   begin
      if abs Det < 1.0E-12 or else Det'Valid = False then
         Inverse := Identity;
         Ok := False;
         return;
      end if;
      Inverse :=
        (A => M.D / Det,
         B => -M.B / Det,
         C => -M.C / Det,
         D => M.A / Det,
         E => (M.C * M.F - M.D * M.E) / Det,
         F => (M.B * M.E - M.A * M.F) / Det);
      Ok := True;
   end Invert;

   function Expansion (M : Matrix) return Real is
     (Real'Max (Sqrt (M.A * M.A + M.B * M.B), Sqrt (M.C * M.C + M.D * M.D)));

   procedure Include (R : in out Rectangle; P : Point) is
   begin
      R.X0 := Real'Min (R.X0, P.X);
      R.Y0 := Real'Min (R.Y0, P.Y);
      R.X1 := Real'Max (R.X1, P.X);
      R.Y1 := Real'Max (R.Y1, P.Y);
   end Include;

   procedure Move_To (P : in out Path; To : Point) is
   begin
      P.Append (Segment'(Move, To, To, To, False));
   end Move_To;

   procedure Line_To (P : in out Path; To : Point) is
   begin
      P.Append (Segment'(Line, To, To, To, False));
   end Line_To;

   procedure Curve_To (P : in out Path; C1, C2, To : Point) is
   begin
      P.Append (Segment'(Cubic, C1, C2, To, False));
   end Curve_To;

   procedure Close_Path (P : in out Path) is
   begin
      P.Append (Segment'(Close, (0.0, 0.0), (0.0, 0.0), (0.0, 0.0), False));
   end Close_Path;

   procedure Arc_To (P : in out Path; From : Point; RX, RY, Rotation : Real; Large, Sweep : Boolean; To : Point) is
      R_X  : Real := abs RX;
      R_Y  : Real := abs RY;
      Phi  : constant Real := Rotation * Pi / 180.0;
      Cos_Phi : constant Real := Cos (Phi);
      Sin_Phi : constant Real := Sin (Phi);
   begin
      if From = To then
         return;
      elsif R_X < 1.0E-12 or else R_Y < 1.0E-12 then
         Line_To (P, To);
         return;
      end if;
      declare
         DX2 : constant Real := (From.X - To.X) / 2.0;
         DY2 : constant Real := (From.Y - To.Y) / 2.0;
         X1p : constant Real := Cos_Phi * DX2 + Sin_Phi * DY2;
         Y1p : constant Real := -Sin_Phi * DX2 + Cos_Phi * DY2;
         Lambda : constant Real := (X1p * X1p) / (R_X * R_X) + (Y1p * Y1p) / (R_Y * R_Y);
      begin
         if Lambda > 1.0 then
            R_X := R_X * Sqrt (Lambda);
            R_Y := R_Y * Sqrt (Lambda);
         end if;
         declare
            Num  : constant Real := R_X * R_X * R_Y * R_Y - R_X * R_X * Y1p * Y1p - R_Y * R_Y * X1p * X1p;
            Den  : constant Real := R_X * R_X * Y1p * Y1p + R_Y * R_Y * X1p * X1p;
            Coef : Real := (if Den = 0.0 then 0.0 else Sqrt (Real'Max (0.0, Num / Den)));
         begin
            if Large = Sweep then
               Coef := -Coef;
            end if;
            declare
               CXp : constant Real := Coef * R_X * Y1p / R_Y;
               CYp : constant Real := -Coef * R_Y * X1p / R_X;
               CX  : constant Real := Cos_Phi * CXp - Sin_Phi * CYp + (From.X + To.X) / 2.0;
               CY  : constant Real := Sin_Phi * CXp + Cos_Phi * CYp + (From.Y + To.Y) / 2.0;
               UX  : constant Real := (X1p - CXp) / R_X;
               UY  : constant Real := (Y1p - CYp) / R_Y;
               VX  : constant Real := (-X1p - CXp) / R_X;
               VY  : constant Real := (-Y1p - CYp) / R_Y;
               Theta  : Real := Arctan (UY, UX);
               DTheta : Real := Arctan (UX * VY - UY * VX, UX * VX + UY * VY);
               N      : Positive;

               function Map (X, Y : Real) return Point is
                 ((CX + Cos_Phi * R_X * X - Sin_Phi * R_Y * Y, CY + Sin_Phi * R_X * X + Cos_Phi * R_Y * Y));
            begin
               if not Sweep and then DTheta > 0.0 then
                  DTheta := DTheta - 2.0 * Pi;
               elsif Sweep and then DTheta < 0.0 then
                  DTheta := DTheta + 2.0 * Pi;
               end if;
               N := Positive'Max (1, Integer (Real'Ceiling (abs DTheta / (Pi / 2.0) - 1.0E-9)));
               declare
                  Delta_Angle : constant Real := DTheta / Real (N);
                  T : constant Real := 4.0 / 3.0 * Tan (Delta_Angle / 4.0);
               begin
                  for I in 1 .. N loop
                     declare
                        A0 : constant Real := Theta;
                        A1 : constant Real := Theta + Delta_Angle;
                        C1 : constant Point := Map (Cos (A0) - T * Sin (A0), Sin (A0) + T * Cos (A0));
                        C2 : constant Point := Map (Cos (A1) + T * Sin (A1), Sin (A1) - T * Cos (A1));
                        E  : constant Point := (if I = N then To else Map (Cos (A1), Sin (A1)));
                     begin
                        Curve_To (P, C1, C2, E);
                        if I > 1 then
                           P.Reference (P.Last_Index).Arc_Part := True;
                        end if;
                     end;
                     Theta := Theta + Delta_Angle;
                  end loop;
               end;
            end;
         end;
      end;
   end Arc_To;

   function Is_Space (C : Character) return Boolean is
     (C = ' ' or else C = ASCII.HT or else C = ASCII.LF or else C = ASCII.CR or else C = ASCII.FF);

   procedure Skip_Space (Text : String; Pos : in out Natural) is
   begin
      while Pos <= Text'Last and then Is_Space (Text (Pos)) loop
         Pos := Pos + 1;
      end loop;
   end Skip_Space;

   procedure Skip_Separator (Text : String; Pos : in out Natural) is
   begin
      Skip_Space (Text, Pos);
      if Pos <= Text'Last and then Text (Pos) = ',' then
         Pos := Pos + 1;
         Skip_Space (Text, Pos);
      end if;
   end Skip_Separator;

   procedure Read_Number (Text : String; Pos : in out Natural; Value : out Real; Ok : out Boolean) is
      I        : Natural := Pos;
      Negative : Boolean := False;
      Mantissa : Real := 0.0;
      Scale    : Real := 1.0;
      Digits_Seen : Boolean := False;
      Exponent : Integer := 0;
   begin
      Value := 0.0;
      Ok := False;
      Skip_Space (Text, I);
      if I <= Text'Last and then Text (I) in '+' | '-' then
         Negative := Text (I) = '-';
         I := I + 1;
      end if;
      while I <= Text'Last and then Text (I) in '0' .. '9' loop
         Mantissa := Mantissa * 10.0 + Real (Character'Pos (Text (I)) - Character'Pos ('0'));
         Digits_Seen := True;
         I := I + 1;
      end loop;
      if I <= Text'Last and then Text (I) = '.' then
         I := I + 1;
         while I <= Text'Last and then Text (I) in '0' .. '9' loop
            Scale := Scale / 10.0;
            Mantissa := Mantissa + Scale * Real (Character'Pos (Text (I)) - Character'Pos ('0'));
            Digits_Seen := True;
            I := I + 1;
         end loop;
      end if;
      if not Digits_Seen then
         return;
      end if;
      --  An exponent only when digits follow, so "1em" keeps its unit.
      if I <= Text'Last and then Text (I) in 'e' | 'E' then
         declare
            J        : Natural := I + 1;
            Exp_Neg  : Boolean := False;
            Exp_Seen : Boolean := False;
            Exp      : Integer := 0;
         begin
            if J <= Text'Last and then Text (J) in '+' | '-' then
               Exp_Neg := Text (J) = '-';
               J := J + 1;
            end if;
            while J <= Text'Last and then Text (J) in '0' .. '9' loop
               if Exp < 10_000 then
                  Exp := Exp * 10 + (Character'Pos (Text (J)) - Character'Pos ('0'));
               end if;
               Exp_Seen := True;
               J := J + 1;
            end loop;
            if Exp_Seen then
               Exponent := (if Exp_Neg then -Exp else Exp);
               I := J;
            end if;
         end;
      end if;
      if Exponent > 300 then
         Exponent := 300;
      elsif Exponent < -300 then
         Exponent := -300;
      end if;
      Value := Mantissa * 10.0 ** Exponent;
      if Negative then
         Value := -Value;
      end if;
      Pos := I;
      Ok := True;
   end Read_Number;

   procedure Parse_Path (Data : String; Result : out Path; Budget : in out Natural) is
      Pos     : Natural := Data'First;
      Command : Character := ' ';
      Cur     : Point := (0.0, 0.0);
      Start   : Point := (0.0, 0.0);
      Last_C  : Point := (0.0, 0.0);
      Last_Q  : Point := (0.0, 0.0);
      Prev    : Character := ' ';
      Closed  : Boolean := False;
      Ok      : Boolean := True;

      procedure Number (V : out Real) is
      begin
         Skip_Separator (Data, Pos);
         Read_Number (Data, Pos, V, Ok);
      end Number;

      procedure Flag (V : out Boolean) is
      begin
         Skip_Separator (Data, Pos);
         if Pos <= Data'Last and then Data (Pos) in '0' | '1' then
            V := Data (Pos) = '1';
            Pos := Pos + 1;
         else
            V := False;
            Ok := False;
         end if;
      end Flag;

      --  A drawing command right after a close starts its subpath again
      --  where the last one started.
      procedure Reopen is
      begin
         if Closed then
            Move_To (Result, Start);
            Closed := False;
         end if;
      end Reopen;

      function Spend return Boolean is
      begin
         if Budget = 0 then
            return False;
         end if;
         Budget := Budget - 1;
         return True;
      end Spend;

      X, Y, X1, Y1, X2, Y2 : Real;
      Large, Sweep : Boolean;
   begin
      Result.Clear;
      loop
         Skip_Separator (Data, Pos);
         exit when Pos > Data'Last;
         if Data (Pos) in 'M' | 'm' | 'L' | 'l' | 'H' | 'h' | 'V' | 'v' | 'C' | 'c' | 'S' | 's' | 'Q' | 'q'
           | 'T' | 't' | 'A' | 'a' | 'Z' | 'z'
         then
            Command := Data (Pos);
            Pos := Pos + 1;
         elsif Command = ' ' or else Prev in 'Z' | 'z' then
            --  Numbers with no command, or after a close: an error.
            exit;
         end if;
         --  The first command must be a move.
         exit when Result.Is_Empty and then Command not in 'M' | 'm';
         exit when not Spend;
         declare
            Rel : constant Boolean := Command in 'a' .. 'z';
            Base : constant Point := (if Rel then Cur else (0.0, 0.0));
         begin
            case Command is
               when 'M' | 'm' =>
                  Number (X);
                  exit when not Ok;
                  Number (Y);
                  exit when not Ok;
                  Cur := (Base.X + X, Base.Y + Y);
                  Start := Cur;
                  Move_To (Result, Cur);
                  Closed := False;
                  --  Pairs after a move are lines.
                  Command := (if Rel then 'l' else 'L');
               when 'L' | 'l' =>
                  Number (X);
                  exit when not Ok;
                  Number (Y);
                  exit when not Ok;
                  Reopen;
                  Cur := (Base.X + X, Base.Y + Y);
                  Line_To (Result, Cur);
               when 'H' | 'h' =>
                  Number (X);
                  exit when not Ok;
                  Reopen;
                  Cur := ((if Rel then Cur.X + X else X), Cur.Y);
                  Line_To (Result, Cur);
               when 'V' | 'v' =>
                  Number (Y);
                  exit when not Ok;
                  Reopen;
                  Cur := (Cur.X, (if Rel then Cur.Y + Y else Y));
                  Line_To (Result, Cur);
               when 'C' | 'c' =>
                  Number (X1);
                  exit when not Ok;
                  Number (Y1);
                  exit when not Ok;
                  Number (X2);
                  exit when not Ok;
                  Number (Y2);
                  exit when not Ok;
                  Number (X);
                  exit when not Ok;
                  Number (Y);
                  exit when not Ok;
                  Reopen;
                  Last_C := (Base.X + X2, Base.Y + Y2);
                  Curve_To (Result, (Base.X + X1, Base.Y + Y1), Last_C, (Base.X + X, Base.Y + Y));
                  Cur := (Base.X + X, Base.Y + Y);
               when 'S' | 's' =>
                  Number (X2);
                  exit when not Ok;
                  Number (Y2);
                  exit when not Ok;
                  Number (X);
                  exit when not Ok;
                  Number (Y);
                  exit when not Ok;
                  Reopen;
                  declare
                     C1 : constant Point :=
                       (if Prev in 'C' | 'c' | 'S' | 's' then (2.0 * Cur.X - Last_C.X, 2.0 * Cur.Y - Last_C.Y)
                        else Cur);
                  begin
                     Last_C := (Base.X + X2, Base.Y + Y2);
                     Curve_To (Result, C1, Last_C, (Base.X + X, Base.Y + Y));
                     Cur := (Base.X + X, Base.Y + Y);
                  end;
               when 'Q' | 'q' | 'T' | 't' =>
                  if Command in 'Q' | 'q' then
                     Number (X1);
                     exit when not Ok;
                     Number (Y1);
                     exit when not Ok;
                  end if;
                  Number (X);
                  exit when not Ok;
                  Number (Y);
                  exit when not Ok;
                  Reopen;
                  declare
                     Q : constant Point :=
                       (if Command in 'Q' | 'q' then (Base.X + X1, Base.Y + Y1)
                        elsif Prev in 'Q' | 'q' | 'T' | 't' then (2.0 * Cur.X - Last_Q.X, 2.0 * Cur.Y - Last_Q.Y)
                        else Cur);
                     E : constant Point := (Base.X + X, Base.Y + Y);
                  begin
                     Curve_To (Result,
                               (Cur.X + 2.0 / 3.0 * (Q.X - Cur.X), Cur.Y + 2.0 / 3.0 * (Q.Y - Cur.Y)),
                               (E.X + 2.0 / 3.0 * (Q.X - E.X), E.Y + 2.0 / 3.0 * (Q.Y - E.Y)),
                               E);
                     Last_Q := Q;
                     Cur := E;
                  end;
               when 'A' | 'a' =>
                  Number (X1);
                  exit when not Ok;
                  Number (Y1);
                  exit when not Ok;
                  Number (X2);
                  exit when not Ok;
                  Flag (Large);
                  exit when not Ok;
                  Flag (Sweep);
                  exit when not Ok;
                  Number (X);
                  exit when not Ok;
                  Number (Y);
                  exit when not Ok;
                  Reopen;
                  Arc_To (Result, Cur, X1, Y1, X2, Large, Sweep, (Base.X + X, Base.Y + Y));
                  Cur := (Base.X + X, Base.Y + Y);
               when 'Z' | 'z' =>
                  if not Closed then
                     Close_Path (Result);
                  end if;
                  Closed := True;
                  Cur := Start;
               when others =>
                  exit;
            end case;
         end;
         Prev := Command;
      end loop;
   end Parse_Path;

   procedure Parse_Transform (Data : String; Result : out Matrix; Ok : out Boolean) is
      Pos : Natural := Data'First;
      Values : array (1 .. 6) of Real;
      Count  : Natural;
   begin
      Result := Identity;
      Ok := True;
      loop
         Skip_Separator (Data, Pos);
         exit when Pos > Data'Last;
         declare
            Start : constant Natural := Pos;
         begin
            while Pos <= Data'Last and then Data (Pos) in 'a' .. 'z' | 'A' .. 'Z' loop
               Pos := Pos + 1;
            end loop;
            declare
               Name : constant String := Data (Start .. Pos - 1);
               M    : Matrix;
               Got  : Boolean;
            begin
               Skip_Space (Data, Pos);
               if Pos > Data'Last or else Data (Pos) /= '(' then
                  raise Constraint_Error;
               end if;
               Pos := Pos + 1;
               Count := 0;
               loop
                  Skip_Separator (Data, Pos);
                  exit when Pos <= Data'Last and then Data (Pos) = ')';
                  exit when Count = 6;
                  Count := Count + 1;
                  Read_Number (Data, Pos, Values (Count), Got);
                  if not Got then
                     raise Constraint_Error;
                  end if;
               end loop;
               if Pos > Data'Last or else Data (Pos) /= ')' then
                  raise Constraint_Error;
               end if;
               Pos := Pos + 1;
               if Name = "matrix" and then Count = 6 then
                  M := (Values (1), Values (2), Values (3), Values (4), Values (5), Values (6));
               elsif Name = "translate" and then Count in 1 .. 2 then
                  M := Translation (Values (1), (if Count = 2 then Values (2) else 0.0));
               elsif Name = "scale" and then Count in 1 .. 2 then
                  M := Scaling (Values (1), (if Count = 2 then Values (2) else Values (1)));
               elsif Name = "rotate" and then Count in 1 | 3 then
                  declare
                     A : constant Real := Values (1) * Pi / 180.0;
                     R : constant Matrix := (Cos (A), Sin (A), -Sin (A), Cos (A), 0.0, 0.0);
                  begin
                     if Count = 3 then
                        M := Translation (Values (2), Values (3)) * R * Translation (-Values (2), -Values (3));
                     else
                        M := R;
                     end if;
                  end;
               elsif Name = "skewX" and then Count = 1 then
                  M := (1.0, 0.0, Tan (Values (1) * Pi / 180.0), 1.0, 0.0, 0.0);
               elsif Name = "skewY" and then Count = 1 then
                  M := (1.0, Tan (Values (1) * Pi / 180.0), 0.0, 1.0, 0.0, 0.0);
               else
                  raise Constraint_Error;
               end if;
               Result := Result * M;
            end;
         end;
      end loop;
   exception
      when Constraint_Error | Ada.Numerics.Argument_Error =>
         Result := Identity;
         Ok := False;
   end Parse_Transform;

   procedure Bounds_Of (Lines : Polylines; K : Positive; First, Last : out Natural) is
   begin
      First := Lines.Starts (K);
      Last := (if K < Natural (Lines.Starts.Length) then Lines.Starts (K + 1) - 1
               else Natural (Lines.Points.Length) - 1);
   end Bounds_Of;

   procedure Flatten (P : Path; M : Matrix; Tolerance : Real; Result : out Polylines) is
      Cur   : Point := (0.0, 0.0);
      Start : Point := (0.0, 0.0);
      Open  : Boolean := False;

      Tolerance_Squared : constant Real := Tolerance * Tolerance;

      --  How far a cubic's control points stray from its chord, squared:
      --  cairo's measure, which bounds the curve's own distance.
      function Error_Squared (A, B, C, D : Point) return Real is
         BX : Real := B.X - A.X;
         BY : Real := B.Y - A.Y;
         CX : Real := C.X - A.X;
         CY : Real := C.Y - A.Y;
      begin
         if A /= D then
            declare
               DX : constant Real := D.X - A.X;
               DY : constant Real := D.Y - A.Y;
               V  : constant Real := DX * DX + DY * DY;
               U  : Real := BX * DX + BY * DY;
            begin
               if U >= V then
                  BX := BX - DX;
                  BY := BY - DY;
               elsif U > 0.0 then
                  BX := BX - U / V * DX;
                  BY := BY - U / V * DY;
               end if;
               U := CX * DX + CY * DY;
               if U >= V then
                  CX := CX - DX;
                  CY := CY - DY;
               elsif U > 0.0 then
                  CX := CX - U / V * DX;
                  CY := CY - U / V * DY;
               end if;
            end;
         end if;
         return Real'Max (BX * BX + BY * BY, CX * CX + CY * CY);
      end Error_Squared;

      --  Halve a cubic until each half is flat enough, adding the ends of
      --  the halves (but A, already there).
      procedure Subdivide (A, B, C, D : Point; Depth : Natural) is
      begin
         if Depth >= 16 or else not (Error_Squared (A, B, C, D) >= Tolerance_Squared) then
            Result.Points.Append (D);
            return;
         end if;
         declare
            AB   : constant Point := ((A.X + B.X) / 2.0, (A.Y + B.Y) / 2.0);
            BC   : constant Point := ((B.X + C.X) / 2.0, (B.Y + C.Y) / 2.0);
            CD   : constant Point := ((C.X + D.X) / 2.0, (C.Y + D.Y) / 2.0);
            ABC  : constant Point := ((AB.X + BC.X) / 2.0, (AB.Y + BC.Y) / 2.0);
            BCD  : constant Point := ((BC.X + CD.X) / 2.0, (BC.Y + CD.Y) / 2.0);
            Mid  : constant Point := ((ABC.X + BCD.X) / 2.0, (ABC.Y + BCD.Y) / 2.0);
         begin
            Subdivide (A, AB, ABC, Mid, Depth + 1);
            Subdivide (Mid, BCD, CD, D, Depth + 1);
         end;
      end Subdivide;

      procedure Begin_Subpath (At_Point : Point) is
      begin
         Result.Starts.Append (Natural (Result.Points.Length));
         Result.Closed.Append (False);
         Result.Points.Append (At_Point);
         Open := True;
      end Begin_Subpath;
   begin
      Result := (others => <>);
      for S of P loop
         case S.Kind is
            when Move =>
               Cur := Apply (M, S.P3);
               Start := Cur;
               Begin_Subpath (Cur);
            when Line =>
               if not Open then
                  Begin_Subpath (Cur);
               end if;
               Cur := Apply (M, S.P3);
               Result.Points.Append (Cur);
            when Cubic =>
               if not Open then
                  Begin_Subpath (Cur);
               end if;
               declare
                  P0 : constant Point := Cur;
                  P1 : constant Point := Apply (M, S.P1);
                  P2 : constant Point := Apply (M, S.P2);
                  P3 : constant Point := Apply (M, S.P3);
               begin
                  Subdivide (P0, P1, P2, P3, 0);
                  Cur := P3;
               end;
            when Close =>
               if Open then
                  Result.Closed.Replace_Element (Result.Closed.Last_Index, True);
                  Open := False;
               end if;
               Cur := Start;
         end case;
      end loop;
   end Flatten;

   function Bounds (P : Path; M : Matrix) return Rectangle is
      Result : Rectangle := Empty_Rectangle;
      Cur    : Point := (0.0, 0.0);
      Start  : Point := (0.0, 0.0);

      --  Where one coordinate of a cubic turns: roots of its derivative.
      procedure Extremes (A0, A1, A2, A3 : Real; T1, T2 : out Real) is
         A : constant Real := -A0 + 3.0 * A1 - 3.0 * A2 + A3;
         B : constant Real := 2.0 * (A0 - 2.0 * A1 + A2);
         C : constant Real := A1 - A0;
      begin
         T1 := -1.0;
         T2 := -1.0;
         if abs A < 1.0E-12 then
            if abs B > 1.0E-12 then
               T1 := -C / B;
            end if;
         else
            declare
               Disc : constant Real := B * B - 4.0 * A * C;
            begin
               if Disc >= 0.0 then
                  T1 := (-B + Sqrt (Disc)) / (2.0 * A);
                  T2 := (-B - Sqrt (Disc)) / (2.0 * A);
               end if;
            end;
         end if;
      end Extremes;
   begin
      for S of P loop
         case S.Kind is
            when Move | Line =>
               Cur := Apply (M, S.P3);
               if S.Kind = Move then
                  Start := Cur;
               end if;
               Include (Result, Cur);
            when Cubic =>
               declare
                  P0 : constant Point := Cur;
                  P1 : constant Point := Apply (M, S.P1);
                  P2 : constant Point := Apply (M, S.P2);
                  P3 : constant Point := Apply (M, S.P3);
                  Ts : array (1 .. 4) of Real;
               begin
                  Extremes (P0.X, P1.X, P2.X, P3.X, Ts (1), Ts (2));
                  Extremes (P0.Y, P1.Y, P2.Y, P3.Y, Ts (3), Ts (4));
                  for T of Ts loop
                     if T > 0.0 and then T < 1.0 then
                        declare
                           U : constant Real := 1.0 - T;
                        begin
                           Include (Result,
                                    (U * U * U * P0.X + 3.0 * U * U * T * P1.X + 3.0 * U * T * T * P2.X
                                     + T * T * T * P3.X,
                                     U * U * U * P0.Y + 3.0 * U * U * T * P1.Y + 3.0 * U * T * T * P2.Y
                                     + T * T * T * P3.Y));
                        end;
                     end if;
                  end loop;
                  Include (Result, P3);
                  Cur := P3;
               end;
            when Close =>
               Cur := Start;
         end case;
      end loop;
      return Result;
   end Bounds;

   function Parse_View_Box (Text : String) return View_Box is
      Pos    : Natural := Text'First;
      Values : array (1 .. 4) of Real;
      Ok     : Boolean;
   begin
      if Text'Length = 0 then
         return (others => <>);
      end if;
      for I in Values'Range loop
         Skip_Separator (Text, Pos);
         Read_Number (Text, Pos, Values (I), Ok);
         if not Ok then
            return (others => <>);
         end if;
      end loop;
      if Values (3) = 0.0 or else Values (4) = 0.0 then
         return (Empty => True, others => <>);
      elsif Values (3) < 0.0 or else Values (4) < 0.0 then
         return (others => <>);
      end if;
      return (Values (1), Values (2), Values (3), Values (4), True, False);
   end Parse_View_Box;

   function Aspect_Of (T : String) return Aspect is
      Result : Aspect;
      Pos    : Natural := T'First;

      function Word return String is
         Start : Natural;
      begin
         while Pos <= T'Last and then T (Pos) = ' ' loop
            Pos := Pos + 1;
         end loop;
         Start := Pos;
         while Pos <= T'Last and then T (Pos) /= ' ' loop
            Pos := Pos + 1;
         end loop;
         return T (Start .. Pos - 1);
      end Word;

      function Axis (S : String) return Align is
        (if S = "Min" then Align_Min elsif S = "Max" then Align_Max else Align_Mid);
   begin
      declare
         First : constant String := Word;
         Align_Word : constant String := (if First = "defer" then Word else First);
         Mode : constant String := Word;
      begin
         if Align_Word = "none" then
            Result.None := True;
         elsif Align_Word'Length = 8 and then Align_Word (Align_Word'First) = 'x'
           and then Align_Word (Align_Word'First + 4) = 'Y'
         then
            Result.X := Axis (Align_Word (Align_Word'First + 1 .. Align_Word'First + 3));
            Result.Y := Axis (Align_Word (Align_Word'First + 5 .. Align_Word'First + 7));
         end if;
         Result.Slice := Mode = "slice";
      end;
      return Result;
   end Aspect_Of;

   function Parse_Aspect (Text : String) return Aspect is
      First  : Natural := Text'First;
      Last   : Natural := Text'Last;
   begin
      while First <= Last and then Is_Space (Text (First)) loop
         First := First + 1;
      end loop;
      while Last >= First and then Is_Space (Text (Last)) loop
         Last := Last - 1;
      end loop;
      return Aspect_Of (Text (First .. Last));
   end Parse_Aspect;

   function Fit_Box (VB : View_Box; X, Y, W, H : Real; A : Aspect) return Matrix is
      SX : Real := W / VB.W;
      SY : Real := H / VB.H;
   begin
      if not A.None then
         SX := (if A.Slice then Real'Max (SX, SY) else Real'Min (SX, SY));
         SY := SX;
      end if;
      declare
         TX : Real := X - VB.X * SX;
         TY : Real := Y - VB.Y * SY;
      begin
         if not A.None then
            case A.X is
               when Align_Min => null;
               when Align_Mid => TX := TX + (W - VB.W * SX) / 2.0;
               when Align_Max => TX := TX + (W - VB.W * SX);
            end case;
            case A.Y is
               when Align_Min => null;
               when Align_Mid => TY := TY + (H - VB.H * SY) / 2.0;
               when Align_Max => TY := TY + (H - VB.H * SY);
            end case;
         end if;
         return (SX, 0.0, 0.0, SY, TX, TY);
      end;
   end Fit_Box;

end Imagelib.Codecs.SVG.Geometry;
