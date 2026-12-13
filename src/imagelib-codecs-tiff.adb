with Ada.Unchecked_Deallocation;

with Zlib;

with Imagelib.Buffers;
with Imagelib.Codecs.JPEG;
with Imagelib.Codecs.TIFF.Fax;
with Imagelib.Codecs.TIFF.LZW;
with Imagelib.Inflation;
with Imagelib.Failures;

package body Imagelib.Codecs.TIFF is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  File offsets, counts and sizes are worked in 64 bits, so no product of
   --  two 32-bit values from a file can overflow before it is checked.
   subtype Big is Long_Long_Integer;

   type Byte_Array_Access is access Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Byte_Array_Access);

   ---------------------------------------------------------------------------
   --  The image file directory
   ---------------------------------------------------------------------------

   --  The tags this decoder reads; every other tag is passed over.
   type Tag_Name is
     (Image_Width, Image_Length, Bits_Per_Sample, Compression, Photometric, Fill_Order, Strip_Offsets,
      Samples_Per_Pixel, Rows_Per_Strip, Strip_Byte_Counts, Planar_Configuration, Predictor, Color_Map,
      Tile_Width, Tile_Length, Tile_Offsets, Tile_Byte_Counts, Ink_Set, Extra_Samples, Sample_Format,
      YCbCr_Coefficients, YCbCr_Sub_Sampling, Reference_Black_White, Image_Orientation, JPEG_Tables,
      JPEG_Interchange, JPEG_Interchange_Length, T4_Options, T6_Options);

   Tag_Codes : constant array (Tag_Name) of Natural :=
     [Image_Width => 256, Image_Length => 257, Bits_Per_Sample => 258, Compression => 259, Photometric => 262,
      Fill_Order => 266, Strip_Offsets => 273, Samples_Per_Pixel => 277, Rows_Per_Strip => 278,
      Strip_Byte_Counts => 279, Planar_Configuration => 284, Predictor => 317, Color_Map => 320,
      Tile_Width => 322, Tile_Length => 323, Tile_Offsets => 324, Tile_Byte_Counts => 325, Ink_Set => 332,
      Extra_Samples => 338, Sample_Format => 339, YCbCr_Coefficients => 529, YCbCr_Sub_Sampling => 530,
      Reference_Black_White => 532, Image_Orientation => 274, JPEG_Tables => 347, JPEG_Interchange => 513,
      JPEG_Interchange_Length => 514, T4_Options => 292, T6_Options => 293];

   --  Where a tag's values are: Count values of TIFF type Kind from byte
   --  Where (counted from the file's start), already checked to lie in it.
   type Field is record
      Present : Boolean := False;
      Kind    : Natural := 0;
      Count   : Big := 0;
      Where   : Big := 0;
   end record;

   type Field_Table is array (Tag_Name) of Field;

   type Directory is record
      Little : Boolean := True;
      Fields : Field_Table;
   end record;

   --  The bytes one value of a TIFF type takes, 0 for a type not known;
   --  16 to 18 are BigTIFF's LONG8, SLONG8 and IFD8.
   function Type_Size (Kind : Big) return Big is
     (case Kind is
         when 1 | 2 | 6 | 7        => 1,
         when 3 | 8                => 2,
         when 4 | 9 | 11 | 13      => 4,
         when 5 | 10 | 12 | 16 .. 18 => 8,
         when others               => 0);

   --  Larger than any file: what an 8-byte value past it is read as, so
   --  that sums and products of what a file declares stay in 64 bits.
   Beyond : constant Big := 2 ** 48;

   --  The unsigned integer of Size bytes at byte P of Data, in the file's
   --  byte order, Beyond when it is larger. P .. P + Size - 1 must lie in
   --  Data.
   function Unsigned (Data : Byte_Array; Little : Boolean; P : Big; Size : Positive) return Big is
      Result : Big := 0;
   begin
      for I in 0 .. Size - 1 loop
         declare
            K : constant Big := (if Little then Big (Size - 1 - I) else Big (I));
         begin
            Result := Big'Min (Beyond, Result * 256 + Big (Data (Data'First + Offset (P + K))));
         end;
      end loop;
      return Result;
   end Unsigned;

   --  Read the header and the first directory, of a classic TIFF or a
   --  BigTIFF. Decoded when they were read; Malformed when they break the
   --  format.
   procedure Read_Directory (Data : Byte_Array; Dir : out Directory; Status : out Outcome) is
      Length : constant Big := Big (Data'Length);
      Start  : Big;
      Count  : Big;
      --  Classic TIFF and BigTIFF differ only in these sizes: of an offset
      --  or a value count (Word), of a directory's entry count, and of an
      --  entry, whose values lie in it when they fit in one Word.
      Word        : Positive := 4;
      Count_Size  : Big := 2;
      Entry_Size  : Big := 12;
      Header_Size : Big := 8;
   begin
      Dir := (others => <>);
      Status := Malformed;
      if Length < 8 then
         return;
      end if;
      if Data (Data'First) = Character'Pos ('I') and then Data (Data'First + 1) = Character'Pos ('I') then
         Dir.Little := True;
      elsif Data (Data'First) = Character'Pos ('M') and then Data (Data'First + 1) = Character'Pos ('M') then
         Dir.Little := False;
      else
         return;
      end if;
      case Unsigned (Data, Dir.Little, 2, 2) is
         when 42 => null;
         when 43 =>
            --  BigTIFF: the offset size (8) and a reserved 0, then an
            --  8-byte offset of the first directory.
            if Length < 16 or else Unsigned (Data, Dir.Little, 4, 2) /= 8
              or else Unsigned (Data, Dir.Little, 6, 2) /= 0
            then
               return;
            end if;
            Word        := 8;
            Count_Size  := 8;
            Entry_Size  := 20;
            Header_Size := 16;
         when others => return;
      end case;

      --  Only the first directory is read, so a chain of directories that
      --  loops back on itself is never followed. All its entries must lie
      --  in the file.
      Start := Unsigned (Data, Dir.Little, Header_Size - Big (Word), Word);
      if Start < Header_Size or else Start + Count_Size > Length then
         return;
      end if;
      Count := Unsigned (Data, Dir.Little, Start, Positive (Count_Size));
      if Count = 0 or else Start + Count_Size + Entry_Size * Count > Length then
         return;
      end if;
      for E in 0 .. Count - 1 loop
         declare
            Entry_At : constant Big := Start + Count_Size + Entry_Size * E;
            Tag      : constant Big := Unsigned (Data, Dir.Little, Entry_At, 2);
            Kind     : constant Big := Unsigned (Data, Dir.Little, Entry_At + 2, 2);
            Values   : constant Big := Unsigned (Data, Dir.Little, Entry_At + 4, Word);
            Size     : constant Big := Type_Size (Kind);
            Value_At : constant Big := Entry_At + 4 + Big (Word);
         begin
            for Name in Tag_Name loop
               if Big (Tag_Codes (Name)) = Tag and then not Dir.Fields (Name).Present and then Size > 0 then
                  --  Values at most Beyond: their bytes cannot overflow.
                  declare
                     Bytes : constant Big := Values * Size;
                     Where : constant Big :=
                       (if Bytes <= Big (Word) then Value_At else Unsigned (Data, Dir.Little, Value_At, Word));
                  begin
                     if Where + Bytes > Length then
                        return;
                     end if;
                     Dir.Fields (Name) := (Present => True, Kind => Natural (Kind), Count => Values, Where => Where);
                  end;
               end if;
            end loop;
         end;
      end loop;
      Status := Decoded;
   end Read_Directory;

   --  A tag's Index'th value as an unsigned integer; -1 when the tag is
   --  absent, has fewer values, or is not of an integer type.
   function Element (Data : Byte_Array; Dir : Directory; Name : Tag_Name; Index : Big) return Big is
      F : Field renames Dir.Fields (Name);
   begin
      if not F.Present or else Index < 0 or else Index >= F.Count then
         return -1;
      end if;
      case F.Kind is
         when 1 | 7  => return Unsigned (Data, Dir.Little, F.Where + Index, 1);
         when 3      => return Unsigned (Data, Dir.Little, F.Where + 2 * Index, 2);
         when 4 | 13 => return Unsigned (Data, Dir.Little, F.Where + 4 * Index, 4);
         when 16 | 18 => return Unsigned (Data, Dir.Little, F.Where + 8 * Index, 8);
         when others => return -1;
      end case;
   end Element;

   --  A tag's single value, Default when the tag is absent.
   function Scalar (Data : Byte_Array; Dir : Directory; Name : Tag_Name; Default : Big) return Big is
     (if Dir.Fields (Name).Present then Element (Data, Dir, Name, 0) else Default);

   --  A tag's Index'th rational value, Default when absent or not a rational.
   function Rational (Data : Byte_Array; Dir : Directory; Name : Tag_Name; Index : Big; Default : Float)
     return Float
   is
      F : Field renames Dir.Fields (Name);
   begin
      if not F.Present or else F.Kind /= 5 or else Index >= F.Count then
         return Default;
      end if;
      declare
         Numerator   : constant Big := Unsigned (Data, Dir.Little, F.Where + 8 * Index, 4);
         Denominator : constant Big := Unsigned (Data, Dir.Little, F.Where + 8 * Index + 4, 4);
      begin
         return (if Denominator = 0 then Default else Float (Numerator) / Float (Denominator));
      end;
   end Rational;

   --  The Orientation tag's value, 1 when it is absent or out of range.
   function Turn_Of (Data : Byte_Array; Dir : Directory) return Orientation is
      Value : constant Big := Scalar (Data, Dir, Image_Orientation, 1);
   begin
      return (if Value in 1 .. 8 then Orientation (Value) else 1);
   end Turn_Of;

   function Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Turn   : out Orientation) return Boolean
   is
      Dir    : Directory;
      Status : Outcome;
   begin
      Width  := 0;
      Height := 0;
      Turn   := 1;
      Read_Directory (Data, Dir, Status);
      if Status /= Decoded then
         return False;
      end if;
      declare
         W : constant Big := Scalar (Data, Dir, Image_Width, -1);
         H : constant Big := Scalar (Data, Dir, Image_Length, -1);
      begin
         if W in 1 .. Big (Natural'Last) and then H in 1 .. Big (Natural'Last) then
            Width  := Natural (W);
            Height := Natural (H);
            Turn   := Turn_Of (Data, Dir);
            return True;
         end if;
         return False;
      end;
   exception
      --  A header that cannot be read is no extent.
      when others =>
         Width  := 0;
         Height := 0;
         Turn   := 1;
         return False;
   end Extent;

   ---------------------------------------------------------------------------
   --  How the image is laid out
   ---------------------------------------------------------------------------

   type Alpha_Kind is (None, Straight, Premultiplied);

   type Layout is record
      Width, Height : Big := 0;
      Samples       : Big := 1;          --  SamplesPerPixel
      Bits          : Big := 1;          --  BitsPerSample, the same for every sample
      Scheme        : Big := 1;          --  Compression
      Photometric   : Big := 1;
      Planar        : Boolean := False;  --  PlanarConfiguration 2: one plane per sample
      Differenced   : Boolean := False;  --  Predictor 2
      Reversed      : Boolean := False;  --  FillOrder 2: bits stored least significant first
      Tiled         : Boolean := False;
      Chunk_Width   : Big := 0;          --  A tile's width, or the image's for strips
      Chunk_Height  : Big := 0;          --  A tile's length, or RowsPerStrip
      Across, Down  : Big := 0;          --  Chunks a plane has across and down
      Colour        : Big := 1;          --  Colour channels: 1 grey or palette, 3 RGB or YCbCr, 4 CMYK
      Alpha         : Alpha_Kind := None;
      Kept          : Big := 1;          --  Channels held per pixel: the colour ones, then any alpha
      Sub_H, Sub_V  : Big := 1;          --  YCbCr chroma subsampling
      JPEG          : Boolean := False;  --  Compression 7, or 6: each chunk a JPEG stream
      Two_D         : Boolean := False;  --  Compression 3 with T4Options' two-dimensional coding
      --  Old-style JPEG (6) whose JPEGInterchangeFormat tag points at one
      --  whole stream for the image: the image is that one chunk.
      Interchange   : Boolean := False;
   end record;

   --  Work out the layout from the directory: Decoded when this decoder can
   --  decode it, else why not. Over_Limit is decided here, before anything
   --  is allocated.
   procedure Plan (Data : Byte_Array; Dir : Directory; Bounds : Limits; L : out Layout; Status : out Outcome) is

      function Get (Name : Tag_Name; Default : Big) return Big is (Scalar (Data, Dir, Name, Default));

      Has_Tiles : constant Boolean :=
        Dir.Fields (Tile_Width).Present or else Dir.Fields (Tile_Length).Present
        or else Dir.Fields (Tile_Offsets).Present;
   begin
      L := (others => <>);
      Status := Malformed;
      L.Width  := Get (Image_Width, -1);
      L.Height := Get (Image_Length, -1);
      if L.Width < 1 or else L.Height < 1 then
         return;
      elsif L.Width > Big (Natural'Last) or else L.Height > Big (Natural'Last)
        or else not Within (Natural (L.Width), Natural (L.Height), Bounds)
        or else 4 * L.Width * L.Height > Big (Natural'Last)
      then
         Status := Over_Limit;
         return;
      end if;

      L.Samples := Get (Samples_Per_Pixel, 1);
      if L.Samples < 1 then
         return;
      elsif L.Samples > 8 then
         Status := Unsupported;
         return;
      end if;

      --  BitsPerSample may give one value or one per sample; they must agree.
      L.Bits := Get (Bits_Per_Sample, 1);
      for I in 1 .. Dir.Fields (Bits_Per_Sample).Count - 1 loop
         if Element (Data, Dir, Bits_Per_Sample, I) /= L.Bits then
            Status := Unsupported;
            return;
         end if;
      end loop;
      if L.Bits not in 1 | 2 | 4 | 8 | 16 then
         Status := (if L.Bits < 1 then Malformed else Unsupported);
         return;
      end if;
      for I in 0 .. Dir.Fields (Sample_Format).Count - 1 loop
         if Element (Data, Dir, Sample_Format, I) /= 1 then
            Status := Unsupported;  --  signed integers, floating point
            return;
         end if;
      end loop;

      L.Scheme := Get (Compression, 1);
      if L.Scheme not in 1 .. 8 | 32_946 | 32_773 then
         Status := Unsupported;
         return;
      end if;
      --  CCITT fax codes one bilevel sample; uncompressed mode is not read.
      if L.Scheme in 2 .. 4 then
         declare
            Options : constant Big := (if L.Scheme = 3 then Get (T4_Options, 0) elsif L.Scheme = 4
                                       then Get (T6_Options, 0) else 0);
         begin
            if L.Bits /= 1 or else L.Samples /= 1 or else Options / 2 mod 2 = 1 then
               Status := Unsupported;
               return;
            end if;
            L.Two_D := L.Scheme = 3 and then Options mod 2 = 1;
         end;
      end if;
      L.JPEG := L.Scheme in 6 | 7;
      L.Interchange := L.Scheme = 6 and then Dir.Fields (JPEG_Interchange).Present;

      case Get (Predictor, 1) is
         when 1 => null;
         when 2 =>
            if L.Bits not in 8 | 16 then
               Status := Unsupported;
               return;
            end if;
            L.Differenced := True;
         when others =>
            Status := Unsupported;  --  floating point
            return;
      end case;

      --  A JPEG stream's bytes are never reversed (libtiff's JPEG codec
      --  asks for no bit reversal).
      case Get (Fill_Order, 1) is
         when 1 => null;
         when 2 => L.Reversed := not L.JPEG;
         when others => return;
      end case;

      case Get (Planar_Configuration, 1) is
         when 1 => null;
         when 2 => L.Planar := L.Samples > 1;
         when others => return;
      end case;

      --  A file without a photometric interpretation is read as libtiff
      --  guesses it: grey for one or two samples, RGB for more.
      L.Photometric := Get (Photometric, (if L.Samples >= 3 then 2 else 1));
      case L.Photometric is
         when 0 | 1 =>
            L.Colour := 1;
         when 2 =>
            L.Colour := 3;
         when 3 =>
            L.Colour := 1;
            if L.Bits > 8 then
               Status := Unsupported;
               return;
            elsif Dir.Fields (Color_Map).Count < 3 * 2 ** Natural (L.Bits) then
               return;
            end if;
         when 5 =>
            L.Colour := 4;
            if Get (Ink_Set, 1) /= 1 or else L.Bits not in 8 | 16 then
               Status := Unsupported;  --  inks other than CMYK
               return;
            end if;
         when 6 =>
            --  YCbCr: 8-bit, interleaved, with no alpha. A JPEG stream holds
            --  its own subsampling, and is converted as it is decoded.
            L.Colour := 3;
            if L.JPEG then
               null;
            elsif Dir.Fields (YCbCr_Sub_Sampling).Present then
               L.Sub_H := Element (Data, Dir, YCbCr_Sub_Sampling, 0);
               L.Sub_V := Element (Data, Dir, YCbCr_Sub_Sampling, 1);
            else
               L.Sub_H := 2;
               L.Sub_V := 2;
            end if;
            if L.Bits /= 8 or else L.Samples /= 3 or else L.Planar or else L.Differenced then
               Status := Unsupported;
               return;
            elsif L.Sub_H not in 1 | 2 | 4 or else L.Sub_V not in 1 | 2 | 4 then
               return;
            end if;
         when others =>
            Status := Unsupported;  --  CIELab, masks, separations other than CMYK
            return;
      end case;
      if L.Samples < L.Colour then
         return;
      end if;
      --  JPEG: 8-bit, interleaved, each stream the image's own colour
      --  channels and nothing else, grey, RGB or YCbCr.
      if L.JPEG
        and then (L.Bits /= 8 or else L.Planar or else L.Differenced or else L.Samples /= L.Colour
                  or else L.Photometric not in 1 | 2 | 6)
      then
         Status := Unsupported;
         return;
      end if;

      --  The first extra sample is alpha as PIL reads it: associated
      --  (premultiplied) or unassociated, or, with no ExtraSamples tag at
      --  all, unassociated; an extra sample declared unspecified (0) is
      --  not alpha, and is ignored with any further ones.
      if L.Samples > L.Colour then
         case Get (Extra_Samples, 2) is
            when 1 => L.Alpha := Premultiplied;
            when 2 => L.Alpha := Straight;
            when others => L.Alpha := None;
         end case;
      end if;
      L.Kept := L.Colour + (if L.Alpha = None then 0 else 1);

      if L.Interchange then
         L.Chunk_Width  := L.Width;
         L.Chunk_Height := L.Height;
      elsif Has_Tiles then
         L.Tiled := True;
         L.Chunk_Width  := Get (Tile_Width, -1);
         L.Chunk_Height := Get (Tile_Length, -1);
         if L.Chunk_Width < 1 or else L.Chunk_Height < 1 then
            return;
         end if;
      else
         L.Chunk_Width  := L.Width;
         L.Chunk_Height := Big'Min (Get (Rows_Per_Strip, L.Height), L.Height);
         if L.Chunk_Height < 1 then
            return;
         end if;
      end if;
      if not L.Interchange and then (L.Chunk_Width > 65_536 or else L.Chunk_Height > 65_536) then
         Status := Over_Limit;
         return;
      end if;
      L.Across := (L.Width + L.Chunk_Width - 1) / L.Chunk_Width;
      L.Down   := (L.Height + L.Chunk_Height - 1) / L.Chunk_Height;

      --  Tiles cover more than the image where it does not divide into
      --  them; what they decompress to is held to the pixel limit too.
      if L.Across * L.Chunk_Width * L.Down * L.Chunk_Height > Big (Bounds.Max_Source_Pixels) then
         Status := Over_Limit;
         return;
      end if;
      if L.Photometric = 6
        and then ((L.Tiled and then (L.Chunk_Width mod L.Sub_H /= 0 or else L.Chunk_Height mod L.Sub_V /= 0))
                  or else (not L.Tiled and then L.Chunk_Height mod L.Sub_V /= 0 and then L.Down > 1))
      then
         return;  --  chunks that split a block of subsampled pixels
      end if;

      declare
         Planes  : constant Big := (if L.Planar then L.Samples else 1);
         Chunks  : constant Big := Planes * L.Across * L.Down;
         Offsets : constant Tag_Name := (if L.Tiled then Tile_Offsets else Strip_Offsets);
         Counts  : constant Tag_Name := (if L.Tiled then Tile_Byte_Counts else Strip_Byte_Counts);
      begin
         if not L.Interchange
           and then (Dir.Fields (Offsets).Count < Chunks
                     or else (Dir.Fields (Counts).Present and then Dir.Fields (Counts).Count < Chunks)
                     or else (not Dir.Fields (Counts).Present and then L.Scheme /= 1))
         then
            return;
         end if;
      end;
      Status := Decoded;
   end Plan;

   ---------------------------------------------------------------------------
   --  Decompression
   ---------------------------------------------------------------------------

   --  PackBits into Output, until Output is full; False when the runs end
   --  before it is.
   function Unpack_Bits (Input : Byte_Array; Output : out Byte_Array) return Boolean is
      I : Offset := Input'First;
      O : Offset := Output'First;
   begin
      while O <= Output'Last loop
         if I > Input'Last then
            return False;
         end if;
         declare
            N : constant Natural := Natural (Input (I));
         begin
            I := I + 1;
            if N < 128 then
               --  N + 1 bytes as they are.
               for K in 0 .. Offset (N) loop
                  exit when O > Output'Last;
                  if I + K > Input'Last then
                     return False;
                  end if;
                  Output (O) := Input (I + K);
                  O := O + 1;
               end loop;
               I := I + Offset (N) + 1;
            elsif N > 128 then
               --  The next byte, 257 - N times.
               if I > Input'Last then
                  return False;
               end if;
               for K in 1 .. 257 - N loop
                  exit when O > Output'Last;
                  Output (O) := Input (I);
                  O := O + 1;
               end loop;
               I := I + 1;
            end if;
         end;
      end loop;
      return True;
   end Unpack_Bits;

   --  A byte with its bits in the other order.
   function Reversed_Bits (B : Byte) return Byte is
      Result : Byte := 0;
      V      : Byte := B;
   begin
      for I in 1 .. 8 loop
         Result := Result * 2 + (V and 1);
         V := V / 2;
      end loop;
      return Result;
   end Reversed_Bits;

   --  Expand one chunk's stored bytes Raw into Output, which they must fill
   --  at least up to Needed bytes; a deflated chunk may carry up to all of
   --  Output (a last strip written with all its rows). False when they do
   --  not, or are not a valid stream.
   function Expand (Raw : Byte_Array; L : Layout; Output : in out Byte_Array; Needed : Big) return Boolean is
      Wanted : Byte_Array renames Output (Output'First .. Output'First + Offset (Needed) - 1);
   begin
      case L.Scheme is
         when 1 =>
            if Big (Raw'Length) < Needed then
               return False;
            end if;
            Wanted := Raw (Raw'First .. Raw'First + Offset (Needed) - 1);
            return True;
         when 32_773 =>
            return Unpack_Bits (Raw, Wanted);
         when 2 .. 4 =>
            declare
               Ok : Boolean;
            begin
               Fax.Decompress
                 (Raw, (case L.Scheme is when 2 => Fax.Modified_Huffman, when 3 => Fax.T4, when others => Fax.T6),
                  L.Two_D, Positive (L.Chunk_Width), Wanted, Ok);
               return Ok;
            end;
         when 5 =>
            declare
               Last : Offset;
               Ok   : Boolean;
            begin
               LZW.Decompress (Raw, Wanted, Last, Ok);
               return Ok and then Last = Wanted'Last;
            end;
         when others =>
            declare
               Last : Offset;
               Ok   : Boolean;
            begin
               Imagelib.Inflation.Inflate (Raw, Zlib.Zlib_Header, Output, Last, Ok);
               return Ok and then Big (Last - Output'First + 1) >= Needed;
            end;
      end case;
   end Expand;

   ---------------------------------------------------------------------------
   --  Colour
   ---------------------------------------------------------------------------

   --  A sample of Bits bits scaled to 0 .. 255 (16-bit samples are already
   --  reduced to their high byte when they are stored).
   function Scaled (V : Byte; Bits : Big) return Byte is
     (case Bits is
         when 1 => (if V /= 0 then 255 else 0),
         when 2 => V * 85,
         when 4 => V * 17,
         when others => V);

   --  X / 2 ** 16 rounded down, as C's arithmetic shift does a negative int.
   function Floor_Shift (X : Big) return Big is
     (if X >= 0 then X / 65_536 else -((-X + 65_535) / 65_536));

   function Clamped (X : Big) return Byte is (Byte (Big'Max (0, Big'Min (255, X))));

   --  libtiff's YCbCr to RGB conversion (TIFFYCbCrToRGBInit and
   --  TIFFYCbCrtoRGB), in the same fixed point, so a file reads as libtiff
   --  -- and PIL through it -- reads it.
   type Int_Table is array (0 .. 255) of Big;

   type YCbCr_Tables is record
      Cr_R, Cb_B, Cr_G, Cb_G, Y : Int_Table := [others => 0];
   end record;

   function Make_Tables (Data : Byte_Array; Dir : Directory) return YCbCr_Tables is
      Luma_R : constant Float := Rational (Data, Dir, YCbCr_Coefficients, 0, 0.299);
      Luma_G : constant Float := Rational (Data, Dir, YCbCr_Coefficients, 1, 0.587);
      Luma_B : constant Float := Rational (Data, Dir, YCbCr_Coefficients, 2, 0.114);
      RBW    : array (0 .. 5) of Float := [0.0, 255.0, 128.0, 255.0, 128.0, 255.0];
      T      : YCbCr_Tables;

      function Clamp (X, Low, High : Float) return Float is (Float'Min (High, Float'Max (Low, X)));

      function Fix (X : Float) return Big is (Big (Long_Float'Truncation (Long_Float (X * 65_536.0) + 0.5)));

      function Code_To_Value (C : Integer; Black, White : Float; Span : Float) return Float is
        ((Float (C) - Black) * Span / (if White - Black /= 0.0 then White - Black else 1.0));

      function Truncated (X : Float) return Big is (Big (Float'Truncation (Clamp (X, -4096.0, 4096.0))));

      Green : constant Float := (if Luma_G /= 0.0 then Luma_G else 1.0);
      F1    : constant Float := 2.0 - 2.0 * Luma_R;
      D1    : constant Big := Fix (Clamp (F1, 0.0, 2.0));
      D2    : constant Big := -Fix (Clamp (Luma_R * F1 / Green, 0.0, 2.0));
      F3    : constant Float := 2.0 - 2.0 * Luma_B;
      D3    : constant Big := Fix (Clamp (F3, 0.0, 2.0));
      D4    : constant Big := -Fix (Clamp (Luma_B * F3 / Green, 0.0, 2.0));
   begin
      for I in RBW'Range loop
         RBW (I) := Rational (Data, Dir, Reference_Black_White, Big (I), RBW (I));
      end loop;
      for I in 0 .. 255 loop
         declare
            Cr : constant Big := Truncated (Code_To_Value (I - 128, RBW (4) - 128.0, RBW (5) - 128.0, 127.0));
            Cb : constant Big := Truncated (Code_To_Value (I - 128, RBW (2) - 128.0, RBW (3) - 128.0, 127.0));
         begin
            T.Cr_R (I) := Floor_Shift (D1 * Cr + 32_768);
            T.Cb_B (I) := Floor_Shift (D3 * Cb + 32_768);
            T.Cr_G (I) := D2 * Cr;
            T.Cb_G (I) := D4 * Cb + 32_768;
            T.Y (I)    := Truncated (Code_To_Value (I, RBW (0), RBW (1), 255.0));
         end;
      end loop;
      return T;
   end Make_Tables;

   --  The held channels (Kept per pixel) as RGBA, into Result.
   procedure Convert (Data : Byte_Array; Dir : Directory; L : Layout; Store : Byte_Array; Result : in out Image) is
      type Palette is array (Byte) of Byte;
      Red, Green, Blue : Palette := [others => 0];
      Pixels : constant Natural := Natural (L.Width * L.Height);

      --  PIL's CMYK to RGB: the ink scaled by the paper the black leaves.
      function Ink (C, K : Byte) return Byte is
         Paper : constant Natural := 255 - Natural (K);
         Tmp   : constant Natural := Natural (C) * Paper + 128;
      begin
         return Byte (Paper - (Tmp / 256 + Tmp) / 256);
      end Ink;
   begin
      if L.Photometric = 3 then
         --  A 16-bit colour map keeps its high byte, as PIL reads it.
         declare
            Entries : constant Big := 2 ** Natural (L.Bits);

            function Entry_Of (I : Big) return Byte is
              (Byte (Big'Max (0, Element (Data, Dir, Color_Map, I)) / 256 mod 256));
         begin
            for I in 0 .. Entries - 1 loop
               Red (Byte (I))   := Entry_Of (I);
               Green (Byte (I)) := Entry_Of (Entries + I);
               Blue (Byte (I))  := Entry_Of (2 * Entries + I);
            end loop;
         end;
      end if;

      declare
         --  Each pixel's kept channels to RGBA.
         procedure Paint (Target : in out Byte_Array) is
         begin
            for P in 0 .. Pixels - 1 loop
               declare
                  At_P    : constant Offset := Store'First + Offset (P) * Offset (L.Kept);
                  R, G, B : Byte;
                  A       : Byte := 255;
               begin
                  case L.Photometric is
                     when 0 | 1 =>
                        G := Scaled (Store (At_P), L.Bits);
                        if L.Photometric = 0 then
                           G := 255 - G;
                        end if;
                        R := G;
                        B := G;
                     when 3 =>
                        R := Red (Store (At_P));
                        G := Green (Store (At_P));
                        B := Blue (Store (At_P));
                     when 5 =>
                        R := Ink (Store (At_P), Store (At_P + 3));
                        G := Ink (Store (At_P + 1), Store (At_P + 3));
                        B := Ink (Store (At_P + 2), Store (At_P + 3));
                     when others =>
                        R := Scaled (Store (At_P), L.Bits);
                        G := Scaled (Store (At_P + 1), L.Bits);
                        B := Scaled (Store (At_P + 2), L.Bits);
                  end case;
                  if L.Alpha /= None then
                     A := Scaled (Store (At_P + Offset (L.Colour)), L.Bits);
                  end if;
                  if L.Alpha = Premultiplied then
                     --  Back to straight alpha, rounding down as PIL does.
                     if A = 0 then
                        R := 0;
                        G := 0;
                        B := 0;
                     elsif A < 255 then
                        R := Byte (Natural'Min (255, Natural (R) * 255 / Natural (A)));
                        G := Byte (Natural'Min (255, Natural (G) * 255 / Natural (A)));
                        B := Byte (Natural'Min (255, Natural (B) * 255 / Natural (A)));
                     end if;
                  end if;
                  Target (4 * Offset (P)) := R;
                  Target (4 * Offset (P) + 1) := G;
                  Target (4 * Offset (P) + 2) := B;
                  Target (4 * Offset (P) + 3) := A;
               end;
            end loop;
         end Paint;
      begin
         Imagelib.Buffers.Fill (Result, Natural (L.Width), Natural (L.Height), Paint'Access);
      end;
   end Convert;

   ---------------------------------------------------------------------------
   --  Decoding
   ---------------------------------------------------------------------------

   procedure Decode
     (Data   : Byte_Array;
      Bounds : Limits;
      Result : out Image;
      Status : out Outcome;
      Turn   : out Orientation)
   is
      Dir   : Directory;
      L     : Layout;
      Store : Byte_Array_Access;  --  Kept channels per pixel, row-major
      Chunk : Byte_Array_Access;  --  One chunk's decompressed bytes
      Copy  : Byte_Array_Access;  --  One chunk's stored bytes, bit-reversed

      procedure Release is
      begin
         Free (Store);
         Free (Chunk);
         Free (Copy);
      end Release;
   begin
      Result := (others => <>);
      Turn   := 1;
      Read_Directory (Data, Dir, Status);
      if Status /= Decoded then
         return;
      end if;
      Plan (Data, Dir, Bounds, L, Status);
      if Status /= Decoded then
         return;
      end if;

      declare
         Planes     : constant Big := (if L.Planar then L.Samples else 1);
         Per_Pixel  : constant Big := (if L.Planar then 1 else L.Samples);
         --  YCbCr samples converted here; a JPEG stream converts its own.
         YCbCr      : constant Boolean := L.Photometric = 6 and then not L.JPEG;
         Block      : constant Big := L.Sub_H * L.Sub_V + 2;
         --  A row of a chunk, or for YCbCr a row of subsampling blocks.
         Row_Bytes  : constant Big :=
           (if YCbCr then (L.Chunk_Width + L.Sub_H - 1) / L.Sub_H * Block
            else (L.Chunk_Width * Per_Pixel * L.Bits + 7) / 8);
         Row_Height : constant Big := (if YCbCr then L.Sub_V else 1);
         Full_Rows  : constant Big := (L.Chunk_Height + Row_Height - 1) / Row_Height;
         Offsets    : constant Tag_Name := (if L.Tiled then Tile_Offsets else Strip_Offsets);
         Counts     : constant Tag_Name := (if L.Tiled then Tile_Byte_Counts else Strip_Byte_Counts);
         Tables     : constant YCbCr_Tables := (if YCbCr then Make_Tables (Data, Dir) else (others => <>));

         --  The sample at sample index I of the chunk row starting at byte
         --  Row, reduced to a byte: a 16-bit sample keeps its high byte.
         function Sample (Row : Offset; I : Big) return Byte is
         begin
            case L.Bits is
               when 8 =>
                  return Chunk (Row + Offset (I));
               when 16 =>
                  return Chunk (Row + Offset (2 * I) + (if Dir.Little then 1 else 0));
               when others =>
                  declare
                     Bit   : constant Big := I * L.Bits;
                     Value : constant Natural := Natural (Chunk (Row + Offset (Bit / 8)));
                     Shift : constant Natural := Natural (8 - L.Bits - Bit mod 8);
                  begin
                     return Byte (Value / 2 ** Shift mod 2 ** Natural (L.Bits));
                  end;
            end case;
         end Sample;

         --  Undo the horizontal predictor over Rows rows of the chunk: each
         --  sample was stored as its difference from the one to its left.
         procedure Undifference (Rows : Big) is
            Values : constant Big := L.Chunk_Width * Per_Pixel;
            Lo     : constant Offset := (if Dir.Little then 0 else 1);
         begin
            for R in 0 .. Rows - 1 loop
               declare
                  Row : constant Offset := Chunk'First + Offset (R * Row_Bytes);
               begin
                  if L.Bits = 8 then
                     for I in Per_Pixel .. Values - 1 loop
                        Chunk (Row + Offset (I)) := Chunk (Row + Offset (I)) + Chunk (Row + Offset (I - Per_Pixel));
                     end loop;
                  else
                     for I in Per_Pixel .. Values - 1 loop
                        declare
                           Here  : constant Offset := Row + Offset (2 * I);
                           There : constant Offset := Row + Offset (2 * (I - Per_Pixel));
                           Sum   : constant Natural :=
                             (Natural (Chunk (Here + Lo)) + 256 * Natural (Chunk (Here + 1 - Lo))
                              + Natural (Chunk (There + Lo)) + 256 * Natural (Chunk (There + 1 - Lo)))
                             mod 65_536;
                        begin
                           Chunk (Here + Lo)     := Byte (Sum mod 256);
                           Chunk (Here + 1 - Lo) := Byte (Sum / 256);
                        end;
                     end loop;
                  end if;
               end;
            end loop;
         end Undifference;

         procedure Put (X, Y, Channel : Big; Value : Byte) is
         begin
            Store (Store'First + Offset ((Y * L.Width + X) * L.Kept + Channel)) := Value;
         end Put;

         --  Copy a chunk's samples, Rows rows of them, into Store at its place.
         procedure Place (Plane, Left, Top, Rows : Big) is
         begin
            for R in 0 .. Rows - 1 loop
               exit when Top + R >= L.Height;
               declare
                  Row : constant Offset := Chunk'First + Offset (R * Row_Bytes);
               begin
                  for C in 0 .. L.Chunk_Width - 1 loop
                     exit when Left + C >= L.Width;
                     for S in 0 .. Per_Pixel - 1 loop
                        if Plane + S < L.Kept then
                           Put (Left + C, Top + R, Plane + S, Sample (Row, C * Per_Pixel + S));
                        end if;
                     end loop;
                  end loop;
               end;
            end loop;
         end Place;

         --  The same for YCbCr: Rows rows of blocks, each block's luma
         --  samples sharing its one pair of chroma samples, as RGB.
         procedure Place_YCbCr (Left, Top, Rows : Big) is
         begin
            for BR in 0 .. Rows - 1 loop
               for BC in 0 .. (L.Chunk_Width + L.Sub_H - 1) / L.Sub_H - 1 loop
                  declare
                     At_Block : constant Offset := Chunk'First + Offset (BR * Row_Bytes + BC * Block);
                     Cb       : constant Natural := Natural (Chunk (At_Block + Offset (Block - 2)));
                     Cr       : constant Natural := Natural (Chunk (At_Block + Offset (Block - 1)));
                  begin
                     for DY in 0 .. L.Sub_V - 1 loop
                        for DX in 0 .. L.Sub_H - 1 loop
                           declare
                              X : constant Big := Left + BC * L.Sub_H + DX;
                              Y : constant Big := Top + BR * L.Sub_V + DY;
                              V : constant Big := Tables.Y (Natural (Chunk (At_Block + Offset (DY * L.Sub_H + DX))));
                           begin
                              if X < L.Width and then Y < L.Height and then BC * L.Sub_H + DX < L.Chunk_Width then
                                 Put (X, Y, 0, Clamped (V + Tables.Cr_R (Cr)));
                                 Put (X, Y, 1, Clamped (V + Floor_Shift (Tables.Cb_G (Cb) + Tables.Cr_G (Cr))));
                                 Put (X, Y, 2, Clamped (V + Tables.Cb_B (Cb)));
                              end if;
                           end;
                        end loop;
                     end loop;
                  end;
               end loop;
            end loop;
         end Place_YCbCr;

         --  The rows (of blocks, for YCbCr) the chunk in row Down must hold.
         function Rows_Of (Down : Big) return Big is
           (if L.Tiled then Full_Rows
            else (Big'Min (L.Chunk_Height, L.Height - Down * L.Chunk_Height) + Row_Height - 1) / Row_Height);

         --  The most one stored byte can expand to: PackBits 64 (a two-byte
         --  run of 128), Deflate about 1032, LZW up to 4096 bytes a 12-bit code.
         --  A Huffman-coded JPEG stream spends at least a bit on each 8 x 8
         --  block of each component, about 1400 bytes of samples a byte at
         --  most (three components, luma sampled 4 x 4); 4096 leaves room.
         --  An arithmetic-coded stream can do better on a flat picture, and
         --  one that does is refused: TIFF writers do not write them. A fax
         --  row takes at least a bit (T.6's one vertical code for a row like
         --  the one above).
         Ratio : constant Big :=
           (case L.Scheme is
               when 1 => 1, when 32_773 => 64, when 5 => 2_731, when 6 | 7 => 4_096, when 2 .. 4 => 8 * Row_Bytes,
               when others => 1_032);

         --  How a JPEG stream stores its colour, as the photometric tag says.
         Colour : constant Imagelib.Codecs.JPEG.Stored_Colour :=
           (case L.Photometric is
               when 2 => Imagelib.Codecs.JPEG.RGB,
               when 6 => Imagelib.Codecs.JPEG.YCbCr,
               when others => Imagelib.Codecs.JPEG.Grey);

         --  Where chunk Index's stored bytes are, Needed bytes when the file
         --  gives no counts (uncompressed); -1 for a value that is no offset.
         procedure Locate (Index, Needed : Big; Where, Size : out Big) is
         begin
            if L.Interchange then
               Where := Element (Data, Dir, JPEG_Interchange, 0);
               Size  :=
                 (if Dir.Fields (JPEG_Interchange_Length).Present
                  then Element (Data, Dir, JPEG_Interchange_Length, 0)
                  else Big (Data'Length) - Where);
            else
               Where := Element (Data, Dir, Offsets, Index);
               Size  := (if Dir.Fields (Counts).Present then Element (Data, Dir, Counts, Index) else Needed);
            end if;
         end Locate;

         --  The JPEGTables stream that completes every abbreviated stream,
         --  First .. Last in Data; empty when there is none.
         Tables_First : constant Offset :=
           (if Dir.Fields (JPEG_Tables).Present and then not L.Interchange
            then Data'First + Offset (Dir.Fields (JPEG_Tables).Where) else Data'First);
         Tables_Last  : constant Offset :=
           (if Dir.Fields (JPEG_Tables).Present and then not L.Interchange
            then Tables_First
                 + Offset (Dir.Fields (JPEG_Tables).Count * Type_Size (Big (Dir.Fields (JPEG_Tables).Kind))) - 1
            else Data'First - 1);

         --  Whether every chunk lies in the file and is large enough for
         --  what it must expand to, so that a small file declaring a large
         --  image is refused before the image's memory is taken.
         function Chunks_Fit return Boolean is
            Index : Big := 0;
         begin
            for Plane in 0 .. Planes - 1 loop
               for Down in 0 .. L.Down - 1 loop
                  for Across in 0 .. L.Across - 1 loop
                     if Plane < L.Kept then
                        declare
                           Needed : constant Big := Rows_Of (Down) * Row_Bytes;
                           Where, Size : Big;
                        begin
                           Locate (Index, Needed, Where, Size);
                           if Where < 0 or else Size < 0 or else Where + Size > Big (Data'Length)
                             or else Size * Ratio < Needed
                           then
                              return False;
                           end if;
                        end;
                     end if;
                     Index := Index + 1;
                  end loop;
               end loop;
            end loop;
            return True;
         end Chunks_Fit;

         Chunk_Index : Big := 0;
      begin
         if not Chunks_Fit then
            Status := Malformed;
            return;
         end if;
         Store := new Byte_Array (1 .. Offset (L.Width * L.Height * L.Kept));
         Chunk := new Byte_Array (1 .. Offset (Full_Rows * Row_Bytes));
         for Plane in 0 .. Planes - 1 loop
            for Down in 0 .. L.Down - 1 loop
               for Across in 0 .. L.Across - 1 loop
                  --  Planes past the channels kept (extra samples that are
                  --  not alpha) are not decompressed at all.
                  if Plane < L.Kept then
                     declare
                        Top    : constant Big := Down * L.Chunk_Height;
                        Rows   : constant Big := Rows_Of (Down);
                        Needed : constant Big := Rows * Row_Bytes;
                        Where  : Big;  --  Checked by Chunks_Fit to lie in the file
                        Size   : Big;
                        Ok     : Boolean;
                        Failure : Outcome := Malformed;
                     begin
                        Locate (Chunk_Index, Needed, Where, Size);
                        declare
                           Raw : Byte_Array renames
                             Data (Data'First + Offset (Where) .. Data'First + Offset (Where + Size) - 1);
                        begin
                           if L.Scheme = 6
                             and then (Raw'Length < 2 or else Raw (Raw'First) /= 16#FF#
                                       or else Raw (Raw'First + 1) /= 16#D8#)
                           then
                              --  Old-style JPEG held as bare tables and
                              --  entropy-coded strips, not whole streams.
                              Failure := Unsupported;
                              Ok := False;
                           elsif L.JPEG then
                              --  A whole tile, or a strip of Rows rows (a last
                              --  strip may still be written full height).
                              Imagelib.Codecs.JPEG.Decode_Embedded
                                (Tables     => Data (Tables_First .. Tables_Last),
                                 Stream     => Raw,
                                 Colour     => Colour,
                                 Bounds     => Bounds,
                                 Width      => Positive (L.Chunk_Width),
                                 Least_Rows => Positive (if L.Tiled then L.Chunk_Height else Rows),
                                 Most_Rows  => Positive (L.Chunk_Height),
                                 Output     => Chunk.all,
                                 Status     => Failure);
                              Ok := Failure = Decoded;
                           elsif L.Reversed then
                              Copy := new Byte_Array (Raw'Range);
                              for I in Raw'Range loop
                                 Copy (I) := Reversed_Bits (Raw (I));
                              end loop;
                              Ok := Expand (Copy.all, L, Chunk.all, Needed);
                              Free (Copy);
                           else
                              Ok := Expand (Raw, L, Chunk.all, Needed);
                           end if;
                        end;
                        if not Ok then
                           Release;
                           Status := (if Failure = Decoded then Malformed else Failure);
                           return;
                        end if;
                        if L.Differenced then
                           Undifference (Rows);
                        end if;
                        if YCbCr then
                           Place_YCbCr (Across * L.Chunk_Width, Top, Rows);
                        else
                           Place (Plane, Across * L.Chunk_Width, Top, Rows);
                        end if;
                     end;
                  end if;
                  Chunk_Index := Chunk_Index + 1;
               end loop;
            end loop;
         end loop;
      end;

      Convert (Data, Dir, L, Store.all, Result);
      Release;
      Turn   := Turn_Of (Data, Dir);
      Status := Decoded;
   exception
      --  Nothing escapes: a failure anywhere is a malformed file.
      when Error : others =>
         Release;
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
         Turn   := 1;
   end Decode;

end Imagelib.Codecs.TIFF;
