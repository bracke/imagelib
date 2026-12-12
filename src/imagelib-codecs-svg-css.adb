with Ada.Characters.Handling;

package body Imagelib.Codecs.SVG.CSS is

   use type XML.Node_Id;

   --  Rules beyond this many are dropped: a sheet that large is no icon's.
   Max_Rules : constant := 10_000;

   function Is_Space (C : Character) return Boolean is
     (C = ' ' or else C = ASCII.HT or else C = ASCII.LF or else C = ASCII.CR or else C = ASCII.FF);

   function Trim (S : String) return String is
      First : Natural := S'First;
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

   function Is_Name_Char (C : Character) return Boolean is
     (C in 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' or else Character'Pos (C) >= 128);

   --  Text with its comments removed.
   function Without_Comments (Text : String) return String is
      Result : Unbounded_String;
      I      : Natural := Text'First;
   begin
      while I <= Text'Last loop
         if I < Text'Last and then Text (I) = '/' and then Text (I + 1) = '*' then
            I := I + 2;
            while I < Text'Last and then not (Text (I) = '*' and then Text (I + 1) = '/') loop
               I := I + 1;
            end loop;
            I := I + 2;
            Append (Result, ' ');
         else
            Append (Result, Text (I));
            I := I + 1;
         end if;
      end loop;
      return To_String (Result);
   end Without_Comments;

   procedure Parse_Declarations (Text : String; Into : in out Declaration_Vectors.Vector) is
      Clean : constant String := Without_Comments (Text);
      Start : Natural := Clean'First;
      I     : Natural := Clean'First;
      Depth : Natural := 0;
      Quote : Character := ' ';

      procedure One (Item : String) is
         Colon : Natural := 0;
      begin
         for K in Item'Range loop
            if Item (K) = ':' then
               Colon := K;
               exit;
            end if;
         end loop;
         if Colon = 0 then
            return;
         end if;
         declare
            Name  : constant String := Ada.Characters.Handling.To_Lower (Trim (Item (Item'First .. Colon - 1)));
            Value : constant String := Trim (Item (Colon + 1 .. Item'Last));
            Last  : Natural := Value'Last;
            Important : Boolean := False;
         begin
            --  "!important", with any spacing.
            for K in reverse Value'Range loop
               if Value (K) = '!' then
                  if Ada.Characters.Handling.To_Lower (Trim (Value (K + 1 .. Value'Last))) = "important" then
                     Important := True;
                     Last := K - 1;
                  end if;
                  exit;
               end if;
            end loop;
            if Name'Length > 0 then
               Into.Append (Declaration'(To_Unbounded_String (Name),
                                         To_Unbounded_String (Trim (Value (Value'First .. Last))), Important));
            end if;
         end;
      end One;
   begin
      while I <= Clean'Last loop
         declare
            C : constant Character := Clean (I);
         begin
            if Quote /= ' ' then
               if C = Quote then
                  Quote := ' ';
               end if;
            elsif C in '"' | ''' then
               Quote := C;
            elsif C = '(' then
               Depth := Depth + 1;
            elsif C = ')' and then Depth > 0 then
               Depth := Depth - 1;
            elsif C = ';' and then Depth = 0 then
               One (Clean (Start .. I - 1));
               Start := I + 1;
            end if;
         end;
         I := I + 1;
      end loop;
      One (Clean (Start .. Clean'Last));
   end Parse_Declarations;

   --  Parse one selector of a group; Ok False when it uses what is not
   --  supported (the rule then never matches, as CSS drops it).
   procedure Parse_Selector (Text : String; Result : out Compound_Vectors.Vector; Spec : out Natural; Ok : out Boolean)
   is
      I       : Natural := Text'First;
      Current : Compound;
      Started : Boolean := False;
      Pending : Combinator := Descendant;
      Ids, Classes, Types : Natural := 0;

      function Read_Ident return String is
         Start : constant Natural := I;
      begin
         while I <= Text'Last and then (Is_Name_Char (Text (I)) or else Text (I) = '\') loop
            I := I + 1;
         end loop;
         return Text (Start .. I - 1);
      end Read_Ident;

      procedure Finish is
      begin
         if Started then
            Result.Append (Current);
            Current := (others => <>);
            Started := False;
         end if;
      end Finish;

      procedure Begin_Compound is
      begin
         if not Started then
            Current := (others => <>);
            Current.Relation := Pending;
            Pending := Descendant;
            Started := True;
         end if;
      end Begin_Compound;
   begin
      Result.Clear;
      Ok := False;
      Spec := 0;
      while I <= Text'Last loop
         declare
            C : constant Character := Text (I);
         begin
            if Is_Space (C) then
               Finish;
               I := I + 1;
            elsif C = '>' then
               Finish;
               if Result.Is_Empty then
                  return;
               end if;
               Pending := Child;
               I := I + 1;
            elsif C in '+' | '~' then
               return;
            elsif C = '*' then
               Begin_Compound;
               I := I + 1;
            elsif C = '.' or else C = '#' then
               Begin_Compound;
               I := I + 1;
               declare
                  Name : constant String := Read_Ident;
               begin
                  if Name'Length = 0 then
                     return;
                  end if;
                  if C = '.' then
                     Current.Classes.Append (To_Unbounded_String (Name));
                     Classes := Classes + 1;
                  else
                     Current.Ids.Append (To_Unbounded_String (Name));
                     Ids := Ids + 1;
                  end if;
               end;
            elsif C = '[' then
               Begin_Compound;
               I := I + 1;
               declare
                  Close : Natural := I;
               begin
                  while Close <= Text'Last and then Text (Close) /= ']' loop
                     Close := Close + 1;
                  end loop;
                  if Close > Text'Last then
                     return;
                  end if;
                  declare
                     Inner : constant String := Text (I .. Close - 1);
                     Eq    : Natural := 0;
                     A     : Attribute_Selector;
                  begin
                     for K in Inner'Range loop
                        if Inner (K) = '=' then
                           Eq := K;
                           exit;
                        end if;
                     end loop;
                     if Eq = 0 then
                        A.Name := To_Unbounded_String (Trim (Inner));
                     else
                        declare
                           Left  : constant String := Trim (Inner (Inner'First .. Eq - 1));
                           Right : constant String := Trim (Inner (Eq + 1 .. Inner'Last));
                           Name_Last : Natural := Left'Last;
                        begin
                           if Left'Length > 0 and then Left (Left'Last) = '~' then
                              A.Test := Includes;
                              Name_Last := Name_Last - 1;
                           elsif Left'Length > 0 and then not Is_Name_Char (Left (Left'Last)) then
                              return;
                           else
                              A.Test := Equals;
                           end if;
                           A.Name := To_Unbounded_String (Trim (Left (Left'First .. Name_Last)));
                           if Right'Length >= 2 and then Right (Right'First) in '"' | '''
                             and then Right (Right'Last) = Right (Right'First)
                           then
                              A.Value := To_Unbounded_String (Right (Right'First + 1 .. Right'Last - 1));
                           else
                              A.Value := To_Unbounded_String (Right);
                           end if;
                        end;
                     end if;
                     Current.Attributes.Append (A);
                     Classes := Classes + 1;
                  end;
                  I := Close + 1;
               end;
            elsif C = ':' then
               Begin_Compound;
               I := I + 1;
               declare
                  Name : constant String := Ada.Characters.Handling.To_Lower (Read_Ident);
               begin
                  if Name = "first-child" then
                     Current.First_Child := True;
                     Classes := Classes + 1;
                  else
                     return;
                  end if;
               end;
            elsif Is_Name_Char (C) then
               if Started then
                  return;
               end if;
               Begin_Compound;
               Current.Element := To_Unbounded_String (Read_Ident);
               Types := Types + 1;
            else
               return;
            end if;
         end;
      end loop;
      Finish;
      if Result.Is_Empty then
         return;
      end if;
      Spec := Ids * 10_000 + Natural'Min (Classes, 99) * 100 + Natural'Min (Types, 99);
      Ok := True;
   end Parse_Selector;

   function Earlier (L, R : Rule) return Boolean is
     (L.Specificity < R.Specificity or else (L.Specificity = R.Specificity and then L.Order < R.Order));

   package Rule_Sorting is new Rule_Vectors.Generic_Sorting (Earlier);

   procedure Add (S : in out Sheet; Text : String) is
      Clean : constant String := Without_Comments (Text);
      I     : Natural := Clean'First;

      --  Move past a {...} block, nested blocks included.
      procedure Skip_Block is
         Depth : Natural := 0;
      begin
         while I <= Clean'Last loop
            if Clean (I) = '{' then
               Depth := Depth + 1;
            elsif Clean (I) = '}' then
               Depth := Depth - 1;
               if Depth = 0 then
                  I := I + 1;
                  return;
               end if;
            end if;
            I := I + 1;
         end loop;
      end Skip_Block;
   begin
      while I <= Clean'Last loop
         if Is_Space (Clean (I)) then
            I := I + 1;
         elsif I + 3 <= Clean'Last and then Clean (I .. I + 3) = "<!--" then
            I := I + 4;
         elsif I + 2 <= Clean'Last and then Clean (I .. I + 2) = "-->" then
            I := I + 3;
         elsif Clean (I) = '@' then
            while I <= Clean'Last and then Clean (I) not in ';' | '{' loop
               I := I + 1;
            end loop;
            if I <= Clean'Last and then Clean (I) = '{' then
               Skip_Block;
            else
               I := I + 1;
            end if;
         else
            declare
               Prelude_Start : constant Natural := I;
            begin
               while I <= Clean'Last and then Clean (I) /= '{' loop
                  I := I + 1;
               end loop;
               exit when I > Clean'Last;
               declare
                  Prelude    : constant String := Clean (Prelude_Start .. I - 1);
                  Body_Start : constant Natural := I + 1;
                  Decls      : Declaration_Vectors.Vector;
               begin
                  Skip_Block;
                  Parse_Declarations (Clean (Body_Start .. Natural'Min (I - 2, Clean'Last)), Decls);
                  declare
                     Start : Natural := Prelude'First;
                  begin
                     for K in Prelude'First .. Prelude'Last + 1 loop
                        if K > Prelude'Last or else Prelude (K) = ',' then
                           declare
                              R  : Rule;
                              Ok : Boolean;
                           begin
                              Parse_Selector (Trim (Prelude (Start .. K - 1)), R.Selector, R.Specificity, Ok);
                              if Ok and then Natural (S.Rules.Length) < Max_Rules then
                                 R.Order := Natural (S.Rules.Length) + 1;
                                 R.Declarations := Decls;
                                 S.Rules.Append (R);
                              end if;
                           end;
                           Start := K + 1;
                        end if;
                     end loop;
                  end;
               end;
            end;
         end if;
      end loop;
      Rule_Sorting.Sort (S.Rules);
   end Add;

   function Is_Empty (S : Sheet) return Boolean is (S.Rules.Is_Empty);

   --  Whether Word is one of the white-space separated words of List.
   function Has_Word (List, Word : String) return Boolean is
      I : Natural := List'First;
   begin
      while I <= List'Last loop
         while I <= List'Last and then Is_Space (List (I)) loop
            I := I + 1;
         end loop;
         declare
            Start : constant Natural := I;
         begin
            while I <= List'Last and then not Is_Space (List (I)) loop
               I := I + 1;
            end loop;
            if I > Start and then List (Start .. I - 1) = Word then
               return True;
            end if;
         end;
      end loop;
      return False;
   end Has_Word;

   function Matches_Compound (C : Compound; Doc : XML.Document; N : XML.Node_Id) return Boolean is
   begin
      if XML.Is_Foreign (Doc, N) then
         return False;
      end if;
      if Length (C.Element) > 0 and then To_String (C.Element) /= XML.Name (Doc, N) then
         return False;
      end if;
      for Id of C.Ids loop
         if XML.Get (Doc, N, "id") /= To_String (Id) then
            return False;
         end if;
      end loop;
      if not C.Classes.Is_Empty then
         declare
            List : constant String := XML.Get (Doc, N, "class");
         begin
            for Class of C.Classes loop
               if not Has_Word (List, To_String (Class)) then
                  return False;
               end if;
            end loop;
         end;
      end if;
      for A of C.Attributes loop
         declare
            Name : constant String := To_String (A.Name);
         begin
            if not XML.Has (Doc, N, Name) then
               return False;
            end if;
            case A.Test is
               when Present => null;
               when Equals =>
                  if XML.Get (Doc, N, Name) /= To_String (A.Value) then
                     return False;
                  end if;
               when Includes =>
                  if not Has_Word (XML.Get (Doc, N, Name), To_String (A.Value)) then
                     return False;
                  end if;
            end case;
         end;
      end loop;
      if C.First_Child then
         declare
            P : constant XML.Node_Id := XML.Parent (Doc, N);
         begin
            if P /= XML.No_Node and then XML.First_Child (Doc, P) /= N then
               return False;
            end if;
         end;
      end if;
      return True;
   end Matches_Compound;

   --  Whether compounds 1 .. Last of a selector match, the Last one at N.
   function Matches (Sel : Compound_Vectors.Vector; Last : Positive; Doc : XML.Document; N : XML.Node_Id)
     return Boolean
   is
   begin
      if not Matches_Compound (Sel (Last), Doc, N) then
         return False;
      elsif Last = 1 then
         return True;
      end if;
      declare
         A : XML.Node_Id := XML.Parent (Doc, N);
      begin
         if Sel (Last).Relation = Child then
            return A /= XML.No_Node and then Matches (Sel, Last - 1, Doc, A);
         end if;
         while A /= XML.No_Node loop
            if Matches (Sel, Last - 1, Doc, A) then
               return True;
            end if;
            A := XML.Parent (Doc, A);
         end loop;
         return False;
      end;
   end Matches;

   procedure Match (S : Sheet; Doc : XML.Document; N : XML.Node_Id; Into : in out Declaration_Vectors.Vector) is
   begin
      for R of S.Rules loop
         if Matches (R.Selector, Positive (R.Selector.Length), Doc, N) then
            Into.Append (R.Declarations);
         end if;
      end loop;
   end Match;

end Imagelib.Codecs.SVG.CSS;
