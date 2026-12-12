with Ada.Characters.Handling;
with Ada.Containers.Generic_Array_Sort;
with Ada.Directories;
with Ada.Environment_Variables;
with Ada.Streams.Stream_IO;
with Ada.Strings.Fixed;

with Imagelib.Codecs.SVG.XML;

package body Imagelib.Codecs.SVG.Font_Config is

   --  The most entries of an included directory looked at.
   Max_Directory_Entries : constant := 4_096;

   --  The directory fontconfig is built to read its configuration from.
   System_Directory : constant String := "/etc/fonts";

   function Env (Name : String) return String is
     (if Ada.Environment_Variables.Exists (Name) then Ada.Environment_Variables.Value (Name) else "");

   function Is_Space (C : Character) return Boolean is
     (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR);

   function Trim (S : String) return String is
      First : Positive := S'First;
      Last  : Natural := S'Last;
   begin
      while First <= Last and then Is_Space (S (First)) loop
         First := First + 1;
      end loop;
      while Last >= First and then Is_Space (S (Last)) loop
         Last := Last - 1;
      end loop;
      return S (First .. Last);
   end Trim;

   function Is_Absolute (Path : String) return Boolean is
     (Path'Length > 0
      and then (Path (Path'First) in '/' | '\'
                or else (Path'Length > 2 and then Path (Path'First + 1) = ':'
                         and then Path (Path'First + 2) in '/' | '\')));

   function Join (Directory, Name : String) return String is
     (if Directory = "" then Name
      elsif Directory (Directory'Last) in '/' | '\' then Directory & Name
      else Directory & "/" & Name);

   --  A directory without a separator at its end (but "/" itself).
   function Without_Slash (Path : String) return String is
     (if Path'Length > 1 and then Path (Path'Last) in '/' | '\' then Without_Slash (Path (Path'First .. Path'Last - 1))
      else Path);

   function Home return String is (Env ("HOME"));

   --  "~" and "~/..." as the home directory; "" when there is none.
   function Expand_Home (Path : String) return String is
   begin
      if Path'Length > 0 and then Path (Path'First) = '~' then
         if Home = "" then
            return "";
         elsif Path'Length = 1 then
            return Home;
         elsif Path (Path'First + 1) in '/' | '\' then
            return Join (Home, Path (Path'First + 2 .. Path'Last));
         end if;
      end if;
      return Path;
   end Expand_Home;

   --  The XDG base directory a variable names, or its default under home.
   function XDG (Variable, Default : String) return String is
     (if Env (Variable) /= "" and then Is_Absolute (Env (Variable)) then Env (Variable)
      elsif Home /= "" then Join (Home, Default)
      else "");

   --  The directories a relative configuration file name is looked for in:
   --  FONTCONFIG_PATH's, then the system's.
   function Search_Path return String_Vectors.Vector is
      Result : String_Vectors.Vector;
      Path   : constant String := Env ("FONTCONFIG_PATH");
      First  : Positive := Path'First;
   begin
      for I in Path'Range loop
         if Path (I) = ':' or else I = Path'Last then
            declare
               Part : constant String := Path (First .. (if Path (I) = ':' then I - 1 else I));
            begin
               if Part /= "" then
                  Result.Append (Expand_Home (Part));
               end if;
            end;
            First := I + 1;
         end if;
      end loop;
      Result.Append (System_Directory);
      return Result;
   end Search_Path;

   function Exists (Path : String) return Boolean is
   begin
      return Path /= "" and then Ada.Directories.Exists (Path);
   exception
      when others =>
         return False;
   end Exists;

   function Main_File return String is
      Named : constant String := Env ("FONTCONFIG_FILE");
      Name  : constant String := (if Named /= "" then Named else "fonts.conf");
   begin
      if Is_Absolute (Name) or else (Name'Length > 0 and then Name (Name'First) = '~') then
         return (if Exists (Expand_Home (Name)) then Expand_Home (Name) else "");
      end if;
      for Directory of Search_Path loop
         if Exists (Join (Directory, Name)) then
            return Join (Directory, Name);
         end if;
      end loop;
      return "";
   end Main_File;

   function Found (Config : Configuration) return Boolean is (Config.Found);

   function Files (Config : Configuration) return String_Vectors.Vector is (Config.Read);

   function Directories (Config : Configuration) return String_Vectors.Vector is (Config.Dirs);

   function Rule_Count (Config : Configuration) return Natural is (Natural (Config.Rules.Length));

   ---------------------------------------------------------------------------
   --  Reading
   ---------------------------------------------------------------------------

   --  A file's text, or "" with Ok False when it cannot be read or is too
   --  large.
   function Read_File (Path : String; Ok : out Boolean) return String is
      use Ada.Streams.Stream_IO;
      File : File_Type;
   begin
      Ok := False;
      Open (File, In_File, Path);
      if Size (File) > Max_File_Size then
         Close (File);
         return "";
      end if;
      declare
         Length : constant Natural := Natural (Size (File));
         Text   : String (1 .. Length);
      begin
         String'Read (Stream (File), Text);
         Close (File);
         Ok := True;
         return Text;
      end;
   exception
      when others =>
         if Is_Open (File) then
            Close (File);
         end if;
         Ok := False;
         return "";
   end Read_File;

   function Is_True (Text : String) return Boolean is
     (Text'Length > 0 and then (Text (Text'First) in 't' | 'T' | 'y' | 'Y' | '1'
                                or else Ada.Characters.Handling.To_Lower (Text) = "on"));

   procedure Read
     (Config : in out Configuration; Text : String; Directory : String; Name : String; Depth : Natural;
      Seen   : in out String_Vectors.Vector);

   --  Read a configuration file, or each *.conf file of a directory whose
   --  name starts with a digit, in name order.
   procedure Include
     (Config : in out Configuration; Path : String; Depth : Natural; Seen : in out String_Vectors.Vector)
   is
      use Ada.Directories;
      Full : constant String := (if Exists (Path) then Without_Slash (Full_Name (Path)) else "");
   begin
      if Full = "" or else Depth > Max_Depth or else Natural (Config.Read.Length) >= Max_Files
        or else Seen.Contains (Full) or else Natural (Seen.Length) >= 2 * Max_Files
      then
         return;
      end if;
      Seen.Append (Full);
      if Kind (Full) = Directory then
         declare
            type Name_Array is array (Positive range <>) of Unbounded_String;
            procedure Sort is new Ada.Containers.Generic_Array_Sort (Positive, Unbounded_String, Name_Array);
            Names  : Name_Array (1 .. Max_Directory_Entries);
            Count  : Natural := 0;
            Search : Search_Type;
            Item   : Directory_Entry_Type;
         begin
            Start_Search (Search, Full, "", [Ordinary_File => True, others => False]);
            while More_Entries (Search) and then Count < Names'Last loop
               Get_Next_Entry (Search, Item);
               declare
                  Name : constant String := Simple_Name (Item);
               begin
                  if Name'Length > 5 and then Name (Name'First) in '0' .. '9'
                    and then Name (Name'Last - 4 .. Name'Last) = ".conf"
                  then
                     Count := Count + 1;
                     Names (Count) := To_Unbounded_String (Name);
                  end if;
               end;
            end loop;
            End_Search (Search);
            Sort (Names (1 .. Count));
            for I in 1 .. Count loop
               Include (Config, Join (Full, To_String (Names (I))), Depth + 1, Seen);
            end loop;
         end;
      elsif Kind (Full) = Ordinary_File then
         declare
            Ok   : Boolean;
            Text : constant String := Read_File (Full, Ok);
         begin
            if Ok then
               Read (Config, Text, Containing_Directory (Full), Full, Depth, Seen);
            end if;
         end;
      end if;
   exception
      when others =>
         null;
   end Include;

   procedure Read
     (Config : in out Configuration; Text : String; Directory : String; Name : String; Depth : Natural;
      Seen   : in out String_Vectors.Vector)
   is
      use XML;
      Doc : Document;
      Ok  : Boolean;

      --  The text of an element's string-like content, trimmed.
      function Content (N : Node_Id) return String is (Trim (XML.Text (Doc, N)));

      --  The values of an element's children named Child, or Ok False when
      --  it has any other element.
      procedure Strings_Of (N : Node_Id; Child : String; Into : out String_Vectors.Vector; Ok : out Boolean) is
         C : Node_Id := First_Child (Doc, N);
      begin
         Into.Clear;
         Ok := True;
         while C /= No_Node loop
            if XML.Name (Doc, C) = Child then
               if Natural (Into.Length) < Max_Values then
                  Into.Append (Content (C));
               end if;
            else
               Ok := False;
            end if;
            C := Next_Sibling (Doc, C);
         end loop;
      end Strings_Of;

      procedure Add_Rule (R : Rule) is
      begin
         if not R.Edits.Is_Empty and then Natural (Config.Rules.Length) < Max_Rules then
            Config.Rules.Append (R);
         end if;
      end Add_Rule;

      procedure Add_Directory (Path : String) is
         Clean : constant String := Without_Slash (Path);
      begin
         if Clean /= "" and then Is_Absolute (Clean) and then not Config.Dirs.Contains (Clean)
           and then Natural (Config.Dirs.Length) < Max_Directories
         then
            Config.Dirs.Append (Clean);
         end if;
      end Add_Directory;

      procedure Read_Dir (N : Node_Id) is
         Prefix : constant String := Get (Doc, N, "prefix");
         Path   : constant String := Content (N);
      begin
         if Path = "" then
            return;
         elsif Prefix = "xdg" then
            if XDG ("XDG_DATA_HOME", ".local/share") /= "" then
               Add_Directory (Join (XDG ("XDG_DATA_HOME", ".local/share"), Path));
            end if;
         elsif Path (Path'First) = '~' then
            Add_Directory (Expand_Home (Path));
         elsif Is_Absolute (Path) then
            Add_Directory (Path);
         elsif Prefix = "relative" then
            Add_Directory (Join (Directory, Path));
         else
            Add_Directory (Join (Ada.Directories.Current_Directory, Path));
         end if;
      exception
         when others =>
            null;
      end Read_Dir;

      procedure Read_Include (N : Node_Id) is
         Prefix : constant String := Get (Doc, N, "prefix");
         Path   : constant String := Content (N);
      begin
         if Path = "" then
            return;
         elsif Prefix = "xdg" then
            if XDG ("XDG_CONFIG_HOME", ".config") /= "" then
               Include (Config, Join (XDG ("XDG_CONFIG_HOME", ".config"), Path), Depth + 1, Seen);
            end if;
         elsif Path (Path'First) = '~' then
            Include (Config, Expand_Home (Path), Depth + 1, Seen);
         elsif Is_Absolute (Path) then
            Include (Config, Path, Depth + 1, Seen);
         elsif Exists (Join (Directory, Path)) then
            Include (Config, Join (Directory, Path), Depth + 1, Seen);
         else
            for Search of Search_Path loop
               if Exists (Join (Search, Path)) then
                  Include (Config, Join (Search, Path), Depth + 1, Seen);
                  return;
               end if;
            end loop;
         end if;
      end Read_Include;

      --  alias: a test of the family, and prefer, accept and default as
      --  prepend, append and append_last edits.
      procedure Read_Alias (N : Node_Id) is
         Binding : constant String := Get (Doc, N, "binding");
         R       : Rule;
         C       : Node_Id := First_Child (Doc, N);
         Kept    : Boolean;
      begin
         while C /= No_Node loop
            declare
               Element : constant String := XML.Name (Doc, C);
               E       : Edit;
            begin
               if Element = "family" and then R.Tests.Is_Empty then
                  R.Tests.Append (Test'(Text => To_Unbounded_String (Content (C)), others => <>));
               elsif Element in "prefer" | "accept" | "default" then
                  E.Mode := (if Element = "prefer" then Prepend elsif Element = "accept" then Append else Append_Last);
                  E.Binding := (if Binding = "strong" then Strong elsif Binding = "same" then Same else Weak);
                  Strings_Of (C, "family", E.Values, Kept);
                  if not E.Values.Is_Empty then
                     R.Edits.Append (E);
                  end if;
               end if;
            end;
            C := Next_Sibling (Doc, C);
         end loop;
         if not R.Tests.Is_Empty then
            Add_Rule (R);
         end if;
      end Read_Alias;

      function Object_Of (Name : String; Known : out Boolean) return Object_Kind is
      begin
         Known := Name in "family" | "lang";
         return (if Name = "lang" then Language else Family);
      end Object_Of;

      --  match target="pattern": tests of the family and language, edits
      --  of them with strings.
      procedure Read_Match (N : Node_Id) is
         R      : Rule;
         C      : Node_Id := First_Child (Doc, N);
         Usable : Boolean := Get (Doc, N, "target") in "" | "pattern";
      begin
         while Usable and then C /= No_Node loop
            declare
               Element : constant String := XML.Name (Doc, C);
               Known   : Boolean;
            begin
               if Element = "test" then
                  declare
                     T       : Test;
                     Qual    : constant String := Get (Doc, C, "qual");
                     Compare : constant String := Get (Doc, C, "compare");
                     Values  : String_Vectors.Vector;
                     Plain   : Boolean;
                  begin
                     T.Object := Object_Of (Get (Doc, C, "name"), Known);
                     Strings_Of (C, "string", Values, Plain);
                     Usable := Known and then Plain and then Natural (Values.Length) = 1
                       and then Get (Doc, C, "target") in "" | "pattern"
                       and then Qual in "" | "any" | "all" | "first" | "not_first"
                       and then Compare in "" | "eq" | "not_eq" | "contains" | "not_contains";
                     if Usable then
                        T.Qual := (if Qual = "all" then All_Values elsif Qual = "first" then First
                                   elsif Qual = "not_first" then Not_First else Any);
                        T.Compare := (if Compare = "not_eq" then Not_Equal elsif Compare = "contains" then Contains
                                      elsif Compare = "not_contains" then Not_Contains else Equal);
                        T.Ignore_Blanks := Is_True (Get (Doc, C, "ignore-blanks"));
                        T.Text := To_Unbounded_String (Values.First_Element);
                        R.Tests.Append (T);
                     end if;
                  end;
               elsif Element = "edit" then
                  declare
                     E       : Edit;
                     Mode    : constant String := Get (Doc, C, "mode");
                     Binding : constant String := Get (Doc, C, "binding");
                     Plain   : Boolean;
                  begin
                     E.Object := Object_Of (Get (Doc, C, "name"), Known);
                     Strings_Of (C, "string", E.Values, Plain);
                     if Known and then Plain
                       and then Mode in "" | "assign" | "assign_replace" | "prepend" | "prepend_first" | "append"
                                      | "append_last" | "delete" | "delete_all"
                     then
                        E.Mode :=
                          (if Mode = "assign_replace" then Assign_Replace elsif Mode = "prepend" then Prepend
                           elsif Mode = "prepend_first" then Prepend_First elsif Mode = "append" then Append
                           elsif Mode = "append_last" then Append_Last elsif Mode = "delete" then Delete
                           elsif Mode = "delete_all" then Delete_All else Assign);
                        E.Binding := (if Binding = "strong" then Strong elsif Binding = "same" then Same else Weak);
                        R.Edits.Append (E);
                     end if;
                  end;
               end if;
            end;
            C := Next_Sibling (Doc, C);
         end loop;
         if Usable then
            Add_Rule (R);
         end if;
      end Read_Match;

      Root_Node : Node_Id;
      C         : Node_Id;
   begin
      Parse (Text, Doc, Ok, All_Text => True);
      Root_Node := (if Ok then Root (Doc) else No_Node);
      if Root_Node = No_Node or else XML.Name (Doc, Root_Node) /= "fontconfig" then
         return;
      end if;
      Config.Read.Append (Name);
      if Natural (Config.Read.Length) = 1 then
         Config.Found := True;
      end if;
      C := First_Child (Doc, Root_Node);
      while C /= No_Node loop
         declare
            Element : constant String := XML.Name (Doc, C);
         begin
            if Element = "dir" then
               Read_Dir (C);
            elsif Element = "reset-dirs" then
               Config.Dirs.Clear;
            elsif Element = "include" then
               Read_Include (C);
            elsif Element = "alias" then
               Read_Alias (C);
            elsif Element = "match" then
               Read_Match (C);
            end if;
         end;
         C := Next_Sibling (Doc, C);
      end loop;
   end Read;

   procedure Load (Config : out Configuration; File : String) is
      Seen : String_Vectors.Vector;
   begin
      Config := (others => <>);
      Include (Config, File, 0, Seen);
   exception
      when others =>
         null;
   end Load;

   procedure Load_Text (Config : out Configuration; Text : String; Directory : String) is
      Seen : String_Vectors.Vector;
   begin
      Config := (others => <>);
      Read (Config, Text, Directory, "", 0, Seen);
   exception
      when others =>
         null;
   end Load_Text;

   --  The rules of the built-in configuration: generic family synonyms,
   --  metric aliases, the generic family of well-known families, sans-serif
   --  for the rest, the generic families' fonts, and fonts made for a few
   --  languages put first for them (serif ones for serif).
   Built_In_Rules : constant String :=
     "<match><test name=""family""><string>sans</string></test><edit name=""family"" mode=""assign"" binding=""sa"
     & "me""><string>sans-serif</string></edit></match><match><test name=""family""><string>system-ui</string><"
     & "/test><edit name=""family"" mode=""assign"" binding=""same""><string>sans-serif</string></edit></match><ma"
     & "tch><test name=""family""><string>cursive</string></test><edit name=""family"" mode=""assign"" binding=""sa"
     & "me""><string>sans-serif</string></edit></match><match><test name=""family""><string>fantasy</string></t"
     & "est><edit name=""family"" mode=""assign"" binding=""same""><string>sans-serif</string></edit></match><matc"
     & "h><test name=""family""><string>mono</string></test><edit name=""family"" mode=""assign"" binding=""same""><"
     & "string>monospace</string></edit></match><alias binding=""same""><family>Arial</family><accept><family>"
     & "Liberation Sans</family><family>Arimo</family><family>Nimbus Sans</family></accept></alias><alias bi"
     & "nding=""same""><family>Helvetica</family><accept><family>Nimbus Sans</family><family>Nimbus Sans L</fa"
     & "mily><family>Liberation Sans</family><family>Arimo</family></accept></alias><alias binding=""same""><f"
     & "amily>Times New Roman</family><accept><family>Liberation Serif</family><family>Tinos</family><family"
     & ">Nimbus Roman</family></accept></alias><alias binding=""same""><family>Times</family><accept><family>N"
     & "imbus Roman</family><family>Nimbus Roman No9 L</family><family>Liberation Serif</family><family>Tino"
     & "s</family></accept></alias><alias binding=""same""><family>Courier New</family><accept><family>Liberat"
     & "ion Mono</family><family>Cousine</family><family>Nimbus Mono PS</family></accept></alias><alias bind"
     & "ing=""same""><family>Courier</family><accept><family>Nimbus Mono PS</family><family>Nimbus Mono L</fam"
     & "ily><family>Liberation Mono</family><family>Cousine</family></accept></alias><alias binding=""same""><"
     & "family>Bitstream Vera Sans</family><accept><family>DejaVu Sans</family></accept></alias><alias bindi"
     & "ng=""same""><family>Bitstream Vera Serif</family><accept><family>DejaVu Serif</family></accept></alias"
     & "><alias binding=""same""><family>Bitstream Vera Sans Mono</family><accept><family>DejaVu Sans Mono</fa"
     & "mily></accept></alias><alias binding=""same""><family>Calibri</family><accept><family>Carlito</family>"
     & "</accept></alias><alias binding=""same""><family>Cambria</family><accept><family>Caladea</family></acc"
     & "ept></alias><alias><family>DejaVu Serif</family><default><family>serif</family></default></alias><al"
     & "ias><family>Times New Roman</family><default><family>serif</family></default></alias><alias><family>"
     & "Liberation Serif</family><default><family>serif</family></default></alias><alias><family>Tinos</fami"
     & "ly><default><family>serif</family></default></alias><alias><family>Nimbus Roman</family><default><fa"
     & "mily>serif</family></default></alias><alias><family>Nimbus Roman No9 L</family><default><family>seri"
     & "f</family></default></alias><alias><family>Times</family><default><family>serif</family></default></"
     & "alias><alias><family>Georgia</family><default><family>serif</family></default></alias><alias><family"
     & ">Droid Serif</family><default><family>serif</family></default></alias><alias><family>FreeSerif</fami"
     & "ly><default><family>serif</family></default></alias><alias><family>Bitstream Vera Serif</family><def"
     & "ault><family>serif</family></default></alias><alias><family>C059</family><default><family>serif</fam"
     & "ily></default></alias><alias><family>P052</family><default><family>serif</family></default></alias><"
     & "alias><family>URW Bookman</family><default><family>serif</family></default></alias><alias><family>Ce"
     & "ntury Schoolbook</family><default><family>serif</family></default></alias><alias><family>Palatino</f"
     & "amily><default><family>serif</family></default></alias><alias><family>Bookman</family><default><fami"
     & "ly>serif</family></default></alias><alias><family>Garamond</family><default><family>serif</family></"
     & "default></alias><alias><family>Cambria</family><default><family>serif</family></default></alias><ali"
     & "as><family>Caladea</family><default><family>serif</family></default></alias><alias><family>DejaVu Sa"
     & "ns Mono</family><default><family>monospace</family></default></alias><alias><family>Noto Sans Mono</"
     & "family><default><family>monospace</family></default></alias><alias><family>Noto Mono</family><defaul"
     & "t><family>monospace</family></default></alias><alias><family>Liberation Mono</family><default><famil"
     & "y>monospace</family></default></alias><alias><family>Cousine</family><default><family>monospace</fam"
     & "ily></default></alias><alias><family>Nimbus Mono PS</family><default><family>monospace</family></def"
     & "ault></alias><alias><family>Courier New</family><default><family>monospace</family></default></alias"
     & "><alias><family>Courier</family><default><family>monospace</family></default></alias><alias><family>"
     & "Consolas</family><default><family>monospace</family></default></alias><alias><family>Menlo</family><"
     & "default><family>monospace</family></default></alias><alias><family>Ubuntu Mono</family><default><fam"
     & "ily>monospace</family></default></alias><alias><family>Droid Sans Mono</family><default><family>mono"
     & "space</family></default></alias><alias><family>FreeMono</family><default><family>monospace</family><"
     & "/default></alias><match><test qual=""all"" name=""family"" compare=""not_eq""><string>sans-serif</string><"
     & "/test><test qual=""all"" name=""family"" compare=""not_eq""><string>serif</string></test><test qual=""all"" "
     & "name=""family"" compare=""not_eq""><string>monospace</string></test><edit name=""family"" mode=""append_las"
     & "t""><string>sans-serif</string></edit></match><alias><family>sans-serif</family><prefer><family>Noto "
     & "Sans</family><family>Noto Sans Math</family><family>Noto Sans Symbols</family><family>Noto Sans Symb"
     & "ols2</family><family>DejaVu Sans</family><family>Verdana</family><family>Arial</family><family>Liber"
     & "ation Sans</family><family>Arimo</family><family>Nimbus Sans</family><family>Nimbus Sans L</family><"
     & "family>Helvetica</family><family>Open Sans</family><family>Cantarell</family><family>Ubuntu</family>"
     & "<family>Droid Sans</family><family>Segoe UI</family><family>FreeSans</family><family>Noto Sans CJK J"
     & "P</family><family>Noto Sans CJK SC</family><family>Noto Sans CJK TC</family><family>Noto Sans CJK KR"
     & "</family><family>Source Han Sans</family><family>Droid Sans Fallback</family><family>WenQuanYi Zen H"
     & "ei</family></prefer></alias><alias><family>serif</family><prefer><family>Noto Serif</family><family>"
     & "DejaVu Serif</family><family>Times New Roman</family><family>Liberation Serif</family><family>Tinos<"
     & "/family><family>Nimbus Roman</family><family>Nimbus Roman No9 L</family><family>Times</family><famil"
     & "y>Georgia</family><family>Droid Serif</family><family>FreeSerif</family><family>Noto Serif CJK JP</f"
     & "amily><family>Noto Serif CJK SC</family><family>Noto Serif CJK TC</family><family>Noto Serif CJK KR<"
     & "/family><family>Source Han Serif</family><family>Noto Sans CJK JP</family><family>Noto Sans CJK SC</"
     & "family><family>Noto Sans CJK TC</family><family>Noto Sans CJK KR</family><family>Source Han Sans</fa"
     & "mily><family>Droid Sans Fallback</family><family>WenQuanYi Zen Hei</family></prefer></alias><alias><"
     & "family>monospace</family><prefer><family>DejaVu Sans Mono</family><family>Noto Sans Mono</family><fa"
     & "mily>Noto Mono</family><family>Liberation Mono</family><family>Cousine</family><family>Nimbus Mono P"
     & "S</family><family>Courier New</family><family>Courier</family><family>Consolas</family><family>Menlo"
     & "</family><family>Ubuntu Mono</family><family>Droid Sans Mono</family><family>FreeMono</family></pref"
     & "er></alias><match><test name=""lang""><string>ar</string></test><edit name=""family"" mode=""prepend_firs"
     & "t""><string>Noto Sans Arabic UI</string><string>Noto Sans Arabic</string><string>Noto Naskh Arabic UI"
     & "</string><string>Noto Naskh Arabic</string><string>Noto Kufi Arabic</string><string>DejaVu Sans</str"
     & "ing><string>KacstOne</string><string>KacstBook</string><string>Amiri</string><string>Scheherazade</s"
     & "tring><string>FreeSerif</string></edit></match><match><test name=""lang""><string>he</string></test><e"
     & "dit name=""family"" mode=""prepend_first""><string>Noto Sans Hebrew</string><string>Noto Serif Hebrew</s"
     & "tring><string>DejaVu Sans</string><string>FreeSans</string><string>Culmus</string></edit></match><ma"
     & "tch><test name=""lang""><string>hi</string></test><edit name=""family"" mode=""prepend_first""><string>Not"
     & "o Sans Devanagari</string><string>Lohit Devanagari</string><string>FreeSans</string></edit></match><"
     & "match><test name=""lang""><string>th</string></test><edit name=""family"" mode=""prepend_first""><string>N"
     & "oto Sans Thai</string><string>Noto Sans Thai UI</string><string>TlwgTypist</string><string>FreeSerif"
     & "</string></edit></match><match><test name=""lang""><string>ja</string></test><edit name=""family"" mode="
     & """prepend_first""><string>Noto Sans CJK JP</string><string>Noto Sans CJK SC</string><string>Noto Sans "
     & "CJK TC</string><string>Noto Sans CJK KR</string><string>Source Han Sans</string><string>Droid Sans F"
     & "allback</string><string>WenQuanYi Zen Hei</string></edit></match><match><test name=""lang""><string>zh"
     & "-cn</string></test><edit name=""family"" mode=""prepend_first""><string>Noto Sans CJK SC</string><string"
     & ">Noto Sans CJK JP</string><string>Noto Sans CJK TC</string><string>Source Han Sans</string><string>D"
     & "roid Sans Fallback</string><string>WenQuanYi Zen Hei</string><string>WenQuanYi Micro Hei</string></e"
     & "dit></match><match><test name=""lang""><string>zh-tw</string></test><edit name=""family"" mode=""prepend_"
     & "first""><string>Noto Sans CJK TC</string><string>Noto Sans CJK JP</string><string>Noto Sans CJK SC</s"
     & "tring><string>Source Han Sans</string><string>Droid Sans Fallback</string><string>WenQuanYi Zen Hei<"
     & "/string></edit></match><match><test name=""lang""><string>ko</string></test><edit name=""family"" mode="""
     & "prepend_first""><string>Noto Sans CJK KR</string><string>Noto Sans CJK JP</string><string>Source Han "
     & "Sans</string><string>Droid Sans Fallback</string><string>WenQuanYi Zen Hei</string></edit></match><m"
     & "atch><test name=""lang""><string>ar</string></test><test name=""family""><string>serif</string></test><e"
     & "dit name=""family"" mode=""prepend_first""><string>Noto Naskh Arabic UI</string><string>Noto Naskh Arabi"
     & "c</string><string>Noto Serif Arabic</string></edit></match><match><test name=""lang""><string>he</stri"
     & "ng></test><test name=""family""><string>serif</string></test><edit name=""family"" mode=""prepend_first"">"
     & "<string>Noto Serif Hebrew</string></edit></match><match><test name=""lang""><string>ja</string></test>"
     & "<test name=""family""><string>serif</string></test><edit name=""family"" mode=""prepend_first""><string>No"
     & "to Serif CJK JP</string><string>Noto Serif CJK SC</string><string>Source Han Serif</string></edit></"
     & "match><match><test name=""lang""><string>zh-cn</string></test><test name=""family""><string>serif</strin"
     & "g></test><edit name=""family"" mode=""prepend_first""><string>Noto Serif CJK SC</string><string>Noto Ser"
     & "if CJK JP</string><string>Source Han Serif</string></edit></match><match><test name=""lang""><string>z"
     & "h-tw</string></test><test name=""family""><string>serif</string></test><edit name=""family"" mode=""prepe"
     & "nd_first""><string>Noto Serif CJK TC</string><string>Noto Serif CJK JP</string><string>Source Han Ser"
     & "if</string></edit></match><match><test name=""lang""><string>ko</string></test><test name=""family""><st"
     & "ring>serif</string></test><edit name=""family"" mode=""prepend_first""><string>Noto Serif CJK KR</string"
     & "><string>Noto Serif CJK JP</string><string>Source Han Serif</string></edit></match>";

   procedure Load_Built_In (Config : out Configuration) is
      Windows : constant String := Env ("WINDIR");
      Dirs    : constant String :=
        "<dir prefix=""xdg"">fonts</dir><dir>~/.fonts</dir><dir>~/Library/Fonts</dir><dir>/usr/share/fonts</dir>"
        & "<dir>/usr/local/share/fonts</dir><dir>/System/Library/Fonts</dir><dir>/Library/Fonts</dir>"
        & (if Windows /= "" then "<dir>" & Windows & "\Fonts</dir>" else "");
   begin
      Load_Text (Config, "<fontconfig>" & Dirs & Built_In_Rules & "</fontconfig>", "");
      Config.Found := False;
      Config.Read.Clear;
   end Load_Built_In;

   ---------------------------------------------------------------------------
   --  Substitution
   ---------------------------------------------------------------------------

   --  Lower case, and without blanks when asked.
   function Folded (S : String; Blanks : Boolean) return String is
      Result : String (1 .. S'Length);
      Last   : Natural := 0;
   begin
      for C of S loop
         if not Blanks or else not Is_Space (C) then
            Last := Last + 1;
            Result (Last) := Ada.Characters.Handling.To_Lower (C);
         end if;
      end loop;
      return Result (1 .. Last);
   end Folded;

   function Matches (V : Value; T : Test) return Boolean is
      A : constant String := Folded (To_String (V.Text), T.Ignore_Blanks);
      B : constant String := Folded (To_String (T.Text), T.Ignore_Blanks);
   begin
      case T.Compare is
         when Equal =>
            return A = B;
         when Not_Equal =>
            return A /= B;
         when Contains =>
            return B = "" or else Ada.Strings.Fixed.Index (A, B) > 0;
         when Not_Contains =>
            return not (B = "" or else Ada.Strings.Fixed.Index (A, B) > 0);
      end case;
   end Matches;

   --  The value a test matches in a list, as FcConfigMatchValueList finds
   --  it: 0 when the test fails. A test with qualifier all on an empty
   --  list holds, with no value matched (Holds True, the result 0).
   function Match (L : Value_Vectors.Vector; T : Test; Holds : out Boolean) return Natural is
   begin
      Holds := False;
      if L.Is_Empty then
         Holds := T.Qual = All_Values;
         return 0;
      end if;
      case T.Qual is
         when Any =>
            for I in 1 .. L.Last_Index loop
               if Matches (L (I), T) then
                  Holds := True;
                  return I;
               end if;
            end loop;
         when All_Values =>
            for I in 1 .. L.Last_Index loop
               if not Matches (L (I), T) then
                  return 0;
               end if;
            end loop;
            Holds := True;
            return 1;
         when First =>
            if Matches (L (1), T) then
               Holds := True;
               return 1;
            end if;
         when Not_First =>
            for I in 2 .. L.Last_Index loop
               if Matches (L (I), T) then
                  Holds := True;
                  return I;
               end if;
            end loop;
      end case;
      return 0;
   end Match;

   --  Apply an edit to a list, at the value its test matched (Position, 0
   --  for none), as FcConfigSubstituteWithPat does.
   procedure Apply (L : in out Value_Vectors.Vector; Position : in out Natural; E : Edit) is
      --  The values bound as the edit says, "same" as the value matched
      --  when they go beside it, weak otherwise.
      function Bound (At_Match : Boolean) return Value_Vectors.Vector is
         Is_Strong : constant Boolean :=
           (case E.Binding is
               when Strong => True,
               when Weak   => False,
               when Same   => At_Match and then Position > 0 and then L (Position).Strong);
         Result : Value_Vectors.Vector;
      begin
         for V of E.Values loop
            Result.Append (Value'(To_Unbounded_String (V), Is_Strong));
         end loop;
         return Result;
      end Bound;

      Count : constant Natural := Natural (E.Values.Length);
   begin
      if E.Mode not in Delete | Delete_All and then Natural (L.Length) + Count > Max_Values then
         return;
      end if;
      case E.Mode is
         when Assign =>
            if Position > 0 then
               declare
                  New_Values : constant Value_Vectors.Vector := Bound (True);
               begin
                  L.Delete (Position);
                  L.Insert (Position, New_Values);
                  Position := (if Count > 0 then Position else 0);
               end;
            else
               L := Bound (False);
            end if;
         when Assign_Replace =>
            L := Bound (False);
            Position := 0;
         when Prepend =>
            if Position > 0 then
               L.Insert (Position, Bound (True));
               Position := Position + Count;
            else
               L.Insert (1, Bound (False));
            end if;
         when Prepend_First =>
            L.Insert (1, Bound (False));
            if Position > 0 then
               Position := Position + Count;
            end if;
         when Append =>
            if Position > 0 then
               L.Insert (Position + 1, Bound (True));
            else
               L.Append (Bound (False));
            end if;
         when Append_Last =>
            L.Append (Bound (False));
         when Delete =>
            if Position > 0 then
               L.Delete (Position);
            else
               L.Clear;
            end if;
            Position := 0;
         when Delete_All =>
            L.Clear;
            Position := 0;
      end case;
   end Apply;

   procedure Substitute (Config : Configuration; P : in out Pattern) is
   begin
      for R of Config.Rules loop
         declare
            Position : array (Object_Kind) of Natural := [others => 0];
            Holds    : Boolean := True;
         begin
            for T of R.Tests loop
               Position (T.Object) :=
                 Match ((if T.Object = Family then P.Families else P.Languages), T, Holds);
               exit when not Holds;
            end loop;
            if Holds then
               for E of R.Edits loop
                  if E.Object = Family then
                     Apply (P.Families, Position (Family), E);
                  else
                     Apply (P.Languages, Position (Language), E);
                  end if;
               end loop;
            end if;
         end;
      end loop;
   end Substitute;

end Imagelib.Codecs.SVG.Font_Config;
