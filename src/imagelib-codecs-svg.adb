with Ada.Unchecked_Deallocation;

with Imagelib.Codecs.SVG.Drawing;
with Imagelib.Codecs.SVG.XML;

package body Imagelib.Codecs.SVG is

   type Text_Access is access String;

   procedure Free is new Ada.Unchecked_Deallocation (String, Text_Access);

   --  The document's bytes as text, on the heap (an SVG may be large).
   function Text_Of (Data : Byte_Array) return Text_Access is
      Result : constant Text_Access := new String (1 .. Data'Length);
      I      : Positive := 1;
   begin
      for B of Data loop
         Result (I) := Character'Val (B);
         I := I + 1;
      end loop;
      return Result;
   end Text_Of;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      Text : Text_Access := Text_Of (Data);
      Doc  : XML.Document;
      Ok   : Boolean;
      W, H : Long_Float;
   begin
      Width  := 0;
      Height := 0;
      XML.Parse (Text.all, Doc, Ok, Root_Only => True);
      Free (Text);
      if not Ok or else not Drawing.Intrinsic_Size (Doc, W, H) then
         return False;
      end if;
      --  Sides beyond what any image may have are not a size.
      if W > 1.0E9 or else H > 1.0E9 then
         return False;
      end if;
      Width := Natural'Max (1, Natural (Long_Float'Ceiling (W - 1.0E-6)));
      Height := Natural'Max (1, Natural (Long_Float'Ceiling (H - 1.0E-6)));
      return True;
   exception
      when others =>
         Free (Text);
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
      Status : out Outcome;
      Links  : out Link_Areas.Vector)
   is
      Text : Text_Access;
      Doc  : XML.Document;
      Ok   : Boolean;
   begin
      Result := (others => <>);
      Links.Clear;
      if not Within (Width, Height, Bounds) then
         Status := Over_Limit;
         return;
      end if;
      Text := Text_Of (Data);
      XML.Parse (Text.all, Doc, Ok);
      Free (Text);
      if not Ok then
         Status := Malformed;
         return;
      end if;
      Drawing.Draw (Doc, Width, Height, Bounds, Result, Status, Links);
   exception
      when Storage_Error =>
         Free (Text);
         Result := (others => <>);
         Status := Out_Of_Memory;
      when others =>
         Free (Text);
         Result := (others => <>);
         Status := Malformed;
   end Render;

end Imagelib.Codecs.SVG;
