with Ada.Directories;
with Ada.Unchecked_Deallocation;
with Ada.Streams.Stream_IO;

with Zlib;

with Imagelib.Buffers;
with Imagelib.Codecs.BMP;
with Imagelib.Codecs.GIF;
with Imagelib.Codecs.ICO;
with Imagelib.Inflation;
with Imagelib.Codecs.JPEG;
with Imagelib.Codecs.PNG;
with Imagelib.Codecs.PNM;
with Imagelib.Codecs.SVG;
with Imagelib.Codecs.TIFF;
with Imagelib.Codecs.WebP;
with Imagelib.Codecs.XPM;
with Imagelib.Failures;

package body Imagelib is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  The size an SVG is drawn at when it declares none and none was asked.
   Default_SVG_Side : constant := 256;

   function Blank (Width, Height : Natural) return Image is
      Result : Image;
   begin
      Result.Width  := Width;
      Result.Height := Height;
      Result.Pixels := Byte_Vectors.To_Vector (0, Ada.Containers.Count_Type (4 * Width * Height));
      return Result;
   end Blank;

   ---------------------------------------------------------------------------
   --  Detection
   ---------------------------------------------------------------------------

   function Starts_With (Data : Byte_Array; Prefix : String) return Boolean is
     (Data'Length >= Prefix'Length
      and then (for all I in Prefix'Range =>
                  Data (Data'First + Offset (I - Prefix'First)) = Character'Pos (Prefix (I))));

   function At_Offset (Data : Byte_Array; Index : Natural) return Natural is
     (if Index < Data'Length then Natural (Data (Data'First + Offset (Index))) else 256);

   --  Whether text, after a byte-order mark, white space, an XML
   --  declaration, a doctype and comments, opens an svg element.
   function Opens_SVG (Data : Byte_Array) return Boolean is
      Limit : constant Natural := Natural'Min (Data'Length, 4096);
      I     : Natural := 0;

      function C (K : Natural) return Character is
        (if K < Limit then Character'Val (At_Offset (Data, K)) else ASCII.NUL);

      function Here (Text : String) return Boolean is
        (for all J in Text'Range => C (I + J - Text'First) = Text (J));

      --  Move past Text's first occurrence; False when it does not occur.
      function Skip_Past (Text : String) return Boolean is
      begin
         while I < Limit loop
            if Here (Text) then
               I := I + Text'Length;
               return True;
            end if;
            I := I + 1;
         end loop;
         return False;
      end Skip_Past;
   begin
      if Here ([Character'Val (16#EF#), Character'Val (16#BB#), Character'Val (16#BF#)]) then
         I := 3;
      end if;
      loop
         while I < Limit and then C (I) in ' ' | ASCII.HT | ASCII.LF | ASCII.CR loop
            I := I + 1;
         end loop;
         if Here ("<?") then
            exit when not Skip_Past ("?>");
         elsif Here ("<!--") then
            exit when not Skip_Past ("-->");
         elsif Here ("<!") then
            --  A doctype, with an internal subset or not.
            declare
               Depth : Natural := 0;
            begin
               while I < Limit loop
                  if C (I) = '[' then
                     Depth := Depth + 1;
                  elsif C (I) = ']' and then Depth > 0 then
                     Depth := Depth - 1;
                  elsif C (I) = '>' and then Depth = 0 then
                     I := I + 1;
                     exit;
                  end if;
                  I := I + 1;
               end loop;
            end;
         elsif Here ("<") then
            I := I + 1;
            --  "svg", or a prefixed "x:svg".
            declare
               Start : constant Natural := I;
            begin
               while I < Limit and then C (I) not in ' ' | ASCII.HT | ASCII.LF | ASCII.CR | '>' | '/' loop
                  I := I + 1;
               end loop;
               declare
                  Name : String (1 .. I - Start);
               begin
                  for K in Name'Range loop
                     Name (K) := C (Start + K - 1);
                  end loop;
                  return Name = "svg"
                    or else (Name'Length > 4 and then Name (Name'Last - 3 .. Name'Last) = ":svg");
               end;
            end;
         else
            return False;
         end if;
         exit when I >= Limit;
      end loop;
      return False;
   end Opens_SVG;

   --  Whether text opens as XPM: its "/* XPM */" comment, after white space.
   function Opens_XPM (Data : Byte_Array) return Boolean is
      I : Natural := 0;
   begin
      while I < Natural'Min (Data'Length, 256) and then At_Offset (Data, I) in 9 | 10 | 13 | 32 loop
         I := I + 1;
      end loop;
      return Starts_With (Data (Data'First + Offset (I) .. Data'Last), "/* XPM */");
   end Opens_XPM;

   function Detect (Data : Byte_Array) return Format is
   begin
      if Starts_With (Data, [Character'Val (16#89#), 'P', 'N', 'G', ASCII.CR, ASCII.LF, ASCII.SUB, ASCII.LF]) then
         return PNG;
      elsif At_Offset (Data, 0) = 16#FF# and then At_Offset (Data, 1) = 16#D8# and then At_Offset (Data, 2) = 16#FF#
      then
         return JPEG;
      elsif Starts_With (Data, "GIF87a") or else Starts_With (Data, "GIF89a") then
         return GIF;
      elsif Starts_With (Data, "BM") and then Data'Length >= 26 then
         return BMP;
      elsif At_Offset (Data, 0) = 0 and then At_Offset (Data, 1) = 0
        and then At_Offset (Data, 2) in 1 | 2 and then At_Offset (Data, 3) = 0
        and then At_Offset (Data, 4) + 256 * At_Offset (Data, 5) in 1 .. 4096
      then
         return ICO;
      elsif Starts_With (Data, "II*" & ASCII.NUL) or else Starts_With (Data, "MM" & ASCII.NUL & '*')
        or else Starts_With (Data, "II+" & ASCII.NUL) or else Starts_With (Data, "MM" & ASCII.NUL & '+')
      then
         return TIFF;  --  classic, or BigTIFF
      elsif Starts_With (Data, "RIFF") and then Data'Length >= 12
        and then Starts_With (Data (Data'First + 8 .. Data'Last), "WEBP")
      then
         return WebP;
      elsif At_Offset (Data, 0) = Character'Pos ('P')
        and then At_Offset (Data, 1) in Character'Pos ('1') .. Character'Pos ('7')
        and then At_Offset (Data, 2) in 9 | 10 | 13 | 32
      then
         return PNM;
      elsif At_Offset (Data, 0) = 16#1F# and then At_Offset (Data, 1) = 16#8B# then
         return SVG;  --  SVGZ
      elsif Opens_XPM (Data) then
         return XPM;
      elsif Opens_SVG (Data) then
         return SVG;
      end if;
      return Unknown;
   end Detect;

   ---------------------------------------------------------------------------
   --  SVGZ
   ---------------------------------------------------------------------------

   function Is_Gzip (Data : Byte_Array) return Boolean is
     (At_Offset (Data, 0) = 16#1F# and then At_Offset (Data, 1) = 16#8B#);

   --  An SVGZ's text: Data inflated (Ok False when it is not a gzip stream
   --  within Max_Input_Bytes).
   procedure SVG_Text
     (Data   : Byte_Array;
      Bounds : Limits;
      Text   : out Imagelib.Buffers.Byte_Array_Access;
      Ok     : out Boolean) is
   begin
      Imagelib.Inflation.Inflate (Data, Zlib.GZip, Bounds.Max_Input_Bytes, Text, Ok);
   end SVG_Text;

   ---------------------------------------------------------------------------
   --  Extent and decode
   ---------------------------------------------------------------------------

   --  The extent of an image that has no orientation.
   function Unoriented_Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
   begin
      Width  := 0;
      Height := 0;
      case Detect (Data) is
         when Unknown => return False;
         when JPEG | TIFF => return False;
         when PNG  => return Imagelib.Codecs.PNG.Extent (Data, Width, Height);
         when GIF  => return Imagelib.Codecs.GIF.Extent (Data, Width, Height);
         when BMP  => return Imagelib.Codecs.BMP.Extent (Data, Width, Height);
         when ICO  => return Imagelib.Codecs.ICO.Extent (Data, Width, Height);
         when PNM  => return Imagelib.Codecs.PNM.Extent (Data, Width, Height);
         when XPM  => return Imagelib.Codecs.XPM.Extent (Data, Width, Height);
         when WebP => return Imagelib.Codecs.WebP.Extent (Data, Width, Height);
         when SVG  =>
            if Is_Gzip (Data) then
               declare
                  Text  : Imagelib.Buffers.Byte_Array_Access;
                  Ok    : Boolean;
                  Known : Boolean;
               begin
                  SVG_Text (Data, Default_Limits, Text, Ok);
                  Known := Ok and then Imagelib.Codecs.SVG.Extent (Text.all, Width, Height);
                  Imagelib.Buffers.Free (Text);
                  return Known;
               end;
            end if;
            return Imagelib.Codecs.SVG.Extent (Data, Width, Height);
      end case;
   end Unoriented_Extent;

   function Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Orient : Boolean := True) return Boolean
   is
      Turn  : Imagelib.Codecs.Orientation := 1;
      Found : Boolean;
   begin
      Width  := 0;
      Height := 0;
      case Detect (Data) is
         when JPEG => Found := Imagelib.Codecs.JPEG.Extent (Data, Width, Height, Turn);
         when TIFF => Found := Imagelib.Codecs.TIFF.Extent (Data, Width, Height, Turn);
         when others => return Unoriented_Extent (Data, Width, Height);
      end case;
      if Found and then Orient and then Imagelib.Codecs.Swaps (Turn) then
         declare
            Stored_Width : constant Natural := Width;
         begin
            Width  := Height;
            Height := Stored_Width;
         end;
      end if;
      return Found;
   exception
      when others =>
         Width  := 0;
         Height := 0;
         return False;
   end Extent;

   procedure Fit
     (Width, Height : Positive;
      Max_Side      : Positive;
      Fit_Width     : out Positive;
      Fit_Height    : out Positive)
   is
   begin
      if Width >= Height then
         Fit_Width  := Max_Side;
         Fit_Height :=
           Positive'Max (1, Natural ((Long_Long_Integer (Height) * Long_Long_Integer (Max_Side)
                                      + Long_Long_Integer (Width) / 2) / Long_Long_Integer (Width)));
      else
         Fit_Height := Max_Side;
         Fit_Width  :=
           Positive'Max (1, Natural ((Long_Long_Integer (Width) * Long_Long_Integer (Max_Side)
                                      + Long_Long_Integer (Height) / 2) / Long_Long_Integer (Height)));
      end if;
   end Fit;

   procedure Render_SVG
     (Data     : Byte_Array;
      Result   : out Image;
      Status   : out Outcome;
      Links    : out Link_Areas.Vector;
      Max_Side : Natural;
      Bounds   : Limits)
   is
      W, H : Natural;
      Fit_W, Fit_H : Positive;
   begin
      if not Imagelib.Codecs.SVG.Extent (Data, W, H) then
         W := Default_SVG_Side;
         H := Default_SVG_Side;
      end if;
      if Max_Side = 0 then
         Fit_W := Positive'Max (1, W);
         Fit_H := Positive'Max (1, H);
      else
         Fit (Positive'Max (1, W), Positive'Max (1, H), Max_Side, Fit_W, Fit_H);
      end if;
      Links.Clear;
      if not Within (Fit_W, Fit_H, Bounds) then
         Result := (others => <>);
         Status := Over_Limit;
         return;
      end if;
      Imagelib.Codecs.SVG.Render (Data, Fit_W, Fit_H, Bounds, Result, Status, Links);
   end Render_SVG;

   --  Source turned as Turn says, to be seen upright.
   function Oriented (Source : Image; Turn : Imagelib.Codecs.Orientation) return Image is
      W      : constant Natural := Source.Width;
      H      : constant Natural := Source.Height;
      Result : Image :=
        (if Imagelib.Codecs.Swaps (Turn) then Blank (H, W) else Blank (W, H));
   begin
      if Turn = 1 then
         return Source;
      end if;
      for Y in 0 .. H - 1 loop
         for X in 0 .. W - 1 loop
            declare
               --  Where the stored pixel (X, Y) goes.
               To_X : constant Natural :=
                 (case Turn is
                     when 1 | 4 => X,
                     when 2 | 3 => W - 1 - X,
                     when 5 | 8 => Y,
                     when 6 | 7 => H - 1 - Y);
               To_Y : constant Natural :=
                 (case Turn is
                     when 1 | 2 => Y,
                     when 3 | 4 => H - 1 - Y,
                     when 5 | 6 => X,
                     when 7 | 8 => W - 1 - X);
               From : constant Natural := 4 * (Y * W + X);
               To   : constant Natural := 4 * (To_Y * Result.Width + To_X);
            begin
               for C in 0 .. 3 loop
                  Result.Pixels.Replace_Element (To + C, Source.Pixels.Element (From + C));
               end loop;
            end;
         end loop;
      end loop;
      return Result;
   end Oriented;

   procedure Decode
     (Data     : Byte_Array;
      Result   : out Image;
      Status   : out Outcome;
      Max_Side : Natural := 0;
      Upscale  : Boolean := False;
      Bounds   : Limits := Default_Limits;
      Orient   : Boolean := True)
   is
      Links : Link_Areas.Vector;
   begin
      Decode (Data, Result, Status, Links, Max_Side, Upscale, Bounds, Orient);
   end Decode;

   procedure Decode
     (Data     : Byte_Array;
      Result   : out Image;
      Status   : out Outcome;
      Links    : out Link_Areas.Vector;
      Max_Side : Natural := 0;
      Upscale  : Boolean := False;
      Bounds   : Limits := Default_Limits;
      Orient   : Boolean := True)
   is
      Kind : constant Format := Detect (Data);
      Turn : Imagelib.Codecs.Orientation := 1;
      --  The image's own size where a codec hands over a smaller one (JPEG).
      Full_W, Full_H : Natural := 0;
   begin
      Result := (others => <>);
      Links.Clear;
      if Data'Length > Offset (Bounds.Max_Input_Bytes) then
         Status := Over_Limit;
         return;
      end if;

      case Kind is
         when Unknown =>
            Status := Unknown_Format;
            return;
         when SVG =>
            if Is_Gzip (Data) then
               declare
                  Text : Imagelib.Buffers.Byte_Array_Access;
                  Ok   : Boolean;
               begin
                  SVG_Text (Data, Bounds, Text, Ok);
                  if not Ok then
                     Status := Malformed;
                     return;
                  end if;
                  Render_SVG (Text.all, Result, Status, Links, Max_Side, Bounds);
                  Imagelib.Buffers.Free (Text);
               exception
                  when others =>
                     Imagelib.Buffers.Free (Text);
                     raise;
               end;
            else
               Render_SVG (Data, Result, Status, Links, Max_Side, Bounds);
            end if;
            if Status /= Decoded then
               Links.Clear;
            end if;
            return;
         when PNG  => Imagelib.Codecs.PNG.Decode (Data, Bounds, Result, Status);
         when JPEG =>
            --  Told the size wanted, so a photo comes back near it and not
            --  at its own; only when it may not be scaled up afterwards.
            Imagelib.Codecs.JPEG.Decode
              (Data, Bounds, Result, Status, Turn, Full_W, Full_H,
               Wanted_Side => (if Upscale then 0 else Max_Side));
         when GIF  => Imagelib.Codecs.GIF.Decode (Data, Bounds, Result, Status);
         when BMP  => Imagelib.Codecs.BMP.Decode (Data, Bounds, Result, Status);
         when ICO  => Imagelib.Codecs.ICO.Decode (Data, Bounds, Result, Status);
         when PNM  => Imagelib.Codecs.PNM.Decode (Data, Bounds, Result, Status);
         when XPM  => Imagelib.Codecs.XPM.Decode (Data, Bounds, Result, Status);
         when TIFF => Imagelib.Codecs.TIFF.Decode (Data, Bounds, Result, Status, Turn);
         when WebP => Imagelib.Codecs.WebP.Decode (Data, Bounds, Result, Status);
      end case;

      if Status /= Decoded then
         Result := (others => <>);
         return;
      end if;
      --  Turned upright first, so what is fitted is the upright image.
      if Orient and then Turn /= 1 then
         Result := Oriented (Result, Turn);
      end if;
      --  A raster fitted to Max_Side: down when larger, up only if asked.
      if Max_Side > 0 and then Result.Width > 0 and then Result.Height > 0
        and then (Natural'Max (Result.Width, Result.Height) > Max_Side or else Upscale)
      then
         declare
            Fit_W, Fit_H : Positive;
         begin
            --  The fit of the image's own size, whatever smaller size a
            --  codec handed it over at.
            if Full_W = 0 or else Full_H = 0 then
               Fit (Result.Width, Result.Height, Max_Side, Fit_W, Fit_H);
            elsif Orient and then Imagelib.Codecs.Swaps (Turn) then
               Fit (Full_H, Full_W, Max_Side, Fit_W, Fit_H);
            else
               Fit (Full_W, Full_H, Max_Side, Fit_W, Fit_H);
            end if;
            if Fit_W /= Result.Width or else Fit_H /= Result.Height then
               Result := Scale (Result, Fit_W, Fit_H);
            end if;
         end;
      end if;
   exception
      --  A codec that raised has met input it did not expect, or memory ran
      --  out: no image, and no exception for the caller.
      when Error : others =>
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

   procedure Decode_File
     (Path     : String;
      Result   : out Image;
      Status   : out Outcome;
      Max_Side : Natural := 0;
      Upscale  : Boolean := False;
      Bounds   : Limits := Default_Limits;
      Orient   : Boolean := True)
   is
      use type Ada.Directories.File_Size;
      use type Ada.Directories.File_Kind;
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Result := (others => <>);
      if not Ada.Directories.Exists (Path)
        or else Ada.Directories.Kind (Path) /= Ada.Directories.Ordinary_File
      then
         Status := Unreadable;
         return;
      elsif Ada.Directories.Size (Path) > Ada.Directories.File_Size (Bounds.Max_Input_Bytes) then
         Status := Over_Limit;
         return;
      end if;
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path);
      declare
         type Buffer_Access is access Byte_Array;
         Length : constant Offset := Offset (Ada.Streams.Stream_IO.Size (File));
         Buffer : constant Buffer_Access := new Byte_Array (1 .. Length);
         Last   : Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Buffer.all, Last);
         Ada.Streams.Stream_IO.Close (File);
         if Last /= Length then
            Status := Unreadable;
            return;
         end if;
         Decode (Buffer.all, Result, Status, Max_Side, Upscale, Bounds, Orient);
      end;
   exception
      --  A file that went away, or could not be opened or read.
      when others =>
         if Ada.Streams.Stream_IO.Is_Open (File) then
            Ada.Streams.Stream_IO.Close (File);
         end if;
         Result := (others => <>);
         Status := Unreadable;
   end Decode_File;

   ---------------------------------------------------------------------------
   --  Scaling
   ---------------------------------------------------------------------------

   --  One output sample's sources along one axis: First .. Last, weighted.
   type Weight_Array is array (Natural range <>) of Float;

   type Span (Count : Natural) is record
      First   : Natural := 0;
      Weights : Weight_Array (0 .. Count) := [others => 0.0];
   end record;

   --  The sources of output sample Index, when Source samples become Target:
   --  the source area it covers (shrinking) or its two nearest (growing).
   --  Every source lies inside: the scaling passes read them all, a weightless
   --  one too, without index checks. So this is checked in every build.
   pragma Assertion_Policy (Post => Check);
   function Span_Of (Index, Source, Target : Positive) return Span
     with Post => Span_Of'Result.First + Span_Of'Result.Count < Source;

   function Span_Of (Index, Source, Target : Positive) return Span is
      Ratio : constant Float := Float (Source) / Float (Target);
   begin
      if Target <= Source then
         declare
            Low   : constant Float := Float (Index - 1) * Ratio;
            High  : constant Float := Float (Index) * Ratio;
            First : constant Natural := Natural (Float'Floor (Low));
            Last  : constant Natural := Natural'Min (Source - 1, Natural (Float'Ceiling (High)) - 1);
            Result : Span (Last - First);
         begin
            Result.First := First;
            for K in First .. Last loop
               Result.Weights (K - First) :=
                 (Float'Min (High, Float (K + 1)) - Float'Max (Low, Float (K))) / Ratio;
            end loop;
            return Result;
         end;
      else
         declare
            Centre : constant Float := (Float (Index) - 0.5) * Ratio - 0.5;
            Left   : constant Integer := Integer (Float'Floor (Centre));
            Frac   : constant Float := Centre - Float (Left);
            --  Past the last sample's centre, or with only one, there is no
            --  second source.
            Edge   : constant Boolean := Source = 1 or else Left >= Source - 1;
            Result : Span (if Edge then 0 else 1);
         begin
            if Edge then
               Result.First := Source - 1;
               Result.Weights := [0 => 1.0];
            elsif Left < 0 then
               Result.First := 0;
               Result.Weights := [1.0, 0.0];
            else
               Result.First := Left;
               Result.Weights := [1.0 - Frac, Frac];
            end if;
            return Result;
         end;
      end if;
   end Span_Of;

   function Scale (Source : Image; Width, Height : Positive) return Image is
      type Float_Array is array (Natural range <>) of Float;
      type Float_Access is access Float_Array;
      type Span_Access is access Span;
      type Span_Table is array (Positive range <>) of Span_Access;
      procedure Free is new Ada.Unchecked_Deallocation (Float_Array, Float_Access);
      procedure Free is new Ada.Unchecked_Deallocation (Span, Span_Access);
      SW : constant Natural := Source.Width;
      SH : constant Natural := Source.Height;
      Result : Image;
      --  Premultiplied RGBA, Width x SH after the horizontal pass.
      Wide    : Float_Access;
      Columns : Span_Table (1 .. Width);

      --  The horizontal pass: each source row's columns brought to Width,
      --  premultiplied.
      procedure Widen (Pixels : Byte_Array) is
      begin
         for Y in 0 .. SH - 1 loop
            for X in 1 .. Width loop
               declare
                  S     : Span renames Columns (X).all;
                  Red   : Float := 0.0;
                  Green : Float := 0.0;
                  Blue  : Float := 0.0;
                  Alpha : Float := 0.0;
                  Row   : constant Offset := Offset (4 * (Y * SW + S.First));
               begin
                  for K in 0 .. S.Count loop
                     declare
                        W : constant Float := S.Weights (K);
                     begin
                        if W > 0.0 then
                           declare
                              P : constant Offset := Row + Offset (4 * K);
                              A : constant Float := Float (Pixels (P + 3)) / 255.0;
                           begin
                              Red := Red + W * Float (Pixels (P)) * A;
                              Green := Green + W * Float (Pixels (P + 1)) * A;
                              Blue := Blue + W * Float (Pixels (P + 2)) * A;
                              Alpha := Alpha + W * A;
                           end;
                        end if;
                     end;
                  end loop;
                  declare
                     Q : constant Natural := 4 * (Y * Width + X - 1);
                  begin
                     Wide (Q) := Red;
                     Wide (Q + 1) := Green;
                     Wide (Q + 2) := Blue;
                     Wide (Q + 3) := Alpha;
                  end;
               end;
            end loop;
         end loop;
      end Widen;

      --  The vertical pass: the widened rows brought to Height, back to
      --  straight alpha.
      procedure Narrow (Pixels : in out Byte_Array) is
      begin
         for Y in 1 .. Height loop
            declare
               S : constant Span := Span_Of (Y, SH, Height);
            begin
               for X in 0 .. Width - 1 loop
                  declare
                     Acc : array (0 .. 3) of Float := [others => 0.0];
                     Q   : constant Offset := Offset (4 * ((Y - 1) * Width + X));
                  begin
                     for K in 0 .. S.Count loop
                        if S.Weights (K) > 0.0 then
                           for C in 0 .. 3 loop
                              Acc (C) := Acc (C) + S.Weights (K) * Wide (4 * ((S.First + K) * Width + X) + C);
                           end loop;
                        end if;
                     end loop;
                     --  Back to straight alpha.
                     if Acc (3) > 0.000_1 then
                        for C in 0 .. 2 loop
                           Pixels (Q + Offset (C)) :=
                             Byte (Integer'Max (0, Integer'Min (255, Integer (Acc (C) / Acc (3)))));
                        end loop;
                     end if;
                     Pixels (Q + 3) := Byte (Integer'Max (0, Integer'Min (255, Integer (Acc (3) * 255.0))));
                  end;
               end loop;
            end;
         end loop;
      end Narrow;

      --  An opaque picture -- a photo, most pictures -- needs no alpha
      --  weighting, and is scaled in whole numbers: each span's weights
      --  in 2 ** 14ths summing to exactly that, the horizontal pass's sums
      --  kept whole, the vertical pass rounding once at the end.
      Fraction : constant := 2 ** 14;
      type Fixed_Weights is array (Natural range <>) of Integer;
      type Fixed_Span (Count : Natural) is record
         First   : Natural := 0;
         Weights : Fixed_Weights (0 .. Count) := [others => 0];
      end record;
      type Fixed_Span_Access is access Fixed_Span;
      type Fixed_Table is array (Positive range <>) of Fixed_Span_Access;
      type Sum_Array is array (Natural range <>) of Integer;
      type Sum_Access is access Sum_Array;
      procedure Free is new Ada.Unchecked_Deallocation (Fixed_Span, Fixed_Span_Access);
      procedure Free is new Ada.Unchecked_Deallocation (Sum_Array, Sum_Access);
      Opaque     : Boolean := True;
      Fixed_Cols : Fixed_Table (1 .. Width);
      Sums       : Sum_Access;

      function Fixed_Of (S : Span) return Fixed_Span is
         Result : Fixed_Span (S.Count);
         Total  : Integer := 0;
         Most   : Natural := 0;
      begin
         Result.First := S.First;
         for K in 0 .. S.Count loop
            Result.Weights (K) := Integer (S.Weights (K) * Float (Fraction));
            Total := Total + Result.Weights (K);
            if Result.Weights (K) > Result.Weights (Most) then
               Most := K;
            end if;
         end loop;
         --  What rounding lost or added goes to the heaviest source.
         Result.Weights (Most) := Result.Weights (Most) + (Fraction - Total);
         return Result;
      end Fixed_Of;

      procedure Check_Opaque (Pixels : Byte_Array) is
         I : Offset := Pixels'First + 3;
      begin
         while I <= Pixels'Last loop
            if Pixels (I) /= 255 then
               Opaque := False;
               return;
            end if;
            I := I + 4;
         end loop;
      end Check_Opaque;

      procedure Widen_Opaque (Pixels : Byte_Array) is
         pragma Suppress (Index_Check);
         pragma Suppress (Overflow_Check);
         pragma Suppress (Range_Check);
         Q : Natural := 0;
      begin
         for Y in 0 .. SH - 1 loop
            for X in 1 .. Width loop
               declare
                  S     : Fixed_Span renames Fixed_Cols (X).all;
                  Red   : Integer := 0;
                  Green : Integer := 0;
                  Blue  : Integer := 0;
                  P     : Offset := Pixels'First + Offset (4 * (Y * SW + S.First));
               begin
                  for K in 0 .. S.Count loop
                     Red := Red + S.Weights (K) * Integer (Pixels (P));
                     Green := Green + S.Weights (K) * Integer (Pixels (P + 1));
                     Blue := Blue + S.Weights (K) * Integer (Pixels (P + 2));
                     P := P + 4;
                  end loop;
                  Sums (Q) := Red;
                  Sums (Q + 1) := Green;
                  Sums (Q + 2) := Blue;
                  Q := Q + 3;
               end;
            end loop;
         end loop;
      end Widen_Opaque;

      procedure Narrow_Opaque (Pixels : in out Byte_Array) is
         pragma Suppress (Index_Check);
         pragma Suppress (Overflow_Check);
         pragma Suppress (Range_Check);
         Half : constant Long_Long_Integer := Long_Long_Integer (Fraction) * Long_Long_Integer (Fraction) / 2;
         Q    : Offset := Pixels'First;
      begin
         for Y in 1 .. Height loop
            declare
               S : constant Fixed_Span := Fixed_Of (Span_Of (Y, SH, Height));
            begin
               for X in 0 .. Width - 1 loop
                  for C in 0 .. 2 loop
                     declare
                        Acc : Long_Long_Integer := Half;
                     begin
                        for K in 0 .. S.Count loop
                           Acc := Acc + Long_Long_Integer (S.Weights (K))
                                        * Long_Long_Integer (Sums (3 * ((S.First + K) * Width + X) + C));
                        end loop;
                        Pixels (Q + Offset (C)) :=
                          Byte (Long_Long_Integer'Max
                                  (0, Long_Long_Integer'Min (255, Acc / (Long_Long_Integer (Fraction) ** 2))));
                     end;
                  end loop;
                  Pixels (Q + 3) := 255;
                  Q := Q + 4;
               end loop;
            end;
         end loop;
      end Narrow_Opaque;

      procedure Release is
      begin
         Free (Wide);
         Free (Sums);
         for Column of Columns loop
            Free (Column);
         end loop;
         for Column of Fixed_Cols loop
            Free (Column);
         end loop;
      end Release;
   begin
      if SW = 0 or else SH = 0 then
         return Blank (Width, Height);
      elsif SW = Width and then SH = Height then
         return Source;
      end if;
      for X in Columns'Range loop
         Columns (X) := new Span'(Span_Of (X, SW, Width));
      end loop;
      Imagelib.Buffers.Query (Source.Pixels, Check_Opaque'Access);
      if Opaque then
         for X in Fixed_Cols'Range loop
            Fixed_Cols (X) := new Fixed_Span'(Fixed_Of (Columns (X).all));
         end loop;
         Sums := new Sum_Array (0 .. 3 * Width * SH - 1);
         Imagelib.Buffers.Query (Source.Pixels, Widen_Opaque'Access);
         Imagelib.Buffers.Fill (Result, Width, Height, Narrow_Opaque'Access);
      else
         Wide := new Float_Array (0 .. 4 * Width * SH - 1);
         Imagelib.Buffers.Query (Source.Pixels, Widen'Access);
         Imagelib.Buffers.Fill (Result, Width, Height, Narrow'Access);
      end if;
      Release;
      return Result;
   exception
      when others =>
         Release;
         raise;
   end Scale;

end Imagelib;
