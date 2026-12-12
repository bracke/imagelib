with Ada.Unchecked_Deallocation;

with GNAT.CRC32;

with Zlib;

with Imagelib.Inflation;

package body Imagelib.Codecs.PNG is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  Positions and sizes are worked out in 64 bits: a header's 31-bit
   --  values multiplied together cannot overflow it.
   subtype Big is Long_Long_Integer;

   type Byte_Array_Access is access Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Array_Access);

   Signature : constant Byte_Array (0 .. 7) := [16#89#, 16#50#, 16#4E#, 16#47#, 16#0D#, 16#0A#, 16#1A#, 16#0A#];

   --  The largest a chunk's length, or IHDR's width and height, may be.
   Max_Value : constant Big := 2 ** 31 - 1;

   --  Where the first chunk after IHDR starts.
   After_Header : constant Big := 33;

   --  What IHDR says.
   type Header is record
      Width      : Natural := 0;
      Height     : Natural := 0;
      Depth      : Natural := 0;
      Colour     : Natural := 0;
      Interlaced : Boolean := False;
   end record;

   --  Channels a pixel has, by colour type.
   function Channels (Colour : Natural) return Natural is
     (case Colour is
         when 2 => 3,
         when 4 => 2,
         when 6 => 4,
         when others => 1);

   --  The byte at zero-based Index, which the caller has checked is in Data.
   function At_Index (Data : Byte_Array; Index : Big) return Big is (Big (Data (Data'First + Offset (Index))));

   --  The big-endian 32-bit value at zero-based Index.
   function U32 (Data : Byte_Array; Index : Big) return Big is
     (At_Index (Data, Index) * 16#100_0000# + At_Index (Data, Index + 1) * 16#1_0000#
      + At_Index (Data, Index + 2) * 16#100# + At_Index (Data, Index + 3));

   --  The big-endian 16-bit value at zero-based Index.
   function U16 (Data : Byte_Array; Index : Big) return Natural is
     (Natural (At_Index (Data, Index) * 256 + At_Index (Data, Index + 1)));

   --  Whether the four bytes at zero-based Index spell Name.
   function Is_Type (Data : Byte_Array; Index : Big; Name : String) return Boolean is
     (for all I in 0 .. 3 => At_Index (Data, Index + Big (I)) = Character'Pos (Name (Name'First + I)));

   --  Read the signature and IHDR (its CRC not checked: Extent reads only
   --  the header; Decode checks it with every other chunk's).
   procedure Read_Header (Data : Byte_Array; Result : out Header; Status : out Outcome) is
   begin
      Result := (others => <>);
      Status := Malformed;
      if Data'Length < After_Header
        or else (for some I in Signature'Range => Data (Data'First + I) /= Signature (I))
        or else U32 (Data, 8) /= 13
        or else not Is_Type (Data, 12, "IHDR")
      then
         return;
      end if;
      declare
         Width      : constant Big := U32 (Data, 16);
         Height     : constant Big := U32 (Data, 20);
         Depth      : constant Big := At_Index (Data, 24);
         Colour     : constant Big := At_Index (Data, 25);
         Method     : constant Big := At_Index (Data, 26);
         Filter     : constant Big := At_Index (Data, 27);
         Interlace  : constant Big := At_Index (Data, 28);
         Depth_Fits : constant Boolean :=
           (case Colour is
               when 0         => Depth in 1 | 2 | 4 | 8 | 16,
               when 3         => Depth in 1 | 2 | 4 | 8,
               when 2 | 4 | 6 => Depth in 8 | 16,
               when others    => False);
      begin
         if Width not in 1 .. Max_Value or else Height not in 1 .. Max_Value or else not Depth_Fits
           or else Interlace > 1
         then
            return;
         elsif Method /= 0 or else Filter /= 0 then
            --  Only method 0 of each is defined; another would be a later
            --  edition's, which this decoder does not know.
            Status := Unsupported;
            return;
         end if;
         Result :=
           (Width      => Natural (Width),
            Height     => Natural (Height),
            Depth      => Natural (Depth),
            Colour     => Natural (Colour),
            Interlaced => Interlace = 1);
         Status := Decoded;
      end;
   end Read_Header;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      Head   : Header;
      Status : Outcome;
   begin
      Read_Header (Data, Head, Status);
      Width  := Head.Width;
      Height := Head.Height;
      return Status = Decoded;
   end Extent;

   --  Whether the CRC after a chunk's data matches its type and data; the
   --  chunk's length field is at zero-based Index, and the whole chunk has
   --  been checked to lie in Data.
   function CRC_Holds (Data : Byte_Array; Index, Length : Big) return Boolean is
      Sum  : GNAT.CRC32.CRC32;
      From : constant Offset := Data'First + Offset (Index + 4);
   begin
      GNAT.CRC32.Initialize (Sum);
      GNAT.CRC32.Update (Sum, Data (From .. From + Offset (Length + 4) - 1));
      return Big (GNAT.CRC32.Get_Value (Sum)) = U32 (Data, Index + 8 + Length);
   end CRC_Holds;

   --  An interlacing pass: its first column and row, and its steps.
   type Pass_Geometry is record
      X0, Y0, DX, DY : Natural;
   end record;

   type Pass_List is array (Positive range <>) of Pass_Geometry;

   Adam7 : constant Pass_List :=
     [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)];

   --  A progressive image is one pass over every pixel.
   Progressive : constant Pass_List := [1 => (0, 0, 1, 1)];

   --  The columns or rows a pass holds of Size.
   function Pass_Size (Size, Start, Step : Natural) return Natural is
     (if Size > Start then (Size - Start + Step - 1) / Step else 0);

   --  The bytes a row of Columns pixels takes, its filter byte not counted.
   function Row_Bytes (Columns : Natural; Bits_Per_Pixel : Natural) return Big is
     ((Big (Columns) * Big (Bits_Per_Pixel) + 7) / 8);

   --  A palette's colours, alpha last (opaque unless tRNS says otherwise).
   type Palette_Table is array (0 .. 255, 0 .. 3) of Byte;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      Head       : Header;
      Length     : constant Big := Big (Data'Length);
      Palette    : Palette_Table := [others => [0, 0, 0, 255]];
      Colours    : Natural := 0;
      Has_PLTE   : Boolean := False;
      Key_Set    : Boolean := False;
      Key        : array (0 .. 2) of Natural := [others => 0];
      Compressed : Big := 0;
      Seen_IDAT  : Boolean := False;
      Ended      : Boolean := False;
      Position   : Big := After_Header;
      Raw        : Byte_Array_Access;
      Stream     : Byte_Array_Access;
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
      if not CRC_Holds (Data, 8, 13) then
         return;
      end if;

      --  Walk the chunks after IHDR up to IEND, checking each CRC and taking
      --  PLTE, tRNS and the IDAT sizes.
      while not Ended loop
         if Position + 12 > Length then
            return;  --  truncated
         end if;
         declare
            Size : constant Big := U32 (Data, Position);
            Kind : constant Big := Position + 4;
         begin
            if Size > Max_Value or else Position + 12 + Size > Length
              or else (for some I in Big range 0 .. 3 => At_Index (Data, Kind + I) not in 65 .. 90 | 97 .. 122)
              or else not CRC_Holds (Data, Position, Size)
            then
               return;
            end if;
            if Is_Type (Data, Kind, "IDAT") then
               Seen_IDAT := True;
               Compressed := Compressed + Size;
            elsif Is_Type (Data, Kind, "IEND") then
               Ended := True;
            elsif Is_Type (Data, Kind, "PLTE") then
               if Head.Colour in 0 | 4 or else Has_PLTE or else Seen_IDAT or else Size mod 3 /= 0
                 or else Size not in 3 .. 768
                 or else (Head.Colour = 3 and then Size / 3 > 2 ** Head.Depth)
               then
                  return;
               end if;
               Has_PLTE := True;
               Colours := Natural (Size / 3);
               for I in 0 .. Colours - 1 loop
                  for C in 0 .. 2 loop
                     Palette (I, C) := Byte (At_Index (Data, Position + 8 + Big (3 * I + C)));
                  end loop;
               end loop;
            elsif Is_Type (Data, Kind, "tRNS") then
               if Seen_IDAT then
                  return;
               end if;
               case Head.Colour is
                  when 0 =>
                     if Size /= 2 then
                        return;
                     end if;
                     Key_Set := True;
                     Key (0) := U16 (Data, Position + 8);
                  when 2 =>
                     if Size /= 6 then
                        return;
                     end if;
                     Key_Set := True;
                     for C in 0 .. 2 loop
                        Key (C) := U16 (Data, Position + 8 + Big (2 * C));
                     end loop;
                  when 3 =>
                     if not Has_PLTE or else Size > Big (Colours) then
                        return;
                     end if;
                     for I in 0 .. Natural (Size) - 1 loop
                        Palette (I, 3) := Byte (At_Index (Data, Position + 8 + Big (I)));
                     end loop;
                  when others =>
                     --  Types with an alpha channel have no tRNS; one is
                     --  ignored rather than refused, as libpng does.
                     null;
               end case;
            elsif Is_Type (Data, Kind, "IHDR") then
               return;
            elsif At_Index (Data, Kind) in 65 .. 90 then
               --  A critical chunk this decoder does not know: the image
               --  cannot be decoded faithfully without it.
               Status := Unsupported;
               return;
            end if;
            --  Ancillary chunks (gAMA, iCCP, text, APNG's acTL, fcTL and
            --  fdAT...) are skipped: the image is IDAT's, colour as stored.
            Position := Position + 12 + Size;
         end;
      end loop;
      if not Seen_IDAT or else (Head.Colour = 3 and then not Has_PLTE) then
         return;
      end if;

      declare
         Bits   : constant Natural := Channels (Head.Colour) * Head.Depth;
         Step   : constant Offset := Offset (Natural'Max (1, Bits / 8));
         Passes : constant Pass_List := (if Head.Interlaced then Adam7 else Progressive);
         Size   : Big := 0;
      begin
         for P of Passes loop
            declare
               Columns : constant Natural := Pass_Size (Head.Width, P.X0, P.DX);
               Rows    : constant Natural := Pass_Size (Head.Height, P.Y0, P.DY);
            begin
               --  An empty pass has no rows, not even filter bytes.
               if Columns > 0 then
                  Size := Size + Big (Rows) * (1 + Row_Bytes (Columns, Bits));
               end if;
            end;
         end loop;
         if Size > Big (Natural'Last) then
            Status := Over_Limit;
            return;
         end if;

         --  The IDAT payloads, joined, inflated to exactly Size bytes: a
         --  stream that would give more stops the moment it does.
         Stream := new Byte_Array (1 .. Offset (Compressed));
         declare
            Next : Offset := 1;
         begin
            Position := After_Header;
            while not Is_Type (Data, Position + 4, "IEND") loop
               declare
                  Chunk_Size : constant Big := U32 (Data, Position);
                  From       : constant Offset := Data'First + Offset (Position + 8);
               begin
                  if Is_Type (Data, Position + 4, "IDAT") then
                     Stream (Next .. Next + Offset (Chunk_Size) - 1) := Data (From .. From + Offset (Chunk_Size) - 1);
                     Next := Next + Offset (Chunk_Size);
                  end if;
                  Position := Position + 12 + Chunk_Size;
               end;
            end loop;
         end;
         declare
            Inflated : Byte_Vectors.Vector;
            Ok       : Boolean;
         begin
            Imagelib.Inflation.Inflate (Stream.all, Zlib.Zlib_Header, Natural (Size), Inflated, Ok);
            Free (Stream);
            if not Ok or else Big (Inflated.Length) /= Size then
               return;
            end if;
            Raw := new Byte_Array (0 .. Offset (Size) - 1);
            for I in Raw'Range loop
               Raw (I) := Inflated (Natural (I));
            end loop;
         end;

         Result := Blank (Head.Width, Head.Height);
         declare
            Start : Big := 0;

            --  A sample at Depth bits brought to 8: low depths by exact
            --  multiples, 16 bits rounded.
            function To_8 (Value : Natural) return Byte is
              (case Head.Depth is
                  when 1      => Byte (Value * 255),
                  when 2      => Byte (Value * 85),
                  when 4      => Byte (Value * 17),
                  when 8      => Byte (Value),
                  when others => Byte ((Value * 255 + 32_767) / 65_535));

            --  Sample Channel of pixel Column in the row whose bytes start at
            --  Line.
            function Sample (Line : Big; Column, Channel : Natural) return Natural is
            begin
               case Head.Depth is
                  when 8 =>
                     return Natural (Raw (Offset (Line) + Offset (Column * Channels (Head.Colour) + Channel)));
                  when 16 =>
                     declare
                        At_Byte : constant Offset :=
                          Offset (Line) + 2 * Offset (Column * Channels (Head.Colour) + Channel);
                     begin
                        return 256 * Natural (Raw (At_Byte)) + Natural (Raw (At_Byte + 1));
                     end;
                  when others =>
                     declare
                        Bit   : constant Big := Big (Column) * Big (Head.Depth);
                        Value : constant Natural := Natural (Raw (Offset (Line + Bit / 8)));
                        Shift : constant Natural := 8 - Head.Depth - Natural (Bit mod 8);
                     begin
                        return (Value / 2 ** Shift) mod 2 ** Head.Depth;
                     end;
               end case;
            end Sample;

            procedure Put (X, Y : Natural; R, G, B, A : Byte) is
               At_Pixel : constant Natural := 4 * (Y * Head.Width + X);
            begin
               Result.Pixels.Replace_Element (At_Pixel, R);
               Result.Pixels.Replace_Element (At_Pixel + 1, G);
               Result.Pixels.Replace_Element (At_Pixel + 2, B);
               Result.Pixels.Replace_Element (At_Pixel + 3, A);
            end Put;

            --  Undo the filters of a pass's Rows rows of Stride bytes (the
            --  filter byte first), in place: each row's prior row is the one
            --  before it, already unfiltered.
            function Unfilter (Rows : Natural; Stride : Big) return Boolean is
            begin
               for Row in 0 .. Big (Rows) - 1 loop
                  declare
                     Kind  : constant Byte := Raw (Offset (Start + Row * Stride));
                     Line  : constant Offset := Offset (Start + Row * Stride + 1);
                     Prior : constant Offset := Line - Offset (Stride);
                  begin
                     if Kind > 4 then
                        return False;
                     end if;
                     for I in 0 .. Offset (Stride) - 2 loop
                        declare
                           A : constant Byte := (if I >= Step then Raw (Line + I - Step) else 0);
                           B : constant Byte := (if Row > 0 then Raw (Prior + I) else 0);
                           C : constant Byte := (if Row > 0 and then I >= Step then Raw (Prior + I - Step) else 0);
                           Predicted : Byte;
                        begin
                           case Kind is
                              when 0 => Predicted := 0;
                              when 1 => Predicted := A;
                              when 2 => Predicted := B;
                              when 3 => Predicted := Byte ((Natural (A) + Natural (B)) / 2);
                              when others =>
                                 declare
                                    P  : constant Integer := Integer (A) + Integer (B) - Integer (C);
                                    PA : constant Natural := abs (P - Integer (A));
                                    PB : constant Natural := abs (P - Integer (B));
                                    PC : constant Natural := abs (P - Integer (C));
                                 begin
                                    Predicted := (if PA <= PB and then PA <= PC then A elsif PB <= PC then B else C);
                                 end;
                           end case;
                           --  Byte arithmetic is modulo 256, as the filters are.
                           Raw (Line + I) := Raw (Line + I) + Predicted;
                        end;
                     end loop;
                  end;
               end loop;
               return True;
            end Unfilter;

            --  Pixel Column of the row at Line, put at X, Y.
            procedure Convert (Line : Big; Column, X, Y : Natural) is
               V : constant Natural := Sample (Line, Column, 0);
            begin
               case Head.Colour is
                  when 0 =>
                     Put (X, Y, To_8 (V), To_8 (V), To_8 (V), (if Key_Set and then V = Key (0) then 0 else 255));
                  when 2 =>
                     declare
                        G : constant Natural := Sample (Line, Column, 1);
                        B : constant Natural := Sample (Line, Column, 2);
                     begin
                        Put (X, Y, To_8 (V), To_8 (G), To_8 (B),
                             (if Key_Set and then V = Key (0) and then G = Key (1) and then B = Key (2) then 0
                              else 255));
                     end;
                  when 3 =>
                     --  An index past the palette is opaque black, as libpng
                     --  gives it.
                     if V < Colours then
                        Put (X, Y, Palette (V, 0), Palette (V, 1), Palette (V, 2), Palette (V, 3));
                     else
                        Put (X, Y, 0, 0, 0, 255);
                     end if;
                  when 4 =>
                     Put (X, Y, To_8 (V), To_8 (V), To_8 (V), To_8 (Sample (Line, Column, 1)));
                  when others =>
                     Put (X, Y, To_8 (V), To_8 (Sample (Line, Column, 1)), To_8 (Sample (Line, Column, 2)),
                          To_8 (Sample (Line, Column, 3)));
               end case;
            end Convert;
         begin
            for P of Passes loop
               declare
                  Columns : constant Natural := Pass_Size (Head.Width, P.X0, P.DX);
                  Rows    : constant Natural := Pass_Size (Head.Height, P.Y0, P.DY);
                  Stride  : constant Big := 1 + Row_Bytes (Columns, Bits);
               begin
                  if Columns > 0 and then Rows > 0 then
                     if not Unfilter (Rows, Stride) then
                        Free (Raw);
                        Result := (others => <>);
                        return;
                     end if;
                     for Row in 0 .. Rows - 1 loop
                        for Column in 0 .. Columns - 1 loop
                           Convert (Start + Big (Row) * Stride + 1, Column, P.X0 + Column * P.DX, P.Y0 + Row * P.DY);
                        end loop;
                     end loop;
                     Start := Start + Big (Rows) * Stride;
                  end if;
               end;
            end loop;
         end;
         Free (Raw);
         Status := Decoded;
      end;
   exception
      --  Every index above is checked against what the header and the chunk
      --  walk allow; this is for what a check missed, never to escape.
      when others =>
         Free (Raw);
         Free (Stream);
         Result := (others => <>);
         Status := Malformed;
   end Decode;

end Imagelib.Codecs.PNG;
