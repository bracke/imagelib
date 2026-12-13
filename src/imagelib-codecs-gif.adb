with Ada.Unchecked_Deallocation;

with Giflib.Decoding;
with Giflib.Errors;
with Giflib.Limits;
with Giflib.Results;
with Giflib.Streams;

with Imagelib.Buffers;
with Imagelib.Failures;

package body Imagelib.Codecs.GIF is

   use type Giflib.Decoding.Event_Kind;
   use type Ada.Streams.Stream_Element_Offset;

   type Copy_Access is access Giflib.Streams.Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Giflib.Streams.Byte_Array, Copy_Access);

   --  Data as giflib's bytes, on the heap.
   function Copy_Of (Data : Byte_Array) return Copy_Access is
      Result : constant Copy_Access := new Giflib.Streams.Byte_Array (1 .. Data'Length);
      I      : Positive := 1;
   begin
      for B of Data loop
         Result (I) := Giflib.Byte (B);
         I := I + 1;
      end loop;
      return Result;
   end Copy_Of;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      --  The logical screen's size: bytes 6 .. 9 of the header, little-endian.
      function At_Offset (Offset : Natural) return Natural is
        (Natural (Data (Data'First + Ada.Streams.Stream_Element_Offset (Offset))));
   begin
      Width  := 0;
      Height := 0;
      if Data'Length < 10 then
         return False;
      end if;
      Width  := At_Offset (6) + 256 * At_Offset (7);
      Height := At_Offset (8) + 256 * At_Offset (9);
      return Width > 0 and then Height > 0;
   end Extent;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      use type Giflib.Errors.Error_Code;
      Storage : Copy_Access := Copy_Of (Data);
   begin
      Result := (others => <>);
      declare
         W, H : Natural;
      begin
         if not Imagelib.Codecs.GIF.Extent (Data, W, H) then
            Status := Malformed;
            Free (Storage);
            return;
         elsif not Within (W, H, Bounds) then
            Status := Over_Limit;
            Free (Storage);
            return;
         end if;
      end;

      declare
         Input   : aliased Giflib.Streams.Memory_Source (Storage);
         Decoder : Giflib.Decoding.Decoder (Input'Access);
         Header  : Giflib.Decoding.Header_Info;
         Event   : Giflib.Decoding.Decode_Event;
         Info    : Giflib.Decoding.Frame_Info;
         Step    : Giflib.Results.Result;

         --  What giflib's failure is in imagelib's terms.
         function Status_Of (Failed : Giflib.Results.Result) return Outcome is
           (if Failed.First_Error.Code = Giflib.Errors.Limit_Exceeded then Over_Limit else Malformed);
      begin
         Giflib.Streams.Open (Input);
         Step := Giflib.Decoding.Initialize
           (Decoder,
            (Mode => Giflib.Decoding.Expanded_Frame, others => <>),
            (Giflib.Limits.Default_Limits with delta
               Max_Logical_Width  => Giflib.Image_Width (Bounds.Max_Source_Side),
               Max_Logical_Height => Giflib.Image_Height (Bounds.Max_Source_Side),
               Max_Canvas_Pixels  => Giflib.Pixel_Count (Bounds.Max_Source_Pixels),
               Max_Frame_Pixels   => Giflib.Pixel_Count (Bounds.Max_Source_Pixels),
               Max_Canvas_Bytes   => Giflib.Byte_Count (4 * Long_Long_Integer (Bounds.Max_Source_Pixels)),
               Max_Compressed_Bytes => Giflib.Byte_Count (Data'Length + 1)));
         if Giflib.Results.Succeeded (Step) then
            Step := Giflib.Decoding.Read_Header (Decoder, Header);
         end if;
         --  To the first image, past the extensions before it.
         while Giflib.Results.Succeeded (Step) loop
            Step := Giflib.Decoding.Next_Event (Decoder, Event);
            exit when not Giflib.Results.Succeeded (Step) or else Event.Kind /= Giflib.Decoding.Extension_Event;
         end loop;
         if not Giflib.Results.Succeeded (Step) then
            Status := Status_Of (Step);
            Free (Storage);
            return;
         elsif Event.Kind /= Giflib.Decoding.Image_Event then
            --  A GIF with no image in it.
            Status := Malformed;
            Free (Storage);
            return;
         end if;

         --  The first frame on a transparent logical screen, where it lies:
         --  what a browser shows (giflib's own canvas starts as the
         --  background colour, which viewers do not paint).
         declare
            W       : constant Natural := Natural (Header.Width);
            H       : constant Natural := Natural (Header.Height);
            Frame_W : constant Natural := Natural (Event.Width);
            Frame_H : constant Natural := Natural (Event.Height);
            Left    : constant Natural := Natural (Event.Left);
            Top     : constant Natural := Natural (Event.Top);
            Frame   : Copy_Access := new Giflib.Streams.Byte_Array (1 .. 4 * Frame_W * Frame_H);
         begin
            Step := Giflib.Decoding.Decode_Expanded_Frame (Decoder, Frame.all, Info);
            if not Giflib.Results.Succeeded (Step) then
               Status := Status_Of (Step);
            else
               declare
                  --  The frame's pixels that lie on the screen, row by row.
                  procedure Place (Pixels : in out Byte_Array) is
                     Source  : Giflib.Streams.Byte_Array renames Frame.all;
                     Columns : constant Integer := Integer'Min (Frame_W, W - Left);
                     Rows    : constant Integer := Integer'Min (Frame_H, H - Top);
                  begin
                     for Y in 0 .. Rows - 1 loop
                        declare
                           From : constant Positive := 4 * Y * Frame_W + 1;
                           To   : constant Ada.Streams.Stream_Element_Offset :=
                             Ada.Streams.Stream_Element_Offset (4 * ((Top + Y) * W + Left));
                        begin
                           for I in 0 .. 4 * Columns - 1 loop
                              Pixels (To + Ada.Streams.Stream_Element_Offset (I)) := Byte (Source (From + I));
                           end loop;
                        end;
                     end loop;
                  end Place;
               begin
                  Imagelib.Buffers.Fill (Result, W, H, Place'Access);
               end;
               Status := Decoded;
            end if;
            Free (Frame);
         end;
      end;
      Free (Storage);
   exception
      --  giflib reports through its results; anything raised is a file it
      --  could not survive, which is a malformed one.
      when Error : others =>
         Free (Storage);
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

end Imagelib.Codecs.GIF;
