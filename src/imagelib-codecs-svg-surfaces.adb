with Ada.Numerics.Long_Elementary_Functions;
with Ada.Unchecked_Deallocation;

package body Imagelib.Codecs.SVG.Surfaces is

   use Ada.Numerics.Long_Elementary_Functions;
   use type Byte;

   procedure Free is new Ada.Unchecked_Deallocation (Shared, Shared_Access);

   overriding procedure Adjust (S : in out Surface) is
   begin
      if S.Data /= null then
         S.Data.Count := S.Data.Count + 1;
      end if;
   end Adjust;

   overriding procedure Finalize (S : in out Surface) is
      Data : Shared_Access := S.Data;
   begin
      S.Data := null;
      if Data /= null then
         Data.Count := Data.Count - 1;
         if Data.Count = 0 then
            Free (Data);
         end if;
      end if;
   end Finalize;

   function Outward (R : Real_Rect) return Pixel_Rect is
      function Floor (V : Real) return Integer is
        (Integer (Real'Max (-1.0E8, Real'Min (1.0E8, Real'Floor (V)))));
      function Ceiling (V : Real) return Integer is
        (Integer (Real'Max (-1.0E8, Real'Min (1.0E8, Real'Ceiling (V)))));
   begin
      return (Floor (R.X0), Floor (R.Y0), Ceiling (R.X1), Ceiling (R.Y1));
   end Outward;

   function Blank (Width, Height : Natural; Kind : Space) return Surface is
   begin
      return Result : Surface do
         Result.Width := Width;
         Result.Height := Height;
         Result.Kind := Kind;
         Result.Data := new Shared (4 * Width * Height - 1);
         Result.Data.Pixels := [others => 0];
      end return;
   end Blank;

   function Kind_Of (S : Surface) return Space is (S.Kind);

   function Retag (S : Surface; Kind : Space) return Surface is
   begin
      return Result : Surface := S do
         Result.Kind := Kind;
      end return;
   end Retag;

   --  The box within the surface.
   function Inside (S : Surface; Box : Pixel_Rect) return Pixel_Rect is
     ((Integer'Max (0, Box.X0), Integer'Max (0, Box.Y0), Integer'Min (S.Width, Box.X1),
       Integer'Min (S.Height, Box.Y1)));

   --  Rounded half up: a conversion of a value not below zero rounds half
   --  away from zero, the same, and far faster than Real'Floor.
   function To_Byte (V : Real) return Byte is
     (Byte (Natural (Real'Max (0.0, Real'Min (255.0, V)))));

   --  A value in 0 .. 1 to a byte, rounded.
   function Unit_Byte (V : Real) return Byte is (To_Byte (V * 255.0));

   function From_Layer (Layer : Raster.Float_Array; Width, Height : Natural) return Surface is
      Result : constant Surface := Blank (Width, Height, SRGB);
      P      : Byte_Plane renames Result.Data.Pixels;
   begin
      for I in 0 .. Width * Height - 1 loop
         declare
            K : constant Natural := 4 * I;
            A : constant Byte := Unit_Byte (Real (Layer (Layer'First + K + 3)));
         begin
            if A > 0 then
               for C in 0 .. 2 loop
                  P (K + C) := Byte'Min (A, Unit_Byte (Real (Layer (Layer'First + K + C))));
               end loop;
               P (K + 3) := A;
            end if;
         end;
      end loop;
      return Result;
   end From_Layer;

   procedure To_Layer (S : Surface; Layer : out Raster.Float_Array) is
   begin
      for I in 0 .. 4 * S.Width * S.Height - 1 loop
         Layer (Layer'First + I) := Float (S.Data.Pixels (I)) / 255.0;
      end loop;
   end To_Layer;

   ---------------------------------------------------------------------------
   --  Colour spaces
   ---------------------------------------------------------------------------

   type Byte_Map is array (Byte) of Byte;

   function Make_Map (Linearize : Boolean) return Byte_Map is
      Result : Byte_Map;
   begin
      for I in Byte loop
         declare
            V : constant Real := Real (I) / 255.0;
            M : Real;
         begin
            if Linearize then
               M := (if V <= 0.040_45 then V / 12.92 else ((V + 0.055) / 1.055) ** 2.4);
            else
               M := (if V <= 0.003_130_8 then V * 12.92 else 1.055 * V ** (1.0 / 2.4) - 0.055);
            end if;
            Result (I) := Unit_Byte (M);
         end;
      end loop;
      return Result;
   end Make_Map;

   Linearize_Map   : constant Byte_Map := Make_Map (True);
   Unlinearize_Map : constant Byte_Map := Make_Map (False);

   function Map_Colors (S : Surface; Box : Pixel_Rect; Map : Byte_Map; Kind : Space) return Surface is
      B      : constant Pixel_Rect := Inside (S, Box);
      Result : constant Surface := Blank (S.Width, S.Height, Kind);
      Src    : Byte_Plane renames S.Data.Pixels;
      Dst    : Byte_Plane renames Result.Data.Pixels;
      --  Each alpha's mapping of the 256 premultiplied values, made when
      --  first met.
      Table  : array (Byte, Byte) of Byte;
      Made   : array (Byte) of Boolean := [others => False];
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K : constant Natural := 4 * (Y * S.Width + X);
               A : constant Byte := Src (K + 3);
            begin
               if A > 0 then
                  if not Made (A) then
                     declare
                        Alpha : constant Real := Real (A) / 255.0;
                     begin
                        for V in Byte loop
                           Table (A, V) := To_Byte (Real (Map (To_Byte (Real (V) / Alpha))) * Alpha);
                        end loop;
                        Made (A) := True;
                     end;
                  end if;
                  for C in 0 .. 2 loop
                     Dst (K + C) := Table (A, Src (K + C));
                  end loop;
                  Dst (K + 3) := A;
               end if;
            end;
         end loop;
      end loop;
      return Result;
   end Map_Colors;

   function To_Linear (S : Surface; Box : Pixel_Rect) return Surface is
     (if S.Kind = SRGB then Map_Colors (S, Box, Linearize_Map, Linear_RGB) else S);

   function To_SRGB (S : Surface; Box : Pixel_Rect) return Surface is
     (if S.Kind = Linear_RGB then Map_Colors (S, Box, Unlinearize_Map, SRGB) else S);

   function Extract_Alpha (S : Surface; Box : Pixel_Rect) return Surface is
      B      : constant Pixel_Rect := Inside (S, Box);
      Result : constant Surface := Blank (S.Width, S.Height, Alpha_Only);
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K : constant Natural := 4 * (Y * S.Width + X);
            begin
               Result.Data.Pixels (K + 3) := S.Data.Pixels (K + 3);
            end;
         end loop;
      end loop;
      return Result;
   end Extract_Alpha;

   ---------------------------------------------------------------------------
   --  Blurs
   ---------------------------------------------------------------------------

   Maximum_Kernel : constant := 500;

   --  One box blur along rows (Vertical False) or columns, of Size pixels,
   --  the Target'th of them on the pixel, as librsvg's box_blur.
   function Box_Blur (S : Surface; Box : Pixel_Rect; Size, Target : Natural; Vertical : Boolean) return Surface is
      B      : constant Pixel_Rect := Inside (S, Box);
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      Src    : Byte_Plane renames S.Data.Pixels;
      Dst    : Byte_Plane renames Result.Data.Pixels;
      Shift  : constant Integer := Size - Target;
      Main_Min : constant Integer := (if Vertical then B.Y0 else B.X0);
      Main_Max : constant Integer := (if Vertical then B.Y1 else B.X1);
      Other_Min : constant Integer := (if Vertical then B.X0 else B.Y0);
      Other_Max : constant Integer := (if Vertical then B.X1 else B.Y1);

      function Index (I, J : Integer) return Natural is
        (if Vertical then 4 * (J * S.Width + I) else 4 * (I * S.Width + J));

      --  The mean, rounded half up.
      function Compute (Sum : Natural) return Byte is
        (Byte ((2 * Sum + Size) / (2 * Size) mod 256));
   begin
      if Is_Empty (B) then
         return Result;
      end if;
      for I in Other_Min .. Other_Max - 1 loop
         declare
            Sum : array (0 .. 3) of Natural := [others => 0];
            Start_Subtracting : constant Integer := Main_Min + Target + 1;
            Stop_Adding : constant Integer := Main_Max - Shift + 1;
         begin
            for J in Main_Min .. Integer'Min (Main_Max, Main_Min + Shift) - 1 loop
               for C in 0 .. 3 loop
                  Sum (C) := Sum (C) + Natural (Src (Index (I, J) + C));
               end loop;
            end loop;
            for C in 0 .. 3 loop
               Dst (Index (I, Main_Min) + C) := Compute (Sum (C));
            end loop;
            for J in Main_Min + 1 .. Main_Max - 1 loop
               if J >= Start_Subtracting then
                  for C in 0 .. 3 loop
                     Sum (C) := Sum (C) - Natural (Src (Index (I, J - Target - 1) + C));
                  end loop;
               end if;
               if J < Stop_Adding then
                  for C in 0 .. 3 loop
                     Sum (C) := Sum (C) + Natural (Src (Index (I, J + Shift - 1) + C));
                  end loop;
               end if;
               for C in 0 .. 3 loop
                  Dst (Index (I, J) + C) := Compute (Sum (C));
               end loop;
            end loop;
         end;
      end loop;
      return Result;
   end Box_Blur;

   function Three_Box_Blurs (S : Surface; Box : Pixel_Rect; Std : Real; Vertical : Boolean) return Surface is
      D : constant Natural :=
        Natural (Real'Min (Real (Maximum_Kernel), Real'Floor (Std * 3.0 * Sqrt (2.0 * Ada.Numerics.Pi) / 4.0 + 0.5)));
   begin
      if D = 0 then
         return S;
      elsif D mod 2 = 1 then
         return Box_Blur (Box_Blur (Box_Blur (S, Box, D, D / 2, Vertical), Box, D, D / 2, Vertical), Box, D, D / 2,
                          Vertical);
      end if;
      return Box_Blur (Box_Blur (Box_Blur (S, Box, D, D / 2, Vertical), Box, D, D / 2 - 1, Vertical), Box, D + 1,
                       (D + 1) / 2, Vertical);
   end Three_Box_Blurs;

   type Real_Array is array (Natural range <>) of Real;

   --  librsvg's kernel: each tap the mean of the Gaussian over its pixel.
   function Gaussian_Kernel (Std : Real) return Real_Array is
      Maximal : constant Real := Real (Maximum_Kernel / 2) / 3.0;
      Radius  : constant Natural :=
        Natural'Min (Natural (Real'Floor (Real'Min (Std, Maximal) * 3.0 + 0.5)), (Maximum_Kernel - 1) / 2);
      Diameter : constant Positive := 2 * Radius + 1;
      Kernel  : Real_Array (0 .. Diameter - 1) := [others => 0.0];

      function Gauss (X : Real) return Real is (Exp (-(X * X) / (2.0 * Std * Std)));
   begin
      for I in 0 .. Diameter / 2 - 1 loop
         declare
            Base : constant Real := Real (Diameter / 2 + 1 - I) - 0.5;
            Sum  : Real := 0.0;
         begin
            for J in 1 .. 50 loop
               Sum := Sum + Gauss (Base + 0.02 * Real (J));
            end loop;
            Kernel (I) := Sum / 50.0;
         end;
      end loop;
      for I in 0 .. Diameter / 2 - 1 loop
         Kernel (Diameter / 2 + 1 + I) := Kernel (Diameter / 2 - 1 - I);
      end loop;
      declare
         Sum : Real := 0.0;
      begin
         for J in 0 .. 50 loop
            Sum := Sum + Gauss (-0.5 + 0.02 * Real (J));
         end loop;
         Kernel (Diameter / 2) := Sum / 51.0;
      end;
      declare
         Total : Real := 0.0;
      begin
         for V of Kernel loop
            Total := Total + V;
         end loop;
         for V of Kernel loop
            V := V / Total;
         end loop;
      end;
      return Kernel;
   end Gaussian_Kernel;

   --  A pixel's channel read as an edge mode says, outside the box.
   function Read
     (S : Surface; B : Pixel_Rect; X, Y : Integer; C : Natural; Edges : Edge_Mode) return Real
   is
      PX : Integer := X;
      PY : Integer := Y;
   begin
      if X < B.X0 or else X >= B.X1 or else Y < B.Y0 or else Y >= B.Y1 then
         case Edges is
            when Edge_None =>
               return 0.0;
            when Edge_Duplicate =>
               PX := Integer'Max (B.X0, Integer'Min (B.X1 - 1, X));
               PY := Integer'Max (B.Y0, Integer'Min (B.Y1 - 1, Y));
            when Edge_Wrap =>
               PX := B.X0 + (X - B.X0) mod (B.X1 - B.X0);
               PY := B.Y0 + (Y - B.Y0) mod (B.Y1 - B.Y0);
         end case;
      end if;
      return Real (S.Data.Pixels (4 * (PY * S.Width + PX) + C));
   end Read;

   function Convolve_Line
     (S : Surface; Box : Pixel_Rect; Kernel : Real_Array; Vertical : Boolean; Edges : Edge_Mode) return Surface
   is
      B      : constant Pixel_Rect := Inside (S, Box);
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      Half   : constant Integer := Kernel'Length / 2;
      First  : constant Natural := (if S.Kind = Alpha_Only then 3 else 0);
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            for C in First .. 3 loop
               declare
                  Sum : Real := 0.0;
               begin
                  for K in Kernel'Range loop
                     if Vertical then
                        Sum := Sum + Read (S, B, X, Y - Half + K, C, Edges) * Kernel (K);
                     else
                        Sum := Sum + Read (S, B, X - Half + K, Y, C, Edges) * Kernel (K);
                     end if;
                  end loop;
                  Result.Data.Pixels (4 * (Y * S.Width + X) + C) := To_Byte (Sum);
               end;
            end loop;
         end loop;
      end loop;
      return Result;
   end Convolve_Line;

   function Gaussian_Blur (S : Surface; Box : Pixel_Rect; Std_X, Std_Y : Real; Edges : Edge_Mode) return Surface is
      Across : Surface;
   begin
      if Std_X >= 2.0 then
         Across := Three_Box_Blurs (S, Box, Std_X, False);
      elsif Std_X > 0.0 then
         Across := Convolve_Line (S, Box, Gaussian_Kernel (Std_X), False, Edges);
      else
         Across := S;
      end if;
      if Std_Y >= 2.0 then
         return Three_Box_Blurs (Across, Box, Std_Y, True);
      elsif Std_Y > 0.0 then
         return Convolve_Line (Across, Box, Gaussian_Kernel (Std_Y), True, Edges);
      end if;
      return Across;
   end Gaussian_Blur;

   ---------------------------------------------------------------------------
   --  Moves, floods, cuts
   ---------------------------------------------------------------------------

   --  How much of pixel X, Y a rectangle covers.
   function Coverage (R : Real_Rect; X, Y : Integer) return Real is
      W : constant Real := Real'Min (Real (X + 1), R.X1) - Real'Max (Real (X), R.X0);
      H : constant Real := Real'Min (Real (Y + 1), R.Y1) - Real'Max (Real (Y), R.Y0);
   begin
      return (if W <= 0.0 or else H <= 0.0 then 0.0 else W * H);
   end Coverage;

   function Offset (S : Surface; Region : Real_Rect; DX, DY : Real) return Surface is
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      Clip   : constant Real_Rect :=
        (Real'Max (Region.X0, Region.X0 + DX), Real'Max (Region.Y0, Region.Y0 + DY),
         Real'Min (Region.X1, Region.X1 + DX), Real'Min (Region.Y1, Region.Y1 + DY));
      B      : constant Pixel_Rect := Inside (S, Outward (Clip));
      Whole  : constant Boolean := DX = Real'Floor (DX) and then DY = Real'Floor (DY);
      IX     : constant Integer := (if Whole then Integer (Real'Max (-1.0E8, Real'Min (1.0E8, DX))) else 0);
      IY     : constant Integer := (if Whole then Integer (Real'Max (-1.0E8, Real'Min (1.0E8, DY))) else 0);

      function Pixel (X, Y : Integer; C : Natural) return Real is
        (if X < 0 or else Y < 0 or else X >= S.Width or else Y >= S.Height then 0.0
         else Real (S.Data.Pixels (4 * (Y * S.Width + X) + C)));
   begin
      if Clip.X1 <= Clip.X0 or else Clip.Y1 <= Clip.Y0 then
         return Result;
      end if;
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               Cover : constant Real := Coverage (Clip, X, Y);
               SX    : constant Integer := X - IX;
               SY    : constant Integer := Y - IY;
            begin
               if Whole and then Cover >= 1.0 then
                  if SX >= 0 and then SY >= 0 and then SX < S.Width and then SY < S.Height then
                     Result.Data.Pixels (4 * (Y * S.Width + X) .. 4 * (Y * S.Width + X) + 3) :=
                       S.Data.Pixels (4 * (SY * S.Width + SX) .. 4 * (SY * S.Width + SX) + 3);
                  end if;
               elsif Cover > 0.0 then
                  for C in 0 .. 3 loop
                     declare
                        V : Real;
                     begin
                        if Whole then
                           V := Pixel (SX, SY, C);
                        else
                           declare
                              U  : constant Real := Real (X) - DX;
                              W  : constant Real := Real (Y) - DY;
                              X0 : constant Integer := Integer (Real'Floor (U));
                              Y0 : constant Integer := Integer (Real'Floor (W));
                              FX : constant Real := U - Real (X0);
                              FY : constant Real := W - Real (Y0);
                           begin
                              V := (Pixel (X0, Y0, C) * (1.0 - FX) + Pixel (X0 + 1, Y0, C) * FX) * (1.0 - FY)
                                + (Pixel (X0, Y0 + 1, C) * (1.0 - FX) + Pixel (X0 + 1, Y0 + 1, C) * FX) * FY;
                           end;
                        end if;
                        Result.Data.Pixels (4 * (Y * S.Width + X) + C) := To_Byte (V * Cover);
                     end;
                  end loop;
               end if;
            end;
         end loop;
      end loop;
      return Result;
   end Offset;

   function Flood (Width, Height : Natural; Box : Pixel_Rect; R, G, B, A : Real) return Surface is
      Result : constant Surface := Blank (Width, Height, SRGB);
      Inner  : constant Pixel_Rect := Inside (Result, Box);
      --  As cairo paints a solid colour: premultiplied to sixteen bits,
      --  rounded, and the low byte dropped.
      function Short (V : Real) return Byte is
        (Byte (Natural (Real'Floor (Real'Max (0.0, Real'Min (1.0, V)) * 65_535.0 + 0.5)) / 256));
      Values : constant array (0 .. 3) of Byte := [Short (R * A), Short (G * A), Short (B * A), Short (A)];
   begin
      if A <= 0.0 then
         return Result;
      end if;
      for Y in Inner.Y0 .. Inner.Y1 - 1 loop
         for X in Inner.X0 .. Inner.X1 - 1 loop
            for C in 0 .. 3 loop
               Result.Data.Pixels (4 * (Y * Width + X) + C) := Values (C);
            end loop;
         end loop;
      end loop;
      return Result;
   end Flood;

   function Cut (S : Surface; Region : Real_Rect) return Surface is
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      B      : constant Pixel_Rect := Inside (S, Outward (Region));
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               Cover : constant Real := Coverage (Region, X, Y);
               K     : constant Natural := 4 * (Y * S.Width + X);
            begin
               for C in 0 .. 3 loop
                  Result.Data.Pixels (K + C) := To_Byte (Real (S.Data.Pixels (K + C)) * Cover);
               end loop;
            end;
         end loop;
      end loop;
      return Result;
   end Cut;

   ---------------------------------------------------------------------------
   --  Compositing
   ---------------------------------------------------------------------------

   function Combine (L, R : Space) return Space is
     (if L = Alpha_Only then R elsif R = Alpha_Only then L else L);

   type RGB is array (0 .. 2) of Real;

   function Lum (C : RGB) return Real is (0.3 * C (0) + 0.59 * C (1) + 0.11 * C (2));

   function Sat (C : RGB) return Real is
     (Real'Max (C (0), Real'Max (C (1), C (2))) - Real'Min (C (0), Real'Min (C (1), C (2))));

   --  pixman's clip_color and set_lum, on premultiplied colour.
   function Set_Lum (C0 : RGB; Alpha, L : Real) return RGB is
      C  : RGB := C0;
      D  : constant Real := L - Lum (C0);
   begin
      for I in C'Range loop
         C (I) := C (I) + D;
      end loop;
      declare
         Y : constant Real := Lum (C);
         N : constant Real := Real'Min (C (0), Real'Min (C (1), C (2)));
         X : constant Real := Real'Max (C (0), Real'Max (C (1), C (2)));
      begin
         if N < 0.0 then
            for I in C'Range loop
               C (I) := (if Y - N < 1.0E-12 then 0.0 else Y + (C (I) - Y) * Y / (Y - N));
            end loop;
         end if;
         if X > Alpha then
            for I in C'Range loop
               C (I) := (if X - Y < 1.0E-12 then Alpha else Y + (C (I) - Y) * (Alpha - Y) / (X - Y));
            end loop;
         end if;
      end;
      return C;
   end Set_Lum;

   function Set_Sat (C0 : RGB; S : Real) return RGB is
      C   : RGB := [others => 0.0];
      Max : Natural := 0;
      Min : Natural := 0;
      Mid : Natural;
   begin
      for I in 1 .. 2 loop
         if C0 (I) > C0 (Max) then
            Max := I;
         end if;
         if C0 (I) < C0 (Min) then
            Min := I;
         end if;
      end loop;
      if Max = Min then
         return C;
      end if;
      Mid := 3 - Max - Min;
      C (Mid) := (C0 (Mid) - C0 (Min)) * S / (C0 (Max) - C0 (Min));
      C (Max) := S;
      C (Min) := 0.0;
      return C;
   end Set_Sat;

   --  One premultiplied channel of a separable blend mode, B (s, d).
   function Blend (Op : Operator; SA, S, DA, D : Real) return Real is
   begin
      case Op is
         when Op_Multiply =>
            return S * D;
         when Op_Screen =>
            return S * DA + D * SA - S * D;
         when Op_Overlay =>
            return (if 2.0 * D < DA then 2.0 * S * D else SA * DA - 2.0 * (DA - D) * (SA - S));
         when Op_Darken =>
            return Real'Min (S * DA, D * SA);
         when Op_Lighten =>
            return Real'Max (S * DA, D * SA);
         when Op_Color_Dodge =>
            if D <= 0.0 then
               return 0.0;
            elsif D * SA >= SA * DA - S * DA then
               return SA * DA;
            elsif SA - S <= 0.0 then
               return SA * DA;
            end if;
            return SA * SA * D / (SA - S);
         when Op_Color_Burn =>
            if D >= DA then
               return SA * DA;
            elsif SA * (DA - D) >= S * DA then
               return 0.0;
            elsif S <= 0.0 then
               return 0.0;
            end if;
            return SA * (DA - SA * (DA - D) / S);
         when Op_Hard_Light =>
            return (if 2.0 * S < SA then 2.0 * S * D else SA * DA - 2.0 * (DA - D) * (SA - S));
         when Op_Soft_Light =>
            if DA <= 0.0 then
               return D * SA;
            elsif 2.0 * S < SA then
               return D * SA - D * (DA - D) * (SA - 2.0 * S) / DA;
            elsif 4.0 * D <= DA then
               return D * SA + (2.0 * S - SA) * D * ((16.0 * D / DA - 12.0) * D / DA + 3.0);
            end if;
            return D * SA + (Sqrt (D * DA) - D) * (2.0 * S - SA);
         when Op_Difference =>
            return abs (S * DA - D * SA);
         when Op_Exclusion =>
            return S * DA + D * SA - 2.0 * D * S;
         when others =>
            return 0.0;
      end case;
   end Blend;

   function Compose (Source, Dest : Surface; Box : Pixel_Rect; Op : Operator) return Surface is
      Result : constant Surface := Blank (Dest.Width, Dest.Height, Combine (Source.Kind, Dest.Kind));
      B      : constant Pixel_Rect := Inside (Dest, Box);
      Src    : Byte_Plane renames Source.Data.Pixels;
      Dst    : Byte_Plane renames Dest.Data.Pixels;
      Out_P  : Byte_Plane renames Result.Data.Pixels;
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K  : constant Natural := 4 * (Y * Dest.Width + X);
               SA : constant Real := Real (Src (K + 3)) / 255.0;
               DA : constant Real := Real (Dst (K + 3)) / 255.0;
               S  : RGB;
               D  : RGB;
               O  : RGB;
               OA : Real;
            begin
               for C in 0 .. 2 loop
                  S (C) := Real (Src (K + C)) / 255.0;
                  D (C) := Real (Dst (K + C)) / 255.0;
               end loop;
               case Op is
                  when Op_Over =>
                     OA := SA + DA * (1.0 - SA);
                     for C in 0 .. 2 loop
                        O (C) := S (C) + D (C) * (1.0 - SA);
                     end loop;
                  when Op_In =>
                     OA := SA * DA;
                     for C in 0 .. 2 loop
                        O (C) := S (C) * DA;
                     end loop;
                  when Op_Out =>
                     OA := SA * (1.0 - DA);
                     for C in 0 .. 2 loop
                        O (C) := S (C) * (1.0 - DA);
                     end loop;
                  when Op_Atop =>
                     OA := DA;
                     for C in 0 .. 2 loop
                        O (C) := S (C) * DA + D (C) * (1.0 - SA);
                     end loop;
                  when Op_Xor =>
                     OA := SA * (1.0 - DA) + DA * (1.0 - SA);
                     for C in 0 .. 2 loop
                        O (C) := S (C) * (1.0 - DA) + D (C) * (1.0 - SA);
                     end loop;
                  when Op_Hue | Op_Saturation | Op_Color | Op_Luminosity =>
                     OA := SA + DA - SA * DA;
                     declare
                        Mixed : RGB;
                        SD    : RGB;
                        DS    : RGB;
                     begin
                        for C in 0 .. 2 loop
                           SD (C) := S (C) * DA;
                           DS (C) := D (C) * SA;
                        end loop;
                        case Op is
                           when Op_Hue =>
                              Mixed := Set_Lum (Set_Sat (SD, Sat (D) * SA), SA * DA, Lum (D) * SA);
                           when Op_Saturation =>
                              Mixed := Set_Lum (Set_Sat (DS, Sat (S) * DA), SA * DA, Lum (D) * SA);
                           when Op_Color =>
                              Mixed := Set_Lum (SD, SA * DA, Lum (D) * SA);
                           when others =>
                              Mixed := Set_Lum (DS, SA * DA, Lum (S) * DA);
                        end case;
                        for C in 0 .. 2 loop
                           O (C) := (1.0 - SA) * D (C) + (1.0 - DA) * S (C) + Mixed (C);
                        end loop;
                     end;
                  when others =>
                     OA := SA + DA - SA * DA;
                     for C in 0 .. 2 loop
                        O (C) := (1.0 - SA) * D (C) + (1.0 - DA) * S (C) + Blend (Op, SA, S (C), DA, D (C));
                     end loop;
               end case;
               OA := Real'Max (0.0, Real'Min (1.0, OA));
               for C in 0 .. 2 loop
                  Out_P (K + C) := Unit_Byte (Real'Min (OA, O (C)));
               end loop;
               Out_P (K + 3) := Unit_Byte (OA);
            end;
         end loop;
      end loop;
      return Result;
   end Compose;

   function Arithmetic (In1, In2 : Surface; Box : Pixel_Rect; K1, K2, K3, K4 : Real) return Surface is
      Result : constant Surface := Blank (In1.Width, In1.Height, Combine (In1.Kind, In2.Kind));
      B      : constant Pixel_Rect := Inside (In1, Box);
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K  : constant Natural := 4 * (Y * In1.Width + X);
               A1 : constant Real := Real (In1.Data.Pixels (K + 3)) / 255.0;
               A2 : constant Real := Real (In2.Data.Pixels (K + 3)) / 255.0;
               OA : constant Real := Real'Max (0.0, Real'Min (1.0, K1 * A1 * A2 + K2 * A1 + K3 * A2 + K4));
            begin
               if OA > 0.0 then
                  for C in 0 .. 2 loop
                     declare
                        I1 : constant Real := Real (In1.Data.Pixels (K + C)) / 255.0;
                        I2 : constant Real := Real (In2.Data.Pixels (K + C)) / 255.0;
                        O  : constant Real := K1 * I1 * I2 + K2 * I1 + K3 * I2 + K4;
                     begin
                        Result.Data.Pixels (K + C) := Unit_Byte (Real'Max (0.0, Real'Min (OA, O)));
                     end;
                  end loop;
                  Result.Data.Pixels (K + 3) := Unit_Byte (OA);
               end if;
            end;
         end loop;
      end loop;
      return Result;
   end Arithmetic;

   ---------------------------------------------------------------------------
   --  Per-pixel colour work
   ---------------------------------------------------------------------------

   function Apply_Matrix (S : Surface; Box : Pixel_Rect; M : Color_Matrix) return Surface is
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      B      : constant Pixel_Rect := Inside (S, Box);
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K  : constant Natural := 4 * (Y * S.Width + X);
               A  : constant Real := Real (S.Data.Pixels (K + 3)) / 255.0;
               V  : array (0 .. 4) of Real := [0.0, 0.0, 0.0, 0.0, 1.0];
               O  : array (0 .. 3) of Real;
            begin
               if A > 0.0 then
                  for C in 0 .. 2 loop
                     V (C) := Real (S.Data.Pixels (K + C)) / 255.0 / A;
                  end loop;
                  V (3) := A;
               end if;
               for Row in 0 .. 3 loop
                  O (Row) := 0.0;
                  for Col in 0 .. 4 loop
                     O (Row) := O (Row) + M (Row, Col) * V (Col);
                  end loop;
               end loop;
               declare
                  New_A : constant Real := Real'Max (0.0, Real'Min (1.0, O (3)));
               begin
                  for C in 0 .. 2 loop
                     Result.Data.Pixels (K + C) := Unit_Byte (Real'Max (0.0, Real'Min (1.0, O (C))) * New_A);
                  end loop;
                  Result.Data.Pixels (K + 3) := Unit_Byte (New_A);
               end;
            end;
         end loop;
      end loop;
      return Result;
   end Apply_Matrix;

   function Evaluate (F : Transfer; V : Real) return Real is
   begin
      case F.Kind is
         when Transfer_Identity =>
            return V;
         when Transfer_Table =>
            declare
               N : constant Natural := F.Count - 1;
               K : constant Natural := Natural'Min (N, Natural (Real'Max (0.0, Real'Floor (V * Real (N)))));
            begin
               if K = N then
                  return F.Table (K + 1);
               end if;
               return F.Table (K + 1) + (V - Real (K) / Real (N)) * Real (N) * (F.Table (K + 2) - F.Table (K + 1));
            end;
         when Transfer_Discrete =>
            declare
               N : constant Positive := F.Count;
               K : constant Natural := Natural'Min (N - 1, Natural (Real'Max (0.0, Real'Floor (V * Real (N)))));
            begin
               return F.Table (K + 1);
            end;
         when Transfer_Linear =>
            return F.Slope * V + F.Intercept;
         when Transfer_Gamma =>
            return F.Amplitude * (if V <= 0.0 then 0.0 else V ** F.Exponent) + F.Offset;
      end case;
   end Evaluate;

   function Component_Transfer (S : Surface; Box : Pixel_Rect; Functions : Transfer_Array) return Surface is
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      B      : constant Pixel_Rect := Inside (S, Box);
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K     : constant Natural := 4 * (Y * S.Width + X);
               A     : constant Real := Real (S.Data.Pixels (K + 3)) / 255.0;
               New_A : constant Real := Real'Max (0.0, Real'Min (1.0, Evaluate (Functions (3), A)));
            begin
               for C in 0 .. 2 loop
                  declare
                     Value : constant Real := (if A = 0.0 then 0.0 else Real (S.Data.Pixels (K + C)) / 255.0 / A);
                  begin
                     Result.Data.Pixels (K + C) :=
                       Unit_Byte (Real'Max (0.0, Real'Min (1.0, Evaluate (Functions (C), Value))) * New_A);
                  end;
               end loop;
               Result.Data.Pixels (K + 3) := Unit_Byte (New_A);
            end;
         end loop;
      end loop;
      return Result;
   end Component_Transfer;

   function Morphology (S : Surface; Box : Pixel_Rect; Dilate : Boolean; RX, RY : Real) return Surface is
      B      : constant Pixel_Rect := Inside (S, Box);
      Across : constant Surface := Blank (S.Width, S.Height, S.Kind);
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      HX     : constant Natural := Natural (Real'Ceiling (Real'Min (10.0, abs RX)));
      HY     : constant Natural := Natural (Real'Ceiling (Real'Min (10.0, abs RY)));

      function Pick (L, R : Byte) return Byte is (if Dilate then Byte'Max (L, R) else Byte'Min (L, R));

      function At_Point (P : Surface; X, Y : Integer; C : Natural) return Byte is
        (if X < B.X0 or else X >= B.X1 or else Y < B.Y0 or else Y >= B.Y1 then 0
         else P.Data.Pixels (4 * (Y * S.Width + X) + C));
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            for C in 0 .. 3 loop
               declare
                  V : Byte := (if Dilate then 0 else 255);
               begin
                  for I in X - HX .. X + HX loop
                     V := Pick (V, At_Point (S, I, Y, C));
                  end loop;
                  Across.Data.Pixels (4 * (Y * S.Width + X) + C) := V;
               end;
            end loop;
         end loop;
      end loop;
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            for C in 0 .. 3 loop
               declare
                  V : Byte := (if Dilate then 0 else 255);
               begin
                  for J in Y - HY .. Y + HY loop
                     V := Pick (V, At_Point (Across, X, J, C));
                  end loop;
                  Result.Data.Pixels (4 * (Y * S.Width + X) + C) := V;
               end;
            end loop;
         end loop;
      end loop;
      return Result;
   end Morphology;

   function Convolve
     (S                  : Surface;
      Box                : Pixel_Rect;
      Order_X, Order_Y   : Positive;
      Kernel             : Kernel_Array;
      Divisor, Bias      : Real;
      Target_X, Target_Y : Natural;
      Edges              : Edge_Mode;
      Preserve_Alpha     : Boolean) return Surface
   is
      B      : constant Pixel_Rect := Inside (S, Box);
      Input  : Surface := S;
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
   begin
      if Preserve_Alpha then
         --  Unpremultiplied, as librsvg's Pixel.unpremultiply rounds it.
         Input := Blank (S.Width, S.Height, S.Kind);
         for Y in B.Y0 .. B.Y1 - 1 loop
            for X in B.X0 .. B.X1 - 1 loop
               declare
                  K : constant Natural := 4 * (Y * S.Width + X);
                  A : constant Byte := S.Data.Pixels (K + 3);
               begin
                  if A > 0 then
                     for C in 0 .. 2 loop
                        Input.Data.Pixels (K + C) :=
                          To_Byte (Real (Float (S.Data.Pixels (K + C)) / (Float (A) / 255.0)));
                     end loop;
                     Input.Data.Pixels (K + 3) := A;
                  end if;
               end;
            end loop;
         end loop;
      end if;
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               Sum : array (0 .. 3) of Real := [others => 0.0];
               K   : constant Natural := 4 * (Y * S.Width + X);
               A   : Real;
            begin
               for KY in 0 .. Order_Y - 1 loop
                  for KX in 0 .. Order_X - 1 loop
                     declare
                        --  The kernel turned half round: its last cell on the
                        --  first pixel.
                        Weight : constant Real := Kernel ((Order_Y - 1 - KY) * Order_X + (Order_X - 1 - KX) + 1);
                        PX     : constant Integer := X - Target_X + KX;
                        PY     : constant Integer := Y - Target_Y + KY;
                     begin
                        for C in 0 .. (if Preserve_Alpha then 2 else 3) loop
                           Sum (C) := Sum (C) + Read (Input, B, PX, PY, C, Edges) / 255.0 * Weight;
                        end loop;
                     end;
                  end loop;
               end loop;
               A := (if Preserve_Alpha then Real (S.Data.Pixels (K + 3)) / 255.0 else Sum (3) / Divisor + Bias);
               declare
                  Clamped : constant Real := Real'Max (0.0, Real'Min (1.0, A));
               begin
                  for C in 0 .. 2 loop
                     declare
                        V : constant Real := Sum (C) / Divisor + Bias * A;
                     begin
                        Result.Data.Pixels (K + C) :=
                          Unit_Byte (if Preserve_Alpha then Real'Max (0.0, Real'Min (1.0, V)) * Clamped
                                     else Real'Max (0.0, Real'Min (Clamped, V)));
                     end;
                  end loop;
                  Result.Data.Pixels (K + 3) := Unit_Byte (Clamped);
               end;
            end;
         end loop;
      end loop;
      return Result;
   end Convolve;

   function Tile (S : Surface; Tile_Box, Box : Pixel_Rect) return Surface is
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      B      : constant Pixel_Rect := Inside (S, Box);
      TW     : constant Integer := Tile_Box.X1 - Tile_Box.X0;
      TH     : constant Integer := Tile_Box.Y1 - Tile_Box.Y0;
   begin
      if TW <= 0 or else TH <= 0 then
         return S;
      end if;
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               SX : constant Integer := Tile_Box.X0 + (X - Tile_Box.X0) mod TW;
               SY : constant Integer := Tile_Box.Y0 + (Y - Tile_Box.Y0) mod TH;
            begin
               if SX in 0 .. S.Width - 1 and then SY in 0 .. S.Height - 1 then
                  for C in 0 .. 3 loop
                     Result.Data.Pixels (4 * (Y * S.Width + X) + C) := S.Data.Pixels (4 * (SY * S.Width + SX) + C);
                  end loop;
               end if;
            end;
         end loop;
      end loop;
      return Result;
   end Tile;

end Imagelib.Codecs.SVG.Surfaces;
