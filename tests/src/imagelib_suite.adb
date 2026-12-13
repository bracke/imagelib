with Imagelib_Suite.Core;
with Imagelib_Suite.Encoding;
with Imagelib_Suite.JPEG_GIF;
with Imagelib_Suite.PNG;
with Imagelib_Suite.Small_Formats;
with Imagelib_Suite.TIFF;
with Imagelib_Suite.WebP;
with Imagelib_Suite.SVG;

package body Imagelib_Suite is

   function Suite return AUnit.Test_Suites.Access_Test_Suite is
      Result : constant AUnit.Test_Suites.Access_Test_Suite := new AUnit.Test_Suites.Test_Suite;
   begin
      Result.Add_Test (Imagelib_Suite.Core.Suite);
      Result.Add_Test (Imagelib_Suite.JPEG_GIF.Suite);
      Result.Add_Test (Imagelib_Suite.PNG.Suite);
      Result.Add_Test (Imagelib_Suite.Small_Formats.Suite);
      Result.Add_Test (Imagelib_Suite.TIFF.Suite);
      Result.Add_Test (Imagelib_Suite.WebP.Suite);
      Result.Add_Test (Imagelib_Suite.SVG.Suite);
      Result.Add_Test (Imagelib_Suite.Encoding.Suite);
      return Result;
   end Suite;

end Imagelib_Suite;
