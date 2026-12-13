with Ada.Characters.Handling;
with Ada.Containers.Indefinite_Hashed_Maps;
with Ada.Strings.Hash;
with Ada.Strings.Unbounded;

with Imagelib.Buffers;
with Imagelib.Codecs.XPM.Colour_Names;
with Imagelib.Failures;

package body Imagelib.Codecs.XPM is

   use type Ada.Streams.Stream_Element_Offset;
   use Ada.Strings.Unbounded;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   subtype Big is Long_Long_Integer;

   --  A colour, alpha last.
   type RGBA is array (0 .. 3) of Byte;

   package Colour_Maps is new Ada.Containers.Indefinite_Hashed_Maps
     (Key_Type => String, Element_Type => RGBA, Hash => Ada.Strings.Hash, Equivalent_Keys => "=");

   --  A cursor over the C source, zero-based.
   type Cursor is record
      Position : Big := 0;
   end record;

   function At_Index (Data : Byte_Array; Index : Big) return Character is
     (Character'Val (Data (Data'First + Offset (Index))));

   --  The next string literal's text, past comments and the C around it;
   --  False when there is none.
   procedure Next_String (Data : Byte_Array; Where : in out Cursor; Text : out Unbounded_String; Found : out Boolean)
   is
      Length : constant Big := Big (Data'Length);
      P      : Big renames Where.Position;
   begin
      Text := Null_Unbounded_String;
      Found := False;
      while P < Length loop
         if At_Index (Data, P) = '/' and then P + 1 < Length and then At_Index (Data, P + 1) = '*' then
            P := P + 2;
            while P + 1 < Length and then not (At_Index (Data, P) = '*' and then At_Index (Data, P + 1) = '/') loop
               P := P + 1;
            end loop;
            P := P + 2;
         elsif At_Index (Data, P) = '"' then
            P := P + 1;
            while P < Length and then At_Index (Data, P) /= '"' loop
               --  An escaped character stands for itself (\" and \\).
               if At_Index (Data, P) = '\' and then P + 1 < Length then
                  P := P + 1;
               end if;
               Append (Text, At_Index (Data, P));
               P := P + 1;
            end loop;
            if P < Length then
               P := P + 1;
               Found := True;
            end if;
            return;
         else
            P := P + 1;
         end if;
      end loop;
   end Next_String;

   function Is_Space (C : Character) return Boolean is (C in ' ' | ASCII.HT | ASCII.LF | ASCII.CR);

   --  The values line's first four numbers: width, height, colours and
   --  characters a pixel (a hot spot or XPMEXT may follow, unused).
   procedure Read_Values (Line : String; Width, Height, Colours, Per_Pixel : out Natural; Ok : out Boolean) is
      Values : array (1 .. 4) of Big := [others => 0];
      I      : Natural := Line'First;
   begin
      Width := 0;
      Height := 0;
      Colours := 0;
      Per_Pixel := 0;
      Ok := False;
      for V of Values loop
         while I <= Line'Last and then Is_Space (Line (I)) loop
            I := I + 1;
         end loop;
         if I > Line'Last or else Line (I) not in '0' .. '9' then
            return;
         end if;
         while I <= Line'Last and then Line (I) in '0' .. '9' loop
            V := V * 10 + Character'Pos (Line (I)) - Character'Pos ('0');
            if V > Big (Natural'Last) then
               return;
            end if;
            I := I + 1;
         end loop;
      end loop;
      if (for some V of Values => V = 0) then
         return;
      end if;
      Width := Natural (Values (1));
      Height := Natural (Values (2));
      Colours := Natural (Values (3));
      Per_Pixel := Natural (Values (4));
      Ok := True;
   end Read_Values;

   function Hex (C : Character) return Natural is
     (case C is
         when '0' .. '9' => Character'Pos (C) - Character'Pos ('0'),
         when 'a' .. 'f' => Character'Pos (C) - Character'Pos ('a') + 10,
         when 'A' .. 'F' => Character'Pos (C) - Character'Pos ('A') + 10,
         when others     => 16);

   --  A colour value, its white space already taken out: None, #RGB to
   --  #RRRRGGGGBBBB, or an X11 name in any case.
   procedure Parse_Colour (Value : String; Colour : out RGBA; Ok : out Boolean) is
      Lower : constant String := Ada.Characters.Handling.To_Lower (Value);
   begin
      Colour := [0, 0, 0, 255];
      Ok := False;
      if Lower = "none" then
         Colour := [0, 0, 0, 0];
         Ok := True;
      elsif Lower'Length >= 4 and then Lower (Lower'First) = '#' then
         declare
            Digits_Count : constant Natural := (Lower'Length - 1) / 3;
            Max          : constant Natural := 16 ** Natural'Min (Digits_Count, 4) - 1;
         begin
            if (Lower'Length - 1) mod 3 /= 0 or else Digits_Count > 4 then
               return;
            end if;
            for C in 0 .. 2 loop
               declare
                  V : Natural := 0;
               begin
                  for D in 1 .. Digits_Count loop
                     declare
                        Digit : constant Natural := Hex (Lower (Lower'First + C * Digits_Count + D));
                     begin
                        if Digit > 15 then
                           return;
                        end if;
                        V := V * 16 + Digit;
                     end;
                  end loop;
                  --  Each channel scaled from its digits' range, rounded:
                  --  #FA0 is #FFAA00.
                  Colour (C) := Byte ((V * 255 + Max / 2) / Max);
               end;
            end loop;
            Ok := True;
         end;
      elsif Lower'Length in 1 .. Colour_Names.Name_Length then
         declare
            Key   : Colour_Names.Name_Text := [others => ' '];
            Low   : Positive := Colour_Names.Table'First;
            High  : Natural := Colour_Names.Table'Last;
         begin
            Key (1 .. Lower'Length) := Lower;
            while Low <= High loop
               declare
                  Middle : constant Positive := (Low + High) / 2;
                  Found  : Colour_Names.Named_Colour renames Colour_Names.Table (Middle);
               begin
                  if Found.Name = Key then
                     Colour := [Found.Red, Found.Green, Found.Blue, 255];
                     Ok := True;
                     return;
                  elsif Found.Name < Key then
                     Low := Middle + 1;
                  else
                     High := Middle - 1;
                  end if;
               end;
            end loop;
         end;
      end if;
   end Parse_Colour;

   --  The colour a colour line gives, after its key: the c (colour) value
   --  if it can be read, else g (grey), g4 (four-level grey), m (mono); s
   --  (a symbolic name) gives none.
   procedure Read_Colour (Specs : String; Colour : out RGBA; Ok : out Boolean) is
      type Key_Kind is (None, C, G, G4, M, S);
      type Kind_List is array (Positive range <>) of Key_Kind;
      Preference : constant Kind_List := [C, G, G4, M];
      Values  : array (Key_Kind) of Unbounded_String;
      Present : array (Key_Kind) of Boolean := [others => False];
      Current : Key_Kind := None;
      I       : Natural := Specs'First;
   begin
      Colour := [0, 0, 0, 255];
      Ok := False;
      while I <= Specs'Last loop
         if Is_Space (Specs (I)) then
            I := I + 1;
         else
            declare
               First : constant Positive := I;
            begin
               while I <= Specs'Last and then not Is_Space (Specs (I)) loop
                  I := I + 1;
               end loop;
               declare
                  Word : constant String := Specs (First .. I - 1);
               begin
                  if Word = "c" then
                     Current := C;
                  elsif Word = "g" then
                     Current := G;
                  elsif Word = "g4" then
                     Current := G4;
                  elsif Word = "m" then
                     Current := M;
                  elsif Word = "s" then
                     Current := S;
                  elsif Current /= None then
                     --  A name's words joined: "light blue" is "lightblue".
                     Append (Values (Current), Word);
                     Present (Current) := True;
                  else
                     return;
                  end if;
               end;
            end;
         end if;
      end loop;
      for Kind of Preference loop
         if Present (Kind) then
            Parse_Colour (To_String (Values (Kind)), Colour, Ok);
            if Ok then
               return;
            end if;
         end if;
      end loop;
   end Read_Colour;

   function Extent (Data : Byte_Array; Width : out Natural; Height : out Natural) return Boolean is
      Where     : Cursor;
      Line      : Unbounded_String;
      Found     : Boolean;
      Colours   : Natural;
      Per_Pixel : Natural;
      Ok        : Boolean := False;
   begin
      Width := 0;
      Height := 0;
      Next_String (Data, Where, Line, Found);
      if Found then
         Read_Values (To_String (Line), Width, Height, Colours, Per_Pixel, Ok);
      end if;
      return Ok;
   exception
      --  Every index is checked; this is for what a check missed.
      when others =>
         Width := 0;
         Height := 0;
         return False;
   end Extent;

   procedure Decode (Data : Byte_Array; Bounds : Limits; Result : out Image; Status : out Outcome) is
      Where     : Cursor;
      Line      : Unbounded_String;
      Found     : Boolean;
      W, H      : Natural;
      Colours   : Natural;
      Per_Pixel : Natural;
      Ok        : Boolean;
      Table     : Colour_Maps.Map;
   begin
      Result := (others => <>);
      Status := Malformed;
      Next_String (Data, Where, Line, Found);
      if not Found then
         return;
      end if;
      Read_Values (To_String (Line), W, H, Colours, Per_Pixel, Ok);
      if not Ok then
         return;
      elsif not Within (W, H, Bounds) or else Big (W) * Big (H) * 4 > Big (Natural'Last) then
         Status := Over_Limit;
         return;
      elsif Big (Colours) > Big (Data'Length) or else Big (Per_Pixel) * Big (W) > Big (Data'Length) then
         return;  --  more colour lines, or a longer row, than the data can hold
      end if;

      for N in 1 .. Colours loop
         Next_String (Data, Where, Line, Found);
         if not Found or else Length (Line) < Per_Pixel then
            return;
         end if;
         declare
            Text   : constant String := To_String (Line);
            Colour : RGBA;
         begin
            Read_Colour (Text (Text'First + Per_Pixel .. Text'Last), Colour, Ok);
            if not Ok then
               return;
            end if;
            Table.Include (Text (Text'First .. Text'First + Per_Pixel - 1), Colour);
         end;
      end loop;

      declare
         Valid : Boolean := True;

         --  The pixel rows, each pixel's characters looked up in the table;
         --  Valid False when a row is short or names no colour.
         procedure Paint (Pixels : in out Byte_Array) is
         begin
            for Y in 0 .. H - 1 loop
               Next_String (Data, Where, Line, Found);
               if not Found or else Big (Length (Line)) < Big (W) * Big (Per_Pixel) then
                  Valid := False;
                  return;
               end if;
               declare
                  Text : constant String := To_String (Line);
               begin
                  for X in 0 .. W - 1 loop
                     declare
                        Key   : constant String :=
                          Text (Text'First + X * Per_Pixel .. Text'First + X * Per_Pixel + Per_Pixel - 1);
                        Place : constant Colour_Maps.Cursor := Table.Find (Key);
                     begin
                        if not Colour_Maps.Has_Element (Place) then
                           Valid := False;
                           return;  --  a pixel with no colour defined
                        end if;
                        declare
                           Colour : constant RGBA := Colour_Maps.Element (Place);
                           At_X   : constant Ada.Streams.Stream_Element_Offset :=
                             Ada.Streams.Stream_Element_Offset (4 * (Y * W + X));
                        begin
                           for C in 0 .. 3 loop
                              Pixels (At_X + Ada.Streams.Stream_Element_Offset (C)) := Colour (C);
                           end loop;
                        end;
                     end;
                  end loop;
               end;
            end loop;
         end Paint;
      begin
         Imagelib.Buffers.Fill (Result, W, H, Paint'Access);
         if not Valid then
            Result := (others => <>);
            return;
         end if;
      end;
      Status := Decoded;
   exception
      --  Every index above is checked against the data; this is for what a
      --  check missed, never to escape.
      when Error : others =>
         Result := (others => <>);
         Status := Imagelib.Failures.Outcome_Of (Error);
   end Decode;

end Imagelib.Codecs.XPM;
