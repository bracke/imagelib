with Ada.Characters.Handling;
with Ada.Environment_Variables;

with Imagelib.Codecs.SVG.Unicode;

package body Imagelib.Codecs.SVG.Languages is

   use Imagelib.Codecs.SVG.Unicode;

   type Code_Range is record
      First, Last : Natural;
   end record;

   type Range_Array is array (Positive range <>) of Code_Range;

   type Table_Entry is record
      Tag         : String (1 .. 5);
      First, Last : Positive;
   end record;

   --  Each language's sample letters: fontconfig's orthography for the
   --  language, cut down to the letters that tell the fonts having it from
   --  those that do not (checked against fontconfig's own verdicts on a few
   --  hundred faces).
   Samples : constant Range_Array :=
     [(16#41#, 16#5A#), (16#61#, 16#7A#), (16#C0#, 16#C0#), (16#C9#, 16#C9#), (16#E0#, 16#E0#), (16#E9#, 16#E9#),
      (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C4#, 16#C4#), (16#D6#, 16#D6#), (16#DC#, 16#DC#), (16#DF#, 16#DF#),
      (16#E4#, 16#E4#), (16#F6#, 16#F6#), (16#FC#, 16#FC#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C0#, 16#C0#),
      (16#C2#, 16#C2#), (16#C7#, 16#C7#), (16#C8#, 16#C8#), (16#C9#, 16#C9#), (16#CA#, 16#CA#), (16#CB#, 16#CB#),
      (16#CE#, 16#CE#), (16#CF#, 16#CF#), (16#D4#, 16#D4#), (16#D9#, 16#D9#), (16#DB#, 16#DB#), (16#DC#, 16#DC#),
      (16#E0#, 16#E0#), (16#E2#, 16#E2#), (16#E7#, 16#E7#), (16#E8#, 16#E8#), (16#E9#, 16#E9#), (16#EA#, 16#EA#),
      (16#EB#, 16#EB#), (16#EE#, 16#EE#), (16#EF#, 16#EF#), (16#F4#, 16#F4#), (16#F9#, 16#F9#), (16#FB#, 16#FB#),
      (16#FC#, 16#FC#), (16#FF#, 16#FF#), (16#152#, 16#152#), (16#153#, 16#153#), (16#178#, 16#178#), (16#41#, 16#5A#),
      (16#61#, 16#7A#), (16#C1#, 16#C1#), (16#C9#, 16#C9#), (16#CD#, 16#CD#), (16#D1#, 16#D1#), (16#D3#, 16#D3#),
      (16#DA#, 16#DA#), (16#DC#, 16#DC#), (16#E1#, 16#E1#), (16#E9#, 16#E9#), (16#ED#, 16#ED#), (16#F1#, 16#F1#),
      (16#F3#, 16#F3#), (16#FA#, 16#FA#), (16#FC#, 16#FC#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C0#, 16#C0#),
      (16#C8#, 16#C8#), (16#C9#, 16#C9#), (16#CC#, 16#CC#), (16#CD#, 16#CD#), (16#D2#, 16#D2#), (16#D3#, 16#D3#),
      (16#D9#, 16#D9#), (16#DA#, 16#DA#), (16#E0#, 16#E0#), (16#E8#, 16#E8#), (16#E9#, 16#E9#), (16#EC#, 16#EC#),
      (16#ED#, 16#ED#), (16#F2#, 16#F2#), (16#F3#, 16#F3#), (16#F9#, 16#F9#), (16#FA#, 16#FA#), (16#41#, 16#5A#),
      (16#61#, 16#7A#), (16#C0#, 16#C0#), (16#C1#, 16#C1#), (16#C2#, 16#C2#), (16#C3#, 16#C3#), (16#C7#, 16#C7#),
      (16#C9#, 16#C9#), (16#CA#, 16#CA#), (16#CD#, 16#CD#), (16#D3#, 16#D3#), (16#D4#, 16#D4#), (16#D5#, 16#D5#),
      (16#DA#, 16#DA#), (16#DC#, 16#DC#), (16#E0#, 16#E0#), (16#E1#, 16#E1#), (16#E2#, 16#E2#), (16#E3#, 16#E3#),
      (16#E7#, 16#E7#), (16#E9#, 16#E9#), (16#EA#, 16#EA#), (16#ED#, 16#ED#), (16#F3#, 16#F3#), (16#F4#, 16#F4#),
      (16#F5#, 16#F5#), (16#FA#, 16#FA#), (16#FC#, 16#FC#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C4#, 16#C4#),
      (16#C9#, 16#C9#), (16#CB#, 16#CB#), (16#CF#, 16#CF#), (16#D3#, 16#D3#), (16#D6#, 16#D6#), (16#DC#, 16#DC#),
      (16#E4#, 16#E4#), (16#E9#, 16#E9#), (16#EB#, 16#EB#), (16#EF#, 16#EF#), (16#F3#, 16#F3#), (16#F6#, 16#F6#),
      (16#FC#, 16#FC#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#D3#, 16#D3#), (16#F3#, 16#F3#), (16#104#, 16#104#),
      (16#105#, 16#105#), (16#106#, 16#106#), (16#107#, 16#107#), (16#118#, 16#118#), (16#119#, 16#119#),
      (16#141#, 16#141#), (16#142#, 16#142#), (16#143#, 16#143#), (16#144#, 16#144#), (16#15A#, 16#15A#),
      (16#15B#, 16#15B#), (16#179#, 16#179#), (16#17A#, 16#17A#), (16#17B#, 16#17B#), (16#17C#, 16#17C#),
      (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C1#, 16#C1#), (16#C9#, 16#C9#), (16#CD#, 16#CD#), (16#D3#, 16#D3#),
      (16#DA#, 16#DA#), (16#DD#, 16#DD#), (16#E1#, 16#E1#), (16#E9#, 16#E9#), (16#ED#, 16#ED#), (16#F3#, 16#F3#),
      (16#FA#, 16#FA#), (16#FD#, 16#FD#), (16#10C#, 16#10C#), (16#10D#, 16#10D#), (16#10E#, 16#10E#),
      (16#10F#, 16#10F#), (16#11A#, 16#11A#), (16#11B#, 16#11B#), (16#147#, 16#147#), (16#148#, 16#148#),
      (16#158#, 16#158#), (16#159#, 16#159#), (16#160#, 16#160#), (16#161#, 16#161#), (16#164#, 16#164#),
      (16#165#, 16#165#), (16#16E#, 16#16E#), (16#16F#, 16#16F#), (16#17D#, 16#17D#), (16#17E#, 16#17E#),
      (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C4#, 16#C4#), (16#C5#, 16#C5#), (16#D6#, 16#D6#), (16#E4#, 16#E4#),
      (16#E5#, 16#E5#), (16#F6#, 16#F6#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C5#, 16#C5#), (16#C6#, 16#C6#),
      (16#D8#, 16#D8#), (16#E5#, 16#E5#), (16#E6#, 16#E6#), (16#F8#, 16#F8#), (16#41#, 16#5A#), (16#61#, 16#7A#),
      (16#C5#, 16#C5#), (16#C6#, 16#C6#), (16#D8#, 16#D8#), (16#E5#, 16#E5#), (16#E6#, 16#E6#), (16#F8#, 16#F8#),
      (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C4#, 16#C4#), (16#C5#, 16#C5#), (16#D6#, 16#D6#), (16#E4#, 16#E4#),
      (16#E5#, 16#E5#), (16#F6#, 16#F6#), (16#160#, 16#160#), (16#161#, 16#161#), (16#17D#, 16#17D#),
      (16#17E#, 16#17E#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C1#, 16#C1#), (16#C9#, 16#C9#), (16#CD#, 16#CD#),
      (16#D3#, 16#D3#), (16#D6#, 16#D6#), (16#DA#, 16#DA#), (16#DC#, 16#DC#), (16#E1#, 16#E1#), (16#E9#, 16#E9#),
      (16#ED#, 16#ED#), (16#F3#, 16#F3#), (16#F6#, 16#F6#), (16#FA#, 16#FA#), (16#FC#, 16#FC#), (16#150#, 16#150#),
      (16#151#, 16#151#), (16#170#, 16#170#), (16#171#, 16#171#), (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C7#, 16#C7#),
      (16#D6#, 16#D6#), (16#DC#, 16#DC#), (16#E7#, 16#E7#), (16#F6#, 16#F6#), (16#FC#, 16#FC#), (16#11E#, 16#11E#),
      (16#11F#, 16#11F#), (16#130#, 16#130#), (16#131#, 16#131#), (16#15E#, 16#15E#), (16#15F#, 16#15F#),
      (16#41#, 16#5A#), (16#61#, 16#7A#), (16#C2#, 16#C2#), (16#CE#, 16#CE#), (16#E2#, 16#E2#), (16#EE#, 16#EE#),
      (16#102#, 16#102#), (16#103#, 16#103#), (16#15E#, 16#15E#), (16#15F#, 16#15F#), (16#162#, 16#162#),
      (16#163#, 16#163#), (16#218#, 16#21B#), (16#410#, 16#44F#), (16#401#, 16#401#), (16#451#, 16#451#),
      (16#410#, 16#429#), (16#42C#, 16#42C#), (16#42E#, 16#449#), (16#44C#, 16#44C#), (16#44E#, 16#44F#),
      (16#404#, 16#404#), (16#406#, 16#406#), (16#407#, 16#407#), (16#454#, 16#454#), (16#456#, 16#456#),
      (16#457#, 16#457#), (16#490#, 16#490#), (16#491#, 16#491#), (16#386#, 16#386#), (16#388#, 16#38A#),
      (16#38C#, 16#38C#), (16#38E#, 16#3A1#), (16#3A3#, 16#3CE#), (16#5D0#, 16#5EA#), (16#621#, 16#63A#),
      (16#641#, 16#64A#), (16#621#, 16#63A#), (16#641#, 16#64A#), (16#67E#, 16#67E#), (16#686#, 16#686#),
      (16#698#, 16#698#), (16#6A9#, 16#6A9#), (16#6AF#, 16#6AF#), (16#6CC#, 16#6CC#), (16#905#, 16#914#),
      (16#915#, 16#939#), (16#93E#, 16#94D#), (16#985#, 16#98C#), (16#995#, 16#9A8#), (16#9AA#, 16#9B0#),
      (16#9B2#, 16#9B2#), (16#9B6#, 16#9B9#), (16#9BE#, 16#9C4#), (16#B85#, 16#B8A#), (16#B95#, 16#B95#),
      (16#B99#, 16#B9A#), (16#BA3#, 16#BA4#), (16#BA8#, 16#BAA#), (16#BAE#, 16#BB9#), (16#BBE#, 16#BC2#),
      (16#C05#, 16#C0C#), (16#C15#, 16#C28#), (16#C2A#, 16#C33#), (16#C35#, 16#C39#), (16#C3E#, 16#C44#),
      (16#C85#, 16#C8C#), (16#C95#, 16#CA8#), (16#CAA#, 16#CB3#), (16#CB5#, 16#CB9#), (16#CBE#, 16#CC4#),
      (16#D05#, 16#D0C#), (16#D15#, 16#D28#), (16#D2A#, 16#D39#), (16#D3E#, 16#D43#), (16#A85#, 16#A8B#),
      (16#A95#, 16#AA8#), (16#AAA#, 16#AB0#), (16#AB2#, 16#AB3#), (16#AB5#, 16#AB9#), (16#ABE#, 16#AC5#),
      (16#A05#, 16#A0A#), (16#A15#, 16#A28#), (16#A2A#, 16#A30#), (16#A3E#, 16#A42#), (16#B05#, 16#B0C#),
      (16#B15#, 16#B28#), (16#B2A#, 16#B30#), (16#B3E#, 16#B43#), (16#D85#, 16#D96#), (16#D9A#, 16#DB1#),
      (16#DB3#, 16#DBB#), (16#DBD#, 16#DBD#), (16#DC0#, 16#DC6#), (16#E01#, 16#E3A#), (16#E3F#, 16#E4E#),
      (16#E50#, 16#E5B#), (16#E81#, 16#E81#), (16#E82#, 16#E82#), (16#E84#, 16#E84#), (16#E87#, 16#E87#),
      (16#E88#, 16#E88#), (16#E8A#, 16#E8A#), (16#E8D#, 16#E8D#), (16#E94#, 16#E97#), (16#E99#, 16#E9F#),
      (16#EA1#, 16#EA3#), (16#EA5#, 16#EA5#), (16#EA7#, 16#EA7#), (16#EAA#, 16#EAA#), (16#EAB#, 16#EAB#),
      (16#EAD#, 16#EB9#), (16#EC0#, 16#EC4#), (16#ED0#, 16#ED9#), (16#1780#, 16#17A2#), (16#17B6#, 16#17C5#),
      (16#1000#, 16#1021#), (16#102B#, 16#1032#), (16#F40#, 16#F47#), (16#F49#, 16#F69#), (16#10D0#, 16#10F0#),
      (16#531#, 16#556#), (16#561#, 16#586#), (16#1200#, 16#1206#), (16#1208#, 16#1246#), (16#710#, 16#72C#),
      (16#780#, 16#7A5#), (16#3041#, 16#3093#), (16#30A1#, 16#30F6#), (16#4E00#, 16#4E00#), (16#65E5#, 16#65E5#),
      (16#672C#, 16#672C#), (16#8A9E#, 16#8A9E#), (16#6F22#, 16#6F22#), (16#5B57#, 16#5B57#), (16#5186#, 16#5186#),
      (16#8FBC#, 16#8FBC#), (16#50CD#, 16#50CD#), (16#56FD#, 16#56FD#), (16#4E00#, 16#4E00#), (16#4EEC#, 16#4EEC#),
      (16#8FD9#, 16#8FD9#), (16#4E2A#, 16#4E2A#), (16#56FD#, 16#56FD#), (16#8BF4#, 16#8BF4#), (16#65F6#, 16#65F6#),
      (16#53D1#, 16#53D1#), (16#6C49#, 16#6C49#), (16#5B57#, 16#5B57#), (16#4E00#, 16#4E00#), (16#5011#, 16#5011#),
      (16#9019#, 16#9019#), (16#500B#, 16#500B#), (16#570B#, 16#570B#), (16#8AAA#, 16#8AAA#), (16#6642#, 16#6642#),
      (16#767C#, 16#767C#), (16#6F22#, 16#6F22#), (16#5B57#, 16#5B57#), (16#3400#, 16#3400#), (16#9FA6#, 16#9FA6#),
      (16#4E00#, 16#4E00#), (16#5011#, 16#5011#), (16#9019#, 16#9019#), (16#500B#, 16#500B#), (16#570B#, 16#570B#),
      (16#8AAA#, 16#8AAA#), (16#6642#, 16#6642#), (16#767C#, 16#767C#), (16#6F22#, 16#6F22#), (16#5B57#, 16#5B57#),
      (16#3131#, 16#314E#), (16#AC00#, 16#AC00#), (16#B098#, 16#B098#), (16#B2E4#, 16#B2E4#), (16#D55C#, 16#D55C#),
      (16#AE00#, 16#AE00#), (16#C548#, 16#C548#), (16#C694#, 16#C694#)];

   Table : constant array (Language range 1 .. 47) of Table_Entry :=
     [("en   ", 1, 6), ("de   ", 7, 15), ("fr   ", 16, 47), ("es   ", 48, 63), ("it   ", 64, 83), ("pt   ", 84, 111),
      ("nl   ", 112, 127), ("pl   ", 128, 147), ("cs   ", 148, 179), ("sv   ", 180, 187), ("da   ", 188, 195),
      ("nb   ", 196, 203), ("fi   ", 204, 215), ("hu   ", 216, 235), ("tr   ", 236, 249), ("ro   ", 250, 262),
      ("ru   ", 263, 265), ("uk   ", 266, 278), ("el   ", 279, 283), ("he   ", 284, 284), ("ar   ", 285, 286),
      ("fa   ", 287, 294), ("hi   ", 295, 297), ("bn   ", 298, 303), ("ta   ", 304, 310), ("te   ", 311, 315),
      ("kn   ", 316, 320), ("ml   ", 321, 324), ("gu   ", 325, 330), ("pa   ", 331, 334), ("or   ", 335, 338),
      ("si   ", 339, 343), ("th   ", 344, 346), ("lo   ", 347, 363), ("km   ", 364, 365), ("my   ", 366, 367),
      ("bo   ", 368, 369), ("ka   ", 370, 370), ("hy   ", 371, 372), ("am   ", 373, 374), ("syr  ", 375, 375),
      ("dv   ", 376, 376), ("ja   ", 377, 388), ("zh-cn", 389, 398), ("zh-tw", 399, 408), ("zh-hk", 409, 420),
      ("ko   ", 421, 428)];

   function Env (Name : String) return String is
     (if Ada.Environment_Variables.Exists (Name) then Ada.Environment_Variables.Value (Name) else "");

   --  A locale or tag as a lower-case tag: "de_DE.UTF-8" is "de-de".
   function Normal (Tag : String) return String is
      Result : String (1 .. Tag'Length);
      Last   : Natural := 0;
   begin
      for C of Tag loop
         exit when C in '.' | '@';
         Last := Last + 1;
         Result (Last) := (if C = '_' then '-' else Ada.Characters.Handling.To_Lower (C));
      end loop;
      return Result (1 .. Last);
   end Normal;

   --  A tag's language, without its territory.
   function Base (Tag : String) return String is
   begin
      for I in Tag'Range loop
         if Tag (I) = '-' then
            return Tag (Tag'First .. I - 1);
         end if;
      end loop;
      return Tag;
   end Base;

   function Tag_Of (L : Language) return String is
      T    : String renames Table (L).Tag;
      Last : Natural := T'Last;
   begin
      while Last >= T'First and then T (Last) = ' ' loop
         Last := Last - 1;
      end loop;
      return T (T'First .. Last);
   end Tag_Of;

   function Find (Tag : String) return Language is
   begin
      for L in Table'Range loop
         if Tag_Of (L) = Tag then
            return L;
         end if;
      end loop;
      return No_Language;
   end Find;

   procedure Lookup (Tag : String; Lang : out Language; Exact : out Boolean) is
      T : constant String := Normal (Tag);
   begin
      Exact := True;
      Lang := Find (T);
      if Lang /= No_Language then
         return;
      elsif T = "zh-sg" then
         Lang := Find ("zh-cn");
      elsif T = "zh-mo" then
         Lang := Find ("zh-hk");
      elsif T in "no" | "nn" then
         Lang := Find ("nb");
      else
         Exact := False;
         Lang := (if Base (T) = "zh" then Find ("zh-cn") elsif Base (T) in "no" | "nn" then Find ("nb")
                  else Find (Base (T)));
      end if;
   end Lookup;

   function Exclusive_Of (High_Code_Pages : Natural) return Language is
      --  Bits 17 to 20: Japanese, simplified Chinese, Korean, traditional
      --  Chinese.
      function Tag (I : Positive) return String is
        (case I is when 1 => "ja", when 2 => "zh-cn", when 3 => "ko", when others => "zh-tw");
      Result : Language := No_Language;
   begin
      for I in 1 .. 4 loop
         if (High_Code_Pages / 2 ** I) mod 2 = 1 then
            if Result /= No_Language then
               return No_Language;
            end if;
            Result := Find (Tag (I));
         end if;
      end loop;
      return Result;
   end Exclusive_Of;

   function Supported (Has : not null access function (Code : Natural) return Boolean; Exclusive : Language)
     return Language_Set
   is
      Result : Language_Set := No_Languages;
   begin
      for L in Table'Range loop
         Result (L) := True;
         if Exclusive /= No_Language and then L /= Exclusive and then Tag_Of (L) in "ja" | "zh-cn" | "ko" | "zh-tw"
         then
            Result (L) := False;
         else
            Each_Range :
            for R of Samples (Table (L).First .. Table (L).Last) loop
               for Code in R.First .. R.Last loop
                  if not Has (Code) then
                     Result (L) := False;
                     exit Each_Range;
                  end if;
               end loop;
            end loop Each_Range;
         end if;
      end loop;
      return Result;
   end Supported;

   function Locale return String is
     (if Env ("LC_ALL") /= "" then Env ("LC_ALL") elsif Env ("LC_CTYPE") /= "" then Env ("LC_CTYPE")
      else Env ("LANG"));

   function Default_Language return String is
     (if Normal (Locale) in "" | "posix" then "c" else Normal (Locale));

   --  A tag as FcLangNormalize has it: with its territory when the table
   --  knows the pair, else the language alone; English for C and POSIX.
   function Fontconfig_Tag (Tag : String) return String is
      T : constant String := Normal (Tag);
   begin
      if T in "" | "c" | "posix" then
         return "en";
      elsif Find (T) /= No_Language or else T in "zh-sg" | "zh-mo" then
         return T;
      end if;
      return Base (T);
   end Fontconfig_Tag;

   function Configured_Languages return String is
      Listed : constant String := Env ("FC_LANG");
   begin
      if Listed = "" then
         return Fontconfig_Tag (Locale);
      end if;
      declare
         Result : String (1 .. Listed'Length);
         Last   : Natural := 0;
         First  : Positive := Listed'First;
      begin
         for I in Listed'Range loop
            if Listed (I) = ':' or else I = Listed'Last then
               declare
                  Tag : constant String := Fontconfig_Tag (Listed (First .. (if Listed (I) = ':' then I - 1 else I)));
               begin
                  if Tag /= "" and then Last + Tag'Length + 1 <= Result'Length then
                     if Last > 0 then
                        Last := Last + 1;
                        Result (Last) := ':';
                     end if;
                     Result (Last + 1 .. Last + Tag'Length) := Tag;
                     Last := Last + Tag'Length;
                  end if;
               end;
               First := I + 1;
            end if;
         end loop;
         return (if Last = 0 then "en" else Result (1 .. Last));
      end;
   end Configured_Languages;

   --  The language Pango samples a script with ("" for Han, which Chinese,
   --  Japanese and Korean share: its text stays in the user's language).
   function Sample (S : Script) return String is
     (case S is
         when Latin      => "en",
         when Greek      => "el",
         when Cyrillic   => "ru",
         when Armenian   => "hy",
         when Hebrew     => "he",
         when Arabic     => "ar",
         when Syriac     => "syr",
         when Thaana     => "dv",
         when Nko        => "nqo",
         when Devanagari => "hi",
         when Bengali    => "bn",
         when Gurmukhi   => "pa",
         when Gujarati   => "gu",
         when Oriya      => "or",
         when Tamil      => "ta",
         when Telugu     => "te",
         when Kannada    => "kn",
         when Malayalam  => "ml",
         when Sinhala    => "si",
         when Thai       => "th",
         when Lao        => "lo",
         when Tibetan    => "bo",
         when Myanmar    => "my",
         when Georgian   => "ka",
         when Hangul     => "ko",
         when Ethiopic   => "am",
         when Khmer      => "km",
         when Mongolian  => "mn",
         when Hiragana | Katakana => "ja",
         when Bopomofo   => "zh-tw",
         when others     => "");

   --  Whether a language is written in a script, as Pango's table has it
   --  (a language it does not know may be written in any).
   function Includes (Tag : String; S : Script) return Boolean is
      B : constant String := Base (Tag);
   begin
      if B = "ja" then
         return S in Han | Hiragana | Katakana;
      elsif B = "zh" then
         return S in Han | Bopomofo;
      elsif B = "ko" then
         return S in Hangul | Han;
      elsif B = "mn" then
         return S in Mongolian | Cyrillic;
      elsif B in "ru" | "uk" | "bg" | "sr" | "be" | "mk" | "kk" | "ky" | "tg" then
         return S = Cyrillic;
      elsif B in "fa" | "ur" | "ps" then
         return S = Arabic;
      elsif B in "mr" | "ne" | "sa" then
         return S = Devanagari;
      elsif B = "yi" then
         return S = Hebrew;
      end if;
      for T in Script loop
         if Sample (T) /= "" and then Base (Sample (T)) = B then
            return S = T;
         end if;
      end loop;
      --  The languages of the table not sampled are written in Latin.
      if Find (B) /= No_Language then
         return S = Latin;
      end if;
      return True;
   end Includes;

   function Run_Language (Code : Natural) return String is
      S         : constant Script := Script_Of (Code);
      User      : constant String := Default_Language;
      Preferred : constant String :=
        (if Env ("PANGO_LANGUAGE") /= "" then Env ("PANGO_LANGUAGE") else Env ("LANGUAGE"));
      First     : Positive := Preferred'First;
   begin
      if S in Common | Inherited | Other | Unknown or else Includes (User, S) then
         return User;
      end if;
      for I in Preferred'Range loop
         if Preferred (I) in ':' | ';' | ',' | ' ' or else I = Preferred'Last then
            declare
               Tag : constant String :=
                 Normal (Preferred (First .. (if Preferred (I) in ':' | ';' | ',' | ' ' then I - 1 else I)));
            begin
               if Tag /= "" and then Find (Base (Tag)) /= No_Language and then Includes (Tag, S) then
                  return Tag;
               end if;
            end;
            First := I + 1;
         end if;
      end loop;
      return (if Sample (S) /= "" then Sample (S) else User);
   end Run_Language;

end Imagelib.Codecs.SVG.Languages;
