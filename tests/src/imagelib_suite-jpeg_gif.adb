with Ada.Streams;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib_Test_Support;

--  JPEG through jpeglib and GIF through giflib, against PIL's pixels.
package body Imagelib_Suite.JPEG_GIF is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Ada.Streams.Stream_Element_Offset;

   package S renames Imagelib_Test_Support;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib JPEG and GIF"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_JPEG (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_GIF (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_JPEG'Access, "baseline, progressive and grey JPEG decode close to PIL's pixels");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_GIF'Access, "GIF palette, transparency, interlacing and an animation's first frame, exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refused'Access, "truncated and over-limit JPEG and GIF are refused, not raised");
   end Register_Tests;

   procedure Test_JPEG (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert (Imagelib.Detect (S.Read ("gradient.jpg")) = Imagelib.JPEG, "detected as JPEG");
      Assert (Imagelib.Extent (S.Read ("gradient.jpg"), W, H) and then W = 24 and then H = 16, "its extent");
      --  Two decoders' IDCTs, chroma upsampling (jpeglib replicates, PIL
      --  interpolates) and colour conversions differ by a few levels.
      S.Assert_Decodes_As ("gradient.jpg", "gradient.jpg.rgba", Max_Allowed => 16, Mean_Allowed => 4.0);
      S.Assert_Decodes_As
        ("gradient_progressive.jpg", "gradient_progressive.jpg.rgba", Max_Allowed => 16, Mean_Allowed => 4.0);
      S.Assert_Decodes_As ("grey.jpg", "grey.jpg.rgba", Max_Allowed => 16, Mean_Allowed => 4.0);
   end Test_JPEG;

   procedure Test_GIF (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert (Imagelib.Detect (S.Read ("palette.gif")) = Imagelib.GIF, "detected as GIF");
      Assert (Imagelib.Extent (S.Read ("palette.gif"), W, H) and then W = 10 and then H = 6, "its extent");
      S.Assert_Decodes_As ("palette.gif", "palette.gif.rgba");
      S.Assert_Decodes_As ("interlaced.gif", "interlaced.gif.rgba");
      S.Assert_Decodes_As ("animated.gif", "animated.gif.rgba");
   end Test_GIF;

   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      JPEG : constant Imagelib.Byte_Array := S.Read ("gradient.jpg");
      GIF  : constant Imagelib.Byte_Array := S.Read ("palette.gif");
      Tiny : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Pixels => 100);
   begin
      S.Assert_Outcome (JPEG (JPEG'First .. JPEG'First + 200), Imagelib.Malformed, "a truncated JPEG");
      S.Assert_Outcome (GIF (GIF'First .. GIF'First + 20), Imagelib.Malformed, "a truncated GIF");
      S.Assert_Outcome (JPEG, Imagelib.Over_Limit, "a JPEG over the pixel limit", Tiny);
      S.Assert_Outcome
        (GIF, Imagelib.Over_Limit, "a GIF over the pixel limit",
         (Imagelib.Default_Limits with delta Max_Source_Pixels => 10));
   end Test_Refused;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.JPEG_GIF;
