package body Imagelib.Codecs.SVG.XML is

   --  A document's entities may expand to at most this many bytes in all,
   --  beyond the document's own length: enough for any real file, too
   --  little for a billion laughs.
   Max_Expansion : constant := 1_048_576;

   --  Entities may refer to entities this deep.
   Max_Entity_Depth : constant := 8;

   Parse_Error : exception;

   type Entity is record
      Name  : Unbounded_String;
      Value : Unbounded_String;
   end record;

   package Entity_Vectors is new Ada.Containers.Vectors (Positive, Entity);

   function Is_Space (C : Character) return Boolean is
     (C = ' ' or else C = ASCII.HT or else C = ASCII.LF or else C = ASCII.CR);

   --  A code point as UTF-8.
   function UTF_8 (Code : Natural) return String is
      function B (V : Natural) return Character is (Character'Val (V mod 256));
   begin
      if Code < 16#80# then
         return [B (Code)];
      elsif Code < 16#800# then
         return [B (16#C0# + Code / 64), B (16#80# + Code mod 64)];
      elsif Code < 16#1_0000# then
         return [B (16#E0# + Code / 4096), B (16#80# + (Code / 64) mod 64), B (16#80# + Code mod 64)];
      else
         return [B (16#F0# + Code / 262_144), B (16#80# + (Code / 4096) mod 64),
                 B (16#80# + (Code / 64) mod 64), B (16#80# + Code mod 64)];
      end if;
   end UTF_8;

   procedure Parse
     (Text : String; Doc : out Document; Ok : out Boolean; Root_Only : Boolean := False; All_Text : Boolean := False)
   is
      Pos       : Natural := Text'First;
      Entities  : Entity_Vectors.Vector;
      Expanded  : Natural := 0;
      Current   : Node_Id := No_Node;
      Depth     : Natural := 0;
      Root_Seen : Boolean := False;
      Root_Done : Boolean := False;

      function At_End return Boolean is (Pos > Text'Last);

      function Looking_At (S : String) return Boolean is
        (Pos + S'Length - 1 <= Text'Last and then Text (Pos .. Pos + S'Length - 1) = S);

      procedure Skip_Space is
      begin
         while not At_End and then Is_Space (Text (Pos)) loop
            Pos := Pos + 1;
         end loop;
      end Skip_Space;

      --  Move past the next occurrence of S; an error when there is none.
      procedure Skip_Past (S : String) is
      begin
         while Pos + S'Length - 1 <= Text'Last loop
            if Text (Pos .. Pos + S'Length - 1) = S then
               Pos := Pos + S'Length;
               return;
            end if;
            Pos := Pos + 1;
         end loop;
         raise Parse_Error;
      end Skip_Past;

      function Read_Name return String is
         Start : constant Natural := Pos;
      begin
         while not At_End
           and then not Is_Space (Text (Pos))
           and then Text (Pos) not in '/' | '>' | '=' | '<' | '"' | ''' | ';' | '[' | ']' | '&' | '%'
         loop
            Pos := Pos + 1;
         end loop;
         if Pos = Start then
            raise Parse_Error;
         end if;
         return Text (Start .. Pos - 1);
      end Read_Name;

      --  Raw replaces character and entity references in Raw; Normalize
      --  turns white space into spaces, as attribute values have it.
      function Expand (Raw : String; Normalize : Boolean; Level : Natural := 0) return String is
         Result : Unbounded_String;
         I      : Natural := Raw'First;
      begin
         if Level > Max_Entity_Depth then
            raise Parse_Error;
         end if;
         while I <= Raw'Last loop
            if Raw (I) = '&' then
               declare
                  Stop : Natural := I + 1;
               begin
                  while Stop <= Raw'Last and then Raw (Stop) /= ';' loop
                     Stop := Stop + 1;
                  end loop;
                  if Stop > Raw'Last or else Stop = I + 1 then
                     raise Parse_Error;
                  end if;
                  declare
                     Ref : constant String := Raw (I + 1 .. Stop - 1);
                  begin
                     if Ref (Ref'First) = '#' then
                        declare
                           Code : Long_Long_Integer := 0;
                           Hex  : constant Boolean := Ref'Length > 1 and then Ref (Ref'First + 1) in 'x' | 'X';
                           Base : constant Long_Long_Integer := (if Hex then 16 else 10);
                           D    : Long_Long_Integer;
                        begin
                           if Ref'Length < (if Hex then 3 else 2) then
                              raise Parse_Error;
                           end if;
                           for C of Ref (Ref'First + (if Hex then 2 else 1) .. Ref'Last) loop
                              case C is
                                 when '0' .. '9' => D := Character'Pos (C) - Character'Pos ('0');
                                 when 'a' .. 'f' => D := Character'Pos (C) - Character'Pos ('a') + 10;
                                 when 'A' .. 'F' => D := Character'Pos (C) - Character'Pos ('A') + 10;
                                 when others => raise Parse_Error;
                              end case;
                              if D >= Base then
                                 raise Parse_Error;
                              end if;
                              Code := Code * Base + D;
                              if Code > 16#10_FFFF# then
                                 raise Parse_Error;
                              end if;
                           end loop;
                           if Code = 0 then
                              raise Parse_Error;
                           end if;
                           Append (Result, UTF_8 (Natural (Code)));
                        end;
                     elsif Ref = "lt" then
                        Append (Result, '<');
                     elsif Ref = "gt" then
                        Append (Result, '>');
                     elsif Ref = "amp" then
                        Append (Result, '&');
                     elsif Ref = "quot" then
                        Append (Result, '"');
                     elsif Ref = "apos" then
                        Append (Result, ''');
                     else
                        declare
                           Found : Boolean := False;
                        begin
                           for E of Entities loop
                              if To_String (E.Name) = Ref then
                                 declare
                                    Value : constant String := Expand (To_String (E.Value), Normalize, Level + 1);
                                 begin
                                    Expanded := Expanded + Value'Length;
                                    if Expanded > Max_Expansion then
                                       raise Parse_Error;
                                    end if;
                                    Append (Result, Value);
                                 end;
                                 Found := True;
                                 exit;
                              end if;
                           end loop;
                           if not Found then
                              raise Parse_Error;
                           end if;
                        end;
                     end if;
                  end;
                  I := Stop + 1;
               end;
            else
               if Normalize and then Is_Space (Raw (I)) then
                  Append (Result, ' ');
               else
                  Append (Result, Raw (I));
               end if;
               I := I + 1;
            end if;
         end loop;
         return To_String (Result);
      end Expand;

      --  A quoted literal at Pos, unexpanded.
      function Read_Quoted return String is
         Quote : Character;
         Start : Natural;
      begin
         if At_End or else Text (Pos) not in '"' | ''' then
            raise Parse_Error;
         end if;
         Quote := Text (Pos);
         Pos := Pos + 1;
         Start := Pos;
         while not At_End and then Text (Pos) /= Quote loop
            Pos := Pos + 1;
         end loop;
         if At_End then
            raise Parse_Error;
         end if;
         Pos := Pos + 1;
         return Text (Start .. Pos - 2);
      end Read_Quoted;

      --  The doctype, after "<!DOCTYPE": its internal subset's general
      --  entities are kept, all else skipped.
      procedure Read_Doctype is
      begin
         loop
            Skip_Space;
            if At_End then
               raise Parse_Error;
            elsif Text (Pos) = '>' then
               Pos := Pos + 1;
               return;
            elsif Text (Pos) in '"' | ''' then
               declare
                  Ignored : constant String := Read_Quoted;
               begin
                  null;
               end;
            elsif Text (Pos) = '[' then
               Pos := Pos + 1;
               loop
                  Skip_Space;
                  if At_End then
                     raise Parse_Error;
                  elsif Text (Pos) = ']' then
                     Pos := Pos + 1;
                     exit;
                  elsif Looking_At ("<!--") then
                     Skip_Past ("-->");
                  elsif Looking_At ("<?") then
                     Skip_Past ("?>");
                  elsif Looking_At ("<!ENTITY") then
                     Pos := Pos + 8;
                     Skip_Space;
                     declare
                        Parameter : constant Boolean := not At_End and then Text (Pos) = '%';
                     begin
                        if Parameter then
                           Pos := Pos + 1;
                           Skip_Space;
                        end if;
                        declare
                           Entity_Name : constant String := Read_Name;
                        begin
                           Skip_Space;
                           if not At_End and then Text (Pos) in '"' | ''' then
                              declare
                                 Value : constant String := Read_Quoted;
                              begin
                                 if not Parameter then
                                    Entities.Append (Entity'(To_Unbounded_String (Entity_Name),
                                                      To_Unbounded_String (Value)));
                                 end if;
                              end;
                           end if;
                           --  An external entity's identifiers, or the rest.
                           while not At_End and then Text (Pos) /= '>' loop
                              if Text (Pos) in '"' | ''' then
                                 declare
                                    Ignored : constant String := Read_Quoted;
                                 begin
                                    null;
                                 end;
                              else
                                 Pos := Pos + 1;
                              end if;
                           end loop;
                           if At_End then
                              raise Parse_Error;
                           end if;
                           Pos := Pos + 1;
                        end;
                     end;
                  elsif Looking_At ("<!") then
                     --  ELEMENT, ATTLIST, NOTATION: skipped, quotes respected.
                     while not At_End and then Text (Pos) /= '>' loop
                        if Text (Pos) in '"' | ''' then
                           declare
                              Ignored : constant String := Read_Quoted;
                           begin
                              null;
                           end;
                        else
                           Pos := Pos + 1;
                        end if;
                     end loop;
                     if At_End then
                        raise Parse_Error;
                     end if;
                     Pos := Pos + 1;
                  elsif Text (Pos) = '%' then
                     Skip_Past (";");
                  else
                     raise Parse_Error;
                  end if;
               end loop;
            else
               Pos := Pos + 1;
            end if;
         end loop;
      end Read_Doctype;

      --  Text between tags: kept, expanded, when the element wants it.
      procedure Add_Text (Raw : String; Expand_It : Boolean) is
      begin
         if Current = No_Node then
            --  Only white space may stand outside the root.
            for C of Raw loop
               if not Is_Space (C) then
                  raise Parse_Error;
               end if;
            end loop;
            return;
         end if;
         if Doc.Elements (Positive (Current)).In_Text then
            declare
               Chars : constant String := (if Expand_It then Expand (Raw, False) else Raw);
               Last  : constant Node_Id := Doc.Elements (Positive (Current)).Last_Child;
            begin
               if Chars'Length = 0 then
                  return;
               elsif Last /= No_Node and then To_String (Doc.Elements (Positive (Last)).Name) = "#text" then
                  Append (Doc.Elements.Reference (Positive (Last)).Text, Chars);
                  return;
               elsif Natural (Doc.Elements.Length) >= Max_Elements then
                  raise Parse_Error;
               end if;
               declare
                  Node : Element;
                  Id   : Node_Id;
               begin
                  Node.Name := To_Unbounded_String ("#text");
                  Node.Raw_Name := Node.Name;
                  Node.Foreign := True;
                  Node.Parent := Current;
                  Node.First_Attr := Natural (Doc.Attributes.Length) + 1;
                  Node.Text := To_Unbounded_String (Chars);
                  Doc.Elements.Append (Node);
                  Id := Node_Id (Doc.Elements.Length);
                  declare
                     P : Element renames Doc.Elements.Reference (Positive (Current));
                  begin
                     if P.Last_Child = No_Node then
                        P.First_Child := Id;
                     else
                        Doc.Elements.Reference (Positive (P.Last_Child)).Next_Sibling := Id;
                     end if;
                     P.Last_Child := Id;
                  end;
               end;
            end;
            return;
         end if;
         declare
            E : Element renames Doc.Elements.Reference (Positive (Current));
         begin
            if E.Keep_Text then
               if Expand_It then
                  Append (E.Text, Expand (Raw, False));
               else
                  Append (E.Text, Raw);
               end if;
            elsif Expand_It then
               --  Still checked, so a bad reference is an error everywhere.
               declare
                  Ignored : constant String := Expand (Raw, False);
               begin
                  null;
               end;
            end if;
         end;
      end Add_Text;

      procedure Read_Start_Tag is
         Raw   : constant String := Read_Name;
         Colon : Natural := 0;
         New_E : Element;
         Id    : Node_Id;
      begin
         if Root_Done then
            raise Parse_Error;
         end if;
         for I in Raw'Range loop
            if Raw (I) = ':' then
               Colon := I;
               exit;
            end if;
         end loop;
         New_E.Raw_Name := To_Unbounded_String (Raw);
         if Colon = 0 then
            New_E.Name := To_Unbounded_String (Raw);
         else
            New_E.Name := To_Unbounded_String (Raw (Colon + 1 .. Raw'Last));
            New_E.Foreign := Raw (Raw'First .. Colon - 1) /= "svg";
         end if;
         New_E.Keep_Text := All_Text or else (not New_E.Foreign and then To_String (New_E.Name) = "style");
         New_E.In_Text := not All_Text and then not New_E.Foreign
           and then (To_String (New_E.Name) = "text"
                     or else (Current /= No_Node and then Doc.Elements (Positive (Current)).In_Text));
         New_E.Parent := Current;
         New_E.First_Attr := Natural (Doc.Attributes.Length) + 1;
         --  The attributes.
         loop
            declare
               Had_Space : constant Boolean := not At_End and then Is_Space (Text (Pos));
            begin
               Skip_Space;
               exit when At_End or else Text (Pos) in '/' | '>';
               if not Had_Space then
                  raise Parse_Error;
               end if;
            end;
            declare
               Attr_Name : constant String := Read_Name;
            begin
               Skip_Space;
               if At_End or else Text (Pos) /= '=' then
                  raise Parse_Error;
               end if;
               Pos := Pos + 1;
               Skip_Space;
               declare
                  Raw_Value : constant String := Read_Quoted;
                  Stored    : constant String := (if Attr_Name = "xlink:href" then "href" else Attr_Name);
                  Value     : constant String := Expand (Raw_Value, True);
                  Duplicate : Boolean := False;
               begin
                  for I in New_E.First_Attr .. New_E.First_Attr + New_E.Attr_Count - 1 loop
                     if To_String (Doc.Attributes (I).Name) = Stored then
                        Duplicate := True;
                     end if;
                  end loop;
                  if not Duplicate then
                     Doc.Attributes.Append (Attribute'(To_Unbounded_String (Stored), To_Unbounded_String (Value)));
                     New_E.Attr_Count := New_E.Attr_Count + 1;
                  end if;
               end;
            end;
         end loop;
         if At_End then
            raise Parse_Error;
         end if;
         if Natural (Doc.Elements.Length) >= Max_Elements or else Depth >= Max_Depth then
            raise Parse_Error;
         end if;
         Doc.Elements.Append (New_E);
         Id := Node_Id (Doc.Elements.Length);
         if Current /= No_Node then
            declare
               P : Element renames Doc.Elements.Reference (Positive (Current));
            begin
               if P.Last_Child = No_Node then
                  P.First_Child := Id;
               else
                  Doc.Elements.Reference (Positive (P.Last_Child)).Next_Sibling := Id;
               end if;
               P.Last_Child := Id;
            end;
         else
            Root_Seen := True;
         end if;
         if Text (Pos) = '/' then
            Pos := Pos + 1;
            if At_End or else Text (Pos) /= '>' then
               raise Parse_Error;
            end if;
            Pos := Pos + 1;
            if Current = No_Node then
               Root_Done := True;
            end if;
         else
            Pos := Pos + 1;
            Current := Id;
            Depth := Depth + 1;
         end if;
      end Read_Start_Tag;

      procedure Read_End_Tag is
         Raw : constant String := Read_Name;
      begin
         Skip_Space;
         if At_End or else Text (Pos) /= '>' or else Current = No_Node
           or else To_String (Doc.Elements (Positive (Current)).Raw_Name) /= Raw
         then
            raise Parse_Error;
         end if;
         Pos := Pos + 1;
         Current := Doc.Elements (Positive (Current)).Parent;
         Depth := Depth - 1;
         if Current = No_Node then
            Root_Done := True;
         end if;
      end Read_End_Tag;

   begin
      Doc := (others => <>);
      Ok := False;
      --  A byte-order mark.
      if Looking_At ([Character'Val (16#EF#), Character'Val (16#BB#), Character'Val (16#BF#)]) then
         Pos := Pos + 3;
      end if;
      while not At_End loop
         if Root_Only and then Root_Seen then
            Ok := True;
            return;
         end if;
         if Text (Pos) = '<' then
            if Looking_At ("<?") then
               Skip_Past ("?>");
            elsif Looking_At ("<!--") then
               Pos := Pos + 4;
               Skip_Past ("-->");
            elsif Looking_At ("<![CDATA[") then
               Pos := Pos + 9;
               declare
                  Start : constant Natural := Pos;
               begin
                  Skip_Past ("]]>");
                  if Current = No_Node then
                     raise Parse_Error;
                  end if;
                  Add_Text (Text (Start .. Pos - 4), False);
               end;
            elsif Looking_At ("<!DOCTYPE") then
               if Root_Seen then
                  raise Parse_Error;
               end if;
               Pos := Pos + 9;
               Read_Doctype;
            elsif Looking_At ("</") then
               Pos := Pos + 2;
               Read_End_Tag;
            else
               Pos := Pos + 1;
               Read_Start_Tag;
            end if;
         else
            declare
               Start : constant Natural := Pos;
            begin
               while not At_End and then Text (Pos) /= '<' loop
                  Pos := Pos + 1;
               end loop;
               Add_Text (Text (Start .. Pos - 1), True);
            end;
         end if;
      end loop;
      Ok := Root_Done or else (Root_Only and then Root_Seen);
   exception
      --  Out of memory (Storage_Error) is not a parse failure: it goes on to
      --  the decode's handler, as Out_Of_Memory.
      when Parse_Error | Constraint_Error =>
         Doc := (others => <>);
         Ok := False;
   end Parse;

   function Root (Doc : Document) return Node_Id is
     (if Doc.Elements.Is_Empty then No_Node else 1);

   function Count (Doc : Document) return Natural is (Natural (Doc.Elements.Length));

   function Name (Doc : Document; N : Node_Id) return String is
     (To_String (Doc.Elements (Positive (N)).Name));

   function Is_Foreign (Doc : Document; N : Node_Id) return Boolean is (Doc.Elements (Positive (N)).Foreign);

   function Is_Text (Doc : Document; N : Node_Id) return Boolean is
     (N /= No_Node and then To_String (Doc.Elements (Positive (N)).Name) = "#text");

   function Previous_Sibling (Doc : Document; N : Node_Id) return Node_Id is
      P : constant Node_Id := Doc.Elements (Positive (N)).Parent;
      C : Node_Id := (if P = No_Node then No_Node else Doc.Elements (Positive (P)).First_Child);
   begin
      if C = N then
         return No_Node;
      end if;
      while C /= No_Node loop
         if Doc.Elements (Positive (C)).Next_Sibling = N then
            return C;
         end if;
         C := Doc.Elements (Positive (C)).Next_Sibling;
      end loop;
      return No_Node;
   end Previous_Sibling;

   function Parent (Doc : Document; N : Node_Id) return Node_Id is (Doc.Elements (Positive (N)).Parent);

   function First_Child (Doc : Document; N : Node_Id) return Node_Id is
     (Doc.Elements (Positive (N)).First_Child);

   function Next_Sibling (Doc : Document; N : Node_Id) return Node_Id is
     (Doc.Elements (Positive (N)).Next_Sibling);

   function Attribute_Count (Doc : Document; N : Node_Id) return Natural is
     (Doc.Elements (Positive (N)).Attr_Count);

   function Attribute_Name (Doc : Document; N : Node_Id; I : Positive) return String is
     (To_String (Doc.Attributes (Doc.Elements (Positive (N)).First_Attr + I - 1).Name));

   function Attribute_Value (Doc : Document; N : Node_Id; I : Positive) return String is
     (To_String (Doc.Attributes (Doc.Elements (Positive (N)).First_Attr + I - 1).Value));

   function Find (Doc : Document; N : Node_Id; Attribute : String) return Natural is
      E : Element renames Doc.Elements (Positive (N));
   begin
      for I in E.First_Attr .. E.First_Attr + E.Attr_Count - 1 loop
         if To_String (Doc.Attributes (I).Name) = Attribute then
            return I;
         end if;
      end loop;
      return 0;
   end Find;

   function Has (Doc : Document; N : Node_Id; Attribute : String) return Boolean is
     (Find (Doc, N, Attribute) /= 0);

   function Get (Doc : Document; N : Node_Id; Attribute : String) return String is
      I : constant Natural := Find (Doc, N, Attribute);
   begin
      return (if I = 0 then "" else To_String (Doc.Attributes (I).Value));
   end Get;

   function Text (Doc : Document; N : Node_Id) return String is (To_String (Doc.Elements (Positive (N)).Text));

end Imagelib.Codecs.SVG.XML;
