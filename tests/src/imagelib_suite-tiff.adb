with Ada.Streams;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib_Test_Support;

--  TIFF and BigTIFF against PIL's pixels (fixtures from
--  tests/make_tiff_fixtures.py), JPEG-compressed TIFF within JPEG's
--  tolerance, the orientation of a JPEG and a TIFF against PIL's
--  exif_transpose, and hostile files refused without an exception.
package body Imagelib_Suite.TIFF is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Imagelib.Outcome;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   package S renames Imagelib_Test_Support;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib TIFF"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_Compressions (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Photometrics (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Layouts (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_JPEG (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_BigTIFF (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Orientation (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Compressions'Access, "uncompressed, PackBits, LZW (both code orders), Deflate, predictor, exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Photometrics'Access, "bilevel, grey 2-16 bits, palette, CMYK, YCbCr and grey with alpha, exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Layouts'Access, "big-endian, tiles, planar, fill order 2 and the kinds of alpha, exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Truncated'Access, "every truncated prefix and corrupted byte of a TIFF is refused, not raised");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refused'Access, "a self-linked directory, a strip past the end, over-limit and CCITT");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_JPEG'Access, "JPEG strips and tiles, grey, RGB and YCbCr as the tags say, old-style, near libtiff");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_BigTIFF'Access, "BigTIFF: either byte order, 8-byte offsets, exactly; its hostile files refused");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Orientation'Access, "all eight orientations of a JPEG and a TIFF, turned as PIL turns them");
   end Register_Tests;

   --  A fixture against its expected pixels, exactly.
   procedure Same (Name : String) is
   begin
      S.Assert_Decodes_As (Name, Name & ".rgba");
   end Same;

   procedure Test_Compressions (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Same ("rgb_lzw.tif");
      Same ("rgb_lzw_predictor.tif");
      Same ("rgb_adobe_deflate.tif");
      Same ("rgba_deflate.tif");
      Same ("grey_packbits.tif");
      Same ("grey_predictor_lzw.tif");
      Same ("grey_new_lzw_long.tif");
      Same ("grey_old_lzw.tif");
      Same ("rgb16_lzw.tif");
   end Test_Compressions;

   procedure Test_Photometrics (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Same ("bilevel.tif");
      Same ("grey2.tif");
      Same ("grey4_whiteiszero_mm.tif");
      Same ("grey16_mm.tif");
      Same ("palette8_lzw.tif");
      Same ("mm_palette4_lzw.tif");
      Same ("palette1.tif");
      Same ("cmyk.tif");
      Same ("cmyk_tiles_deflate.tif");
      Same ("grey_alpha_lzw.tif");
      Same ("ycbcr22_deflate.tif");
   end Test_Photometrics;

   procedure Test_Layouts (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert (Imagelib.Detect (S.Read ("rgb_lzw.tif")) = Imagelib.TIFF, "little-endian detected as TIFF");
      Assert (Imagelib.Detect (S.Read ("mm_rgb_tiles_packbits.tif")) = Imagelib.TIFF, "big-endian detected as TIFF");
      Assert (Imagelib.Extent (S.Read ("rgb_lzw.tif"), W, H) and then W = 40 and then H = 30, "its extent");
      Assert (Imagelib.Extent (S.Read ("mm_rgb_tiles_packbits.tif"), W, H) and then W = 37 and then H = 21,
              "a big-endian tiled file's extent");
      Same ("mm_rgb16_planar_deflate_predictor.tif");
      Same ("mm_rgb_tiles_packbits.tif");
      Same ("rgba_tiles_planar_lzw.tif");
      Same ("rgba_associated.tif");
      Same ("rgba_no_extra_tag.tif");
      Same ("rgbx_unspecified.tif");
      Same ("bilevel_fillorder2.tif");
      Same ("bilevel_fillorder2_lzw.tif");
   end Test_Layouts;

   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      --  Every prefix of a fixture decodes without raising, and a refused
      --  one is empty; one shorter than Length - Tail bytes is refused.
      procedure Every_Prefix (Name : String; Tail : Ada.Streams.Stream_Element_Offset) is
         Data : constant Imagelib.Byte_Array := S.Read (Name);
      begin
         for Last in Data'First - 1 .. Data'Last - 1 loop
            declare
               Length : constant Ada.Streams.Stream_Element_Offset := Last - Data'First + 1;
               Result : Imagelib.Image;
               Status : Imagelib.Outcome;
            begin
               Imagelib.Decode (Data (Data'First .. Last), Result, Status);
               if Status /= Imagelib.Decoded then
                  Assert (Result.Width = 0 and then Result.Pixels.Is_Empty, Name & ": a refused prefix is empty");
               end if;
               Assert (Status /= Imagelib.Decoded or else Length >= Data'Length - Tail,
                       Name & " cut to" & Length'Image & " bytes is refused");
            end;
         end loop;
      end Every_Prefix;

      --  Every byte of a fixture changed in turn, two ways: whatever comes
      --  back is a whole image or an empty refusal, never an exception.
      procedure Every_Corruption (Name : String) is
         Original : constant Imagelib.Byte_Array := S.Read (Name);
      begin
         for I in Original'Range loop
            for Mask of Imagelib.Byte_Array'[16#FF#, 16#55#] loop
               declare
                  Data   : Imagelib.Byte_Array := Original;
                  Result : Imagelib.Image;
                  Status : Imagelib.Outcome;
               begin
                  Data (I) := Data (I) xor Mask;
                  Imagelib.Decode (Data, Result, Status);
                  Assert ((Status = Imagelib.Decoded
                           and then Natural (Result.Pixels.Length) = 4 * Result.Width * Result.Height)
                          or else (Status /= Imagelib.Decoded and then Result.Pixels.Is_Empty),
                          Name & " with byte" & I'Image & " changed is an image or a refusal");
               end;
            end loop;
         end loop;
      end Every_Corruption;
   begin
      --  Written with the directory last: only its next-directory link
      --  (4 bytes) may be cut and the image still decode.
      Every_Prefix ("grey_predictor_lzw.tif", 4);
      Every_Prefix ("mm_palette4_lzw.tif", 4);
      Every_Prefix ("rgba_tiles_planar_lzw.tif", 4);
      --  PIL's layout puts the directory first: no prefix may raise.
      Every_Prefix ("grey_packbits.tif", 1_000_000);
      Every_Corruption ("grey_predictor_lzw.tif");
      Every_Corruption ("mm_palette4_lzw.tif");
      Every_Corruption ("rgba_tiles_planar_lzw.tif");
      Every_Corruption ("ycbcr22_deflate.tif");
      Every_Corruption ("mm_rgb16_planar_deflate_predictor.tif");
      --  BigTIFF's next-directory link is 8 bytes.
      Every_Prefix ("bigtiff_rgb_lzw.tif", 8);
      Every_Prefix ("mm_bigtiff_tiles_deflate.tif", 8);
      Every_Prefix ("bigtiff_jpeg_ycbcr420.tif", 8);
      Every_Prefix ("jpeg_ycbcr420_strips.tif", 4);
      Every_Prefix ("mm_jpeg_ycbcr420_tiles.tif", 4);
      Every_Prefix ("old_jpeg_interchange.tif", 4);
      Every_Prefix ("jpeg_rgb.tif", 1_000_000);
      Every_Corruption ("bigtiff_rgb_lzw.tif");
      Every_Corruption ("mm_bigtiff_tiles_deflate.tif");
      Every_Corruption ("bigtiff_rgba_planar_packbits.tif");
      Every_Corruption ("jpeg_ycbcr420_strips.tif");
      Every_Corruption ("mm_jpeg_ycbcr420_tiles.tif");
      Every_Corruption ("jpeg_rgb_ids123.tif");
      Every_Corruption ("old_jpeg_interchange.tif");
      Every_Corruption ("old_jpeg_strip.tif");
      Every_Corruption ("bigtiff_jpeg_ycbcr420.tif");
   end Test_Truncated;

   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Tiny : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Pixels => 100);
      Thin : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Side => 20);
   begin
      --  A directory whose next-directory link points back at itself:
      --  only the first image is read, so the loop is never followed.
      Same ("self_ifd.tif");
      S.Assert_Outcome (S.Read ("strip_past_end.tif"), Imagelib.Malformed, "a strip offset past the end");
      S.Assert_Outcome (S.Read ("rgb_lzw.tif"), Imagelib.Over_Limit, "a TIFF over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("rgb_lzw.tif"), Imagelib.Over_Limit, "a TIFF over the side limit", Thin);
      S.Assert_Outcome (S.Read ("huge_claim.tif"), Imagelib.Malformed, "a few bytes declaring 64 Mpx");
      S.Assert_Outcome (S.Read ("ccitt.tif"), Imagelib.Unsupported, "CCITT Group 4 compression");
      declare
         Data : Imagelib.Byte_Array := S.Read ("self_ifd.tif");
      begin
         --  The header's directory offset pointing past the end of the file.
         Data (Data'First + 4 .. Data'First + 7) := [16#FF#, 16#FF#, 16#FF#, 16#7F#];
         S.Assert_Outcome (Data, Imagelib.Malformed, "a directory past the end");
         --  The header's directory offset pointing into the header itself.
         Data (Data'First + 4 .. Data'First + 7) := [0, 0, 0, 0];
         S.Assert_Outcome (Data, Imagelib.Malformed, "a directory inside the header");
         --  A classic header with BigTIFF's version: its offset size is
         --  not 8.
         Data := S.Read ("self_ifd.tif");
         Data (Data'First + 2) := 43;
         S.Assert_Outcome (Data, Imagelib.Malformed, "a classic header calling itself BigTIFF");
      end;
   end Test_Refused;

   --  JPEG's tolerance: two decoders' IDCTs, chroma upsampling (jpeglib
   --  replicates, libjpeg interpolates) and colour conversions differ.
   procedure Near (Name : String) is
   begin
      S.Assert_Decodes_As (Name, Name & ".rgba", Max_Allowed => 16, Mean_Allowed => 4.0);
   end Near;

   procedure Test_JPEG (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert (Imagelib.Extent (S.Read ("jpeg_ycbcr420_strips.tif"), W, H) and then W = 40 and then H = 30,
              "a JPEG TIFF's extent");
      --  Written by libtiff (through PIL).
      Near ("jpeg_rgb.tif");
      Near ("jpeg_grey.tif");
      Near ("jpeg_ycbcr.tif");
      --  Abbreviated streams and JPEGTables put together as libtiff does.
      Near ("jpeg_ycbcr420_strips.tif");
      Near ("jpeg_ycbcr420_full_last.tif");
      Near ("mm_jpeg_ycbcr420_tiles.tif");
      Near ("jpeg_grey_tiles.tif");
      --  The photometric tag decides, whatever the components are named.
      Near ("jpeg_rgb_ids123.tif");
      Near ("jpeg_ycbcr_ids_rgb.tif");
      --  Old-style: JPEGInterchangeFormat pointing at a whole stream.
      Near ("old_jpeg_interchange.tif");
      --  Old-style with no JPEGInterchangeFormat: each strip a whole stream.
      Near ("old_jpeg_strip.tif");
      declare
         Data : Imagelib.Byte_Array := S.Read ("old_jpeg_strip.tif");
      begin
         --  A strip that is no whole stream (its SOI, at byte 8, gone):
         --  old-style JPEG's bare tables and entropy-coded data.
         Data (Data'First + 8) := 0;
         S.Assert_Outcome (Data, Imagelib.Unsupported, "old-style JPEG strips that are no whole streams");
      end;
      --  A few hundred bytes cannot be 64 Mpx: refused before allocating.
      S.Assert_Outcome (S.Read ("jpeg_huge_claim.tif"), Imagelib.Malformed, "a JPEG strip declaring 64 Mpx");
      S.Assert_Outcome
        (S.Read ("jpeg_rgb.tif"), Imagelib.Over_Limit, "a JPEG TIFF over the pixel limit",
         (Imagelib.Default_Limits with delta Max_Source_Pixels => 100));
      --  Without its tables, an abbreviated stream is no JPEG.
      declare
         Data : Imagelib.Byte_Array := S.Read ("jpeg_ycbcr420_strips.tif");
      begin
         --  The tables stream begins with SOI and a DQT: break its DQT.
         for I in Data'First .. Data'Last - 3 loop
            if Data (I) = 16#FF# and then Data (I + 1) = 16#D8# and then Data (I + 2) = 16#FF#
              and then Data (I + 3) = 16#DB#
            then
               Data (I + 3) := 16#FE#;  --  a comment, so the tables hold none
               exit;
            end if;
         end loop;
         S.Assert_Outcome (Data, Imagelib.Malformed, "a JPEG strip without its tables");
      end;
   end Test_JPEG;

   procedure Test_BigTIFF (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
      Tiny : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Pixels => 100);
   begin
      Assert (Imagelib.Detect (S.Read ("bigtiff_rgb_lzw.tif")) = Imagelib.TIFF, "little-endian BigTIFF detected");
      Assert (Imagelib.Detect (S.Read ("mm_bigtiff_tiles_deflate.tif")) = Imagelib.TIFF, "big-endian BigTIFF detected");
      Assert (Imagelib.Extent (S.Read ("mm_bigtiff_tiles_deflate.tif"), W, H) and then W = 37 and then H = 21,
              "a big-endian BigTIFF's extent");
      Same ("bigtiff_rgb_lzw.tif");
      Same ("mm_bigtiff_tiles_deflate.tif");
      Same ("bigtiff_rgba_planar_packbits.tif");
      Near ("bigtiff_jpeg_ycbcr420.tif");
      S.Assert_Outcome (S.Read ("bigtiff_strip_past_end.tif"), Imagelib.Malformed, "a BigTIFF strip past the end");
      S.Assert_Outcome (S.Read ("bigtiff_huge_count.tif"), Imagelib.Malformed, "2 ** 64 - 1 strip offsets");
      S.Assert_Outcome (S.Read ("bigtiff_huge_claim.tif"), Imagelib.Malformed, "a few BigTIFF bytes declaring 64 Mpx");
      S.Assert_Outcome (S.Read ("bigtiff_rgb_lzw.tif"), Imagelib.Over_Limit, "a BigTIFF over the pixel limit", Tiny);
      declare
         Data : Imagelib.Byte_Array := S.Read ("bigtiff_rgb_lzw.tif");
      begin
         --  The header's 8-byte directory offset past the end, and past
         --  any 64-bit sum.
         Data (Data'First + 8 .. Data'First + 15) := [others => 16#FF#];
         S.Assert_Outcome (Data, Imagelib.Malformed, "a BigTIFF directory past the end");
         Data (Data'First + 8 .. Data'First + 15) := [others => 0];
         S.Assert_Outcome (Data, Imagelib.Malformed, "a BigTIFF directory inside the header");
         --  An offset size other than 8.
         Data := S.Read ("bigtiff_rgb_lzw.tif");
         Data (Data'First + 4) := 4;
         S.Assert_Outcome (Data, Imagelib.Malformed, "a BigTIFF with 4-byte offsets");
      end;
   end Test_BigTIFF;

   procedure Test_Orientation (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Kind in 1 .. 2 loop
         for N in 1 .. 8 loop
            declare
               Name     : constant String :=
                 "orient" & Character'Val (Character'Pos ('0') + N) & (if Kind = 1 then ".jpg" else ".tif");
               Stored   : constant String := "orient1" & (if Kind = 1 then ".jpg" else ".tif");
               Data     : constant Imagelib.Byte_Array := S.Read (Name);
               Upright  : constant Imagelib.Image := S.Expected (Name & ".rgba");
               W, H     : Natural;
               Img, Ref : Imagelib.Image;
               Status   : Imagelib.Outcome;
            begin
               --  Turned as PIL turns it, a TIFF exactly.
               if Kind = 1 then
                  S.Assert_Decodes_As (Name, Name & ".rgba", Max_Allowed => 16, Mean_Allowed => 4.0);
               else
                  S.Assert_Decodes_As (Name, Name & ".rgba");
               end if;
               --  The extent is the upright size, or the stored one.
               Assert (Imagelib.Extent (Data, W, H) and then W = Upright.Width and then H = Upright.Height,
                       Name & ": its extent is the upright size");
               Assert (Imagelib.Extent (Data, W, H, Orient => False) and then W = 12 and then H = 7,
                       Name & ": its stored extent");
               --  Not oriented, the pixels as stored: orient1's.
               Imagelib.Decode (Data, Img, Status, Orient => False);
               Imagelib.Decode (S.Read (Stored), Ref, Status);
               Assert (Status = Imagelib.Decoded and then S.Max_Difference (Img, Ref) = 0,
                       Name & ": Orient => False gives the stored pixels");
               --  Fitted after turning: the upright image's fit.
               Imagelib.Decode (Data, Img, Status, Max_Side => 5);
               Imagelib.Decode (Data, Ref, Status);
               declare
                  Fit_W, Fit_H : Positive;
               begin
                  Imagelib.Fit (Ref.Width, Ref.Height, 5, Fit_W, Fit_H);
                  Assert (S.Max_Difference (Img, Imagelib.Scale (Ref, Fit_W, Fit_H)) = 0,
                          Name & ": fitted once turned upright");
               end;
            end;
         end loop;
      end loop;
   end Test_Orientation;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.TIFF;
