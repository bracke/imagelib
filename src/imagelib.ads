with Ada.Containers.Vectors;
with Ada.Streams;
with Ada.Strings.Unbounded;

--  Images decoded to RGBA, in Ada, with no C library: the raster formats a
--  desktop application meets -- PNG, JPEG, GIF, BMP, ICO, PNM, XPM, TIFF
--  (BigTIFF and JPEG-compressed TIFF among them) and WebP -- and SVG at icon
--  grade, rendered at the size asked for.
--
--  One call takes an encoded image (bytes, or a file) and gives back its
--  pixels: four bytes each, R G B A, straight (not premultiplied) alpha,
--  row-major from the top-left, Width * 4 bytes a row with no padding.
--  Whatever the source -- a palette, grey, 16-bit channels, CMYK, an
--  interlaced or animated file -- the result is that one layout; an
--  animation gives its first frame.
--
--  A photo is turned upright as its orientation says -- a JPEG's EXIF
--  block, a TIFF's Orientation tag -- as browsers and most viewers show it,
--  unless the caller asks for the pixels as stored (Orient => False).
--
--  Every decode is bounded (Limits): a header declaring more pixels than
--  allowed is refused from the header, before anything is allocated for it,
--  so a hostile file costs a read and a refusal. Nothing here raises on bad
--  input: the Outcome says what happened.
package Imagelib is

   subtype Byte is Ada.Streams.Stream_Element;
   subtype Byte_Array is Ada.Streams.Stream_Element_Array;

   --  What an encoded image is, from its first bytes (Detect).
   type Format is (Unknown, PNG, JPEG, GIF, BMP, ICO, PNM, XPM, TIFF, WebP, SVG);

   --  How a decode went.
   type Outcome is
     (
      --  Decoded: the Image holds its pixels.
      Decoded,
      --  The bytes are no format this library knows.
      Unknown_Format,
      --  A known format, but a feature of it this library does not decode
      --  (a TIFF compression, an SVG construct it cannot draw at all).
      Unsupported,
      --  The bytes break their format: truncated, a bad checksum, a value
      --  out of range, data that decodes to more or less than declared.
      Malformed,
      --  The image is larger than Limits allow; refused before decoding.
      Over_Limit,
      --  The decode ran out of memory (Storage_Error) part way. That says
      --  nothing against the file: it may decode with more memory free, or
      --  at a smaller Max_Side.
      Out_Of_Memory,
      --  A file that could not be read (Decode_File only).
      Unreadable);

   --  What one decode may cost.
   type Limits is record
      --  The longest side a source may declare.
      Max_Source_Side   : Positive := 32_768;
      --  The most pixels a source may declare (64 Mpx: 256 MiB of RGBA).
      Max_Source_Pixels : Positive := 67_108_864;
      --  The largest input read (Decode_File) or accepted (Decode).
      Max_Input_Bytes   : Positive := 268_435_456;
   end record;

   Default_Limits : constant Limits := (others => <>);

   package Byte_Vectors is new Ada.Containers.Vectors
     (Index_Type => Natural, Element_Type => Byte, "=" => Ada.Streams."=");

   --  A decoded image: Width * Height pixels, Pixels holding 4 * Width *
   --  Height bytes (R, G, B, A each). Empty (0 x 0) when not decoded.
   type Image is record
      Width  : Natural := 0;
      Height : Natural := 0;
      Pixels : Byte_Vectors.Vector;
   end record;

   --  An image Width x Height, every pixel transparent black.
   --
   --  @param Width Its width.
   --  @param Height Its height.
   --  @return The image.
   function Blank (Width, Height : Natural) return Image;

   --  The format of an encoded image, from its signature (SVG from its
   --  first element, after any XML declaration, doctype and comments; a
   --  gzip stream is an SVGZ, so SVG).
   --
   --  @param Data The image's first bytes; a few hundred are enough.
   --  @return Its format, or Unknown.
   function Detect (Data : Byte_Array) return Format;

   --  The size an encoded image declares, from its header, without decoding
   --  it: for a caller to size a buffer, or refuse an image, before paying
   --  for a decode. An SVG's is its width and height, or its viewBox's. With
   --  Orient, it is the size Decode gives with Orient: a JPEG or TIFF turned
   --  a quarter by its orientation has its width and height swapped.
   --
   --  @param Data The encoded image.
   --  @param Width The declared width when True.
   --  @param Height The declared height when True.
   --  @param Orient Whether the size is the image's once turned upright.
   --  @return True when the size was read.
   function Extent
     (Data   : Byte_Array;
      Width  : out Natural;
      Height : out Natural;
      Orient : Boolean := True) return Boolean;

   --  A link in an SVG drawing: an a element's href, as written, and the
   --  box around what it draws, in the pixels of the image it came with
   --  (X0, Y0 its top left, X1, Y1 its bottom right; it may reach past
   --  them). Links that come later in the document are drawn above. An a
   --  inside a text element is the box around its glyphs. Name: what a
   --  screen reader may call it, its aria-label or else the text it holds
   --  (white space collapsed, at most 256 bytes), "" for neither.
   type Link_Area is record
      Href           : Ada.Strings.Unbounded.Unbounded_String;
      X0, Y0, X1, Y1 : Float := 0.0;
      Name           : Ada.Strings.Unbounded.Unbounded_String;
   end record;
   package Link_Areas is new Ada.Containers.Vectors (Positive, Link_Area);

   --  Decode an encoded image held in memory.
   --
   --  With Max_Side 0 a raster comes back at its own size and an SVG at its
   --  declared one. Otherwise the result fits Max_Side x Max_Side with its
   --  aspect kept: a larger raster is scaled down (by area), a smaller one
   --  scaled up only when Upscale is True, and an SVG is drawn at exactly
   --  that fit, sharp at any size.
   --
   --  With Orient, a JPEG with an EXIF orientation, or a TIFF with an
   --  Orientation tag, is turned upright (and mirrored, as it says) before
   --  it is fitted, so the result is the upright image's fit; turned a
   --  quarter, its width and height are swapped. Bounds hold either way:
   --  a side and a pixel count do not change when an image is turned.
   --
   --  @param Data The encoded image.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went.
   --  @param Max_Side The longest side wanted, 0 for the image's own size.
   --  @param Upscale Whether a raster smaller than Max_Side is enlarged.
   --  @param Bounds What the decode may cost.
   --  @param Orient Whether the image is turned as its orientation says;
   --    False gives the pixels as stored.
   procedure Decode
     (Data     : Byte_Array;
      Result   : out Image;
      Status   : out Outcome;
      Max_Side : Natural := 0;
      Upscale  : Boolean := False;
      Bounds   : Limits := Default_Limits;
      Orient   : Boolean := True);

   --  Decode, and give an SVG drawing's links where it is drawn: each a
   --  element with an href that draws something, in document order. Other
   --  formats have none.
   --
   --  @param Links The drawing's links when Status is Decoded; empty
   --    otherwise.
   procedure Decode
     (Data     : Byte_Array;
      Result   : out Image;
      Status   : out Outcome;
      Links    : out Link_Areas.Vector;
      Max_Side : Natural := 0;
      Upscale  : Boolean := False;
      Bounds   : Limits := Default_Limits;
      Orient   : Boolean := True);

   --  Decode an image file: Decode over its bytes, at most
   --  Bounds.Max_Input_Bytes of them (a larger file is Over_Limit, unread).
   --
   --  @param Path The file.
   --  @param Result The pixels when Status is Decoded; empty otherwise.
   --  @param Status How the decode went; Unreadable when the file was not read.
   --  @param Max_Side The longest side wanted, 0 for the image's own size.
   --  @param Upscale Whether a raster smaller than Max_Side is enlarged.
   --  @param Bounds What the decode may cost.
   --  @param Orient Whether the image is turned as its orientation says;
   --    False gives the pixels as stored.
   procedure Decode_File
     (Path     : String;
      Result   : out Image;
      Status   : out Outcome;
      Max_Side : Natural := 0;
      Upscale  : Boolean := False;
      Bounds   : Limits := Default_Limits;
      Orient   : Boolean := True);

   --  Source scaled to exactly Width x Height: by area average where it
   --  shrinks (no aliasing), bilinearly where it grows, both in premultiplied
   --  alpha so a transparent pixel's colour does not bleed into its
   --  neighbours.
   --
   --  @param Source The image to scale.
   --  @param Width The width wanted, at least 1.
   --  @param Height The height wanted, at least 1.
   --  @return The scaled image (Source itself when the size is the same).
   function Scale (Source : Image; Width, Height : Positive) return Image;

   --  The size Width x Height has once fitted into Max_Side x Max_Side with
   --  its aspect kept, each side at least 1.
   --
   --  @param Width The source width, at least 1.
   --  @param Height The source height, at least 1.
   --  @param Max_Side The box's side.
   --  @param Fit_Width The fitted width.
   --  @param Fit_Height The fitted height.
   procedure Fit
     (Width, Height : Positive;
      Max_Side      : Positive;
      Fit_Width     : out Positive;
      Fit_Height    : out Positive);

   --  Whether a declared Width x Height is within Bounds.
   --
   --  @param Width The declared width.
   --  @param Height The declared height.
   --  @param Bounds The limits.
   --  @return True when both sides and the pixel count are allowed.
   function Within (Width, Height : Natural; Bounds : Limits) return Boolean is
     (Width > 0 and then Height > 0
      and then Width <= Bounds.Max_Source_Side and then Height <= Bounds.Max_Source_Side
      and then Long_Long_Integer (Width) * Long_Long_Integer (Height) <= Long_Long_Integer (Bounds.Max_Source_Pixels));

end Imagelib;
