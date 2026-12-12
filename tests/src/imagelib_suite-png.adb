with Ada.Streams;

with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib_Test_Support;

--  PNG against pixels decoded independently (tests/make_raster_fixtures.py:
--  PIL's, or for 16-bit channels, which PIL truncates, the samples written
--  reduced by rounding), exactly.
package body Imagelib_Suite.PNG is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Imagelib.Outcome;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   package S renames Imagelib_Test_Support;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib PNG"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_Types (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Transparency (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Interlaced (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Extent (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Types'Access, "every colour type and bit depth decodes exactly");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Transparency'Access, "tRNS on grey, RGB and palette images, and a short palette");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Interlaced'Access, "Adam7 at every type and depth, with empty passes");
      AUnit.Test_Cases.Registration.Register_Routine (T, Test_Extent'Access, "the extent comes from IHDR");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Truncated'Access, "every truncation is refused, never raises");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refused'Access, "bad CRCs, an unknown critical chunk and a header over the limits are refused");
   end Register_Tests;

   --  A colour type with a bit depth it allows.
   type Kind is record
      Colour : Natural;
      Depth  : Natural;
   end record;

   Kinds : constant array (Positive range <>) of Kind :=
     [(0, 1), (0, 2), (0, 4), (0, 8), (0, 16), (2, 8), (2, 16), (3, 1), (3, 2), (3, 4), (3, 8),
      (4, 8), (4, 16), (6, 8), (6, 16)];

   --  A number without Ada's leading blank.
   function Text (N : Natural) return String is
      Image : constant String := N'Image;
   begin
      return Image (Image'First + 1 .. Image'Last);
   end Text;

   function Fixture (K : Kind; Suffix : String) return String is
     ("png_c" & Text (K.Colour) & "_d" & Text (K.Depth) & Suffix & ".png");

   procedure Same (Name : String) is
   begin
      S.Assert_Decodes_As (Name, Name & ".rgba");
   end Same;

   procedure Test_Types (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for K of Kinds loop
         Same (Fixture (K, ""));
      end loop;
   end Test_Types;

   procedure Test_Transparency (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for K of Kinds loop
         if K.Colour in 0 | 2 | 3 then
            Same (Fixture (K, "_trns"));
         end if;
      end loop;
      Same ("png_short_palette.png");
   end Test_Transparency;

   procedure Test_Interlaced (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for K of Kinds loop
         Same (Fixture (K, "_adam7"));
      end loop;
      Same ("png_adam7_1x1.png");
      Same ("png_adam7_3x2.png");
   end Test_Interlaced;

   procedure Test_Extent (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Data : constant Imagelib.Byte_Array := S.Read ("png_c6_d16.png");
      W, H : Natural;
   begin
      Assert (Imagelib.Detect (Data) = Imagelib.PNG, "detected as PNG");
      Assert (Imagelib.Extent (Data, W, H) and then W = 13 and then H = 11, "its extent");
      Assert (Imagelib.Extent (Data (Data'First .. Data'First + 32), W, H) and then W = 13,
              "the extent from IHDR alone");
      Assert (not Imagelib.Extent (Data (Data'First .. Data'First + 20), W, H), "no extent from half a header");
   end Test_Extent;

   --  Every prefix of a fixture, decoded: refused (a PNG ends with IEND), and
   --  no exception.
   procedure Check_Prefixes (Name : String) is
      Data : constant Imagelib.Byte_Array := S.Read (Name);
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
            Assert (Status /= Imagelib.Decoded and then Result.Pixels.Is_Empty,
                    Name & " cut to" & Last'Image & " bytes is refused");
         end;
      end loop;
   end Check_Prefixes;

   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Check_Prefixes ("png_c3_d2_trns.png");
      Check_Prefixes ("png_adam7_3x2.png");
      Check_Prefixes ("png_c0_d16.png");
   end Test_Truncated;

   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Good : constant Imagelib.Byte_Array := S.Read ("png_c2_d8.png");
      Data : Imagelib.Byte_Array := Good;
   begin
      --  IHDR's CRC, the gAMA chunk's after it, and the gAMA data under it.
      Data (Data'First + 29) := Data (Data'First + 29) xor 1;
      S.Assert_Outcome (Data, Imagelib.Malformed, "a bad IHDR CRC");
      Data := Good;
      Data (Data'First + 45) := Data (Data'First + 45) xor 16#40#;
      S.Assert_Outcome (Data, Imagelib.Malformed, "a bad CRC on an ancillary chunk");
      Data := Good;
      Data (Data'First + 42) := Data (Data'First + 42) xor 16#80#;
      S.Assert_Outcome (Data, Imagelib.Malformed, "ancillary data under a CRC it no longer matches");
      --  The last IDAT byte, the zlib stream's checksum.
      Data := Good;
      Data (Data'Last - 16) := Data (Data'Last - 16) xor 1;
      S.Assert_Outcome (Data, Imagelib.Malformed, "a bad IDAT CRC");

      S.Assert_Outcome
        (S.Read ("png_unknown_critical.png"), Imagelib.Unsupported, "an unknown critical chunk");
      S.Assert_Outcome
        (Good, Imagelib.Over_Limit, "a PNG over the pixel limit",
         (Imagelib.Default_Limits with delta Max_Source_Pixels => 100));
      S.Assert_Outcome
        (Good, Imagelib.Over_Limit, "a PNG over the side limit",
         (Imagelib.Default_Limits with delta Max_Source_Side => 12));
   end Test_Refused;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.PNG;
