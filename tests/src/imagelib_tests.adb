with Ada.Command_Line;
with Ada.Directories;
with Ada.Environment_Variables;

with AUnit;
with AUnit.Reporter.Text;
with AUnit.Run;

with Imagelib_Suite;

procedure Imagelib_Tests is
   use type AUnit.Status;

   function Run is new AUnit.Run.Test_Runner_With_Status (Imagelib_Suite.Suite);

   Reporter : AUnit.Reporter.Text.Text_Reporter;
begin
   --  The test fonts (fixtures/fontdata/fonts, written by make_fonts.py)
   --  where fontconfig finds a user's fonts, so imagelib's font scan and
   --  librsvg (for make_expected.py, run with the same variable) both see
   --  them. Set before anything decodes, as the scan runs once.
   Ada.Environment_Variables.Set ("XDG_DATA_HOME", Ada.Directories.Full_Name ("fixtures/fontdata"));
   if Run (Reporter) = AUnit.Failure then
      Ada.Command_Line.Set_Exit_Status (Ada.Command_Line.Failure);
   end if;
end Imagelib_Tests;
