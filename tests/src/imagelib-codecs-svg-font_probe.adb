with Ada.Strings.Unbounded;

with Imagelib.Codecs.SVG.Font_Config;
with Imagelib.Codecs.SVG.Fonts;

package body Imagelib.Codecs.SVG.Font_Probe is

   use Ada.Strings.Unbounded;
   use Imagelib.Codecs.SVG.Font_Config;

   function Loaded (File : String) return Configuration is
   begin
      return Config : Configuration do
         Load (Config, File);
      end return;
   end Loaded;

   --  The comma-separated items of a list, appended to a value list.
   procedure Add (List : String; Into : in out Value_Vectors.Vector; Strong_First : Boolean) is
      First : Positive := List'First;
   begin
      for I in List'Range loop
         if List (I) = ',' or else I = List'Last then
            declare
               Item : constant String := List (First .. (if List (I) = ',' then I - 1 else I));
            begin
               if Item /= "" then
                  Into.Append (Value'(To_Unbounded_String (Item), Strong_First or else Into.Is_Empty));
               end if;
            end;
            First := I + 1;
         end if;
      end loop;
   end Add;

   function Substituted (File : String; Families : String; Languages : String) return String is
      P      : Pattern;
      Result : Unbounded_String;
   begin
      Add (Families, P.Families, True);
      Add (Languages, P.Languages, False);
      Substitute (Loaded (File), P);
      for V of P.Families loop
         if Length (Result) > 0 then
            Append (Result, ",");
         end if;
         Append (Result, To_String (V.Text) & (if V.Strong then "(s)" else "(w)"));
      end loop;
      return To_String (Result);
   end Substituted;

   function Lines (List : String_Vectors.Vector) return String is
      Result : Unbounded_String;
   begin
      for Item of List loop
         Append (Result, Item & ASCII.LF);
      end loop;
      return To_String (Result);
   end Lines;

   function Directories (File : String) return String is (Lines (Font_Config.Directories (Loaded (File))));

   function Files (File : String) return String is (Lines (Font_Config.Files (Loaded (File))));

   function Rule_Count (File : String) return Natural is (Font_Config.Rule_Count (Loaded (File)));

   function Found (File : String) return Boolean is (Font_Config.Found (Loaded (File)));

   function Candidates (Families : String; Weight : Positive; Italic : Boolean; Language : String; Count : Positive)
      return String is (Fonts.Candidates (Families, Weight, Italic, Language, Count));

end Imagelib.Codecs.SVG.Font_Probe;
