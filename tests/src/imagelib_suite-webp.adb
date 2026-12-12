with Ada.Streams;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib_Test_Support;

--  WebP, lossless and lossy, against libwebp's pixels (through PIL). The
--  fixtures were made by libwebp's encoder with settings chosen to reach
--  each part of the format: every lossless transform, colour-index bundling
--  at 1, 2, 4 and 8 bits, the colour cache, meta prefix codes and LZ77;
--  lossy at several qualities, the simple and normal loop filters with
--  sharpness, several segments and token partitions, odd sizes; alpha raw
--  and lossless-coded under each filter; an animation's first frame.
package body Imagelib_Suite.WebP is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Imagelib.Outcome;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   package S renames Imagelib_Test_Support;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib WebP"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_Lossless (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Lossy (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Lossy_Alpha (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Animation (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Lossless'Access, "lossless WebP (every transform, cache, meta codes, LZ77) decodes exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Lossy'Access, "lossy WebP at several qualities, filters and sizes decodes as libwebp does");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Lossy_Alpha'Access, "lossy WebP with alpha, raw and lossless-coded, each filter, decodes exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Animation'Access, "an animated WebP gives its first frame, at its offset on the canvas");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Truncated'Access, "every truncation of a WebP is refused, not raised");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refused'Access, "a bad prefix code, an unshown frame and an image over the limits are refused");
   end Register_Tests;

   procedure Test_Lossless (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert (Imagelib.Detect (S.Read ("lossless_rgb.webp")) = Imagelib.WebP, "detected as WebP");
      Assert
        (Imagelib.Extent (S.Read ("lossless_rgb.webp"), W, H) and then W = 40 and then H = 30, "a VP8L extent");
      --  Predictor and colour transforms.
      S.Assert_Decodes_As ("lossless_rgb.webp", "lossless_rgb.webp.rgba");
      --  Colour indexing over 243 colours, with alpha.
      S.Assert_Decodes_As ("lossless_rgba.webp", "lossless_rgba.webp.rgba");
      --  Colour indexing bundling 8, 4 and 2 indices a pixel, and none.
      S.Assert_Decodes_As ("lossless_palette2.webp", "lossless_palette2.webp.rgba");
      S.Assert_Decodes_As ("lossless_palette4.webp", "lossless_palette4.webp.rgba");
      S.Assert_Decodes_As ("lossless_palette12.webp", "lossless_palette12.webp.rgba");
      S.Assert_Decodes_As ("lossless_palette200.webp", "lossless_palette200.webp.rgba");
      --  Subtract-green and the predictor (fastest), the two colour
      --  transforms at other block sizes.
      S.Assert_Decodes_As ("lossless_fast.webp", "lossless_fast.webp.rgba");
      S.Assert_Decodes_As ("lossless_mid.webp", "lossless_mid.webp.rgba");
      S.Assert_Decodes_As ("lossless_best.webp", "lossless_best.webp.rgba");
      --  Meta prefix codes, the colour cache and long backward references.
      S.Assert_Decodes_As ("lossless_photo.webp", "lossless_photo.webp.rgba");
   end Test_Lossless;

   procedure Test_Lossy (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;

      --  Within a few levels of libwebp (the contract), and in fact exact.
      procedure Check (Name : String) is
         Result : Imagelib.Image;
         Status : Imagelib.Outcome;
      begin
         S.Assert_Decodes_As (Name, Name & ".rgba", Max_Allowed => 3, Mean_Allowed => 0.5);
         Imagelib.Decode (S.Read (Name), Result, Status);
         Assert (S.Max_Difference (Result, S.Expected (Name & ".rgba")) = 0, Name & " matches libwebp exactly");
      end Check;
   begin
      Assert
        (Imagelib.Extent (S.Read ("lossy_q50.webp"), W, H) and then W = 61 and then H = 45, "a VP8 extent");
      Check ("lossy_q10.webp");
      Check ("lossy_q50.webp");
      Check ("lossy_q90.webp");
      Check ("lossy_photo.webp");
      --  The simple loop filter; then the normal one with sharpness, one
      --  segment and four token partitions; then none.
      Check ("lossy_simple.webp");
      Check ("lossy_sharp.webp");
      Check ("lossy_nofilter.webp");
      --  1 x 1, and 19 x 3: sizes far from a macroblock's.
      Check ("lossy_tiny.webp");
      Check ("lossy_thin.webp");
   end Test_Lossy;

   procedure Test_Lossy_Alpha (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert
        (Imagelib.Extent (S.Read ("lossy_alpha.webp"), W, H) and then W = 43 and then H = 27, "a VP8X extent");
      --  Lossless-coded alpha, horizontally filtered.
      S.Assert_Decodes_As ("lossy_alpha.webp", "lossy_alpha.webp.rgba");
      --  Lossless-coded, gradient-filtered and level-reduced.
      S.Assert_Decodes_As ("lossy_alpha_grad.webp", "lossy_alpha_grad.webp.rgba");
      --  Raw, unfiltered; raw, vertically filtered.
      S.Assert_Decodes_As ("lossy_alpha_raw.webp", "lossy_alpha_raw.webp.rgba");
      S.Assert_Decodes_As ("lossy_alpha_vfilter.webp", "lossy_alpha_vfilter.webp.rgba");
   end Test_Lossy_Alpha;

   procedure Test_Animation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert
        (Imagelib.Extent (S.Read ("animated_offset.webp"), W, H) and then W = 20 and then H = 16,
         "an animation's extent is its canvas");
      --  Lossy frames with alpha, the canvas's size.
      S.Assert_Decodes_As ("animated.webp", "animated.webp.rgba");
      --  A lossless 10 x 8 frame at (4, 6) on a 20 x 16 canvas.
      S.Assert_Decodes_As ("animated_offset.webp", "animated_offset.webp.rgba");
   end Test_Animation;

   --  Every prefix of a file is refused without raising; so is every
   --  prefix whose container sizes have been made to fit it, which cuts the
   --  bitstream itself short (unless only bytes it never needed are gone).
   procedure Check_Truncations (Name : String) is
      Data : constant Imagelib.Byte_Array := S.Read (Name);

      procedure Put_Size (Bytes : in out Imagelib.Byte_Array; At_Index : Offset; Size : Natural) is
      begin
         for I in Offset range 0 .. 3 loop
            Bytes (At_Index + I) := Ada.Streams.Stream_Element ((Size / 256 ** Natural (I)) mod 256);
         end loop;
      end Put_Size;
   begin
      for Last in Data'First - 1 .. Data'Last - 1 loop
         declare
            Prefix : Imagelib.Byte_Array := Data (Data'First .. Last);
            Result : Imagelib.Image;
            Status : Imagelib.Outcome;
         begin
            Imagelib.Decode (Prefix, Result, Status);
            Assert (Status /= Imagelib.Decoded, Name & " cut to" & Prefix'Length'Image & " bytes is refused");
            if Prefix'Length >= 20 then
               --  The RIFF size, and the first chunk's.
               Put_Size (Prefix, Prefix'First + 4, Prefix'Length - 8);
               Put_Size (Prefix, Prefix'First + 16, Prefix'Length - 20);
               Imagelib.Decode (Prefix, Result, Status);
               Assert
                 (Status in Imagelib.Malformed | Imagelib.Decoded,
                  Name & " with its bitstream cut to" & Prefix'Length'Image & " bytes is malformed");
            end if;
         end;
      end loop;
   end Check_Truncations;

   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Truncations ("lossless_palette4.webp");
      Check_Truncations ("lossless_rgb.webp");
      Check_Truncations ("lossy_q50.webp");
      Check_Truncations ("lossy_alpha.webp");
      Check_Truncations ("animated_offset.webp");
   end Test_Truncated;

   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      --  A 1 x 1 VP8L whose green code's code-length code gives four
      --  symbols one bit each: oversubscribed (libwebp refuses it too).
      Bad_Code : constant Imagelib.Byte_Array :=
        [16#52#, 16#49#, 16#46#, 16#46#, 16#14#, 16#00#, 16#00#, 16#00#, 16#57#, 16#45#, 16#42#, 16#50#,
         16#56#, 16#50#, 16#38#, 16#4C#, 16#08#, 16#00#, 16#00#, 16#00#, 16#2F#, 16#00#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#49#, 16#02#];
      Tiny     : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Pixels => 100);
      Narrow   : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Side => 30);
      Unshown  : Imagelib.Byte_Array := S.Read ("lossy_tiny.webp");
      Broken   : Imagelib.Byte_Array := S.Read ("lossless_palette12.webp");
   begin
      S.Assert_Outcome (Bad_Code, Imagelib.Malformed, "an oversubscribed prefix code");
      --  A real file's first prefix-code bytes overwritten.
      Broken (Broken'First + 26 .. Broken'First + 29) := [others => 16#FF#];
      S.Assert_Outcome (Broken, Imagelib.Malformed, "a lossless file with its prefix codes overwritten");
      --  The VP8 frame's show bit cleared: a frame not for display.
      Unshown (Unshown'First + 20) := Unshown (Unshown'First + 20) and not 16#10#;
      S.Assert_Outcome (Unshown, Imagelib.Unsupported, "a VP8 frame not shown");
      S.Assert_Outcome (S.Read ("lossless_photo.webp"), Imagelib.Over_Limit, "a VP8L over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("lossy_q50.webp"), Imagelib.Over_Limit, "a VP8 over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("lossy_alpha.webp"), Imagelib.Over_Limit, "a VP8X over the side limit", Narrow);
      S.Assert_Outcome (S.Read ("animated.webp"), Imagelib.Over_Limit, "an animation over the pixel limit", Tiny);
   end Test_Refused;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.WebP;
