
with Interfaces;
with Zlib;

with Imagelib.Buffers;
with Imagelib.Inflation;
with Imagelib.Failures;

package body Imagelib.Codecs.PNG is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  Positions and sizes are worked out in 64 bits: a header's 31-bit
   --  values multiplied together cannot overflow it.
   subtype Big is Long_Long_Integer;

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
   --  The CRC-32 tables for four bytes at a time ("slicing by 4"): Table
   --  (0) is the usual byte table, Table (K) a byte's effect K bytes on.
   type CRC_Row is array (Byte) of Interfaces.Unsigned_32;
   type CRC_Tables is array (0 .. 3) of CRC_Row;

   function Make_Tables return CRC_Tables is
      use Interfaces;
      Result : CRC_Tables;
      C      : Unsigned_32;
   begin
      for N in Byte loop
         C := Unsigned_32 (N);
         for Ignored in 1 .. 8 loop
            C := (if (C and 1) /= 0 then 16#EDB8_8320# xor Shift_Right (C, 1) else Shift_Right (C, 1));
         end loop;
         Result (0) (N) := C;
      end loop;
      for K in 1 .. 3 loop
         for N in Byte loop
            C := Result (K - 1) (N);
            Result (K) (N) := Shift_Right (C, 8) xor Result (0) (Byte (C and 16#FF#));
         end loop;
      end loop;
      return Result;
   end Make_Tables;

   Tables : constant CRC_Tables := Make_Tables;

   function CRC_Holds (Data : Byte_Array; Index, Length : Big) return Boolean is
      use Interfaces;
      pragma Suppress (Index_Check);
      From : constant Offset := Data'First + Offset (Index + 4);
      Last : constant Offset := From + Offset (Length + 4) - 1;
      C    : Unsigned_32 := 16#FFFF_FFFF#;
      I    : Offset := From;
   begin
      --  The caller has checked the whole chunk lies in Data.
      pragma Assert (From >= Data'First and then Last <= Data'Last);
      while I + 3 <= Last loop
         C := C xor (Unsigned_32 (Data (I)) or Shift_Left (Unsigned_32 (Data (I + 1)), 8)
                     or Shift_Left (Unsigned_32 (Data (I + 2)), 16) or Shift_Left (Unsigned_32 (Data (I + 3)), 24));
         C := Tables (3) (Byte (C and 16#FF#)) xor Tables (2) (Byte (Shift_Right (C, 8) and 16#FF#))
              xor Tables (1) (Byte (Shift_Right (C, 16) and 16#FF#)) xor Tables (0) (Byte (Shift_Right (C, 24)));
         I := I + 4;
      end loop;
      while I <= Last loop
         C := Shift_Right (C, 8) xor Tables (0) (Byte ((C xor Unsigned_32 (Data (I))) and 16#FF#));
         I := I + 1;
      end loop;
      return Big (C xor 16#FFFF_FFFF#) = U32 (Data, Index + 8 + Length);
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
      Raw        : Imagelib.Buffers.Byte_Array_Access;
      Stream     : Imagelib.Buffers.Byte_Array_Access;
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

         --  Deflate gives at most 1032 bytes for each it takes (a 258-byte
         --  match in two bits): a stream too short for Size is refused before
         --  anything is made for it.
         if Size > 1032 * Compressed then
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
            Last : Offset;
            Ok   : Boolean;
         begin
            Raw := new Byte_Array (0 .. Offset (Size) - 1);
            Imagelib.Inflation.Inflate (Stream.all, Zlib.Zlib_Header, Raw.all, Last, Ok);
            Imagelib.Buffers.Free (Stream);
            if not Ok or else Last /= Raw'Last then
               Imagelib.Buffers.Free (Raw);
               return;
            end if;
         end;

         declare
            R     : Byte_Array renames Raw.all;
            Start : Big := 0;
            Width : constant Offset := Offset (Head.Width);
            Valid : Boolean := True;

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
            function Sample (Line : Offset; Column, Channel : Natural) return Natural is
            begin
               case Head.Depth is
                  when 8 =>
                     return Natural (R (Line + Offset (Column * Channels (Head.Colour) + Channel)));
                  when 16 =>
                     declare
                        At_Byte : constant Offset := Line + 2 * Offset (Column * Channels (Head.Colour) + Channel);
                     begin
                        return 256 * Natural (R (At_Byte)) + Natural (R (At_Byte + 1));
                     end;
                  when others =>
                     declare
                        Bit   : constant Big := Big (Column) * Big (Head.Depth);
                        Value : constant Natural := Natural (R (Line + Offset (Bit / 8)));
                        Shift : constant Natural := 8 - Head.Depth - Natural (Bit mod 8);
                     begin
                        return (Value / 2 ** Shift) mod 2 ** Head.Depth;
                     end;
               end case;
            end Sample;

            --  The Paeth predictor of a byte from its left (A), upper (B)
            --  and upper-left (C) neighbours.
            --  P - A is B - C and P - B is A - C, so the distances need no P.
            --  Written to choose without branching (the choice is all but
            --  random from byte to byte): one comparison against the lesser,
            --  and each pick is a conditional move.
            function Paeth (A, B, C : Byte) return Byte
            with Inline
            is
               pragma Suppress (Overflow_Check);
               pragma Suppress (Range_Check);
               PA : constant Integer := abs (Integer (B) - Integer (C));
               PB : constant Integer := abs (Integer (A) - Integer (C));
               PC : constant Integer := abs (Integer (A) + Integer (B) - 2 * Integer (C));
               Take_A : constant Boolean := PA <= Integer'Min (PB, PC);
               B_Or_C : constant Byte := (if PB <= PC then B else C);
            begin
               return (if Take_A then A else B_Or_C);
            end Paeth;

            --  Undo the filters of a pass's Rows rows of Stride bytes (the
            --  filter byte first), in place: each row's prior row is the one
            --  before it, already unfiltered. Byte arithmetic is modulo 256,
            --  as the filters are; a pass's first row has a prior row of
            --  zeros, and a row's first pixel a left neighbour of zeros.
            function Unfilter (Rows : Natural; Stride : Big) return Boolean is
               Length : constant Offset := Offset (Stride) - 1;
            begin
               for Row in 0 .. Big (Rows) - 1 loop
                  declare
                     Kind  : constant Byte := R (Offset (Start + Row * Stride));
                     Line  : constant Offset := Offset (Start + Row * Stride + 1);
                     Prior : constant Offset := Line - Offset (Stride);
                     Lead  : constant Offset := Offset'Min (Step, Length);
                     Upper : constant Boolean := Row > 0;
                     --  The row and, when it has one, the row above lie in R:
                     --  checked once here, so the loops below need not check
                     --  each byte.
                     pragma Suppress (Index_Check);
                     pragma Suppress (Range_Check);
                  begin
                     if Line + Length - 1 > R'Last or else (Upper and then Prior < R'First) then
                        return False;
                     end if;
                     case Kind is
                        when 0 =>
                           null;
                        when 1 =>
                           for I in Line + Lead .. Line + Length - 1 loop
                              R (I) := R (I) + R (I - Step);
                           end loop;
                        when 2 =>
                           if Upper then
                              for I in Line .. Line + Length - 1 loop
                                 R (I) := R (I) + R (I - Offset (Stride));
                              end loop;
                           end if;
                        when 3 =>
                           if Upper then
                              for I in Line .. Line + Lead - 1 loop
                                 R (I) := R (I) + R (I - Offset (Stride)) / 2;
                              end loop;
                              for I in Line + Lead .. Line + Length - 1 loop
                                 R (I) :=
                                   R (I) + Byte ((Natural (R (I - Step)) + Natural (R (I - Offset (Stride)))) / 2);
                              end loop;
                           else
                              for I in Line + Lead .. Line + Length - 1 loop
                                 R (I) := R (I) + R (I - Step) / 2;
                              end loop;
                           end if;
                        when 4 =>
                           if Upper then
                              --  No left neighbour: Paeth (0, B, 0) is B.
                              for I in Line .. Line + Lead - 1 loop
                                 R (I) := R (I) + R (I - Offset (Stride));
                              end loop;
                              --  Prior + (I - Line) is I - Stride: the byte above.
                              declare
                                 Up : constant Offset := Offset (Stride);
                              begin
                                 pragma Assert (Prior = Line - Up);
                                 --  Bounds once for the row, not for each byte.
                                 if Prior < R'First or else Line + Length - 1 > R'Last then
                                    return False;
                                 end if;
                                 declare
                                    pragma Suppress (Index_Check);
                                    pragma Suppress (Range_Check);
                                 begin
                                    for I in Line + Lead .. Line + Length - 1 loop
                                       R (I) := R (I) + Paeth (R (I - Step), R (I - Up), R (I - Up - Step));
                                    end loop;
                                 end;
                              end;
                           else
                              --  No upper neighbours: Paeth (A, 0, 0) is A.
                              for I in Line + Lead .. Line + Length - 1 loop
                                 R (I) := R (I) + R (I - Step);
                              end loop;
                           end if;
                        when others =>
                           return False;
                     end case;
                  end;
               end loop;
               return True;
            end Unfilter;

            procedure Paint (Pixels : in out Byte_Array) is

               procedure Put (X, Y : Natural; Red, Green, Blue, Alpha : Byte) with Inline is
                  At_Pixel : constant Offset := 4 * (Offset (Y) * Width + Offset (X));
               begin
                  Pixels (At_Pixel) := Red;
                  Pixels (At_Pixel + 1) := Green;
                  Pixels (At_Pixel + 2) := Blue;
                  Pixels (At_Pixel + 3) := Alpha;
               end Put;

               --  Pixel Column of the row at Line, put at X, Y.
               procedure Convert (Line : Offset; Column, X, Y : Natural) is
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
                        --  An index past the palette is opaque black, as
                        --  libpng gives it.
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
                           Valid := False;
                           return;
                        end if;
                        for Row in 0 .. Rows - 1 loop
                           declare
                              Line : constant Offset := Offset (Start + Big (Row) * Stride + 1);
                              Y    : constant Natural := P.Y0 + Row * P.DY;
                              Into : constant Offset := 4 * (Offset (Y) * Width + Offset (P.X0));
                           begin
                              if Head.Depth = 8 and then Head.Colour = 6 and then P.DX = 1 then
                                 --  RGBA already: the row as it stands.
                                 Pixels (Into .. Into + 4 * Offset (Columns) - 1) :=
                                   R (Line .. Line + 4 * Offset (Columns) - 1);
                              elsif Head.Depth = 8 and then Head.Colour = 2 and then not Key_Set then
                                 declare
                                    From : Offset := Line;
                                    To   : Offset := Into;
                                    Gap  : constant Offset := 4 * Offset (P.DX);
                                    --  Bounds once for the row (below), not each byte.
                                    pragma Suppress (Index_Check);
                                 begin
                                    if Line + 3 * Offset (Columns) - 1 > R'Last
                                      or else Into + Gap * (Offset (Columns) - 1) + 3 > Pixels'Last
                                      or else Into < Pixels'First
                                    then
                                       Valid := False;
                                       return;
                                    end if;
                                    for Column in 0 .. Offset (Columns) - 1 loop
                                       Pixels (To) := R (From);
                                       Pixels (To + 1) := R (From + 1);
                                       Pixels (To + 2) := R (From + 2);
                                       Pixels (To + 3) := 255;
                                       From := From + 3;
                                       To := To + Gap;
                                    end loop;
                                 end;
                              else
                                 for Column in 0 .. Columns - 1 loop
                                    Convert (Line, Column, P.X0 + Column * P.DX, Y);
                                 end loop;
                              end if;
                           end;
                        end loop;
                        Start := Start + Big (Rows) * Stride;
                     end if;
                  end;
               end loop;
            end Paint;
         begin
            Imagelib.Buffers.Fill (Result, Head.Width, Head.Height, Paint'Access);
            Imagelib.Buffers.Free (Raw);
            if not Valid then
               Result := (others => <>);
               return;
            end if;
         end;
         Status := Decoded;
      end;
   exception
      --  Every index above is checked against what the header and the chunk
      --  walk allow; this is for what a check missed, never to escape.
      when Error : others =>
         Imagelib.Buffers.Free (Raw);
         Imagelib.Buffers.Free (Stream);
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

end Imagelib.Codecs.PNG;
