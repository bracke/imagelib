with Ada.Streams;

with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib_Test_Support;

--  BMP, ICO and CUR, PNM and PAM, and XPM, against pixels decoded
--  independently (tests/make_raster_fixtures.py: PIL's, ImageMagick's, or
--  the samples written where both decode differently), exactly.
package body Imagelib_Suite.Small_Formats is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Imagelib.Outcome;
   use type Ada.Streams.Stream_Element_Offset;

   package S renames Imagelib_Test_Support;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is
     (AUnit.Format ("imagelib BMP, ICO, PNM and XPM"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_BMP (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_ICO (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_PNM (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_XPM (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Extent (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_BMP'Access, "BMP: 1 to 32 bits, RLE4 and RLE8, BITFIELDS, core to V5 headers, top-down");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_ICO'Access, "ICO and CUR: the largest, deepest entry, a DIB with its mask or a PNG");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_PNM'Access, "PNM P1 to P6 at maxvals 100, 255 and 65535, and PAM's tuple types");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_XPM'Access, "XPM: hex colours, X11 names, None, key preference, two characters a pixel");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Extent'Access, "each format's extent comes from its header");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Truncated'Access, "every truncation is refused or decodes at the right size, never raises");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refused'Access, "headers over the limits, and broken headers, are refused");
   end Register_Tests;

   procedure Same (Name : String) is
   begin
      S.Assert_Decodes_As (Name, Name & ".rgba");
   end Same;

   procedure Test_BMP (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert (Imagelib.Detect (S.Read ("bmp_8.bmp")) = Imagelib.BMP, "detected as BMP");
      Same ("bmp_1.bmp");
      Same ("bmp_core_1.bmp");
      Same ("bmp_4.bmp");
      Same ("bmp_8.bmp");
      Same ("bmp_24.bmp");
      Same ("bmp_24_topdown.bmp");
      Same ("bmp_32.bmp");
      Same ("bmp_32_alpha.bmp");
      Same ("bmp_16_555.bmp");
      Same ("bmp_16_565.bmp");
      Same ("bmp_v4_bitfields.bmp");
      Same ("bmp_v5_alpha.bmp");
      Same ("bmp_rle8.bmp");
      Same ("bmp_rle4.bmp");
      declare
         Data : Imagelib.Byte_Array := S.Read ("bmp_16_565.bmp");
      begin
         --  The blue mask, after the 40-byte header, emptied: blue is 0.
         Data (Data'First + 62 .. Data'First + 65) := [others => 0];
         S.Assert_Outcome (Data, Imagelib.Decoded, "a BITFIELDS image with an empty mask");
      end;
   end Test_BMP;

   procedure Test_ICO (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert (Imagelib.Detect (S.Read ("ico_png.ico")) = Imagelib.ICO, "detected as ICO");
      Assert (Imagelib.Detect (S.Read ("cur_dib.cur")) = Imagelib.ICO, "a cursor detected as ICO");
      Same ("ico_dib_mask.ico");
      Same ("ico_dib_alpha.ico");
      Same ("ico_png.ico");
      Same ("cur_dib.cur");
   end Test_ICO;

   procedure Test_PNM (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert (Imagelib.Detect (S.Read ("pam_rgb.pam")) = Imagelib.PNM, "PAM detected as PNM");
      Same ("pnm_p1.pbm");
      Same ("pnm_p4.pbm");
      Same ("pnm_p2.pgm");
      Same ("pnm_p3.ppm");
      Same ("pnm_p5.pgm");
      Same ("pnm_p6.ppm");
      Same ("pnm_p2_100.pgm");
      Same ("pnm_p3_100.ppm");
      Same ("pnm_p5_100.pgm");
      Same ("pnm_p6_100.ppm");
      Same ("pnm_p2_65535.pgm");
      Same ("pnm_p3_65535.ppm");
      Same ("pnm_p5_65535.pgm");
      Same ("pnm_p6_65535.ppm");
      Same ("pam_bw.pam");
      Same ("pam_bw_alpha.pam");
      Same ("pam_grey.pam");
      Same ("pam_grey_alpha.pam");
      Same ("pam_rgb.pam");
      Same ("pam_rgb_alpha.pam");
   end Test_PNM;

   procedure Test_XPM (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert (Imagelib.Detect (S.Read ("xpm_names.xpm")) = Imagelib.XPM, "detected as XPM");
      Same ("xpm_hex.xpm");
      Same ("xpm_names.xpm");
      Same ("xpm_cpp2.xpm");
   end Test_XPM;

   procedure Check_Extent (Name : String; Width, Height : Natural) is
      W, H : Natural;
   begin
      Assert (Imagelib.Extent (S.Read (Name), W, H) and then W = Width and then H = Height,
              Name & "'s extent is" & Width'Image & " x" & Height'Image);
   end Check_Extent;

   procedure Test_Extent (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Extent ("bmp_24_topdown.bmp", 11, 7);
      Check_Extent ("bmp_core_1.bmp", 11, 7);
      Check_Extent ("ico_dib_mask.ico", 20, 20);
      Check_Extent ("ico_png.ico", 24, 24);
      Check_Extent ("pnm_p1.pbm", 9, 5);
      Check_Extent ("pnm_p6_65535.ppm", 9, 5);
      Check_Extent ("pam_rgb_alpha.pam", 9, 5);
      Check_Extent ("xpm_names.xpm", 10, 7);
   end Test_Extent;

   --  Every prefix of a fixture, decoded: no exception, and nothing decoded
   --  at a size other than the whole image's (a truncated plain PNM or a
   --  BMP short of its padding can still be the whole image).
   procedure Check_Prefixes (Name : String) is
      Data : constant Imagelib.Byte_Array := S.Read (Name);
      Want : constant Imagelib.Image := S.Expected (Name & ".rgba");
   begin
      for Last in Data'First - 1 .. Data'Last - 1 loop
         declare
            Result : Imagelib.Image;
            Status : Imagelib.Outcome;
            Raised : Boolean := False;
         begin
            begin
               Imagelib.Decode (Data (Data'First .. Last), Result, Status);
            exception
               when others =>
                  Raised := True;
            end;
            Assert (not Raised, Name & " cut to" & Last'Image & " bytes raised");
            if Status = Imagelib.Decoded then
               Assert (Result.Width = Want.Width and then Result.Height = Want.Height
                       and then Natural (Result.Pixels.Length) = 4 * Want.Width * Want.Height,
                       Name & " cut to" & Last'Image & " bytes decodes at its size");
            else
               Assert (Result.Pixels.Is_Empty, Name & " cut to" & Last'Image & " bytes is empty");
            end if;
         end;
      end loop;
   end Check_Prefixes;

   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Prefixes ("bmp_8.bmp");
      Check_Prefixes ("bmp_rle4.bmp");
      Check_Prefixes ("bmp_v5_alpha.bmp");
      Check_Prefixes ("ico_dib_mask.ico");
      Check_Prefixes ("ico_png.ico");
      Check_Prefixes ("pnm_p3.ppm");
      Check_Prefixes ("pnm_p6_65535.ppm");
      Check_Prefixes ("pam_rgb_alpha.pam");
      Check_Prefixes ("xpm_cpp2.xpm");
      Check_Prefixes ("xpm_names.xpm");
   end Test_Truncated;

   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Tiny : constant Imagelib.Limits := (Imagelib.Default_Limits with delta Max_Source_Pixels => 40);
      BMP  : Imagelib.Byte_Array := S.Read ("bmp_24.bmp");
   begin
      S.Assert_Outcome (BMP, Imagelib.Over_Limit, "a BMP over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("ico_dib_mask.ico"), Imagelib.Over_Limit, "an ICO over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("ico_png.ico"), Imagelib.Over_Limit, "an ICO's PNG over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("pnm_p5.pgm"), Imagelib.Over_Limit, "a PGM over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("pam_rgb.pam"), Imagelib.Over_Limit, "a PAM over the pixel limit", Tiny);
      S.Assert_Outcome (S.Read ("xpm_cpp2.xpm"), Imagelib.Over_Limit, "an XPM over the pixel limit", Tiny);
      S.Assert_Outcome
        (S.Read ("bmp_8.bmp"), Imagelib.Over_Limit, "a BMP over the side limit",
         (Imagelib.Default_Limits with delta Max_Source_Side => 10));

      --  A width of 2^31 - 1 and a height of 2^31 - 1: refused from the
      --  header, nothing allocated.
      BMP (BMP'First + 18 .. BMP'First + 25) := [16#FF#, 16#FF#, 16#FF#, 16#7F#, 16#FF#, 16#FF#, 16#FF#, 16#7F#];
      S.Assert_Outcome (BMP, Imagelib.Over_Limit, "a BMP declaring 2^31 - 1 squared");
      S.Assert_Outcome
        (Imagelib.Byte_Array'[for C of String'("P6 99999 99999 255 ") => Character'Pos (C)],
         Imagelib.Over_Limit, "a PPM declaring 99999 squared");
      S.Assert_Outcome
        (Imagelib.Byte_Array'[for C of String'("P6 3 2 70000 ") => Character'Pos (C)],
         Imagelib.Malformed, "a maxval past 65535");
      S.Assert_Outcome
        (Imagelib.Byte_Array'[for C of String'("P7 WIDTH 1 HEIGHT 1 DEPTH 4 MAXVAL 255 TUPLTYPE CMYK ENDHDR" & ASCII.LF
                                               & "abcd") => Character'Pos (C)],
         Imagelib.Unsupported, "a PAM of CMYK tuples");
      S.Assert_Outcome
        (Imagelib.Byte_Array'[for C of String'("/* XPM */ ""1 1 1 1"", "". c #12345"", "".""")
                              => Character'Pos (C)],
         Imagelib.Malformed, "an XPM colour of five digits");
      S.Assert_Outcome
        (Imagelib.Byte_Array'[for C of String'("/* XPM */ ""1 1 1 1"", "". c no such colour"", "".""")
                              => Character'Pos (C)],
         Imagelib.Malformed, "an XPM colour with no name");
      S.Assert_Outcome
        (Imagelib.Byte_Array'[for C of String'("/* XPM */ ""1 1 1 1"", "". c Light Sea Green"", ""x""")
                              => Character'Pos (C)],
         Imagelib.Malformed, "an XPM pixel of no colour");
   end Test_Refused;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.Small_Formats;
