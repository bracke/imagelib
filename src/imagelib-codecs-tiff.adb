package body Imagelib.Codecs.TIFF is

   --  Not yet written: the stub refuses every image.

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      pragma Unreferenced (Data);
   begin
      Width  := 0;
      Height := 0;
      return False;
   end Extent;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      pragma Unreferenced (Data, Bounds);
   begin
      Result := (others => <>);
      Status := Unsupported;
   end Decode;

end Imagelib.Codecs.TIFF;
