package body Imagelib.Codecs.SVG is

   --  Not yet written: the stub refuses every document.

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      pragma Unreferenced (Data);
   begin
      Width  := 0;
      Height := 0;
      return False;
   end Extent;

   procedure Render
     (Data   : Byte_Array;
      Width  : Positive;
      Height : Positive;
      Bounds : Limits;
      Result : out Image;
      Status : out Outcome)
   is
      pragma Unreferenced (Data, Width, Height, Bounds);
   begin
      Result := (others => <>);
      Status := Unsupported;
   end Render;

end Imagelib.Codecs.SVG;
