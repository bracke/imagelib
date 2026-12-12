package body Imagelib.Codecs.WebP.Buffers is

   overriding procedure Finalize (Holder : in out Word_Holder) is
   begin
      Free (Holder.Data);
   end Finalize;

   overriding procedure Finalize (Holder : in out Byte_Holder) is
   begin
      Free (Holder.Data);
   end Finalize;

   function Copy (Data : Byte_Array) return Byte_Buffer_Access is
      Result : constant Byte_Buffer_Access := new Byte_Buffer (0 .. Data'Length - 1);
      I      : Natural := 0;
   begin
      for B of Data loop
         Result (I) := B;
         I := I + 1;
      end loop;
      return Result;
   end Copy;

end Imagelib.Codecs.WebP.Buffers;
