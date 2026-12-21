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
   procedure Test_Reduced (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Embedded_Preview (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_JPEG'Access, "baseline, progressive and grey JPEG decode close to PIL's pixels");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Reduced'Access, "a JPEG wanted small, decoded reduced, is its full decode scaled");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Embedded_Preview'Access, "a camera's EXIF preview is used when large enough and of the same shape");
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

   --  Asked for small, a JPEG is decoded at a half, a quarter or an eighth
   --  of its size; that must be the picture its full decode scales to.
   procedure Test_Reduced (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Imagelib.Outcome;

      procedure Check (Name : String; Side : Positive) is
         Data          : constant Imagelib.Byte_Array := S.Read (Name);
         Small, Full   : Imagelib.Image;
         Status        : Imagelib.Outcome;
         Fit_W, Fit_H  : Positive;
         Label         : constant String := Name & " at" & Side'Image;
      begin
         Imagelib.Decode (Data, Small, Status, Max_Side => Side);
         Assert (Status = Imagelib.Decoded, Label & ": decodes");
         Imagelib.Decode (Data, Full, Status);
         Imagelib.Fit (Full.Width, Full.Height, Side, Fit_W, Fit_H);
         Assert (Small.Width = Fit_W and then Small.Height = Fit_H, Label & ": the fit of its own size");
         --  Two or three pixels of a steep gradient differ more by how they
         --  were sampled than a picture does: the eighth is given more room.
         Assert (S.Max_Difference (Small, Imagelib.Scale (Full, Fit_W, Fit_H)) <= (if Side = 2 then 24 else 12),
                 Label & ": the full decode's picture, scaled; off by"
                 & S.Max_Difference (Small, Imagelib.Scale (Full, Fit_W, Fit_H))'Image);
      end Check;
   begin
      --  24 x 16: a half at 8, a quarter at 4, an eighth at 2.
      for Side in 2 .. 8 loop
         if Side in 2 | 4 | 8 then
            Check ("gradient.jpg", Side);
            Check ("gradient_progressive.jpg", Side);
            Check ("grey.jpg", Side);
         end if;
      end loop;
   end Test_Reduced;

   --  A camera's EXIF preview stands in for the picture when it is as large
   --  as wanted and of its shape; otherwise the picture itself is decoded.
   --  The fixtures' picture is a green-blue gradient, their preview red.
   procedure Test_Embedded_Preview (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Imagelib.Outcome;

      --  The red of the centre pixel.
      function Centre_Red (Img : Imagelib.Image) return Natural is
        (Natural (Img.Pixels.Element (4 * ((Img.Height / 2) * Img.Width + Img.Width / 2))));

      procedure Check (Name : String; Side : Positive; Preview : Boolean) is
         Img    : Imagelib.Image;
         Status : Imagelib.Outcome;
         Label  : constant String := Name & " at" & Side'Image;
      begin
         Imagelib.Decode (S.Read (Name), Img, Status, Max_Side => Side);
         Assert (Status = Imagelib.Decoded, Label & ": decodes");
         Assert (Img.Width = Side and then Img.Height = Side * 3 / 4, Label & ": the fit of the picture's size");
         Assert ((Centre_Red (Img) > 150) = Preview,
                 Label & (if Preview then ": the preview" else ": the picture itself") & " is not what came back");
      end Check;
   begin
      Check ("exif_preview.jpg", 100, Preview => True);
      Check ("exif_preview.jpg", 160, Preview => True);
      Check ("exif_preview.jpg", 200, Preview => False);
      Check ("exif_preview_letterboxed.jpg", 100, Preview => False);
   end Test_Embedded_Preview;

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
