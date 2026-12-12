#!/usr/bin/env python3
"""Write src/imagelib-codecs-svg-unicode.ad[sb] from the Unicode Character Database.

The tables SVG text shaping needs: bidi classes, mirrored and paired
brackets (UAX #9), joining types and the Arabic presentation forms, general
category marks and canonical combining classes, canonical pair
compositions, default ignorables, and the scripts shaping tells apart.

    python3 tools/make_unicode.py [UCD directory, default /usr/share/unicode]
"""
import os
import re
import sys

UCD = sys.argv[1] if len(sys.argv) > 1 else "/usr/share/unicode"
HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(HERE, "src", "imagelib-codecs-svg-unicode")

BIDI = ["L", "R", "AL", "EN", "ES", "ET", "AN", "CS", "NSM", "BN", "B", "S", "WS", "ON", "LRE", "LRO", "RLE",
        "RLO", "PDF", "LRI", "RLI", "FSI", "PDI"]
JOINING = {"U": "Non_Joining", "R": "Right_Joining", "L": "Left_Joining", "D": "Dual_Joining",
           "C": "Join_Causing", "T": "Transparent"}
SCRIPTS = ["Common", "Inherited", "Latin", "Greek", "Cyrillic", "Armenian", "Hebrew", "Arabic", "Syriac", "Thaana",
           "Nko", "Devanagari", "Bengali", "Gurmukhi", "Gujarati", "Oriya", "Tamil", "Telugu", "Kannada",
           "Malayalam", "Sinhala", "Thai", "Lao", "Tibetan", "Myanmar", "Georgian", "Hangul", "Ethiopic", "Khmer",
           "Mongolian", "Hiragana", "Katakana", "Bopomofo", "Han"]


def ranges_file(name, default=None):
    """code -> value from a file of 'XXXX..YYYY ; value' lines."""
    values = {}
    for line in open(os.path.join(UCD, name), encoding="utf-8"):
        line = line.split("#")[0].strip()
        if not line:
            continue
        parts = [p.strip() for p in line.split(";")]
        a, _, b = parts[0].partition("..")
        for c in range(int(a, 16), int(b or a, 16) + 1):
            values[c] = parts[1]
    return values


def runs(values, default):
    """Merged (first, last, value) runs of a code -> value map, the default left out."""
    out = []
    for c in sorted(values):
        v = values[c]
        if v == default:
            continue
        if out and out[-1][1] == c - 1 and out[-1][2] == v:
            out[-1][1] = c
        else:
            out.append([c, c, v])
    return out


def wrap(names):
    rows, row = [], ""
    for n in names:
        piece = n + ", "
        if len(row) + len(piece) > 110:
            rows.append(row.rstrip())
            row = ""
        row += piece
    rows.append(row.rstrip().rstrip(","))
    return "\n      ".join(rows)


def hexa(c):
    return "16#%04X#" % c


def aggregate(name, type_name, items, fmt):
    lines = ["   %s : constant %s (1 .. %d) :=" % (name, type_name, len(items))]
    body = [fmt(i) for i in items]
    text = "     ["
    rows = []
    for i, b in enumerate(body):
        piece = b + ("," if i < len(body) - 1 else "];")
        if len(text) + len(piece) + 1 > 118:
            rows.append(text.rstrip())
            text = "      "
        text += piece + " "
    rows.append(text.rstrip())
    return "\n".join(lines + rows) + "\n"


