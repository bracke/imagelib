with Ada.Streams;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib_Test_Support;

--  TIFF against PIL's pixels (fixtures from tests/make_tiff_fixtures.py),
--  and hostile files refused without an exception.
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
         --  BigTIFF's signature is not detected as TIFF at all.
         Data := S.Read ("self_ifd.tif");
         Data (Data'First + 2) := 43;
         S.Assert_Outcome (Data, Imagelib.Unknown_Format, "BigTIFF");
      end;
   end Test_Refused;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.TIFF;
