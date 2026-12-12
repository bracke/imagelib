with Ada.Containers.Indefinite_Vectors;
with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  Fontconfig's configuration, read as fontconfig reads it, without
--  fontconfig: the file FONTCONFIG_FILE names, or fonts.conf in a directory
--  of FONTCONFIG_PATH or in /etc/fonts, and every file it includes (a
--  directory's *.conf files in name order, conf.d among them; prefix="xdg"
--  and "~" honoured; a missing include skipped). From it come the font
--  directories (dir, with its prefixes; reset-dirs) and the rules that edit
--  a pattern's family and language lists: alias (prefer, accept, default,
--  binding) and match target="pattern" whose tests are on the family or the
--  language, compared eq, not_eq, contains or not_contains (ignore-blanks),
--  with any qualifier, and whose edits put strings in the family or language
--  list, in any mode, with any binding. Everything else -- tests on other
--  objects or other targets, edits of other objects or of computed values,
--  selectfont, cachedir and the rest -- is skipped, a rule with a test that
--  cannot be evaluated skipped whole, as nothing it could do is known.
--
--  Everything read is bounded -- include depth, files, a file's size, rules,
--  directories, a pattern's values -- so a hostile or broken configuration
--  is cut short, never followed without end. A file that is not well-formed
--  XML is skipped whole.
--
--  Substitute then does to a pattern what FcConfigSubstitute does to its
--  family and lang elements: the rules applied in order, each edit placing
--  its values where its test matched, strong or weak as bound.
private package Imagelib.Codecs.SVG.Font_Config is

   use Ada.Strings.Unbounded;

   --  The deepest chain of includes followed.
   Max_Depth       : constant := 16;
   --  The most files read.
   Max_Files       : constant := 512;
   --  The largest file read, in bytes.
   Max_File_Size   : constant := 1_048_576;
   --  The most rules kept.
   Max_Rules       : constant := 16_384;
   --  The most font directories kept.
   Max_Directories : constant := 256;
   --  The most values a pattern's list may grow to.
   Max_Values      : constant := 4_096;

   --  A value of a pattern's list: a family name or a language tag, bound
   --  strongly or weakly.
   type Value is record
      Text   : Unbounded_String;
      Strong : Boolean := True;
   end record;

   package Value_Vectors is new Ada.Containers.Vectors (Positive, Value);

   --  What substitution reads and edits of a font pattern.
   type Pattern is record
      Families  : Value_Vectors.Vector;
      Languages : Value_Vectors.Vector;
   end record;

   package String_Vectors is new Ada.Containers.Indefinite_Vectors (Positive, String);

   --  A configuration read.
   type Configuration is private;

   --  Read a configuration file and what it includes. A file that cannot be
   --  read leaves the configuration without one (Found False).
   --
   --  @param Config The configuration, emptied first.
   --  @param File The file's path.
   procedure Load (Config : out Configuration; File : String);

   --  Read a configuration from text, as if it were a file in a directory.
   --
   --  @param Config The configuration, emptied first.
   --  @param Text The XML.
   --  @param Directory Where relative includes and directories are found.
   procedure Load_Text (Config : out Configuration; Text : String; Directory : String);

   --  The configuration used where fontconfig's is missing (Windows, macOS,
   --  a system without /etc/fonts): the usual font directories of Linux,
   --  macOS and Windows, generic families listing the fonts usually
   --  installed, the common metric aliases, and fonts made for a few scripts
   --  put first for their languages. Found stays False.
   --
   --  @param Config The configuration.
   procedure Load_Built_In (Config : out Configuration);

   --  The configuration file fontconfig reads, as the environment and the
   --  file system have it.
   --
   --  @return Its path, or "" when there is none.
   function Main_File return String;

   --  Whether a configuration file was read.
   --
   --  @param Config The configuration.
   --  @return True when the main file was read as fontconfig XML.
   function Found (Config : Configuration) return Boolean;

   --  The configuration files read, the main one first.
   --
   --  @param Config The configuration.
   --  @return Their paths, in the order they were read.
   function Files (Config : Configuration) return String_Vectors.Vector;

   --  The font directories, in order, each once, absolute.
   --
   --  @param Config The configuration.
   --  @return The directories.
   function Directories (Config : Configuration) return String_Vectors.Vector;

   --  How many rules were kept.
   --
   --  @param Config The configuration.
   --  @return The rule count.
   function Rule_Count (Config : Configuration) return Natural;

   --  Apply the rules to a pattern, as FcConfigSubstitute applies the
   --  pattern rules.
   --
   --  @param Config The configuration.
   --  @param P The pattern.
   procedure Substitute (Config : Configuration; P : in out Pattern);

private

   type Object_Kind is (Family, Language);

   type Qualifier is (Any, All_Values, First, Not_First);

   type Comparison is (Equal, Not_Equal, Contains, Not_Contains);

   type Edit_Mode is (Assign, Assign_Replace, Prepend, Prepend_First, Append, Append_Last, Delete, Delete_All);

   type Binding_Kind is (Weak, Strong, Same);

   type Test is record
      Object        : Object_Kind := Family;
      Qual          : Qualifier := Any;
      Compare       : Comparison := Equal;
      Ignore_Blanks : Boolean := False;
      Text          : Unbounded_String;
   end record;

   type Edit is record
      Object  : Object_Kind := Family;
      Mode    : Edit_Mode := Assign;
      Binding : Binding_Kind := Weak;
      Values  : String_Vectors.Vector;
   end record;

   package Test_Vectors is new Ada.Containers.Vectors (Positive, Test);
   package Edit_Vectors is new Ada.Containers.Vectors (Positive, Edit);

   type Rule is record
      Tests : Test_Vectors.Vector;
      Edits : Edit_Vectors.Vector;
   end record;

   package Rule_Vectors is new Ada.Containers.Vectors (Positive, Rule);

   type Configuration is record
      Found : Boolean := False;
      Rules : Rule_Vectors.Vector;
      Dirs  : String_Vectors.Vector;
      Read  : String_Vectors.Vector;
   end record;

end Imagelib.Codecs.SVG.Font_Config;
