#!/usr/bin/env python3
"""Write the test fonts of fixtures/fontdata/fonts (needs fontTools).

Test-only. The SVG tests point XDG_DATA_HOME at fixtures/fontdata, so both
imagelib and librsvg (through fontconfig's <dir prefix="xdg">fonts</dir>)
find these fonts; make_expected.py must run with the same XDG_DATA_HOME:

    XDG_DATA_HOME=$PWD/fixtures/fontdata python3 make_expected.py fixtures/svg/x.svg 48 48

The fonts:
  ImagelibCFF2Test.otf   a variable CFF2 font (wght 300..700) drawn here, so
                         its charstrings carry blend and vsindex; drawn at the
                         default (light) instance.
  ImagelibCIDTest.otf    a CID-keyed subset of Harano Aji Gothic Regular (SIL
                         OFL 1.1), renamed: FDArray, FDSelect, local and global
                         subroutines.
  ImagelibSeacTest.otf   a CFF font drawn here whose accented letters are seac
                         composites (endchar with four arguments).
  ImagelibHostile.otf    hostile charstrings on private-use characters:
                         endless recursion, stack overflow, exponential
                         subroutine fan-out, nonsense operators.
  ImagelibTruncated*.otf the CID font cut inside its CFF table.

    python3 make_fonts.py [path to HaranoAjiGothic-Regular.otf]
"""
import os
import sys

from fontTools.cffLib import PrivateDict, SubrsIndex
from fontTools.designspaceLib import AxisDescriptor, DesignSpaceDocument, SourceDescriptor
from fontTools.fontBuilder import FontBuilder
from fontTools.misc.psCharStrings import T2CharString
from fontTools.pens.t2CharStringPen import T2CharStringPen
from fontTools.ttLib import TTFont
from fontTools import subset, varLib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "fixtures", "fontdata", "fonts")
HARANO = "/usr/local/texlive/2024/texmf-dist/fonts/opentype/public/haranoaji/HaranoAjiGothic-Regular.otf"


def rename(font, family, ps):
    names = font["name"]
    for rec in list(names.names):
        if rec.nameID in (1, 3, 4, 16, 17, 6):
            names.removeNames(nameID=rec.nameID)
    names.setName(family, 1, 3, 1, 0x409)
    names.setName("Regular", 2, 3, 1, 0x409)
    names.setName(family + " Regular", 4, 3, 1, 0x409)
    names.setName(family + "-Regular", 3, 3, 1, 0x409)
    names.setName(ps, 6, 3, 1, 0x409)
    # The original's names are Reserved Font Names: none is kept but in
    # the copyright and licence notices.
    names.removeNames(nameID=5)
    names.setName("Version 1.0; a test subset", 5, 3, 1, 0x409)
    if "CFF " in font:
        cff = font["CFF "].cff
        cff.fontNames = [ps]
        top = cff.topDictIndex[0]
        top.FullName = family
        top.FamilyName = family
        for i, fd in enumerate(getattr(top, "FDArray", [])):
            fd.FontName = "%s-%d" % (ps, i)


def draw(width, shapes):
    """A charstring from shapes: ('rect', x0, y0, x1, y1) or ('oval', x0, y0, x1, y1)."""
    pen = T2CharStringPen(width, None)
    for kind, x0, y0, x1, y1 in shapes:
        if kind == "rect":
            pen.moveTo((x0, y0))
            pen.lineTo((x1, y0))
            pen.lineTo((x1, y1))
            pen.lineTo((x0, y1))
            pen.closePath()
        else:
            cx, cy, k = (x0 + x1) / 2, (y0 + y1) / 2, 0.5523
            rx, ry = (x1 - x0) / 2, (y1 - y0) / 2
            pen.moveTo((cx, y0))
            pen.curveTo((cx + k * rx, y0), (x1, cy - k * ry), (x1, cy))
            pen.curveTo((x1, cy + k * ry), (cx + k * rx, y1), (cx, y1))
            pen.curveTo((cx - k * rx, y1), (x0, cy + k * ry), (x0, cy))
            pen.curveTo((x0, cy - k * ry), (cx - k * rx, y0), (cx, y0))
            pen.closePath()
    return pen.getCharString()


