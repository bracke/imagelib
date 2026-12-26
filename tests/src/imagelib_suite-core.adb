with Ada.Streams;
with AUnit.Assertions;
with AUnit.Test_Cases;

with Imagelib;

--  What does not depend on a codec: detection by signature, fitting,
--  scaling, and the refusals before any decoding.
package body Imagelib_Suite.Core is

   use AUnit.Assertions;
   use type Imagelib.Format;
   use type Imagelib.Outcome;
   use type Imagelib.Byte;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib core"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_Detect (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Fit_And_Scale (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refusals (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Detect'Access, "each format is detected by its signature, SVG by its first element");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Fit_And_Scale'Access, "a size fits a box keeping its aspect; scaling averages premultiplied");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refusals'Access, "unknown bytes and oversized input are refused before decoding");
   end Register_Tests;

   function Bytes (Text : String) return Imagelib.Byte_Array is
      Result : Imagelib.Byte_Array (1 .. Text'Length);
   begin
      for I in Text'Range loop
         Result (Ada.Streams.Stream_Element_Offset (I - Text'First + 1)) := Character'Pos (Text (I));
      end loop;
      return Result;
   end Bytes;

   procedure Test_Detect (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      function D (Text : String) return Imagelib.Format is (Imagelib.Detect (Bytes (Text)));
      NUL : constant Character := ASCII.NUL;
   begin
      Assert (D (Character'Val (16#89#) & "PNG" & ASCII.CR & ASCII.LF & ASCII.SUB & ASCII.LF & "rest") = Imagelib.PNG,
              "PNG");
      Assert (D (Character'Val (16#FF#) & Character'Val (16#D8#) & Character'Val (16#FF#) & "x") = Imagelib.JPEG,
              "JPEG");
      Assert (D ("GIF89a....") = Imagelib.GIF and then D ("GIF87a....") = Imagelib.GIF, "GIF");
      Assert (D ("BM" & [1 .. 30 => NUL]) = Imagelib.BMP, "BMP");
      Assert (D (NUL & NUL & Character'Val (1) & NUL & Character'Val (1) & NUL & "......") = Imagelib.ICO, "ICO");
      Assert (D ("II*" & NUL & "....") = Imagelib.TIFF and then D ("MM" & NUL & "*....") = Imagelib.TIFF, "TIFF");
      Assert (D ("RIFF" & NUL & NUL & NUL & NUL & "WEBPVP8 ") = Imagelib.WebP, "WebP");
      Assert (D ("P6" & ASCII.LF & "1 1 255" & ASCII.LF) = Imagelib.PNM, "PNM");
      Assert (D ("/* XPM */" & ASCII.LF & "static char") = Imagelib.XPM, "XPM");
      Assert (D ("<svg xmlns='http://www.w3.org/2000/svg'/>") = Imagelib.SVG, "SVG");
      Assert (D ("<?xml version='1.0'?>" & ASCII.LF & "<!-- an icon -->" & ASCII.LF
                 & "<!DOCTYPE svg PUBLIC '-//W3C//DTD SVG 1.1//EN' 'x' [ <!ENTITY a 'b'> ]>"
                 & ASCII.LF & "<svg width='16'>") = Imagelib.SVG,
              "SVG after a declaration, a comment and a doctype with a subset");
      Assert (D ("<svg:svg xmlns:svg='http://www.w3.org/2000/svg'>") = Imagelib.SVG, "a prefixed svg element");
      Assert (D (Character'Val (16#1F#) & Character'Val (16#8B#) & "...") = Imagelib.SVG, "SVGZ");
      Assert (D ("<html><body/></html>") = Imagelib.Unknown, "HTML is no image");
      Assert (D ("") = Imagelib.Unknown, "nothing is no image");
   end Test_Detect;

   procedure Test_Fit_And_Scale (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Positive;
      Src  : Imagelib.Image := Imagelib.Blank (2, 2);
   begin
      Imagelib.Fit (200, 100, 48, W, H);
      Assert (W = 48 and then H = 24, "wide fits by its width");
      Imagelib.Fit (100, 300, 48, W, H);
      Assert (W = 16 and then H = 48, "tall fits by its height");
      Imagelib.Fit (1000, 1, 10, W, H);
      Assert (W = 10 and then H = 1, "never below one pixel");

      --  Two opaque white pixels and two transparent red ones: averaged in
      --  premultiplied alpha the red does not tint the white.
      for P in 0 .. 1 loop
         Src.Pixels.Replace_Element (4 * P, 255);
         Src.Pixels.Replace_Element (4 * P + 1, 255);
         Src.Pixels.Replace_Element (4 * P + 2, 255);
         Src.Pixels.Replace_Element (4 * P + 3, 255);
      end loop;
      for P in 2 .. 3 loop
         Src.Pixels.Replace_Element (4 * P, 255);
      end loop;
      declare
         One : constant Imagelib.Image := Imagelib.Scale (Src, 1, 1);
      begin
         Assert (One.Width = 1 and then One.Height = 1, "scaled to one pixel");
         Assert (One.Pixels.Element (0) = 255 and then One.Pixels.Element (1) = 255
                 and then One.Pixels.Element (2) = 255, "white stays white");
         Assert (Natural (One.Pixels.Element (3)) in 127 .. 128, "half covered");
      end;
      declare
         Big : constant Imagelib.Image := Imagelib.Scale (Src, 4, 4);
      begin
         Assert (Big.Width = 4 and then Big.Height = 4, "scaled up");
         Assert (Big.Pixels.Element (3) = 255 and then Big.Pixels.Element (4 * 15 + 3) = 0,
                 "the corners keep their own pixels");
      end;
      --  Growing reads nothing past the last row or column (Span_Of's postcondition), opaque or not, from one
      --  sample up, and a flat picture stays flat to its edges.
      for Alpha in Imagelib.Byte range 254 .. 255 loop
         for SW in 1 .. 4 loop
            for SH in 1 .. 3 loop
               declare
                  Flat : Imagelib.Image := Imagelib.Blank (SW, SH);
               begin
                  for I in 0 .. 4 * SW * SH - 1 loop
                     Flat.Pixels.Replace_Element (I, (if I mod 4 = 3 then Alpha else 200));
                  end loop;
                  for W in SW .. SW + 5 loop
                     for H in SH .. SH + 5 loop
                        declare
                           Grown : constant Imagelib.Image := Imagelib.Scale (Flat, W, H);
                        begin
                           for I in 0 .. 4 * W * H - 1 loop
                              Assert (Grown.Pixels.Element (I) = (if I mod 4 = 3 then Alpha else 200),
                                      "flat" & SW'Image & " x" & SH'Image & " grown to" & W'Image & " x" & H'Image);
                           end loop;
                        end;
                     end loop;
                  end loop;
               end;
            end loop;
         end loop;
      end loop;
   end Test_Fit_And_Scale;

   procedure Test_Refusals (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Result : Imagelib.Image;
      Status : Imagelib.Outcome;
   begin
      Imagelib.Decode (Bytes ("not an image at all"), Result, Status);
      Assert (Status = Imagelib.Unknown_Format and then Result.Width = 0, "unknown bytes");
      Imagelib.Decode
        (Bytes ("GIF89a" & [1 .. 100 => 'x']), Result, Status,
         Bounds => (Imagelib.Default_Limits with delta Max_Input_Bytes => 50));
      Assert (Status = Imagelib.Over_Limit, "input over Max_Input_Bytes");
      Imagelib.Decode_File ("fixtures/no such file", Result, Status);
      Assert (Status = Imagelib.Unreadable, "a missing file");
   end Test_Refusals;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.Core;
