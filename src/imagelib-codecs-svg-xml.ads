with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

--  A small non-validating XML parser, enough for SVG: elements, attributes
--  in either quote, the predefined entities and character references, CDATA,
--  comments, processing instructions, and a doctype whose internal subset is
--  skipped except for simple general entities, which are honoured. It builds
--  a tree of elements; character data is kept only where SVG needs it (the
--  text of a style element), or in every element when asked (for the other
--  XML imagelib reads: fontconfig's configuration).
--
--  Namespaces are handled by prefix, as icon files use them: an element with
--  no prefix or the "svg:" prefix is SVG, any other prefix is foreign
--  (Inkscape's and Sodipodi's metadata). "xlink:href" is stored as "href".
--
--  Everything is bounded -- depth, element count, entity expansion -- so a
--  hostile document is refused rather than followed.
private package Imagelib.Codecs.SVG.XML is

   use Ada.Strings.Unbounded;

   --  An element of a parsed document; No_Node for none.
   type Node_Id is new Natural;

   No_Node : constant Node_Id := 0;

   --  A parsed document.
   type Document is private;

   --  The deepest element nesting accepted.
   Max_Depth : constant := 256;

   --  The most elements accepted.
   Max_Elements : constant := 200_000;

   --  Parse a document.
   --
   --  @param Text The document, one byte a Character (UTF-8 left as bytes).
   --  @param Doc The tree when Ok.
   --  @param Ok False when the text is not well-formed or breaks a bound.
   --  @param Root_Only Stop once the root element's start tag is read (for
   --    its attributes alone).
   --  @param All_Text Keep every element's character data, not only a style
   --    element's (and make no #text nodes: a text element is not SVG's).
   procedure Parse
     (Text : String; Doc : out Document; Ok : out Boolean; Root_Only : Boolean := False; All_Text : Boolean := False);

   --  The root element.
   --
   --  @param Doc The document.
   --  @return Its root, or No_Node.
   function Root (Doc : Document) return Node_Id;

   --  How many elements the document has; they are numbered 1 .. Count.
   --
   --  @param Doc The document.
   --  @return The element count.
   function Count (Doc : Document) return Natural;

   --  An element's local name (its prefix removed).
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return The name.
   function Name (Doc : Document; N : Node_Id) return String;

   --  Whether an element is in a namespace other than SVG's.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return True for a foreign element.
   function Is_Foreign (Doc : Document; N : Node_Id) return Boolean;

   --  An element's parent.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return Its parent, No_Node for the root.
   function Parent (Doc : Document; N : Node_Id) return Node_Id;

   --  An element's first child element.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return The child, or No_Node.
   function First_Child (Doc : Document; N : Node_Id) return Node_Id;

   --  The element after N among its parent's children.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return The sibling, or No_Node.
   function Next_Sibling (Doc : Document; N : Node_Id) return Node_Id;

   --  How many attributes an element has.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return The count.
   function Attribute_Count (Doc : Document; N : Node_Id) return Natural;

   --  An attribute's name.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @param I Which attribute, 1 .. Attribute_Count.
   --  @return Its name.
   function Attribute_Name (Doc : Document; N : Node_Id; I : Positive) return String;

   --  An attribute's value, entities expanded.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @param I Which attribute, 1 .. Attribute_Count.
   --  @return Its value.
   function Attribute_Value (Doc : Document; N : Node_Id; I : Positive) return String;

   --  Whether an element has an attribute.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @param Attribute The attribute's name.
   --  @return True when present.
   function Has (Doc : Document; N : Node_Id; Attribute : String) return Boolean;

   --  An attribute's value.
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @param Attribute The attribute's name.
   --  @return Its value, "" when absent.
   function Get (Doc : Document; N : Node_Id; Attribute : String) return String;

   --  The character data of an element (kept for style elements only,
   --  unless parsed with All_Text).
   --
   --  @param Doc The document.
   --  @param N The element.
   --  @return The text.
   function Text (Doc : Document; N : Node_Id) return String;

   --  Whether a node is character data within a text element: a node
   --  named "#text", foreign so the tree walk passes it by, its Text the
   --  characters (references expanded, adjacent runs and CDATA joined).
   --
   --  @param Doc The document.
   --  @param N The node.
   --  @return True for character data.
   function Is_Text (Doc : Document; N : Node_Id) return Boolean;

   --  The node before N among its parent's children.
   --
   --  @param Doc The document.
   --  @param N The node.
   --  @return The sibling before, or No_Node.
   function Previous_Sibling (Doc : Document; N : Node_Id) return Node_Id;

private

   type Element is record
      Name         : Unbounded_String;
      Raw_Name     : Unbounded_String;
      Foreign      : Boolean := False;
      Parent       : Node_Id := No_Node;
      First_Child  : Node_Id := No_Node;
      Last_Child   : Node_Id := No_Node;
      Next_Sibling : Node_Id := No_Node;
      First_Attr   : Positive := 1;
      Attr_Count   : Natural := 0;
      Keep_Text    : Boolean := False;
      --  Within a text element: its character data become #text nodes.
      In_Text      : Boolean := False;
      Text         : Unbounded_String;
   end record;

   type Attribute is record
      Name  : Unbounded_String;
      Value : Unbounded_String;
   end record;

   package Element_Vectors is new Ada.Containers.Vectors (Positive, Element);
   package Attribute_Vectors is new Ada.Containers.Vectors (Positive, Attribute);

   type Document is record
      Elements   : Element_Vectors.Vector;
      Attributes : Attribute_Vectors.Vector;
   end record;

end Imagelib.Codecs.SVG.XML;
