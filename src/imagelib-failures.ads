with Ada.Exceptions;

--  What an exception during a decode says about it. Running out of memory
--  (Storage_Error) says nothing about the file -- the same image may decode
--  with more memory, or at a smaller Max_Side -- so it is reported as
--  Out_Of_Memory; anything else a codec did not survive is a Malformed file.
private package Imagelib.Failures is

   --  The outcome of a decode that raised Error.
   --
   --  @param Error What was raised.
   --  @return Out_Of_Memory for Storage_Error, Malformed for anything else.
   function Outcome_Of (Error : Ada.Exceptions.Exception_Occurrence) return Outcome;

   --  Raise Error again when it is Storage_Error. For a helper that turns its
   --  failures into a plain "no" (an inflate, a parse, a font lookup), which
   --  its caller would report as Malformed: running out of memory must reach
   --  the decode's own handler instead.
   --
   --  @param Error What was raised.
   procedure Reraise_Out_Of_Memory (Error : Ada.Exceptions.Exception_Occurrence);

end Imagelib.Failures;
