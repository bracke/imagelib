with Ada.Strings.Unbounded;

with Imagelib.Codecs.SVG.CSS;
with Imagelib.Codecs.SVG.Geometry;
with Imagelib.Codecs.SVG.Raster;
with Imagelib.Codecs.SVG.Stroker;

--  SVG's properties: their values parsed (colours, paints, lengths), and
--  the computed style of an element from its parent's, its presentation
--  attributes, the sheet's rules and its style attribute, in that order of
--  precedence, with inheritance where SVG has it.
private package Imagelib.Codecs.SVG.Styles is

   use Ada.Strings.Unbounded;
   use Imagelib.Codecs.SVG.Geometry;

   --  A colour, straight alpha, each channel 0 .. 1.
   type Color is record
      R, G, B, A : Real := 0.0;
   end record;

   Black : constant Color := (0.0, 0.0, 0.0, 1.0);

   type Paint_Kind is (No_Paint, Solid, Current_Color, Server);

   --  A fill or stroke: none, a colour, currentColor, or a paint server
   --  (url(#id)) with what to use if it cannot paint.
   type Paint is record
      Kind           : Paint_Kind := No_Paint;
      Value          : Color;
      Reference      : Unbounded_String;
      Fallback       : Paint_Kind := No_Paint;
      Fallback_Value : Color;
   end record;

   type Unit is (User, Percent, Em, Ex);

   --  A length: absolute units are user units (px) already.
   type Length is record
      Value : Real := 0.0;
      Unit  : Styles.Unit := User;
   end record;

   Max_Dashes : constant := 32;

   type Length_Array is array (1 .. Max_Dashes) of Length;

   type Overflow_Kind is (Overflow_Initial, Overflow_Visible, Overflow_Hidden);

   --  The colour space filter primitives work in.
   type Interpolation is (Interpolation_Auto, Interpolation_SRGB, Interpolation_Linear);

   type Font_Slant is (Upright, Italic, Oblique);

   type Anchor is (Anchor_Start, Anchor_Middle, Anchor_End);

   --  The direction property: the base direction of text.
   type Text_Direction is (Left_To_Right, Right_To_Left);

   --  The unicode-bidi property: how an element's text takes part in the
   --  bidirectional algorithm.
   type Bidi_Mode is (Bidi_Normal, Bidi_Embed, Bidi_Isolate, Bidi_Override, Bidi_Isolate_Override, Bidi_Plaintext);

   --  The computed values of the properties drawn with.
   type Style is record
      --  Inherited.
      Fill              : Paint := (Kind => Solid, Value => Black, others => <>);
      Fill_Opacity      : Real := 1.0;
      Fill_Rule         : Raster.Fill_Rule := Raster.Non_Zero;
      Stroke            : Paint;
      Stroke_Width      : Length := (1.0, User);
      Stroke_Opacity    : Real := 1.0;
      Line_Cap          : Stroker.Line_Cap := Stroker.Butt_Cap;
      Line_Join         : Stroker.Line_Join := Stroker.Miter_Join;
      Miter_Limit       : Real := 4.0;
      Dash_Count        : Natural := 0;
      Dashes            : Length_Array;
      Dash_Offset       : Length;
      Current           : Color := Black;
      Visible           : Boolean := True;
      Clip_Rule         : Raster.Fill_Rule := Raster.Non_Zero;
      --  librsvg's initial font size.
      Font_Size         : Real := 12.0;
      Font_Family       : Unbounded_String := To_Unbounded_String ("Times New Roman");
      --  100 .. 900, 400 normal, 700 bold.
      Font_Weight       : Positive := 400;
      Font_Style        : Font_Slant := Upright;
      Text_Anchor       : Anchor := Anchor_Start;
      Letter_Spacing    : Length;
      Word_Spacing      : Length;
      Direction         : Text_Direction := Left_To_Right;
      Filter_Space      : Interpolation := Interpolation_Linear;
      Marker_Start      : Unbounded_String;
      Marker_Mid        : Unbounded_String;
      Marker_End        : Unbounded_String;
      --  Not inherited.
      Opacity           : Real := 1.0;
      Display           : Boolean := True;
      Clip_Path         : Unbounded_String;
      Mask              : Unbounded_String;
      Filter            : Unbounded_String;
      Stop_Color        : Paint := (Kind => Solid, Value => Black, others => <>);
      Stop_Opacity      : Real := 1.0;
      Overflow          : Overflow_Kind := Overflow_Initial;
      Flood_Color       : Paint := (Kind => Solid, Value => Black, others => <>);
      Flood_Opacity     : Real := 1.0;
      Lighting_Color    : Paint := (Kind => Solid, Value => (1.0, 1.0, 1.0, 1.0), others => <>);
      Unicode_Bidi      : Bidi_Mode := Bidi_Normal;
      --  font-variant-ligatures: common-ligatures (liga, clig). Off for
      --  normal, as librsvg draws text (Pango leaves ligatures out of text
      --  with a letter-spacing attribute, which librsvg always sets).
      Common_Ligatures  : Boolean := False;
   end record;

   --  The style an element starts from: its parent's inherited properties,
   --  the others at their initial values.
   --
   --  @param Parent The parent's computed style.
   --  @return The starting style.
   function Inherit (Parent : Style) return Style;

   --  Set one property, ignoring a value that does not parse.
   --
   --  @param S The style being computed.
   --  @param Parent The parent's computed style (for inherit and em).
   --  @param Name The property.
   --  @param Value Its value.
   procedure Apply (S : in out Style; Parent : Style; Name, Value : String);

   --  Apply declarations in order.
   --
   --  @param S The style being computed.
   --  @param Parent The parent's computed style.
   --  @param Declarations The declarations, lowest precedence first.
   procedure Apply (S : in out Style; Parent : Style; Declarations : CSS.Declaration_Vectors.Vector);

   --  Whether a name is a property a presentation attribute may set.
   --
   --  @param Name The attribute's name.
   --  @return True for a property.
   function Is_Property (Name : String) return Boolean;

   --  Parse a colour: #rgb, #rgba, #rrggbb, #rrggbbaa, rgb(), rgba(),
   --  hsl(), hsla(), a named colour, or transparent.
   --
   --  @param Text The text.
   --  @param Result The colour when Ok.
   --  @param Ok False when it is no colour.
   procedure Parse_Color (Text : String; Result : out Color; Ok : out Boolean);

   --  Parse a length: a number with an optional unit (px, pt, pc, mm, cm,
   --  in, %, em, ex).
   --
   --  @param Text The text.
   --  @param Result The length when Ok.
   --  @param Ok False when it is no length.
   procedure Parse_Length (Text : String; Result : out Length; Ok : out Boolean);

   --  A length in user units.
   --
   --  @param L The length.
   --  @param Reference What 100% is.
   --  @param Font_Size What 1em is.
   --  @return The length in user units.
   function Resolve (L : Length; Reference : Real; Font_Size : Real := 16.0) return Real is
     (case L.Unit is
         when User    => L.Value,
         when Percent => L.Value / 100.0 * Reference,
         when Em      => L.Value * Font_Size,
         when Ex      => L.Value * Font_Size / 2.0);

   --  Parse a number or a percentage as a fraction (50% is 0.5).
   --
   --  @param Text The text.
   --  @param Result The value when Ok.
   --  @param Ok False when it is neither.
   procedure Parse_Fraction (Text : String; Result : out Real; Ok : out Boolean);

   --  The text inside url(...), for "url(#id)" the id; "" when Text is no
   --  local reference.
   --
   --  @param Text The text.
   --  @return The id referred to.
   function URL_Reference (Text : String) return String;

   --  Text without white space at either end.
   --
   --  @param Text The text.
   --  @return It trimmed.
   function Trim (Text : String) return String;

end Imagelib.Codecs.SVG.Styles;
