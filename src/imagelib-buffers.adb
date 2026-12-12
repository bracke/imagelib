with System.Storage_Elements;

package body Imagelib.Buffers is

   use type Ada.Streams.Stream_Element_Offset;
   use type System.Address;
   use type System.Storage_Elements.Storage_Offset;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   --  A vector's elements are reached through one array laid over its
   --  storage where the elements are stored contiguously, as GNAT's
   --  Ada.Containers.Vectors stores them -- checked, not assumed: its first
   --  and last elements' addresses are as far apart as an array's would
   --  be. Otherwise (another implementation of the container) they are
   --  copied out to an array and back, a call per byte but still right.

   procedure Update
     (Pixels  : in out Byte_Vectors.Vector;
      Process : not null access procedure (Data : in out Byte_Array))
   is
      Count : constant Natural := Natural (Pixels.Length);
   begin
      if Count = 0 then
         declare
            Empty : Byte_Array (0 .. -1);
         begin
            Process (Empty);
         end;
         return;
      end if;
      declare
         First    : constant Byte_Vectors.Reference_Type := Pixels.Reference (0);
         Start    : constant System.Address := First.Element.all'Address;
         Last     : constant System.Address := Pixels.Reference (Count - 1).Element.all'Address;
         In_Order : constant Boolean :=
           Last = Start + System.Storage_Elements.Storage_Offset (Count - 1)
           and then Byte'Size = System.Storage_Unit;
      begin
         if In_Order then
            declare
               View : Byte_Array (0 .. Offset (Count) - 1) with Import, Convention => Ada, Address => Start;
            begin
               Process (View);
            end;
            return;
         end if;
      end;
      declare
         Copy : Byte_Array_Access := new Byte_Array (0 .. Offset (Count) - 1);
      begin
         for I in Copy'Range loop
            Copy (I) := Pixels.Element (Natural (I));
         end loop;
         Process (Copy.all);
         for I in Copy'Range loop
            Pixels.Replace_Element (Natural (I), Copy (I));
         end loop;
         Free (Copy);
      exception
         when others =>
            Free (Copy);
            raise;
      end;
   end Update;

   procedure Query (Pixels : Byte_Vectors.Vector; Process : not null access procedure (Data : Byte_Array)) is
      Count : constant Natural := Natural (Pixels.Length);
   begin
      if Count = 0 then
         declare
            Empty : constant Byte_Array (0 .. -1) := [];
         begin
            Process (Empty);
         end;
         return;
      end if;
      declare
         First    : constant Byte_Vectors.Constant_Reference_Type := Pixels.Constant_Reference (0);
         Start    : constant System.Address := First.Element.all'Address;
         Last     : constant System.Address := Pixels.Constant_Reference (Count - 1).Element.all'Address;
         In_Order : constant Boolean :=
           Last = Start + System.Storage_Elements.Storage_Offset (Count - 1)
           and then Byte'Size = System.Storage_Unit;
      begin
         if In_Order then
            declare
               View : constant Byte_Array (0 .. Offset (Count) - 1) with Import, Convention => Ada, Address => Start;
            begin
               Process (View);
            end;
            return;
         end if;
      end;
      declare
         Copy : Byte_Array_Access := new Byte_Array (0 .. Offset (Count) - 1);
      begin
         for I in Copy'Range loop
            Copy (I) := Pixels.Element (Natural (I));
         end loop;
         Process (Copy.all);
         Free (Copy);
      exception
         when others =>
            Free (Copy);
            raise;
      end;
   end Query;

   procedure Store (Pixels : in out Byte_Vectors.Vector; Data : Byte_Array) is
      procedure Copy (Target : in out Byte_Array) is
      begin
         Target := Data;
      end Copy;
   begin
      Pixels.Clear;
      Pixels.Set_Length (Ada.Containers.Count_Type (Data'Length));
      Update (Pixels, Copy'Access);
   end Store;

   procedure Fill
     (Result  : out Image;
      Width   : Natural;
      Height  : Natural;
      Process : not null access procedure (Data : in out Byte_Array))
   is
   begin
      Result := Blank (Width, Height);
      Update (Result.Pixels, Process);
   end Fill;

end Imagelib.Buffers;
