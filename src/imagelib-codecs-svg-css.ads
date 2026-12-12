with Ada.Containers.Vectors;
with Ada.Strings.Unbounded;

with Imagelib.Codecs.SVG.XML;

--  The CSS an SVG icon carries: declarations in style attributes, and
--  <style> sheets of rules whose selectors are type, universal, class, id
--  and attribute selectors, compounded, grouped with commas, and related by
--  descendant and child combinators, with :first-child. Rules apply by
--  specificity, then order; a selector with anything else never matches, and
--  @-rules are skipped.
private package Imagelib.Codecs.SVG.CSS is

   use Ada.Strings.Unbounded;

   --  One "name: value" pair.
   type Declaration is record
      Name      : Unbounded_String;
      Value     : Unbounded_String;
      Important : Boolean := False;
   end record;

   package Declaration_Vectors is new Ada.Containers.Vectors (Positive, Declaration);

   --  Parse a declaration block ("fill: red; stroke: blue") and add its
   --  declarations, names lower-cased, in order.
   --
   --  @param Text The block, without braces.
   --  @param Into Where the declarations go.
   procedure Parse_Declarations (Text : String; Into : in out Declaration_Vectors.Vector);

   --  A document's style sheets, as rules.
   type Sheet is private;

   --  Add a style sheet's rules.
   --
   --  @param S The sheet.
   --  @param Text The sheet's text.
   procedure Add (S : in out Sheet; Text : String);

   --  Whether a sheet has no rules.
   --
   --  @param S The sheet.
   --  @return True when empty.
   function Is_Empty (S : Sheet) return Boolean;

   --  The declarations of the rules matching an element, in the order they
   --  apply (by specificity, then by order in the sheet).
   --
   --  @param S The sheet.
   --  @param Doc The document.
   --  @param N The element.
   --  @param Into Where the declarations go.
   procedure Match (S : Sheet; Doc : XML.Document; N : XML.Node_Id; Into : in out Declaration_Vectors.Vector);

private

   package String_Vectors is new Ada.Containers.Vectors (Positive, Unbounded_String);

   type Attribute_Test is (Present, Equals, Includes);

   type Attribute_Selector is record
      Name  : Unbounded_String;
      Test  : Attribute_Test := Present;
      Value : Unbounded_String;
   end record;

   package Attribute_Selector_Vectors is new Ada.Containers.Vectors (Positive, Attribute_Selector);

   type Combinator is (Descendant, Child);

   --  A compound selector, and how it relates to the compound before it.
   type Compound is record
      Element     : Unbounded_String;
      Ids         : String_Vectors.Vector;
      Classes     : String_Vectors.Vector;
      Attributes  : Attribute_Selector_Vectors.Vector;
      First_Child : Boolean := False;
      Relation    : Combinator := Descendant;
   end record;

   package Compound_Vectors is new Ada.Containers.Vectors (Positive, Compound);

   type Rule is record
      Selector     : Compound_Vectors.Vector;
      Specificity  : Natural := 0;
      Order        : Natural := 0;
      Declarations : Declaration_Vectors.Vector;
   end record;

   package Rule_Vectors is new Ada.Containers.Vectors (Positive, Rule);

   type Sheet is record
      Rules : Rule_Vectors.Vector;
   end record;

end Imagelib.Codecs.SVG.CSS;
