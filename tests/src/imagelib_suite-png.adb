with Ada.Streams;
with Ada.Unchecked_Deallocation;

with GNAT.CRC32;

with AUnit.Assertions;
with AUnit.Test_Cases;

with Zlib;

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
   use type Zlib.Status_Code;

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
   procedure Test_Large (T : in out AUnit.Test_Cases.Test_Case'Class);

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
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Large'Access, "a large image, every filter and Deflate block kind, exactly; a byte off is refused");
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

   ---------------------------------------------------------------------------
   --  A large image, made here
   ---------------------------------------------------------------------------

   type Byte_Array_Access is access Imagelib.Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Imagelib.Byte_Array, Byte_Array_Access);

   type Zlib_Access is access Zlib.Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Zlib.Byte_Array, Zlib_Access);

   Large_Width  : constant := 640;
   Large_Height : constant := 480;

   --  Channel C of pixel X, Y: smooth gradients, a fine pattern, and alpha
   --  in bands, so that every filter has work and matches are both short
   --  and long.
   function Pixel (X, Y, C : Natural) return Ada.Streams.Stream_Element is
     (Ada.Streams.Stream_Element
        ((case C is
             when 0 => X * 255 / (Large_Width - 1),
             when 1 => X * 7 + Y * 13 + (X / 5) * (Y / 3),
             when 2 => (X * Y / 7 + Y) mod 251,
             when others => (if (X / 40 + Y / 30) mod 3 = 0 then 255 else (X + 2 * Y) mod 256)) mod 256));

   --  The Paeth predictor.
   function Paeth (A, B, C : Integer) return Integer is
      P  : constant Integer := A + B - C;
      PA : constant Integer := abs (P - A);
      PB : constant Integer := abs (P - B);
      PC : constant Integer := abs (P - C);
   begin
      return (if PA <= PB and then PA <= PC then A elsif PB <= PC then B else C);
   end Paeth;

   --  The image's scanlines, row Y filtered with filter Y mod 5, Extra
   --  bytes of zeros after them (a negative Extra drops bytes instead).
   function Scanlines (Extra : Integer) return Zlib_Access is
      Stride : constant Natural := 1 + 4 * Large_Width;
      Result : constant Zlib_Access := new Zlib.Byte_Array (0 .. Stride * Large_Height + Extra - 1);

      function Raw (X, Y, C : Integer) return Integer is
        (if X < 0 or else Y < 0 then 0 else Integer (Pixel (X, Y, C)));
   begin
      Result.all := [others => 0];
      for Y in 0 .. Large_Height - 1 loop
         declare
            Filter : constant Natural := Y mod 5;
         begin
            if Y * Stride <= Result'Last then
               Result (Y * Stride) := Zlib.Byte (Filter);
            end if;
            for X in 0 .. Large_Width - 1 loop
               for C in 0 .. 3 loop
                  declare
                     A         : constant Integer := Raw (X - 1, Y, C);
                     B         : constant Integer := Raw (X, Y - 1, C);
                     Corner    : constant Integer := Raw (X - 1, Y - 1, C);
                     Predicted : constant Integer :=
                       (case Filter is
                           when 0 => 0,
                           when 1 => A,
                           when 2 => B,
                           when 3 => (A + B) / 2,
                           when others => Paeth (A, B, Corner));
                     At_Byte   : constant Natural := Y * Stride + 1 + 4 * X + C;
                  begin
                     if At_Byte <= Result'Last then
                        Result (At_Byte) := Zlib.Byte ((Raw (X, Y, C) - Predicted) mod 256);
                     end if;
                  end;
               end loop;
            end loop;
         end;
      end loop;
      return Result;
   end Scanlines;

   type Natural_List is array (Positive range <>) of Natural;

   --  How the scanlines are compressed.
   type Block_Kind is (Dynamic, Fixed, Stored);

   --  The image as a PNG: its compressed scanlines in IDAT chunks of at
   --  most 8 KiB.
   function Large_PNG (Extra : Integer; Blocks : Block_Kind) return Byte_Array_Access is
      --  Plain compressed in Blocks.
      function Compress (Plain : Zlib.Byte_Array) return Zlib_Access is
         Status : Zlib.Status_Code;
         Result : Zlib_Access;
      begin
         case Blocks is
            when Dynamic => Result := new Zlib.Byte_Array'(Zlib.Deflate_Dynamic (Plain, Status));
            when Fixed   => Result := new Zlib.Byte_Array'(Zlib.Deflate_Fixed (Plain, Status));
            when Stored  => Result := new Zlib.Byte_Array'(Zlib.Deflate_Stored (Plain, Status));
         end case;
         Assert (Status = Zlib.Ok, "the scanlines compressed");
         return Result;
      end Compress;

      Plain  : Zlib_Access := Scanlines (Extra);
      Packed : Zlib_Access := Compress (Plain.all);
      Piece  : constant := 8_192;
      Pieces : constant Natural := (Packed'Length + Piece - 1) / Piece;
      Result : constant Byte_Array_Access :=
        new Imagelib.Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (8 + 25 + 12 * Pieces + Packed'Length + 12));
      Next   : Ada.Streams.Stream_Element_Offset := 1;

      procedure Put (Value : Natural) is
      begin
         Result (Next) := Ada.Streams.Stream_Element (Value);
         Next := Next + 1;
      end Put;

      procedure Put_32 (Value : Long_Long_Integer) is
      begin
         Put (Natural (Value / 2 ** 24));
         Put (Natural (Value / 2 ** 16 mod 256));
         Put (Natural (Value / 2 ** 8 mod 256));
         Put (Natural (Value mod 256));
      end Put_32;

      --  A chunk: its length, type and data (already in Result from
      --  From), and the CRC of its type and data.
      procedure Close_Chunk (From : Ada.Streams.Stream_Element_Offset) is
         Sum : GNAT.CRC32.CRC32;
      begin
         GNAT.CRC32.Initialize (Sum);
         GNAT.CRC32.Update (Sum, Result (From .. Next - 1));
         Put_32 (Long_Long_Integer (GNAT.CRC32.Get_Value (Sum)));
      end Close_Chunk;

      procedure Open_Chunk (Length : Natural; Kind : String; From : out Ada.Streams.Stream_Element_Offset) is
      begin
         Put_32 (Long_Long_Integer (Length));
         From := Next;
         for C of Kind loop
            Put (Character'Pos (C));
         end loop;
      end Open_Chunk;

      From : Ada.Streams.Stream_Element_Offset;
   begin
      for B of Natural_List'[16#89#, 16#50#, 16#4E#, 16#47#, 16#0D#, 16#0A#, 16#1A#, 16#0A#] loop
         Put (B);
      end loop;
      Open_Chunk (13, "IHDR", From);
      Put_32 (Large_Width);
      Put_32 (Large_Height);
      --  Eight bits, RGBA, Deflate, filter method 0, not interlaced.
      for B of Natural_List'[8, 6, 0, 0, 0] loop
         Put (B);
      end loop;
      Close_Chunk (From);
      for P in 0 .. Pieces - 1 loop
         declare
            First : constant Natural := Packed'First + P * Piece;
            Last  : constant Natural := Natural'Min (Packed'Last, First + Piece - 1);
         begin
            Open_Chunk (Last - First + 1, "IDAT", From);
            for I in First .. Last loop
               Put (Natural (Packed (I)));
            end loop;
            Close_Chunk (From);
         end;
      end loop;
      Open_Chunk (0, "IEND", From);
      Close_Chunk (From);
      Free (Plain);
      Free (Packed);
      return Result;
   end Large_PNG;

   procedure Test_Large (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      for Blocks in Block_Kind loop
         for Extra in -1 .. 1 loop
            declare
               Data   : Byte_Array_Access := Large_PNG (Extra, Blocks);
               Result : Imagelib.Image;
               Status : Imagelib.Outcome;
               Label  : constant String := Blocks'Image & Extra'Image;
            begin
               Imagelib.Decode (Data.all, Result, Status);
               Free (Data);
               if Extra /= 0 then
                  --  A stream a byte short or a byte long of the image.
                  Assert (Status = Imagelib.Malformed and then Result.Pixels.Is_Empty, Label & ": refused");
               else
                  Assert (Status = Imagelib.Decoded, Label & ": decoded");
                  Assert (Result.Width = Large_Width and then Result.Height = Large_Height, Label & ": its size");
                  Assert (Natural (Result.Pixels.Length) = 4 * Large_Width * Large_Height, Label & ": its bytes");
                  declare
                     Wrong : Natural := 0;
                  begin
                     for Y in 0 .. Large_Height - 1 loop
                        for X in 0 .. Large_Width - 1 loop
                           for C in 0 .. 3 loop
                              if Result.Pixels (4 * (Y * Large_Width + X) + C) /= Pixel (X, Y, C) then
                                 Wrong := Wrong + 1;
                              end if;
                           end loop;
                        end loop;
                     end loop;
                     Assert (Wrong = 0, Label & ":" & Wrong'Image & " bytes differ");
                  end;
               end if;
            end;
         end loop;
      end loop;
   end Test_Large;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.PNG;
