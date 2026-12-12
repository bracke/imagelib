with Ada.Numerics.Long_Elementary_Functions;

package body Imagelib.Codecs.SVG.Fonts.CFF is

   use Ada.Numerics.Long_Elementary_Functions;

   --  The largest INDEX counted.
   Max_Count : constant := 10_000_000;

   --  The string id the StandardEncoding gives a code, for seac.
   function SID_Of (Code : Natural) return Natural is
   begin
      case Code is
         when 32 .. 126 => return Code - 31;
         when 161 .. 175 => return Code - 65;
         when 177 .. 180 => return Code - 66;
         when 182 .. 189 => return Code - 67;
         when 191 => return 123;
         when 193 .. 200 => return Code - 69;
         when 202 .. 203 => return Code - 70;
         when 205 .. 208 => return Code - 71;
         when 225 => return 138;
         when 227 => return 139;
         when 232 .. 235 => return Code - 92;
         when 241 => return 144;
         when 245 => return 145;
         when 248 .. 251 => return Code - 102;
         when others => return 0;
      end case;
   end SID_Of;

   ---------------------------------------------------------------------------
   --  INDEXes and DICTs
   ---------------------------------------------------------------------------

   --  An offset of an INDEX's offset array.
   function Offset_Of (F : Face; X : Index_Info; I : Natural) return Natural is
      V : Long_Long_Integer := 0;
   begin
      for K in 0 .. X.Off_Size - 1 loop
         V := V * 256 + Long_Long_Integer (U8 (F, X.Offsets_At + I * X.Off_Size + K));
      end loop;
      return (if V > Long_Long_Integer (Natural'Last / 2) then 0 else Natural (V));
   end Offset_Of;

   --  Read an INDEX; Next is where what follows it starts.
   function Read_Index (F : Face; At_Offset : Natural; Version_2 : Boolean; Next : out Natural) return Index_Info is
      Header : constant Natural := (if Version_2 then 4 else 2);
      Count  : constant Natural := (if Version_2 then U32 (F, At_Offset) else U16 (F, At_Offset));
      X      : Index_Info;
   begin
      Next := At_Offset + Header;
      if Count = 0 or else Count > Max_Count then
         return X;
      end if;
      X.Off_Size := U8 (F, At_Offset + Header);
      if X.Off_Size not in 1 .. 4 then
         X.Off_Size := 0;
         return X;
      end if;
      X.Count := Count;
      X.Offsets_At := At_Offset + Header + 1;
      X.Data_At := X.Offsets_At + (Count + 1) * X.Off_Size - 1;
      Next := X.Data_At + Offset_Of (F, X, Count);
      return X;
   end Read_Index;

   --  Where item I of an INDEX lies.
   function Item (F : Face; X : Index_Info; I : Natural; First, Last : out Natural) return Boolean is
      A, B : Natural;
   begin
      First := 0;
      Last := 0;
      if I >= X.Count then
         return False;
      end if;
      A := Offset_Of (F, X, I);
      B := Offset_Of (F, X, I + 1);
      if A < 1 or else B < A or else not Has (F, X.Data_At + A, B - A) then
         return False;
      end if;
      First := X.Data_At + A;
      Last := X.Data_At + B;
      return True;
   end Item;

   type Operand_Array is array (0 .. 512) of Real;

   --  The values of the operators of a DICT that the outlines need.
   type Dict_Values is record
      Char_Strings  : Natural := 0;
      Private_Size  : Natural := 0;
      Private_At    : Natural := 0;
      FD_Array      : Natural := 0;
      FD_Select     : Natural := 0;
      Charset       : Natural := 0;
      VStore        : Natural := 0;
      Subrs         : Natural := 0;
      VS_Index      : Natural := 0;
      Type_2        : Boolean := True;
   end record;

   function To_Natural (V : Real) return Natural is
     (if V <= 0.0 or else V >= Real (Natural'Last / 2) then 0 else Natural (Real'Truncation (V)));

   --  Read a DICT's operators from First to Last.
   procedure Read_Dict (F : Face; C : CFF_Info; First, Last : Natural; Values : in out Dict_Values) is
      Stack : Operand_Array := [others => 0.0];
      Top   : Natural := 0;
      Pos   : Natural := First;
      K     : Natural := (if C.Region_Sets > 0 then C.Regions (0) else 0);

      procedure Push (V : Real) is
      begin
         if Top <= Stack'Last then
            Stack (Top) := V;
            Top := Top + 1;
         end if;
      end Push;
   begin
      while Pos < Last and then Has (F, Pos, 1) loop
         declare
            B0 : constant Natural := U8 (F, Pos);
         begin
            if B0 in 32 .. 246 then
               Push (Real (B0 - 139));
               Pos := Pos + 1;
            elsif B0 in 247 .. 250 then
               Push (Real ((B0 - 247) * 256 + U8 (F, Pos + 1) + 108));
               Pos := Pos + 2;
            elsif B0 in 251 .. 254 then
               Push (Real (-((B0 - 251) * 256) - U8 (F, Pos + 1) - 108));
               Pos := Pos + 2;
            elsif B0 = 28 then
               Push (Real (I16 (F, Pos + 1)));
               Pos := Pos + 3;
            elsif B0 = 29 then
               Push (Real (I16 (F, Pos + 1)) * 65_536.0 + Real (U16 (F, Pos + 3)));
               Pos := Pos + 5;
            elsif B0 = 30 then
               --  A real: nibbles to the end marker; only its integer part
               --  matters to the operators read here.
               Pos := Pos + 1;
               loop
                  exit when Pos >= Last;
                  declare
                     B : constant Natural := U8 (F, Pos);
                  begin
                     Pos := Pos + 1;
                     exit when B mod 16 = 15 or else B / 16 = 15;
                  end;
               end loop;
               Push (0.0);
            elsif B0 <= 21 or else B0 in 22 .. 24 then
               declare
                  Op : Natural := B0;
               begin
                  Pos := Pos + 1;
                  if B0 = 12 then
                     Op := 1_200 + U8 (F, Pos);
                     Pos := Pos + 1;
                  end if;
                  case Op is
                     when 17 =>
                        Values.Char_Strings := (if Top >= 1 then To_Natural (Stack (Top - 1)) else 0);
                     when 18 =>
                        if Top >= 2 then
                           Values.Private_Size := To_Natural (Stack (Top - 2));
                           Values.Private_At := To_Natural (Stack (Top - 1));
                        end if;
                     when 15 =>
                        Values.Charset := (if Top >= 1 then To_Natural (Stack (Top - 1)) else 0);
                     when 19 =>
                        Values.Subrs := (if Top >= 1 then To_Natural (Stack (Top - 1)) else 0);
                     when 24 =>
                        Values.VStore := (if Top >= 1 then To_Natural (Stack (Top - 1)) else 0);
                     when 22 =>
                        if Top >= 1 then
                           Values.VS_Index := To_Natural (Stack (Top - 1));
                           K := (if Values.VS_Index < C.Region_Sets then C.Regions (Values.VS_Index) else 0);
                        end if;
                     when 23 =>
                        --  blend: n defaults, n * K deltas, n; the defaults stay.
                        if Top >= 1 then
                           declare
                              N : constant Natural := To_Natural (Stack (Top - 1));
                           begin
                              if N * (K + 1) + 1 <= Top then
                                 Top := Top - 1 - N * K;
                              else
                                 Top := 0;
                              end if;
                           end;
                        end if;
                     when 1_206 =>
                        Values.Type_2 := Top >= 1 and then Stack (Top - 1) = 2.0;
                     when 1_236 =>
                        Values.FD_Array := (if Top >= 1 then To_Natural (Stack (Top - 1)) else 0);
                     when 1_237 =>
                        Values.FD_Select := (if Top >= 1 then To_Natural (Stack (Top - 1)) else 0);
                     when others =>
                        null;
                  end case;
                  if Op /= 23 then
                     Top := 0;
                  end if;
               end;
            else
               --  Reserved: the rest cannot be read.
               return;
            end if;
         end;
      end loop;
   end Read_Dict;

   procedure Parse (F : in out Face) is
      C         : CFF_Info renames F.CFF;
      T         : Natural := Table (F, "CFF ");
      Next      : Natural;
      Top_First, Top_Last : Natural;
      Top       : Dict_Values;
   begin
      C := (others => <>);
      if T = 0 then
         T := Table (F, "CFF2");
         if T = 0 then
            return;
         end if;
         C.Version_2 := True;
      end if;
      if C.Version_2 then
         if U8 (F, T) /= 2 then
            return;
         end if;
         Top_First := T + U8 (F, T + 2);
         Top_Last := Top_First + U16 (F, T + 3);
         C.Global_Subrs := Read_Index (F, Top_Last, True, Next);
      else
         if U8 (F, T) /= 1 then
            return;
         end if;
         declare
            Names    : constant Index_Info := Read_Index (F, T + U8 (F, T + 2), False, Next);
            Top_Dict : constant Index_Info := Read_Index (F, Next, False, Next);
            Strings  : constant Index_Info := Read_Index (F, Next, False, Next);
            pragma Unreferenced (Names, Strings);
         begin
            if not Item (F, Top_Dict, 0, Top_First, Top_Last) then
               return;
            end if;
            C.Global_Subrs := Read_Index (F, Next, False, Next);
         end;
      end if;
      --  CFF2's variation store first: the top DICT has no blends, but the
      --  private ones do.
      Read_Dict (F, C, Top_First, Top_Last, Top);
      if not Top.Type_2 or else Top.Char_Strings = 0 then
         return;
      end if;
      if C.Version_2 and then Top.VStore > 0 then
         declare
            Store : constant Natural := T + Top.VStore + 2;
            Count : constant Natural := Natural'Min (U16 (F, Store + 6), Max_Regions);
         begin
            for I in 0 .. Count - 1 loop
               C.Regions (I) := U16 (F, Store + U32 (F, Store + 8 + 4 * I) + 4);
            end loop;
            C.Region_Sets := Count;
         end;
      end if;
      C.Char_Strings := Read_Index (F, T + Top.Char_Strings, C.Version_2, Next);
      C.Charset := (if Top.Charset > 2 then T + Top.Charset else Top.Charset);
      --  Each font dict's private DICT and its local subroutines.
      declare
         procedure Read_Private (FD : Natural; Size, At_Offset : Natural) is
            Values : Dict_Values;
         begin
            if Size = 0 or else not Has (F, T + At_Offset, Size) then
               return;
            end if;
            Read_Dict (F, C, T + At_Offset, T + At_Offset + Size, Values);
            C.VS_Index (FD) := Values.VS_Index;
            if Values.Subrs > 0 then
               C.Local_Subrs (FD) := Read_Index (F, T + At_Offset + Values.Subrs, C.Version_2, Next);
            end if;
         end Read_Private;
      begin
         if Top.FD_Array > 0 then
            declare
               Dicts : constant Index_Info := Read_Index (F, T + Top.FD_Array, C.Version_2, Next);
               First, Last : Natural;
            begin
               C.FD_Count := Natural'Min (Dicts.Count, Max_Font_Dicts);
               for FD in 0 .. C.FD_Count - 1 loop
                  if Item (F, Dicts, FD, First, Last) then
                     declare
                        Values : Dict_Values;
                     begin
                        Read_Dict (F, C, First, Last, Values);
                        Read_Private (FD, Values.Private_Size, Values.Private_At);
                     end;
                  end if;
               end loop;
               if Top.FD_Select > 0 then
                  C.FD_Select := T + Top.FD_Select;
               end if;
            end;
         else
            C.FD_Count := 1;
            Read_Private (0, Top.Private_Size, Top.Private_At);
         end if;
      end;
      C.Present := C.Char_Strings.Count > 0;
   exception
      when others =>
         C.Present := False;
   end Parse;

   --  The font dict of a glyph.
   function Font_Dict (F : Face; Glyph : Natural) return Natural is
      C   : CFF_Info renames F.CFF;
      FDS : constant Natural := C.FD_Select;
      Result : Natural := 0;
   begin
      if FDS = 0 then
         return 0;
      end if;
      case U8 (F, FDS) is
         when 0 =>
            Result := U8 (F, FDS + 1 + Glyph);
         when 3 | 4 =>
            declare
               Wide   : constant Boolean := U8 (F, FDS) = 4;
               Ranges : constant Natural :=
                 Natural'Min ((if Wide then U32 (F, FDS + 1) else U16 (F, FDS + 1)), 65_536);
               Size   : constant Natural := (if Wide then 6 else 3);
               First  : constant Natural := FDS + (if Wide then 5 else 3);

               function Start (I : Natural) return Natural is
                 (if Wide then U32 (F, First + Size * I) else U16 (F, First + Size * I));
               function Dict (I : Natural) return Natural is
                 (if Wide then U16 (F, First + Size * I + 4) else U8 (F, First + Size * I + 2));

               Low  : Integer := 0;
               High : Integer := Ranges - 1;
            begin
               --  The last range starting at or before the glyph.
               while Low <= High loop
                  declare
                     Mid : constant Integer := (Low + High) / 2;
                  begin
                     if Start (Mid) <= Glyph then
                        Result := Dict (Mid);
                        Low := Mid + 1;
                     else
                        High := Mid - 1;
                     end if;
                  end;
               end loop;
            end;
         when others =>
            null;
      end case;
      return (if Result < C.FD_Count then Result else 0);
   end Font_Dict;

   --  The glyph a string id names, through the charset (for seac).
   function Glyph_Of_SID (F : Face; SID : Natural) return Natural is
      C  : CFF_Info renames F.CFF;
      CS : constant Natural := C.Charset;
      N  : constant Natural := C.Char_Strings.Count;
   begin
      if SID = 0 then
         return 0;
      elsif CS = 0 then
         return (if SID < N then SID else 0);
      elsif CS <= 2 then
         return 0;
      end if;
      declare
         Format : constant Natural := U8 (F, CS);
         Pos    : Natural := CS + 1;
         Glyph  : Natural := 1;
      begin
         while Glyph < N loop
            case Format is
               when 0 =>
                  if U16 (F, Pos) = SID then
                     return Glyph;
                  end if;
                  Pos := Pos + 2;
                  Glyph := Glyph + 1;
               when 1 | 2 =>
                  declare
                     First : constant Natural := U16 (F, Pos);
                     Left  : constant Natural := (if Format = 1 then U8 (F, Pos + 2) else U16 (F, Pos + 2));
                  begin
                     if SID >= First and then SID <= First + Left then
                        return Glyph + SID - First;
                     end if;
                     Glyph := Glyph + Left + 1;
                     Pos := Pos + (if Format = 1 then 3 else 4);
                  end;
               when others =>
                  return 0;
            end case;
            exit when not Has (F, Pos, 1);
         end loop;
      end;
      return 0;
   end Glyph_Of_SID;

   function Bias (Count : Natural) return Natural is
     (if Count < 1_240 then 107 elsif Count < 33_900 then 1_131 else 32_768);

   ---------------------------------------------------------------------------
   --  Charstrings
   ---------------------------------------------------------------------------

   --  Values are kept to this, so no arithmetic of a hostile charstring
   --  overflows.
   Limit : constant Real := 1.0E30;

   function Clamp (V : Real) return Real is (Real'Max (-Limit, Real'Min (Limit, V)));

   procedure Outline (F : Face; Glyph : Natural; M : Matrix; P : in out Path; Budget : in out Natural) is
      C : CFF_Info renames F.CFF;

      --  One glyph's charstring through matrix T; Accented when it is a
      --  seac component, which may not be one again.
      procedure Draw (G : Natural; T : Matrix; Accented : Boolean) is
         Max_Stack : constant Natural := (if C.Version_2 then 513 else 48);
         Stack     : Operand_Array := [others => 0.0];
         Top       : Natural := 0;
         X, Y      : Real := 0.0;
         Open      : Boolean := False;
         Stems     : Natural := 0;
         Width_Done : Boolean := C.Version_2;
         Ops       : Natural := 0;
         Done      : Boolean := False;
         Transient : array (0 .. 31) of Real := [others => 0.0];
         FD        : constant Natural := Font_Dict (F, G);
         Local     : constant Index_Info := C.Local_Subrs (FD);
         K         : Natural :=
           (if C.Version_2 and then C.VS_Index (FD) < C.Region_Sets then C.Regions (C.VS_Index (FD)) else 0);

         procedure Push (V : Real) is
         begin
            if Top >= Max_Stack then
               Done := True;
            else
               Stack (Top) := Clamp (V);
               Top := Top + 1;
            end if;
         end Push;

         function Pop return Real is
         begin
            if Top = 0 then
               Done := True;
               return 0.0;
            end if;
            Top := Top - 1;
            return Stack (Top);
         end Pop;

         function Spend (Points : Natural) return Boolean is
         begin
            if Budget < Points then
               Budget := 0;
               Done := True;
               return False;
            end if;
            Budget := Budget - Points;
            return True;
         end Spend;

         procedure Move (DX, DY : Real) is
         begin
            if Open then
               Close_Path (P);
            end if;
            X := Clamp (X + DX);
            Y := Clamp (Y + DY);
            if Spend (1) then
               Move_To (P, Apply (T, (X, Y)));
               Open := True;
            end if;
         end Move;

         procedure Start is
         begin
            if not Open and then Spend (1) then
               Move_To (P, Apply (T, (X, Y)));
               Open := True;
            end if;
         end Start;

         procedure Line (DX, DY : Real) is
         begin
            Start;
            X := Clamp (X + DX);
            Y := Clamp (Y + DY);
            if Spend (1) then
               Line_To (P, Apply (T, (X, Y)));
            end if;
         end Line;

         procedure Curve (DX1, DY1, DX2, DY2, DX3, DY3 : Real) is
            X1, Y1, X2, Y2 : Real;
         begin
            Start;
            X1 := Clamp (X + DX1);
            Y1 := Clamp (Y + DY1);
            X2 := Clamp (X1 + DX2);
            Y2 := Clamp (Y1 + DY2);
            X := Clamp (X2 + DX3);
            Y := Clamp (Y2 + DY3);
            if Spend (3) then
               Curve_To (P, Apply (T, (X1, Y1)), Apply (T, (X2, Y2)), Apply (T, (X, Y)));
            end if;
         end Curve;

         --  The arguments from First: the width, when the first
         --  stack-clearing operator has one argument too many, is skipped.
         function First_Argument (Expected_Odd : Boolean; Plain : Natural) return Natural is
            Skip : Boolean := False;
         begin
            if not Width_Done then
               Width_Done := True;
               Skip := (if Expected_Odd then Top mod 2 = 1 else Top > Plain);
            end if;
            return (if Skip then 1 else 0);
         end First_Argument;

         function S (I : Natural) return Real is (if I < Top then Stack (I) else 0.0);

         procedure Run (First, Last : Natural; Depth : Natural);

         procedure Call (Subrs : Index_Info; Depth : Natural) is
            Index : constant Real := Pop;
            A, B  : Natural;
            N     : constant Integer := Integer (Real'Max (-1.0E6, Real'Min (1.0E6, Index))) + Bias (Subrs.Count);
         begin
            if Depth >= Max_Nesting or else N < 0 or else not Item (F, Subrs, N, A, B) then
               Done := True;
               return;
            end if;
            Run (A, B, Depth + 1);
         end Call;

         procedure Run (First, Last : Natural; Depth : Natural) is
            Pos : Natural := First;
         begin
            while Pos < Last and then not Done loop
               declare
                  B0 : constant Natural := U8 (F, Pos);
               begin
                  if B0 >= 32 then
                     if B0 <= 246 then
                        Push (Real (B0 - 139));
                        Pos := Pos + 1;
                     elsif B0 <= 250 then
                        Push (Real ((B0 - 247) * 256 + U8 (F, Pos + 1) + 108));
                        Pos := Pos + 2;
                     elsif B0 <= 254 then
                        Push (Real (-((B0 - 251) * 256) - U8 (F, Pos + 1) - 108));
                        Pos := Pos + 2;
                     else
                        Push (Real (I16 (F, Pos + 1)) + Real (U16 (F, Pos + 3)) / 65_536.0);
                        Pos := Pos + 5;
                     end if;
                  elsif B0 = 28 then
                     Push (Real (I16 (F, Pos + 1)));
                     Pos := Pos + 3;
                  else
                     Pos := Pos + 1;
                     Ops := Ops + 1;
                     if Ops > Max_Operators then
                        Done := True;
                        return;
                     end if;
                     case B0 is
                        when 1 | 3 | 18 | 23 =>
                           Stems := Stems + (Top - First_Argument (True, 0)) / 2;
                           Top := 0;
                        when 19 | 20 =>
                           Stems := Stems + (Top - First_Argument (True, 0)) / 2;
                           Top := 0;
                           Pos := Pos + (Natural'Min (Stems, 1_000) + 7) / 8;
                        when 21 =>
                           declare
                              A : constant Natural := First_Argument (False, 2);
                           begin
                              Move (S (A), S (A + 1));
                           end;
                           Top := 0;
                        when 22 =>
                           Move (S (First_Argument (False, 1)), 0.0);
                           Top := 0;
                        when 4 =>
                           Move (0.0, S (First_Argument (False, 1)));
                           Top := 0;
                        when 5 =>
                           declare
                              I : Natural := 0;
                           begin
                              while I + 1 < Top loop
                                 Line (S (I), S (I + 1));
                                 I := I + 2;
                              end loop;
                           end;
                           Top := 0;
                        when 6 | 7 =>
                           declare
                              Horizontal : Boolean := B0 = 6;
                           begin
                              for I in 0 .. Top - 1 loop
                                 if Horizontal then
                                    Line (S (I), 0.0);
                                 else
                                    Line (0.0, S (I));
                                 end if;
                                 Horizontal := not Horizontal;
                              end loop;
                           end;
                           Top := 0;
                        when 8 =>
                           declare
                              I : Natural := 0;
                           begin
                              while I + 5 < Top loop
                                 Curve (S (I), S (I + 1), S (I + 2), S (I + 3), S (I + 4), S (I + 5));
                                 I := I + 6;
                              end loop;
                           end;
                           Top := 0;
                        when 24 =>
                           declare
                              I : Natural := 0;
                           begin
                              while I + 7 < Top loop
                                 Curve (S (I), S (I + 1), S (I + 2), S (I + 3), S (I + 4), S (I + 5));
                                 I := I + 6;
                              end loop;
                              Line (S (I), S (I + 1));
                           end;
                           Top := 0;
                        when 25 =>
                           declare
                              I : Natural := 0;
                           begin
                              while I + 7 < Top loop
                                 Line (S (I), S (I + 1));
                                 I := I + 2;
                              end loop;
                              Curve (S (I), S (I + 1), S (I + 2), S (I + 3), S (I + 4), S (I + 5));
                           end;
                           Top := 0;
                        when 26 | 27 =>
                           declare
                              I     : Natural := Top mod 4;
                              Extra : Real := (if Top mod 2 = 1 then S (0) else 0.0);
                           begin
                              I := (if Top mod 2 = 1 then 1 else 0);
                              while I + 3 < Top loop
                                 if B0 = 26 then
                                    Curve (Extra, S (I), S (I + 1), S (I + 2), 0.0, S (I + 3));
                                 else
                                    Curve (S (I), Extra, S (I + 1), S (I + 2), S (I + 3), 0.0);
                                 end if;
                                 Extra := 0.0;
                                 I := I + 4;
                              end loop;
                           end;
                           Top := 0;
                        when 30 | 31 =>
                           declare
                              I          : Natural := 0;
                              Horizontal : Boolean := B0 = 31;
                           begin
                              while I + 3 < Top loop
                                 declare
                                    Last_One : constant Boolean := Top - I = 5;
                                    Final    : constant Real := (if Last_One then S (I + 4) else 0.0);
                                 begin
                                    if Horizontal then
                                       Curve (S (I), 0.0, S (I + 1), S (I + 2), Final, S (I + 3));
                                    else
                                       Curve (0.0, S (I), S (I + 1), S (I + 2), S (I + 3), Final);
                                    end if;
                                    I := I + (if Last_One then 5 else 4);
                                    Horizontal := not Horizontal;
                                 end;
                              end loop;
                           end;
                           Top := 0;
                        when 10 =>
                           Call (Local, Depth);
                        when 29 =>
                           Call (C.Global_Subrs, Depth);
                        when 11 =>
                           return;
                        when 14 =>
                           declare
                              A : constant Natural := (if not Width_Done and then Top in 1 | 5 then 1 else 0);
                           begin
                              Width_Done := True;
                              if Open then
                                 Close_Path (P);
                                 Open := False;
                              end if;
                              if Top - A = 4 and then not Accented then
                                 --  seac: a base and an accent by their codes.
                                 declare
                                    Base_G   : constant Natural :=
                                      Glyph_Of_SID (F, SID_Of (To_Natural (S (A + 2)) mod 256));
                                    Accent_G : constant Natural :=
                                      Glyph_Of_SID (F, SID_Of (To_Natural (S (A + 3)) mod 256));
                                    AX       : constant Real := S (A);
                                    AY       : constant Real := S (A + 1);
                                 begin
                                    Done := True;
                                    if Base_G > 0 then
                                       Draw (Base_G, T, True);
                                    end if;
                                    if Accent_G > 0 then
                                       Draw (Accent_G, T * Translation (AX, AY), True);
                                    end if;
                                 end;
                              end if;
                           end;
                           Done := True;
                        when 15 =>
                           --  vsindex
                           declare
                              I : constant Natural := To_Natural (Pop);
                           begin
                              K := (if I < C.Region_Sets then C.Regions (I) else 0);
                              Top := 0;
                           end;
                        when 16 =>
                           --  blend: n defaults, n * K deltas, n; the defaults stay.
                           declare
                              N : constant Natural := To_Natural (Pop);
                           begin
                              if N * (K + 1) <= Top then
                                 Top := Top - N * K;
                              else
                                 Done := True;
                              end if;
                           end;
                        when 12 =>
                           declare
                              E : constant Natural := U8 (F, Pos);
                           begin
                              Pos := Pos + 1;
                              case E is
                                 when 35 =>
                                    Curve (S (0), S (1), S (2), S (3), S (4), S (5));
                                    Curve (S (6), S (7), S (8), S (9), S (10), S (11));
                                    Top := 0;
                                 when 34 =>
                                    Curve (S (0), 0.0, S (1), S (2), S (3), 0.0);
                                    Curve (S (4), 0.0, S (5), -S (2), S (6), 0.0);
                                    Top := 0;
                                 when 36 =>
                                    Curve (S (0), S (1), S (2), S (3), S (4), 0.0);
                                    Curve (S (5), 0.0, S (6), S (7), S (8), -(S (1) + S (3) + S (7)));
                                    Top := 0;
                                 when 37 =>
                                    declare
                                       DX : constant Real := S (0) + S (2) + S (4) + S (6) + S (8);
                                       DY : constant Real := S (1) + S (3) + S (5) + S (7) + S (9);
                                    begin
                                       Curve (S (0), S (1), S (2), S (3), S (4), S (5));
                                       if abs DX > abs DY then
                                          Curve (S (6), S (7), S (8), S (9), S (10), -DY);
                                       else
                                          Curve (S (6), S (7), S (8), S (9), -DX, S (10));
                                       end if;
                                    end;
                                    Top := 0;
                                 when 3 | 4 =>
                                    declare
                                       B : constant Real := Pop;
                                       A : constant Real := Pop;
                                    begin
                                       Push ((if (if E = 3 then A /= 0.0 and then B /= 0.0
                                                  else A /= 0.0 or else B /= 0.0) then 1.0 else 0.0));
                                    end;
                                 when 5 =>
                                    Push ((if Pop = 0.0 then 1.0 else 0.0));
                                 when 9 =>
                                    Push (abs Pop);
                                 when 10 =>
                                    Push (Pop + Pop);
                                 when 11 =>
                                    declare
                                       B : constant Real := Pop;
                                       A : constant Real := Pop;
                                    begin
                                       Push (A - B);
                                    end;
                                 when 12 =>
                                    declare
                                       B : constant Real := Pop;
                                       A : constant Real := Pop;
                                    begin
                                       Push ((if B = 0.0 then 0.0 else A / B));
                                    end;
                                 when 14 =>
                                    Push (-Pop);
                                 when 15 =>
                                    Push ((if Pop = Pop then 1.0 else 0.0));
                                 when 18 =>
                                    declare
                                       Unused : constant Real := Pop;
                                    begin
                                       null;
                                    end;
                                 when 20 =>
                                    declare
                                       I : constant Real := Pop;
                                       V : constant Real := Pop;
                                    begin
                                       if I >= 0.0 and then I <= 31.0 then
                                          Transient (Natural (Real'Truncation (I))) := V;
                                       end if;
                                    end;
                                 when 21 =>
                                    declare
                                       I : constant Real := Pop;
                                    begin
                                       Push ((if I >= 0.0 and then I <= 31.0
                                              then Transient (Natural (Real'Truncation (I))) else 0.0));
                                    end;
                                 when 22 =>
                                    declare
                                       V2 : constant Real := Pop;
                                       V1 : constant Real := Pop;
                                       S2 : constant Real := Pop;
                                       S1 : constant Real := Pop;
                                    begin
                                       Push ((if V1 <= V2 then S1 else S2));
                                    end;
                                 when 23 =>
                                    Push (0.5);
                                 when 24 =>
                                    Push (Pop * Pop);
                                 when 26 =>
                                    declare
                                       V : constant Real := Pop;
                                    begin
                                       Push ((if V > 0.0 then Sqrt (V) else 0.0));
                                    end;
                                 when 27 =>
                                    declare
                                       V : constant Real := Pop;
                                    begin
                                       Push (V);
                                       Push (V);
                                    end;
                                 when 28 =>
                                    declare
                                       B : constant Real := Pop;
                                       A : constant Real := Pop;
                                    begin
                                       Push (B);
                                       Push (A);
                                    end;
                                 when 29 =>
                                    declare
                                       I : constant Integer := Integer (Real'Max (-1.0, Real'Min (1_000.0, Pop)));
                                    begin
                                       if Top = 0 then
                                          Done := True;
                                       else
                                          Push (Stack (Top - 1 - (if I < 0 or else I >= Top then 0 else I)));
                                       end if;
                                    end;
                                 when 30 =>
                                    declare
                                       J : constant Integer := Integer (Real'Max (-1.0E4, Real'Min (1.0E4, Pop)));
                                       N : constant Integer := Integer (Real'Max (0.0, Real'Min (1_000.0, Pop)));
                                    begin
                                       if N > 0 and then N <= Top then
                                          declare
                                             Part  : constant Operand_Array := Stack;
                                             Base  : constant Natural := Top - N;
                                          begin
                                             for I in 0 .. N - 1 loop
                                                Stack (Base + (I + J) mod N) := Part (Base + I);
                                             end loop;
                                          end;
                                       end if;
                                    end;
                                 when others =>
                                    Top := 0;
                              end case;
                           end;
                        when others =>
                           Top := 0;
                     end case;
                  end if;
               end;
            end loop;
         end Run;

         First, Last : Natural;
      begin
         if Item (F, C.Char_Strings, G, First, Last) then
            Run (First, Last, 0);
         end if;
         if Open then
            Close_Path (P);
         end if;
      end Draw;
   begin
      if C.Present then
         Draw (Glyph, M, False);
      end if;
   exception
      when others =>
         null;
   end Outline;

end Imagelib.Codecs.SVG.Fonts.CFF;
