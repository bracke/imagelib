with Ada.Streams;
with Ada.Unchecked_Deallocation;
with Interfaces;
with Zlib;

package body Imagelib.Encoding is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  A byte buffer that grows as it is written.
   package Buffers renames Byte_Vectors;

   procedure Put (Into : in out Buffers.Vector; Data : Byte_Array) is
   begin
      for B of Data loop
         Into.Append (B);
      end loop;
   end Put;

   procedure Put_32_BE (Into : in out Buffers.Vector; Value : Interfaces.Unsigned_32) is
   begin
      for Shift in reverse 0 .. 3 loop
         Into.Append (Byte (Interfaces.Shift_Right (Value, 8 * Shift) and 16#FF#));
      end loop;
   end Put_32_BE;

   procedure Put_16_LE (Into : in out Buffers.Vector; Value : Natural) is
   begin
      Into.Append (Byte (Value mod 256));
      Into.Append (Byte (Value / 256 mod 256));
   end Put_16_LE;

   procedure Put_32_LE (Into : in out Buffers.Vector; Value : Natural) is
      V : Natural := Value;
   begin
      for I in 1 .. 4 loop
         Into.Append (Byte (V mod 256));
         V := V / 256;
      end loop;
   end Put_32_LE;

   function To_Array (From : Buffers.Vector) return Byte_Array is
      Result : Byte_Array (1 .. Offset (From.Length));
      I      : Offset := 1;
   begin
      for B of From loop
         Result (I) := B;
         I := I + 1;
      end loop;
      return Result;
   end To_Array;

   ---------
   -- PNG --
   ---------

   --  CRC-32 (ISO 3309, the polynomial PNG uses), table driven.
   type CRC_Table is array (Byte) of Interfaces.Unsigned_32;

   function Make_Table return CRC_Table is
      Result : CRC_Table;
      C      : Interfaces.Unsigned_32;
   begin
      for N in Byte loop
         C := Interfaces.Unsigned_32 (N);
         for K in 1 .. 8 loop
            if (C and 1) /= 0 then
               C := 16#EDB8_8320# xor Interfaces.Shift_Right (C, 1);
            else
               C := Interfaces.Shift_Right (C, 1);
            end if;
         end loop;
         Result (N) := C;
      end loop;
      return Result;
   end Make_Table;

   Table : constant CRC_Table := Make_Table;

   function CRC (Data : Buffers.Vector; From : Natural) return Interfaces.Unsigned_32 is
      C : Interfaces.Unsigned_32 := 16#FFFF_FFFF#;
   begin
      for I in From .. Data.Last_Index loop
         C := Table (Byte (C and 16#FF#) xor Data (I)) xor Interfaces.Shift_Right (C, 8);
      end loop;
      return C xor 16#FFFF_FFFF#;
   end CRC;

   --  A chunk: length, type, data, and the CRC of type and data.
   procedure Put_Chunk (Into : in out Buffers.Vector; Kind : String; Data : Byte_Array) is
      Start : Natural;
   begin
      Put_32_BE (Into, Interfaces.Unsigned_32 (Data'Length));
      Start := Natural (Into.Length);
      for C of Kind loop
         Into.Append (Byte (Character'Pos (C)));
      end loop;
      Put (Into, Data);
      Put_32_BE (Into, CRC (Into, Start));
   end Put_Chunk;

   type Zlib_Bytes_Access is access Zlib.Byte_Array;
   procedure Free is new Ada.Unchecked_Deallocation (Zlib.Byte_Array, Zlib_Bytes_Access);

   --  The IDAT chunk of compressed rows, written straight from zlib's bytes.
   procedure Put_Data_Chunk (Into : in out Buffers.Vector; Data : Zlib.Byte_Array) is
      Start : Natural;
   begin
      Put_32_BE (Into, Interfaces.Unsigned_32 (Data'Length));
      Start := Natural (Into.Length);
      Put (Into, [Character'Pos ('I'), Character'Pos ('D'), Character'Pos ('A'), Character'Pos ('T')]);
      for B of Data loop
         Into.Append (Byte (B));
      end loop;
      Put_32_BE (Into, CRC (Into, Start));
   end Put_Data_Chunk;

   function To_PNG (Source : Image) return Byte_Array is
      Row   : constant Natural := 4 * Source.Width;
      --  On the heap: a 1024 x 1024 icon's rows are 4 MiB, past a task's stack.
      Raw   : Zlib_Bytes_Access := new Zlib.Byte_Array (0 .. (Row + 1) * Source.Height - 1);
      Out_B : Buffers.Vector;
      Head  : Buffers.Vector;
      State : Zlib.Status_Code;
      use type Zlib.Status_Code;
   begin
      --  Each row: filter type 0 (None), then the row's RGBA bytes.
      for Y in 0 .. Source.Height - 1 loop
         Raw ((Row + 1) * Y) := 0;
         for X in 0 .. Row - 1 loop
            Raw ((Row + 1) * Y + 1 + X) := Zlib.Byte (Source.Pixels.Element (Row * Y + X));
         end loop;
      end loop;
      declare
         Packed : constant Zlib.Byte_Array := Zlib.Deflate (Raw.all, Zlib.Default_Level, State);
      begin
         if State /= Zlib.Ok then
            raise Program_Error with "zlib could not compress the image: " & State'Image;
         end if;
         Put (Out_B, [16#89#, 16#50#, 16#4E#, 16#47#, 16#0D#, 16#0A#, 16#1A#, 16#0A#]);
         Put_32_BE (Head, Interfaces.Unsigned_32 (Source.Width));
         Put_32_BE (Head, Interfaces.Unsigned_32 (Source.Height));
         --  8 bits a sample, colour type 6 (RGBA), deflate, adaptive
         --  filtering, no interlace.
         Put (Head, [8, 6, 0, 0, 0]);
         Put_Chunk (Out_B, "IHDR", To_Array (Head));
         Put_Data_Chunk (Out_B, Packed);
         Put_Chunk (Out_B, "IEND", [1 .. 0 => 0]);
      end;
      Free (Raw);
      return To_Array (Out_B);
   exception
      when others =>
         Free (Raw);
         raise;
   end To_PNG;

   ---------
   -- ICO --
   ---------

   function To_ICO (Sizes : Image_List) return Byte_Array is
      type PNG_Access is access Byte_Array;
      procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, PNG_Access);
      Encoded : array (Sizes'Range) of PNG_Access;
      Out_B   : Buffers.Vector;
      At_Byte : Natural := 6 + 16 * Sizes'Length;
   begin
      for I in Sizes'Range loop
         Encoded (I) := new Byte_Array'(To_PNG (Sizes (I)));
      end loop;
      --  ICONDIR: reserved, type 1 (icon), count.
      Put_16_LE (Out_B, 0);
      Put_16_LE (Out_B, 1);
      Put_16_LE (Out_B, Sizes'Length);
      for I in Sizes'Range loop
         --  ICONDIRENTRY: width and height (0 is 256), no palette, reserved,
         --  1 plane, 32 bits a pixel, the data's size and where it starts.
         Out_B.Append (Byte (Sizes (I).Width mod 256));
         Out_B.Append (Byte (Sizes (I).Height mod 256));
         Out_B.Append (0);
         Out_B.Append (0);
         Put_16_LE (Out_B, 1);
         Put_16_LE (Out_B, 32);
         Put_32_LE (Out_B, Encoded (I)'Length);
         Put_32_LE (Out_B, At_Byte);
         At_Byte := At_Byte + Encoded (I)'Length;
      end loop;
      for I in Sizes'Range loop
         Put (Out_B, Encoded (I).all);
         Free (Encoded (I));
      end loop;
      return To_Array (Out_B);
   end To_ICO;

   ----------
   -- ICNS --
   ----------

   function To_ICNS (Sizes : Image_List) return Byte_Array is
      Body_B : Buffers.Vector;
      Out_B  : Buffers.Vector;

      procedure Put_Entry (Kind : String; PNG : Byte_Array) is
      begin
         for C of Kind loop
            Body_B.Append (Byte (Character'Pos (C)));
         end loop;
         Put_32_BE (Body_B, Interfaces.Unsigned_32 (8 + PNG'Length));
         Put (Body_B, PNG);
      end Put_Entry;
   begin
      for S of Sizes loop
         declare
            PNG : constant Byte_Array := To_PNG (S);
         begin
            --  The 1x type of this side, then the 2x type of half of it.
            case S.Width is
               when 16   => Put_Entry ("icp4", PNG);
               when 32   => Put_Entry ("icp5", PNG); Put_Entry ("ic11", PNG);
               when 64   => Put_Entry ("icp6", PNG); Put_Entry ("ic12", PNG);
               when 128  => Put_Entry ("ic07", PNG);
               when 256  => Put_Entry ("ic08", PNG); Put_Entry ("ic13", PNG);
               when 512  => Put_Entry ("ic09", PNG); Put_Entry ("ic14", PNG);
               when 1024 => Put_Entry ("ic10", PNG);
               when others => null;
            end case;
         end;
      end loop;
      Put (Out_B, [Character'Pos ('i'), Character'Pos ('c'), Character'Pos ('n'), Character'Pos ('s')]);
      Put_32_BE (Out_B, Interfaces.Unsigned_32 (8 + Natural (Body_B.Length)));
      Out_B.Append_Vector (Body_B);
      return To_Array (Out_B);
   end To_ICNS;

   -----------
   -- Icons --
   -----------

   type Side_List is array (Positive range <>) of Positive;

   --  The SVG drawn to fit Side x Side, centred on a transparent square.
   function Drawn (SVG : Byte_Array; Side : Positive) return Image is
      Fitted : Image;
      Status : Outcome;
   begin
      Decode (SVG, Fitted, Status, Max_Side => Side, Upscale => True);
      if Status /= Decoded or else Fitted.Width = 0 then
         raise Icon_Error with "the SVG could not be drawn at" & Side'Image & ": " & Status'Image;
      end if;
      if Fitted.Width = Side and then Fitted.Height = Side then
         return Fitted;
      end if;
      declare
         Square : Image := Blank (Side, Side);
         Left   : constant Natural := (Side - Fitted.Width) / 2;
         Top    : constant Natural := (Side - Fitted.Height) / 2;
      begin
         for Y in 0 .. Fitted.Height - 1 loop
            for X in 0 .. 4 * Fitted.Width - 1 loop
               Square.Pixels.Replace_Element
                 (4 * ((Top + Y) * Side + Left) + X, Fitted.Pixels.Element (4 * Y * Fitted.Width + X));
            end loop;
         end loop;
         return Square;
      end;
   end Drawn;

   function Drawings (SVG : Byte_Array; Sides : Side_List) return Image_List is
     ([for I in Sides'Range => Drawn (SVG, Sides (I))]);

   function Windows_Icon (SVG : Byte_Array) return Byte_Array is
     (To_ICO (Drawings (SVG, [16, 20, 24, 32, 40, 48, 64, 96, 128, 256])));

   function Mac_Icon (SVG : Byte_Array) return Byte_Array is
     (To_ICNS (Drawings (SVG, [16, 32, 64, 128, 256, 512, 1024])));

end Imagelib.Encoding;
