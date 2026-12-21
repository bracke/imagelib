--  JPEG, through jpeglib: baseline and progressive, grey, YCbCr, RGB and CMYK,
--  decoded to RGBA, with the orientation its EXIF block gives; and the JPEG
--  streams a TIFF holds (Decode_Embedded).
package Imagelib.Codecs.JPEG is

   --  The size the image declares, from its header alone, as stored.
   --
   --  @param Data The encoded image.
   --  @param Width The declared width when True.
   --  @param Height The declared height when True.
   --  @param Turn The orientation its EXIF block gives, 1 without one.
   --  @return True when the header was read.
   function Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Turn   : out Orientation) return Boolean;

   --  Decode the image to RGBA (Imagelib.Image's layout), as stored: the
   --  orientation is given, not applied. At its own size, or -- told the
   --  longest side the caller wants -- decoded at a half, a quarter or an
   --  eighth of it and averaged down by a whole factor, to no less than
   --  half as much again as that, which the caller scales the rest of the way
   --  -- or, when the camera stored a preview of the picture's shape at
   --  least that large in its EXIF block, that preview
   --  (to the fit of Source_Width x Source_Height, not of the smaller
   --  result's). A header over Bounds is Over_Limit before anything is
   --  allocated.
   --
   --  @param Data The encoded image.
   --  @param Bounds What the decode may cost.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went.
   --  @param Turn The orientation its EXIF block gives, 1 without one.
   --  @param Source_Width The image's own width as stored, 0 unless Decoded.
   --  @param Source_Height The image's own height as stored, 0 unless Decoded.
   --  @param Wanted_Side The longest side wanted, 0 for the image's own size.
   procedure Decode
     (Data        : Byte_Array;
      Bounds      : Limits;
      Result      : out Image;
      Status      : out Outcome;
      Turn        : out Orientation;
      Source_Width  : out Natural;
      Source_Height : out Natural;
      Wanted_Side : Natural := 0);

   --  How a JPEG stream held in a container stores its colour, as the
   --  container (not the stream, which may carry no JFIF or Adobe marker)
   --  says: one grey component, or three, YCbCr to be converted or RGB as
   --  it is.
   type Stored_Colour is (Grey, YCbCr, RGB);

   --  Decode a JPEG stream held in a TIFF strip or tile to its samples, one
   --  byte each, Grey one a pixel and the others three (R, G, B), row-major
   --  with no padding. An abbreviated stream is completed by the tables
   --  stream (TIFF's JPEGTables), as libtiff does: Tables without its EOI,
   --  then Stream without its SOI.
   --
   --  @param Tables The tables stream; empty when the stream is complete.
   --  @param Stream The stream.
   --  @param Colour How it stores its colour; a stream with another number
   --    of components is Malformed.
   --  @param Bounds What the decode may cost.
   --  @param Width The width the stream must declare.
   --  @param Least_Rows The fewest rows it may declare.
   --  @param Most_Rows The most rows it may declare.
   --  @param Output Where the samples go, from its first byte: room for
   --    Most_Rows rows.
   --  @param Status How the decode went: Malformed when the stream is not
   --    one, or declares another size.
   procedure Decode_Embedded
     (Tables     : Byte_Array;
      Stream     : Byte_Array;
      Colour     : Stored_Colour;
      Bounds     : Limits;
      Width      : Positive;
      Least_Rows : Positive;
      Most_Rows  : Positive;
      Output     : in out Byte_Array;
      Status     : out Outcome);

end Imagelib.Codecs.JPEG;
