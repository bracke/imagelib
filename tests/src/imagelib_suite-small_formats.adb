with AUnit.Test_Cases;

package body Imagelib_Suite.Small_Formats is

   --  Placeholder until the codec is written: no tests yet.
   type Case_Type is new AUnit.Test_Cases.Test_Case with null record;

   overriding function Name (T : Case_Type) return AUnit.Message_String is (AUnit.Format ("imagelib Small_Formats"));
   overriding procedure Register_Tests (T : in out Case_Type) is null;

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (AUnit.Test_Cases.Test_Case_Access'(new Case_Type));
      return Result;
   end Suite;

end Imagelib_Suite.Small_Formats;
