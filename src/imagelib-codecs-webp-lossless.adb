with Ada.Unchecked_Deallocation;
with Interfaces;

package body Imagelib.Codecs.WebP.Lossless is

   use Buffers;
   use Interfaces;

   subtype U32 is Unsigned_32;
   subtype U64 is Unsigned_64;

   ---------------------------------------------------------------------------
   --  Bits, least significant first
   ---------------------------------------------------------------------------

   --  A reader over the stream's bytes. Bits past the end read as zero and
   --  set Past_End, which a decode checks: a truncated stream is malformed.
   type Reader is record
      Buf      : Byte_Buffer_Access;
      Pos      : Natural := 0;
      Val      : U64 := 0;
      Count    : Natural := 0;
      Past_End : Boolean := False;
   end record;

   --  Top the window up to at least 57 bits, or to the end of the data.
   procedure Fill (R : in out Reader) is
   begin
      while R.Count <= 56 and then R.Pos < R.Buf'Length loop
         R.Val := R.Val or Shift_Left (U64 (R.Buf (R.Pos)), R.Count);
         R.Pos := R.Pos + 1;
         R.Count := R.Count + 8;
      end loop;
   end Fill;

   --  Consume N bits (N <= 32).
   procedure Skip (R : in out Reader; N : Natural) is
   begin
      if N > R.Count then
         Fill (R);
         if N > R.Count then
            R.Past_End := True;
            R.Val := 0;
            R.Count := 0;
            return;
         end if;
      end if;
      R.Val := Shift_Right (R.Val, N);
      R.Count := R.Count - N;
   end Skip;

   --  The next N bits (N <= 32) as a number, consumed.
   function Read_Bits (R : in out Reader; N : Natural) return Natural is
      Result : U64;
   begin
      if N = 0 then
         return 0;
      end if;
      if R.Count < N then
         Fill (R);
      end if;
      Result := R.Val and (Shift_Left (1, N) - 1);
      Skip (R, N);
      return Natural (Result);
   end Read_Bits;

   ---------------------------------------------------------------------------
   --  Canonical prefix codes
   ---------------------------------------------------------------------------

   Max_Code_Length : constant := 15;

   --  The longest first-level index of a lookup table; longer codes go on
   --  to a second-level table.
   Root_Bits_Max : constant := 8;

   --  Enough for any table: a full first level and 256 second-level tables
   --  of 2 ** (15 - 8) entries.
   Scratch_Size : constant := 2 ** Root_Bits_Max + 2 ** Root_Bits_Max * 2 ** (Max_Code_Length - Root_Bits_Max);

   --  The most table entries one image may hold, all its codes together
   --  (64 MiB): beyond any encoder's output, refused rather than allocated.
   Max_Entries : constant := 2 ** 24;

   type Length_Array is array (Natural range <>) of Natural;

   --  A lookup table in a decoder's storage. Root_Bits 0 is a code of one
   --  symbol, read in no bits. An entry holds a length in its low byte and a
   --  value in its high half: a symbol, or for a first-level entry whose
   --  length exceeds Root_Bits, the offset of its second-level table.
   type Table_Ref is record
      Offset    : Natural := 0;
      Root_Bits : Natural := 0;
   end record;

   --  A meta prefix code's five codes: green with lengths and cache
   --  indices, red, blue, alpha and distance.
   type Code_Group is array (0 .. 4) of Table_Ref;
   type Group_Array is array (Natural range <>) of Code_Group;
   type Group_Array_Access is access Group_Array;

   procedure Free_Groups is new Ada.Unchecked_Deallocation (Group_Array, Group_Array_Access);

   type Decoder is record
      R       : Reader;
      Entries : Word_Holder;
      Used    : Natural := 0;
      Scratch : Word_Holder;
   end record;

   function Entry_Of (Bits, Value : Natural) return U32 is (U32 (Bits) or Shift_Left (U32 (Value), 16));

   --  Reverse-increment Key, a Len-bit code written least significant bit
   --  first: the next code of that length in the order the table fills.
   function Next_Key (Key : U32; Len : Positive) return U32 is
      Step : U32 := Shift_Left (1, Len - 1);
   begin
      while (Key and Step) /= 0 loop
         Step := Shift_Right (Step, 1);
      end loop;
      return (if Step /= 0 then (Key and (Step - 1)) + Step else Key);
   end Next_Key;

   --  Room for N more entries in the decoder's storage.
   procedure Reserve (D : in out Decoder; N : Natural) is
   begin
      if D.Used + N > Max_Entries then
         raise Unsupported_Data;
      end if;
      if D.Entries.Data = null or else D.Used + N > D.Entries.Data'Length then
         declare
            Size  : Natural := (if D.Entries.Data = null then 4096 else D.Entries.Data'Length);
            Grown : Word_Array_Access;
         begin
            while Size < D.Used + N loop
               Size := 2 * Size;
            end loop;
            Grown := new Word_Array (0 .. Size - 1);
            if D.Entries.Data /= null then
               Grown (0 .. D.Used - 1) := D.Entries.Data (0 .. D.Used - 1);
            end if;
            Free (D.Entries.Data);
            D.Entries.Data := Grown;
         end;
      end if;
   end Reserve;

   --  Build the lookup table of a canonical code from its lengths; an
   --  incomplete or oversubscribed code is malformed, but a single symbol of
   --  any length is a code read in no bits.
   procedure Build (D : in out Decoder; Lengths : Length_Array; Ref : out Table_Ref) is
      Count   : array (0 .. Max_Code_Length) of Natural := [others => 0];
      Offset  : array (1 .. Max_Code_Length + 1) of Natural;
      Sorted  : array (0 .. Lengths'Length) of Natural := [others => 0];
      Total   : Natural;
      Max_Len : Natural := 0;
      Open    : Integer := 1;
      T       : Word_Array renames D.Scratch.Data.all;
   begin
      for L of Lengths loop
         if L > Max_Code_Length then
            raise Malformed_Data;
         end if;
         Count (L) := Count (L) + 1;
      end loop;
      Total := Lengths'Length - Count (0);
      if Total = 0 then
         raise Malformed_Data;
      end if;
      for Len in 1 .. Max_Code_Length loop
         Open := 2 * Open - Count (Len);
         if Open < 0 then
            raise Malformed_Data;
         end if;
         if Count (Len) > 0 then
            Max_Len := Len;
         end if;
      end loop;

      Offset (1) := 0;
      for Len in 1 .. Max_Code_Length loop
         Offset (Len + 1) := Offset (Len) + Count (Len);
      end loop;
      for S in Lengths'Range loop
         if Lengths (S) > 0 then
            Sorted (Offset (Lengths (S))) := S - Lengths'First;
            Offset (Lengths (S)) := Offset (Lengths (S)) + 1;
         end if;
      end loop;

      if Total = 1 then
         Reserve (D, 1);
         D.Entries.Data (D.Used) := Entry_Of (0, Sorted (0));
         Ref := (Offset => D.Used, Root_Bits => 0);
         D.Used := D.Used + 1;
         return;
      elsif Open /= 0 then
         raise Malformed_Data;
      end if;

      declare
         Root_Bits   : constant Positive := Natural'Min (Root_Bits_Max, Max_Len);
         Root_Size   : constant Positive := 2 ** Root_Bits;
         Mask        : constant U32 := U32 (Root_Size - 1);
         Table_Start : Natural := 0;
         Table_Bits  : Natural;
         Table_Size  : Natural := Root_Size;
         Total_Size  : Natural := Root_Size;
         Key         : U32 := 0;
         Low         : U32 := U32'Last;
         Symbol      : Natural := 0;
         Step        : Positive;

         --  Code in T at Start + Index, Start + Index + Step, ... below
         --  Start + Size.
         procedure Replicate (Start, Index, Every, Size : Natural; Code : U32) is
            I : Natural := Index;
         begin
            while I < Size loop
               T (Start + I) := Code;
               I := I + Every;
            end loop;
         end Replicate;

         --  The width of the second-level table a code of length Len opens.
         function Next_Table_Bits (Len : Positive) return Natural is
            L    : Natural := Len;
            Left : Integer := 2 ** (Len - Root_Bits);
         begin
            while L < Max_Code_Length loop
               Left := Left - Count (L);
               exit when Left <= 0;
               L := L + 1;
               Left := 2 * Left;
            end loop;
            return L - Root_Bits;
         end Next_Table_Bits;
      begin
         Step := 2;
         for Len in 1 .. Root_Bits loop
            while Count (Len) > 0 loop
               Replicate (0, Natural (Key), Step, Root_Size, Entry_Of (Len, Sorted (Symbol)));
               Symbol := Symbol + 1;
               Key := Next_Key (Key, Len);
               Count (Len) := Count (Len) - 1;
            end loop;
            Step := 2 * Step;
         end loop;

         Step := 2;
         for Len in Root_Bits + 1 .. Max_Code_Length loop
            while Count (Len) > 0 loop
               if (Key and Mask) /= Low then
                  Table_Start := Table_Start + Table_Size;
                  Table_Bits := Next_Table_Bits (Len);
                  Table_Size := 2 ** Table_Bits;
                  Total_Size := Total_Size + Table_Size;
                  Low := Key and Mask;
                  T (Natural (Low)) := Entry_Of (Table_Bits + Root_Bits, Table_Start - Natural (Low));
               end if;
               Replicate
                 (Table_Start, Natural (Shift_Right (Key, Root_Bits)), Step, Table_Size,
                  Entry_Of (Len - Root_Bits, Sorted (Symbol)));
               Symbol := Symbol + 1;
               Key := Next_Key (Key, Len);
               Count (Len) := Count (Len) - 1;
            end loop;
            Step := 2 * Step;
         end loop;

         Reserve (D, Total_Size);
         D.Entries.Data (D.Used .. D.Used + Total_Size - 1) := T (0 .. Total_Size - 1);
         Ref := (Offset => D.Used, Root_Bits => Root_Bits);
         D.Used := D.Used + Total_Size;
      end;
   end Build;

   --  The next symbol in the code Ref, consumed.
   function Read_Symbol (D : in out Decoder; Ref : Table_Ref) return Natural is
      E       : U32;
      Index   : Natural;
      Entries : Word_Array renames D.Entries.Data.all;
   begin
      if Ref.Root_Bits = 0 then
         return Natural (Shift_Right (Entries (Ref.Offset), 16));
      end if;
      if D.R.Count < Max_Code_Length then
         Fill (D.R);
      end if;
      Index := Natural (D.R.Val and U64 (2 ** Ref.Root_Bits - 1));
      E := Entries (Ref.Offset + Index);
      declare
         Bits : constant Natural := Natural (E and 16#FF#);
      begin
         if Bits > Ref.Root_Bits then
            Skip (D.R, Ref.Root_Bits);
            Index := Index + Natural (Shift_Right (E, 16))
              + Natural (D.R.Val and U64 (2 ** (Bits - Ref.Root_Bits) - 1));
            E := Entries (Ref.Offset + Index);
         end if;
      end;
      Skip (D.R, Natural (E and 16#FF#));
      return Natural (Shift_Right (E, 16));
   end Read_Symbol;

   Code_Length_Order : constant array (0 .. 18) of Natural :=
     [17, 18, 0, 1, 2, 3, 4, 5, 16, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];

   --  Read one prefix code of an alphabet of Alphabet symbols and build its
   --  table.
   procedure Read_Code (D : in out Decoder; Alphabet : Positive; Ref : out Table_Ref) is
      Lengths : Length_Array (0 .. Alphabet - 1) := [others => 0];
   begin
      if Read_Bits (D.R, 1) = 1 then
         --  A simple code: one or two symbols, given directly.
         declare
            Two    : constant Boolean := Read_Bits (D.R, 1) = 1;
            Symbol : Natural := Read_Bits (D.R, (if Read_Bits (D.R, 1) = 0 then 1 else 8));
         begin
            if Symbol < Alphabet then
               Lengths (Symbol) := 1;
            end if;
            if Two then
               Symbol := Read_Bits (D.R, 8);
               if Symbol < Alphabet then
                  Lengths (Symbol) := 1;
               end if;
            end if;
         end;
      else
         --  The code lengths, themselves prefix-coded.
         declare
            Length_Lengths : Length_Array (0 .. 18) := [others => 0];
            Codes          : constant Natural := Read_Bits (D.R, 4) + 4;
            Saved          : constant Natural := D.Used;
            Length_Code    : Table_Ref;
            Max_Symbol     : Natural := Alphabet;
            Symbol         : Natural := 0;
            Previous       : Natural := 8;
         begin
            for I in 0 .. Codes - 1 loop
               Length_Lengths (Code_Length_Order (I)) := Read_Bits (D.R, 3);
            end loop;
            Build (D, Length_Lengths, Length_Code);
            if Read_Bits (D.R, 1) = 1 then
               Max_Symbol := 2 + Read_Bits (D.R, 2 + 2 * Read_Bits (D.R, 3));
               if Max_Symbol > Alphabet then
                  raise Malformed_Data;
               end if;
            end if;
            while Symbol < Alphabet and then Max_Symbol > 0 loop
               Max_Symbol := Max_Symbol - 1;
               declare
                  Code : constant Natural := Read_Symbol (D, Length_Code);
               begin
                  if Code < 16 then
                     Lengths (Symbol) := Code;
                     Symbol := Symbol + 1;
                     if Code /= 0 then
                        Previous := Code;
                     end if;
                  else
                     declare
                        Repeat : constant Natural :=
                          (case Code is
                              when 16 => Read_Bits (D.R, 2) + 3,
                              when 17 => Read_Bits (D.R, 3) + 3,
                              when others => Read_Bits (D.R, 7) + 11);
                        Length : constant Natural := (if Code = 16 then Previous else 0);
                     begin
                        if Symbol + Repeat > Alphabet then
                           raise Malformed_Data;
                        end if;
                        Lengths (Symbol .. Symbol + Repeat - 1) := [others => Length];
                        Symbol := Symbol + Repeat;
                     end;
                  end if;
               end;
               if D.R.Past_End then
                  raise Malformed_Data;
               end if;
            end loop;
            --  The length code is spent: its entries are reused.
            D.Used := Saved;
         end;
      end if;
      if D.R.Past_End then
         raise Malformed_Data;
      end if;
      Build (D, Lengths, Ref);
   end Read_Code;

   ---------------------------------------------------------------------------
   --  Entropy-coded images
   ---------------------------------------------------------------------------

   Literals      : constant := 256;
   Length_Codes  : constant := 24;
   Distance_Codes : constant := 40;
   Max_Cache_Bits : constant := 11;

   --  The size of a dimension subsampled by 2 ** Bits, rounded up.
   function Subsampled (Size, Bits : Natural) return Natural is ((Size + 2 ** Bits - 1) / 2 ** Bits);

   --  A length or distance from its prefix symbol and extra bits.
   function Prefix_Value (D : in out Decoder; Symbol : Natural) return Natural is
   begin
      if Symbol < 4 then
         return Symbol + 1;
      end if;
      declare
         Extra : constant Natural := (Symbol - 2) / 2;
         Base  : constant Natural := (2 + Symbol mod 2) * 2 ** Extra;
      begin
         return Base + Read_Bits (D.R, Extra) + 1;
      end;
   end Prefix_Value;

   --  The short distance codes: offsets (dy, 8 - dx) packed as dy * 16 + dx'.
   Plane_Codes : constant array (1 .. 120) of Natural :=
     [16#18#, 16#07#, 16#17#, 16#19#, 16#28#, 16#06#, 16#27#, 16#29#, 16#16#, 16#1a#, 16#26#, 16#2a#,
      16#38#, 16#05#, 16#37#, 16#39#, 16#15#, 16#1b#, 16#36#, 16#3a#, 16#25#, 16#2b#, 16#48#, 16#04#,
      16#47#, 16#49#, 16#14#, 16#1c#, 16#35#, 16#3b#, 16#46#, 16#4a#, 16#24#, 16#2c#, 16#58#, 16#45#,
      16#4b#, 16#34#, 16#3c#, 16#03#, 16#57#, 16#59#, 16#13#, 16#1d#, 16#56#, 16#5a#, 16#23#, 16#2d#,
      16#44#, 16#4c#, 16#55#, 16#5b#, 16#33#, 16#3d#, 16#68#, 16#02#, 16#67#, 16#69#, 16#12#, 16#1e#,
      16#66#, 16#6a#, 16#22#, 16#2e#, 16#54#, 16#5c#, 16#43#, 16#4d#, 16#65#, 16#6b#, 16#32#, 16#3e#,
      16#78#, 16#01#, 16#77#, 16#79#, 16#53#, 16#5d#, 16#11#, 16#1f#, 16#64#, 16#6c#, 16#42#, 16#4e#,
      16#76#, 16#7a#, 16#21#, 16#2f#, 16#75#, 16#7b#, 16#31#, 16#3f#, 16#63#, 16#6d#, 16#52#, 16#5e#,
      16#00#, 16#74#, 16#7c#, 16#41#, 16#4f#, 16#10#, 16#20#, 16#62#, 16#6e#, 16#30#, 16#73#, 16#7d#,
      16#51#, 16#5f#, 16#40#, 16#72#, 16#7e#, 16#61#, 16#6f#, 16#50#, 16#71#, 16#7f#, 16#60#, 16#70#];

   --  The distance, in pixels, a distance code means in an image Width wide.
   function Distance_Of (Code : Positive; Width : Positive) return Positive is
   begin
      if Code > 120 then
         return Code - 120;
      end if;
      declare
         Packed : constant Natural := Plane_Codes (Code);
         Dist   : constant Integer := (Packed / 16) * Width + 8 - Packed mod 16;
      begin
         return (if Dist >= 1 then Dist else 1);
      end;
   end Distance_Of;

   --  Decode an entropy-coded image of Width x Height: its colour cache, its
   --  meta prefix codes when Top_Level (the main image; transform images
   --  have one group), its codes, then its pixels.
   function Decode_Entropy_Image
     (D : in out Decoder; Width, Height : Positive; Top_Level : Boolean) return Word_Array_Access
   is
      Cache_Bits : Natural := 0;
      Meta       : Word_Holder;
      Meta_Bits  : Natural := 0;
      Meta_Width : Natural := 0;
      Group_Count : Natural := 1;
      Group_Max  : Positive := 1;
      Mapping    : Word_Holder;
      Groups     : Group_Array_Access;
      Result     : Word_Holder;
      Cache      : Word_Holder;
   begin
      if Read_Bits (D.R, 1) = 1 then
         Cache_Bits := Read_Bits (D.R, 4);
         if Cache_Bits not in 1 .. Max_Cache_Bits then
            raise Malformed_Data;
         end if;
      end if;

      if Top_Level and then Read_Bits (D.R, 1) = 1 then
         Meta_Bits := Read_Bits (D.R, 3) + 2;
         Meta_Width := Subsampled (Width, Meta_Bits);
         Meta.Data := Decode_Entropy_Image (D, Meta_Width, Subsampled (Height, Meta_Bits), False);
         for P of Meta.Data.all loop
            P := Shift_Right (P, 8) and 16#FFFF#;
            Group_Max := Positive'Max (Group_Max, Natural (P) + 1);
         end loop;
         Group_Count := Group_Max;
         --  Many groups, or more than pixels: number those used densely, so
         --  that a hostile image cannot make tables for unused ones.
         if Group_Max > 1000 or else Group_Max > Width * Height then
            Mapping.Data := new Word_Array'(0 .. Group_Max - 1 => U32'Last);
            Group_Count := 0;
            for P of Meta.Data.all loop
               if Mapping.Data (Natural (P)) = U32'Last then
                  Mapping.Data (Natural (P)) := U32 (Group_Count);
                  Group_Count := Group_Count + 1;
               end if;
               P := Mapping.Data (Natural (P));
            end loop;
         end if;
      end if;
      if D.R.Past_End then
         raise Malformed_Data;
      end if;

      Groups := new Group_Array (0 .. Group_Count - 1);
      for I in 0 .. Group_Max - 1 loop
         declare
            Unused : constant Boolean := Mapping.Data /= null and then Mapping.Data (I) = U32'Last;
            Saved  : constant Natural := D.Used;
            Group  : Code_Group;
         begin
            for J in Code_Group'Range loop
               Read_Code
                 (D,
                  (case J is
                      when 0 => Literals + Length_Codes + (if Cache_Bits > 0 then 2 ** Cache_Bits else 0),
                      when 4 => Distance_Codes,
                      when others => Literals),
                  Group (J));
            end loop;
            if Unused then
               --  Read to stay in step, but not kept.
               D.Used := Saved;
            else
               Groups ((if Mapping.Data = null then I else Natural (Mapping.Data (I)))) := Group;
            end if;
         end;
      end loop;

      Result.Data := new Word_Array (0 .. Width * Height - 1);
      if Cache_Bits > 0 then
         Cache.Data := new Word_Array'(0 .. 2 ** Cache_Bits - 1 => 0);
      end if;

      declare
         Pixels : Word_Array renames Result.Data.all;
         Total  : constant Natural := Width * Height;
         Pos    : Natural := 0;
         X, Y   : Natural := 0;
         Group  : Code_Group := Groups (0);
         Shift  : constant Natural := 32 - Cache_Bits;

         --  Remember Pixel in the colour cache.
         procedure Remember (Pixel : U32) with Inline is
         begin
            if Cache_Bits > 0 then
               Cache.Data (Natural (Shift_Right (16#1E35_A7BD# * Pixel, Shift))) := Pixel;
            end if;
         end Remember;

         procedure Advance with Inline is
         begin
            Pos := Pos + 1;
            X := X + 1;
            if X = Width then
               X := 0;
               Y := Y + 1;
            end if;
         end Advance;
      begin
         while Pos < Total loop
            if Meta.Data /= null then
               Group := Groups (Natural (Meta.Data ((Y / 2 ** Meta_Bits) * Meta_Width + X / 2 ** Meta_Bits)));
            end if;
            declare
               Green : constant Natural := Read_Symbol (D, Group (0));
            begin
               if Green < Literals then
                  declare
                     Red   : constant Natural := Read_Symbol (D, Group (1));
                     Blue  : constant Natural := Read_Symbol (D, Group (2));
                     Alpha : constant Natural := Read_Symbol (D, Group (3));
                     Pixel : constant U32 :=
                       Shift_Left (U32 (Alpha), 24) or Shift_Left (U32 (Red), 16) or Shift_Left (U32 (Green), 8)
                       or U32 (Blue);
                  begin
                     Pixels (Pos) := Pixel;
                     Remember (Pixel);
                     Advance;
                  end;
               elsif Green < Literals + Length_Codes then
                  declare
                     Length   : constant Positive := Prefix_Value (D, Green - Literals);
                     Symbol   : constant Natural := Read_Symbol (D, Group (4));
                     Distance : constant Positive := Distance_Of (Prefix_Value (D, Symbol), Width);
                  begin
                     if Distance > Pos or else Length > Total - Pos then
                        raise Malformed_Data;
                     end if;
                     for K in Pos .. Pos + Length - 1 loop
                        Pixels (K) := Pixels (K - Distance);
                        Remember (Pixels (K));
                     end loop;
                     Pos := Pos + Length;
                     X := X + Length;
                     Y := Y + X / Width;
                     X := X mod Width;
                  end;
               else
                  declare
                     Pixel : constant U32 := Cache.Data (Green - Literals - Length_Codes);
                  begin
                     Pixels (Pos) := Pixel;
                     Remember (Pixel);
                     Advance;
                  end;
               end if;
            end;
            if D.R.Past_End then
               raise Malformed_Data;
            end if;
         end loop;
      end;

      declare
         Done : constant Word_Array_Access := Result.Data;
      begin
         Result.Data := null;
         Free_Groups (Groups);
         return Done;
      end;
   exception
      when others =>
         Free_Groups (Groups);
         raise;
   end Decode_Entropy_Image;

   ---------------------------------------------------------------------------
   --  Transforms
   ---------------------------------------------------------------------------

   type Transform_Kind is (Predictor, Cross_Colour, Subtract_Green, Colour_Indexing);

   --  A transform as read: its kind, its block (or bundling) bits, the
   --  width of the image it applies to, and its data (the predictor or
   --  colour image, or the palette).
   type Transform is record
      Kind  : Transform_Kind := Subtract_Green;
      Bits  : Natural := 0;
      Width : Positive := 1;
      Data  : Word_Array_Access;
   end record;

   type Transform_List is array (1 .. 4) of Transform;

   --  Per channel, A + B modulo 256.
   function Add_Pixels (A, B : U32) return U32 is
     ((((A and 16#FF00_FF00#) + (B and 16#FF00_FF00#)) and 16#FF00_FF00#)
      or (((A and 16#00FF_00FF#) + (B and 16#00FF_00FF#)) and 16#00FF_00FF#));

   --  Per channel, the average of A and B rounded down.
   function Average (A, B : U32) return U32 is (Shift_Right ((A xor B) and 16#FEFE_FEFE#, 1) + (A and B));

   --  The shifts of the four channels in an ARGB word.
   Channel_Shifts : constant array (1 .. 4) of Natural := [24, 16, 8, 0];

   function Channel (P : U32; Shift : Natural) return Integer is (Integer (Shift_Right (P, Shift) and 16#FF#));

   function Clip (V : Integer) return U32 is (if V < 0 then 0 elsif V > 255 then 255 else U32 (V));

   --  Whichever of Top and Left is nearer, by Manhattan distance over the
   --  channels, to the gradient estimate Top + Left - Top_Left.
   function Select_Pixel (Top, Left, Top_Left : U32) return U32 is
      Sum : Integer := 0;
   begin
      for S of Channel_Shifts loop
         Sum := Sum + abs (Channel (Left, S) - Channel (Top_Left, S)) - abs (Channel (Top, S) - Channel (Top_Left, S));
      end loop;
      return (if Sum <= 0 then Top else Left);
   end Select_Pixel;

   --  Per channel, clamp (A + B - C).
   function Clamped_Full (A, B, C : U32) return U32 is
      Result : U32 := 0;
   begin
      for S of Channel_Shifts loop
         Result := Result or Shift_Left (Clip (Channel (A, S) + Channel (B, S) - Channel (C, S)), S);
      end loop;
      return Result;
   end Clamped_Full;

   --  Per channel, with M the average of A and B, clamp (M + (M - C) / 2).
   function Clamped_Half (A, B, C : U32) return U32 is
      M      : constant U32 := Average (A, B);
      Result : U32 := 0;
   begin
      for S of Channel_Shifts loop
         Result := Result or Shift_Left (Clip (Channel (M, S) + (Channel (M, S) - Channel (C, S)) / 2), S);
      end loop;
      return Result;
   end Clamped_Half;

   Black : constant U32 := 16#FF00_0000#;

   --  Undo the predictor transform, in place: each residual plus the
   --  prediction its block's mode makes from pixels already restored.
   procedure Undo_Predictor (T : Transform; Pixels : in out Word_Array; Height : Positive) is
      W          : constant Positive := T.Width;
      Tiles      : constant Positive := Subsampled (W, T.Bits);
   begin
      Pixels (0) := Add_Pixels (Pixels (0), Black);
      for X in 1 .. W - 1 loop
         Pixels (X) := Add_Pixels (Pixels (X), Pixels (X - 1));
      end loop;
      for Y in 1 .. Height - 1 loop
         declare
            Row  : constant Natural := Y * W;
            Tile : constant Natural := (Y / 2 ** T.Bits) * Tiles;
         begin
            Pixels (Row) := Add_Pixels (Pixels (Row), Pixels (Row - W));
            for X in 1 .. W - 1 loop
               declare
                  I    : constant Natural := Row + X;
                  Mode : constant U32 := Shift_Right (T.Data (Tile + X / 2 ** T.Bits), 8) and 16#F#;
                  L    : constant U32 := Pixels (I - 1);
                  Tp   : constant U32 := Pixels (I - W);
                  TL   : constant U32 := Pixels (I - W - 1);
                  --  Right of the last column is the row's first pixel, as
                  --  the format defines: the next word in memory.
                  TR   : constant U32 := Pixels (I - W + 1);
                  Prediction : constant U32 :=
                    (case Mode is
                        when 0 => Black,
                        when 1 => L,
                        when 2 => Tp,
                        when 3 => TR,
                        when 4 => TL,
                        when 5 => Average (Average (L, TR), Tp),
                        when 6 => Average (L, TL),
                        when 7 => Average (L, Tp),
                        when 8 => Average (TL, Tp),
                        when 9 => Average (Tp, TR),
                        when 10 => Average (Average (L, TL), Average (Tp, TR)),
                        when 11 => Select_Pixel (Tp, L, TL),
                        when 12 => Clamped_Full (L, Tp, TL),
                        when 13 => Clamped_Half (L, Tp, TL),
                        when others => Black);
               begin
                  Pixels (I) := Add_Pixels (Pixels (I), Prediction);
               end;
            end loop;
         end;
      end loop;
   end Undo_Predictor;

   --  A byte as a signed 8-bit number.
   function Signed (B : U32) return Integer is (if B >= 128 then Integer (B) - 256 else Integer (B));

   --  (T * C) / 32, rounded down, as the format's colour transform shifts.
   function Delta_Of (T, C : Integer) return Integer is
     (if T * C >= 0 then (T * C) / 32 else -((-(T * C) - 1) / 32) - 1);

   --  Undo the colour transform, in place: red and blue restored from the
   --  multipliers of each pixel's block.
   procedure Undo_Cross_Colour (T : Transform; Pixels : in out Word_Array; Height : Positive) is
      W     : constant Positive := T.Width;
      Tiles : constant Positive := Subsampled (W, T.Bits);
   begin
      for Y in 0 .. Height - 1 loop
         for X in 0 .. W - 1 loop
            declare
               Code          : constant U32 := T.Data ((Y / 2 ** T.Bits) * Tiles + X / 2 ** T.Bits);
               Green_To_Red  : constant Integer := Signed (Code and 16#FF#);
               Green_To_Blue : constant Integer := Signed (Shift_Right (Code, 8) and 16#FF#);
               Red_To_Blue   : constant Integer := Signed (Shift_Right (Code, 16) and 16#FF#);
               P             : constant U32 := Pixels (Y * W + X);
               Green         : constant Integer := Signed (Shift_Right (P, 8) and 16#FF#);
               Red           : constant U32 :=
                 U32 ((Channel (P, 16) + Delta_Of (Green_To_Red, Green)) mod 256);
               Blue          : constant U32 :=
                 U32 ((Channel (P, 0) + Delta_Of (Green_To_Blue, Green) + Delta_Of (Red_To_Blue, Signed (Red)))
                      mod 256);
            begin
               Pixels (Y * W + X) := (P and 16#FF00_FF00#) or Shift_Left (Red, 16) or Blue;
            end;
         end loop;
      end loop;
   end Undo_Cross_Colour;

   --  Undo subtract-green, in place: green added back to red and blue.
   procedure Undo_Subtract_Green (Pixels : in out Word_Array) is
   begin
      for P of Pixels loop
         declare
            Green : constant U32 := Shift_Right (P, 8) and 16#FF#;
         begin
            P := (P and 16#FF00_FF00#)
              or (((P and 16#00FF_00FF#) + (Shift_Left (Green, 16) or Green)) and 16#00FF_00FF#);
         end;
      end loop;
   end Undo_Subtract_Green;

   --  Undo colour indexing: each index (several bundled to a pixel when the
   --  palette is small) looked up in the palette, into a new image of the
   --  full width.
   function Undo_Colour_Indexing
     (T : Transform; Pixels : Word_Array; Height : Positive) return Word_Array_Access
   is
      W        : constant Positive := T.Width;
      Packed_W : constant Positive := Subsampled (W, T.Bits);
      Per_Index : constant Positive := 8 / 2 ** T.Bits;
      Result   : constant Word_Array_Access := new Word_Array (0 .. W * Height - 1);
   begin
      for Y in 0 .. Height - 1 loop
         for X in 0 .. W - 1 loop
            declare
               Green : constant U32 := Shift_Right (Pixels (Y * Packed_W + X / 2 ** T.Bits), 8) and 16#FF#;
               Index : constant U32 :=
                 Shift_Right (Green, (X mod 2 ** T.Bits) * Per_Index) and U32 (2 ** Per_Index - 1);
            begin
               Result (Y * W + X) := T.Data (Natural (Index));
            end;
         end loop;
      end loop;
      return Result;
   end Undo_Colour_Indexing;

   --  Read the transforms, then the main image, then undo the transforms in
   --  the reverse of the order they were read.
   function Decode_Image (D : in out Decoder; Width, Height : Positive) return Word_Array_Access is
      List   : Transform_List;
      Count  : Natural := 0;
      Seen   : array (Transform_Kind) of Boolean := [others => False];
      Coded_Width : Positive := Width;
      Result : Word_Holder;

      procedure Release is
      begin
         for T of List loop
            Free (T.Data);
         end loop;
      end Release;
   begin
      while Read_Bits (D.R, 1) = 1 loop
         declare
            Kind : constant Transform_Kind := Transform_Kind'Val (Read_Bits (D.R, 2));
         begin
            --  Each kind may appear once, so there are at most four.
            if Seen (Kind) then
               raise Malformed_Data;
            end if;
            Seen (Kind) := True;
            Count := Count + 1;
            declare
               T : Transform renames List (Count);
            begin
               T.Kind := Kind;
               T.Width := Coded_Width;
               case Kind is
                  when Predictor | Cross_Colour =>
                     T.Bits := Read_Bits (D.R, 3) + 2;
                     T.Data := Decode_Entropy_Image
                       (D, Subsampled (Coded_Width, T.Bits), Subsampled (Height, T.Bits), False);
                  when Subtract_Green =>
                     null;
                  when Colour_Indexing =>
                     declare
                        Colours : constant Positive := Read_Bits (D.R, 8) + 1;
                        Map     : Word_Holder;
                     begin
                        T.Bits := (if Colours > 16 then 0 elsif Colours > 4 then 1 elsif Colours > 2 then 2 else 3);
                        Map.Data := Decode_Entropy_Image (D, Colours, 1, False);
                        --  The palette is delta-coded; indices past it are
                        --  transparent black.
                        T.Data := new Word_Array'(0 .. 2 ** (8 / 2 ** T.Bits) - 1 => 0);
                        T.Data (0) := Map.Data (0);
                        for I in 1 .. Colours - 1 loop
                           T.Data (I) := Add_Pixels (Map.Data (I), T.Data (I - 1));
                        end loop;
                        Coded_Width := Subsampled (Coded_Width, T.Bits);
                     end;
               end case;
            end;
         end;
      end loop;

      Result.Data := Decode_Entropy_Image (D, Coded_Width, Height, True);
      for I in reverse 1 .. Count loop
         case List (I).Kind is
            when Predictor =>
               Undo_Predictor (List (I), Result.Data.all, Height);
            when Cross_Colour =>
               Undo_Cross_Colour (List (I), Result.Data.all, Height);
            when Subtract_Green =>
               Undo_Subtract_Green (Result.Data.all);
            when Colour_Indexing =>
               declare
                  Expanded : constant Word_Array_Access := Undo_Colour_Indexing (List (I), Result.Data.all, Height);
               begin
                  Free (Result.Data);
                  Result.Data := Expanded;
               end;
         end case;
      end loop;
      Release;
      declare
         Done : constant Word_Array_Access := Result.Data;
      begin
         Result.Data := null;
         return Done;
      end;
   exception
      when others =>
         Release;
         raise;
   end Decode_Image;

   ---------------------------------------------------------------------------
   --  Entry points
   ---------------------------------------------------------------------------

   Signature : constant := 16#2F#;

   procedure Read_Header (Data : Byte_Array; Width, Height : out Natural; Valid : out Boolean) is
      use type Ada.Streams.Stream_Element;
      use type Ada.Streams.Stream_Element_Offset;
      F : constant Ada.Streams.Stream_Element_Offset := Data'First;
   begin
      Width := 0;
      Height := 0;
      Valid := False;
      if Data'Length < 5 or else Data (F) /= Signature then
         return;
      end if;
      declare
         Bits : constant U32 :=
           U32 (Data (F + 1)) or Shift_Left (U32 (Data (F + 2)), 8) or Shift_Left (U32 (Data (F + 3)), 16)
           or Shift_Left (U32 (Data (F + 4)), 24);
      begin
         --  The version, the top three bits, must be 0.
         if Shift_Right (Bits, 29) /= 0 then
            return;
         end if;
         Width := Natural (Bits and 16#3FFF#) + 1;
         Height := Natural (Shift_Right (Bits, 14) and 16#3FFF#) + 1;
         Valid := True;
      end;
   end Read_Header;

   --  Decode Data as an image stream of Width x Height, after Skip header
   --  bytes.
   function Run (Data : Byte_Array; Skip_Bytes : Natural; Width, Height : Positive) return Word_Array_Access is
      D : Decoder;
   begin
      D.R.Buf := Copy (Data);
      D.R.Pos := Skip_Bytes;
      D.Scratch.Data := new Word_Array (0 .. Scratch_Size - 1);
      declare
         Result : constant Word_Array_Access := Decode_Image (D, Width, Height);
      begin
         Free (D.R.Buf);
         return Result;
      end;
   exception
      when others =>
         Free (D.R.Buf);
         raise;
   end Run;

   function Decode (Data : Byte_Array; Width, Height : Positive) return Word_Array_Access is
   begin
      return Run (Data, 5, Width, Height);
   end Decode;

   function Decode_Stream (Data : Byte_Array; Width, Height : Positive) return Word_Array_Access is
   begin
      return Run (Data, 0, Width, Height);
   end Decode_Stream;

end Imagelib.Codecs.WebP.Lossless;
