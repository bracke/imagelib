with Ada.Finalization;

with Imagelib.Codecs.SVG.Geometry;
with Imagelib.Codecs.SVG.Raster;

--  The pixel work of filter effects, done as librsvg does it: on surfaces
--  the size of the canvas, of premultiplied 8-bit RGBA, each tagged with
--  the colour space its colours are in (sRGB, linear RGB, or none for one
--  holding alpha alone). Every operation reads and writes the pixels of a
--  box only -- the primitive's subregion -- and leaves the rest
--  transparent, and rounds to bytes where cairo and librsvg do.
--
--  A surface is shared, not copied, when assigned: none is changed once
--  made.
private package Imagelib.Codecs.SVG.Surfaces is

   use Imagelib.Codecs.SVG.Geometry;

   type Space is (Alpha_Only, SRGB, Linear_RGB);

   --  Pixels X0 .. X1 - 1 by Y0 .. Y1 - 1.
   type Pixel_Rect is record
      X0, Y0, X1, Y1 : Integer := 0;
   end record;

   --  A rectangle in device space.
   type Real_Rect is record
      X0, Y0, X1, Y1 : Real := 0.0;
   end record;

   --  The pixels a rectangle touches.
   --
   --  @param R The rectangle.
   --  @return Its floor and ceiling.
   function Outward (R : Real_Rect) return Pixel_Rect;

   --  Whether a box holds no pixel.
   --
   --  @param R The box.
   --  @return True when empty.
   function Is_Empty (R : Pixel_Rect) return Boolean is (R.X0 >= R.X1 or else R.Y0 >= R.Y1);

   type Surface is private;

   --  A transparent surface.
   --
   --  @param Width Its width.
   --  @param Height Its height.
   --  @param Kind Its colour space.
   --  @return The surface.
   function Blank (Width, Height : Natural; Kind : Space) return Surface;

   --  The colour space of a surface.
   --
   --  @param S The surface.
   --  @return Its space.
   function Kind_Of (S : Surface) return Space;

   --  A drawn layer (premultiplied floats, 4 per pixel) as an sRGB surface.
   --
   --  @param Layer The layer.
   --  @param Width Its width.
   --  @param Height Its height.
   --  @return The surface.
   function From_Layer (Layer : Raster.Float_Array; Width, Height : Natural) return Surface;

   --  A surface back as a layer of premultiplied floats.
   --
   --  @param S The surface.
   --  @param Layer Where it goes (4 floats a pixel).
   procedure To_Layer (S : Surface; Layer : out Raster.Float_Array);

   --  The surface in linear RGB (unchanged when it is already, or alpha).
   --
   --  @param S The surface.
   --  @param Box Where it is converted.
   --  @return The converted surface.
   function To_Linear (S : Surface; Box : Pixel_Rect) return Surface;

   --  The surface in sRGB.
   --
   --  @param S The surface.
   --  @param Box Where it is converted.
   --  @return The converted surface.
   function To_SRGB (S : Surface; Box : Pixel_Rect) return Surface;

   --  The surface's alpha, black.
   --
   --  @param S The surface.
   --  @param Box Where it is taken.
   --  @return An alpha-only surface.
   function Extract_Alpha (S : Surface; Box : Pixel_Rect) return Surface;

   type Edge_Mode is (Edge_None, Edge_Duplicate, Edge_Wrap);

   --  feGaussianBlur: three box blurs for a deviation of 2 or more, else a
   --  Gaussian kernel, along x then y.
   --
   --  @param S The input.
   --  @param Box The subregion.
   --  @param Std_X The deviation along x, device pixels.
   --  @param Std_Y The deviation along y.
   --  @param Edges How pixels beyond the subregion are read (kernel only).
   --  @return The blurred surface.
   function Gaussian_Blur (S : Surface; Box : Pixel_Rect; Std_X, Std_Y : Real; Edges : Edge_Mode) return Surface;

   --  feOffset: the input moved, cut to the subregion (a fractional one,
   --  anti-aliased) where it came from within it.
   --
   --  @param S The input.
   --  @param Region The subregion, device space.
   --  @param DX The move along x, device pixels.
   --  @param DY The move along y.
   --  @return The moved surface.
   function Offset (S : Surface; Region : Real_Rect; DX, DY : Real) return Surface;

   --  feFlood: a colour over the subregion.
   --
   --  @param Width The canvas width.
   --  @param Height The canvas height.
   --  @param Box The subregion.
   --  @param R The colour, straight.
   --  @param G The colour, straight.
   --  @param B The colour, straight.
   --  @param A Its alpha.
   --  @return The flooded surface (sRGB).
   function Flood (Width, Height : Natural; Box : Pixel_Rect; R, G, B, A : Real) return Surface;

   type Operator is
     (Op_Over, Op_In, Op_Out, Op_Atop, Op_Xor, Op_Multiply, Op_Screen, Op_Darken, Op_Lighten, Op_Overlay,
      Op_Color_Dodge, Op_Color_Burn, Op_Hard_Light, Op_Soft_Light, Op_Difference, Op_Exclusion, Op_Hue,
      Op_Saturation, Op_Color, Op_Luminosity);

   --  Paint Source onto a copy of Dest with an operator, within the box
   --  (Dest is cut to it): feComposite, feBlend, feMerge.
   --
   --  @param Source What is painted.
   --  @param Dest What it is painted onto.
   --  @param Box The subregion.
   --  @param Op The operator.
   --  @return The result.
   function Compose (Source, Dest : Surface; Box : Pixel_Rect; Op : Operator) return Surface;

   --  feComposite operator="arithmetic": K1 i1 i2 + K2 i1 + K3 i2 + K4.
   --
   --  @param In1 The first input.
   --  @param In2 The second.
   --  @param Box The subregion.
   --  @param K1 The product's weight.
   --  @param K2 The first input's weight.
   --  @param K3 The second input's weight.
   --  @param K4 The constant.
   --  @return The result.
   function Arithmetic (In1, In2 : Surface; Box : Pixel_Rect; K1, K2, K3, K4 : Real) return Surface;

   type Color_Matrix is array (0 .. 3, 0 .. 4) of Real;

   --  feColorMatrix, on straight colour.
   --
   --  @param S The input.
   --  @param Box The subregion.
   --  @param M The matrix (rows R, G, B, A; columns R, G, B, A, 1).
   --  @return The result.
   function Apply_Matrix (S : Surface; Box : Pixel_Rect; M : Color_Matrix) return Surface;

   type Transfer_Kind is (Transfer_Identity, Transfer_Table, Transfer_Discrete, Transfer_Linear, Transfer_Gamma);

   Max_Table : constant := 256;

   type Real_Table is array (1 .. Max_Table) of Real;

   --  One channel's transfer function.
   type Transfer is record
      Kind      : Transfer_Kind := Transfer_Identity;
      Count     : Natural := 0;
      Table     : Real_Table := [others => 0.0];
      Slope     : Real := 1.0;
      Intercept : Real := 0.0;
      Amplitude : Real := 1.0;
      Exponent  : Real := 1.0;
      Offset    : Real := 0.0;
   end record;

   type Transfer_Array is array (0 .. 3) of Transfer;

   --  feComponentTransfer, on straight colour.
   --
   --  @param S The input.
   --  @param Box The subregion.
   --  @param Functions The functions for R, G, B and A.
   --  @return The result.
   function Component_Transfer (S : Surface; Box : Pixel_Rect; Functions : Transfer_Array) return Surface;

   --  feMorphology: each channel's minimum (erode) or maximum (dilate) over
   --  a rectangle of radii RX, RY around each pixel.
   --
   --  @param S The input.
   --  @param Box The subregion.
   --  @param Dilate True to dilate, False to erode.
   --  @param RX The x radius, device pixels (at most 10, as librsvg).
   --  @param RY The y radius.
   --  @return The result.
   function Morphology (S : Surface; Box : Pixel_Rect; Dilate : Boolean; RX, RY : Real) return Surface;

   --  feTile: the input's subregion repeated over the box.
   --
   --  @param S The input.
   --  @param Tile_Box The input's subregion.
   --  @param Box The subregion filled.
   --  @return The result.
   function Tile (S : Surface; Tile_Box, Box : Pixel_Rect) return Surface;

   type Kernel_Array is array (Positive range <>) of Real;

   --  feConvolveMatrix: a kernel of Order_X x Order_Y (row-major, as
   --  written) over the input, its Target'th cell on each pixel.
   --
   --  @param S The input.
   --  @param Box The subregion.
   --  @param Order_X The kernel's columns.
   --  @param Order_Y Its rows.
   --  @param Kernel The kernel.
   --  @param Divisor What the sum is divided by.
   --  @param Bias What is added after.
   --  @param Target_X The kernel column on the pixel.
   --  @param Target_Y The kernel row on the pixel.
   --  @param Edges How pixels beyond the subregion are read.
   --  @param Preserve_Alpha Convolve the straight colour, keeping alpha.
   --  @return The result.
   function Convolve
     (S                  : Surface;
      Box                : Pixel_Rect;
      Order_X, Order_Y   : Positive;
      Kernel             : Kernel_Array;
      Divisor, Bias      : Real;
      Target_X, Target_Y : Natural;
      Edges              : Edge_Mode;
      Preserve_Alpha     : Boolean) return Surface;

   --  A surface cut to a rectangle, anti-aliased at its edges.
   --
   --  @param S The surface.
   --  @param Region The rectangle, device space.
   --  @return The result.
   function Cut (S : Surface; Region : Real_Rect) return Surface;

   --  A surface with another colour space tag, its pixels as they are.
   --
   --  @param S The surface.
   --  @param Kind The tag.
   --  @return The result.
   function Retag (S : Surface; Kind : Space) return Surface;

private

   type Byte_Plane is array (Natural range <>) of Byte;

   type Shared (Last : Integer) is record
      Count  : Natural := 1;
      Pixels : Byte_Plane (0 .. Last);
   end record;

   type Shared_Access is access Shared;

   type Surface is new Ada.Finalization.Controlled with record
      Width, Height : Natural := 0;
      Kind          : Space := Alpha_Only;
      Data          : Shared_Access;
   end record;

   overriding procedure Adjust (S : in out Surface);
   overriding procedure Finalize (S : in out Surface);

end Imagelib.Codecs.SVG.Surfaces;
