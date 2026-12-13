with Imagelib.Buffers;
with Imagelib.Codecs.WebP.Alpha;
with Imagelib.Codecs.WebP.Buffers;
with Imagelib.Codecs.WebP.Lossless;
with Imagelib.Codecs.WebP.Lossy;
with Imagelib.Failures;

package body Imagelib.Codecs.WebP is

   use Buffers;
   use type Ada.Streams.Stream_Element_Offset;
   use type Word;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  The VP8X flag of an animation.
   Animation_Flag : constant := 16#02#;

   --  A chunk found in the RIFF container: its FourCC and its payload's
   --  bounds within the data (Last < First when empty).
   type Chunk is record
      Tag   : String (1 .. 4) := "    ";
      First : Offset := 0;
      Last  : Offset := -1;
   end record;

   function Tag_At (Data : Byte_Array; At_Index : Offset) return String is
     [for I in 1 .. 4 => Character'Val (Data (At_Index + Offset (I - 1)))];

   function Little_Endian (Data : Byte_Array; At_Index : Offset; Bytes : Positive) return Natural is
      Result : Long_Long_Integer := 0;
   begin
      for I in reverse 0 .. Bytes - 1 loop
         Result := Result * 256 + Long_Long_Integer (Data (At_Index + Offset (I)));
      end loop;
      return Natural (Long_Long_Integer'Min (Result, Long_Long_Integer (Natural'Last)));
   end Little_Endian;

   --  The chunk whose header is at Position, within a container ending at
   --  Last; Next is where the chunk after it starts (payloads are padded to
   --  an even length). Valid is False when the chunk does not fit.
   procedure Read_Chunk
     (Data : Byte_Array; Position, Last : Offset; Found : out Chunk; Next : out Offset; Valid : out Boolean)
   is
      Size : Natural;
   begin
      Found := (others => <>);
      Next := Last + 1;
      Valid := False;
      if Position + 7 > Last then
         return;
      end if;
      Size := Little_Endian (Data, Position + 4, 4);
      if Offset (Size) > Last - (Position + 7) then
         return;
      end if;
      Found := (Tag => Tag_At (Data, Position), First => Position + 8, Last => Position + 7 + Offset (Size));
      Next := Found.Last + 1 + Offset (Size mod 2);
      Valid := True;
   end Read_Chunk;

   --  The RIFF container's bounds: the first chunk's position and the last
   --  byte the RIFF size covers. Valid is False when it is no WebP or is
   --  truncated.
   procedure Open (Data : Byte_Array; First_Chunk, Last : out Offset; Valid : out Boolean) is
      Size : Natural;
   begin
      First_Chunk := Data'First + 12;
      Last := Data'First - 1;
      Valid := False;
      if Data'Length < 20 or else Tag_At (Data, Data'First) /= "RIFF"
        or else Tag_At (Data, Data'First + 8) /= "WEBP"
      then
         return;
      end if;
      Size := Little_Endian (Data, Data'First + 4, 4);
      --  The size counts from "WEBP"; a container cut short is truncated,
      --  one followed by other bytes ends where it says.
      if Size < 12 or else Offset (Size) > Data'Length - 8 then
         return;
      end if;
      Last := Data'First + 7 + Offset (Size);
      Valid := True;
   end Open;

   --  The size an image chunk (VP8 or VP8L) declares.
   procedure Image_Size (Data : Byte_Array; Image : Chunk; Width, Height : out Natural; Valid : out Boolean) is
   begin
      if Image.Tag = "VP8 " then
         Lossy.Read_Header (Data (Image.First .. Image.Last), Width, Height, Valid);
      elsif Image.Tag = "VP8L" then
         Lossless.Read_Header (Data (Image.First .. Image.Last), Width, Height, Valid);
      else
         Width := 0;
         Height := 0;
         Valid := False;
      end if;
   end Image_Size;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      First_Chunk, Last, Next : Offset;
      First                   : Chunk;
      Valid                   : Boolean;
   begin
      Width := 0;
      Height := 0;
      Open (Data, First_Chunk, Last, Valid);
      if Valid then
         Read_Chunk (Data, First_Chunk, Last, First, Next, Valid);
      end if;
      if not Valid then
         return False;
      elsif First.Tag = "VP8X" then
         if First.Last - First.First + 1 < 10 then
            return False;
         end if;
         Width := Little_Endian (Data, First.First + 4, 3) + 1;
         Height := Little_Endian (Data, First.First + 7, 3) + 1;
         return True;
      end if;
      Image_Size (Data, First, Width, Height, Valid);
      return Valid;
   exception
      when others =>
         Width := 0;
         Height := 0;
         return False;
   end Extent;

   --  Decode an image chunk, with its ALPH chunk if lossy and it has one
   --  (Alpha_Chunk.Tag = "ALPH"), into RGBA pixels Width x Height.
   procedure Decode_Frame
     (Data          : Byte_Array;
      Image         : Chunk;
      Alpha_Chunk   : Chunk;
      Width, Height : Positive;
      Pixels        : in out Byte_Buffer)
   is
   begin
      if Image.Tag = "VP8L" then
         declare
            Words : Word_Holder;
         begin
            Words.Data := Lossless.Decode (Data (Image.First .. Image.Last), Width, Height);
            for I in 0 .. Width * Height - 1 loop
               declare
                  W : constant Word := Words.Data (I);
               begin
                  Pixels (4 * I) := Byte ((W / 2 ** 16) mod 256);
                  Pixels (4 * I + 1) := Byte ((W / 2 ** 8) mod 256);
                  Pixels (4 * I + 2) := Byte (W mod 256);
                  Pixels (4 * I + 3) := Byte (W / 2 ** 24);
               end;
            end loop;
         end;
      else
         Lossy.Decode (Data (Image.First .. Image.Last), Width, Height, Pixels);
         if Alpha_Chunk.Tag = "ALPH" then
            Alpha.Decode (Data (Alpha_Chunk.First .. Alpha_Chunk.Last), Width, Height, Pixels);
         end if;
      end if;
   end Decode_Frame;

   --  Find the image chunk (and an ALPH before it) among the chunks from
   --  Position to Last; Image.Tag is blank when there is none.
   procedure Find_Image (Data : Byte_Array; Position, Last : Offset; Image, Alpha_Chunk : out Chunk) is
      At_Chunk : Offset := Position;
      Next     : Offset;
      Found    : Chunk;
      Valid    : Boolean;
   begin
      Image := (others => <>);
      Alpha_Chunk := (others => <>);
      while At_Chunk <= Last loop
         Read_Chunk (Data, At_Chunk, Last, Found, Next, Valid);
         if not Valid then
            raise Malformed_Data;
         end if;
         if Found.Tag = "ALPH" and then Alpha_Chunk.Tag /= "ALPH" then
            Alpha_Chunk := Found;
         elsif Found.Tag = "VP8 " or else Found.Tag = "VP8L" then
            Image := Found;
            return;
         end if;
         At_Chunk := Next;
      end loop;
   end Find_Image;

   --  Copy Pixels into the result.
   procedure Deliver (Pixels : Byte_Buffer; Width, Height : Positive; Result : out Image) is
      --  Byte_Buffer and Byte_Array differ only in their index type.
      procedure Copy (Target : in out Byte_Array) is
      begin
         Target := Byte_Array (Pixels);
      end Copy;
   begin
      Imagelib.Buffers.Fill (Result, Width, Height, Copy'Access);
   end Deliver;

   --  Decode the first frame of an animation whose chunks after VP8X start
   --  at Position: on a transparent canvas Width x Height, at its offset.
   procedure Decode_First_Frame
     (Data : Byte_Array; Position, Last : Offset; Width, Height : Positive; Pixels : out Byte_Buffer_Access)
   is
      At_Chunk         : Offset := Position;
      Next             : Offset;
      Frame            : Chunk;
      Valid            : Boolean;
      Frame_X, Frame_Y : Natural;
      Frame_W, Frame_H : Natural;
      Image_W, Image_H : Natural;
      Image_Chunk      : Chunk;
      Alpha_Chunk      : Chunk;
      Frame_Pixels     : Byte_Holder;
   begin
      Pixels := null;
      loop
         Read_Chunk (Data, At_Chunk, Last, Frame, Next, Valid);
         if not Valid then
            raise Malformed_Data;
         end if;
         exit when Frame.Tag = "ANMF";
         At_Chunk := Next;
      end loop;
      if Frame.Last - Frame.First + 1 < 16 then
         raise Malformed_Data;
      end if;
      Frame_X := 2 * Little_Endian (Data, Frame.First, 3);
      Frame_Y := 2 * Little_Endian (Data, Frame.First + 3, 3);
      Frame_W := Little_Endian (Data, Frame.First + 6, 3) + 1;
      Frame_H := Little_Endian (Data, Frame.First + 9, 3) + 1;
      if Frame_X + Frame_W > Width or else Frame_Y + Frame_H > Height then
         raise Malformed_Data;
      end if;

      Find_Image (Data, Frame.First + 16, Frame.Last, Image_Chunk, Alpha_Chunk);
      Image_Size (Data, Image_Chunk, Image_W, Image_H, Valid);
      if not Valid or else Image_W /= Frame_W or else Image_H /= Frame_H then
         raise Malformed_Data;
      end if;
      Frame_Pixels.Data := new Byte_Buffer (0 .. 4 * Frame_W * Frame_H - 1);
      Decode_Frame (Data, Image_Chunk, Alpha_Chunk, Frame_W, Frame_H, Frame_Pixels.Data.all);

      --  Nothing after this allocation can fail, so the caller owns it.
      Pixels := new Byte_Buffer'(0 .. 4 * Width * Height - 1 => 0);
      for Y in 0 .. Frame_H - 1 loop
         declare
            Row : constant Natural := 4 * ((Frame_Y + Y) * Width + Frame_X);
         begin
            Pixels (Row .. Row + 4 * Frame_W - 1) := Frame_Pixels.Data (4 * Y * Frame_W .. 4 * (Y + 1) * Frame_W - 1);
         end;
      end loop;
   end Decode_First_Frame;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      First_Chunk, Last, Next : Offset;
      First                   : Chunk;
      Valid                   : Boolean;
      Width, Height           : Natural;
      Pixels                  : Byte_Holder;
   begin
      Result := (others => <>);
      Status := Malformed;
      Open (Data, First_Chunk, Last, Valid);
      if Valid then
         Read_Chunk (Data, First_Chunk, Last, First, Next, Valid);
      end if;
      if not Valid then
         return;
      end if;

      if First.Tag = "VP8 " or else First.Tag = "VP8L" then
         --  A simple file: one image, no alpha chunk.
         Image_Size (Data, First, Width, Height, Valid);
         if not Valid then
            return;
         elsif not Within (Width, Height, Bounds) then
            Status := Over_Limit;
            return;
         end if;
         Pixels.Data := new Byte_Buffer (0 .. 4 * Width * Height - 1);
         Decode_Frame (Data, First, (others => <>), Width, Height, Pixels.Data.all);

      elsif First.Tag = "VP8X" then
         if First.Last - First.First + 1 < 10 then
            return;
         end if;
         Width := Little_Endian (Data, First.First + 4, 3) + 1;
         Height := Little_Endian (Data, First.First + 7, 3) + 1;
         if not Within (Width, Height, Bounds) then
            Status := Over_Limit;
            return;
         end if;

         if Natural (Data (First.First)) / Animation_Flag mod 2 = 0 then
            --  A still image: the canvas is the image.
            declare
               Image_Chunk, Alpha_Chunk : Chunk;
               Image_W, Image_H         : Natural;
            begin
               Find_Image (Data, Next, Last, Image_Chunk, Alpha_Chunk);
               Image_Size (Data, Image_Chunk, Image_W, Image_H, Valid);
               if not Valid or else Image_W /= Width or else Image_H /= Height then
                  return;
               end if;
               Pixels.Data := new Byte_Buffer (0 .. 4 * Width * Height - 1);
               Decode_Frame (Data, Image_Chunk, Alpha_Chunk, Width, Height, Pixels.Data.all);
            end;
         else
            Decode_First_Frame (Data, Next, Last, Width, Height, Pixels.Data);
         end if;
      else
         return;
      end if;

      Deliver (Pixels.Data.all, Width, Height, Result);
      Status := Decoded;
   exception
      when Unsupported_Data =>
         Result := (others => <>);
         Status := Unsupported;
      when Error : others =>
         --  Malformed_Data, and any check a hostile file trips.
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

end Imagelib.Codecs.WebP;
