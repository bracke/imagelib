with Ada.Streams;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;
with Imagelib.Encoding;

--  Writing: a PNG decodes back to the pixels written, an .ico is read back
--  by the ICO decoder, and an .icns has the layout macOS reads.
package body Imagelib_Suite.Encoding is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Imagelib.Outcome;
   use type Imagelib.Byte;
   use type Imagelib.Byte_Vectors.Vector;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element_Array;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib encoding"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_PNG (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_ICO (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_ICNS (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Program_Icons (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_PNG'Access, "a PNG written decodes back to exactly its pixels");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_ICO'Access, "an .ico of PNGs is read back by the ICO decoder");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_ICNS'Access, "an .icns holds each size as its 1x and 2x types");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Program_Icons'Access, "one SVG, not square, gives a program's .ico and .icns at every size");
   end Register_Tests;

   --  A Side x Side image whose every byte differs from its neighbours',
   --  translucent pixels included.
   function Pattern (Side : Positive) return Imagelib.Image is
      Result : Imagelib.Image := Imagelib.Blank (Side, Side);
   begin
      for I in 0 .. 4 * Side * Side - 1 loop
         Result.Pixels.Replace_Element (I, Imagelib.Byte ((I * 37 + I / 7) mod 256));
      end loop;
      return Result;
   end Pattern;

   function Square_SVG return Imagelib.Byte_Array is
      Text : constant String :=
        "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 8 8'>"
        & "<rect width='8' height='8' fill='#2f8ee5'/></svg>";
      Result : Imagelib.Byte_Array (1 .. Text'Length);
   begin
      for I in Text'Range loop
         Result (Ada.Streams.Stream_Element_Offset (I - Text'First + 1)) := Character'Pos (Text (I));
      end loop;
      return Result;
   end Square_SVG;

   procedure Test_PNG (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      type Side_List is array (Positive range <>) of Positive;
   begin
      for Side of Side_List'[1, 3, 17, 64] loop
         declare
            Source : constant Imagelib.Image := Pattern (Side);
            PNG    : constant Imagelib.Byte_Array := Imagelib.Encoding.To_PNG (Source);
            Back   : Imagelib.Image;
            Status : Imagelib.Outcome;
         begin
            Assert (Imagelib.Detect (PNG) = Imagelib.PNG, "a PNG by its signature");
            Imagelib.Decode (PNG, Back, Status);
            Assert (Status = Imagelib.Decoded, "the PNG decodes:" & Side'Image & " " & Status'Image);
            Assert (Back.Width = Side and then Back.Height = Side, "at its size");
            Assert (Back.Pixels = Source.Pixels, "to exactly the pixels written, side" & Side'Image);
         end;
      end loop;
   end Test_PNG;

   procedure Test_ICO (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Big : Imagelib.Image;
      Ok  : Imagelib.Outcome;
   begin
      Imagelib.Decode (Square_SVG, Big, Ok, Max_Side => 256, Upscale => True);
      Assert (Ok = Imagelib.Decoded and then Big.Width = 256, "the SVG is drawn at 256");
      declare
         ICO    : constant Imagelib.Byte_Array :=
           Imagelib.Encoding.To_ICO ([Pattern (16), Pattern (32), Big]);
         Back   : Imagelib.Image;
         Status : Imagelib.Outcome;
      begin
         Assert (ICO (1 .. 6) = [0, 0, 1, 0, 3, 0], "an icon directory of three");
         Assert (ICO (7) = 16 and then ICO (23) = 32 and then ICO (39) = 0, "sides 16, 32 and 256 (as 0)");
         Assert (Imagelib.Detect (ICO) = Imagelib.ICO, "an ICO by its signature");
         Imagelib.Decode (ICO, Back, Status);
         Assert (Status = Imagelib.Decoded, "the ICO decoder reads it: " & Status'Image);
         Assert (Back.Width = 256 and then Back.Pixels = Big.Pixels, "its largest image, unchanged");
      end;
   end Test_ICO;

   procedure Test_ICNS (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      ICNS : constant Imagelib.Byte_Array :=
        Imagelib.Encoding.To_ICNS ([Pattern (16), Pattern (32), Pattern (20)]);
      function Kind_At (At_Byte : Ada.Streams.Stream_Element_Offset) return String is
        ([for I in 1 .. 4 => Character'Val (ICNS (At_Byte + Ada.Streams.Stream_Element_Offset (I - 1)))]);
      function Size_At (At_Byte : Ada.Streams.Stream_Element_Offset) return Natural is
        (Natural (ICNS (At_Byte)) * 2**24 + Natural (ICNS (At_Byte + 1)) * 2**16
         + Natural (ICNS (At_Byte + 2)) * 2**8 + Natural (ICNS (At_Byte + 3)));
      At_Byte : Ada.Streams.Stream_Element_Offset := 9;
      Kinds   : String (1 .. 12);
      Last    : Natural := 0;
   begin
      Assert (Kind_At (1) = "icns", "the icns signature");
      Assert (Size_At (5) = ICNS'Length, "the file's length in its header");
      while At_Byte <= ICNS'Last loop
         Kinds (Last + 1 .. Last + 4) := Kind_At (At_Byte);
         Last := Last + 4;
         declare
            Entry_Bytes : constant Imagelib.Byte_Array :=
              ICNS (At_Byte + 8 .. At_Byte + Ada.Streams.Stream_Element_Offset (Size_At (At_Byte + 4)) - 1);
         begin
            Assert (Imagelib.Detect (Entry_Bytes) = Imagelib.PNG, "each entry is a PNG");
         end;
         At_Byte := At_Byte + Ada.Streams.Stream_Element_Offset (Size_At (At_Byte + 4));
      end loop;
      Assert (At_Byte = ICNS'Last + 1, "the entries end with the file");
      Assert (Kinds (1 .. Last) = "icp4icp5ic11", "16 as icp4, 32 as icp5 and 16@2x; side 20 left out: "
              & Kinds (1 .. Last));
   end Test_ICNS;

   procedure Test_Program_Icons (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Text : constant String :=
        "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 8'>"
        & "<rect width='16' height='8' fill='#2f8ee5'/></svg>";
      SVG  : Imagelib.Byte_Array (1 .. Text'Length);
   begin
      for I in Text'Range loop
         SVG (Ada.Streams.Stream_Element_Offset (I - Text'First + 1)) := Character'Pos (Text (I));
      end loop;
      declare
         ICO    : constant Imagelib.Byte_Array := Imagelib.Encoding.Windows_Icon (SVG);
         ICNS   : constant Imagelib.Byte_Array := Imagelib.Encoding.Mac_Icon (SVG);
         Back   : Imagelib.Image;
         Status : Imagelib.Outcome;
      begin
         Assert (ICO (5) = 10, "ten sizes in the .ico");
         Imagelib.Decode (ICO, Back, Status);
         Assert (Status = Imagelib.Decoded and then Back.Width = 256 and then Back.Height = 256,
                 "the largest is 256 square");
         Assert (Back.Pixels.Element (3) = 0 and then Back.Pixels.Element (4 * 128 * 256 + 3) = 255,
                 "a wide drawing is centred: transparent above, opaque across the middle");
         Assert (Character'Val (ICNS (1)) = 'i' and then ICNS'Length > 10_000, "an .icns of every size");
      end;
      begin
         declare
            Unused : constant Imagelib.Byte_Array := Imagelib.Encoding.Windows_Icon ([1, 2, 3]);
         begin
            Assert (False, "bytes that are no SVG are refused");
         end;
      exception
         when Imagelib.Encoding.Icon_Error =>
            null;
      end;
   end Test_Program_Icons;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.Encoding;
