with Imagelib.Codecs.WebP.Lossless;

package body Imagelib.Codecs.WebP.Alpha is

   use Buffers;
   use type Ada.Streams.Stream_Element;
   use type Ada.Streams.Stream_Element_Offset;
   use type Word;

   No_Compression       : constant := 0;
   Lossless_Compression : constant := 1;

   type Filter is (None, Horizontal, Vertical, Gradient);

   procedure Decode (Data : Byte_Array; Width, Height : Positive; Pixels : in out Byte_Buffer) is
      Header : Natural;
      Method : Natural;
      Kind   : Filter;
      Plane  : Byte_Holder;
      Count  : constant Natural := Width * Height;
   begin
      if Data'Length < 2 then
         raise Malformed_Data;
      end if;
      Header := Natural (Data (Data'First));
      Method := Header mod 4;
      Kind := Filter'Val ((Header / 4) mod 4);
      --  Pre-processing (bits 4-5) may be 0 or 1; the top two are reserved.
      if Header / 16 > 1 then
         raise Malformed_Data;
      end if;

      Plane.Data := new Byte_Buffer (0 .. Count - 1);
      case Method is
         when No_Compression =>
            if Data'Length - 1 < Count then
               raise Malformed_Data;
            end if;
            for I in 0 .. Count - 1 loop
               Plane.Data (I) := Data (Data'First + 1 + Ada.Streams.Stream_Element_Offset (I));
            end loop;
         when Lossless_Compression =>
            declare
               Words : Word_Holder;
            begin
               Words.Data := Lossless.Decode_Stream (Data (Data'First + 1 .. Data'Last), Width, Height);
               for I in 0 .. Count - 1 loop
                  Plane.Data (I) := Byte ((Words.Data (I) / 256) mod 256);
               end loop;
            end;
         when others =>
            raise Malformed_Data;
      end case;

      --  Unfilter: each value a delta from a prediction made from the values
      --  already restored. The first row predicts from the left (the first
      --  pixel from 0); each later row's first pixel from the one above.
      declare
         P : Byte_Buffer renames Plane.Data.all;
      begin
         if Kind /= None then
            for X in 1 .. Width - 1 loop
               P (X) := P (X) + P (X - 1);
            end loop;
            for Y in 1 .. Height - 1 loop
               declare
                  Row : constant Natural := Y * Width;
               begin
                  P (Row) := P (Row) + P (Row - Width);
                  for X in 1 .. Width - 1 loop
                     case Kind is
                        when Horizontal =>
                           P (Row + X) := P (Row + X) + P (Row + X - 1);
                        when Vertical =>
                           P (Row + X) := P (Row + X) + P (Row + X - Width);
                        when Gradient =>
                           declare
                              G : constant Integer :=
                                Integer (P (Row + X - 1)) + Integer (P (Row + X - Width))
                                - Integer (P (Row + X - Width - 1));
                           begin
                              P (Row + X) := P (Row + X) + Byte (Integer'Max (0, Integer'Min (255, G)));
                           end;
                        when None =>
                           null;
                     end case;
                  end loop;
               end;
            end loop;
         end if;
         for I in 0 .. Count - 1 loop
            Pixels (4 * I + 3) := P (I);
         end loop;
      end;
   end Decode;

end Imagelib.Codecs.WebP.Alpha;