def main():
    data = {}
    for line in open(os.path.join(UCD, "UnicodeData.txt"), encoding="utf-8"):
        f = line.rstrip("\n").split(";")
        data[int(f[0], 16)] = f
    # Ranges given as First/Last pairs in UnicodeData.
    general = {}
    combining = {}
    decomposition = {}
    for code, f in data.items():
        general[code] = f[2]
        if f[3] != "0":
            combining[code] = int(f[3])
        if f[5]:
            decomposition[code] = f[5]

    bidi = ranges_file("extracted/DerivedBidiClass.txt")
    bidi_runs = runs(bidi, "L")
    joining = ranges_file("extracted/DerivedJoiningType.txt")
    joining_runs = runs(joining, "U")
    ccc = ranges_file("extracted/DerivedCombiningClass.txt")
    ccc = {c: int(v) for c, v in ccc.items()}
    ccc_runs = runs(ccc, 0)
    gc = ranges_file("extracted/DerivedGeneralCategory.txt")
    marks = {c: True for c, v in gc.items() if v in ("Mn", "Mc", "Me")}
    mark_runs = runs(marks, None)
    core = {}
    for line in open(os.path.join(UCD, "DerivedCoreProperties.txt"), encoding="utf-8"):
        line = line.split("#")[0].strip()
        if not line:
            continue
        parts = [p.strip() for p in line.split(";")]
        if parts[1] == "Default_Ignorable_Code_Point":
            a, _, b = parts[0].partition("..")
            for c in range(int(a, 16), int(b or a, 16) + 1):
                core[c] = True
    ignorable_runs = runs(core, None)
    scripts = ranges_file("Scripts.txt")
    scripts = {c: (v if v in SCRIPTS else "Other") for c, v in scripts.items()}
    script_runs = runs(scripts, "Unknown")

    mirror = []
    for line in open(os.path.join(UCD, "BidiMirroring.txt"), encoding="utf-8"):
        line = line.split("#")[0].strip()
        if line:
            a, b = [int(p.strip(), 16) for p in line.split(";")]
            mirror.append((a, b))
    brackets = []
    for line in open(os.path.join(UCD, "BidiBrackets.txt"), encoding="utf-8"):
        line = line.split("#")[0].strip()
        if line:
            a, b, k = [p.strip() for p in line.split(";")]
            brackets.append((int(a, 16), int(b, 16), "Open" if k == "o" else "Close"))

    exclusions = set()
    for line in open(os.path.join(UCD, "DerivedNormalizationProps.txt"), encoding="utf-8"):
        line = line.split("#")[0].strip()
        if not line:
            continue
        parts = [p.strip() for p in line.split(";")]
        if parts[1] == "Full_Composition_Exclusion":
            a, _, b = parts[0].partition("..")
            for c in range(int(a, 16), int(b or a, 16) + 1):
                exclusions.add(c)
    pairs = []
    for code, d in sorted(decomposition.items()):
        if d.startswith("<"):
            continue
        parts = [int(p, 16) for p in d.split()]
        if len(parts) == 2:
            pairs.append((code, parts[0], parts[1], code not in exclusions))
    compose = sorted((a, b, c) for c, a, b, ok in pairs if ok)

    forms = {}
    lam_alef = []
    for code, d in decomposition.items():
        m = re.match(r"<(isolated|final|initial|medial)> (.*)", d)
        if not m or not (0xFB50 <= code <= 0xFEFF):
            continue
        parts = [int(p, 16) for p in m.group(2).split()]
        if len(parts) == 1:
            forms.setdefault(parts[0], {})
            forms[parts[0]].setdefault(m.group(1), code)
        elif len(parts) == 2 and parts[0] == 0x0644 and m.group(1) in ("isolated", "final"):
            lam_alef.append((parts[1], m.group(1), code))
    form_rows = sorted((base, f.get("isolated", 0), f.get("final", 0), f.get("initial", 0), f.get("medial", 0))
                       for base, f in forms.items() if 0x0600 <= base <= 0x06FF)
    lam_rows = sorted(set((a, dict((k, c) for x, k, c in lam_alef if x == a).get("isolated", 0),
                           dict((k, c) for x, k, c in lam_alef if x == a).get("final", 0)) for a, _, _ in lam_alef))

    spec = []
    body = []
    spec.append("""--  Generated by tools/make_unicode.py from the Unicode Character Database
--  (Unicode Data Files, Copyright Unicode, Inc., under the Unicode License
--  v3; see NOTICE). Do not edit: run the script.
--
--  The character properties SVG text shaping needs: bidi classes, mirrored
--  and paired brackets, joining types and Arabic presentation forms, marks,
--  canonical combining classes and pair compositions, default ignorables,
--  and scripts.
private package Imagelib.Codecs.SVG.Unicode is

   --  The bidirectional character types of UAX #9.
   type Bidi_Class is
     (%s);

   --  A character's bidirectional type.
   --
   --  @param Code The character.
   --  @return Its type (L for unassigned characters outside the default R and AL blocks).
   function Bidi_Class_Of (Code : Natural) return Bidi_Class;

   --  The mirrored character (Bidi_Mirroring_Glyph).
   --
   --  @param Code The character.
   --  @return Its mirror, or Code when it has none.
   function Mirror_Of (Code : Natural) return Natural;

   type Bracket_Kind is (No_Bracket, Open, Close);

   --  A character's paired bracket (Bidi_Paired_Bracket and its type).
   --
   --  @param Code The character.
   --  @param Kind Open, Close or No_Bracket.
   --  @param Pair The bracket it pairs with.
   procedure Bracket_Of (Code : Natural; Kind : out Bracket_Kind; Pair : out Natural);

   type Joining_Type is (Non_Joining, Right_Joining, Left_Joining, Dual_Joining, Join_Causing, Transparent);

   --  A character's joining type (Arabic, Syriac, N'Ko and other cursive scripts).
   --
   --  @param Code The character.
   --  @return Its joining type.
   function Joining_Of (Code : Natural) return Joining_Type;

   --  Whether a character is a mark (general category Mn, Mc or Me).
   --
   --  @param Code The character.
   --  @return True for a mark.
   function Is_Mark (Code : Natural) return Boolean;

   --  A character's canonical combining class.
   --
   --  @param Code The character.
   --  @return The class, 0 for a starter.
   function Combining_Class (Code : Natural) return Natural;

   --  Whether a character is a default ignorable code point (drawn as nothing).
   --
   --  @param Code The character.
   --  @return True for one.
   function Is_Default_Ignorable (Code : Natural) return Boolean;

   --  The scripts shaping tells apart; Other for the rest, Unknown for unassigned.
   type Script is
     (%s);

   --  A character's script.
   --
   --  @param Code The character.
   --  @return Its script.
   function Script_Of (Code : Natural) return Script;

   --  The canonical composition of a pair (not excluded from composition).
   --
   --  @param First The starter.
   --  @param Second The character after it.
   --  @return The composed character, or 0.
   function Compose (First, Second : Natural) return Natural;

   --  The canonical decomposition of a character into a pair.
   --
   --  @param Code The character.
   --  @param First Its first part, 0 when it has no pair decomposition.
   --  @param Second Its second part.
   procedure Decompose (Code : Natural; First, Second : out Natural);

   type Arabic_Form is (Isolated, Final, Initial, Medial);

   --  An Arabic letter's presentation form (Arabic Presentation Forms-A and -B).
   --
   --  @param Code The letter.
   --  @param Form The form.
   --  @return The presentation form's character, or 0.
   function Presentation_Form (Code : Natural; Form : Arabic_Form) return Natural;

   --  The lam-alef ligature of lam followed by an alef.
   --
   --  @param Alef The alef (U+0622, U+0623, U+0625 or U+0627).
   --  @param Final True for the final form (the lam joined to the letter before it).
   --  @return The ligature's character, or 0.
   function Lam_Alef (Alef : Natural; Final : Boolean) return Natural;

end Imagelib.Codecs.SVG.Unicode;
""" % (wrap(BIDI), wrap(SCRIPTS + ["Other", "Unknown"])))

    b = []
    b.append("""--  Generated by tools/make_unicode.py; do not edit.
package body Imagelib.Codecs.SVG.Unicode is

   type Bidi_Run is record
      First, Last : Natural;
      Value       : Bidi_Class;
   end record;
   type Bidi_Runs is array (Positive range <>) of Bidi_Run;

   type Joining_Run is record
      First, Last : Natural;
      Value       : Joining_Type;
   end record;
   type Joining_Runs is array (Positive range <>) of Joining_Run;

   type Script_Run is record
      First, Last : Natural;
      Value       : Script;
   end record;
   type Script_Runs is array (Positive range <>) of Script_Run;

   type Number_Run is record
      First, Last : Natural;
      Value       : Natural;
   end record;
   type Number_Runs is array (Positive range <>) of Number_Run;

   type Span is record
      First, Last : Natural;
   end record;
   type Spans is array (Positive range <>) of Span;

   type Code_Pair is record
      Code, Value : Natural;
   end record;
   type Code_Pairs is array (Positive range <>) of Code_Pair;

   type Bracket_Entry is record
      Code, Pair : Natural;
      Kind       : Bracket_Kind;
   end record;
   type Bracket_Entries is array (Positive range <>) of Bracket_Entry;

   type Triple is record
      A, B, C : Natural;
   end record;
   type Triples is array (Positive range <>) of Triple;

   type Form_Entry is record
      Code : Natural;
      Forms : Natural_4;
   end record;

""")
    b[-1] = b[-1].replace("""   type Form_Entry is record
      Code : Natural;
      Forms : Natural_4;
   end record;

""", """   type Form_List is array (Arabic_Form) of Natural;
   type Form_Entry is record
      Code  : Natural;
      Forms : Form_List;
   end record;
   type Form_Entries is array (Positive range <>) of Form_Entry;

""")
    b.append(aggregate("Bidi_Table", "Bidi_Runs", bidi_runs, lambda r: "(%s, %s, %s)" % (hexa(r[0]), hexa(r[1]), r[2])))
    b.append(aggregate("Joining_Table", "Joining_Runs", joining_runs,
                       lambda r: "(%s, %s, %s)" % (hexa(r[0]), hexa(r[1]), JOINING[r[2]])))
    b.append(aggregate("Script_Table", "Script_Runs", script_runs,
                       lambda r: "(%s, %s, %s)" % (hexa(r[0]), hexa(r[1]), r[2])))
    b.append(aggregate("Combining_Table", "Number_Runs", ccc_runs,
                       lambda r: "(%s, %s, %d)" % (hexa(r[0]), hexa(r[1]), r[2])))
    b.append(aggregate("Mark_Table", "Spans", mark_runs, lambda r: "(%s, %s)" % (hexa(r[0]), hexa(r[1]))))
    b.append(aggregate("Ignorable_Table", "Spans", ignorable_runs, lambda r: "(%s, %s)" % (hexa(r[0]), hexa(r[1]))))
    b.append(aggregate("Mirror_Table", "Code_Pairs", mirror, lambda r: "(%s, %s)" % (hexa(r[0]), hexa(r[1]))))
    b.append(aggregate("Bracket_Table", "Bracket_Entries", brackets,
                       lambda r: "(%s, %s, %s)" % (hexa(r[0]), hexa(r[1]), r[2])))
    b.append(aggregate("Compose_Table", "Triples", compose,
                       lambda r: "(%s, %s, %s)" % (hexa(r[0]), hexa(r[1]), hexa(r[2]))))
    decompose = sorted((c, a, s) for c, a, s, ok in pairs)
    b.append(aggregate("Decompose_Table", "Triples", decompose,
                       lambda r: "(%s, %s, %s)" % (hexa(r[0]), hexa(r[1]), hexa(r[2]))))
    b.append(aggregate("Form_Table", "Form_Entries", form_rows,
                       lambda r: "(%s, [%s, %s, %s, %s])" % tuple(hexa(x) for x in r)))
    b.append(aggregate("Lam_Alef_Table", "Triples", lam_rows,
                       lambda r: "(%s, %s, %s)" % tuple(hexa(x) for x in r)))
    b.append("""
   --  The run holding a code, by binary search: generic over the tables.
   generic
      type Item is private;
      type Table is array (Positive range <>) of Item;
      with function First (I : Item) return Natural;
      with function Last (I : Item) return Natural;
   function Find (T : Table; Code : Natural) return Natural;

   function Find (T : Table; Code : Natural) return Natural is
      Low  : Integer := T'First;
      High : Integer := T'Last;
   begin
      while Low <= High loop
         declare
            Mid : constant Integer := (Low + High) / 2;
         begin
            if Code < First (T (Mid)) then
               High := Mid - 1;
            elsif Code > Last (T (Mid)) then
               Low := Mid + 1;
            else
               return Mid;
            end if;
         end;
      end loop;
      return 0;
   end Find;

   function F (R : Bidi_Run) return Natural is (R.First);
   function L (R : Bidi_Run) return Natural is (R.Last);
   function Find_Bidi is new Find (Bidi_Run, Bidi_Runs, F, L);
   function F (R : Joining_Run) return Natural is (R.First);
   function L (R : Joining_Run) return Natural is (R.Last);
   function Find_Joining is new Find (Joining_Run, Joining_Runs, F, L);
   function F (R : Script_Run) return Natural is (R.First);
   function L (R : Script_Run) return Natural is (R.Last);
   function Find_Script is new Find (Script_Run, Script_Runs, F, L);
   function F (R : Number_Run) return Natural is (R.First);
   function L (R : Number_Run) return Natural is (R.Last);
   function Find_Number is new Find (Number_Run, Number_Runs, F, L);
   function F (R : Span) return Natural is (R.First);
   function L (R : Span) return Natural is (R.Last);
   function Find_Span is new Find (Span, Spans, F, L);
   function F (R : Code_Pair) return Natural is (R.Code);
   function Find_Pair is new Find (Code_Pair, Code_Pairs, F, F);
   function F (R : Bracket_Entry) return Natural is (R.Code);
   function Find_Bracket is new Find (Bracket_Entry, Bracket_Entries, F, F);
   function F (R : Triple) return Natural is (R.A);
   function Find_Triple is new Find (Triple, Triples, F, F);
   function F (R : Form_Entry) return Natural is (R.Code);
   function Find_Form is new Find (Form_Entry, Form_Entries, F, F);

   function Bidi_Class_Of (Code : Natural) return Bidi_Class is
      I : constant Natural := Find_Bidi (Bidi_Table, Code);
   begin
      return (if I = 0 then L else Bidi_Table (I).Value);
   end Bidi_Class_Of;

   function Mirror_Of (Code : Natural) return Natural is
      I : constant Natural := Find_Pair (Mirror_Table, Code);
   begin
      return (if I = 0 then Code else Mirror_Table (I).Value);
   end Mirror_Of;

   procedure Bracket_Of (Code : Natural; Kind : out Bracket_Kind; Pair : out Natural) is
      I : constant Natural := Find_Bracket (Bracket_Table, Code);
   begin
      if I = 0 then
         Kind := No_Bracket;
         Pair := Code;
      else
         Kind := Bracket_Table (I).Kind;
         Pair := Bracket_Table (I).Pair;
      end if;
   end Bracket_Of;

   function Joining_Of (Code : Natural) return Joining_Type is
      I : constant Natural := Find_Joining (Joining_Table, Code);
   begin
      return (if I = 0 then Non_Joining else Joining_Table (I).Value);
   end Joining_Of;

   function Is_Mark (Code : Natural) return Boolean is (Find_Span (Mark_Table, Code) > 0);

   function Combining_Class (Code : Natural) return Natural is
      I : constant Natural := Find_Number (Combining_Table, Code);
   begin
      return (if I = 0 then 0 else Combining_Table (I).Value);
   end Combining_Class;

   function Is_Default_Ignorable (Code : Natural) return Boolean is (Find_Span (Ignorable_Table, Code) > 0);

   function Script_Of (Code : Natural) return Script is
      I : constant Natural := Find_Script (Script_Table, Code);
   begin
      return (if I = 0 then Unknown else Script_Table (I).Value);
   end Script_Of;

   function Compose (First, Second : Natural) return Natural is
      Low  : Integer := Compose_Table'First;
      High : Integer := Compose_Table'Last;
   begin
      while Low <= High loop
         declare
            Mid : constant Integer := (Low + High) / 2;
            T   : Triple renames Compose_Table (Mid);
         begin
            if First < T.A or else (First = T.A and then Second < T.B) then
               High := Mid - 1;
            elsif First > T.A or else Second > T.B then
               Low := Mid + 1;
            else
               return T.C;
            end if;
         end;
      end loop;
      return 0;
   end Compose;

   procedure Decompose (Code : Natural; First, Second : out Natural) is
      I : constant Natural := Find_Triple (Decompose_Table, Code);
   begin
      First := (if I = 0 then 0 else Decompose_Table (I).B);
      Second := (if I = 0 then 0 else Decompose_Table (I).C);
   end Decompose;

   function Presentation_Form (Code : Natural; Form : Arabic_Form) return Natural is
      I : constant Natural := Find_Form (Form_Table, Code);
   begin
      return (if I = 0 then 0 else Form_Table (I).Forms (Form));
   end Presentation_Form;

   function Lam_Alef (Alef : Natural; Final : Boolean) return Natural is
      I : constant Natural := Find_Triple (Lam_Alef_Table, Alef);
   begin
      return (if I = 0 then 0 elsif Final then Lam_Alef_Table (I).C else Lam_Alef_Table (I).B);
   end Lam_Alef;

end Imagelib.Codecs.SVG.Unicode;
""")
    open(OUT + ".ads", "w").write("".join(spec))
    open(OUT + ".adb", "w").write("".join(b))
    print(len(bidi_runs), len(joining_runs), len(script_runs), len(ccc_runs), len(mark_runs), len(compose),
          len(form_rows), len(lam_rows))


if __name__ == "__main__":
    main()
