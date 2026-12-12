with Ada.Directories;
with Ada.Streams.Stream_IO;

with AUnit.Assertions;

package body Imagelib_Test_Support is

   use AUnit.Assertions;
   use type Imagelib.Outcome;
   use type Ada.Streams.Stream_Element_Offset;

   function Path (Name : String) return String is ("fixtures/" & Name);

   function Read (Name : String) return Imagelib.Byte_Array is
      File : Ada.Streams.Stream_IO.File_Type;
   begin
      Ada.Streams.Stream_IO.Open (File, Ada.Streams.Stream_IO.In_File, Path (Name));
      declare
         Result : Imagelib.Byte_Array (1 .. Ada.Streams.Stream_Element_Offset (Ada.Directories.Size (Path (Name))));
         Last   : Ada.Streams.Stream_Element_Offset;
      begin
         Ada.Streams.Stream_IO.Read (File, Result, Last);
         Ada.Streams.Stream_IO.Close (File);
         return Result (1 .. Last);
      end;
   end Read;

   function Expected (Name : String) return Imagelib.Image is
      Data : constant Imagelib.Byte_Array := Read (Name);

      function U32 (At_Index : Ada.Streams.Stream_Element_Offset) return Natural is
        (Natural (Data (At_Index)) + 256 * Natural (Data (At_Index + 1))
         + 65_536 * Natural (Data (At_Index + 2)) + 16_777_216 * Natural (Data (At_Index + 3)));

      Result : Imagelib.Image := Imagelib.Blank (U32 (1), U32 (5));
   begin
      for I in 0 .. 4 * Result.Width * Result.Height - 1 loop
         Result.Pixels.Replace_Element (I, Data (9 + Ada.Streams.Stream_Element_Offset (I)));
      end loop;
      return Result;
   end Expected;

   --  Whether both images' pixel P is fully transparent.
   function Both_Clear (A, B : Imagelib.Image; P : Natural) return Boolean is
     (Natural (A.Pixels.Element (4 * P + 3)) = 0 and then Natural (B.Pixels.Element (4 * P + 3)) = 0);

   function Max_Difference (A, B : Imagelib.Image) return Natural is
      Result : Natural := 0;
   begin
      if A.Width /= B.Width or else A.Height /= B.Height then
         return Natural'Last;
      end if;
      for P in 0 .. A.Width * A.Height - 1 loop
         for C in (if Both_Clear (A, B, P) then 3 else 0) .. 3 loop
            Result := Natural'Max
              (Result, abs (Integer (A.Pixels.Element (4 * P + C)) - Integer (B.Pixels.Element (4 * P + C))));
         end loop;
      end loop;
      return Result;
   end Max_Difference;

   function Mean_Difference (A, B : Imagelib.Image) return Float is
      Sum : Long_Long_Integer := 0;
   begin
      if A.Width /= B.Width or else A.Height /= B.Height then
         return Float'Last;
      elsif A.Width * A.Height = 0 then
         return 0.0;
      end if;
      for P in 0 .. A.Width * A.Height - 1 loop
         for C in (if Both_Clear (A, B, P) then 3 else 0) .. 3 loop
            Sum := Sum + Long_Long_Integer
              (abs (Integer (A.Pixels.Element (4 * P + C)) - Integer (B.Pixels.Element (4 * P + C))));
         end loop;
      end loop;
      return Float (Sum) / Float (4 * A.Width * A.Height);
   end Mean_Difference;

   procedure Assert_Decodes_As
     (Image_Name    : String;
      Expected_Name : String;
      Max_Allowed   : Natural := 0;
      Mean_Allowed  : Float := 0.0;
      Max_Side      : Natural := 0;
      Upscale       : Boolean := False)
   is
      Actual : Imagelib.Image;
      Status : Imagelib.Outcome;
      Want   : constant Imagelib.Image := Expected (Expected_Name);
   begin
      Imagelib.Decode (Read (Image_Name), Actual, Status, Max_Side => Max_Side, Upscale => Upscale);
      Assert (Status = Imagelib.Decoded, Image_Name & " decodes, got " & Status'Image);
      Assert (Actual.Width = Want.Width and then Actual.Height = Want.Height,
              Image_Name & " is" & Want.Width'Image & " x" & Want.Height'Image & ", got"
              & Actual.Width'Image & " x" & Actual.Height'Image);
      declare
         Max_Seen  : constant Natural := Max_Difference (Actual, Want);
         Mean_Seen : constant Float := Mean_Difference (Actual, Want);
      begin
         Assert (Max_Seen <= Max_Allowed and then Mean_Seen <= Mean_Allowed,
                 Image_Name & " matches its reference: max" & Max_Seen'Image & " (allowed" & Max_Allowed'Image
                 & "), mean" & Mean_Seen'Image & " (allowed" & Mean_Allowed'Image & ")");
      end;
   end Assert_Decodes_As;

   procedure Assert_Outcome
     (Data    : Imagelib.Byte_Array;
      Status  : Imagelib.Outcome;
      Message : String;
      Bounds  : Imagelib.Limits := Imagelib.Default_Limits)
   is
      Actual : Imagelib.Image;
      Got    : Imagelib.Outcome;
   begin
      Imagelib.Decode (Data, Actual, Got, Bounds => Bounds);
      Assert (Got = Status, Message & ": expected " & Status'Image & ", got " & Got'Image);
      if Got /= Imagelib.Decoded then
         Assert (Actual.Width = 0 and then Actual.Height = 0 and then Actual.Pixels.Is_Empty,
                 Message & ": a refused image is empty");
      end if;
   end Assert_Outcome;

end Imagelib_Test_Support;
