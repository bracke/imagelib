--  Imagelib.Codecs.SVG.Font_Probe for the tests, which cannot name a child
--  of the private Imagelib.Codecs (see that package).
package Imagelib.Font_Probe is

   --  See Imagelib.Codecs.SVG.Font_Probe.Substituted.
   --
   --  @param File The configuration file.
   --  @param Families The pattern's families.
   --  @param Languages The pattern's languages.
   --  @return The families after substitution, with their bindings.
   function Substituted (File : String; Families : String; Languages : String) return String;

   --  See Imagelib.Codecs.SVG.Font_Probe.Directories.
   --
   --  @param File The configuration file.
   --  @return The directories, a line each.
   function Directories (File : String) return String;

   --  See Imagelib.Codecs.SVG.Font_Probe.Files.
   --
   --  @param File The configuration file.
   --  @return The files read, a line each.
   function Files (File : String) return String;

   --  See Imagelib.Codecs.SVG.Font_Probe.Rule_Count.
   --
   --  @param File The configuration file.
   --  @return The rule count.
   function Rule_Count (File : String) return Natural;

   --  See Imagelib.Codecs.SVG.Font_Probe.Found.
   --
   --  @param File The configuration file.
   --  @return True when read as a configuration.
   function Found (File : String) return Boolean;

   --  See Imagelib.Codecs.SVG.Font_Probe.Candidates.
   --
   --  @param Families The font-family value.
   --  @param Weight The font-weight.
   --  @param Italic True for italic.
   --  @param Language The pattern's language.
   --  @param Count How many.
   --  @return A line for each face.
   function Candidates (Families : String; Weight : Positive; Italic : Boolean; Language : String; Count : Positive)
      return String;

end Imagelib.Font_Probe;
