with Ada.Command_Line;
with Ada.Text_IO;

with Imagelib.Font_Probe;

--  Print the order imagelib's SVG text tries the installed fonts in, for a
--  family list and a language, to compare with fc-match -s:
--
--     bin/font_order 'sans-serif' ja 20
procedure Font_Order is
   use Ada.Command_Line;
begin
   if Argument_Count < 2 then
      Ada.Text_IO.Put_Line ("usage: font_order FAMILIES LANGUAGE [COUNT [WEIGHT [italic]]]");
      return;
   end if;
   Ada.Text_IO.Put
     (Imagelib.Font_Probe.Candidates
        (Families => Argument (1),
         Weight   => (if Argument_Count >= 4 then Positive'Value (Argument (4)) else 400),
         Italic   => Argument_Count >= 5 and then Argument (5) = "italic",
         Language => Argument (2),
         Count    => (if Argument_Count >= 3 then Positive'Value (Argument (3)) else 20)));
end Font_Order;
