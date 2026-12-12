with Ada.Numerics.Long_Elementary_Functions;
with Ada.Numerics;
with Ada.Unchecked_Deallocation;
with Interfaces;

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

   ---------------------------------------------------------------------------
   --  feTurbulence
   ---------------------------------------------------------------------------

   function Turbulence
     (Width, Height : Natural; Kind : Space; Box : Pixel_Rect; Inverse : Matrix; P : Turbulence_Parameters)
      return Surface
   is
      use Interfaces;

      Result : constant Surface := Blank (Width, Height, Kind);
      B      : constant Pixel_Rect := Inside (Result, Box);

      Rand_M   : constant := 2_147_483_647;
      Rand_A   : constant := 16_807;
      Rand_Q   : constant := 127_773;
      Rand_R   : constant := 2_836;
      B_Size   : constant := 256;
      Perlin_N : constant := 4_096;

      --  Beyond this a coordinate is a whole number: its noise is nought.
      Whole : constant Real := 2.0 ** 53;

      type Lattice_Array is array (0 .. 2 * B_Size + 1) of Natural;
      type Gradient_Array is array (0 .. 3, 0 .. 2 * B_Size + 1, 0 .. 1) of Real;
      type Flag_Array is array (0 .. 3, 0 .. 2 * B_Size + 1) of Boolean;

      Lattice    : Lattice_Array := [others => 0];
      Gradient   : Gradient_Array := [others => [others => [others => 0.0]]];
      --  A gradient of length nought, which librsvg divides by: its noise
      --  is not a number, a channel of nought.
      Degenerate : Flag_Array := [others => [others => False]];
      Any_Degenerate : array (0 .. 3) of Boolean := [others => False];

      function Random (Seed : Long_Long_Integer) return Long_Long_Integer is
         R : Long_Long_Integer := Rand_A * (Seed rem Rand_Q) - Rand_R * (Seed / Rand_Q);
      begin
         if R <= 0 then
            R := R + Rand_M;
         end if;
         return R;
      end Random;

      procedure Initialise is
         Seed : Long_Long_Integer := Long_Long_Integer (P.Seed);
      begin
         if Seed <= 0 then
            Seed := -(Seed rem (Rand_M - 1)) + 1;
         end if;
         if Seed > Rand_M - 1 then
            Seed := Rand_M - 1;
         end if;
         for K in 0 .. 3 loop
            for I in 0 .. B_Size - 1 loop
               Lattice (I) := I;
               for J in 0 .. 1 loop
                  Seed := Random (Seed);
                  Gradient (K, I, J) := Real ((Seed rem (2 * B_Size)) - B_Size) / Real (B_Size);
               end loop;
               declare
                  L : constant Real := Sqrt (Gradient (K, I, 0) ** 2 + Gradient (K, I, 1) ** 2);
               begin
                  if L = 0.0 then
                     Degenerate (K, I) := True;
                     Any_Degenerate (K) := True;
                  else
                     Gradient (K, I, 0) := Gradient (K, I, 0) / L;
                     Gradient (K, I, 1) := Gradient (K, I, 1) / L;
                  end if;
               end;
            end loop;
         end loop;
         for I in reverse 1 .. B_Size - 1 loop
            declare
               K : constant Natural := Lattice (I);
               J : Natural;
            begin
               Seed := Random (Seed);
               J := Natural (Seed rem B_Size);
               Lattice (I) := Lattice (J);
               Lattice (J) := K;
            end;
         end loop;
         for I in 0 .. B_Size + 1 loop
            Lattice (B_Size + I) := Lattice (I);
            for K in 0 .. 3 loop
               Gradient (K, B_Size + I, 0) := Gradient (K, I, 0);
               Gradient (K, B_Size + I, 1) := Gradient (K, I, 1);
               Degenerate (K, B_Size + I) := Degenerate (K, I);
            end loop;
         end loop;
      end Initialise;

      type Stitch_Info is record
         Width, Height, Wrap_X, Wrap_Y : Unsigned_64 := 0;
      end record;

      --  A coordinate as Rust's "as usize" has it: saturating, truncated.
      function To_Size (T : Real) return Unsigned_64 is
         High : Real;
      begin
         if T <= 0.0 then
            return 0;
         elsif T < 2.0 ** 30 then
            return Unsigned_64 (Integer (Real'Truncation (T)));
         elsif T >= 2.0 ** 64 then
            return Unsigned_64'Last;
         end if;
         High := Real'Floor (T / 2.0 ** 32);
         return Unsigned_64 (High) * 2 ** 32 + Unsigned_64 (Real'Truncation (T - High * 2.0 ** 32));
      end To_Size;

      function S_Curve (T : Real) return Real is (T * T * (3.0 - 2.0 * T));
      function Lerp (T, A, B : Real) return Real is (A + T * (B - A));

      function Noise2
        (Channel : Natural; VX, VY : Real; Stitching : Boolean; SI : Stitch_Info; Bad : in out Boolean) return Real
      is
         TX  : constant Real := VX + Real (Perlin_N);
         TY  : constant Real := VY + Real (Perlin_N);
         --  Small coordinates in whole numbers, others as Rust's sizes.
         Fast : constant Boolean := not Stitching and then TX > 0.0 and then TX < 2.0 ** 30 and then TY > 0.0
           and then TY < 2.0 ** 30;
         IX  : constant Integer := (if Fast then Integer (Real'Truncation (TX)) else 0);
         IY  : constant Integer := (if Fast then Integer (Real'Truncation (TY)) else 0);
         BX0 : Unsigned_64 := (if Fast then Unsigned_64 (IX) else To_Size (TX));
         BX1 : Unsigned_64 := BX0 + 1;
         BY0 : Unsigned_64 := (if Fast then Unsigned_64 (IY) else To_Size (TY));
         BY1 : Unsigned_64 := BY0 + 1;
         RX0 : constant Real := (if Fast then TX - Real (IX) else TX - Real'Truncation (TX));
         RX1 : constant Real := RX0 - 1.0;
         RY0 : constant Real := (if Fast then TY - Real (IY) else TY - Real'Truncation (TY));
         RY1 : constant Real := RY0 - 1.0;
      begin
         if Stitching then
            if BX0 >= SI.Wrap_X then
               BX0 := BX0 - SI.Width;
            end if;
            if BX1 >= SI.Wrap_X then
               BX1 := BX1 - SI.Width;
            end if;
            if BY0 >= SI.Wrap_Y then
               BY0 := BY0 - SI.Height;
            end if;
            if BY1 >= SI.Wrap_Y then
               BY1 := BY1 - SI.Height;
            end if;
         end if;
         declare
            I   : constant Natural := Lattice (Natural (BX0 and 255));
            J   : constant Natural := Lattice (Natural (BX1 and 255));
            B00 : constant Natural := Lattice (I + Natural (BY0 and 255));
            B10 : constant Natural := Lattice (J + Natural (BY0 and 255));
            B01 : constant Natural := Lattice (I + Natural (BY1 and 255));
            B11 : constant Natural := Lattice (J + Natural (BY1 and 255));
            SX  : constant Real := S_Curve (RX0);
            SY  : constant Real := S_Curve (RY0);
            U, V, A, BB : Real;
         begin
            if Any_Degenerate (Channel)
              and then (Degenerate (Channel, B00) or else Degenerate (Channel, B10)
                        or else Degenerate (Channel, B01) or else Degenerate (Channel, B11))
            then
               Bad := True;
               return 0.0;
            end if;
            U := RX0 * Gradient (Channel, B00, 0) + RY0 * Gradient (Channel, B00, 1);
            V := RX1 * Gradient (Channel, B10, 0) + RY0 * Gradient (Channel, B10, 1);
            A := Lerp (SX, U, V);
            U := RX0 * Gradient (Channel, B01, 0) + RY1 * Gradient (Channel, B01, 1);
            V := RX1 * Gradient (Channel, B11, 0) + RY1 * Gradient (Channel, B11, 1);
            BB := Lerp (SX, U, V);
            return Lerp (SY, A, BB);
         end;
      end Noise2;

      Tile_W : constant Real := Real (B.X1 - B.X0);
      Tile_H : constant Real := Real (B.Y1 - B.Y0);

      function Clamp_Big (V : Real) return Real is (Real'Max (-1.0E100, Real'Min (1.0E100, V)));

      --  The frequencies, adjusted when stitching so the tile's borders
      --  meet.
      function Adjusted (F, Size : Real) return Real is
         Low, High : Real;
      begin
         if not P.Stitch or else F = 0.0 or else Size <= 0.0 then
            return F;
         end if;
         Low := Real'Floor (Size * F) / Size;
         High := Real'Ceiling (Size * F) / Size;
         if Low /= 0.0 and then F / Low < High / F then
            return Low;
         end if;
         return High;
      end Adjusted;

      Freq_X : constant Real := Clamp_Big (Adjusted (Clamp_Big (P.Base_X), Tile_W));
      Freq_Y : constant Real := Clamp_Big (Adjusted (Clamp_Big (P.Base_Y), Tile_H));
      Octaves : constant Natural := Natural'Max (0, Integer'Min (P.Octaves, Max_Octaves));

      function Turbulence_At (Channel : Natural; PX, PY, Tile_X, Tile_Y : Real; Bad : in out Boolean) return Real is
         SI    : Stitch_Info;
         Sum   : Real := 0.0;
         VX    : Real := Clamp_Big (PX) * Freq_X;
         VY    : Real := Clamp_Big (PY) * Freq_Y;
         Ratio : Real := 1.0;
      begin
         if P.Stitch then
            SI.Width := To_Size (Tile_W * Freq_X + 0.5);
            SI.Height := To_Size (Tile_H * Freq_Y + 0.5);
            SI.Wrap_X := To_Size (Tile_X * Freq_X) + Perlin_N + SI.Width;
            SI.Wrap_Y := To_Size (Tile_Y * Freq_Y) + Perlin_N + SI.Height;
         end if;
         for Octave in 1 .. Octaves loop
            --  Whole coordinates give nought from here on.
            exit when (VX = 0.0 or else abs VX >= Whole) and then (VY = 0.0 or else abs VY >= Whole);
            if P.Fractal then
               Sum := Sum + Noise2 (Channel, VX, VY, P.Stitch, SI, Bad) / Ratio;
            else
               Sum := Sum + abs Noise2 (Channel, VX, VY, P.Stitch, SI, Bad) / Ratio;
            end if;
            exit when Bad;
            VX := VX * 2.0;
            VY := VY * 2.0;
            Ratio := Ratio * 2.0;
            if P.Stitch then
               SI.Width := SI.Width * 2;
               SI.Wrap_X := 2 * SI.Wrap_X - Perlin_N;
               SI.Height := SI.Height * 2;
               SI.Wrap_Y := 2 * SI.Wrap_Y - Perlin_N;
            end if;
         end loop;
         return Sum;
      end Turbulence_At;
   begin
      Initialise;
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               Q      : constant Point := Apply (Inverse, (Real (X), Real (Y)));
               Values : array (0 .. 3) of Natural;
               K      : constant Natural := 4 * (Y * Width + X);
            begin
               for C in 0 .. 3 loop
                  declare
                     Bad : Boolean := False;
                     V   : Real := Turbulence_At (C, Q.X, Q.Y, Real (X - B.X0), Real (Y - B.Y0), Bad);
                  begin
                     V := (if P.Fractal then (V * 255.0 + 255.0) / 2.0 else V * 255.0);
                     Values (C) := (if Bad then 0 else Natural (Real'Truncation (Real'Max (0.0, Real'Min (255.0, V))
                                                                              + 0.5)));
                  end;
               end loop;
               for C in 0 .. 2 loop
                  Result.Data.Pixels (K + C) := Byte ((Values (C) * Values (3) + 127) / 255);
               end loop;
               Result.Data.Pixels (K + 3) := Byte (Values (3));
            end;
         end loop;
      end loop;
      return Result;
   end Turbulence;

   ---------------------------------------------------------------------------
   --  feDisplacementMap
   ---------------------------------------------------------------------------

   --  A pixel channel read bilinearly at a place in pixel indices, as
   --  pixman reads it: the fractions on sevenths of a bit, nought beyond the
   --  surface.
   function Bilinear (S : Surface; U, V : Real; C : Natural) return Real is
      X0 : constant Integer := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Floor (U))));
      Y0 : constant Integer := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Floor (V))));
      FX : constant Real := Real'Floor ((U - Real (X0)) * 128.0) / 128.0;
      FY : constant Real := Real'Floor ((V - Real (Y0)) * 128.0) / 128.0;

      function At_Pixel (X, Y : Integer) return Real is
        (if X < 0 or else Y < 0 or else X >= S.Width or else Y >= S.Height then 0.0
         else Real (S.Data.Pixels (4 * (Y * S.Width + X) + C)));
   begin
      return (At_Pixel (X0, Y0) * (1.0 - FX) + At_Pixel (X0 + 1, Y0) * FX) * (1.0 - FY)
        + (At_Pixel (X0, Y0 + 1) * (1.0 - FX) + At_Pixel (X0 + 1, Y0 + 1) * FX) * FY;
   end Bilinear;

   function Displace
     (S, Map : Surface; Box : Pixel_Rect; Scale_X, Scale_Y : Real; X_Channel, Y_Channel : Natural) return Surface
   is
      Result : constant Surface := Blank (S.Width, S.Height, S.Kind);
      B      : constant Pixel_Rect := Inside (Map, Inside (S, Box));
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               K  : constant Natural := 4 * (Y * S.Width + X);
               A  : constant Real := Real (Map.Data.Pixels (K + 3));
               function Straight (C : Natural) return Real is
                 (if C = 3 or else A = 0.0 then Real (Map.Data.Pixels (K + C))
                  else Real'Min (255.0, Real'Truncation (Real (Float (Map.Data.Pixels (K + C)) / (Float (A) / 255.0))
                                                         + 0.5)));
               OX : constant Real :=
                 Real'Max (-1.0E8, Real'Min (1.0E8, Scale_X * (Straight (X_Channel) / 255.0 - 0.5)));
               OY : constant Real :=
                 Real'Max (-1.0E8, Real'Min (1.0E8, Scale_Y * (Straight (Y_Channel) / 255.0 - 0.5)));
            begin
               for C in 0 .. 3 loop
                  Result.Data.Pixels (K + C) := To_Byte (Bilinear (S, Real (X) + OX, Real (Y) + OY, C));
               end loop;
            end;
         end loop;
      end loop;
      return Result;
   end Displace;

   ---------------------------------------------------------------------------
   --  Lighting
   ---------------------------------------------------------------------------

   --  A surface drawn scaled by SX, SY onto one Width x Height, within a
   --  box, as cairo paints it: bilinear where it grows or shrinks by less
   --  than a quarter, an average over each pixel's footprint where it
   --  shrinks more.
   function Resample (S : Surface; Width, Height : Natural; Box : Pixel_Rect; SX, SY : Real) return Surface is
      Result : constant Surface := Blank (Width, Height, S.Kind);
      B      : constant Pixel_Rect := Inside (Result, Box);

      --  The source pixels and their weights for destination pixel I.
      procedure Weights (I : Integer; Scale : Real; First, Last : out Integer; W : out Real_Array)
      is
      begin
         --  Cairo's good filter is bilinear down to three quarters.
         if Scale >= 0.75 then
            declare
               U  : constant Real := (Real (I) + 0.5) / Scale - 0.5;
               X0 : constant Integer := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Floor (U))));
            begin
               First := X0;
               Last := X0 + 1;
               W (0) := 1.0 - (U - Real (X0));
               W (1) := U - Real (X0);
            end;
         else
            declare
               L : constant Real := Real (I) / Scale;
               R : constant Real := Real (I + 1) / Scale;
               Sum : Real := 0.0;
            begin
               First := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Floor (L))));
               Last := Integer (Real'Max (-2.0, Real'Min (1.0E8, Real'Ceiling (R)))) - 1;
               Last := Integer'Min (Last, First + W'Length - 1);
               for K in First .. Last loop
                  W (K - First) := Real'Max (0.0, Real'Min (R, Real (K + 1)) - Real'Max (L, Real (K)));
                  Sum := Sum + W (K - First);
               end loop;
               if Sum > 0.0 then
                  for K in First .. Last loop
                     W (K - First) := W (K - First) / Sum;
                  end loop;
               end if;
            end;
         end if;
      end Weights;

      Span : constant Natural := Natural (Real'Min (64.0, Real'Ceiling (1.0 / Real'Min (1.0, Real'Min (SX, SY))))) + 2;
   begin
      for Y in B.Y0 .. B.Y1 - 1 loop
         for X in B.X0 .. B.X1 - 1 loop
            declare
               WX, WY : Real_Array (0 .. Span - 1) := [others => 0.0];
               X0, X1, Y0, Y1 : Integer;
               Sum : array (0 .. 3) of Real := [others => 0.0];
            begin
               Weights (X, SX, X0, X1, WX);
               Weights (Y, SY, Y0, Y1, WY);
               for PY in Y0 .. Y1 loop
                  if PY in 0 .. S.Height - 1 then
                     for PX in X0 .. X1 loop
                        if PX in 0 .. S.Width - 1 then
                           for C in 0 .. 3 loop
                              Sum (C) := Sum (C) + WX (PX - X0) * WY (PY - Y0)
                                * Real (S.Data.Pixels (4 * (PY * S.Width + PX) + C));
                           end loop;
                        end if;
                     end loop;
                  end if;
               end loop;
               for C in 0 .. 3 loop
                  Result.Data.Pixels (4 * (Y * Width + X) + C) := To_Byte (Sum (C));
               end loop;
            end;
         end loop;
      end loop;
      return Result;
   end Resample;

   function Lighting (S : Surface; Box : Pixel_Rect; P : Lighting_Parameters; Ok : out Boolean) return Surface is
      Original : constant Pixel_Rect := Inside (S, Box);
      Input    : Surface := S;
      B        : Pixel_Rect := Original;
      OX, OY   : Real := 1.0;
   begin
      Ok := False;
      if P.Has_Kernel_Unit then
         OX := P.Unit_X;
         OY := P.Unit_Y;
         declare
            SX : constant Real := 1.0 / OX;
            SY : constant Real := 1.0 / OY;
            New_W : constant Natural := Natural (Real'Min (1.0E5, Real'Ceiling (Real (S.Width) * SX)));
            New_H : constant Natural := Natural (Real'Min (1.0E5, Real'Ceiling (Real (S.Height) * SY)));
         begin
            if Real (New_W) * Real (New_H) > Real (S.Width) * Real (S.Height) * 4.0 + 16.0 then
               return Blank (S.Width, S.Height, S.Kind);
            end if;
            B := (Integer (Real'Floor (Real (Original.X0) * SX)), Integer (Real'Floor (Real (Original.Y0) * SY)),
                  Integer (Real'Ceiling (Real (Original.X1) * SX)), Integer (Real'Ceiling (Real (Original.Y1) * SY)));
            Input := Resample (S, New_W, New_H, B, SX, SY);
            B := Inside (Input, B);
         end;
      end if;
      if Is_Empty (B) then
         return Blank (S.Width, S.Height, S.Kind);
      end if;
      declare
         Result : constant Surface := Blank (Input.Width, Input.Height, Input.Kind);

         function Height_At (X, Y : Integer) return Integer is
           (Integer (Input.Data.Pixels (4 * (Y * Input.Width + X) + 3)));

         --  The light's direction from a point of the surface, and its
         --  colour there.
         procedure Light_At (X, Y, Z : Real; LX, LY, LZ : out Real; R, G, B2 : out Real) is
            L : Real;
         begin
            R := P.R;
            G := P.G;
            B2 := P.B;
            if P.Source.Kind = Distant_Light then
               declare
                  Az : constant Real := P.Source.Azimuth * Ada.Numerics.Pi / 180.0;
                  El : constant Real := P.Source.Elevation * Ada.Numerics.Pi / 180.0;
               begin
                  LX := Cos (Az) * Cos (El);
                  LY := Sin (Az) * Cos (El);
                  LZ := Sin (El);
               end;
               return;
            end if;
            LX := P.Source.X - X;
            LY := P.Source.Y - Y;
            LZ := P.Source.Z - Z;
            L := Sqrt (LX * LX + LY * LY + LZ * LZ);
            if L > 0.0 then
               LX := LX / L;
               LY := LY / L;
               LZ := LZ / L;
            end if;
            if P.Source.Kind = Spot_Light then
               declare
                  Minus_L_Dot_S : constant Real := -(LX * P.Source.DX + LY * P.Source.DY + LZ * P.Source.DZ);
                  Factor        : Real;

                  function Compute (C : Real) return Real is
                    (Real'Truncation (Real'Max (0.0, Real'Min (255.0, C * Factor)) + 0.5));
               begin
                  if Minus_L_Dot_S <= 0.0
                    or else (P.Source.Has_Cone and then Minus_L_Dot_S < Cos (P.Source.Cone * Ada.Numerics.Pi / 180.0))
                  then
                     R := 0.0;
                     G := 0.0;
                     B2 := 0.0;
                     return;
                  end if;
                  declare
                     E : constant Real := P.Source.Spot_Exponent * Log (Minus_L_Dot_S);
                  begin
                     Factor := (if E > 700.0 then 1.0E300 elsif E < -700.0 then 0.0
                                else Minus_L_Dot_S ** P.Source.Spot_Exponent);
                  end;
                  R := Compute (R);
                  G := Compute (G);
                  B2 := Compute (B2);
               end;
            end if;
         end Light_At;
      begin
         for Y in B.Y0 .. B.Y1 - 1 loop
            for X in B.X0 .. B.X1 - 1 loop
               declare
                  Left   : constant Integer := (if X > B.X0 then X - 1 else X);
                  Right  : constant Integer := (if X < B.X1 - 1 then X + 1 else X);
                  Top    : constant Integer := (if Y > B.Y0 then Y - 1 else Y);
                  Bottom : constant Integer := (if Y < B.Y1 - 1 then Y + 1 else Y);
                  NX, NY : Integer := 0;
                  Row_Weights, Column_Weights : Natural := 0;
                  Factor_X, Factor_Y : Real;
                  Z : constant Real := Real (Height_At (X, Y)) / 255.0 * P.Surface_Scale;
                  LX, LY, LZ, CR, CG, CB : Real;
                  Factor : Real;
                  Bad    : Boolean := False;
                  K      : constant Natural := 4 * (Y * Input.Width + X);

                  function Weight (D : Integer) return Natural is (if D = 0 then 2 else 1);

                  function Compute (C : Real) return Natural is
                    (if Bad then 0 else Natural (Real'Truncation (Real'Max (0.0, Real'Min (255.0, Factor * C)) + 0.5)));
               begin
                  for RY in Top .. Bottom loop
                     NX := NX + Weight (RY - Y) * (Height_At (Right, RY) - Height_At (Left, RY));
                     Row_Weights := Row_Weights + Weight (RY - Y);
                  end loop;
                  for CX in Left .. Right loop
                     NY := NY + Weight (CX - X) * (Height_At (CX, Bottom) - Height_At (CX, Top));
                     Column_Weights := Column_Weights + Weight (CX - X);
                  end loop;
                  Factor_X := (if Right = Left then 0.0 else 2.0 / Real (Row_Weights * (Right - Left)));
                  Factor_Y := (if Bottom = Top then 0.0 else 2.0 / Real (Column_Weights * (Bottom - Top)));
                  Light_At (Real (X) * OX, Real (Y) * OY, Z, LX, LY, LZ, CR, CG, CB);
                  declare
                     --  The surface normal, unnormalised.
                     N_X : constant Real := -(Real (NX) * P.Surface_Scale / 255.0 * Factor_X);
                     N_Y : constant Real := -(Real (NY) * P.Surface_Scale / 255.0 * Factor_Y);
                     Flat : constant Boolean := NX = 0 and then NY = 0;
                     N_Length : constant Real := Sqrt (N_X * N_X + N_Y * N_Y + 1.0);
                  begin
                     if not P.Specular then
                        Factor := P.Constant_K
                          * (if Flat then LZ else (N_X * LX + N_Y * LY + LZ) / N_Length);
                     else
                        declare
                           HX : constant Real := LX;
                           HY : constant Real := LY;
                           HZ : constant Real := LZ + 1.0;
                           H_Length : constant Real := Sqrt (HX * HX + HY * HY + HZ * HZ);
                           N_Dot_H  : Real;
                        begin
                           if H_Length = 0.0 then
                              Factor := 0.0;
                           else
                              N_Dot_H := (if Flat then HZ / H_Length
                                          else (N_X * HX + N_Y * HY + HZ) / N_Length / H_Length);
                              if abs (P.Exponent - 1.0) <= 1.0E-12 then
                                 Factor := P.Constant_K * N_Dot_H;
                              elsif N_Dot_H > 0.0 then
                                 Factor := P.Constant_K * N_Dot_H ** P.Exponent;
                              elsif N_Dot_H = 0.0 then
                                 Factor := 0.0;
                              elsif P.Exponent = Real'Floor (P.Exponent) then
                                 Factor := P.Constant_K * N_Dot_H ** Integer (P.Exponent);
                              else
                                 --  Not a number, as Rust's powf has it.
                                 Bad := True;
                                 Factor := 0.0;
                              end if;
                           end if;
                        end;
                     end if;
                  end;
                  declare
                     R  : constant Natural := Compute (CR);
                     G  : constant Natural := Compute (CG);
                     BL : constant Natural := Compute (CB);
                  begin
                     Result.Data.Pixels (K) := Byte (R);
                     Result.Data.Pixels (K + 1) := Byte (G);
                     Result.Data.Pixels (K + 2) := Byte (BL);
                     Result.Data.Pixels (K + 3) :=
                       Byte (if P.Specular then Natural'Max (R, Natural'Max (G, BL)) else 255);
                  end;
               end;
            end loop;
         end loop;
         Ok := True;
         if P.Has_Kernel_Unit then
            return Resample (Result, S.Width, S.Height, Original, OX, OY);
         end if;
         return Result;
      end;
   end Lighting;

end Imagelib.Codecs.SVG.Surfaces;
