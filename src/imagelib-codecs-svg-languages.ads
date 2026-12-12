--  Languages as fontconfig and Pango use them to order fonts: whether a
--  face supports a language (fontconfig computes it from the face's
--  characters and its orthographies; here a sample of each language's
--  letters stands in for the orthography, and a face whose OS/2 code pages
--  name one CJK language alone supports no other CJK language, as
--  fontconfig has it), the language Pango shapes a character's run in (the
--  user's, or the script's sample language when the user's language is not
--  written in that script) and the languages fontconfig adds to every
--  pattern.
private package Imagelib.Codecs.SVG.Languages is

   --  The most languages known.
   Max_Languages : constant := 64;

   --  A language of the table, or none.
   type Language is range 0 .. Max_Languages;

   No_Language : constant Language := 0;

   --  The languages a face supports.
   type Language_Set is array (Language range 1 .. Max_Languages) of Boolean with Pack;

   No_Languages : constant Language_Set := [others => False];

   --  The table's language for a tag.
   --
   --  @param Tag A language tag ("de", "de-de", "zh-tw").
   --  @param Lang The language, No_Language when the table has none.
   --  @param Exact False when the tag names a territory the table's
   --    language does not (fontconfig's "different territory").
   procedure Lookup (Tag : String; Lang : out Language; Exact : out Boolean);

   --  The CJK language a face's OS/2 code pages name alone.
   --
   --  @param High_Code_Pages Bits 16 to 31 of ulCodePageRange1.
   --  @return The language, or No_Language when none or several.
   function Exclusive_Of (High_Code_Pages : Natural) return Language;

   --  The languages a face supports.
   --
   --  @param Has Whether the face maps a character.
   --  @param Exclusive The face's exclusive CJK language (Exclusive_Of).
   --  @return The languages whose sample letters it has all of.
   function Supported (Has : not null access function (Code : Natural) return Boolean; Exclusive : Language)
     return Language_Set;

   --  The language Pango gives the user's text: LC_ALL, LC_CTYPE or LANG.
   --
   --  @return A lower-case tag, "c" when none is set.
   function Default_Language return String;

   --  The languages fontconfig adds to a pattern: FC_LANG, else the
   --  locale's language, else English.
   --
   --  @return Lower-case tags, separated by colons.
   function Configured_Languages return String;

   --  The language Pango shapes a character in: the user's when it is
   --  written in the character's script (or the script is common), else a
   --  preferred language (PANGO_LANGUAGE, LANGUAGE) written in it, else the
   --  script's sample language.
   --
   --  @param Code The character.
   --  @return A lower-case tag.
   function Run_Language (Code : Natural) return String;

end Imagelib.Codecs.SVG.Languages;
