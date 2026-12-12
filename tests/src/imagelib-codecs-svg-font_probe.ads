--  The tests' view of imagelib's font configuration and font order, which
--  live in private packages: this child of SVG may see them, and
--  Imagelib.Font_Probe passes it on to the tests.
package Imagelib.Codecs.SVG.Font_Probe is

   --  A configuration file read, and a pattern substituted by it.
   --
   --  @param File The configuration file.
   --  @param Families The pattern's families, comma-separated, bound strongly.
   --  @param Languages The pattern's languages, comma-separated, the first
   --    bound strongly, the others weakly.
   --  @return The families after substitution, separated by commas, each
   --    followed by "(s)" or "(w)" for its binding.
   function Substituted (File : String; Families : String; Languages : String) return String;

   --  The font directories a configuration file gives.
   --
   --  @param File The configuration file.
   --  @return The directories, each followed by a line feed.
   function Directories (File : String) return String;

   --  The files a configuration file reads.
   --
   --  @param File The configuration file.
   --  @return The files, the main one first, each followed by a line feed.
   function Files (File : String) return String;

   --  How many rules a configuration file gives.
   --
   --  @param File The configuration file.
   --  @return The rule count.
   function Rule_Count (File : String) return Natural;

   --  Whether a configuration file was read as one.
   --
   --  @param File The configuration file.
   --  @return True when it is fontconfig XML.
   function Found (File : String) return Boolean;

   --  The first faces of the installed fonts' order for a pattern.
   --
   --  @param Families The font-family value.
   --  @param Weight The font-weight.
   --  @param Italic True for italic.
   --  @param Language The pattern's language.
   --  @param Count How many.
   --  @return A line for each face: its file and index.
   function Candidates (Families : String; Weight : Positive; Italic : Boolean; Language : String; Count : Positive)
      return String;

end Imagelib.Codecs.SVG.Font_Probe;
