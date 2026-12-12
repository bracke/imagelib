with Ada.Characters.Handling;
with Ada.Strings.Fixed;

package body Imagelib.Codecs.SVG.Styles is

   use Ada.Characters.Handling;

   --  The CSS named colours, "name=rrggbb;" each.
   Named_Colors : constant String :=
     "aliceblue=f0f8ff;antiquewhite=faebd7;aqua=00ffff;aquamarine=7fffd4;azure=f0ffff;beige=f5f5dc;"
     & "bisque=ffe4c4;black=000000;blanchedalmond=ffebcd;blue=0000ff;blueviolet=8a2be2;brown=a52a2a;"
     & "burlywood=deb887;cadetblue=5f9ea0;chartreuse=7fff00;chocolate=d2691e;coral=ff7f50;"
     & "cornflowerblue=6495ed;cornsilk=fff8dc;crimson=dc143c;cyan=00ffff;darkblue=00008b;"
     & "darkcyan=008b8b;darkgoldenrod=b8860b;darkgray=a9a9a9;darkgreen=006400;darkgrey=a9a9a9;"
     & "darkkhaki=bdb76b;darkmagenta=8b008b;darkolivegreen=556b2f;darkorange=ff8c00;darkorchid=9932cc;"
     & "darkred=8b0000;darksalmon=e9967a;darkseagreen=8fbc8f;darkslateblue=483d8b;darkslategray=2f4f4f;"
     & "darkslategrey=2f4f4f;darkturquoise=00ced1;darkviolet=9400d3;deeppink=ff1493;deepskyblue=00bfff;"
     & "dimgray=696969;dimgrey=696969;dodgerblue=1e90ff;firebrick=b22222;floralwhite=fffaf0;"
     & "forestgreen=228b22;fuchsia=ff00ff;gainsboro=dcdcdc;ghostwhite=f8f8ff;gold=ffd700;"
     & "goldenrod=daa520;gray=808080;green=008000;greenyellow=adff2f;grey=808080;honeydew=f0fff0;"
     & "hotpink=ff69b4;indianred=cd5c5c;indigo=4b0082;ivory=fffff0;khaki=f0e68c;lavender=e6e6fa;"
     & "lavenderblush=fff0f5;lawngreen=7cfc00;lemonchiffon=fffacd;lightblue=add8e6;lightcoral=f08080;"
     & "lightcyan=e0ffff;lightgoldenrodyellow=fafad2;lightgray=d3d3d3;lightgreen=90ee90;"
     & "lightgrey=d3d3d3;lightpink=ffb6c1;lightsalmon=ffa07a;lightseagreen=20b2aa;lightskyblue=87cefa;"
     & "lightslategray=778899;lightslategrey=778899;lightsteelblue=b0c4de;lightyellow=ffffe0;"
     & "lime=00ff00;limegreen=32cd32;linen=faf0e6;magenta=ff00ff;maroon=800000;mediumaquamarine=66cdaa;"
     & "mediumblue=0000cd;mediumorchid=ba55d3;mediumpurple=9370db;mediumseagreen=3cb371;"
     & "mediumslateblue=7b68ee;mediumspringgreen=00fa9a;mediumturquoise=48d1cc;mediumvioletred=c71585;"
     & "midnightblue=191970;mintcream=f5fffa;mistyrose=ffe4e1;moccasin=ffe4b5;navajowhite=ffdead;"
     & "navy=000080;oldlace=fdf5e6;olive=808000;olivedrab=6b8e23;orange=ffa500;orangered=ff4500;"
     & "orchid=da70d6;palegoldenrod=eee8aa;palegreen=98fb98;paleturquoise=afeeee;palevioletred=db7093;"
     & "papayawhip=ffefd5;peachpuff=ffdab9;peru=cd853f;pink=ffc0cb;plum=dda0dd;powderblue=b0e0e6;"
     & "purple=800080;rebeccapurple=663399;red=ff0000;rosybrown=bc8f8f;royalblue=4169e1;"
     & "saddlebrown=8b4513;salmon=fa8072;sandybrown=f4a460;seagreen=2e8b57;seashell=fff5ee;"
     & "sienna=a0522d;silver=c0c0c0;skyblue=87ceeb;slateblue=6a5acd;slategray=708090;slategrey=708090;"
     & "snow=fffafa;springgreen=00ff7f;steelblue=4682b4;tan=d2b48c;teal=008080;thistle=d8bfd8;"
     & "tomato=ff6347;turquoise=40e0d0;violet=ee82ee;wheat=f5deb3;white=ffffff;whitesmoke=f5f5f5;"
     & "yellow=ffff00;yellowgreen=9acd32;";

   function Is_Space (C : Character) return Boolean is
     (C = ' ' or else C = ASCII.HT or else C = ASCII.LF or else C = ASCII.CR or else C = ASCII.FF);

   function Trim (Text : String) return String is
      First : Natural := Text'First;
      Last  : Natural := Text'Last;
   begin
      while First <= Last and then Is_Space (Text (First)) loop
         First := First + 1;
      end loop;
      while Last >= First and then Is_Space (Text (Last)) loop
         Last := Last - 1;
      end loop;
      return Text (First .. Last);
   end Trim;

   function Inherit (Parent : Style) return Style is
     (Parent with delta
        Opacity      => 1.0,
        Display      => True,
        Clip_Path    => Null_Unbounded_String,
        Mask         => Null_Unbounded_String,
        Filter       => Null_Unbounded_String,
        Stop_Color   => (Kind => Solid, Value => Black, others => <>),
        Stop_Opacity => 1.0,
        Overflow     => Overflow_Initial,
        Flood_Color  => (Kind => Solid, Value => Black, others => <>),
        Flood_Opacity => 1.0,
        Lighting_Color => (Kind => Solid, Value => (1.0, 1.0, 1.0, 1.0), others => <>),
        Unicode_Bidi  => Bidi_Normal);

   function Hex_Digit (C : Character) return Integer is
     (case C is
         when '0' .. '9' => Character'Pos (C) - Character'Pos ('0'),
         when 'a' .. 'f' => Character'Pos (C) - Character'Pos ('a') + 10,
         when 'A' .. 'F' => Character'Pos (C) - Character'Pos ('A') + 10,
         when others => -1);

   function Clamp (V : Real) return Real is (Real'Max (0.0, Real'Min (1.0, V)));

   procedure Parse_Fraction (Text : String; Result : out Real; Ok : out Boolean) is
      T   : constant String := Trim (Text);
      Pos : Natural := T'First;
   begin
      Read_Number (T, Pos, Result, Ok);
      if not Ok then
         return;
      end if;
      if Pos <= T'Last and then T (Pos) = '%' then
         Result := Result / 100.0;
         Pos := Pos + 1;
      end if;
      Ok := Pos > T'Last;
   end Parse_Fraction;

   type Real_Arguments is array (1 .. 4) of Real;
   type Percent_Flags is array (1 .. 4) of Boolean;

   --  The comma, space or slash separated arguments of a colour function.
   procedure Color_Arguments
     (Text : String; Values : out Real_Arguments; Percent : out Percent_Flags; Count : out Natural; Ok : out Boolean)
   is
      Pos : Natural := Text'First;
   begin
      Values := [others => 0.0];
      Percent := [others => False];
      Count := 0;
      Ok := False;
      loop
         while Pos <= Text'Last and then (Is_Space (Text (Pos)) or else Text (Pos) in ',' | '/') loop
            Pos := Pos + 1;
         end loop;
         exit when Pos > Text'Last;
         if Count = 4 then
            return;
         end if;
         Count := Count + 1;
         Read_Number (Text, Pos, Values (Count), Ok);
         if not Ok then
            return;
         end if;
         --  A hue's unit, or a percentage.
         if Pos <= Text'Last and then Text (Pos) = '%' then
            Percent (Count) := True;
            Pos := Pos + 1;
         elsif Pos + 2 <= Text'Last and then Text (Pos .. Pos + 2) = "deg" then
            Pos := Pos + 3;
         end if;
      end loop;
      Ok := True;
   end Color_Arguments;

   procedure Parse_Color (Text : String; Result : out Color; Ok : out Boolean) is
      T     : constant String := Trim (Text);
      Lower : constant String := To_Lower (T);
   begin
      Result := Black;
      Ok := False;
      if T'Length = 0 then
         return;
      end if;
      if T (T'First) = '#' then
         declare
            H : constant String := T (T'First + 1 .. T'Last);
            D : array (1 .. 8) of Integer := [others => 0];
         begin
            if H'Length not in 3 | 4 | 6 | 8 then
               return;
            end if;
            for I in H'Range loop
               D (I - H'First + 1) := Hex_Digit (H (I));
               if D (I - H'First + 1) < 0 then
                  return;
               end if;
            end loop;
            if H'Length <= 4 then
               Result := (Real (D (1) * 17) / 255.0, Real (D (2) * 17) / 255.0, Real (D (3) * 17) / 255.0,
                          (if H'Length = 4 then Real (D (4) * 17) / 255.0 else 1.0));
            else
               Result := (Real (D (1) * 16 + D (2)) / 255.0, Real (D (3) * 16 + D (4)) / 255.0,
                          Real (D (5) * 16 + D (6)) / 255.0,
                          (if H'Length = 8 then Real (D (7) * 16 + D (8)) / 255.0 else 1.0));
            end if;
            Ok := True;
            return;
         end;
      end if;
      if Lower = "transparent" then
         Result := (0.0, 0.0, 0.0, 0.0);
         Ok := True;
         return;
      end if;
      declare
         Open : Natural := 0;
      begin
         for I in Lower'Range loop
            if Lower (I) = '(' then
               Open := I;
               exit;
            end if;
         end loop;
         if Open > 0 then
            if Lower (Lower'Last) /= ')' then
               return;
            end if;
            declare
               Func    : constant String := Trim (Lower (Lower'First .. Open - 1));
               Values  : Real_Arguments;
               Percent : Percent_Flags;
               Count   : Natural;
               Got     : Boolean;
               Alpha   : Real := 1.0;
            begin
               Color_Arguments (Lower (Open + 1 .. Lower'Last - 1), Values, Percent, Count, Got);
               if not Got or else Count not in 3 .. 4 then
                  return;
               end if;
               if Count = 4 then
                  Alpha := Clamp (if Percent (4) then Values (4) / 100.0 else Values (4));
               end if;
               if Func = "rgb" or else Func = "rgba" then
                  for K in 1 .. 3 loop
                     Values (K) := Clamp (if Percent (K) then Values (K) / 100.0 else Values (K) / 255.0);
                  end loop;
                  Result := (Values (1), Values (2), Values (3), Alpha);
                  Ok := True;
               elsif Func = "hsl" or else Func = "hsla" then
                  declare
                     H : constant Real := (Values (1) - 360.0 * Real'Floor (Values (1) / 360.0)) / 360.0;
                     S : constant Real := Clamp (Values (2) / 100.0);
                     L : constant Real := Clamp (Values (3) / 100.0);
                     M2 : constant Real := (if L <= 0.5 then L * (S + 1.0) else L + S - L * S);
                     M1 : constant Real := 2.0 * L - M2;

                     function Hue (T0 : Real) return Real is
                        T : Real := T0;
                     begin
                        if T < 0.0 then
                           T := T + 1.0;
                        elsif T > 1.0 then
                           T := T - 1.0;
                        end if;
                        if T * 6.0 < 1.0 then
                           return M1 + (M2 - M1) * T * 6.0;
                        elsif T * 2.0 < 1.0 then
                           return M2;
                        elsif T * 3.0 < 2.0 then
                           return M1 + (M2 - M1) * (2.0 / 3.0 - T) * 6.0;
                        end if;
                        return M1;
                     end Hue;
                  begin
                     Result := (Hue (H + 1.0 / 3.0), Hue (H), Hue (H - 1.0 / 3.0), Alpha);
                     Ok := True;
                  end;
               end if;
            end;
            return;
         end if;
      end;
      --  A named colour.
      declare
         Key : constant String := Lower & "=";
         I   : Natural := Named_Colors'First;
      begin
         while I + Key'Length + 5 <= Named_Colors'Last loop
            if Named_Colors (I .. I + Key'Length - 1) = Key then
               declare
                  H : constant String (1 .. 6) := Named_Colors (I + Key'Length .. I + Key'Length + 5);
               begin
                  Result := (Real (Hex_Digit (H (1)) * 16 + Hex_Digit (H (2))) / 255.0,
                             Real (Hex_Digit (H (3)) * 16 + Hex_Digit (H (4))) / 255.0,
                             Real (Hex_Digit (H (5)) * 16 + Hex_Digit (H (6))) / 255.0, 1.0);
                  Ok := True;
                  return;
               end;
            end if;
            --  The next entry.
            while I <= Named_Colors'Last and then Named_Colors (I) /= ';' loop
               I := I + 1;
            end loop;
            I := I + 1;
         end loop;
      end;
   end Parse_Color;

   procedure Parse_Length (Text : String; Result : out Length; Ok : out Boolean) is
      T   : constant String := Trim (Text);
      Pos : Natural := T'First;
      V   : Real;
   begin
      Result := (0.0, User);
      Read_Number (T, Pos, V, Ok);
      if not Ok then
         return;
      end if;
      declare
         Suffix : constant String := To_Lower (Trim (T (Pos .. T'Last)));
      begin
         if Suffix = "" or else Suffix = "px" then
            Result := (V, User);
         elsif Suffix = "%" then
            Result := (V, Percent);
         elsif Suffix = "pt" then
            Result := (V * 4.0 / 3.0, User);
         elsif Suffix = "pc" then
            Result := (V * 16.0, User);
         elsif Suffix = "mm" then
            Result := (V * 96.0 / 25.4, User);
         elsif Suffix = "cm" then
            Result := (V * 96.0 / 2.54, User);
         elsif Suffix = "in" then
            Result := (V * 96.0, User);
         elsif Suffix = "em" then
            Result := (V, Em);
         elsif Suffix = "ex" then
            Result := (V, Ex);
         else
            Ok := False;
         end if;
      end;
   end Parse_Length;

   function URL_Reference (Text : String) return String is
      T : constant String := Trim (Text);
   begin
      if T'Length < 5 or else To_Lower (T (T'First .. T'First + 3)) /= "url(" then
         return "";
      end if;
      declare
         Close : Natural := 0;
      begin
         for I in T'Range loop
            if T (I) = ')' then
               Close := I;
               exit;
            end if;
         end loop;
         if Close = 0 then
            return "";
         end if;
         declare
            Inner : constant String := Trim (T (T'First + 4 .. Close - 1));
            Bare  : constant String :=
              (if Inner'Length >= 2 and then Inner (Inner'First) in '"' | '''
                 and then Inner (Inner'Last) = Inner (Inner'First)
               then Trim (Inner (Inner'First + 1 .. Inner'Last - 1)) else Inner);
         begin
            if Bare'Length >= 2 and then Bare (Bare'First) = '#' then
               return Bare (Bare'First + 1 .. Bare'Last);
            end if;
            return "";
         end;
      end;
   end URL_Reference;

   --  Parse a paint: none, currentColor, a colour, or url() with a fallback.
   procedure Parse_Paint (Text : String; Result : out Paint; Ok : out Boolean) is
      T     : constant String := Trim (Text);
      Lower : constant String := To_Lower (T);
   begin
      Result := (others => <>);
      Ok := True;
      if Lower = "none" or else Lower = "context-fill" or else Lower = "context-stroke" then
         Result.Kind := No_Paint;
      elsif Lower = "currentcolor" then
         Result.Kind := Current_Color;
      elsif Lower'Length > 4 and then Lower (Lower'First .. Lower'First + 3) = "url(" then
         declare
            Close : Natural := 0;
         begin
            for I in T'Range loop
               if T (I) = ')' then
                  Close := I;
                  exit;
               end if;
            end loop;
            if Close = 0 then
               Ok := False;
               return;
            end if;
            Result.Kind := Server;
            Result.Reference := To_Unbounded_String (URL_Reference (T (T'First .. Close)));
            declare
               Rest : constant String := Trim (T (Close + 1 .. T'Last));
               Fallback : Paint;
               Got : Boolean;
            begin
               if Rest'Length > 0 then
                  Parse_Paint (Rest, Fallback, Got);
                  if Got and then Fallback.Kind /= Server then
                     Result.Fallback := Fallback.Kind;
                     Result.Fallback_Value := Fallback.Value;
                  end if;
               end if;
            end;
         end;
      else
         Result.Kind := Solid;
         Parse_Color (T, Result.Value, Ok);
      end if;
   end Parse_Paint;

   procedure Parse_Opacity (Text : String; Result : in out Real) is
      V  : Real;
      Ok : Boolean;
   begin
      Parse_Fraction (Text, V, Ok);
      if Ok then
         Result := Clamp (V);
      end if;
   end Parse_Opacity;

   procedure Parse_Rule (Text : String; Result : in out Raster.Fill_Rule) is
      Lower : constant String := To_Lower (Trim (Text));
   begin
      if Lower = "nonzero" then
         Result := Raster.Non_Zero;
      elsif Lower = "evenodd" then
         Result := Raster.Even_Odd;
      end if;
   end Parse_Rule;

   procedure Parse_Dashes (Text : String; S : in out Style) is
      T     : constant String := Trim (Text);
      Pos   : Natural := T'First;
      Count : Natural := 0;
      List  : Length_Array;
   begin
      if To_Lower (T) = "none" then
         S.Dash_Count := 0;
         return;
      end if;
      while Pos <= T'Last loop
         declare
            Start : constant Natural := Pos;
            L     : Length;
            Ok    : Boolean;
         begin
            while Pos <= T'Last and then not Is_Space (T (Pos)) and then T (Pos) /= ',' loop
               Pos := Pos + 1;
            end loop;
            Parse_Length (T (Start .. Pos - 1), L, Ok);
            if not Ok or else Count = Max_Dashes then
               return;
            end if;
            if L.Value < 0.0 then
               --  A negative dash turns dashing off.
               S.Dash_Count := 0;
               return;
            end if;
            Count := Count + 1;
            List (Count) := L;
            Skip_Separator (T, Pos);
         end;
      end loop;
      if Count = 0 then
         return;
      end if;
      --  An odd list is repeated to make it even.
      if Count mod 2 = 1 then
         if 2 * Count > Max_Dashes then
            return;
         end if;
         List (Count + 1 .. 2 * Count) := List (1 .. Count);
         Count := 2 * Count;
      end if;
      S.Dashes := List;
      S.Dash_Count := Count;
   end Parse_Dashes;

   procedure Apply (S : in out Style; Parent : Style; Name, Value : String) is
      V       : constant String := Trim (Value);
      Lower   : constant String := To_Lower (V);
      Inherit : constant Boolean := Lower = "inherit";
      P       : Paint;
      L       : Length;
      C       : Color;
      Ok      : Boolean;
   begin
      if Name = "fill" then
         if Inherit then
            S.Fill := Parent.Fill;
         else
            Parse_Paint (V, P, Ok);
            if Ok then
               S.Fill := P;
            end if;
         end if;
      elsif Name = "stroke" then
         if Inherit then
            S.Stroke := Parent.Stroke;
         else
            Parse_Paint (V, P, Ok);
            if Ok then
               S.Stroke := P;
            end if;
         end if;
      elsif Name = "fill-opacity" then
         if Inherit then
            S.Fill_Opacity := Parent.Fill_Opacity;
         else
            Parse_Opacity (V, S.Fill_Opacity);
         end if;
      elsif Name = "stroke-opacity" then
         if Inherit then
            S.Stroke_Opacity := Parent.Stroke_Opacity;
         else
            Parse_Opacity (V, S.Stroke_Opacity);
         end if;
      elsif Name = "opacity" then
         if Inherit then
            S.Opacity := Parent.Opacity;
         else
            Parse_Opacity (V, S.Opacity);
         end if;
      elsif Name = "stop-opacity" then
         if Inherit then
            S.Stop_Opacity := Parent.Stop_Opacity;
         else
            Parse_Opacity (V, S.Stop_Opacity);
         end if;
      elsif Name = "fill-rule" then
         S.Fill_Rule := (if Inherit then Parent.Fill_Rule else S.Fill_Rule);
         Parse_Rule (V, S.Fill_Rule);
      elsif Name = "clip-rule" then
         S.Clip_Rule := (if Inherit then Parent.Clip_Rule else S.Clip_Rule);
         Parse_Rule (V, S.Clip_Rule);
      elsif Name = "stroke-width" then
         if Inherit then
            S.Stroke_Width := Parent.Stroke_Width;
         else
            Parse_Length (V, L, Ok);
            if Ok and then L.Value >= 0.0 then
               S.Stroke_Width := L;
            end if;
         end if;
      elsif Name = "stroke-dashoffset" then
         if Inherit then
            S.Dash_Offset := Parent.Dash_Offset;
         else
            Parse_Length (V, L, Ok);
            if Ok then
               S.Dash_Offset := L;
            end if;
         end if;
      elsif Name = "stroke-dasharray" then
         if Inherit then
            S.Dashes := Parent.Dashes;
            S.Dash_Count := Parent.Dash_Count;
         else
            Parse_Dashes (V, S);
         end if;
      elsif Name = "stroke-miterlimit" then
         if Inherit then
            S.Miter_Limit := Parent.Miter_Limit;
         else
            declare
               M   : Real;
               Pos : Natural := V'First;
            begin
               Read_Number (V, Pos, M, Ok);
               if Ok and then Pos > V'Last and then M >= 1.0 then
                  S.Miter_Limit := M;
               end if;
            end;
         end if;
      elsif Name = "stroke-linecap" then
         if Inherit then
            S.Line_Cap := Parent.Line_Cap;
         elsif Lower = "butt" then
            S.Line_Cap := Stroker.Butt_Cap;
         elsif Lower = "round" then
            S.Line_Cap := Stroker.Round_Cap;
         elsif Lower = "square" then
            S.Line_Cap := Stroker.Square_Cap;
         end if;
      elsif Name = "stroke-linejoin" then
         if Inherit then
            S.Line_Join := Parent.Line_Join;
         elsif Lower = "miter" or else Lower = "miter-clip" or else Lower = "arcs" then
            S.Line_Join := Stroker.Miter_Join;
         elsif Lower = "round" then
            S.Line_Join := Stroker.Round_Join;
         elsif Lower = "bevel" then
            S.Line_Join := Stroker.Bevel_Join;
         end if;
      elsif Name = "color" then
         if Inherit or else Lower = "currentcolor" then
            S.Current := Parent.Current;
         else
            Parse_Color (V, C, Ok);
            if Ok then
               S.Current := C;
            end if;
         end if;
      elsif Name = "stop-color" then
         if Inherit then
            S.Stop_Color := Parent.Stop_Color;
         elsif Lower = "currentcolor" then
            S.Stop_Color := (Kind => Current_Color, others => <>);
         else
            Parse_Color (V, C, Ok);
            if Ok then
               S.Stop_Color := (Kind => Solid, Value => C, others => <>);
            end if;
         end if;
      elsif Name = "visibility" then
         if Inherit then
            S.Visible := Parent.Visible;
         elsif Lower = "visible" then
            S.Visible := True;
         elsif Lower = "hidden" or else Lower = "collapse" then
            S.Visible := False;
         end if;
      elsif Name = "display" then
         if Inherit then
            S.Display := Parent.Display;
         elsif Lower'Length > 0 then
            S.Display := Lower /= "none";
         end if;
      elsif Name = "overflow" then
         if Inherit then
            S.Overflow := Parent.Overflow;
         elsif Lower = "visible" or else Lower = "auto" then
            S.Overflow := Overflow_Visible;
         elsif Lower = "hidden" or else Lower = "scroll" then
            S.Overflow := Overflow_Hidden;
         end if;
      elsif Name = "clip-path" or else Name = "mask" then
         declare
            Target : Unbounded_String := (if Name = "mask" then S.Mask else S.Clip_Path);
         begin
            if Inherit then
               Target := (if Name = "mask" then Parent.Mask else Parent.Clip_Path);
            elsif Lower = "none" then
               Target := Null_Unbounded_String;
            elsif Lower'Length > 4 and then Lower (Lower'First .. Lower'First + 3) = "url(" then
               Target := To_Unbounded_String (URL_Reference (V));
            end if;
            if Name = "mask" then
               S.Mask := Target;
            else
               S.Clip_Path := Target;
            end if;
         end;
      elsif Name = "filter" then
         if Inherit then
            S.Filter := Parent.Filter;
         elsif Lower = "none" then
            S.Filter := Null_Unbounded_String;
         elsif Lower'Length > 4 and then Lower (Lower'First .. Lower'First + 3) = "url(" then
            S.Filter := To_Unbounded_String (URL_Reference (V));
         end if;
      elsif Name = "flood-color" then
         if Inherit then
            S.Flood_Color := Parent.Flood_Color;
         elsif Lower = "currentcolor" then
            S.Flood_Color := (Kind => Current_Color, others => <>);
         else
            Parse_Color (V, C, Ok);
            if Ok then
               S.Flood_Color := (Kind => Solid, Value => C, others => <>);
            end if;
         end if;
      elsif Name = "lighting-color" then
         if Inherit then
            S.Lighting_Color := Parent.Lighting_Color;
         elsif Lower = "currentcolor" then
            S.Lighting_Color := (Kind => Current_Color, others => <>);
         else
            Parse_Color (V, C, Ok);
            if Ok then
               S.Lighting_Color := (Kind => Solid, Value => C, others => <>);
            end if;
         end if;
      elsif Name = "direction" then
         if Inherit then
            S.Direction := Parent.Direction;
         elsif Lower = "ltr" then
            S.Direction := Left_To_Right;
         elsif Lower = "rtl" then
            S.Direction := Right_To_Left;
         end if;
      elsif Name = "font-variant-ligatures" then
         if Inherit then
            S.Common_Ligatures := Parent.Common_Ligatures;
         elsif Ada.Strings.Fixed.Index (Lower, "no-common-ligatures") > 0 or else Lower in "none" | "normal" then
            S.Common_Ligatures := False;
         elsif Ada.Strings.Fixed.Index (Lower, "common-ligatures") > 0 then
            S.Common_Ligatures := True;
         end if;
      elsif Name = "unicode-bidi" then
         if Inherit then
            S.Unicode_Bidi := Parent.Unicode_Bidi;
         elsif Lower = "normal" then
            S.Unicode_Bidi := Bidi_Normal;
         elsif Lower = "embed" then
            S.Unicode_Bidi := Bidi_Embed;
         elsif Lower = "isolate" then
            S.Unicode_Bidi := Bidi_Isolate;
         elsif Lower = "bidi-override" then
            S.Unicode_Bidi := Bidi_Override;
         elsif Lower = "isolate-override" then
            S.Unicode_Bidi := Bidi_Isolate_Override;
         elsif Lower = "plaintext" then
            S.Unicode_Bidi := Bidi_Plaintext;
         end if;
      elsif Name = "flood-opacity" then
         if Inherit then
            S.Flood_Opacity := Parent.Flood_Opacity;
         else
            Parse_Opacity (V, S.Flood_Opacity);
         end if;
      elsif Name = "color-interpolation-filters" then
         if Inherit then
            S.Filter_Space := Parent.Filter_Space;
         elsif Lower = "auto" then
            S.Filter_Space := Interpolation_Auto;
         elsif Lower = "srgb" then
            S.Filter_Space := Interpolation_SRGB;
         elsif Lower = "linearrgb" then
            S.Filter_Space := Interpolation_Linear;
         end if;
      elsif Name in "marker-start" | "marker-mid" | "marker-end" | "marker" then
         declare
            Target : Unbounded_String;
            Valid  : Boolean := True;
         begin
            if Lower = "none" then
               Target := Null_Unbounded_String;
            elsif Lower'Length > 4 and then Lower (Lower'First .. Lower'First + 3) = "url(" then
               Target := To_Unbounded_String (URL_Reference (V));
            elsif not Inherit then
               Valid := False;
            end if;
            if Valid then
               if Name in "marker-start" | "marker" then
                  S.Marker_Start := (if Inherit then Parent.Marker_Start else Target);
               end if;
               if Name in "marker-mid" | "marker" then
                  S.Marker_Mid := (if Inherit then Parent.Marker_Mid else Target);
               end if;
               if Name in "marker-end" | "marker" then
                  S.Marker_End := (if Inherit then Parent.Marker_End else Target);
               end if;
            end if;
         end;
      elsif Name = "font-family" then
         if Inherit then
            S.Font_Family := Parent.Font_Family;
         elsif V'Length > 0 then
            S.Font_Family := To_Unbounded_String (V);
         end if;
      elsif Name = "font-weight" then
         if Inherit then
            S.Font_Weight := Parent.Font_Weight;
         elsif Lower = "normal" then
            S.Font_Weight := 400;
         elsif Lower = "bold" then
            S.Font_Weight := 700;
         elsif Lower = "bolder" then
            S.Font_Weight := (if Parent.Font_Weight < 350 then 400 elsif Parent.Font_Weight < 550 then 700
                              else 900);
         elsif Lower = "lighter" then
            S.Font_Weight := (if Parent.Font_Weight < 550 then 100 elsif Parent.Font_Weight < 750 then 400
                              else 700);
         else
            declare
               W   : Real;
               Pos : Natural := V'First;
            begin
               Read_Number (V, Pos, W, Ok);
               if Ok and then Pos > V'Last and then W >= 1.0 and then W <= 1000.0 then
                  S.Font_Weight := Positive (W);
               end if;
            end;
         end if;
      elsif Name = "font-style" then
         if Inherit then
            S.Font_Style := Parent.Font_Style;
         elsif Lower = "normal" then
            S.Font_Style := Upright;
         elsif Lower = "italic" then
            S.Font_Style := Italic;
         elsif Lower = "oblique" then
            S.Font_Style := Oblique;
         end if;
      elsif Name = "text-anchor" then
         if Inherit then
            S.Text_Anchor := Parent.Text_Anchor;
         elsif Lower = "start" then
            S.Text_Anchor := Anchor_Start;
         elsif Lower = "middle" then
            S.Text_Anchor := Anchor_Middle;
         elsif Lower = "end" then
            S.Text_Anchor := Anchor_End;
         end if;
      elsif Name = "letter-spacing" or else Name = "word-spacing" then
         declare
            Spacing : Length := (if Name = "letter-spacing" then S.Letter_Spacing else S.Word_Spacing);
         begin
            if Inherit then
               Spacing := (if Name = "letter-spacing" then Parent.Letter_Spacing else Parent.Word_Spacing);
            elsif Lower = "normal" then
               Spacing := (0.0, User);
            else
               Parse_Length (V, L, Ok);
               if Ok and then L.Unit /= Percent then
                  Spacing := L;
               end if;
            end if;
            if Name = "letter-spacing" then
               S.Letter_Spacing := Spacing;
            else
               S.Word_Spacing := Spacing;
            end if;
         end;
      elsif Name = "font-size" then
         if Inherit then
            S.Font_Size := Parent.Font_Size;
         else
            Parse_Length (V, L, Ok);
            if Ok and then L.Value >= 0.0 then
               S.Font_Size := Resolve (L, Parent.Font_Size, Parent.Font_Size);
            --  librsvg's keywords: 12pt at 90 dpi, steps of 1.2.
            elsif Lower = "medium" then
               S.Font_Size := 15.0;
            elsif Lower = "small" then
               S.Font_Size := 15.0 / 1.2;
            elsif Lower = "x-small" then
               S.Font_Size := 15.0 / 1.44;
            elsif Lower = "xx-small" then
               S.Font_Size := 15.0 / 1.728;
            elsif Lower = "large" then
               S.Font_Size := 18.0;
            elsif Lower = "x-large" then
               S.Font_Size := 21.6;
            elsif Lower = "xx-large" then
               S.Font_Size := 25.92;
            elsif Lower = "larger" then
               S.Font_Size := Parent.Font_Size * 1.2;
            elsif Lower = "smaller" then
               S.Font_Size := Parent.Font_Size / 1.2;
            end if;
         end if;
      end if;
   end Apply;

   procedure Apply (S : in out Style; Parent : Style; Declarations : CSS.Declaration_Vectors.Vector) is
   begin
      for D of Declarations loop
         Apply (S, Parent, To_String (D.Name), To_String (D.Value));
      end loop;
   end Apply;

   function Is_Property (Name : String) return Boolean is
     (Name = "fill" or else Name = "stroke" or else Name = "fill-opacity" or else Name = "stroke-opacity"
      or else Name = "opacity" or else Name = "stop-opacity" or else Name = "fill-rule" or else Name = "clip-rule"
      or else Name = "stroke-width" or else Name = "stroke-dashoffset" or else Name = "stroke-dasharray"
      or else Name = "stroke-miterlimit" or else Name = "stroke-linecap" or else Name = "stroke-linejoin"
      or else Name = "color" or else Name = "stop-color" or else Name = "visibility" or else Name = "display"
      or else Name = "overflow" or else Name = "clip-path" or else Name = "mask" or else Name = "font-size"
      or else Name = "filter" or else Name = "flood-color" or else Name = "flood-opacity"
      or else Name = "color-interpolation-filters" or else Name = "marker-start" or else Name = "marker-mid"
      or else Name = "marker-end" or else Name = "font-family" or else Name = "font-weight"
      or else Name = "font-style" or else Name = "text-anchor" or else Name = "letter-spacing"
      or else Name = "word-spacing" or else Name = "lighting-color" or else Name = "direction"
      or else Name = "unicode-bidi" or else Name = "font-variant-ligatures");

end Imagelib.Codecs.SVG.Styles;
