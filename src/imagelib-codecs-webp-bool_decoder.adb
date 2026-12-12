package body Imagelib.Codecs.WebP.Bool_Decoder is

   use Interfaces;

   --  The position of the highest set bit of 1 .. 255.
   Log2 : constant array (1 .. 255) of Natural :=
     [1 => 0, 2 .. 3 => 1, 4 .. 7 => 2, 8 .. 15 => 3, 16 .. 31 => 4, 32 .. 63 => 5, 64 .. 127 => 6,
      128 .. 255 => 7];

   --  Take in the next byte. Past the end, one byte of zeros is fed and the
   --  end noted; after that the window stays where it is, as libwebp does.
   procedure Load (D : in out Decoder) is
   begin
      if D.Pos <= D.Last then
         D.Value := Shift_Left (D.Value, 8) or Unsigned_64 (D.Data (D.Pos));
         D.Pos := D.Pos + 1;
         D.Bits := D.Bits + 8;
      elsif not D.EOF then
         D.Value := Shift_Left (D.Value, 8);
         D.Bits := D.Bits + 8;
         D.EOF := True;
      else
         D.Bits := 0;
      end if;
   end Load;

   procedure Initialize (D : out Decoder; Data : Buffers.Byte_Buffer_Access; First, Last : Integer) is
   begin
      D := (Data => Data, Pos => First, Last => Last, others => <>);
      Load (D);
   end Initialize;

   function Get_Bit (D : in out Decoder; Probability : Natural) return Natural is
      Current : Natural := D.Range_M1;
   begin
      if D.Bits < 0 then
         Load (D);
      end if;
      declare
         Pos   : constant Natural := D.Bits;
         Split : constant Natural := (Current * Probability) / 256;
         Value : constant Unsigned_64 := Shift_Right (D.Value, Pos);
         Bit   : Natural;
      begin
         if Value > Unsigned_64 (Split) then
            Current := Current - Split;
            D.Value := D.Value - Shift_Left (Unsigned_64 (Split + 1), Pos);
            Bit := 1;
         else
            Current := Split + 1;
            Bit := 0;
         end if;
         declare
            Shift : constant Natural := 7 - Log2 (Current);
         begin
            D.Range_M1 := Current * 2 ** Shift - 1;
            D.Bits := D.Bits - Shift;
         end;
         return Bit;
      end;
   end Get_Bit;

   function Get_Value (D : in out Decoder; Bits : Natural) return Natural is
      Result : Natural := 0;
   begin
      for I in reverse 0 .. Bits - 1 loop
         Result := Result + Get_Bit (D, 16#80#) * 2 ** I;
      end loop;
      return Result;
   end Get_Value;

   function Get_Signed_Value (D : in out Decoder; Bits : Natural) return Integer is
      Magnitude : constant Natural := Get_Value (D, Bits);
   begin
      return (if Get_Value (D, 1) = 1 then -Magnitude else Magnitude);
   end Get_Signed_Value;

   function Get_Signed (D : in out Decoder; V : Integer) return Integer is
   begin
      if D.Bits < 0 then
         Load (D);
      end if;
      declare
         Pos   : constant Natural := D.Bits;
         Split : constant Natural := D.Range_M1 / 2;
         Value : constant Unsigned_64 := Shift_Right (D.Value, Pos);
      begin
         D.Bits := D.Bits - 1;
         if Value > Unsigned_64 (Split) then
            D.Range_M1 := (D.Range_M1 - 1) mod 256;
            D.Range_M1 := D.Range_M1 + (if D.Range_M1 mod 2 = 0 then 1 else 0);
            D.Value := D.Value - Shift_Left (Unsigned_64 (Split + 1), Pos);
            return -V;
         else
            D.Range_M1 := D.Range_M1 + (if D.Range_M1 mod 2 = 0 then 1 else 0);
            return V;
         end if;
      end;
   end Get_Signed;

end Imagelib.Codecs.WebP.Bool_Decoder;
