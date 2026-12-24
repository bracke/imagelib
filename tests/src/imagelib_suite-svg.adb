with Ada.Containers;
with Ada.Calendar;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams;
with Ada.Strings.Fixed;
with Ada.Strings.Maps;
with Ada.Strings.Unbounded;
with Ada.Text_IO;

with AUnit.Assertions;
with AUnit.Test_Cases;

with Zlib;

with Imagelib;
with Imagelib.Font_Probe;
with Imagelib_Test_Support;

--  SVG against librsvg (through gdk-pixbuf, tests/make_expected.py): real
--  icons from the freedesktop themes at 16, 48 and 128 pixels, a fixture for
--  each feature at 48, and hostile or broken documents refused without an
--  exception.
--
--  Two renderers' anti-aliasing never agrees to the level, so images are
--  compared premultiplied: a channel difference is weighted by its pixel's
--  alpha. Compared straight, a pixel one renderer leaves at alpha 1 or 2
--  has an arbitrary colour and counts as a difference of up to 255. The
--  real icons' expected pixels are kept gzipped, to keep the fixtures small.
package body Imagelib_Suite.SVG is

   use AUnit.Assertions;
   use type Imagelib.Outcome;
   use type Imagelib.Format;
   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;
   use type Zlib.Status_Code;

   package S renames Imagelib_Test_Support;

   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib SVG"));
   overriding procedure Register_Tests (T : in out Case_Type);

   procedure Test_Real_Icons (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Features (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Extent (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_SVGZ (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Links (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Speed (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Text (T : in out AUnit.Test_Cases.Test_Case'Class);
   procedure Test_Font_Config (T : in out AUnit.Test_Cases.Test_Case'Class);

   overriding procedure Register_Tests (T : in out Case_Type) is
   begin
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Real_Icons'Access, "real theme icons at 16, 48 and 128 match librsvg");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Features'Access, "each feature's fixture matches librsvg");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Extent'Access, "the declared size: units, viewBox, one side from the other");
      AUnit.Test_Cases.Registration.Register_Routine (T, Test_SVGZ'Access, "a gzipped SVG draws as the SVG does");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Links'Access, "a drawing's links: where each a element draws, at the size drawn");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Refused'Access, "malformed XML, bombs, cycles and huge sizes are refused or bounded");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Truncated'Access, "every truncated prefix of an SVG is refused, never raised");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Speed'Access, "a complex icon's draw time grows with its pixels, not faster: 1024 against 256");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Text'Access, "text in installed fonts matches librsvg (skipped without the fonts)");
      AUnit.Test_Cases.Registration.Register_Routine
        (T, Test_Font_Config'Access, "fontconfig's configuration: includes, aliases, rules and bounds");
   end Register_Tests;

   function Bytes (Text : String) return Imagelib.Byte_Array is
      Result : Imagelib.Byte_Array (1 .. Text'Length);
   begin
      for I in Text'Range loop
         Result (Ada.Streams.Stream_Element_Offset (I - Text'First + 1)) := Character'Pos (Text (I));
      end loop;
      return Result;
   end Bytes;

   function Image (N : Integer) return String is (Ada.Strings.Fixed.Trim (N'Image, Ada.Strings.Both));

   --  The expected pixels kept gzipped (Name without its ".gz").
   function Expected_Gzipped (Name : String) return Imagelib.Image is
      Packed : constant Imagelib.Byte_Array := S.Read (Name & ".gz");
      Input  : Zlib.Byte_Array (0 .. Packed'Length - 1);
      Status : Zlib.Status_Code;
   begin
      for I in Input'Range loop
         Input (I) := Zlib.Byte (Packed (Packed'First + Ada.Streams.Stream_Element_Offset (I)));
      end loop;
      declare
         Data : constant Zlib.Byte_Array := Zlib.Inflate (Input, Status);

         function U32 (At_Index : Natural) return Natural is
           (Natural (Data (Data'First + At_Index)) + 256 * Natural (Data (Data'First + At_Index + 1))
            + 65_536 * Natural (Data (Data'First + At_Index + 2))
            + 16_777_216 * Natural (Data (Data'First + At_Index + 3)));
      begin
         Assert (Status = Zlib.Ok, Name & ".gz inflates");
         declare
            Result : Imagelib.Image := Imagelib.Blank (U32 (0), U32 (4));
         begin
            for I in 0 .. 4 * Result.Width * Result.Height - 1 loop
               Result.Pixels.Replace_Element (I, Imagelib.Byte (Data (Data'First + 8 + I)));
            end loop;
            return Result;
         end;
      end;
   end Expected_Gzipped;

   --  How far two images are apart, premultiplied: each colour channel
   --  times its alpha, and alpha itself, all on 0 .. 255.
   procedure Compare (A, B : Imagelib.Image; Mean : out Float; Max : out Natural) is
      Sum : Long_Long_Integer := 0;

      function Channel (Img : Imagelib.Image; P, C : Natural) return Integer is
        (if C = 3 then Integer (Img.Pixels.Element (4 * P + 3)) * 255
         else Integer (Img.Pixels.Element (4 * P + C)) * Integer (Img.Pixels.Element (4 * P + 3)));
   begin
      Max := 0;
      for P in 0 .. A.Width * A.Height - 1 loop
         for C in 0 .. 3 loop
            declare
               D : constant Natural := abs (Channel (A, P, C) - Channel (B, P, C));
            begin
               Sum := Sum + Long_Long_Integer (D);
               Max := Natural'Max (Max, (D + 127) / 255);
            end;
         end loop;
      end loop;
      Mean := Float (Sum) / 255.0 / Float (4 * A.Width * A.Height);
   end Compare;

   --  Where the figures go, for the record (tests/obj/svg-accuracy.txt).
   Report : Ada.Text_IO.File_Type;

   --  Decode a fixture fitted to Side and compare it with librsvg's pixels.
   procedure Check
     (Fixture  : String;
      Side     : Positive;
      Mean_Max : Float;
      Max_Max  : Natural;
      Gzipped  : Boolean)
   is
      Expected_Name : constant String := Fixture & "." & Image (Side) & ".rgba";
      Want   : constant Imagelib.Image :=
        (if Gzipped then Expected_Gzipped (Expected_Name) else S.Expected (Expected_Name));
      Actual : Imagelib.Image;
      Status : Imagelib.Outcome;
      Mean   : Float;
      Max    : Natural;
   begin
      Imagelib.Decode (S.Read (Fixture), Actual, Status, Max_Side => Side);
      Assert (Status = Imagelib.Decoded, Fixture & " decodes, got " & Status'Image);
      Assert (Actual.Width = Want.Width and then Actual.Height = Want.Height,
              Fixture & " at" & Side'Image & " is" & Want.Width'Image & " x" & Want.Height'Image & ", got"
              & Actual.Width'Image & " x" & Actual.Height'Image);
      Compare (Actual, Want, Mean, Max);
      if Ada.Text_IO.Is_Open (Report) then
         Ada.Text_IO.Put_Line (Report, Fixture & Side'Image & " mean" & Mean'Image & " max" & Max'Image);
      end if;
      Assert (Mean <= Mean_Max and then Max <= Max_Max,
              Fixture & " at" & Side'Image & " matches librsvg: mean" & Mean'Image & " (allowed" & Mean_Max'Image
              & "), max" & Max'Image & " (allowed" & Max_Max'Image & ")");
   end Check;

   ---------------------------------------------------------------------------

   type Name_Access is access constant String;
   type Name_List is array (Positive range <>) of Name_Access;

   --  Freedesktop theme icons (Adwaita, Breeze, Humanity; no application logos),
   --  chosen for what they use between them: linear and radial gradients
   --  with href chains, clip paths, masks through colour-matrix filters,
   --  Breeze's ColorScheme style classes, use, dashes, strokes of every
   --  join, transforms, opacity.
   Icons : constant Name_List :=
     [
      new String'("Adwaita-preferences-system-parental-controls-symbolic.svg"),
      new String'("Adwaita-printer-network.svg"),
      new String'("Adwaita-user-trash.svg"),
      new String'("Adwaita-video-display.svg"),
      new String'("Adwaita-weather-fog-symbolic.svg"),
      new String'("Adwaita-x-office-addressbook.svg"),
      new String'("breeze-antivignetting.svg"),
      new String'("breeze-application-x-cd-image.svg"),
      new String'("breeze-colors-luma.svg"),
      new String'("breeze-dark-color-mode-hue-shift-negative.svg"),
      new String'("breeze-dark-network-wireless-off.svg"),
      new String'("breeze-dark-paint-gradient-radial.svg"),
      new String'("breeze-edit-select-lasso.svg"),
      new String'("breeze-folder-design.svg"),
      new String'("breeze-korg-todo.svg"),
      new String'("breeze-subtitlecomposer.svg"),
      new String'("breeze-tool_elliptical_selection.svg"),
      new String'("Adwaita-application-x-firmware.svg"),
      new String'("Adwaita-audio-headset.svg"),
      new String'("Adwaita-camera-web.svg"),
      new String'("Adwaita-input-gaming.svg"),
      new String'("Adwaita-media-optical.svg"),
      new String'("Adwaita-x-office-presentation.svg"),
      new String'("breeze-system-file-manager.svg"),
      new String'("breeze-systemsettings.svg"),
      new String'("Humanity-accessories-calculator.svg"),
      --  Blurred shadows and highlights.
      new String'("Humanity-applications-science.svg"), new String'("Humanity-applications-photography.svg")];

   Features : constant Name_List :=
     [new String'("arcs.svg"), new String'("joins.svg"), new String'("caps.svg"), new String'("dashes.svg"),
      new String'("evenodd.svg"), new String'("gradient-pad.svg"), new String'("gradient-reflect.svg"),
      new String'("gradient-repeat.svg"), new String'("gradient-focal.svg"), new String'("aspect-xminymin-meet.svg"),
      new String'("aspect-xmidymid-meet.svg"), new String'("aspect-xmaxymax-meet.svg"),
      new String'("aspect-xminymax-slice.svg"), new String'("aspect-xmidymid-slice.svg"),
      new String'("aspect-none.svg"), new String'("clip.svg"), new String'("mask.svg"), new String'("opacity.svg"),
      new String'("css.svg"), new String'("entities.svg"), new String'("symbol.svg"), new String'("transforms.svg"),
      new String'("switch.svg"), new String'("filter.svg"), new String'("filter-blur.svg"),
      new String'("filter-offset.svg"), new String'("filter-composite.svg"), new String'("filter-blend.svg"),
      new String'("filter-merge.svg"), new String'("filter-transfer.svg"), new String'("filter-morphology.svg"),
      new String'("filter-tile.svg"), new String'("filter-units.svg"), new String'("filter-convolve.svg"),
      new String'("pattern.svg"), new String'("markers.svg"), new String'("filter-turbulence.svg"),
      new String'("filter-displacement.svg"), new String'("filter-diffuse.svg"), new String'("filter-background.svg")];

   --  Compared premultiplied only: specular lighting writes its colour
   --  straight into a premultiplied surface, as librsvg does, so its faint
   --  pixels' straight colours mean nothing.
   Premultiplied_Features : constant Name_List := [new String'("filter-specular.svg")];

   procedure Test_Real_Icons (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      Sides : constant array (1 .. 3) of Positive := [16, 48, 128];
   begin
      Ada.Text_IO.Create (Report, Ada.Text_IO.Out_File, "obj/svg-accuracy.txt");
      for Icon of Icons loop
         for Side of Sides loop
            --  The mean is what the eye sees, and is held to 2 levels. The
            --  maximum is one pixel's anti-aliasing at an edge: cairo puts
            --  a slanted edge's ends on fifteenths of a pixel and flattens
            --  curves into chords up to a tenth of a pixel off, so a pixel
            --  on a thin or sharp feature may differ by a third of its
            --  coverage.
            Check ("svg/real/" & Icon.all, Side, Mean_Max => 2.0, Max_Max => 96, Gzipped => True);
         end loop;
      end loop;
      Ada.Text_IO.Close (Report);
   exception
      when others =>
         if Ada.Text_IO.Is_Open (Report) then
            Ada.Text_IO.Close (Report);
         end if;
         raise;
   end Test_Real_Icons;

   --  The figures of the features' and text fixtures, for the record
   --  (tests/obj/svg-fixtures.txt): started by the features, added to by text.
   procedure Open_Fixture_Report (Fresh : Boolean) is
      Name : constant String := "obj/svg-fixtures.txt";
   begin
      if Fresh or else not Ada.Directories.Exists (Name) then
         Ada.Text_IO.Create (Report, Ada.Text_IO.Out_File, Name);
      else
         Ada.Text_IO.Open (Report, Ada.Text_IO.Append_File, Name);
      end if;
   end Open_Fixture_Report;

   procedure Close_Report is
   begin
      if Ada.Text_IO.Is_Open (Report) then
         Ada.Text_IO.Close (Report);
      end if;
   end Close_Report;

   procedure Test_Features (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Open_Fixture_Report (Fresh => True);
      for Fixture of Features loop
         Check ("svg/" & Fixture.all, 48, Mean_Max => 1.0, Max_Max => 48, Gzipped => False);
         --  Straight alpha too, through the shared assertion: its mean
         --  holds; its maximum is moot (see the package's comment).
         S.Assert_Decodes_As
           ("svg/" & Fixture.all, "svg/" & Fixture.all & ".48.rgba", Max_Allowed => 255, Mean_Allowed => 2.0,
            Max_Side => 48);
      end loop;
      for Fixture of Premultiplied_Features loop
         Check ("svg/" & Fixture.all, 48, Mean_Max => 1.0, Max_Max => 48, Gzipped => False);
      end loop;
      --  An image element's embedded JPEG: two JPEG decoders' IDCTs and
      --  chroma upsampling differ by a few levels (as in the JPEG tests),
      --  and so does resampling it to its place.
      Check ("svg/image.svg", 48, Mean_Max => 3.0, Max_Max => 32, Gzipped => False);
      Close_Report;
   exception
      when others =>
         Close_Report;
         raise;
   end Test_Features;

   procedure Test_Extent (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      W, H : Natural;
   begin
      Assert (Imagelib.Detect (S.Read ("svg/arcs.svg")) = Imagelib.SVG, "detected as SVG");
      Assert (Imagelib.Extent (S.Read ("svg/arcs.svg"), W, H) and then W = 48 and then H = 48, "48 x 48");
      --  2.5cm x 0.5in at 96 dpi: 94.49 x 48, rounded up.
      Assert (Imagelib.Extent (S.Read ("svg/transforms.svg"), W, H) and then W = 95 and then H = 48,
              "centimetres and inches, got" & W'Image & H'Image);
      Assert (Imagelib.Extent (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 30 20'/>"), W, H)
              and then W = 30 and then H = 20, "the viewBox's size");
      Assert (Imagelib.Extent (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='60' viewBox='0 0 30 20'/>"),
                               W, H)
              and then W = 60 and then H = 40, "the height from the width and the viewBox's aspect");
      Assert (Imagelib.Extent (Bytes ("<svg width='100%' height='10em' viewBox='0 0 1 2'/>"), W, H)
              and then W = 80 and then H = 160, "ems at 16px, the width from the viewBox's aspect");
      Assert (not Imagelib.Extent (Bytes ("<svg xmlns='http://www.w3.org/2000/svg'/>"), W, H), "no size at all");
      --  Drawn at a size asked for, wide: fitted with its aspect kept.
      declare
         Img    : Imagelib.Image;
         Status : Imagelib.Outcome;
      begin
         Imagelib.Decode (S.Read ("svg/transforms.svg"), Img, Status, Max_Side => 190);
         Assert (Status = Imagelib.Decoded and then Img.Width = 190 and then Img.Height = 96,
                 "fitted to 190, got" & Img.Width'Image & Img.Height'Image);
      end;
   end Test_Extent;

   function Font_Installed (File : String) return Boolean;

   procedure Test_Links (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Containers.Count_Type;
      Img    : Imagelib.Image;
      Status : Imagelib.Outcome;
      Links  : Imagelib.Link_Areas.Vector;

      function Near (A, B : Float) return Boolean is (abs (A - B) < 0.01);
   begin
      --  Drawn at twice its size: a rectangle, a transformed group, a link
      --  that draws nothing, one without an href, and a nested one.
      Imagelib.Decode
        (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink' "
                & "width='100' height='50'>"
                & "<a href='#one' transform='translate(5 0)'><rect x='10' y='5' width='20' height='10'/></a>"
                & "<g transform='translate(50 0)'><a xlink:href=' b.xhtml#two '>"
                & "<circle cx='10' cy='20' r='5'/><rect x='30' y='30' width='5' height='5'/></a></g>"
                & "<a href='empty'/><a><rect width='5' height='5'/></a>"
                & "<a href='outer'><a href='inner'><rect x='0' y='40' width='4' height='4'/></a></a>"
                & "</svg>"),
         Img, Status, Links, Max_Side => 200);
      Assert (Status = Imagelib.Decoded and then Img.Width = 200 and then Img.Height = 100, "drawn at 200");
      Assert (Links.Length = 4, "four links, got" & Links.Length'Image);
      Assert (Ada.Strings.Unbounded.To_String (Links (1).Href) = "#one"
              and then Near (Links (1).X0, 30.0) and then Near (Links (1).Y0, 10.0)
              and then Near (Links (1).X1, 70.0) and then Near (Links (1).Y1, 30.0),
              "a rectangle's, moved by the link's transform and scaled, got" & Links (1).X0'Image
              & Links (1).Y0'Image & Links (1).X1'Image & Links (1).Y1'Image);
      Assert (Ada.Strings.Unbounded.To_String (Links (2).Href) = "b.xhtml#two"
              and then Near (Links (2).X0, 110.0) and then Near (Links (2).Y0, 30.0)
              and then Near (Links (2).X1, 170.0) and then Near (Links (2).Y1, 70.0),
              "around all it draws, transformed, its xlink:href trimmed, got" & Links (2).X0'Image
              & Links (2).Y0'Image & Links (2).X1'Image & Links (2).Y1'Image);
      Assert (Ada.Strings.Unbounded.To_String (Links (3).Href) = "outer"
              and then Ada.Strings.Unbounded.To_String (Links (4).Href) = "inner"
              and then Near (Links (4).Y0, 80.0) and then Near (Links (4).X1, 8.0),
              "nested: the inner one last, drawn above");
      Assert (Ada.Strings.Unbounded.Length (Links (1).Name) = 0, "a shape's link has no name of its own");
      --  Named by its aria-label.
      Imagelib.Decode
        (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='100' height='50'>"
                & "<a href='#s' aria-label='  Go there '><rect width='20' height='10'/></a></svg>"),
         Img, Status, Links);
      Assert (Links.Length = 1 and then Ada.Strings.Unbounded.To_String (Links (1).Name) = "Go there",
              "named by its aria-label");
      --  A link in text: the box around its glyphs, named by them.
      if Font_Installed ("DejaVuSans.ttf") then
         Imagelib.Decode
           (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='200' height='50'>"
                   & "<text x='10' y='40' font-family='DejaVu Sans' font-size='20'>go <a href=' #t '>"
                   & "<tspan fill='blue'>here</tspan></a> now <a href='#u'>  two   words </a><a>none</a></text>"
                   & "</svg>"),
            Img, Status, Links, Max_Side => 200);
         Assert (Status = Imagelib.Decoded and then Links.Length = 2, "two links in text, got" & Links.Length'Image);
         Assert (Ada.Strings.Unbounded.To_String (Links (1).Href) = "#t" and then Links (1).X0 > 30.0
                 and then Links (1).X1 < 90.0 and then Links (1).X1 - Links (1).X0 > 30.0
                 and then Links (1).Y0 > 20.0 and then Links (1).Y0 < 30.0 and then Links (1).Y1 <= 41.0,
                 "around its glyphs, got" & Links (1).X0'Image & Links (1).Y0'Image & Links (1).X1'Image
                 & Links (1).Y1'Image);
         Assert (Ada.Strings.Unbounded.To_String (Links (1).Name) = "here"
                 and then Ada.Strings.Unbounded.To_String (Links (2).Name) = "two words"
                 and then Links (2).X0 > Links (1).X1,
                 "named by its text, white space collapsed: " & Ada.Strings.Unbounded.To_String (Links (2).Name));
         --  A link around a whole text element is one, around all it draws.
         Imagelib.Decode
           (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='200' height='50'><a href='#all'>"
                   & "<text x='10' y='40' font-family='DejaVu Sans' font-size='20'>all of it</text></a></svg>"),
            Img, Status, Links, Max_Side => 200);
         Assert (Links.Length = 1 and then Ada.Strings.Unbounded.To_String (Links (1).Name) = "all of it",
                 "a link around a text element, once, got" & Links.Length'Image);
      else
         Ada.Text_IO.Put_Line ("SKIPPED links in text: the font DejaVuSans.ttf is not installed");
      end if;
      Imagelib.Decode (S.Read ("svg/arcs.svg"), Img, Status, Links);
      Assert (Status = Imagelib.Decoded and then Links.Is_Empty, "a drawing without links");
      Imagelib.Decode (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='1' height='1'><a href='x'><rect "
                              & "width='1' height='1'/></a>"), Img, Status, Links);
      Assert (Status /= Imagelib.Decoded and then Links.Is_Empty, "none where it is not decoded");
   end Test_Links;

   procedure Test_SVGZ (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
   begin
      Assert (Imagelib.Detect (S.Read ("svg/symbol.svgz")) = Imagelib.SVG, "an SVGZ is detected as SVG");
      Check ("svg/symbol.svgz", 48, Mean_Max => 1.0, Max_Max => 48, Gzipped => False);
   end Test_SVGZ;

   Head : constant String := "<svg xmlns='http://www.w3.org/2000/svg' xmlns:xlink='http://www.w3.org/1999/xlink'"
     & " width='32' height='32'>";

   procedure Test_Refused (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use Ada.Strings.Unbounded;
      Deep : Unbounded_String;
      Bomb : Unbounded_String;
      Uses : Unbounded_String;
   begin
      S.Assert_Outcome (Bytes (Head & "<rect width='4' height='4'></svg>"), Imagelib.Malformed,
                        "a mismatched end tag");
      S.Assert_Outcome (Bytes (Head & "<rect width='4 height='4'/></svg>"), Imagelib.Malformed,
                        "an unbalanced quote");
      S.Assert_Outcome (Bytes (Head & "<rect fill='&nosuch;'/></svg>"), Imagelib.Malformed, "an undefined entity");
      S.Assert_Outcome (Bytes (Head & "</svg><g/>"), Imagelib.Malformed, "a second root");
      S.Assert_Outcome (Bytes (Head & "<rect width='4' height='4'/>"), Imagelib.Malformed, "an unclosed root");
      S.Assert_Outcome (Bytes (Head & "<!-- unterminated </svg>"), Imagelib.Malformed, "an unterminated comment");
      S.Assert_Outcome (Bytes (Head & "<a>&#xFFFFFFFFF;</a></svg>"), Imagelib.Malformed,
                        "a huge character reference");
      S.Assert_Outcome (Bytes ("<svg:svg xmlns:svg='http://www.w3.org/2000/svg' width='8' height='8'/>"),
                        Imagelib.Decoded, "a prefixed root");

      --  A use referring to its own ancestor, two uses referring to each
      --  other, a use referring to itself: drawn, the cycles cut.
      S.Assert_Outcome
        (Bytes (Head & "<g id='g'><rect width='4' height='4'/><use xlink:href='#g' x='5'/></g>"
         & "<use id='a' xlink:href='#b'/><use id='b' xlink:href='#a'/><use id='self' href='#self'/></svg>"),
         Imagelib.Decoded, "use cycles");

      --  Uses multiplying tenfold for nine levels: a billion instances, cut
      --  off by the drawing's budget.
      Append (Uses, Head & "<defs><rect id='u0' width='1' height='1'/>");
      for Level in 1 .. 9 loop
         Append (Uses, "<g id='u" & Image (Level) & "'>");
         for Copy in 1 .. 10 loop
            Append (Uses, "<use xlink:href='#u" & Image (Level - 1) & "'/>");
         end loop;
         Append (Uses, "</g>");
      end loop;
      Append (Uses, "</defs><use xlink:href='#u9'/></svg>");
      declare
         use type Ada.Calendar.Time;
         Start : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         S.Assert_Outcome (Bytes (To_String (Uses)), Imagelib.Decoded, "a billion uses");
         Assert (Ada.Calendar.Clock - Start < 10.0, "a billion uses are cut short");
      end;

      --  Filters asking for the unbounded: a huge region, deviation, radius
      --  and kernel; then thousands of blurs, and thousands of results kept.
      declare
         use type Ada.Calendar.Time;
         Blurs   : Unbounded_String;
         Results : Unbounded_String;
         Kernel  : Unbounded_String;
         Huge    : Unbounded_String;
         Tiles   : Unbounded_String;
         Words   : Unbounded_String;
         Noise   : Unbounded_String;
         Noise_Count : Natural := 1;
         Hostile : Unbounded_String;
         Shaping : Unbounded_String;
         type Document is record
            Text : Unbounded_String;
            Side : Positive := 512;
         end record;
         type Documents is array (Positive range <>) of Document;
      begin
         for I in 1 .. 400 loop
            Append (Kernel, " 1");
         end loop;
         Append (Blurs, Head & "<filter id='f'>");
         Append (Results, Head & "<filter id='f'>");
         for I in 1 .. 5_000 loop
            Append (Blurs, "<feGaussianBlur stdDeviation='30'/>");
            Append (Results, "<feFlood result='r" & Image (I) & "'/>");
         end loop;
         Append (Blurs, "</filter><rect width='30' height='30' filter='url(#f)'/></svg>");
         --  Patterns painting with patterns forty deep, filling a thousand
         --  shapes.
         Append (Tiles, Head);
         for I in 1 .. 40 loop
            Append (Tiles, "<pattern id='p" & Image (I) & "' patternUnits='userSpaceOnUse' width='3' height='3'>"
                    & "<rect width='2' height='2' fill='url(#p" & Image (I + 1) & ") red'/></pattern>");
         end loop;
         for I in 1 .. 1_000 loop
            Append (Tiles, "<rect width='30' height='30' fill='url(#p1)'/>");
         end loop;
         Append (Tiles, "</svg>");
         --  Text: a quarter of a million characters, tspans nested
         --  two hundred deep, and glyphs a billion units high.
         Append (Words, Head & "<text font-size='1e9' rotate='1 2 3'>");
         for I in 1 .. 200 loop
            Append (Words, "<tspan dx='1'>");
         end loop;
         for I in 1 .. 25_000 loop
            Append (Words, "Wave text ");
         end loop;
         for I in 1 .. 200 loop
            Append (Words, "</tspan>");
         end loop;
         Append (Words, "</text></svg>");
         Append (Results, "</filter><rect width='30' height='30' filter='url(#f)'/></svg>");
         Huge := To_Unbounded_String
           (Head & "<filter id='f' x='-1e9' y='-1e9' width='3e9' height='3e9'>"
            & "<feGaussianBlur stdDeviation='1e9'/><feMorphology radius='1e9'/>"
            & "<feConvolveMatrix order='20' kernelMatrix='" & To_String (Kernel) & "'/>"
            & "<feOffset dx='1e30' dy='-1e30'/></filter><rect width='30' height='30' filter='url(#f)'/></svg>");
         --  Noise of a billion octaves at frequencies from the tiny to the
         --  huge, displaced and lit by huge amounts, and lights everywhere;
         --  drawn small, so that every one of the four filters runs whole
         --  rather than the first spending the work budget.
         Append (Noise, Head);
         for Frequency of Name_List'[new String'("1e-300"), new String'("1e300"), new String'("0.05 1e300"),
                                     new String'("1e9")]
         loop
            Append (Noise, "<filter id='n" & Image (Noise_Count) & "' x='-1' y='-1' width='3' height='3'>"
                    & "<feTurbulence numOctaves='1000000000' seed='-2147483648' stitchTiles='stitch' baseFrequency='"
                    & Frequency.all & "' result='t'/>"
                    & "<feDisplacementMap in='SourceGraphic' in2='t' scale='1e300'/>"
                    & "<feSpecularLighting surfaceScale='1e300' specularExponent='128' kernelUnitLength='1e-30 1e30'>"
                    & "<feSpotLight x='1e300' y='-1e300' z='1e300' pointsAtX='1e300' specularExponent='-1e300' "
                    & "limitingConeAngle='1e300'/></feSpecularLighting>"
                    & "<feDiffuseLighting in='t' surfaceScale='-1e300' diffuseConstant='1e300' "
                    & "kernelUnitLength='0.001'><fePointLight z='-1e300'/></feDiffuseLighting></filter>"
                    & "<rect width='30' height='30' filter='url(#n" & Image (Noise_Count) & ")'/>");
            Noise_Count := Noise_Count + 1;
         end loop;
         Append (Noise, "</svg>");
         --  The hostile test font's charstrings (endless recursion, stack
         --  overflow, exponential subroutine fan-out, a hint mask past the
         --  end, nonsense operators, seac of seac), many times over, and
         --  the test font cut short inside its CFF table.
         Append (Hostile, Head & "<text y='20' font-family='Imagelib Hostile' stroke='red'>");
         for I in 1 .. 300 loop
            Append (Hostile, "&#xE000;&#xE001;&#xE002;&#xE003;&#xE004;&#xE005;&#xE0F0;&#xE0F1;");
         end loop;
         Append (Hostile, "</text>");
         for Percent of Name_List'[new String'("10"), new String'("50"), new String'("90")] loop
            Append (Hostile, "<text y='30' font-family='Imagelib Truncated " & Percent.all & "'>"
                    & "&#x6F22;&#x5B57;&#x306E;&#x30C6;&#x30B9;&#x30C8;&#x304B;&#x306A;</text>");
         end loop;
         Append (Hostile, "</svg>");
         --  A huge run to shape: Arabic, Hebrew, brackets, combining marks
         --  and unbalanced bidi controls, overridden right to left -- some
         --  36,000 characters, shaped and laid out but not filled, as
         --  filling a line that long is the scan converter's work, not the
         --  shaper's. (Words has more characters than a text may hold.)
         Append (Shaping, Head & "<text x='40' y='20' font-family='sans-serif' direction='rtl' "
                 & "unicode-bidi='isolate-override' fill='none'>");
         for I in 1 .. 2_000 loop
            Append (Shaping, "&#x633;&#x644;&#x627;&#x645; ab(&#x5E9;&#x5DC;[)e&#x301;&#x323;&#x202B;&#x2067;"
                    & "&#x644;&#x627;");
         end loop;
         Append (Shaping, "</text></svg>");
         for Bomb of Documents'[(Huge, 512), (Blurs, 512), (Results, 512), (Tiles, 512), (Words, 512), (Noise, 64),
                                (Hostile, 512), (Shaping, 512)]
         loop
            declare
               Start  : constant Ada.Calendar.Time := Ada.Calendar.Clock;
               Img    : Imagelib.Image;
               Status : Imagelib.Outcome;
            begin
               Imagelib.Decode (Bytes (To_String (Bomb.Text)), Img, Status, Max_Side => Bomb.Side);
               Assert (Status = Imagelib.Decoded, "a filter bomb is drawn, got " & Status'Image);
               Assert (Ada.Calendar.Clock - Start < 10.0, "a filter bomb is cut short");
            end;
         end loop;
      end;

      --  Nesting deeper than the parser allows.
      Append (Deep, Head);
      for I in 1 .. 100_000 loop
         Append (Deep, "<g>");
      end loop;
      for I in 1 .. 100_000 loop
         Append (Deep, "</g>");
      end loop;
      Append (Deep, "</svg>");
      S.Assert_Outcome (Bytes (To_String (Deep)), Imagelib.Malformed, "a nesting bomb");

      --  A billion laughs.
      Append (Bomb, "<?xml version='1.0'?><!DOCTYPE svg [<!ENTITY l0 'ha'>");
      for Level in 1 .. 10 loop
         Append (Bomb, "<!ENTITY l" & Image (Level) & " '");
         for Copy in 1 .. 10 loop
            Append (Bomb, "&l" & Image (Level - 1) & ";");
         end loop;
         Append (Bomb, "'>");
      end loop;
      Append (Bomb, "]>" & Head & "<desc>&l10;</desc></svg>");
      S.Assert_Outcome (Bytes (To_String (Bomb)), Imagelib.Malformed, "an entity-expansion bomb");

      --  Sizes beyond the limits, refused before anything is allocated.
      S.Assert_Outcome (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='100000' height='100000'/>"),
                        Imagelib.Over_Limit, "a huge declared size");
      S.Assert_Outcome (Bytes ("<svg xmlns='http://www.w3.org/2000/svg' width='300' height='300'/>"),
                        Imagelib.Over_Limit, "a size over the caller's pixel limit",
                        (Imagelib.Default_Limits with delta Max_Source_Pixels => 10_000));
   end Test_Refused;

   procedure Test_Truncated (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      procedure Truncate (Fixture : String) is
         Whole : constant Imagelib.Byte_Array := S.Read (Fixture);
         Close : Ada.Streams.Stream_Element_Offset := Whole'Last;
      begin
         --  Every prefix that stops short of the root's closing ">".
         while Whole (Close) /= Character'Pos ('>') loop
            Close := Close - 1;
         end loop;
         for Last in Whole'First - 1 .. Close - 1 loop
            declare
               Img    : Imagelib.Image;
               Status : Imagelib.Outcome;
            begin
               Imagelib.Decode (Whole (Whole'First .. Last), Img, Status, Max_Side => 16);
               Assert (Status in Imagelib.Malformed | Imagelib.Unknown_Format,
                       Fixture & ": a prefix of" & Last'Image & " bytes is refused, got " & Status'Image);
            end;
         end loop;
         S.Assert_Outcome (Whole, Imagelib.Decoded, Fixture & " whole");
      end Truncate;
   begin
      for Fixture of Name_List'[new String'("svg/entities.svg"), new String'("svg/filter-merge.svg"),
                                new String'("svg/pattern.svg"), new String'("svg/markers.svg"),
                                new String'("svg/text.svg"), new String'("svg/text-cff-fonts.svg"),
                                new String'("svg/text-arabic.svg")]
      loop
         Truncate (Fixture.all);
      end loop;
   end Test_Truncated;

   procedure Test_Speed (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      use type Ada.Calendar.Time;
      Data : constant Imagelib.Byte_Array := S.Read ("svg/real/Adwaita-audio-headset.svg");

      --  How long a draw at Side takes.
      function Drawn_In (Side : Positive) return Duration is
         Img    : Imagelib.Image;
         Status : Imagelib.Outcome;
         Start  : constant Ada.Calendar.Time := Ada.Calendar.Clock;
      begin
         Imagelib.Decode (Data, Img, Status, Max_Side => Side);
         Assert (Status = Imagelib.Decoded and then Img.Width = Side, "drawn at" & Side'Image);
         return Ada.Calendar.Clock - Start;
      end Drawn_In;

      Small : constant Duration := Drawn_In (256);
      Large : constant Duration := Drawn_In (1024);
   begin
      --  What this catches is work that grows faster than the pixels, or
      --  runs away. The work is per pixel: 1024 x 1024 is 16 times 256 x
      --  256's pixels and takes about 14 times as long (a few hundredths
      --  of a second optimised, 1.2 s in the development build here, with
      --  every check on, about 4 s on a slow CI runner). Quadratic work
      --  would take 256 times as long, so the bound is 48 times, with half
      --  a second for clock and allocation noise; 15 s is the bound for
      --  runaway work on any machine.
      Assert (Large < 48 * Small + 0.5,
              "1024 drawn in" & Large'Image & "s, 256 in" & Small'Image & "s: more than the pixels grew");
      Assert (Large < 15.0, "drawn in" & Large'Image & "s");
   end Test_Speed;

   --  Whether a font file is installed in the usual Linux font directories.
   function Font_Installed (File : String) return Boolean is
      use Ada.Directories;

      function Found_In (Dir : String; Depth : Natural) return Boolean is
         Search : Search_Type;
         Item   : Directory_Entry_Type;
      begin
         if Depth > 6 or else not Exists (Dir) or else Kind (Dir) /= Directory then
            return False;
         end if;
         Start_Search (Search, Dir, "", [Directory => True, Ordinary_File => True, Special_File => False]);
         while More_Entries (Search) loop
            Get_Next_Entry (Search, Item);
            declare
               Name : constant String := Simple_Name (Item);
            begin
               if Kind (Item) = Directory then
                  if Name /= "." and then Name /= ".." and then Found_In (Full_Name (Item), Depth + 1) then
                     End_Search (Search);
                     return True;
                  end if;
               elsif Name = File then
                  End_Search (Search);
                  return True;
               end if;
            end;
         end loop;
         End_Search (Search);
         return False;
      exception
         when others =>
            return False;
      end Found_In;

      Home : constant String :=
        (if Ada.Environment_Variables.Exists ("HOME") then Ada.Environment_Variables.Value ("HOME") else "");
   begin
      return Found_In ("/usr/share/fonts", 0) or else Found_In ("/usr/local/share/fonts", 0)
        or else (Home /= ""
                 and then (Found_In (Home & "/.fonts", 0) or else Found_In (Home & "/.local/share/fonts", 0)));
   end Font_Installed;

   procedure Test_Text (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);

      --  A fixture checked when its fonts are installed, else skipped with
      --  the reason printed. Glyph outlines are read exactly, so text holds
      --  to the features' bounds: what differs is the scan conversion of
      --  curves, as for any path.
      Sides : constant array (1 .. 3) of Positive := [16, 48, 128];

      procedure Check_With (Fixture : String; Files : String; Side : Positive := 48; Real_Icon : Boolean := False) is
         First : Integer := Files'First;
      begin
         for I in Files'Range loop
            if Files (I) = ' ' or else I = Files'Last then
               declare
                  File : constant String := Files (First .. (if Files (I) = ' ' then I - 1 else I));
               begin
                  if not Font_Installed (File) then
                     Ada.Text_IO.Put_Line ("SKIPPED svg/" & Fixture & ": the font " & File & " is not installed");
                     return;
                  end if;
               end;
               First := I + 1;
            end if;
         end loop;
         if Real_Icon then
            Check ("svg/" & Fixture, Side, Mean_Max => 2.0, Max_Max => 96, Gzipped => True);
         else
            Check ("svg/" & Fixture, Side, Mean_Max => 1.0, Max_Max => 48, Gzipped => False);
         end if;
      end Check_With;
   begin
      Open_Fixture_Report (Fresh => False);
      Check_With ("text.svg", "DejaVuSans.ttf DejaVuSans-Bold.ttf DejaVuSans-Oblique.ttf");
      Check_With ("text-lists.svg", "DejaVuSansMono.ttf");
      --  CFF outlines: the URW base 35 OpenType fonts (Helvetica's and
      --  Times's metric clones), and the test fonts, always there: CFF2 with
      --  blends, CID-keyed with FDSelect, seac accents.
      Check_With ("text-cff.svg", "NimbusSans-Regular.otf NimbusRoman-Italic.otf C059-Bold.otf");
      Check_With ("text-cff-fonts.svg", "");
      --  Shaping, against Pango and HarfBuzz, in the fonts the fallback
      --  needs as fontconfig orders them here; held to the features'
      --  bounds, as positions come from the same font tables.
      Check_With ("text-arabic.svg", "NotoSansArabicUI-Regular.ttf DejaVuSans.ttf NotoSans-Regular.ttf");
      Check_With ("text-hebrew.svg", "DejaVuSans.ttf NotoSansHebrew-Regular.ttf");
      Check_With ("text-ligatures.svg", "DejaVuSerif.ttf NotoSerif-Regular.ttf");
      Check_With ("text-marks.svg", "DejaVuSans.ttf NotoSans-Regular.ttf DejaVuSerif.ttf NotoSerifHebrew-Regular.ttf");
      Check_With ("text-fallback.svg", "DejaVuSans.ttf NotoSansCJK-Regular.ttc NotoSerif-Regular.ttf "
                  & "NotoSansHebrew-Regular.ttf NotoSansMath-Regular.ttf NotoSans-Regular.ttf "
                  & "NotoSansArabicUI-Regular.ttf");
      --  Ligatures when font-variant-ligatures asks for them: "office"
      --  then draws differently (ffi as one glyph).
      if Font_Installed ("NotoSerif-Regular.ttf") then
         declare
            Plain, Joined : Imagelib.Image;
            Status : Imagelib.Outcome;
            Text   : constant String :=
              "<svg xmlns='http://www.w3.org/2000/svg' width='96' height='48'><text x='4' y='34' "
              & "font-family='Noto Serif' font-size='30'";
            Differ : Boolean := False;
         begin
            Imagelib.Decode (Bytes (Text & ">office</text></svg>"), Plain, Status, Max_Side => 96);
            Assert (Status = Imagelib.Decoded, "plain text drawn");
            Imagelib.Decode (Bytes (Text & " font-variant-ligatures='common-ligatures'>office</text></svg>"),
                             Joined, Status, Max_Side => 96);
            Assert (Status = Imagelib.Decoded, "ligatured text drawn");
            Differ := Natural (Plain.Pixels.Length) /= Natural (Joined.Pixels.Length);
            for I in 0 .. Natural (Plain.Pixels.Length) - 1 loop
               exit when Differ;
               Differ := Plain.Pixels.Element (I) /= Joined.Pixels.Element (I);
            end loop;
            Assert (Differ, "font-variant-ligatures: common-ligatures forms ligatures");
         end;
      end if;
      --  The generic families as fontconfig resolves them on the machine the
      --  expected image was drawn on.
      Check_With ("text-generic.svg", "NotoSans-Regular.ttf NotoSerif-Bold.ttf DejaVuSansMono-Oblique.ttf "
                  & "LiberationSerif-Regular.ttf LiberationSans-Regular.ttf DejaVuSans.ttf");
      --  Real icons with text, held to the real icons' bounds: Bitstream
      --  Vera Sans (so DejaVu Sans) and Serif (so Noto Serif).
      for Side of Sides loop
         Check_With ("real/Humanity-folder-templates.svg", "DejaVuSans.ttf", Side, Real_Icon => True);
         Check_With ("real/Humanity-accessories-dictionary.svg", "NotoSerif-Regular.ttf", Side, Real_Icon => True);
      end loop;
      Close_Report;
   exception
      when others =>
         Close_Report;
         raise;
   end Test_Text;

   procedure Test_Font_Config (T : in out AUnit.Test_Cases.Test_Case'Class) is
      pragma Unreferenced (T);
      package Probe renames Imagelib.Font_Probe;
      use Ada.Strings.Unbounded;

      Fixture : constant String := Ada.Directories.Full_Name ("fixtures/fontconfig");
      Main    : constant String := Fixture & "/fonts.conf";
      Bounds  : constant String := Ada.Directories.Full_Name ("obj/fontconfig-bounds");
      LF      : constant Character := ASCII.LF;

      function Lines_In (Text : String) return Natural is
        (Ada.Strings.Fixed.Count (Text, [LF]));

      --  Paths with every backslash made a slash: on Windows the reader
      --  joins and reports paths with backslashes, which is right there.
      function Slashed (Text : String) return String is
        (Ada.Strings.Fixed.Translate (Text, Ada.Strings.Maps.To_Mapping ("\", "/")));

      procedure Write (Name : String; Text : String) is
         File : Ada.Text_IO.File_Type;
      begin
         Ada.Text_IO.Create (File, Ada.Text_IO.Out_File, Name);
         Ada.Text_IO.Put (File, Text);
         Ada.Text_IO.Close (File);
      end Write;

      procedure Expect (Families, Languages, Wanted : String) is
         Got : constant String := Probe.Substituted (Main, Families, Languages);
      begin
         Assert (Got = Wanted, Families & " in " & Languages & ": got " & Got);
      end Expect;
   begin
      --  The fixture's files: the main one and conf.d's four whose names
      --  start with a digit, in name order; the cycle back to the main file
      --  and to itself read nothing more, the missing includes nothing, the
      --  file that is not well-formed nothing.
      Assert (Probe.Found (Main), "the fixture is read");
      Assert (Slashed (Probe.Files (Main)) = Slashed (Main & LF & Fixture & "/conf.d/10-generic.conf" & LF
              & Fixture & "/conf.d/20-aliases.conf" & LF & Fixture & "/conf.d/30-languages.conf" & LF
              & Fixture & "/conf.d/40-cycle.conf" & LF),
              "files read: " & Probe.Files (Main));
      --  Its directories: relative to it, under XDG_DATA_HOME, and
      --  /usr/share/fonts once (with and without its slash).
      Assert (Slashed (Probe.Directories (Main)) = Slashed (Fixture & "/fonts" & LF
              & Ada.Environment_Variables.Value ("XDG_DATA_HOME") & "/fonts" & LF & "/usr/share/fonts" & LF),
              "directories: " & Probe.Directories (Main));
      --  The 49-sansserif rule, the aliases (prefer before, accept after,
      --  default at the end), bindings weak, same and strong, an
      --  ignore-blanks test, language tests eq and contains; the rules for
      --  fonts or of unknown objects not applied. The same as
      --  FONTCONFIG_FILE=fonts.conf fc-pattern -c gives (without the
      --  garbage and the cycle, which fontconfig refuses whole).
      Expect ("sans-serif", "en",
              "Alpha Sans(w),Beta Sans(w),sans-serif(s),Gamma Sans(w),Delta Sans(w)");
      Expect ("Arial", "en",
              "Arial(s),Liberation Sans(s),Alpha Sans(w),Beta Sans(w),sans-serif(w),Gamma Sans(w),Delta Sans(w)");
      Expect ("Helvetica", "en",
              "Nimbus Sans(s),Helvetica(s),Alpha Sans(w),Beta Sans(w),sans-serif(w),Gamma Sans(w),Delta Sans(w)");
      Expect ("sans-serif", "ja,de",
              "Alpha Sans(w),Beta Sans(w),Kana Sans(s),sans-serif(s),Gamma Sans(w),Delta Sans(w)");
      Expect ("Times", "zh-tw",
              "Times(s),Alpha Sans(w),Beta Sans(w),sans-serif(w),Gamma Sans(w),Delta Sans(w),Han Sans(w)");
      Expect ("OldName", "en",
              "New Name(s),Alpha Sans(w),Beta Sans(w),sans-serif(w),Gamma Sans(w),Delta Sans(w)");
      Expect ("Cycle", "en",
              "Once(w),Cycle(s),Alpha Sans(w),Beta Sans(w),sans-serif(w),Gamma Sans(w),Delta Sans(w)");
      Assert (not Probe.Found (Fixture & "/garbage.conf"), "not well-formed: no configuration");
      Assert (not Probe.Found (Fixture & "/none.conf"), "missing: no configuration");

      --  The bounds, on configurations written here: an include chain
      --  deeper than followed, a directory of more files than read, a file
      --  larger than read, more rules than kept, an edit that would grow a
      --  list past its bound.
      if not Ada.Directories.Exists (Bounds) then
         Ada.Directories.Create_Path (Bounds & "/many");
      end if;
      for I in 0 .. 40 loop
         Write (Bounds & "/deep" & Image (I) & ".conf",
                "<fontconfig><include>deep" & Image (I + 1) & ".conf</include></fontconfig>");
      end loop;
      Assert (Lines_In (Probe.Files (Bounds & "/deep0.conf")) = 17,
              "includes followed 16 deep, read" & Lines_In (Probe.Files (Bounds & "/deep0.conf"))'Image);
      for I in 1 .. 600 loop
         Write (Bounds & "/many/" & [1 .. 4 - Image (I)'Length => '0'] & Image (I) & ".conf",
                "<fontconfig><alias><family>a</family><prefer><family>b</family></prefer></alias></fontconfig>");
      end loop;
      Write (Bounds & "/many.conf", "<fontconfig><include>many</include></fontconfig>");
      Assert (Lines_In (Probe.Files (Bounds & "/many.conf")) = 512,
              "512 files read, got" & Lines_In (Probe.Files (Bounds & "/many.conf"))'Image);
      declare
         Rule  : constant String := "<alias><family>a</family><prefer><family>b</family></prefer></alias>";
         Rules : Unbounded_String;
         Wide  : Unbounded_String;
      begin
         for I in 1 .. 15_000 loop
            Append (Rules, Rule);
         end loop;
         Write (Bounds & "/rules1.conf", "<fontconfig>" & To_String (Rules) & "</fontconfig>");
         Write (Bounds & "/rules2.conf", "<fontconfig>" & To_String (Rules) & "</fontconfig>");
         Write (Bounds & "/huge.conf", "<fontconfig>" & To_String (Rules) & To_String (Rules) & "</fontconfig>");
         Write (Bounds & "/rules.conf",
                "<fontconfig><include>rules1.conf</include><include>rules2.conf</include>"
                & "<include>huge.conf</include></fontconfig>");
         Assert (Probe.Rule_Count (Bounds & "/rules.conf") = 16_384,
                 "rules kept to 16384, got" & Probe.Rule_Count (Bounds & "/rules.conf")'Image);
         Assert (Lines_In (Probe.Files (Bounds & "/rules.conf")) = 3, "a file over 1 MiB is not read");
         --  Ten rules each putting 1000 names before sans-serif.
         for I in 1 .. 1_000 loop
            Append (Wide, "<family>w" & Image (I) & "</family>");
         end loop;
         Rules := Null_Unbounded_String;
         for I in 1 .. 10 loop
            Append (Rules, "<alias><family>sans-serif</family><prefer>" & To_String (Wide) & "</prefer></alias>");
         end loop;
         Write (Bounds & "/wide.conf", "<fontconfig>" & To_String (Rules) & "</fontconfig>");
         Assert (Ada.Strings.Fixed.Count (Probe.Substituted (Bounds & "/wide.conf", "sans-serif", "en"), ",") + 1
                 = 4_001, "a list grows to 4096 values at most");
      end;
   end Test_Font_Config;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.SVG;
