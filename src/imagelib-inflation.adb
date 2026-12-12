package body Imagelib.Inflation is

   use type Ada.Streams.Stream_Element_Offset;

   subtype Offset is Ada.Streams.Stream_Element_Offset;

   Chunk : constant := 65_536;

   procedure Inflate
     (Compressed : Byte_Array;
      Header     : Zlib.Header_Type;
      Max_Output : Natural;
      Result     : out Byte_Vectors.Vector;
      Ok         : out Boolean)
   is
      Filter   : Zlib.Filter_Type;
      Position : Offset := Compressed'First;
      Output   : Byte_Array (1 .. Chunk);

      procedure Close_Filter is
      begin
         if Zlib.Is_Open (Filter) then
            Zlib.Close (Filter, Ignore_Error => True);
         end if;
      exception
         --  Closing after a failure: the failure is what is reported.
         when others =>
            null;
      end Close_Filter;

      --  Keep Output (1 .. Last); False when that passes Max_Output.
      function Keep (Last : Offset) return Boolean is
         Count : constant Natural := (if Last < Output'First then 0 else Natural (Last - Output'First + 1));
      begin
         if Count > Max_Output - Natural (Result.Length) then
            return False;
         end if;
         for I in Output'First .. Output'First + Offset (Count) - 1 loop
            Result.Append (Output (I));
         end loop;
         return True;
      end Keep;

      procedure Fail is
      begin
         Close_Filter;
         Result.Clear;
         Ok := False;
      end Fail;
   begin
      Result.Clear;
      Ok := False;
      Zlib.Inflate_Init (Filter, Header => Header);
      while Position <= Compressed'Last loop
         declare
            In_Last  : Offset;
            Out_Last : Offset;
            Before   : constant Offset := Position;
         begin
            Zlib.Translate (Filter, Compressed (Position .. Compressed'Last), In_Last, Output, Out_Last);
            if not Keep (Out_Last) then
               Fail;
               return;
            end if;
            if In_Last >= Before then
               Position := In_Last + 1;
            end if;
            if Zlib.Stream_End (Filter) then
               if Position <= Compressed'Last then
                  Fail;  --  bytes after the stream's end
                  return;
               end if;
               exit;
            end if;
            if In_Last < Before and then Out_Last < Output'First then
               Fail;  --  no progress: a stream that cannot go on
               return;
            end if;
         end;
      end loop;

      while not Zlib.Stream_End (Filter) loop
         declare
            Empty    : constant Byte_Array (1 .. 0) := [];
            In_Last  : Offset;
            Out_Last : Offset;
         begin
            Zlib.Translate (Filter, Empty, In_Last, Output, Out_Last, Zlib.Finish);
            if not Keep (Out_Last) or else (Out_Last < Output'First and then not Zlib.Stream_End (Filter)) then
               Fail;  --  truncated
               return;
            end if;
         end;
      end loop;
      Zlib.Close (Filter);
      Ok := True;
   exception
      --  zlib raises on corrupt data: that is a failed inflate.
      when others =>
         Fail;
   end Inflate;

end Imagelib.Inflation;
