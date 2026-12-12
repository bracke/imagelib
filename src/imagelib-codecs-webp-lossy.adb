with Ada.Unchecked_Deallocation;

with Imagelib.Codecs.WebP.Bool_Decoder;
with Imagelib.Codecs.WebP.Lossy_Tables;

package body Imagelib.Codecs.WebP.Lossy is

   use Buffers;
   use Lossy_Tables;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;

   package BD renames Bool_Decoder;

   --  Value shifted right, rounding down (as C's >> on a negative int does).
   function Shift_Right_Arithmetic (Value : Integer; Amount : Natural) return Integer
     with Import, Convention => Intrinsic;

   function Asr (Value : Integer; Amount : Natural) return Integer renames Shift_Right_Arithmetic;

   --  Intra prediction modes, numbered as libwebp's tables index them. The
   --  16x16 and chroma modes are DC, TM, VE (vertical) and HE (horizontal);
   --  the last three are DC where the top, left or both edges are missing.
   B_DC_Pred      : constant := 0;
   B_TM_Pred      : constant := 1;
   B_VE_Pred      : constant := 2;
   B_HE_Pred      : constant := 3;
   B_RD_Pred      : constant := 4;
   B_VR_Pred      : constant := 5;
   B_LD_Pred      : constant := 6;
   B_VL_Pred      : constant := 7;
   B_HD_Pred      : constant := 8;
   B_HU_Pred      : constant := 9;
   DC_No_Top      : constant := 10;
   DC_No_Left     : constant := 11;
   DC_No_Top_Left : constant := 12;

   ---------------------------------------------------------------------------
   --  Header
   ---------------------------------------------------------------------------

   procedure Read_Header (Data : Byte_Array; Width, Height : out Natural; Valid : out Boolean) is
      F : constant Ada.Streams.Stream_Element_Offset := Data'First;
   begin
      Width := 0;
      Height := 0;
      Valid := False;
      --  A key frame (bit 0 clear) and the start code 9D 01 2A.
      if Data'Length < 10 or else Data (F) mod 2 /= 0
        or else Data (F + 3) /= 16#9D# or else Data (F + 4) /= 16#01# or else Data (F + 5) /= 16#2A#
      then
         return;
      end if;
      --  The top two bits of each are an upscaling hint, ignored.
      Width := (Natural (Data (F + 6)) + 256 * Natural (Data (F + 7))) mod 16#4000#;
      Height := (Natural (Data (F + 8)) + 256 * Natural (Data (F + 9))) mod 16#4000#;
      Valid := Width > 0 and then Height > 0;
   end Read_Header;

   ---------------------------------------------------------------------------
   --  Reconstruction work area: one macroblock with its top and left edges,
   --  laid out as libwebp's (32 samples a row): luma rows -1 .. 15 and
   --  columns -1 .. 19 (the top-right four for 4x4 prediction), then the two
   --  chroma blocks with their edges.
   ---------------------------------------------------------------------------

   BPS   : constant := 32;
   Y_Off : constant := BPS + 8;
   U_Off : constant := Y_Off + 16 * BPS + BPS;
   V_Off : constant := U_Off + 16;

   type Work_Area is array (0 .. 17 * BPS + 9 * BPS - 1) of Integer;

   function Clip_8 (V : Integer) return Integer is (if V < 0 then 0 elsif V > 255 then 255 else V) with Inline;

   function Avg_3 (P, Q, R : Integer) return Integer is ((P + 2 * Q + R + 2) / 4) with Inline;
   function Avg_2 (P, Q : Integer) return Integer is ((P + Q + 1) / 2) with Inline;

   --  Fill Size x Size samples at Dst with V.
   procedure Fill (W : in out Work_Area; Dst, Size, V : Integer) is
   begin
      for Y in 0 .. Size - 1 loop
         for X in 0 .. Size - 1 loop
            W (Dst + X + Y * BPS) := V;
         end loop;
      end loop;
   end Fill;

   --  The modes of 16x16 luma and 8x8 chroma prediction.
   procedure Predict_Block (W : in out Work_Area; Dst, Size, Mode : Integer) is
      Log : constant Natural := (if Size = 16 then 4 else 3);
      DC  : Integer;
   begin
      case Mode is
         when B_DC_Pred =>
            DC := Size;
            for J in 0 .. Size - 1 loop
               DC := DC + W (Dst - 1 + J * BPS) + W (Dst + J - BPS);
            end loop;
            Fill (W, Dst, Size, Asr (DC, Log + 1));
         when DC_No_Top =>
            DC := Size / 2;
            for J in 0 .. Size - 1 loop
               DC := DC + W (Dst - 1 + J * BPS);
            end loop;
            Fill (W, Dst, Size, Asr (DC, Log));
         when DC_No_Left =>
            DC := Size / 2;
            for J in 0 .. Size - 1 loop
               DC := DC + W (Dst + J - BPS);
            end loop;
            Fill (W, Dst, Size, Asr (DC, Log));
         when DC_No_Top_Left =>
            Fill (W, Dst, Size, 16#80#);
         when B_TM_Pred =>
            for Y in 0 .. Size - 1 loop
               for X in 0 .. Size - 1 loop
                  W (Dst + X + Y * BPS) := Clip_8 (W (Dst + X - BPS) + W (Dst - 1 + Y * BPS) - W (Dst - 1 - BPS));
               end loop;
            end loop;
         when B_VE_Pred =>
            for Y in 0 .. Size - 1 loop
               for X in 0 .. Size - 1 loop
                  W (Dst + X + Y * BPS) := W (Dst + X - BPS);
               end loop;
            end loop;
         when B_HE_Pred =>
            for Y in 0 .. Size - 1 loop
               for X in 0 .. Size - 1 loop
                  W (Dst + X + Y * BPS) := W (Dst - 1 + Y * BPS);
               end loop;
            end loop;
         when others =>
            raise Malformed_Data;
      end case;
   end Predict_Block;

   --  4x4 luma prediction, every mode of RFC 6386 section 12.3, from the
   --  samples above (A .. H, the last four above-right), to the left
   --  (I .. L) and above-left (TL).
   procedure Predict_4 (W : in out Work_Area; Dst, Mode : Integer) is
      procedure Put (X, Y, V : Integer) with Inline;
      procedure Put (X, Y, V : Integer) is
      begin
         W (Dst + X + Y * BPS) := V;
      end Put;

      TL : constant Integer := W (Dst - 1 - BPS);
      I  : constant Integer := W (Dst - 1);
      J  : constant Integer := W (Dst - 1 + BPS);
      K  : constant Integer := W (Dst - 1 + 2 * BPS);
      L  : constant Integer := W (Dst - 1 + 3 * BPS);
      A  : constant Integer := W (Dst - BPS);
      B  : constant Integer := W (Dst + 1 - BPS);
      C  : constant Integer := W (Dst + 2 - BPS);
      D  : constant Integer := W (Dst + 3 - BPS);
      E  : constant Integer := W (Dst + 4 - BPS);
      F  : constant Integer := W (Dst + 5 - BPS);
      G  : constant Integer := W (Dst + 6 - BPS);
      H  : constant Integer := W (Dst + 7 - BPS);
   begin
      case Mode is
         when B_DC_Pred =>
            Fill (W, Dst, 4, Asr (A + B + C + D + I + J + K + L + 4, 3));
         when B_TM_Pred =>
            for Y in 0 .. 3 loop
               for X in 0 .. 3 loop
                  Put (X, Y, Clip_8 (W (Dst + X - BPS) + W (Dst - 1 + Y * BPS) - TL));
               end loop;
            end loop;
         when B_VE_Pred =>
            declare
               V : constant array (0 .. 3) of Integer :=
                 [Avg_3 (TL, A, B), Avg_3 (A, B, C), Avg_3 (B, C, D), Avg_3 (C, D, E)];
            begin
               for Y in 0 .. 3 loop
                  for X in 0 .. 3 loop
                     Put (X, Y, V (X));
                  end loop;
               end loop;
            end;
         when B_HE_Pred =>
            declare
               V : constant array (0 .. 3) of Integer :=
                 [Avg_3 (TL, I, J), Avg_3 (I, J, K), Avg_3 (J, K, L), Avg_3 (K, L, L)];
            begin
               for Y in 0 .. 3 loop
                  for X in 0 .. 3 loop
                     Put (X, Y, V (Y));
                  end loop;
               end loop;
            end;
         when B_RD_Pred =>
            Put (0, 3, Avg_3 (J, K, L));
            Put (1, 3, Avg_3 (I, J, K));
            Put (0, 2, Avg_3 (I, J, K));
            Put (2, 3, Avg_3 (TL, I, J));
            Put (1, 2, Avg_3 (TL, I, J));
            Put (0, 1, Avg_3 (TL, I, J));
            Put (3, 3, Avg_3 (A, TL, I));
            Put (2, 2, Avg_3 (A, TL, I));
            Put (1, 1, Avg_3 (A, TL, I));
            Put (0, 0, Avg_3 (A, TL, I));
            Put (3, 2, Avg_3 (B, A, TL));
            Put (2, 1, Avg_3 (B, A, TL));
            Put (1, 0, Avg_3 (B, A, TL));
            Put (3, 1, Avg_3 (C, B, A));
            Put (2, 0, Avg_3 (C, B, A));
            Put (3, 0, Avg_3 (D, C, B));
         when B_LD_Pred =>
            Put (0, 0, Avg_3 (A, B, C));
            Put (1, 0, Avg_3 (B, C, D));
            Put (0, 1, Avg_3 (B, C, D));
            Put (2, 0, Avg_3 (C, D, E));
            Put (1, 1, Avg_3 (C, D, E));
            Put (0, 2, Avg_3 (C, D, E));
            Put (3, 0, Avg_3 (D, E, F));
            Put (2, 1, Avg_3 (D, E, F));
            Put (1, 2, Avg_3 (D, E, F));
            Put (0, 3, Avg_3 (D, E, F));
            Put (3, 1, Avg_3 (E, F, G));
            Put (2, 2, Avg_3 (E, F, G));
            Put (1, 3, Avg_3 (E, F, G));
            Put (3, 2, Avg_3 (F, G, H));
            Put (2, 3, Avg_3 (F, G, H));
            Put (3, 3, Avg_3 (G, H, H));
         when B_VR_Pred =>
            Put (0, 0, Avg_2 (TL, A));
            Put (1, 2, Avg_2 (TL, A));
            Put (1, 0, Avg_2 (A, B));
            Put (2, 2, Avg_2 (A, B));
            Put (2, 0, Avg_2 (B, C));
            Put (3, 2, Avg_2 (B, C));
            Put (3, 0, Avg_2 (C, D));
            Put (0, 3, Avg_3 (K, J, I));
            Put (0, 2, Avg_3 (J, I, TL));
            Put (0, 1, Avg_3 (I, TL, A));
            Put (1, 3, Avg_3 (I, TL, A));
            Put (1, 1, Avg_3 (TL, A, B));
            Put (2, 3, Avg_3 (TL, A, B));
            Put (2, 1, Avg_3 (A, B, C));
            Put (3, 3, Avg_3 (A, B, C));
            Put (3, 1, Avg_3 (B, C, D));
         when B_VL_Pred =>
            Put (0, 0, Avg_2 (A, B));
            Put (1, 0, Avg_2 (B, C));
            Put (0, 2, Avg_2 (B, C));
            Put (2, 0, Avg_2 (C, D));
            Put (1, 2, Avg_2 (C, D));
            Put (3, 0, Avg_2 (D, E));
            Put (2, 2, Avg_2 (D, E));
            Put (0, 1, Avg_3 (A, B, C));
            Put (1, 1, Avg_3 (B, C, D));
            Put (0, 3, Avg_3 (B, C, D));
            Put (2, 1, Avg_3 (C, D, E));
            Put (1, 3, Avg_3 (C, D, E));
            Put (3, 1, Avg_3 (D, E, F));
            Put (2, 3, Avg_3 (D, E, F));
            Put (3, 2, Avg_3 (E, F, G));
            Put (3, 3, Avg_3 (F, G, H));
         when B_HU_Pred =>
            Put (0, 0, Avg_2 (I, J));
            Put (2, 0, Avg_2 (J, K));
            Put (0, 1, Avg_2 (J, K));
            Put (2, 1, Avg_2 (K, L));
            Put (0, 2, Avg_2 (K, L));
            Put (1, 0, Avg_3 (I, J, K));
            Put (3, 0, Avg_3 (J, K, L));
            Put (1, 1, Avg_3 (J, K, L));
            Put (3, 1, Avg_3 (K, L, L));
            Put (1, 2, Avg_3 (K, L, L));
            Put (3, 2, L);
            Put (2, 2, L);
            Put (0, 3, L);
            Put (1, 3, L);
            Put (2, 3, L);
            Put (3, 3, L);
         when B_HD_Pred =>
            Put (0, 0, Avg_2 (I, TL));
            Put (2, 1, Avg_2 (I, TL));
            Put (0, 1, Avg_2 (J, I));
            Put (2, 2, Avg_2 (J, I));
            Put (0, 2, Avg_2 (K, J));
            Put (2, 3, Avg_2 (K, J));
            Put (0, 3, Avg_2 (L, K));
            Put (3, 0, Avg_3 (A, B, C));
            Put (2, 0, Avg_3 (TL, A, B));
            Put (1, 0, Avg_3 (I, TL, A));
            Put (3, 1, Avg_3 (I, TL, A));
            Put (1, 1, Avg_3 (J, I, TL));
            Put (3, 2, Avg_3 (J, I, TL));
            Put (1, 2, Avg_3 (K, J, I));
            Put (3, 3, Avg_3 (K, J, I));
            Put (1, 3, Avg_3 (L, K, J));
         when others =>
            raise Malformed_Data;
      end case;
   end Predict_4;

   ---------------------------------------------------------------------------
   --  Inverse transforms (RFC 6386 section 14)
   ---------------------------------------------------------------------------

   --  A macroblock's coefficients: 16 luma blocks, 4 U, 4 V, 16 each.
   type Coefficients is array (0 .. 383) of Integer;

   function Mul_1 (A : Integer) return Integer is (Asr (A * 20091, 16) + A) with Inline;
   function Mul_2 (A : Integer) return Integer is (Asr (A * 35468, 16)) with Inline;

   --  Add the inverse DCT of the 16 coefficients at In_Off to the 4x4
   --  samples at Dst.
   procedure Transform (Coeffs : Coefficients; In_Off : Natural; W : in out Work_Area; Dst : Integer) is
      Tmp : array (0 .. 15) of Integer;
   begin
      for I in 0 .. 3 loop
         declare
            C0 : constant Integer := Coeffs (In_Off + I);
            C4 : constant Integer := Coeffs (In_Off + I + 4);
            C8 : constant Integer := Coeffs (In_Off + I + 8);
            CC : constant Integer := Coeffs (In_Off + I + 12);
            A  : constant Integer := C0 + C8;
            B  : constant Integer := C0 - C8;
            C  : constant Integer := Mul_2 (C4) - Mul_1 (CC);
            D  : constant Integer := Mul_1 (C4) + Mul_2 (CC);
         begin
            Tmp (4 * I) := A + D;
            Tmp (4 * I + 1) := B + C;
            Tmp (4 * I + 2) := B - C;
            Tmp (4 * I + 3) := A - D;
         end;
      end loop;
      for I in 0 .. 3 loop
         declare
            DC  : constant Integer := Tmp (I) + 4;
            A   : constant Integer := DC + Tmp (I + 8);
            B   : constant Integer := DC - Tmp (I + 8);
            C   : constant Integer := Mul_2 (Tmp (I + 4)) - Mul_1 (Tmp (I + 12));
            D   : constant Integer := Mul_1 (Tmp (I + 4)) + Mul_2 (Tmp (I + 12));
            Row : constant Integer := Dst + I * BPS;
         begin
            W (Row) := Clip_8 (W (Row) + Asr (A + D, 3));
            W (Row + 1) := Clip_8 (W (Row + 1) + Asr (B + C, 3));
            W (Row + 2) := Clip_8 (W (Row + 2) + Asr (B - C, 3));
            W (Row + 3) := Clip_8 (W (Row + 3) + Asr (A - D, 3));
         end;
      end loop;
   end Transform;

   --  The inverse Walsh-Hadamard transform of the luma DC block (Input's
   --  first 16), into the DC coefficient of each of the 16 luma blocks.
   procedure Transform_WHT (Input : Coefficients; Coeffs : in out Coefficients) is
      Tmp : array (0 .. 15) of Integer;
   begin
      for I in 0 .. 3 loop
         declare
            A0 : constant Integer := Input (I) + Input (12 + I);
            A1 : constant Integer := Input (4 + I) + Input (8 + I);
            A2 : constant Integer := Input (4 + I) - Input (8 + I);
            A3 : constant Integer := Input (I) - Input (12 + I);
         begin
            Tmp (I) := A0 + A1;
            Tmp (8 + I) := A0 - A1;
            Tmp (4 + I) := A3 + A2;
            Tmp (12 + I) := A3 - A2;
         end;
      end loop;
      for I in 0 .. 3 loop
         declare
            DC : constant Integer := Tmp (4 * I) + 3;
            A0 : constant Integer := DC + Tmp (4 * I + 3);
            A1 : constant Integer := Tmp (4 * I + 1) + Tmp (4 * I + 2);
            A2 : constant Integer := Tmp (4 * I + 1) - Tmp (4 * I + 2);
            A3 : constant Integer := DC - Tmp (4 * I + 3);
         begin
            Coeffs (64 * I) := Asr (A0 + A1, 3);
            Coeffs (64 * I + 16) := Asr (A3 + A2, 3);
            Coeffs (64 * I + 32) := Asr (A0 - A1, 3);
            Coeffs (64 * I + 48) := Asr (A3 - A2, 3);
         end;
      end loop;
   end Transform_WHT;

   ---------------------------------------------------------------------------
   --  Loop filter (RFC 6386 section 15), on a plane
   ---------------------------------------------------------------------------

   function Clip_S1 (V : Integer) return Integer is (if V < -128 then -128 elsif V > 127 then 127 else V)
     with Inline;
   function Clip_S2 (V : Integer) return Integer is (if V < -16 then -16 elsif V > 15 then 15 else V) with Inline;

   function Get (P : Byte_Buffer; I : Integer) return Integer is (Integer (P (I))) with Inline;

   procedure Set (P : in out Byte_Buffer; I, V : Integer) with Inline;
   procedure Set (P : in out Byte_Buffer; I, V : Integer) is
   begin
      P (I) := Byte (Clip_8 (V));
   end Set;

   --  Adjust the two samples either side of the edge at I.
   procedure Filter_2 (P : in out Byte_Buffer; I, Step : Integer) is
      P1 : constant Integer := Get (P, I - 2 * Step);
      P0 : constant Integer := Get (P, I - Step);
      Q0 : constant Integer := Get (P, I);
      Q1 : constant Integer := Get (P, I + Step);
      A  : constant Integer := 3 * (Q0 - P0) + Clip_S1 (P1 - Q1);
      A1 : constant Integer := Clip_S2 (Asr (A + 4, 3));
      A2 : constant Integer := Clip_S2 (Asr (A + 3, 3));
   begin
      Set (P, I - Step, P0 + A2);
      Set (P, I, Q0 - A1);
   end Filter_2;

   --  Adjust the four samples nearest the edge at I (a sub-block edge).
   procedure Filter_4 (P : in out Byte_Buffer; I, Step : Integer) is
      P1 : constant Integer := Get (P, I - 2 * Step);
      P0 : constant Integer := Get (P, I - Step);
      Q0 : constant Integer := Get (P, I);
      Q1 : constant Integer := Get (P, I + Step);
      A  : constant Integer := 3 * (Q0 - P0);
      A1 : constant Integer := Clip_S2 (Asr (A + 4, 3));
      A2 : constant Integer := Clip_S2 (Asr (A + 3, 3));
      A3 : constant Integer := Asr (A1 + 1, 1);
   begin
      Set (P, I - 2 * Step, P1 + A3);
      Set (P, I - Step, P0 + A2);
      Set (P, I, Q0 - A1);
      Set (P, I + Step, Q1 - A3);
   end Filter_4;

   --  Adjust the six samples nearest the edge at I (a macroblock edge).
   procedure Filter_6 (P : in out Byte_Buffer; I, Step : Integer) is
      P2 : constant Integer := Get (P, I - 3 * Step);
      P1 : constant Integer := Get (P, I - 2 * Step);
      P0 : constant Integer := Get (P, I - Step);
      Q0 : constant Integer := Get (P, I);
      Q1 : constant Integer := Get (P, I + Step);
      Q2 : constant Integer := Get (P, I + 2 * Step);
      A  : constant Integer := Clip_S1 (3 * (Q0 - P0) + Clip_S1 (P1 - Q1));
      A1 : constant Integer := Asr (27 * A + 63, 7);
      A2 : constant Integer := Asr (18 * A + 63, 7);
      A3 : constant Integer := Asr (9 * A + 63, 7);
   begin
      Set (P, I - 3 * Step, P2 + A3);
      Set (P, I - 2 * Step, P1 + A2);
      Set (P, I - Step, P0 + A1);
      Set (P, I, Q0 - A1);
      Set (P, I + Step, Q1 - A2);
      Set (P, I + 2 * Step, Q2 - A3);
   end Filter_6;

   --  Whether the edge at I has high variance: then only two samples move.
   function High_Variance (P : Byte_Buffer; I, Step, Threshold : Integer) return Boolean is
     (abs (Get (P, I - 2 * Step) - Get (P, I - Step)) > Threshold
      or else abs (Get (P, I + Step) - Get (P, I)) > Threshold);

   --  Whether the edge at I is smooth enough to filter (simple filter).
   function Needs_Filter (P : Byte_Buffer; I, Step, Threshold : Integer) return Boolean is
     (4 * abs (Get (P, I - Step) - Get (P, I)) + abs (Get (P, I - 2 * Step) - Get (P, I + Step)) <= Threshold);

   --  Whether the edge at I is smooth enough to filter (normal filter).
   function Needs_Filter_2 (P : Byte_Buffer; I, Step, Threshold, Interior : Integer) return Boolean is
     (Needs_Filter (P, I, Step, Threshold)
      and then abs (Get (P, I - 4 * Step) - Get (P, I - 3 * Step)) <= Interior
      and then abs (Get (P, I - 3 * Step) - Get (P, I - 2 * Step)) <= Interior
      and then abs (Get (P, I - 2 * Step) - Get (P, I - Step)) <= Interior
      and then abs (Get (P, I + 3 * Step) - Get (P, I + 2 * Step)) <= Interior
      and then abs (Get (P, I + 2 * Step) - Get (P, I + Step)) <= Interior
      and then abs (Get (P, I + Step) - Get (P, I)) <= Interior);

   --  The simple filter along Count samples of an edge: from I, Along
   --  apart, across the edge Step apart.
   procedure Simple_Edge (P : in out Byte_Buffer; I, Step, Along, Count, Limit : Integer) is
      Threshold : constant Integer := 2 * Limit + 1;
   begin
      for K in 0 .. Count - 1 loop
         if Needs_Filter (P, I + K * Along, Step, Threshold) then
            Filter_2 (P, I + K * Along, Step);
         end if;
      end loop;
   end Simple_Edge;

   --  The normal filter along Count samples of an edge; a macroblock edge
   --  moves up to three samples a side, a sub-block edge two.
   procedure Normal_Edge
     (P : in out Byte_Buffer; I, Step, Along, Count, Limit, Interior, Hev : Integer; Macroblock_Edge : Boolean)
   is
      Threshold : constant Integer := 2 * Limit + 1;
   begin
      for K in 0 .. Count - 1 loop
         declare
            At_Sample : constant Integer := I + K * Along;
         begin
            if Needs_Filter_2 (P, At_Sample, Step, Threshold, Interior) then
               if High_Variance (P, At_Sample, Step, Hev) then
                  Filter_2 (P, At_Sample, Step);
               elsif Macroblock_Edge then
                  Filter_6 (P, At_Sample, Step);
               else
                  Filter_4 (P, At_Sample, Step);
               end if;
            end if;
         end;
      end loop;
   end Normal_Edge;

   ---------------------------------------------------------------------------
   --  Coefficient tokens (RFC 6386 section 13)
   ---------------------------------------------------------------------------

   --  The band of each coefficient position; the 17th is a sentinel.
   Bands : constant array (0 .. 16) of Natural := [0, 1, 2, 3, 6, 4, 5, 6, 6, 6, 6, 6, 6, 6, 6, 7, 0];

   Zigzag : constant array (0 .. 15) of Natural := [0, 1, 4, 8, 5, 2, 3, 6, 9, 12, 13, 10, 7, 11, 14, 15];

   --  The probabilities of the extra bits of the four largest token
   --  categories.
   Cat_3 : constant array (1 .. 3) of Natural := [173, 148, 140];
   Cat_4 : constant array (1 .. 4) of Natural := [176, 155, 140, 135];
   Cat_5 : constant array (1 .. 5) of Natural := [180, 157, 141, 134, 130];
   Cat_6 : constant array (1 .. 11) of Natural := [254, 254, 243, 230, 196, 177, 153, 140, 133, 130, 129];

   --  The frame's coefficient probabilities, flat: by type, band, context
   --  and node.
   type Probability_Table is array (0 .. 4 * 8 * 3 * 11 - 1) of Natural;

   function Base (Kind, Band, Context : Natural) return Natural is (((Kind * 8 + Band) * 3 + Context) * 11)
     with Inline;

   --  A token's magnitude when it is 2 or more, from the node probabilities
   --  at P.
   function Large_Value (D : in out BD.Decoder; Probs : Probability_Table; P : Natural) return Integer is
      V : Integer;
   begin
      if BD.Get_Bit (D, Probs (P + 3)) = 0 then
         if BD.Get_Bit (D, Probs (P + 4)) = 0 then
            V := 2;
         else
            V := 3 + BD.Get_Bit (D, Probs (P + 5));
         end if;
      elsif BD.Get_Bit (D, Probs (P + 6)) = 0 then
         if BD.Get_Bit (D, Probs (P + 7)) = 0 then
            V := 5 + BD.Get_Bit (D, 159);
         else
            V := 7 + 2 * BD.Get_Bit (D, 165);
            V := V + BD.Get_Bit (D, 145);
         end if;
      else
         declare
            Bit_1 : constant Natural := BD.Get_Bit (D, Probs (P + 8));
            Bit_0 : constant Natural := BD.Get_Bit (D, Probs (P + 9 + Bit_1));
            Cat   : constant Natural := 2 * Bit_1 + Bit_0;
         begin
            V := 0;
            case Cat is
               when 0 =>
                  for T of Cat_3 loop
                     V := 2 * V + BD.Get_Bit (D, T);
                  end loop;
               when 1 =>
                  for T of Cat_4 loop
                     V := 2 * V + BD.Get_Bit (D, T);
                  end loop;
               when 2 =>
                  for T of Cat_5 loop
                     V := 2 * V + BD.Get_Bit (D, T);
                  end loop;
               when others =>
                  for T of Cat_6 loop
                     V := 2 * V + BD.Get_Bit (D, T);
                  end loop;
            end case;
            V := V + 3 + 8 * 2 ** Cat;
         end;
      end if;
      return V;
   end Large_Value;

   --  Read one block's coefficients from position First, dequantised (DC
   --  and AC steps) into Coeffs at Out_Off. Returns one past the last
   --  position read, as libwebp counts it: the contexts depend on it.
   function Get_Coeffs
     (D       : in out BD.Decoder;
      Probs   : Probability_Table;
      Kind    : Natural;
      Context : Natural;
      DC_Step : Integer;
      AC_Step : Integer;
      First   : Natural;
      Coeffs  : in out Coefficients;
      Out_Off : Natural) return Natural
   is
      N : Natural := First;
      P : Natural := Base (Kind, Bands (N), Context);
   begin
      while N < 16 loop
         if BD.Get_Bit (D, Probs (P)) = 0 then
            return N;
         end if;
         while BD.Get_Bit (D, Probs (P + 1)) = 0 loop
            N := N + 1;
            P := Base (Kind, Bands (N), 0);
            if N = 16 then
               return 16;
            end if;
         end loop;
         declare
            V : Integer;
         begin
            if BD.Get_Bit (D, Probs (P + 2)) = 0 then
               V := 1;
               P := Base (Kind, Bands (N + 1), 1);
            else
               V := Large_Value (D, Probs, P);
               P := Base (Kind, Bands (N + 1), 2);
            end if;
            V := BD.Get_Signed (D, V) * (if N > 0 then AC_Step else DC_Step);
            --  Kept to 16 bits, as libwebp stores it.
            Coeffs (Out_Off + Zigzag (N)) := (V + 32_768) mod 65_536 - 32_768;
         end;
         N := N + 1;
      end loop;
      return 16;
   end Get_Coeffs;

   --  How much of a block is coded: 3 more than three coefficients, 2 more
   --  than one, else 1 if its DC is non-zero; 0 is an empty block.
   function Code_Of (Count : Natural; DC_Non_Zero : Boolean) return Natural is
     (if Count > 3 then 3 elsif Count > 1 then 2 elsif DC_Non_Zero then 1 else 0);

   ---------------------------------------------------------------------------
   --  Decoding
   ---------------------------------------------------------------------------

   type Step_Pair is record
      DC, AC : Integer := 0;
   end record;

   --  A segment's dequantisation steps.
   type Quantiser is record
      Y1, Y2, UV : Step_Pair;
   end record;

   --  How a macroblock is loop-filtered (Limit 0: not at all).
   type Filter_Strength is record
      Limit    : Natural := 0;
      Interior : Natural := 0;
      Hev      : Natural := 0;
      Inner    : Boolean := False;
   end record;

   type Strength_Array is array (Natural range <>) of Filter_Strength;
   type Strength_Array_Access is access Strength_Array;

   procedure Free is new Ada.Unchecked_Deallocation (Strength_Array, Strength_Array_Access);

   type Signed_4 is array (0 .. 3) of Integer;

   --  A non-zero flag per 4x4 block along an edge: luma 0 .. 3, U 4 .. 5,
   --  V 6 .. 7, and the luma DC block 8.
   type Non_Zero is array (0 .. 8) of Natural;

   --  Read and drop a header field no decoder needs.
   procedure Discard (Value : Natural) is
      pragma Unreferenced (Value);
   begin
      null;
   end Discard;

   procedure Decode (Data : Byte_Array; Width, Height : Positive; Pixels : in out Byte_Buffer) is
      Input          : Byte_Holder;
      Br             : BD.Decoder;
      MB_W           : constant Positive := (Width + 15) / 16;
      MB_H           : constant Positive := (Height + 15) / 16;
      Y_Stride       : constant Positive := 16 * MB_W;
      UV_Stride      : constant Positive := 8 * MB_W;
      Y_Plane        : Byte_Holder;
      U_Plane        : Byte_Holder;
      V_Plane        : Byte_Holder;
      Strengths      : Strength_Array_Access;
      Use_Segment    : Boolean := False;
      Update_Map     : Boolean := False;
      Absolute_Delta : Boolean := True;
      Seg_Quant      : Signed_4 := [others => 0];
      Seg_Filter     : Signed_4 := [others => 0];
      Seg_Probs      : array (0 .. 2) of Natural := [others => 255];
      Simple         : Boolean;
      Level          : Natural;
      Sharpness      : Natural;
      Ref_LF_Delta   : Signed_4 := [others => 0];
      Mode_LF_Delta  : Signed_4 := [others => 0];
      Filter_Type    : Natural;
      Quants         : array (0 .. 3) of Quantiser;
      Probs          : Probability_Table;
      Use_Skip       : Boolean;
      Skip_Prob      : Natural := 0;
      Part_Count     : Positive;
      Parts          : array (0 .. 7) of BD.Decoder;
      Frame_Filters  : array (0 .. 3, Boolean) of Filter_Strength;
   begin
      if Data'Length < 10 then
         raise Malformed_Data;
      end if;
      Input.Data := Copy (Data);
      declare
         Buf       : Byte_Buffer renames Input.Data.all;
         Bits      : constant Natural := Natural (Buf (0)) + 256 * Natural (Buf (1)) + 65_536 * Natural (Buf (2));
         Profile   : constant Natural := (Bits / 2) mod 8;
         Show      : constant Boolean := (Bits / 16) mod 2 = 1;
         Part_Size : constant Natural := Bits / 32;
         Part_End  : Natural;
      begin
         if Profile > 3 then
            raise Malformed_Data;
         elsif not Show then
            raise Unsupported_Data;
         elsif Part_Size > Buf'Length - 10 then
            raise Malformed_Data;
         end if;
         BD.Initialize (Br, Input.Data, 10, 10 + Part_Size - 1);
         Part_End := 10 + Part_Size;

         --  Colour space and clamping type: neither changes decoding.
         Discard (BD.Get_Value (Br, 2));

         --  Segmentation (section 9.3).
         Use_Segment := BD.Get_Value (Br, 1) = 1;
         if Use_Segment then
            Update_Map := BD.Get_Value (Br, 1) = 1;
            if BD.Get_Value (Br, 1) = 1 then
               Absolute_Delta := BD.Get_Value (Br, 1) = 1;
               for S in Seg_Quant'Range loop
                  Seg_Quant (S) := (if BD.Get_Value (Br, 1) = 1 then BD.Get_Signed_Value (Br, 7) else 0);
               end loop;
               for S in Seg_Filter'Range loop
                  Seg_Filter (S) := (if BD.Get_Value (Br, 1) = 1 then BD.Get_Signed_Value (Br, 6) else 0);
               end loop;
            end if;
            if Update_Map then
               for S in Seg_Probs'Range loop
                  Seg_Probs (S) := (if BD.Get_Value (Br, 1) = 1 then BD.Get_Value (Br, 8) else 255);
               end loop;
            end if;
         end if;
         if BD.Past_End (Br) then
            raise Malformed_Data;
         end if;

         --  The loop filter (section 9.4).
         Simple := BD.Get_Value (Br, 1) = 1;
         Level := BD.Get_Value (Br, 6);
         Sharpness := BD.Get_Value (Br, 3);
         if BD.Get_Value (Br, 1) = 1 and then BD.Get_Value (Br, 1) = 1 then
            for I in Ref_LF_Delta'Range loop
               if BD.Get_Value (Br, 1) = 1 then
                  Ref_LF_Delta (I) := BD.Get_Signed_Value (Br, 6);
               end if;
            end loop;
            for I in Mode_LF_Delta'Range loop
               if BD.Get_Value (Br, 1) = 1 then
                  Mode_LF_Delta (I) := BD.Get_Signed_Value (Br, 6);
               end if;
            end loop;
         end if;
         Filter_Type := (if Level = 0 then 0 elsif Simple then 1 else 2);
         if BD.Past_End (Br) then
            raise Malformed_Data;
         end if;

         --  The token partitions (section 9.5): sizes of all but the last,
         --  three bytes each, after partition 0.
         Part_Count := 2 ** BD.Get_Value (Br, 2);
         declare
            Start : Natural := Part_End + 3 * (Part_Count - 1);
            Left  : Integer := Buf'Length - Start;
         begin
            if Left < 0 then
               raise Malformed_Data;
            end if;
            for P in 0 .. Part_Count - 2 loop
               declare
                  At_Size : constant Natural := Part_End + 3 * P;
                  Size    : constant Natural :=
                    Natural'Min
                      (Left,
                       Natural (Buf (At_Size)) + 256 * Natural (Buf (At_Size + 1))
                       + 65_536 * Natural (Buf (At_Size + 2)));
               begin
                  BD.Initialize (Parts (P), Input.Data, Start, Start + Size - 1);
                  Start := Start + Size;
                  Left := Left - Size;
               end;
            end loop;
            if Left <= 0 then
               raise Malformed_Data;
            end if;
            BD.Initialize (Parts (Part_Count - 1), Input.Data, Start, Buf'Length - 1);
         end;

         --  Quantisers (section 9.6).
         declare
            Base_Q : constant Natural := BD.Get_Value (Br, 7);
            Deltas : array (1 .. 5) of Integer;

            function Clip (V, Max : Integer) return Natural is (if V < 0 then 0 elsif V > Max then Max else V);
         begin
            for D of Deltas loop
               D := (if BD.Get_Value (Br, 1) = 1 then BD.Get_Signed_Value (Br, 4) else 0);
            end loop;
            for S in Quants'Range loop
               declare
                  Q : Integer := Base_Q;
               begin
                  if Use_Segment then
                     Q := Seg_Quant (S) + (if Absolute_Delta then 0 else Base_Q);
                  end if;
                  Quants (S).Y1 := (DC_Steps (Clip (Q + Deltas (1), 127)), AC_Steps (Clip (Q, 127)));
                  Quants (S).Y2 :=
                    (DC_Steps (Clip (Q + Deltas (2), 127)) * 2,
                     Integer'Max (8, AC_Steps (Clip (Q + Deltas (3), 127)) * 101_581 / 65_536));
                  Quants (S).UV := (DC_Steps (Clip (Q + Deltas (4), 117)), AC_Steps (Clip (Q + Deltas (5), 127)));
               end;
            end loop;
         end;

         --  The probability-update flag (nothing to a key frame), then the
         --  coefficient probabilities (section 13.4).
         Discard (BD.Get_Value (Br, 1));
         for T in 0 .. 3 loop
            for B in 0 .. 7 loop
               for C in 0 .. 2 loop
                  for P in 0 .. 10 loop
                     Probs (Base (T, B, C) + P) :=
                       (if BD.Get_Bit (Br, Natural (Update_Probabilities (T, B, C) (P))) = 1
                        then BD.Get_Value (Br, 8)
                        else Natural (Default_Coefficients (T, B, C) (P)));
                  end loop;
               end loop;
            end loop;
         end loop;
         Use_Skip := BD.Get_Value (Br, 1) = 1;
         if Use_Skip then
            Skip_Prob := BD.Get_Value (Br, 8);
         end if;
      end;

      --  Filter strengths by segment and by whether 4x4-predicted.
      for S in 0 .. 3 loop
         for I4 in Boolean loop
            declare
               L        : Integer := Level;
               Interior : Integer;
               F        : Filter_Strength;
            begin
               if Use_Segment then
                  L := Seg_Filter (S) + (if Absolute_Delta then 0 else Level);
               end if;
               L := L + Ref_LF_Delta (0) + (if I4 then Mode_LF_Delta (0) else 0);
               L := Integer'Max (0, Integer'Min (63, L));
               if L > 0 then
                  Interior := L;
                  if Sharpness > 0 then
                     Interior := (if Sharpness > 4 then Interior / 4 else Interior / 2);
                     Interior := Integer'Min (Interior, 9 - Sharpness);
                  end if;
                  Interior := Integer'Max (Interior, 1);
                  F.Interior := Interior;
                  F.Limit := 2 * L + Interior;
                  F.Hev := (if L >= 40 then 2 elsif L >= 15 then 1 else 0);
               end if;
               F.Inner := I4;
               Frame_Filters (S, I4) := F;
            end;
         end loop;
      end loop;

      Y_Plane.Data := new Byte_Buffer (0 .. Y_Stride * 16 * MB_H - 1);
      U_Plane.Data := new Byte_Buffer (0 .. UV_Stride * 8 * MB_H - 1);
      V_Plane.Data := new Byte_Buffer (0 .. UV_Stride * 8 * MB_H - 1);
      Strengths := new Strength_Array (0 .. MB_W * MB_H - 1);

      declare
         Y_P : Byte_Buffer renames Y_Plane.Data.all;
         U_P : Byte_Buffer renames U_Plane.Data.all;
         V_P : Byte_Buffer renames V_Plane.Data.all;
      begin
         --  Macroblocks, in raster order: modes, coefficients,
         --  reconstruction.
         declare
            Intra_T : array (0 .. 4 * MB_W - 1) of Natural := [others => B_DC_Pred];
            Intra_L : array (0 .. 3) of Natural;
            Top_NZ  : array (0 .. MB_W - 1) of Non_Zero := [others => [others => 0]];
            Left_NZ : Non_Zero;
            W       : Work_Area := [others => 0];
            Coeffs  : Coefficients;
            Codes   : array (0 .. 23) of Natural;
            Modes   : array (0 .. 15) of Natural := [others => B_DC_Pred];
         begin
            for MB_Y in 0 .. MB_H - 1 loop
               Left_NZ := [others => 0];
               Intra_L := [others => B_DC_Pred];
               for MB_X in 0 .. MB_W - 1 loop
                  declare
                     Token   : BD.Decoder renames Parts (MB_Y mod Part_Count);
                     Segment : Natural := 0;
                     Skip    : Boolean := False;
                     Is_4x4  : Boolean;
                     Y_Mode  : Natural := B_DC_Pred;
                     UV_Mode : Natural;
                     Q       : Quantiser;
                     Any     : Boolean := False;
                  begin
                     --  Modes (section 11), from partition 0.
                     if Update_Map then
                        Segment :=
                          (if BD.Get_Bit (Br, Seg_Probs (0)) = 0 then BD.Get_Bit (Br, Seg_Probs (1))
                           else 2 + BD.Get_Bit (Br, Seg_Probs (2)));
                     end if;
                     if Use_Skip then
                        Skip := BD.Get_Bit (Br, Skip_Prob) = 1;
                     end if;
                     Is_4x4 := BD.Get_Bit (Br, 145) = 0;
                     if not Is_4x4 then
                        Y_Mode :=
                          (if BD.Get_Bit (Br, 156) = 1
                           then (if BD.Get_Bit (Br, 128) = 1 then B_TM_Pred else B_HE_Pred)
                           else (if BD.Get_Bit (Br, 163) = 1 then B_VE_Pred else B_DC_Pred));
                        Intra_T (4 * MB_X .. 4 * MB_X + 3) := [others => Y_Mode];
                        Intra_L := [others => Y_Mode];
                     else
                        for Y in 0 .. 3 loop
                           declare
                              Mode : Natural := Intra_L (Y);
                           begin
                              for X in 0 .. 3 loop
                                 declare
                                    Above : constant Natural := Intra_T (4 * MB_X + X);
                                    Left  : constant Natural := Mode;

                                    function Bit (Node : Natural) return Natural is
                                      (BD.Get_Bit (Br, Natural (Sub_Block_Mode_Probabilities (Above, Left, Node))));
                                 begin
                                    Mode :=
                                      (if Bit (0) = 0 then B_DC_Pred
                                       elsif Bit (1) = 0 then B_TM_Pred
                                       elsif Bit (2) = 0 then B_VE_Pred
                                       elsif Bit (3) = 0
                                       then (if Bit (4) = 0 then B_HE_Pred
                                             elsif Bit (5) = 0 then B_RD_Pred
                                             else B_VR_Pred)
                                       elsif Bit (6) = 0 then B_LD_Pred
                                       elsif Bit (7) = 0 then B_VL_Pred
                                       elsif Bit (8) = 0 then B_HD_Pred
                                       else B_HU_Pred);
                                    Intra_T (4 * MB_X + X) := Mode;
                                    Modes (4 * Y + X) := Mode;
                                 end;
                              end loop;
                              Intra_L (Y) := Mode;
                           end;
                        end loop;
                     end if;
                     UV_Mode :=
                       (if BD.Get_Bit (Br, 142) = 0 then B_DC_Pred
                        elsif BD.Get_Bit (Br, 114) = 0 then B_VE_Pred
                        elsif BD.Get_Bit (Br, 183) = 1 then B_TM_Pred
                        else B_HE_Pred);

                     --  Coefficients (section 13), from this row's partition.
                     Coeffs := [others => 0];
                     Codes := [others => 0];
                     Q := Quants (Segment);
                     if Skip then
                        Top_NZ (MB_X) (0 .. 7) := [others => 0];
                        Left_NZ (0 .. 7) := [others => 0];
                        if not Is_4x4 then
                           Top_NZ (MB_X) (8) := 0;
                           Left_NZ (8) := 0;
                        end if;
                     else
                        declare
                           First : Natural := 0;
                           Kind  : Natural := 3;
                           Count : Natural;
                        begin
                           if not Is_4x4 then
                              declare
                                 DC : Coefficients := [others => 0];
                              begin
                                 Count := Get_Coeffs
                                   (Token, Probs, 1, Top_NZ (MB_X) (8) + Left_NZ (8), Q.Y2.DC, Q.Y2.AC, 0, DC, 0);
                                 Top_NZ (MB_X) (8) := (if Count > 0 then 1 else 0);
                                 Left_NZ (8) := Top_NZ (MB_X) (8);
                                 if Count > 1 then
                                    Transform_WHT (DC, Coeffs);
                                 else
                                    for I in 0 .. 15 loop
                                       Coeffs (16 * I) := Asr (DC (0) + 3, 3);
                                    end loop;
                                 end if;
                              end;
                              First := 1;
                              Kind := 0;
                           end if;
                           for Y in 0 .. 3 loop
                              declare
                                 L : Natural := Left_NZ (Y);
                              begin
                                 for X in 0 .. 3 loop
                                    Count := Get_Coeffs
                                      (Token, Probs, Kind, L + Top_NZ (MB_X) (X), Q.Y1.DC, Q.Y1.AC, First, Coeffs,
                                       16 * (4 * Y + X));
                                    L := (if Count > First then 1 else 0);
                                    Top_NZ (MB_X) (X) := L;
                                    Codes (4 * Y + X) := Code_Of (Count, Coeffs (16 * (4 * Y + X)) /= 0);
                                 end loop;
                                 Left_NZ (Y) := L;
                              end;
                           end loop;
                           for Ch in 0 .. 1 loop
                              for Y in 0 .. 1 loop
                                 declare
                                    L : Natural := Left_NZ (4 + 2 * Ch + Y);
                                 begin
                                    for X in 0 .. 1 loop
                                       declare
                                          Block : constant Natural := 16 + 4 * Ch + 2 * Y + X;
                                       begin
                                          Count := Get_Coeffs
                                            (Token, Probs, 2, L + Top_NZ (MB_X) (4 + 2 * Ch + X), Q.UV.DC, Q.UV.AC,
                                             0, Coeffs, 16 * Block);
                                          L := (if Count > 0 then 1 else 0);
                                          Top_NZ (MB_X) (4 + 2 * Ch + X) := L;
                                          Codes (Block) := Code_Of (Count, Coeffs (16 * Block) /= 0);
                                       end;
                                    end loop;
                                    Left_NZ (4 + 2 * Ch + Y) := L;
                                 end;
                              end loop;
                           end loop;
                           Any := (for some C of Codes => C > 0);
                        end;
                     end if;
                     if BD.Past_End (Token) then
                        raise Malformed_Data;
                     end if;

                     Reconstruct :
                     declare
                        X0 : constant Natural := 16 * MB_X;
                        Y0 : constant Natural := 16 * MB_Y;
                        C0 : constant Natural := 8 * MB_X;
                        R0 : constant Natural := 8 * MB_Y;

                        --  The edge samples to the left and above, from the
                        --  planes (not yet loop-filtered); 127 above the
                        --  frame, 129 left of it.
                        function Left_Of (P : Byte_Buffer; Row, Col, Stride : Natural) return Integer is
                          (if MB_X = 0 then 129 else Get (P, Row * Stride + Col - 1));
                        function Above (P : Byte_Buffer; Row, Col, Stride : Natural) return Integer is
                          (if MB_Y = 0 then 127 else Get (P, (Row - 1) * Stride + Col));
                     begin
                        for J in 0 .. 15 loop
                           W (Y_Off + J * BPS - 1) := Left_Of (Y_P, Y0 + J, X0, Y_Stride);
                           W (Y_Off - BPS + J) := Above (Y_P, Y0, X0 + J, Y_Stride);
                        end loop;
                        for J in 0 .. 7 loop
                           W (U_Off + J * BPS - 1) := Left_Of (U_P, R0 + J, C0, UV_Stride);
                           W (V_Off + J * BPS - 1) := Left_Of (V_P, R0 + J, C0, UV_Stride);
                           W (U_Off - BPS + J) := Above (U_P, R0, C0 + J, UV_Stride);
                           W (V_Off - BPS + J) := Above (V_P, R0, C0 + J, UV_Stride);
                        end loop;
                        if MB_Y = 0 then
                           W (Y_Off - BPS - 1) := 127;
                           W (U_Off - BPS - 1) := 127;
                           W (V_Off - BPS - 1) := 127;
                        elsif MB_X = 0 then
                           W (Y_Off - BPS - 1) := 129;
                           W (U_Off - BPS - 1) := 129;
                           W (V_Off - BPS - 1) := 129;
                        else
                           W (Y_Off - BPS - 1) := Get (Y_P, (Y0 - 1) * Y_Stride + X0 - 1);
                           W (U_Off - BPS - 1) := Get (U_P, (R0 - 1) * UV_Stride + C0 - 1);
                           W (V_Off - BPS - 1) := Get (V_P, (R0 - 1) * UV_Stride + C0 - 1);
                        end if;
                        --  Above-right, for the 4x4 modes: the bottom row of
                        --  the macroblock above-right (the last sample above
                        --  repeated at the frame's right edge); the same four
                        --  serve each later row of sub-blocks.
                        for J in 0 .. 3 loop
                           W (Y_Off - BPS + 16 + J) :=
                             (if MB_Y = 0 then 127
                              elsif MB_X = MB_W - 1 then Get (Y_P, (Y0 - 1) * Y_Stride + X0 + 15)
                              else Get (Y_P, (Y0 - 1) * Y_Stride + X0 + 16 + J));
                           for R in 1 .. 3 loop
                              W (Y_Off + (4 * R - 1) * BPS + 16 + J) := W (Y_Off - BPS + 16 + J);
                           end loop;
                        end loop;

                        --  Predict, then add the residuals.
                        if Is_4x4 then
                           for N in 0 .. 15 loop
                              declare
                                 Dst : constant Integer := Y_Off + 4 * (N mod 4) + 4 * BPS * (N / 4);
                              begin
                                 Predict_4 (W, Dst, Modes (N));
                                 if Codes (N) > 0 then
                                    Transform (Coeffs, 16 * N, W, Dst);
                                 end if;
                              end;
                           end loop;
                        else
                           Predict_Block
                             (W, Y_Off, 16,
                              (if Y_Mode /= B_DC_Pred then Y_Mode
                               elsif MB_X = 0 then (if MB_Y = 0 then DC_No_Top_Left else DC_No_Left)
                               elsif MB_Y = 0 then DC_No_Top
                               else B_DC_Pred));
                           for N in 0 .. 15 loop
                              if Codes (N) > 0 then
                                 Transform (Coeffs, 16 * N, W, Y_Off + 4 * (N mod 4) + 4 * BPS * (N / 4));
                              end if;
                           end loop;
                        end if;
                        declare
                           Chroma_Mode : constant Natural :=
                             (if UV_Mode /= B_DC_Pred then UV_Mode
                              elsif MB_X = 0 then (if MB_Y = 0 then DC_No_Top_Left else DC_No_Left)
                              elsif MB_Y = 0 then DC_No_Top
                              else B_DC_Pred);
                        begin
                           Predict_Block (W, U_Off, 8, Chroma_Mode);
                           Predict_Block (W, V_Off, 8, Chroma_Mode);
                        end;
                        for N in 0 .. 3 loop
                           if Codes (16 + N) > 0 then
                              Transform (Coeffs, 16 * (16 + N), W, U_Off + 4 * (N mod 2) + 4 * BPS * (N / 2));
                           end if;
                           if Codes (20 + N) > 0 then
                              Transform (Coeffs, 16 * (20 + N), W, V_Off + 4 * (N mod 2) + 4 * BPS * (N / 2));
                           end if;
                        end loop;

                        for J in 0 .. 15 loop
                           for I in 0 .. 15 loop
                              Y_P ((Y0 + J) * Y_Stride + X0 + I) := Byte (W (Y_Off + J * BPS + I));
                           end loop;
                        end loop;
                        for J in 0 .. 7 loop
                           for I in 0 .. 7 loop
                              U_P ((R0 + J) * UV_Stride + C0 + I) := Byte (W (U_Off + J * BPS + I));
                              V_P ((R0 + J) * UV_Stride + C0 + I) := Byte (W (V_Off + J * BPS + I));
                           end loop;
                        end loop;
                     end Reconstruct;

                     declare
                        F : Filter_Strength := Frame_Filters (Segment, Is_4x4);
                     begin
                        F.Inner := F.Inner or else Any;
                        Strengths (MB_Y * MB_W + MB_X) := F;
                     end;
                  end;
               end loop;
               if BD.Past_End (Br) then
                  raise Malformed_Data;
               end if;
            end loop;
         end;

         --  The loop filter, over the whole frame in raster order: each
         --  macroblock's left edge, inner vertical edges, top edge, inner
         --  horizontal edges.
         if Filter_Type > 0 then
            for MB_Y in 0 .. MB_H - 1 loop
               for MB_X in 0 .. MB_W - 1 loop
                  declare
                     F     : constant Filter_Strength := Strengths (MB_Y * MB_W + MB_X);
                     Y_At  : constant Natural := 16 * MB_Y * Y_Stride + 16 * MB_X;
                     C_At  : constant Natural := 8 * MB_Y * UV_Stride + 8 * MB_X;
                     Limit : constant Natural := F.Limit;
                     In_L  : constant Natural := F.Interior;
                  begin
                     if Limit = 0 then
                        null;
                     elsif Filter_Type = 1 then
                        if MB_X > 0 then
                           Simple_Edge (Y_P, Y_At, 1, Y_Stride, 16, Limit + 4);
                        end if;
                        if F.Inner then
                           for K in 1 .. 3 loop
                              Simple_Edge (Y_P, Y_At + 4 * K, 1, Y_Stride, 16, Limit);
                           end loop;
                        end if;
                        if MB_Y > 0 then
                           Simple_Edge (Y_P, Y_At, Y_Stride, 1, 16, Limit + 4);
                        end if;
                        if F.Inner then
                           for K in 1 .. 3 loop
                              Simple_Edge (Y_P, Y_At + 4 * K * Y_Stride, Y_Stride, 1, 16, Limit);
                           end loop;
                        end if;
                     else
                        if MB_X > 0 then
                           Normal_Edge (Y_P, Y_At, 1, Y_Stride, 16, Limit + 4, In_L, F.Hev, True);
                           Normal_Edge (U_P, C_At, 1, UV_Stride, 8, Limit + 4, In_L, F.Hev, True);
                           Normal_Edge (V_P, C_At, 1, UV_Stride, 8, Limit + 4, In_L, F.Hev, True);
                        end if;
                        if F.Inner then
                           for K in 1 .. 3 loop
                              Normal_Edge (Y_P, Y_At + 4 * K, 1, Y_Stride, 16, Limit, In_L, F.Hev, False);
                           end loop;
                           Normal_Edge (U_P, C_At + 4, 1, UV_Stride, 8, Limit, In_L, F.Hev, False);
                           Normal_Edge (V_P, C_At + 4, 1, UV_Stride, 8, Limit, In_L, F.Hev, False);
                        end if;
                        if MB_Y > 0 then
                           Normal_Edge (Y_P, Y_At, Y_Stride, 1, 16, Limit + 4, In_L, F.Hev, True);
                           Normal_Edge (U_P, C_At, UV_Stride, 1, 8, Limit + 4, In_L, F.Hev, True);
                           Normal_Edge (V_P, C_At, UV_Stride, 1, 8, Limit + 4, In_L, F.Hev, True);
                        end if;
                        if F.Inner then
                           for K in 1 .. 3 loop
                              Normal_Edge (Y_P, Y_At + 4 * K * Y_Stride, Y_Stride, 1, 16, Limit, In_L, F.Hev, False);
                           end loop;
                           Normal_Edge (U_P, C_At + 4 * UV_Stride, UV_Stride, 1, 8, Limit, In_L, F.Hev, False);
                           Normal_Edge (V_P, C_At + 4 * UV_Stride, UV_Stride, 1, 8, Limit, In_L, F.Hev, False);
                        end if;
                     end if;
                  end;
               end loop;
            end loop;
         end if;
         Free (Strengths);

         --  YUV 4:2:0 to RGB. Chroma is upsampled as libwebp's "fancy"
         --  upsampler does: each output sample weighs the nearer chroma row
         --  3 to 1 against the farther, and the nearer column likewise, in
         --  two rounded steps; the colour conversion is its fixed-point one.
         declare
            type Row_Array is array (0 .. Width - 1) of Integer;

            Chroma_H  : constant Positive := (Height + 1) / 2;
            Last_Pair : constant Natural := (Width - 1) / 2;
            U_Row     : Row_Array;
            V_Row     : Row_Array;

            function Mult_Hi (V, Coeff : Integer) return Integer is (Asr (V * Coeff, 8)) with Inline;

            function Clip_6 (V : Integer) return Integer is
              (if V >= 0 and then V <= 16_383 then Asr (V, 6) elsif V < 0 then 0 else 255) with Inline;

            --  One chroma row for an output row, from the chroma rows
            --  starting at Near and Far in Plane.
            procedure Upsample (Plane : Byte_Buffer; Near, Far : Natural; Row : out Row_Array) is
               function N (X : Natural) return Integer is (Integer (Plane (Near + X))) with Inline;
               function F (X : Natural) return Integer is (Integer (Plane (Far + X))) with Inline;
            begin
               Row (0) := (3 * N (0) + F (0) + 2) / 4;
               for X in 1 .. Last_Pair loop
                  declare
                     Avg     : constant Integer := N (X - 1) + N (X) + F (X - 1) + F (X) + 8;
                     Diag_12 : constant Integer := (Avg + 2 * (N (X) + F (X - 1))) / 8;
                     Diag_03 : constant Integer := (Avg + 2 * (N (X - 1) + F (X))) / 8;
                  begin
                     Row (2 * X - 1) := (Diag_12 + N (X - 1)) / 2;
                     Row (2 * X) := (Diag_03 + N (X)) / 2;
                  end;
               end loop;
               if Width mod 2 = 0 then
                  Row (Width - 1) := (3 * N (Last_Pair) + F (Last_Pair) + 2) / 4;
               end if;
            end Upsample;
         begin
            for Y in 0 .. Height - 1 loop
               declare
                  Near : constant Natural := Y / 2;
                  Far  : constant Natural :=
                    (if Y = 0 then 0 elsif Y mod 2 = 1 then Natural'Min (Near + 1, Chroma_H - 1) else Near - 1);
               begin
                  Upsample (U_P, Near * UV_Stride, Far * UV_Stride, U_Row);
                  Upsample (V_P, Near * UV_Stride, Far * UV_Stride, V_Row);
                  for X in 0 .. Width - 1 loop
                     declare
                        L        : constant Integer := Mult_Hi (Integer (Y_P (Y * Y_Stride + X)), 19_077);
                        U        : constant Integer := U_Row (X);
                        V        : constant Integer := V_Row (X);
                        At_Pixel : constant Natural := 4 * (Y * Width + X);
                     begin
                        Pixels (At_Pixel) := Byte (Clip_6 (L + Mult_Hi (V, 26_149) - 14_234));
                        Pixels (At_Pixel + 1) := Byte (Clip_6 (L - Mult_Hi (U, 6_419) - Mult_Hi (V, 13_320) + 8_708));
                        Pixels (At_Pixel + 2) := Byte (Clip_6 (L + Mult_Hi (U, 33_050) - 17_685));
                        Pixels (At_Pixel + 3) := 255;
                     end;
                  end loop;
               end;
            end loop;
         end;
      end;
   exception
      when others =>
         Free (Strengths);
         raise;
   end Decode;

end Imagelib.Codecs.WebP.Lossy;
