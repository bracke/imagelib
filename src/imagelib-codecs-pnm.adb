with Imagelib.Buffers;
with Imagelib.Failures;

package body Imagelib.Codecs.PNM is

   use type Ada.Streams.Stream_Element_Offset;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   subtype Big is Long_Long_Integer;

   --  The largest maxval: samples are at most 16 bits.
   Max_Maxval : constant := 65_535;

   --  What the pixels are, after the header.
   type Tuple is (Black_And_White, Grey, Grey_Alpha, RGB, RGB_Alpha);

   Depth_Of : constant array (Tuple) of Natural := [1, 1, 2, 3, 4];

   --  A header read: the kind ('1' .. '7'), size, maxval and tuple, and
   --  where the raster starts.
   type Header is record
      Kind    : Character := ' ';
      Width   : Natural := 0;
      Height  : Natural := 0;
      Maxval  : Natural := 1;
      Pixels  : Tuple := Grey;
      Raster  : Big := 0;
   end record;

   function At_Index (Data : Byte_Array; Index : Big) return Character is
     (Character'Val (Data (Data'First + Offset (Index))));

   function Is_Space (C : Character) return Boolean is
     (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR | ASCII.VT | ASCII.FF);

   --  A cursor over Data's text, zero-based.
   type Cursor is record
      Position : Big := 0;
   end record;

   --  Past white space and comments (a '#' to the end of its line).
   procedure Skip (Data : Byte_Array; Where : in out Cursor) is
      Length : constant Big := Big (Data'Length);
   begin
      while Where.Position < Length loop
         if Is_Space (At_Index (Data, Where.Position)) then
            Where.Position := Where.Position + 1;
         elsif At_Index (Data, Where.Position) = '#' then
            while Where.Position < Length and then At_Index (Data, Where.Position) not in ASCII.LF | ASCII.CR loop
               Where.Position := Where.Position + 1;
            end loop;
         else
            exit;
         end if;
      end loop;
   end Skip;

   --  A decimal number after white space and comments, at most Max.
   procedure Read_Number (Data : Byte_Array; Where : in out Cursor; Max : Big; Value : out Big; Ok : out Boolean) is
      Length : constant Big := Big (Data'Length);
   begin
      Value := 0;
      Ok := False;
      Skip (Data, Where);
      while Where.Position < Length and then At_Index (Data, Where.Position) in '0' .. '9' loop
         Value := Value * 10 + Character'Pos (At_Index (Data, Where.Position)) - Character'Pos ('0');
         if Value > Max then
            Ok := False;
            return;
         end if;
         Where.Position := Where.Position + 1;
         Ok := True;
      end loop;
   end Read_Number;

   --  A word (up to white space) after white space and comments.
   function Read_Word (Data : Byte_Array; Where : in out Cursor) return String is
      Length : constant Big := Big (Data'Length);
      First  : Big;
   begin
      Skip (Data, Where);
      First := Where.Position;
      while Where.Position < Length and then Where.Position - First < 64
        and then not Is_Space (At_Index (Data, Where.Position))
      loop
         Where.Position := Where.Position + 1;
      end loop;
      return Result : String (1 .. Natural (Where.Position - First)) do
         for I in Result'Range loop
            Result (I) := At_Index (Data, First + Big (I) - 1);
         end loop;
      end return;
   end Read_Word;

   --  The PAM header's fields, from after "P7" to ENDHDR's line end.
   procedure Read_PAM (Data : Byte_Array; Where : in out Cursor; Result : in out Header; Status : out Outcome) is
      Length   : constant Big := Big (Data'Length);
      Width    : Big := 0;
      Height   : Big := 0;
      Depth    : Big := 0;
      Maxval   : Big := 0;
      Has_Type : Boolean := False;
      Ok       : Boolean := True;
   begin
      Status := Malformed;
      loop
         declare
            Key : constant String := Read_Word (Data, Where);
         begin
            if Key = "ENDHDR" then
               --  The raster starts after the end of this line.
               while Where.Position < Length and then At_Index (Data, Where.Position) /= ASCII.LF loop
                  Where.Position := Where.Position + 1;
               end loop;
               Where.Position := Where.Position + 1;
               exit;
            elsif Key = "WIDTH" then
               Read_Number (Data, Where, Big (Natural'Last), Width, Ok);
            elsif Key = "HEIGHT" then
               Read_Number (Data, Where, Big (Natural'Last), Height, Ok);
            elsif Key = "DEPTH" then
               Read_Number (Data, Where, 255, Depth, Ok);
            elsif Key = "MAXVAL" then
               Read_Number (Data, Where, Max_Maxval, Maxval, Ok);
            elsif Key = "TUPLTYPE" then
               declare
                  Name : constant String := Read_Word (Data, Where);
               begin
                  Has_Type := True;
                  if Name = "BLACKANDWHITE" then
                     Result.Pixels := Black_And_White;
                  elsif Name = "GRAYSCALE" then
                     Result.Pixels := Grey;
                  elsif Name in "BLACKANDWHITE_ALPHA" | "GRAYSCALE_ALPHA" then
                     Result.Pixels := Grey_Alpha;
                  elsif Name = "RGB" then
                     Result.Pixels := RGB;
                  elsif Name = "RGB_ALPHA" then
                     Result.Pixels := RGB_Alpha;
                  else
                     --  CMYK and the like: a valid PAM this decoder does
                     --  not know how to show.
                     Status := Unsupported;
                     return;
                  end if;
               end;
            else
               return;  --  an unknown field, or the end of the data
            end if;
            if not Ok then
               return;
            end if;
         end;
      end loop;
      if not Has_Type then
         --  Without a TUPLTYPE, the depth says what the samples are.
         case Depth is
            when 1 => Result.Pixels := Grey;
            when 2 => Result.Pixels := Grey_Alpha;
            when 3 => Result.Pixels := RGB;
            when 4 => Result.Pixels := RGB_Alpha;
            when others => return;
         end case;
      end if;
      if Width < 1 or else Height < 1 or else Maxval < 1 or else Depth /= Big (Depth_Of (Result.Pixels)) then
         return;
      end if;
      Result.Width := Natural (Width);
      Result.Height := Natural (Height);
      Result.Maxval := Natural (Maxval);
      Result.Raster := Where.Position;
      Status := Decoded;
   end Read_PAM;

   procedure Read_Header (Data : Byte_Array; Result : out Header; Status : out Outcome) is
      Where  : Cursor := (Position => 2);
      Width  : Big;
      Height : Big;
      Maxval : Big := 1;
      Ok     : Boolean;
   begin
      Result := (others => <>);
      Status := Malformed;
      if Data'Length < 3 or else At_Index (Data, 0) /= 'P' or else At_Index (Data, 1) not in '1' .. '7' then
         return;
      end if;
      Result.Kind := At_Index (Data, 1);
      if Result.Kind = '7' then
         Read_PAM (Data, Where, Result, Status);
         return;
      end if;
      Read_Number (Data, Where, Big (Natural'Last), Width, Ok);
      if Ok then
         Read_Number (Data, Where, Big (Natural'Last), Height, Ok);
      end if;
      if Ok and then Result.Kind not in '1' | '4' then
         Read_Number (Data, Where, Max_Maxval, Maxval, Ok);
      end if;
      if not Ok or else Width < 1 or else Height < 1 or else Maxval < 1 then
         return;
      end if;
      Result.Width := Natural (Width);
      Result.Height := Natural (Height);
      Result.Maxval := Natural (Maxval);
      Result.Pixels :=
        (case Result.Kind is
            when '1' | '4' => Black_And_White,
            when '2' | '5' => Grey,
            when others    => RGB);
      --  A raw raster starts after the one white space character that ends
      --  the header.
      Result.Raster := Where.Position + 1;
      Status := Decoded;
   end Read_Header;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      Head   : Header;
      Status : Outcome;
   begin
      Read_Header (Data, Head, Status);
      Width := Head.Width;
      Height := Head.Height;
      return Status = Decoded;
   exception
      --  Every index is checked; this is for what a check missed.
      when others =>
         Width := 0;
         Height := 0;
         return False;
   end Extent;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      Head   : Header;
      Length : constant Big := Big (Data'Length);
   begin
      Result := (others => <>);
      Read_Header (Data, Head, Status);
      if Status /= Decoded then
         return;
      elsif not Within (Head.Width, Head.Height, Bounds)
        or else Big (Head.Width) * Big (Head.Height) * 4 > Big (Natural'Last)
      then
         Status := Over_Limit;
         return;
      end if;
      Status := Malformed;

      declare
         W        : constant Natural := Head.Width;
         H        : constant Natural := Head.Height;
         Depth    : constant Natural := Depth_Of (Head.Pixels);
         Wide     : constant Boolean := Head.Maxval > 255;
         Plain    : constant Boolean := Head.Kind in '1' .. '3';
         Where    : Cursor := (Position => Head.Raster - 1);
         Samples  : array (0 .. 3) of Natural := [others => 0];
         Position : Big := Head.Raster;

         --  A sample brought from 0 .. Maxval to 0 .. 255, rounded; one
         --  above Maxval counts as Maxval.
         function To_8 (Value : Natural) return Byte is
           (Byte ((Natural'Min (Value, Head.Maxval) * 255 + Head.Maxval / 2) / Head.Maxval));

         Valid : Boolean := True;

         --  Read the raster into Pixels; Valid False when a plain one breaks.
         procedure Paint (Pixels : in out Byte_Array) is

            procedure Put (X, Y : Natural; R, G, B, A : Byte) with Inline is
               At_Pixel : constant Offset := 4 * (Offset (Y) * Offset (W) + Offset (X));
            begin
               Pixels (At_Pixel) := R;
               Pixels (At_Pixel + 1) := G;
               Pixels (At_Pixel + 2) := B;
               Pixels (At_Pixel + 3) := A;
            end Put;
         begin
            if not Plain and then Head.Kind /= '4' and then not Wide and then Head.Maxval = 255 then
               --  Bytes at full range, which To_8 keeps as they are.
               for P in 0 .. Offset (W) * Offset (H) - 1 loop
                  declare
                     From : constant Offset := Data'First + Offset (Head.Raster) + P * Offset (Depth);
                     To   : constant Offset := 4 * P;
                  begin
                     case Head.Pixels is
                        when Black_And_White | Grey =>
                           Pixels (To .. To + 2) := [others => Data (From)];
                           Pixels (To + 3) := 255;
                        when Grey_Alpha =>
                           Pixels (To .. To + 2) := [others => Data (From)];
                           Pixels (To + 3) := Data (From + 1);
                        when RGB =>
                           Pixels (To .. To + 2) := Data (From .. From + 2);
                           Pixels (To + 3) := 255;
                        when RGB_Alpha =>
                           Pixels (To .. To + 3) := Data (From .. From + 3);
                     end case;
                  end;
               end loop;
               return;
            end if;
            for Y in 0 .. H - 1 loop
               for X in 0 .. W - 1 loop
                  if Head.Kind = '4' then
                     --  Bits packed eight a byte, each row starting a byte;
                     --  1 is black.
                     declare
                        Value : constant Natural :=
                          Natural
                            (Data (Data'First + Offset (Head.Raster + Big (Y) * Big ((W + 7) / 8) + Big (X / 8))));
                     begin
                        Samples (0) := 1 - (Value / 2 ** (7 - X mod 8)) mod 2;
                     end;
                  elsif Head.Kind = '1' then
                     --  Each 0 or 1 is a pixel, white space between optional.
                     Skip (Data, Where);
                     if Where.Position >= Length or else At_Index (Data, Where.Position) not in '0' | '1' then
                        Valid := False;
                        return;
                     end if;
                     Samples (0) := (if At_Index (Data, Where.Position) = '1' then 0 else 1);
                     Where.Position := Where.Position + 1;
                  elsif Plain then
                     for C in 0 .. Depth - 1 loop
                        declare
                           Value : Big;
                           Ok    : Boolean;
                        begin
                           Read_Number (Data, Where, Max_Maxval, Value, Ok);
                           if not Ok then
                              Valid := False;
                              return;
                           end if;
                           Samples (C) := Natural (Value);
                        end;
                     end loop;
                  else
                     for C in 0 .. Depth - 1 loop
                        if Wide then
                           Samples (C) := 256 * Natural (Data (Data'First + Offset (Position)))
                             + Natural (Data (Data'First + Offset (Position + 1)));
                           Position := Position + 2;
                        else
                           Samples (C) := Natural (Data (Data'First + Offset (Position)));
                           Position := Position + 1;
                        end if;
                     end loop;
                  end if;
                  case Head.Pixels is
                     when Black_And_White | Grey =>
                        Put (X, Y, To_8 (Samples (0)), To_8 (Samples (0)), To_8 (Samples (0)), 255);
                     when Grey_Alpha =>
                        Put (X, Y, To_8 (Samples (0)), To_8 (Samples (0)), To_8 (Samples (0)), To_8 (Samples (1)));
                     when RGB =>
                        Put (X, Y, To_8 (Samples (0)), To_8 (Samples (1)), To_8 (Samples (2)), 255);
                     when RGB_Alpha =>
                        Put (X, Y, To_8 (Samples (0)), To_8 (Samples (1)), To_8 (Samples (2)), To_8 (Samples (3)));
                  end case;
               end loop;
            end loop;
         end Paint;
      begin
         if not Plain then
            declare
               Need : constant Big :=
                 (if Head.Kind = '4' then Big ((W + 7) / 8) * Big (H)
                  else Big (W) * Big (H) * Big (Depth) * (if Wide then 2 else 1));
            begin
               if Head.Raster + Need > Length then
                  return;  --  truncated
               end if;
            end;
         end if;
         Imagelib.Buffers.Fill (Result, W, H, Paint'Access);
         if not Valid then
            Result := (others => <>);
            return;
         end if;
         Status := Decoded;
      end;
   exception
      --  Every index above is checked against the data; this is for what a
      --  check missed, never to escape.
      when Error : others =>
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

end Imagelib.Codecs.PNM;
