with Ada.Characters.Handling;
with Ada.Unchecked_Deallocation;
with Imagelib.Failures;

package body Imagelib.Codecs.SVG.Images is

   use type Ada.Streams.Stream_Element_Offset;

   type Bytes_Access is access Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Byte_Array, Bytes_Access);

   function Sextet (C : Character) return Integer is
     (case C is
         when 'A' .. 'Z' => Character'Pos (C) - Character'Pos ('A'),
         when 'a' .. 'z' => Character'Pos (C) - Character'Pos ('a') + 26,
         when '0' .. '9' => Character'Pos (C) - Character'Pos ('0') + 52,
         when '+' | '-' => 62,
         when '/' | '_' => 63,
         when others => -1);

   procedure Load (Href : String; Bounds : Limits; Result : out Image; Ok : out Boolean) is
      Comma : Natural := 0;
   begin
      Result := (others => <>);
      Ok := False;
      if Href'Length < 6 or else Ada.Characters.Handling.To_Lower (Href (Href'First .. Href'First + 4)) /= "data:"
      then
         return;
      end if;
      for I in Href'Range loop
         if Href (I) = ',' then
            Comma := I;
            exit;
         end if;
      end loop;
      if Comma = 0 then
         return;
      end if;
      declare
         Header : constant String := Ada.Characters.Handling.To_Lower (Href (Href'First .. Comma - 1));
      begin
         if Header'Length < 7 or else Header (Header'Last - 6 .. Header'Last) /= ";base64" then
            return;
         end if;
      end;
      declare
         Data  : Bytes_Access := new Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (Href'Length));
         Last  : Ada.Streams.Stream_Element_Offset := 0;
         Bits  : Natural := 0;
         Count : Natural := 0;
         Status : Outcome;
      begin
         for C of Href (Comma + 1 .. Href'Last) loop
            exit when C = '=';
            declare
               V : constant Integer := Sextet (C);
            begin
               if V >= 0 then
                  Bits := (Bits * 64 + V) mod 2 ** 24;
                  Count := Count + 6;
                  if Count >= 8 then
                     Count := Count - 8;
                     Last := Last + 1;
                     Data (Last) := Byte ((Bits / 2 ** Count) mod 256);
                  end if;
               end if;
            end;
         end loop;
         if Detect (Data (1 .. Last)) in Unknown | Imagelib.SVG then
            Free (Data);
            return;
         end if;
         Decode (Data (1 .. Last), Result, Status, Bounds => Bounds);
         Free (Data);
         Ok := Status = Decoded and then Result.Width > 0 and then Result.Height > 0;
      exception
         when Error : others =>
            Free (Data);
            Result := (others => <>);
            Imagelib.Failures.Reraise_Out_Of_Memory (Error);
            Ok := False;
      end;
   end Load;

end Imagelib.Codecs.SVG.Images;
