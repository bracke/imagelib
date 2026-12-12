with Imagelib;

--  What every codec's tests share: reading a fixture, the pixels an
--  independent decoder (PIL, or gdk-pixbuf with librsvg for SVG) gave for it
--  when the fixture was made (tests/make_expected.py, kept as a .rgba file:
--  width and height as 32-bit little-endian, then RGBA bytes), and how far
--  two images are apart.
package Imagelib_Test_Support is

   --  A fixture's bytes.
   --
   --  @param Name The file's name under tests/fixtures.
   --  @return Its bytes.
   function Read (Name : String) return Imagelib.Byte_Array;

   --  The expected pixels kept for a fixture.
   --
   --  @param Name The .rgba file's name under tests/fixtures.
   --  @return The image it holds.
   function Expected (Name : String) return Imagelib.Image;

   --  The largest difference between two images' channels, Natural'Last when
   --  their sizes differ. Where both pixels are fully transparent their
   --  colours are not compared: a transparent pixel has no colour.
   --
   --  @param A One image.
   --  @param B The other.
   --  @return The largest channel difference, 0 .. 255.
   function Max_Difference (A, B : Imagelib.Image) return Natural;

   --  The mean difference between two images' channels, over every channel
   --  of every pixel (transparent pixels' colours not compared);
   --  Float'Last when their sizes differ.
   --
   --  @param A One image.
   --  @param B The other.
   --  @return The mean channel difference.
   function Mean_Difference (A, B : Imagelib.Image) return Float;

   --  Decode a fixture and compare it with its expected pixels: Decoded,
   --  the same size, and within the tolerances.
   --
   --  @param Image_Name The fixture's name.
   --  @param Expected_Name Its .rgba's name.
   --  @param Max_Allowed The largest channel difference allowed.
   --  @param Mean_Allowed The mean channel difference allowed.
   --  @param Max_Side Passed to Imagelib.Decode.
   --  @param Upscale Passed to Imagelib.Decode.
   procedure Assert_Decodes_As
     (Image_Name    : String;
      Expected_Name : String;
      Max_Allowed   : Natural := 0;
      Mean_Allowed  : Float := 0.0;
      Max_Side      : Natural := 0;
      Upscale       : Boolean := False);

   --  Decode bytes and require the outcome Status (a malformed, truncated
   --  or over-limit image refused, and no exception).
   --
   --  @param Data The bytes.
   --  @param Status The outcome required.
   --  @param Message What the assertion says.
   --  @param Bounds The limits decoded under.
   procedure Assert_Outcome
     (Data    : Imagelib.Byte_Array;
      Status  : Imagelib.Outcome;
      Message : String;
      Bounds  : Imagelib.Limits := Imagelib.Default_Limits);

end Imagelib_Test_Support;
