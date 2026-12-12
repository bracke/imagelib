with Imagelib.Codecs.SVG.Font_Probe;

package body Imagelib.Font_Probe is

   package Probe renames Imagelib.Codecs.SVG.Font_Probe;

   function Substituted (File : String; Families : String; Languages : String) return String is
     (Probe.Substituted (File, Families, Languages));

   function Directories (File : String) return String is (Probe.Directories (File));

   function Files (File : String) return String is (Probe.Files (File));

   function Rule_Count (File : String) return Natural is (Probe.Rule_Count (File));

   function Found (File : String) return Boolean is (Probe.Found (File));

   function Candidates (Families : String; Weight : Positive; Italic : Boolean; Language : String; Count : Positive)
      return String is (Probe.Candidates (Families, Weight, Italic, Language, Count));

end Imagelib.Font_Probe;