def base_font(family, ps, order, cmap, charstrings, private=None):
    fb = FontBuilder(1000, isTTF=False)
    fb.setupGlyphOrder(order)
    fb.setupCharacterMap(cmap)
    fb.setupCFF(ps, {"FullName": family}, charstrings, private or {})
    fb.setupHorizontalMetrics({name: (300 if name == "space" else 600, 0) for name in order})
    fb.setupHorizontalHeader(ascent=800, descent=-200)
    fb.setupNameTable({"familyName": family, "styleName": "Regular", "psName": ps})
    fb.setupOS2(sTypoAscender=800, usWinAscent=800, usWinDescent=200)
    fb.setupPost()
    return fb


def cff2_font():
    order = [".notdef", "space", "H", "O", "A"]
    cmap = {0x20: "space", 0x48: "H", 0x4F: "O", 0x41: "A"}
    masters = []
    for weight, stem in ((300, 60), (700, 180)):
        shapes = {
            ".notdef": [("rect", 50, 0, 550, 700)],
            "space": [],
            "H": [("rect", 60, 0, 60 + stem, 700), ("rect", 540 - stem, 0, 540, 700),
                  ("rect", 60, 330, 540, 330 + stem // 2)],
            "O": [("oval", 40, -10, 560, 710), ("oval", 40 + stem, -10 + stem, 560 - stem, 710 - stem)],
            "A": [("rect", 50, 0, 50 + stem, 700), ("rect", 550 - stem, 0, 550, 700),
                  ("rect", 50, 640, 550, 700), ("rect", 50, 300, 550, 300 + stem // 2)],
        }
        charstrings = {name: draw(600, s) for name, s in shapes.items()}
        fb = base_font("Imagelib CFF2 Test", "ImagelibCFF2Test", order, cmap, charstrings)
        fb.setupOS2(usWeightClass=weight, sTypoAscender=800, usWinAscent=800, usWinDescent=200)
        path = os.path.join(OUT, "master%d.otf" % weight)
        fb.save(path)
        masters.append((weight, path))
    doc = DesignSpaceDocument()
    axis = AxisDescriptor()
    axis.tag, axis.name, axis.minimum, axis.default, axis.maximum = "wght", "Weight", 300, 300, 700
    doc.addAxis(axis)
    for weight, path in masters:
        src = SourceDescriptor()
        src.path = path
        src.location = {"Weight": weight}
        doc.addSource(src)
    font, _, _ = varLib.build(doc)
    font.save(os.path.join(OUT, "ImagelibCFF2Test.otf"))
    for _, path in masters:
        os.remove(path)


def cid_font(source):
    opts = subset.Options()
    opts.desubroutinize = False
    opts.layout_features = []
    font = TTFont(source)
    sub = subset.Subsetter(opts)
    sub.populate(text="漢字のテストかな")
    sub.subset(font)
    rename(font, "Imagelib CID Test", "ImagelibCIDTest-Regular")
    top = font["CFF "].cff.topDictIndex[0]
    assert hasattr(top, "ROS") and hasattr(top, "FDSelect"), "the subset must stay CID-keyed"
    top.FDSelect.format = 3
    path = os.path.join(OUT, "ImagelibCIDTest.otf")
    font.save(path)
    return path


def seac_font():
    order = [".notdef", "space", "A", "E", "acute", "grave", "Aacute", "Egrave"]
    cmap = {0x20: "space", 0x41: "A", 0x45: "E", 0xB4: "acute", 0x60: "grave", 0xC1: "Aacute", 0xC8: "Egrave"}
    shapes = {
        ".notdef": [("rect", 50, 0, 550, 700)],
        "space": [],
        "A": [("rect", 50, 0, 140, 700), ("rect", 460, 0, 550, 700), ("rect", 50, 610, 550, 700),
              ("rect", 50, 300, 550, 380)],
        "E": [("rect", 60, 0, 150, 700), ("rect", 60, 0, 540, 90), ("rect", 60, 610, 540, 700),
              ("rect", 60, 310, 480, 390)],
        "acute": [("oval", 230, 760, 370, 900)],
        "grave": [("rect", 230, 760, 370, 900)],
    }
    charstrings = {name: draw(600, s) for name, s in shapes.items()}
    # seac: [width] adx ady bchar achar endchar, by StandardEncoding codes.
    charstrings["Aacute"] = T2CharString(program=[600, 40, 0, 65, 194, "endchar"])
    charstrings["Egrave"] = T2CharString(program=[600, -60, 20, 69, 193, "endchar"])
    fb = base_font("Imagelib Seac Test", "ImagelibSeacTest", order, cmap, charstrings)
    fb.save(os.path.join(OUT, "ImagelibSeacTest.otf"))


def hostile_font():
    hostile = {
        # endless recursion: subroutine 0 calls itself
        "uniE000": [0, 0, "rmoveto", -107, "callsubr", "endchar"],
        # stack overflow
        "uniE001": [1] * 200 + ["rlineto", "endchar"],
        # exponential fan-out: subroutine k calls k-1 twice
        "uniE002": [0, 0, "rmoveto", -107 + 30, "callsubr", "endchar"],
        # a hint mask over far too many stems, then bytes past the end
        "uniE003": bytes([139] * 40 + [18, 19]),
        # nonsense: out-of-range subroutines, division by zero, roll and index far out
        "uniE004": [10, 20, "rmoveto", 5000, "callsubr", -5000, "callgsubr", 1, 0, "div", 3, 1000000, "roll",
                    -9, "index", 7, "get", 100, 200, "rrcurveto", "blend", "vsindex", "endchar"],
        # seac whose components are seac themselves
        "uniE005": [600, 0, 0, 65, 66, "endchar"],
    }
    order = [".notdef", "space", "A", "B"] + sorted(hostile)
    cmap = {0x20: "space", 0xE0F0: "A", 0xE0F1: "B"}
    for name in hostile:
        cmap[int(name[3:], 16)] = name
    private = PrivateDict()
    subrs = SubrsIndex()
    subrs.append(T2CharString(program=[1, 1, "rlineto", -107, "callsubr", "return"], private=private))
    for k in range(1, 31):
        subrs.append(T2CharString(program=[10, 0, "rlineto", -107 + k - 1, "callsubr", -107 + k - 1, "callsubr",
                                           "return"], private=private))
    private.Subrs = subrs
    charstrings = {".notdef": draw(600, [("rect", 50, 0, 550, 700)]), "space": draw(300, [])}
    charstrings["A"] = T2CharString(program=[600, 0, 0, 66, 65, "endchar"])
    charstrings["B"] = T2CharString(program=[600, 0, 0, 65, 66, "endchar"])
    for name, program in hostile.items():
        if isinstance(program, bytes):
            charstrings[name] = T2CharString(bytecode=program)
        else:
            charstrings[name] = T2CharString(program=program)
    fb = base_font("Imagelib Hostile", "ImagelibHostile", order, cmap, charstrings)
    top = fb.font["CFF "].cff.topDictIndex[0]
    top.Private.Subrs = subrs
    for cs in top.CharStrings.values():
        cs.private = top.Private
    subrs_owner = top.Private
    for cs in subrs:
        cs.private = subrs_owner
    fb.font.recalcBBoxes = False
    fb.save(os.path.join(OUT, "ImagelibHostile.otf"))


def sfnt_cff_last(font):
    """The font's bytes with its CFF table's data last in the file."""
    import struct
    tags = sorted(font.keys())
    tags = [t for t in tags if t != "GlyphOrder"]
    blobs = {t: font.getTableData(t) for t in tags}
    count = len(tags)
    out = bytearray(struct.pack(">4sHHHH", b"OTTO", count, 0, 0, 0))
    offset = 12 + 16 * count
    order = [t for t in tags if t != "CFF "] + ["CFF "]
    places = {}
    for t in order:
        places[t] = offset
        offset += (len(blobs[t]) + 3) & ~3
    for t in tags:
        out += struct.pack(">4sIII", t.encode("latin-1"), 0, places[t], len(blobs[t]))
    for t in order:
        out += blobs[t] + b"\0" * (((len(blobs[t]) + 3) & ~3) - len(blobs[t]))
    return bytes(out), places["CFF "], len(blobs["CFF "])


def truncated(cid_path):
    for percent in (10, 50, 90):
        font = TTFont(cid_path)
        rename(font, "Imagelib Truncated %d" % percent, "ImagelibTruncated%d" % percent)
        whole, offset, length = sfnt_cff_last(font)
        open(os.path.join(OUT, "ImagelibTruncated%d.otf" % percent), "wb").write(whole[:offset + length * percent // 100])


if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    cff2_font()
    cid = cid_font(sys.argv[1] if len(sys.argv) > 1 else HARANO)
    seac_font()
    hostile_font()
    truncated(cid)
