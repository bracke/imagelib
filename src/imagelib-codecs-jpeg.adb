with Ada.Unchecked_Deallocation;

with Jpeglib.Decoding;
with Jpeglib.Errors;
with Jpeglib.Images;
with Jpeglib.Limits;
with Jpeglib.Metadata;
with Jpeglib.Results;
with Jpeglib.Streams;

with Imagelib.Buffers;
with Imagelib.Failures;

package body Imagelib.Codecs.JPEG is

   use type Ada.Streams.Stream_Element_Offset;
   use type Ada.Streams.Stream_Element;

   use type Jpeglib.Errors.Error_Code;

   type Copy_Access is access Jpeglib.Streams.Byte_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Jpeglib.Streams.Byte_Array, Copy_Access);
   procedure Free is new Ada.Unchecked_Deallocation
     (Jpeglib.Streams.Byte_Array, Jpeglib.Streams.Byte_Array_Access);

   --  Data as jpeglib's bytes, on the heap (a photo is too large for a
   --  stack), for its memory source to read.
   function Copy_Of (Data : Byte_Array) return Copy_Access is
      Result : constant Copy_Access := new Jpeglib.Streams.Byte_Array (1 .. Data'Length);
      I      : Positive := 1;
   begin
      for B of Data loop
         Result (I) := Jpeglib.Byte (B);
         I := I + 1;
      end loop;
      return Result;
   end Copy_Of;

   --  Head then Tail, the same way.
   function Copy_Of (Head, Tail : Byte_Array) return Copy_Access is
      Result : constant Copy_Access := new Jpeglib.Streams.Byte_Array (1 .. Head'Length + Tail'Length);
      I      : Positive := 1;
   begin
      for B of Head loop
         Result (I) := Jpeglib.Byte (B);
         I := I + 1;
      end loop;
      for B of Tail loop
         Result (I) := Jpeglib.Byte (B);
         I := I + 1;
      end loop;
      return Result;
   end Copy_Of;

   --  What jpeglib's failure is in imagelib's terms.
   function Status_Of (Step : Jpeglib.Results.Result) return Outcome is
      Code : constant Jpeglib.Errors.Error_Code := Step.First_Error.Code;
   begin
      if Code in Jpeglib.Errors.Pixel_Count_Exceeded | Jpeglib.Errors.Output_Limit_Exceeded then
         return Over_Limit;
      elsif Code = Jpeglib.Errors.Unsupported_Feature then
         return Unsupported;
      end if;
      return Malformed;
   end Status_Of;

   --  The limits jpeglib decodes under: the source's pixels as Bounds allow,
   --  its own buffers a generous multiple of the output.
   function Limits_For (Bounds : Limits) return Jpeglib.Limits.Limit_Set is
      Pixels : constant Long_Long_Integer := Long_Long_Integer (Bounds.Max_Source_Pixels);
   begin
      return
        (Jpeglib.Limits.Default_Limits with delta
           Max_Pixels           => Jpeglib.Pixel_Count (Pixels),
           Max_Output_Bytes     => Jpeglib.Byte_Count (4 * Pixels),
           Max_Allocation_Bytes => Jpeglib.Byte_Count (8 * 4 * Pixels + 1_048_576),
           Max_Coefficient_Bytes => Jpeglib.Byte_Count (8 * 4 * Pixels + 1_048_576));
   end Limits_For;

   --  The orientation a header's EXIF block gives, 1 without one; the
   --  orientations are listed in EXIF's order, from 1.
   --  Where the preview a camera stores in its EXIF block (the JPEG that
   --  IFD1's JPEGInterchangeFormat tags point at) lies in Data, if it has
   --  one wholly inside its APP1 segment.
   function Embedded_Preview
     (Data  : Byte_Array;
      First : out Ada.Streams.Stream_Element_Offset;
      Last  : out Ada.Streams.Stream_Element_Offset) return Boolean
   is
      subtype Offset is Ada.Streams.Stream_Element_Offset;
      P : Offset := Data'First;

      function U16 (At_Byte : Offset; Big : Boolean) return Natural is
        (if Big then Natural (Data (At_Byte)) * 256 + Natural (Data (At_Byte + 1))
         else Natural (Data (At_Byte + 1)) * 256 + Natural (Data (At_Byte)));

      function U32 (At_Byte : Offset; Big : Boolean) return Long_Long_Integer is
        (if Big then Long_Long_Integer (U16 (At_Byte, True)) * 65_536 + Long_Long_Integer (U16 (At_Byte + 2, True))
         else Long_Long_Integer (U16 (At_Byte + 2, False)) * 65_536 + Long_Long_Integer (U16 (At_Byte, False)));

      --  The preview in the EXIF block from Tiff to Segment_End.
      function From_Tiff (Tiff, Segment_End : Offset) return Boolean is
         Big     : Boolean;
         Ifd     : Long_Long_Integer;
         Entries : Natural;
         Start   : Long_Long_Integer := -1;
         Length  : Long_Long_Integer := -1;
         Item    : Offset;

         function Inside (From : Long_Long_Integer; Count : Long_Long_Integer) return Boolean is
           (From >= 0 and then Count >= 0
            and then From + Count <= Long_Long_Integer (Segment_End - Tiff) + 1);
      begin
         if not Inside (0, 8) then
            return False;
         elsif Data (Tiff) = Character'Pos ('M') and then Data (Tiff + 1) = Character'Pos ('M') then
            Big := True;
         elsif Data (Tiff) = Character'Pos ('I') and then Data (Tiff + 1) = Character'Pos ('I') then
            Big := False;
         else
            return False;
         end if;
         --  IFD0, then the IFD it links to: IFD1, the preview's.
         Ifd := U32 (Tiff + 4, Big);
         for Directory in 0 .. 1 loop
            if Ifd = 0 or else not Inside (Ifd, 2) then
               return False;
            end if;
            Entries := U16 (Tiff + Offset (Ifd), Big);
            if not Inside (Ifd + 2, Long_Long_Integer (Entries) * 12 + 4) then
               return False;
            end if;
            if Directory = 0 then
               Ifd := U32 (Tiff + Offset (Ifd) + 2 + Offset (Entries) * 12, Big);
            else
               for K in 0 .. Entries - 1 loop
                  Item := Tiff + Offset (Ifd) + 2 + Offset (K) * 12;
                  case U16 (Item, Big) is
                     when 16#0201# => Start := U32 (Item + 8, Big);
                     when 16#0202# => Length := U32 (Item + 8, Big);
                     when others => null;
                  end case;
               end loop;
            end if;
         end loop;
         if Length < 4 or else not Inside (Start, Length) then
            return False;
         end if;
         First := Tiff + Offset (Start);
         Last := First + Offset (Length) - 1;
         return Data (First) = 16#FF# and then Data (First + 1) = 16#D8#;
      end From_Tiff;

      Marker : Byte;
      Length : Natural;
   begin
      First := Data'First;
      Last := Data'First - 1;
      if Data'Length < 4 or else Data (P) /= 16#FF# or else Data (P + 1) /= 16#D8# then
         return False;
      end if;
      P := P + 2;
      --  The segments before the first scan.
      while P + 3 <= Data'Last and then Data (P) = 16#FF# loop
         Marker := Data (P + 1);
         exit when Marker = 16#DA# or else Marker = 16#D9#;
         Length := U16 (P + 2, True);
         exit when Length < 2 or else P + 1 + Offset (Length) > Data'Last;
         if Marker = 16#E1# and then Length >= 16
           and then Data (P + 4) = Character'Pos ('E') and then Data (P + 5) = Character'Pos ('x')
           and then Data (P + 6) = Character'Pos ('i') and then Data (P + 7) = Character'Pos ('f')
           and then Data (P + 8) = 0 and then Data (P + 9) = 0
         then
            return From_Tiff (P + 10, P + 1 + Offset (Length));
         end if;
         P := P + 2 + Offset (Length);
      end loop;
      return False;
   exception
      when Constraint_Error =>
         return False;
   end Embedded_Preview;

   function Turn_Of (Info : Jpeglib.Decoding.Image_Info) return Orientation is
      Code : constant Natural := Jpeglib.Metadata.Exif_Orientation'Pos (Info.Exif_Orientation);
   begin
      return (if Info.Has_Exif_Orientation and then Code in Orientation then Code else 1);
   end Turn_Of;

   function Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Turn   : out Orientation) return Boolean
   is
      Storage : Copy_Access := Copy_Of (Data);
      Input   : aliased Jpeglib.Streams.Memory_Source;
      Decoder : Jpeglib.Decoding.Decoder;
      Read    : Jpeglib.Results.Result;
   begin
      Width  := 0;
      Height := 0;
      Turn   := 1;
      Jpeglib.Streams.Open (Input, Jpeglib.Streams.Const_Byte_Array_Access (Storage));
      Jpeglib.Decoding.Initialize (Decoder, Input'Access);
      Read := Jpeglib.Decoding.Read_Header (Decoder);
      if Jpeglib.Results.Succeeded (Read) then
         declare
            Info : constant Jpeglib.Decoding.Image_Info := Jpeglib.Decoding.Header (Decoder);
         begin
            if Info.Height_Defined then
               Width  := Natural (Info.Width);
               Height := Natural (Info.Height);
               Turn   := Turn_Of (Info);
            end if;
         end;
      end if;
      Jpeglib.Decoding.Finalize (Decoder);
      Free (Storage);
      return Width > 0 and then Height > 0;
   exception
      --  A header jpeglib cannot read is no extent; nothing is held.
      when others =>
         Jpeglib.Decoding.Finalize (Decoder);
         Free (Storage);
         Width  := 0;
         Height := 0;
         Turn   := 1;
         return False;
   end Extent;

   procedure Decode
     (Data        : Byte_Array;
      Bounds      : Limits;
      Result      : out Image;
      Status      : out Outcome;
      Turn        : out Orientation;
      Source_Width  : out Natural;
      Source_Height : out Natural;
      Wanted_Side : Natural := 0)
   is
      Storage : Copy_Access := Copy_Of (Data);
      Pixels  : Jpeglib.Streams.Byte_Array_Access;
      Input   : aliased Jpeglib.Streams.Memory_Source;
      Decoder : Jpeglib.Decoding.Decoder;
      Step : Jpeglib.Results.Result;
      --  The part of its size the decoder is asked for, and that as a
      --  divisor: the smallest that leaves half as much again as is wanted,
      --  for the scaling that follows to work from.
      Scaling : Jpeglib.Decoding.IDCT_Scaling_Mode := Jpeglib.Decoding.Full_Size;
      Factor  : Positive := 1;
   begin
      Result := (others => <>);
      Turn   := 1;
      Source_Width := 0;
      Source_Height := 0;
      declare
         Full_W, Full_H : Natural;
         Stored_Turn    : Orientation;
         Longest        : Natural;
         First, Last    : Ada.Streams.Stream_Element_Offset;
         Small_W, Small_H : Natural;
         Small_Turn     : Orientation;
      begin
         if Wanted_Side in 1 .. Natural'Last / 12
           and then Extent (Data, Full_W, Full_H, Stored_Turn)
         then
            --  A camera's own preview, when it is as large as wanted and of
            --  the picture's shape (not letterboxed): nothing else to decode.
            if Embedded_Preview (Data, First, Last)
              and then Extent (Data (First .. Last), Small_W, Small_H, Small_Turn)
              and then Natural'Max (Small_W, Small_H) >= Wanted_Side
              and then Natural'Max (Small_W, Small_H) < Natural'Max (Full_W, Full_H)
              and then abs (Long_Long_Integer (Small_W) * Long_Long_Integer (Full_H)
                            - Long_Long_Integer (Small_H) * Long_Long_Integer (Full_W))
                       * 100 <= Long_Long_Integer (Full_W) * Long_Long_Integer (Full_H)
            then
               Decode (Data (First .. Last), Bounds, Result, Status, Small_Turn, Small_W, Small_H);
               if Status = Decoded then
                  Free (Storage);
                  Turn := Stored_Turn;
                  Source_Width := Full_W;
                  Source_Height := Full_H;
                  return;
               end if;
               Result := (others => <>);
            end if;
            Longest := Natural'Max (Full_W, Full_H);
            if Longest / 8 >= Wanted_Side + Wanted_Side / 2 then
               Scaling := Jpeglib.Decoding.Eighth_Size;
               Factor  := 8;
            elsif Longest / 4 >= Wanted_Side + Wanted_Side / 2 then
               Scaling := Jpeglib.Decoding.Quarter_Size;
               Factor  := 4;
            elsif Longest / 2 >= Wanted_Side + Wanted_Side / 2 then
               Scaling := Jpeglib.Decoding.Half_Size;
               Factor  := 2;
            end if;
         end if;
      end;
      Jpeglib.Streams.Open (Input, Jpeglib.Streams.Const_Byte_Array_Access (Storage));
      Jpeglib.Decoding.Initialize
        (Decoder, Input'Access,
         (Output_Format => Jpeglib.Images.RGBA_32, Alpha_Fill => 255, IDCT_Scaling => Scaling, others => <>),
         Limits_For (Bounds));
      Step := Jpeglib.Decoding.Read_Header (Decoder);
      if not Jpeglib.Results.Succeeded (Step) then
         Status := Status_Of (Step);
         Jpeglib.Decoding.Finalize (Decoder);
         Free (Storage);
         return;
      end if;

      declare
         Info : constant Jpeglib.Decoding.Image_Info := Jpeglib.Decoding.Header (Decoder);
      begin
         if not Info.Height_Defined then
            --  A height a later DNL marker gives: nothing could be sized now.
            Status := Unsupported;
            Jpeglib.Decoding.Finalize (Decoder);
            Free (Storage);
            return;
         elsif not Within (Natural (Info.Width), Natural (Info.Height), Bounds) then
            Status := Over_Limit;
            Jpeglib.Decoding.Finalize (Decoder);
            Free (Storage);
            return;
         end if;
         declare
            W      : constant Natural := (Natural (Info.Width) + Factor - 1) / Factor;
            H      : constant Natural := (Natural (Info.Height) + Factor - 1) / Factor;
            Bytes  : constant Natural := 4 * W * H;
            View   : Jpeglib.Images.Mutable_Image_View :=
              (Descriptor =>
                 (Width            => Jpeglib.Image_Width (W),
                  Height           => Jpeglib.Image_Height (H),
                  Format           => Jpeglib.Images.RGBA_32,
                  Stride           => Jpeglib.Row_Stride (4 * W),
                  Accessible_Bytes => Jpeglib.Byte_Count (Bytes)),
               Storage => null);
         begin
            Pixels := new Jpeglib.Streams.Byte_Array (1 .. Bytes);
            View.Storage := Pixels;
            Step := Jpeglib.Decoding.Decode_Image (Decoder, View);
            Jpeglib.Decoding.Finalize (Decoder);
            Free (Storage);
            if not Jpeglib.Results.Succeeded (Step) then
               Free (Pixels);
               Status := Status_Of (Step);
               return;
            end if;
            declare
               procedure Copy (Target : in out Byte_Array) is
               begin
                  for I in Target'Range loop
                     Target (I) := Byte (Pixels (Positive (I + 1)));
                  end loop;
               end Copy;

               --  How many source pixels a side go into one of the result's
               --  when the caller wants no more than Wanted_Side: a photo is
               --  many times a preview's size, and turning and scaling all of
               --  it cost more than decoding it did. Averaged, so nothing
               --  aliases, and to no less than twice the size wanted, so the
               --  caller's own scaling the rest of the way loses nothing.
               Step_Size : constant Positive :=
                 (if Wanted_Side = 0 or else Wanted_Side > Natural'Last / 2 then 1
                  else Positive'Max (1, Natural'Max (W, H) / (2 * Wanted_Side)));
               Small_W   : constant Positive := Positive'Max (1, W / Step_Size);
               Small_H   : constant Positive := Positive'Max (1, H / Step_Size);

               procedure Average (Target : in out Byte_Array) is
                  Rows, Columns, Count : Positive;
                  Base                 : Positive;
                  R, G, B, A           : Natural;
                  Next                 : Ada.Streams.Stream_Element_Offset := Target'First;
               begin
                  for Y in 0 .. Small_H - 1 loop
                     Rows := Positive'Max (1, Natural'Min (Step_Size, H - Y * Step_Size));
                     for X in 0 .. Small_W - 1 loop
                        Columns := Positive'Max (1, Natural'Min (Step_Size, W - X * Step_Size));
                        R := 0;
                        G := 0;
                        B := 0;
                        A := 0;
                        for Row in 0 .. Rows - 1 loop
                           Base := 4 * ((Y * Step_Size + Row) * W + X * Step_Size) + 1;
                           for Column in 0 .. Columns - 1 loop
                              R := R + Natural (Pixels (Base));
                              G := G + Natural (Pixels (Base + 1));
                              B := B + Natural (Pixels (Base + 2));
                              A := A + Natural (Pixels (Base + 3));
                              Base := Base + 4;
                           end loop;
                        end loop;
                        Count := Rows * Columns;
                        Target (Next) := Byte ((R + Count / 2) / Count);
                        Target (Next + 1) := Byte ((G + Count / 2) / Count);
                        Target (Next + 2) := Byte ((B + Count / 2) / Count);
                        Target (Next + 3) := Byte ((A + Count / 2) / Count);
                        Next := Next + 4;
                     end loop;
                  end loop;
               end Average;
            begin
               if Step_Size >= 2 then
                  Imagelib.Buffers.Fill (Result, Small_W, Small_H, Average'Access);
               else
                  Imagelib.Buffers.Fill (Result, W, H, Copy'Access);
               end if;
            end;
            Free (Pixels);
            Turn   := Turn_Of (Info);
            Source_Width := Natural (Info.Width);
            Source_Height := Natural (Info.Height);
            Status := Decoded;
         end;
      end;
   exception
      --  jpeglib reports through its results; anything raised is a file it
      --  could not survive, which is a malformed one.
      when Error : others =>
         Jpeglib.Decoding.Finalize (Decoder);
         Free (Storage);
         Free (Pixels);
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
         Turn   := 1;
         Source_Width := 0;
         Source_Height := 0;
   end Decode;

   procedure Decode_Embedded
     (Tables     : Byte_Array;
      Stream     : Byte_Array;
      Colour     : Stored_Colour;
      Bounds     : Limits;
      Width      : Positive;
      Least_Rows : Positive;
      Most_Rows  : Positive;
      Output     : in out Byte_Array;
      Status     : out Outcome)
   is

      subtype Offset is Ada.Streams.Stream_Element_Offset;

      Channels : constant Positive := (if Colour = Grey then 1 else 3);

      --  Tables without a closing EOI, Stream without an opening SOI.
      Head_Last  : constant Offset :=
        (if Tables'Length >= 4 and then Tables (Tables'Last - 1) = 16#FF# and then Tables (Tables'Last) = 16#D9#
         then Tables'Last - 2 else Tables'Last);
      Body_First : constant Offset :=
        (if Tables'Length > 0 and then Stream'Length >= 2 and then Stream (Stream'First) = 16#FF#
           and then Stream (Stream'First + 1) = 16#D8#
         then Stream'First + 2 else Stream'First);

      Storage : Copy_Access :=
        Copy_Of (Tables (Tables'First .. Head_Last), Stream (Body_First .. Stream'Last));
      Pixels  : Jpeglib.Streams.Byte_Array_Access;
      Input   : aliased Jpeglib.Streams.Memory_Source;
      Decoder : Jpeglib.Decoding.Decoder;
      Step    : Jpeglib.Results.Result;
      Format  : constant Jpeglib.Images.Pixel_Format :=
        (if Colour = Grey then Jpeglib.Images.Gray_8 else Jpeglib.Images.RGB_24);
      Model   : constant Jpeglib.Encoded_Color_Model :=
        (case Colour is
            when Grey  => Jpeglib.Grayscale,
            when YCbCr => Jpeglib.YCbCr,
            when RGB   => Jpeglib.RGB);

      procedure Release is
      begin
         Jpeglib.Decoding.Finalize (Decoder);
         Free (Storage);
         Free (Pixels);
      end Release;
   begin
      Jpeglib.Streams.Open (Input, Jpeglib.Streams.Const_Byte_Array_Access (Storage));
      Jpeglib.Decoding.Initialize
        (Decoder, Input'Access, (Output_Format => Format, Color_Model => Model, others => <>), Limits_For (Bounds));
      Step := Jpeglib.Decoding.Read_Header (Decoder);
      if not Jpeglib.Results.Succeeded (Step) then
         Status := Status_Of (Step);
         Release;
         return;
      end if;

      declare
         Info : constant Jpeglib.Decoding.Image_Info := Jpeglib.Decoding.Header (Decoder);
      begin
         --  The stream must be the strip or tile the container says it is.
         if not Info.Height_Defined
           or else Natural (Info.Components) /= Channels
           or else Natural (Info.Width) /= Width
           or else Natural (Info.Height) not in Least_Rows .. Most_Rows
           or else Output'Length < Offset (Channels * Width * Most_Rows)
         then
            Status := Malformed;
            Release;
            return;
         end if;
         declare
            Bytes : constant Natural := Channels * Width * Natural (Info.Height);
            View  : Jpeglib.Images.Mutable_Image_View :=
              (Descriptor =>
                 (Width            => Info.Width,
                  Height           => Info.Height,
                  Format           => Format,
                  Stride           => Jpeglib.Row_Stride (Channels * Width),
                  Accessible_Bytes => Jpeglib.Byte_Count (Bytes)),
               Storage => null);
         begin
            Pixels := new Jpeglib.Streams.Byte_Array (1 .. Bytes);
            View.Storage := Pixels;
            Step := Jpeglib.Decoding.Decode_Image (Decoder, View);
            if not Jpeglib.Results.Succeeded (Step) then
               Status := Status_Of (Step);
               Release;
               return;
            end if;
            for I in 0 .. Bytes - 1 loop
               Output (Output'First + Offset (I)) := Byte (Pixels (I + 1));
            end loop;
         end;
      end;
      Release;
      Status := Decoded;
   exception
      --  As Decode: anything raised is a stream jpeglib could not survive.
      when Error : others =>
         Release;
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode_Embedded;

end Imagelib.Codecs.JPEG;
