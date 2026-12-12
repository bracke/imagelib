with Interfaces;

package body Imagelib.Codecs.TIFF.LZW is

   use type Ada.Streams.Stream_Element_Offset;
   use type Interfaces.Unsigned_32;
   use type Ada.Streams.Stream_Element;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   Clear_Code : constant := 256;
   End_Code   : constant := 257;
   First_Free : constant := 258;
   Table_Size : constant := 4096;
   Max_Width  : constant := 12;

   subtype Code_Index is Natural range 0 .. Table_Size - 1;

   procedure Decompress
     (Input  : Byte_Array;
      Output : out Byte_Array;
      Last   : out Ada.Streams.Stream_Element_Offset;
      Ok     : out Boolean)
   is
      --  Each code's string is its prefix's string and one more byte; its
      --  length and first byte are kept so it can be written back to front.
      Prefix : array (Code_Index) of Natural := [others => 0];
      Suffix : array (Code_Index) of Byte := [others => 0];
      First  : array (Code_Index) of Byte := [others => 0];
      Length : array (Code_Index) of Natural := [others => 0];

      --  The old order is LSB first, and widens when the table reaches a
      --  power of two rather than one entry before it.
      Old_Style : constant Boolean :=
        Input'Length >= 2 and then Input (Input'First) = 0
        and then (Input (Input'First + 1) and 1) = 1;
      Early     : constant Natural := (if Old_Style then 0 else 1);

      Position  : Offset := Input'First;
      Bits      : Interfaces.Unsigned_32 := 0;
      Held      : Natural := 0;
      Width     : Natural := 9;
      Next      : Natural := First_Free;
      Previous  : Integer := -1;
      Code      : Natural;

      --  The next code, False when the input has run out.
      function Read_Code return Boolean is
      begin
         while Held < Width loop
            if Position > Input'Last then
               return False;
            end if;
            if Old_Style then
               Bits := Bits or Interfaces.Shift_Left (Interfaces.Unsigned_32 (Input (Position)), Held);
            else
               Bits := Interfaces.Shift_Left (Bits and 16#FFFF#, 8) or Interfaces.Unsigned_32 (Input (Position));
            end if;
            Position := Position + 1;
            Held := Held + 8;
         end loop;
         if Old_Style then
            Code := Natural (Bits and (Interfaces.Shift_Left (1, Width) - 1));
            Bits := Interfaces.Shift_Right (Bits, Width);
         else
            Code := Natural (Interfaces.Shift_Right (Bits, Held - Width) and (Interfaces.Shift_Left (1, Width) - 1));
         end if;
         Held := Held - Width;
         return True;
      end Read_Code;

      --  Write code C's string, as much of it as Output still holds.
      procedure Emit (C : Natural) is
         Size : constant Natural := Length (C);
         K    : Natural := C;
      begin
         for I in reverse 0 .. Size - 1 loop
            if Last + 1 + Offset (I) <= Output'Last then
               Output (Last + 1 + Offset (I)) := Suffix (K);
            end if;
            K := Prefix (K);
         end loop;
         Last := Offset'Min (Output'Last, Last + Offset (Size));
      end Emit;

      --  Add Previous's string plus Tail as the next code, widening the
      --  codes when the table reaches the point the variant switches at.
      procedure Add (Tail : Byte) is
      begin
         if Next < Table_Size then
            Prefix (Next) := Previous;
            Suffix (Next) := Tail;
            First (Next)  := First (Previous);
            Length (Next) := Length (Previous) + 1;
            Next := Next + 1;
            if Width < Max_Width and then Next + Early >= 2 ** Width then
               Width := Width + 1;
            end if;
         end if;
      end Add;
   begin
      Last := Output'First - 1;
      Ok := False;
      for I in 0 .. 255 loop
         Suffix (I) := Byte (I);
         First (I)  := Byte (I);
         Length (I) := 1;
      end loop;
      while Last < Output'Last and then Read_Code loop
         if Code = Clear_Code then
            Width    := 9;
            Next     := First_Free;
            Previous := -1;
         elsif Code = End_Code then
            exit;
         elsif Previous < 0 then
            --  The first code after a Clear names a single byte.
            if Code > 255 then
               return;
            end if;
            Emit (Code);
            Previous := Code;
         elsif Code < Next then
            Emit (Code);
            Add (First (Code));
            Previous := Code;
         elsif Code = Next and then Next < Table_Size then
            --  The code being defined: the previous string and its own first byte.
            Add (First (Previous));
            Emit (Code);
            Previous := Code;
         else
            return;
         end if;
      end loop;
      Ok := True;
   end Decompress;

end Imagelib.Codecs.TIFF.LZW;
