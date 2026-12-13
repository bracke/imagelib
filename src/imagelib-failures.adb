package body Imagelib.Failures is

   use type Ada.Exceptions.Exception_Id;

   function Outcome_Of (Error : Ada.Exceptions.Exception_Occurrence) return Outcome is
     (if Ada.Exceptions.Exception_Identity (Error) = Storage_Error'Identity then Out_Of_Memory else Malformed);

   procedure Reraise_Out_Of_Memory (Error : Ada.Exceptions.Exception_Occurrence) is
   begin
      if Ada.Exceptions.Exception_Identity (Error) = Storage_Error'Identity then
         Ada.Exceptions.Reraise_Occurrence (Error);
      end if;
   end Reraise_Out_Of_Memory;

end Imagelib.Failures;
