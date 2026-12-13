with Imagelib.Codecs.BMP;
with Imagelib.Codecs.PNG;
with Imagelib.Failures;

package body Imagelib.Codecs.ICO is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   subtype Big is Long_Long_Integer;

   function At_Index (Data : Byte_Array; Index : Big) return Big is (Big (Data (Data'First + Offset (Index))));

   function U16 (Data : Byte_Array; Index : Big) return Big is
     (At_Index (Data, Index) + 256 * At_Index (Data, Index + 1));

   function U32 (Data : Byte_Array; Index : Big) return Big is
     (U16 (Data, Index) + 65_536 * U16 (Data, Index + 2));

   PNG_Signature : constant Byte_Array (0 .. 7) := [16#89#, 16#50#, 16#4E#, 16#47#, 16#0D#, 16#0A#, 16#1A#, 16#0A#];

   --  The entry chosen, and what its image declares.
   type Choice is record
      Found  : Boolean := False;
      First  : Big := 0;
      Last   : Big := -1;
      Width  : Natural := 0;
      Height : Natural := 0;
      Depth  : Natural := 0;
      Is_PNG : Boolean := False;
   end record;

   --  Whether the bytes at zero-based First open a PNG.
   function Opens_PNG (Data : Byte_Array; First : Big) return Boolean is
     (Big (Data'Length) - First >= 8
      and then (for all I in PNG_Signature'Range => Data (Data'First + Offset (First) + I) = PNG_Signature (I)));

   --  The largest entry, the deepest of those equally large, each measured
   --  by what its image's own header says (an entry's byte fields cannot
   --  give 256 or more, and a cursor's hold its hot spot instead of depth).
   --  An entry whose image header cannot be read is passed over; one lying
   --  outside the data makes the whole file malformed.
   procedure Choose (Data : Byte_Array; Result : out Choice; Status : out Outcome) is
      Length : constant Big := Big (Data'Length);
      Count  : Big;
   begin
      Result := (others => <>);
      Status := Malformed;
      if Length < 6 or else U16 (Data, 0) /= 0 or else U16 (Data, 2) not in 1 | 2 then
         return;
      end if;
      Count := U16 (Data, 4);
      if Count = 0 or else 6 + 16 * Count > Length then
         return;
      end if;
      for E in 0 .. Count - 1 loop
         declare
            Entry_At : constant Big := 6 + 16 * E;
            Size     : constant Big := U32 (Data, Entry_At + 8);
            First    : constant Big := U32 (Data, Entry_At + 12);
            Found    : Choice;
         begin
            if Size = 0 or else First < 6 + 16 * Count or else First + Size > Length then
               --  An entry outside the file: truncated, or not an icon.
               Result := (others => <>);
               return;
            else
               declare
                  Image_Data : Byte_Array renames
                    Data (Data'First + Offset (First) .. Data'First + Offset (First + Size) - 1);
                  W, H       : Natural;
                  Depth      : Natural;
               begin
                  if Opens_PNG (Data, First) then
                     if Size >= 33 and then Imagelib.Codecs.PNG.Extent (Image_Data, W, H) then
                        --  Its bits a pixel: IHDR's depth times channels.
                        Depth := Natural (At_Index (Data, First + 24))
                          * (case At_Index (Data, First + 25) is
                                when 2 => 3, when 4 => 2, when 6 => 4, when others => 1);
                        Found := (True, First, First + Size - 1, W, H, Depth, True);
                     end if;
                  elsif Imagelib.Codecs.BMP.Icon_Extent (Image_Data, W, H, Depth) then
                     Found := (True, First, First + Size - 1, W, H, Depth, False);
                  end if;
               end;
            end if;
            if Found.Found
              and then (not Result.Found
                        or else Big (Found.Width) * Big (Found.Height) > Big (Result.Width) * Big (Result.Height)
                        or else (Big (Found.Width) * Big (Found.Height) = Big (Result.Width) * Big (Result.Height)
                                 and then Found.Depth > Result.Depth))
            then
               Result := Found;
            end if;
         end;
      end loop;
      if Result.Found then
         Status := Decoded;
      end if;
   end Choose;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      Chosen : Choice;
      Status : Outcome;
   begin
      Choose (Data, Chosen, Status);
      Width := Chosen.Width;
      Height := Chosen.Height;
      return Status = Decoded;
   exception
      --  Every index above is checked; this is for what a check missed.
      when others =>
         Width := 0;
         Height := 0;
         return False;
   end Extent;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      Chosen : Choice;
   begin
      Result := (others => <>);
      Choose (Data, Chosen, Status);
      if Status /= Decoded then
         return;
      elsif not Within (Chosen.Width, Chosen.Height, Bounds) then
         Status := Over_Limit;
         return;
      end if;
      declare
         Image_Data : Byte_Array renames
           Data (Data'First + Offset (Chosen.First) .. Data'First + Offset (Chosen.Last));
      begin
         if Chosen.Is_PNG then
            Imagelib.Codecs.PNG.Decode (Image_Data, Bounds, Result, Status);
         else
            Imagelib.Codecs.BMP.Decode_Icon (Image_Data, Bounds, Result, Status);
         end if;
      end;
   exception
      --  As Extent's.
      when Error : others =>
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

end Imagelib.Codecs.ICO;
