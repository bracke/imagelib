with Ada.Unchecked_Deallocation;
with Imagelib.Failures;

package body Imagelib.Codecs.TIFF.Fax is

   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   subtype Offset is Ada.Streams.Stream_Element_Offset;
   subtype Big is Long_Long_Integer;

   ---------------------------------------------------------------------------
   --  Codes
   ---------------------------------------------------------------------------

   --  A code of Length bits, Bits its value, and what it stands for: a run
   --  length (a make-up one from 64 up), a mode, or End_Of_Line.
   type Code is record
      Length : Natural;
      Bits   : Natural;
      Value  : Integer;
   end record;

   type Code_List is array (Positive range <>) of Code;

   End_Of_Line : constant := -1;

   --  The modes' values: vertical ones 0 .. 6 (VL3 .. VR3: a1 is b1 + Value
   --  - 3), then pass and horizontal; 9 is the extension to uncompressed
   --  mode.
   Pass       : constant := 7;
   Horizontal : constant := 8;

   --  T.4's tables: terminating codes 0 .. 63, make-up codes 64 .. 1728,
   --  the extended make-up codes 1792 .. 2560 both colours share, and EOL.
   White_Codes : constant Code_List :=
     [(8, 53, 0), (6, 7, 1), (4, 7, 2), (4, 8, 3), (4, 11, 4), (4, 12, 5),
      (4, 14, 6), (4, 15, 7), (5, 19, 8), (5, 20, 9), (5, 7, 10), (5, 8, 11), (6, 8, 12), (6, 3, 13), (6, 52, 14),
      (6, 53, 15), (6, 42, 16), (6, 43, 17), (7, 39, 18), (7, 12, 19), (7, 8, 20), (7, 23, 21), (7, 3, 22),
      (7, 4, 23), (7, 40, 24), (7, 43, 25), (7, 19, 26), (7, 36, 27), (7, 24, 28), (8, 2, 29), (8, 3, 30),
      (8, 26, 31), (8, 27, 32), (8, 18, 33), (8, 19, 34), (8, 20, 35), (8, 21, 36), (8, 22, 37), (8, 23, 38),
      (8, 40, 39), (8, 41, 40), (8, 42, 41), (8, 43, 42), (8, 44, 43), (8, 45, 44), (8, 4, 45), (8, 5, 46),
      (8, 10, 47), (8, 11, 48), (8, 82, 49), (8, 83, 50), (8, 84, 51), (8, 85, 52), (8, 36, 53), (8, 37, 54),
      (8, 88, 55), (8, 89, 56), (8, 90, 57), (8, 91, 58), (8, 74, 59), (8, 75, 60), (8, 50, 61), (8, 51, 62),
      (8, 52, 63), (5, 27, 64), (5, 18, 128), (6, 23, 192), (7, 55, 256), (8, 54, 320), (8, 55, 384), (8, 100, 448),
      (8, 101, 512), (8, 104, 576), (8, 103, 640), (9, 204, 704), (9, 205, 768), (9, 210, 832), (9, 211, 896),
      (9, 212, 960), (9, 213, 1024), (9, 214, 1088), (9, 215, 1152), (9, 216, 1216), (9, 217, 1280), (9, 218, 1344),
      (9, 219, 1408), (9, 152, 1472), (9, 153, 1536), (9, 154, 1600), (6, 24, 1664), (9, 155, 1728), (11, 8, 1792),
      (11, 12, 1856), (11, 13, 1920), (12, 18, 1984), (12, 19, 2048), (12, 20, 2112), (12, 21, 2176), (12, 22, 2240),
      (12, 23, 2304), (12, 28, 2368), (12, 29, 2432), (12, 30, 2496), (12, 31, 2560), (12, 1, -1)];
   Black_Codes : constant Code_List :=
     [(10, 55, 0), (3, 2, 1), (2, 3, 2), (2, 2, 3), (3, 3, 4), (4, 3, 5),
      (4, 2, 6), (5, 3, 7), (6, 5, 8), (6, 4, 9), (7, 4, 10), (7, 5, 11), (7, 7, 12), (8, 4, 13), (8, 7, 14),
      (9, 24, 15), (10, 23, 16), (10, 24, 17), (10, 8, 18), (11, 103, 19), (11, 104, 20), (11, 108, 21),
      (11, 55, 22), (11, 40, 23), (11, 23, 24), (11, 24, 25), (12, 202, 26), (12, 203, 27), (12, 204, 28),
      (12, 205, 29), (12, 104, 30), (12, 105, 31), (12, 106, 32), (12, 107, 33), (12, 210, 34), (12, 211, 35),
      (12, 212, 36), (12, 213, 37), (12, 214, 38), (12, 215, 39), (12, 108, 40), (12, 109, 41), (12, 218, 42),
      (12, 219, 43), (12, 84, 44), (12, 85, 45), (12, 86, 46), (12, 87, 47), (12, 100, 48), (12, 101, 49),
      (12, 82, 50), (12, 83, 51), (12, 36, 52), (12, 55, 53), (12, 56, 54), (12, 39, 55), (12, 40, 56), (12, 88, 57),
      (12, 89, 58), (12, 43, 59), (12, 44, 60), (12, 90, 61), (12, 102, 62), (12, 103, 63), (10, 15, 64),
      (12, 200, 128), (12, 201, 192), (12, 91, 256), (12, 51, 320), (12, 52, 384), (12, 53, 448), (13, 108, 512),
      (13, 109, 576), (13, 74, 640), (13, 75, 704), (13, 76, 768), (13, 77, 832), (13, 114, 896), (13, 115, 960),
      (13, 116, 1024), (13, 117, 1088), (13, 118, 1152), (13, 119, 1216), (13, 82, 1280), (13, 83, 1344),
      (13, 84, 1408), (13, 85, 1472), (13, 90, 1536), (13, 91, 1600), (13, 100, 1664), (13, 101, 1728),
      (11, 8, 1792), (11, 12, 1856), (11, 13, 1920), (12, 18, 1984), (12, 19, 2048), (12, 20, 2112), (12, 21, 2176),
      (12, 22, 2240), (12, 23, 2304), (12, 28, 2368), (12, 29, 2432), (12, 30, 2496), (12, 31, 2560), (12, 1, -1)];

   --  T.4's modes, with EOL.
   Mode_Codes : constant Code_List :=
     [(4, 1, 7), (3, 1, 8), (1, 1, 3), (3, 3, 4), (6, 3, 5), (7, 3, 6),
      (3, 2, 2), (6, 2, 1), (7, 2, 0), (7, 1, 9), (12, 1, -1)];

   --  Longest code, the bits each lookup looks at.
   Look : constant := 13;

   --  For every Look bits, the code they begin with: its length (0 for
   --  none) and value.
   type Decoding is record
      Length : Natural := 0;
      Value  : Integer := 0;
   end record;

   type Lookup is array (0 .. 2 ** Look - 1) of Decoding;

   function Table_Of (Codes : Code_List) return Lookup is
      Result : Lookup;
   begin
      for C of Codes loop
         declare
            Spare : constant Natural := Look - C.Length;
         begin
            for Tail in 0 .. 2 ** Spare - 1 loop
               Result (C.Bits * 2 ** Spare + Tail) := (C.Length, C.Value);
            end loop;
         end;
      end loop;
      return Result;
   end Table_Of;

   White : constant Lookup := Table_Of (White_Codes);
   Black : constant Lookup := Table_Of (Black_Codes);
   Modes : constant Lookup := Table_Of (Mode_Codes);

   ---------------------------------------------------------------------------
   --  Decoding
   ---------------------------------------------------------------------------

   --  The changing elements of a row: where its colour changes, the first
   --  from white to black, then alternately, in increasing order.
   type Positions is array (Natural range <>) of Natural;
   type Positions_Access is access Positions;
   procedure Free is new Ada.Unchecked_Deallocation (Positions, Positions_Access);

   procedure Decompress
     (Input  : Byte_Array;
      Scheme : Coding;
      Two_D  : Boolean;
      Width  : Positive;
      Output : out Byte_Array;
      Ok     : out Boolean)
   is
      Row_Bytes : constant Offset := Offset (Width + 7) / 8;
      Rows      : constant Offset := Output'Length / Row_Bytes;
      Total     : constant Big := 8 * Big (Input'Length);
      Position  : Big := 0;  --  The next bit, counted from Input'First's first

      --  The row above, its changes followed by Width four times, and the
      --  row being decoded, Cur_Count changes. Cancelling equal changes
      --  keeps them strictly increasing, so at most Width.
      Ref, Cur  : Positions_Access;
      Cur_Count : Natural := 0;

      function Bit (At_Bit : Big) return Natural is
        (if At_Bit >= Total then 0
         else Natural (Input (Input'First + Offset (At_Bit / 8)) / 2 ** Natural (7 - At_Bit mod 8)) mod 2);

      --  The code the next bits begin with, in Table; its length 0 when
      --  they begin with none or there are none. Three bytes hold the
      --  Look bits wherever they start.
      function Next (Table : Lookup) return Decoding is
         First  : constant Big := Position / 8;
         Window : Natural := 0;
      begin
         for K in First .. First + 2 loop
            Window := Window * 256 + (if K < Big (Input'Length) then Natural (Input (Input'First + Offset (K))) else 0);
         end loop;
         return Table (Window / 2 ** Natural (24 - Look - Position mod 8) mod 2 ** Look);
      end Next;

      --  Take a code of Length bits: False when it ran past the data.
      function Take (Length : Natural) return Boolean is
      begin
         Position := Position + Big (Length);
         return Position <= Total;
      end Take;

      --  Note a change of colour at X of the row being decoded (none at
      --  its end); one where the last was cancels it.
      procedure Change (X : Natural) is
      begin
         if X >= Width then
            null;
         elsif Cur_Count > 0 and then Cur (Cur_Count - 1) = X then
            Cur_Count := Cur_Count - 1;
         else
            Cur (Cur_Count) := X;
            Cur_Count := Cur_Count + 1;
         end if;
      end Change;

      --  A run of Run_Black's colour: make-up codes, then a terminating
      --  one. False when there is no such run or it would pass Limit.
      function Read_Run (Run_Black : Boolean; Limit : Natural; Run : out Natural) return Boolean is
      begin
         Run := 0;
         loop
            declare
               --  Not a conditional expression: that would copy a table.
               D : Decoding;
            begin
               if Run_Black then
                  D := Next (Black);
               else
                  D := Next (White);
               end if;
               if D.Length = 0 or else D.Value = End_Of_Line or else not Take (D.Length)
                 or else D.Value > Limit - Run
               then
                  return False;
               end if;
               Run := Run + D.Value;
               exit when D.Value < 64;
            end;
         end loop;
         return True;
      end Read_Run;

      --  A row of runs, white first.
      function One_Dimensional return Boolean is
         X        : Natural := 0;
         Is_Black : Boolean := False;
         Run      : Natural;
      begin
         while X < Width loop
            if not Read_Run (Is_Black, Width - X, Run) then
               return False;
            end if;
            X := X + Run;
            Change (X);
            Is_Black := not Is_Black;
         end loop;
         return True;
      end One_Dimensional;

      --  A row coded against Ref's.
      function Two_Dimensional return Boolean is
         A0       : Integer := -1;  --  Before the row's first pixel, at first
         Is_Black : Boolean := False;
         J        : Natural := 0;   --  Ref's index of b1
      begin
         while A0 < Width loop
            --  b1: Ref's first change past a0 to the colour opposite a0's,
            --  so at an even index on a white run; b2 the next. Back one
            --  is as far as it can have moved back since the last.
            if J mod 2 /= Boolean'Pos (Is_Black) then
               J := (if J > 0 then J - 1 else J + 1);
            end if;
            while Ref (J) <= A0 loop
               J := J + 2;
            end loop;
            declare
               B1   : constant Natural := Ref (J);
               B2   : constant Natural := Ref (J + 1);
               Mode : constant Decoding := Next (Modes);
            begin
               if Mode.Length = 0 or else not Take (Mode.Length) then
                  return False;
               end if;
               case Mode.Value is
                  when 0 .. 6 =>
                     declare
                        A1 : constant Integer := B1 + Mode.Value - 3;
                     begin
                        if A1 <= A0 or else A1 > Width then
                           return False;
                        end if;
                        Change (A1);
                        A0 := A1;
                        Is_Black := not Is_Black;
                     end;
                  when Pass =>
                     A0 := B2;
                  when Horizontal =>
                     declare
                        Start  : constant Natural := Integer'Max (A0, 0);
                        R1, R2 : Natural;
                     begin
                        if not Read_Run (Is_Black, Width - Start, R1)
                          or else not Read_Run (not Is_Black, Width - Start - R1, R2)
                          or else Start + R1 + R2 <= A0
                        then
                           return False;
                        end if;
                        Change (Start + R1);
                        Change (Start + R1 + R2);
                        A0 := Start + R1 + R2;
                     end;
                  when others =>
                     --  Uncompressed mode, or an EOL inside a row.
                     return False;
               end case;
            end;
         end loop;
         return True;
      end Two_Dimensional;

      --  Skip an EOL and any fill bits before it: False, having taken what
      --  it looked at, when the next bits are not one.
      function End_Of_Line_Taken return Boolean is
         Zeros : Natural := 0;
      begin
         while Position < Total and then Bit (Position) = 0 loop
            Position := Position + 1;
            Zeros := Zeros + 1;
         end loop;
         return Zeros >= 11 and then Take (1);
      end End_Of_Line_Taken;

      --  Draw the row's black runs into row Row of Output.
      procedure Draw (Row : Offset) is
         Base : constant Offset := Output'First + Row * Row_Bytes;
      begin
         for K in 0 .. Cur_Count - 1 loop
            if K mod 2 = 0 then
               for X in Cur (K) .. (if K + 1 < Cur_Count then Cur (K + 1) else Width) - 1 loop
                  Output (Base + Offset (X / 8)) :=
                    Output (Base + Offset (X / 8)) or Byte (2 ** (7 - X mod 8));
               end loop;
            end if;
         end loop;
      end Draw;

      function Decode_Rows return Boolean is
      begin
         for Row in 0 .. Rows - 1 loop
            Cur_Count := 0;
            case Scheme is
               when Modified_Huffman =>
                  if not One_Dimensional then
                     return False;
                  end if;
                  Position := (Position + 7) / 8 * 8;
               when T4 =>
                  declare
                     Before : constant Big := Position;
                     Flat   : Boolean := True;
                  begin
                     if End_Of_Line_Taken then
                        if Two_D then
                           Flat := Bit (Position) = 1;
                           if not Take (1) then
                              return False;
                           end if;
                        end if;
                     elsif Row = 0 then
                        --  The first row's EOL may be left out.
                        Position := Before;
                     else
                        return False;
                     end if;
                     if not (if Flat then One_Dimensional else Two_Dimensional) then
                        return False;
                     end if;
                  end;
               when T6 =>
                  if not Two_Dimensional then
                     return False;
                  end if;
            end case;
            Draw (Row);
            Ref (0 .. Cur_Count - 1) := Cur (0 .. Cur_Count - 1);
            Ref (Cur_Count .. Cur_Count + 3) := [others => Width];
         end loop;
         return True;
      end Decode_Rows;
   begin
      Output := [others => 0];
      Ok := False;
      Ref := new Positions (0 .. Width + 3);
      Cur := new Positions (0 .. Width + 3);
      Ref (0 .. 3) := [others => Width];
      Ok := Decode_Rows;
      Free (Ref);
      Free (Cur);
   exception
      when Error : others =>
         Free (Ref);
         Free (Cur);
         Ok := False;
         Imagelib.Failures.Reraise_Out_Of_Memory (Error);
   end Decompress;

end Imagelib.Codecs.TIFF.Fax;
