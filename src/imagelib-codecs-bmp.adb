with Interfaces;

with Imagelib.Buffers;
with Imagelib.Failures;

package body Imagelib.Codecs.BMP is

   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_64;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  Positions and sizes are worked out in 64 bits: a header's 32-bit
   --  values multiplied together cannot overflow it.
   subtype Big is Long_Long_Integer;

   subtype Word is Interfaces.Unsigned_64;

   --  Compression values.
   BI_RGB            : constant := 0;
   BI_RLE8           : constant := 1;
   BI_RLE4           : constant := 2;
   BI_BITFIELDS      : constant := 3;
   BI_ALPHABITFIELDS : constant := 6;

   --  The red, green, blue and alpha masks of a 16- or 32-bit pixel.
   type Mask_Set is array (0 .. 3) of Word;

   --  What a DIB's header says, positions zero-based in the data.
   type Info is record
      Width         : Natural := 0;
      Height        : Natural := 0;
      Top_Down      : Boolean := False;
      Bits          : Natural := 0;
      Compression   : Big := BI_RGB;
      Masks         : Mask_Set := [others => 0];
      --  Where the colour table starts, the bytes an entry takes, and the
      --  entries it declares (the palette of a paletted image; a table a
      --  16- to 32-bit image may carry is skipped, unused).
      Table_At      : Big := 0;
      Entry_Size    : Big := 4;
      Table_Entries : Big := 0;
   end record;

   --  The byte at zero-based Index, which the caller has checked is in Data.
   function At_Index (Data : Byte_Array; Index : Big) return Big is (Big (Data (Data'First + Offset (Index))));

   function U16 (Data : Byte_Array; Index : Big) return Big is
     (At_Index (Data, Index) + 256 * At_Index (Data, Index + 1));

   function U32 (Data : Byte_Array; Index : Big) return Big is
     (U16 (Data, Index) + 65_536 * U16 (Data, Index + 2));

   --  A two's-complement 32-bit value.
   function I32 (Data : Byte_Array; Index : Big) return Big is
     (if U32 (Data, Index) >= 2 ** 31 then U32 (Data, Index) - 2 ** 32 else U32 (Data, Index));

   --  Read the DIB header starting at zero-based DIB, and its masks. For an
   --  icon, the height is halved: the header's covers the AND mask too.
   procedure Read_Info (Data : Byte_Array; DIB : Big; Icon : Boolean; Result : out Info; Status : out Outcome) is
      Length : constant Big := Big (Data'Length);
      Size   : Big;
      Width  : Big;
      Height : Big;
      Used   : Big := 0;
   begin
      Result := (others => <>);
      Status := Malformed;
      if DIB + 4 > Length then
         return;
      end if;
      Size := U32 (Data, DIB);
      if Size = 12 then
         if DIB + Size > Length then
            return;
         end if;
         Width := U16 (Data, DIB + 4);
         Height := U16 (Data, DIB + 6);
         Result.Bits := Natural (U16 (Data, DIB + 10));
         Result.Entry_Size := 3;
         Result.Table_At := DIB + 12;
      elsif Size in 40 | 52 | 56 | 108 | 124 then
         if DIB + Size > Length then
            return;
         end if;
         Width := I32 (Data, DIB + 4);
         Height := I32 (Data, DIB + 8);
         Result.Bits := Natural (U16 (Data, DIB + 14));
         Result.Compression := U32 (Data, DIB + 16);
         Used := U32 (Data, DIB + 32);
         Result.Table_At := DIB + Size;
         if Result.Compression in BI_BITFIELDS | BI_ALPHABITFIELDS then
            declare
               Count : constant Big :=
                 (if Result.Compression = BI_ALPHABITFIELDS or else Size >= 56 then 4 else 3);
            begin
               if Size = 40 then
                  --  The masks follow a BITMAPINFOHEADER, before any table.
                  if DIB + 40 + 4 * Count > Length then
                     return;
                  end if;
                  Result.Table_At := DIB + 40 + 4 * Count;
               end if;
               for C in 0 .. Count - 1 loop
                  Result.Masks (Natural (C)) := Word (U32 (Data, DIB + 40 + 4 * C));
               end loop;
            end;
         end if;
      elsif Size in 16 | 64 then
         --  OS/2 2.x headers: their compressions differ from Windows'.
         Status := Unsupported;
         return;
      else
         Status := (if Size > 124 then Unsupported else Malformed);
         return;
      end if;

      if Height < 0 then
         Result.Top_Down := True;
         Height := -Height;
      end if;
      if Icon then
         Height := Height / 2;
      end if;
      if Width < 1 or else Height < 1 or else Width > Big (Natural'Last) or else Height > Big (Natural'Last) then
         return;
      end if;
      Result.Width := Natural (Width);
      Result.Height := Natural (Height);

      case Result.Compression is
         when BI_RGB =>
            if Result.Bits = 0 then
               Status := Unsupported;  --  JPEG or PNG inside
               return;
            elsif Result.Bits not in 1 | 4 | 8 | 16 | 24 | 32 or else (Size = 12 and then Result.Bits in 16 | 32) then
               return;
            end if;
         when BI_RLE8 | BI_RLE4 =>
            if Result.Bits /= (if Result.Compression = BI_RLE8 then 8 else 4) or else Result.Top_Down then
               return;
            end if;
         when BI_BITFIELDS | BI_ALPHABITFIELDS =>
            if Result.Bits not in 16 | 32 then
               Status := Unsupported;
               return;
            end if;
         when others =>
            --  JPEG, PNG, CMYK and the like.
            Status := Unsupported;
            return;
      end case;

      if Result.Bits <= 8 then
         Result.Table_Entries := (if Used in 1 .. 2 ** Result.Bits then Used else 2 ** Result.Bits);
      else
         Result.Table_Entries := Used;
      end if;
      Status := Decoded;
   end Read_Info;

   --  Whether Width x Height is within Bounds and its RGBA fits a vector.
   function Allowed (Width, Height : Natural; Bounds : Limits) return Boolean is
     (Within (Width, Height, Bounds) and then Big (Width) * Big (Height) * 4 <= Big (Natural'Last));

   --  A channel's place in a pixel: its shift, and its largest value there.
   type Channel is record
      Shift : Natural := 0;
      Max   : Word := 0;
   end record;

   function Channel_Of (Mask : Word) return Channel is
      Result : Channel;
   begin
      if Mask /= 0 then
         while (Interfaces.Shift_Right (Mask, Result.Shift) and 1) = 0 loop
            Result.Shift := Result.Shift + 1;
         end loop;
         Result.Max := Interfaces.Shift_Right (Mask, Result.Shift);
      end if;
      return Result;
   end Channel_Of;

   --  A masked channel of Value, scaled from its own width to 8 bits.
   function Extract (Value : Word; Mask : Word; Place : Channel) return Byte is
      V : constant Word := Interfaces.Shift_Right (Value and Mask, Place.Shift);
   begin
      if Place.Max = 0 then
         return 0;  --  a channel with no bits
      elsif Place.Max = 255 then
         return Byte (V);
      end if;
      return Byte ((V * 255 + Place.Max / 2) / Place.Max);
   end Extract;

   --  Decode the pixels of a DIB described by Head, its colour data at
   --  zero-based Pixels_At, its colour table ending at Table_End at most.
   --  Has_Alpha says whether the pixels carried alpha; Colour_End is where
   --  their data ends (an icon's AND mask follows).
   procedure Decode_Pixels
     (Data       : Byte_Array;
      Head       : Info;
      Pixels_At  : Big;
      Table_End  : Big;
      Result     : out Image;
      Status     : out Outcome;
      Has_Alpha  : out Boolean;
      Colour_End : out Big)
   is
      Length  : constant Big := Big (Data'Length);
      W       : constant Natural := Head.Width;
      H       : constant Natural := Head.Height;
      Palette : array (0 .. 255, 0 .. 2) of Byte := [others => [others => 0]];
      Colours : Natural := 0;
      --  The pixels as they are decoded, into Result when they all are.
      Canvas  : Imagelib.Buffers.Byte_Array_Access;

      procedure Put (X, Y : Natural; R, G, B, A : Byte) is
         At_Pixel : constant Offset := 4 * (Offset (Y) * Offset (W) + Offset (X));
      begin
         Canvas (At_Pixel) := R;
         Canvas (At_Pixel + 1) := G;
         Canvas (At_Pixel + 2) := B;
         Canvas (At_Pixel + 3) := A;
      end Put;

      --  A palette entry; one past the table is opaque black.
      procedure Put_Index (X, Y : Natural; Index : Natural) is
      begin
         if Index < Colours then
            Put (X, Y, Palette (Index, 0), Palette (Index, 1), Palette (Index, 2), 255);
         else
            Put (X, Y, 0, 0, 0, 255);
         end if;
      end Put_Index;

      --  The output row of the R'th row in the data.
      function Row_Of (R : Natural) return Natural is (if Head.Top_Down then R else H - 1 - R);

      procedure Decode_RLE is
         Position : Big := Pixels_At;
         X        : Natural := 0;
         R        : Natural := 0;
         Four     : constant Boolean := Head.Compression = BI_RLE4;

         --  The I'th index of a run whose bytes start at First.
         function Index_At (First : Big; I : Natural) return Natural is
           (if not Four then Natural (At_Index (Data, First + Big (I)))
            elsif I mod 2 = 0 then Natural (At_Index (Data, First + Big (I / 2)) / 16)
            else Natural (At_Index (Data, First + Big (I / 2)) mod 16));
      begin
         --  Pixels a run skips (a delta, a short line) stay transparent, as
         --  browsers leave them.
         while R < H loop
            if Position + 2 > Length then
               return;  --  truncated before the end of the bitmap
            end if;
            declare
               Count : constant Natural := Natural (At_Index (Data, Position));
               Value : constant Natural := Natural (At_Index (Data, Position + 1));
            begin
               Position := Position + 2;
               if Count > 0 then
                  for I in 0 .. Natural'Min (Count, W - X) - 1 loop
                     Put_Index (X + I, Row_Of (R), (if not Four then Value elsif I mod 2 = 0 then Value / 16
                                                    else Value mod 16));
                  end loop;
                  X := Natural'Min (W, X + Count);
               elsif Value = 0 then
                  X := 0;
                  R := R + 1;
               elsif Value = 1 then
                  exit;
               elsif Value = 2 then
                  if Position + 2 > Length then
                     return;
                  end if;
                  X := Natural'Min (W, X + Natural (At_Index (Data, Position)));
                  R := R + Natural (At_Index (Data, Position + 1));
                  Position := Position + 2;
               else
                  declare
                     Bytes : constant Big := (if Four then Big (Value + 1) / 2 else Big (Value));
                  begin
                     if Position + Bytes > Length then
                        return;
                     end if;
                     for I in 0 .. Natural'Min (Value, W - X) - 1 loop
                        Put_Index (X + I, Row_Of (R), Index_At (Position, I));
                     end loop;
                     X := Natural'Min (W, X + Value);
                     Position := Position + Bytes + Bytes mod 2;
                  end;
               end if;
            end;
         end loop;
         Status := Decoded;
      end Decode_RLE;

      procedure Decode_Rows is
         Stride     : constant Big := (Big (W) * Big (Head.Bits) + 31) / 32 * 4;
         Masks      : Mask_Set := Head.Masks;
         Places     : array (0 .. 3) of Channel;
         Use_Alpha  : Boolean := False;
      begin
         if Pixels_At + Stride * Big (H - 1) + (Big (W) * Big (Head.Bits) + 7) / 8 > Length then
            return;  --  truncated (the last row's padding may be missing)
         end if;
         Colour_End := Pixels_At + Stride * Big (H);

         if Head.Compression = BI_RGB and then Head.Bits = 16 then
            Masks := [16#7C00#, 16#03E0#, 16#001F#, 0];
         elsif Head.Compression = BI_RGB and then Head.Bits = 32 then
            --  The fourth byte is alpha only if some pixel's is non-zero:
            --  otherwise it is padding, and the image opaque, as browsers
            --  read it.
            Masks := [16#00FF_0000#, 16#0000_FF00#, 16#0000_00FF#, 0];
            for R in 0 .. Big (H) - 1 loop
               for X in 0 .. Big (W) - 1 loop
                  if At_Index (Data, Pixels_At + R * Stride + 4 * X + 3) /= 0 then
                     Use_Alpha := True;
                  end if;
               end loop;
            end loop;
            if Use_Alpha then
               Masks (3) := 16#FF00_0000#;
            end if;
         end if;
         for C in Places'Range loop
            Places (C) := Channel_Of (Masks (C));
         end loop;
         Has_Alpha := Masks (3) /= 0;

         for R in 0 .. H - 1 loop
            declare
               Line : constant Big := Pixels_At + Big (R) * Stride;
               Y    : constant Natural := Row_Of (R);
            begin
               for X in 0 .. W - 1 loop
                  case Head.Bits is
                     when 1 | 4 | 8 =>
                        declare
                           Bit   : constant Big := Big (X) * Big (Head.Bits);
                           Value : constant Natural := Natural (At_Index (Data, Line + Bit / 8));
                           Shift : constant Natural := 8 - Head.Bits - Natural (Bit mod 8);
                        begin
                           Put_Index (X, Y, (Value / 2 ** Shift) mod 2 ** Head.Bits);
                        end;
                     when 24 =>
                        Put (X, Y, Byte (At_Index (Data, Line + 3 * Big (X) + 2)),
                             Byte (At_Index (Data, Line + 3 * Big (X) + 1)), Byte (At_Index (Data, Line + 3 * Big (X))),
                             255);
                     when others =>
                        declare
                           Value : constant Word :=
                             (if Head.Bits = 16 then Word (U16 (Data, Line + 2 * Big (X)))
                              else Word (U32 (Data, Line + 4 * Big (X))));
                        begin
                           Put (X, Y, Extract (Value, Masks (0), Places (0)), Extract (Value, Masks (1), Places (1)),
                                Extract (Value, Masks (2), Places (2)),
                                (if Masks (3) = 0 then 255 else Extract (Value, Masks (3), Places (3))));
                        end;
                  end case;
               end loop;
            end;
         end loop;
         Status := Decoded;
      end Decode_Rows;
   begin
      Result := (others => <>);
      Status := Malformed;
      Has_Alpha := False;
      Colour_End := Length;
      if Head.Bits <= 8 then
         Colours := Natural (Big'Max (0, Big'Min (Head.Table_Entries, (Big'Min (Table_End, Length) - Head.Table_At)
                                                                       / Head.Entry_Size)));
         if Colours = 0 then
            return;
         end if;
         for I in 0 .. Colours - 1 loop
            for C in 0 .. 2 loop
               --  Stored blue, green, red.
               Palette (I, 2 - C) := Byte (At_Index (Data, Head.Table_At + Big (I) * Head.Entry_Size + Big (C)));
            end loop;
         end loop;
      end if;
      --  Pixels a run skips stay transparent black, as Blank's are.
      Canvas := new Byte_Array (0 .. 4 * Offset (W) * Offset (H) - 1);
      Canvas.all := [others => 0];
      if Head.Compression in BI_RLE8 | BI_RLE4 then
         Decode_RLE;
      else
         Decode_Rows;
      end if;
      if Status = Decoded then
         Result.Width := W;
         Result.Height := H;
         Imagelib.Buffers.Store (Result.Pixels, Canvas.all);
      end if;
      Imagelib.Buffers.Free (Canvas);
   exception
      when others =>
         Imagelib.Buffers.Free (Canvas);
         raise;
   end Decode_Pixels;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      Head   : Info;
      Status : Outcome := Malformed;
   begin
      if Data'Length >= 18 and then At_Index (Data, 0) = Character'Pos ('B')
        and then At_Index (Data, 1) = Character'Pos ('M')
      then
         Read_Info (Data, 14, False, Head, Status);
      end if;
      Width := (if Status = Decoded then Head.Width else 0);
      Height := (if Status = Decoded then Head.Height else 0);
      return Status = Decoded;
   end Extent;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      Head       : Info;
      Has_Alpha  : Boolean;
      Colour_End : Big;
   begin
      Result := (others => <>);
      Status := Malformed;
      if Data'Length < 18 or else At_Index (Data, 0) /= Character'Pos ('B')
        or else At_Index (Data, 1) /= Character'Pos ('M')
      then
         return;
      end if;
      Read_Info (Data, 14, False, Head, Status);
      if Status /= Decoded then
         return;
      elsif not Allowed (Head.Width, Head.Height, Bounds) then
         Status := Over_Limit;
         return;
      end if;
      declare
         Pixels_At : constant Big := U32 (Data, 10);
      begin
         --  The table runs up to the pixels, when they follow it.
         Decode_Pixels
           (Data, Head, Pixels_At, (if Pixels_At > Head.Table_At then Pixels_At else Big (Data'Length)), Result,
            Status, Has_Alpha, Colour_End);
      end;
   exception
      --  Every index above is checked against the data; this is for what a
      --  check missed, never to escape.
      when Error : others =>
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

   function Icon_Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Depth  : out Natural) return Boolean
   is
      Head   : Info;
      Status : Outcome;
   begin
      Read_Info (Data, 0, True, Head, Status);
      Width := (if Status = Decoded then Head.Width else 0);
      Height := (if Status = Decoded then Head.Height else 0);
      Depth := (if Status = Decoded then Head.Bits else 0);
      return Status = Decoded;
   end Icon_Extent;

   procedure Decode_Icon (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      Head       : Info;
      Has_Alpha  : Boolean;
      Colour_End : Big;
      Length     : constant Big := Big (Data'Length);
   begin
      Result := (others => <>);
      Read_Info (Data, 0, True, Head, Status);
      if Status /= Decoded then
         return;
      elsif not Allowed (Head.Width, Head.Height, Bounds) then
         Status := Over_Limit;
         return;
      elsif Head.Compression in BI_RLE8 | BI_RLE4 then
         --  No icon writer compresses: its colour data's end, where the mask
         --  starts, would be unknown.
         Status := Unsupported;
         return;
      end if;
      declare
         Pixels_At : constant Big := Head.Table_At + Head.Table_Entries * Head.Entry_Size;
      begin
         Decode_Pixels (Data, Head, Pixels_At, Pixels_At, Result, Status, Has_Alpha, Colour_End);
      end;
      if Status /= Decoded or else Has_Alpha or else Colour_End >= Length then
         --  With alpha the mask is not used; with no mask at all (some
         --  writers leave it out) the image is opaque.
         return;
      end if;
      declare
         W      : constant Natural := Head.Width;
         H      : constant Natural := Head.Height;
         Stride : constant Big := (Big (W) + 31) / 32 * 4;
      begin
         if Colour_End + Stride * Big (H - 1) + (Big (W) + 7) / 8 > Length then
            Result := (others => <>);
            Status := Malformed;
            return;
         end if;
         declare
            --  A set bit in the AND mask is a transparent pixel.
            procedure Mask (Pixels : in out Byte_Array) is
            begin
               for R in 0 .. H - 1 loop
                  declare
                     Line : constant Big := Colour_End + Big (R) * Stride;
                     Y    : constant Natural := (if Head.Top_Down then R else H - 1 - R);
                  begin
                     for X in 0 .. W - 1 loop
                        if (At_Index (Data, Line + Big (X / 8)) / 2 ** (7 - X mod 8)) mod 2 = 1 then
                           Pixels (4 * (Offset (Y) * Offset (W) + Offset (X)) + 3) := 0;
                        end if;
                     end loop;
                  end;
               end loop;
            end Mask;
         begin
            Imagelib.Buffers.Update (Result.Pixels, Mask'Access);
         end;
      end;
   exception
      --  As Decode's.
      when Error : others =>
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode_Icon;

end Imagelib.Codecs.BMP;
