# imagelib

Native Ada 2022 image decoding, with no C library: PNG, JPEG (through
[jpeglib](../jpeglib)), GIF (through [giflib](../giflib)), BMP, ICO, PNM, XPM,
TIFF (classic and BigTIFF; uncompressed, PackBits, LZW, Deflate, JPEG and
CCITT fax) and WebP, and SVG at icon grade, to straight-alpha RGBA scaled to
the size asked for. It replaces gdk-pixbuf in launcher and files.

A photo is turned upright as its orientation says -- a JPEG's EXIF block, a
TIFF's Orientation tag -- before it is scaled, as browsers and most viewers
show it (gdk-pixbuf's plain loader did not). `Orient => False` gives the
pixels as stored; `Extent` reports the size `Decode` will give, so with the
same `Orient`.

SVG covers what icon themes draw with, filters, patterns, markers and text
included (see `src/imagelib-codecs-svg.ads`). `Decode` with a `Links` vector
also gives a drawing's links: each `a` element's href and the box around what
it draws (an `a` inside text, around its glyphs), in the pixels decoded, so a
viewer can follow a click, with a name a screen reader can give it (its
`aria-label`, or the text it holds). Text is drawn from the fonts'
own outlines -- TrueType `glyf`, and CFF or CFF2 charstrings in `.otf` fonts,
CID-keyed ones included -- read through [textrender](../textrender) (no
FreeType). Fonts are chosen as fontconfig chooses them for librsvg, without
linking fontconfig: its configuration is read in Ada (`FONTCONFIG_FILE`,
`FONTCONFIG_PATH` or `/etc/fonts/fonts.conf`, with the files it includes),
its font directories are scanned once per process, and its aliases and
family and language rules order the installed faces as `fc-match -s` does
for the text's language (the user's, or the script's for text the user's
language is not written in); a character the chosen face lacks comes from
the next face in that order that has it. Where there is no fontconfig
configuration (Windows, macOS) a built-in one stands in: the usual font
directories, generic families listing the fonts usually installed, and the
common metric aliases. `tests/bin/font_order FAMILIES LANGUAGE` prints the
order, to compare with fontconfig's. Text is shaped as Pango and HarfBuzz
shape it for librsvg: the Unicode bidi algorithm, Arabic joining, GSUB
substitutions and GPOS kerning and mark attachment (not the Indic and
Southeast Asian shapers' reordering). Without an installed font, text is
left out. `src/imagelib-codecs-svg-unicode.ad?` is generated from the
Unicode Character Database by `tools/make_unicode.py`.

```ada
Imagelib.Decode_File ("icon.svg", Image, Status, Max_Side => 48);
```

Every decode is bounded (`Imagelib.Limits`): an image declaring more pixels
than allowed is refused from its header, before anything is allocated, and
nothing raises on bad input -- the `Outcome` says what happened. Running out
of memory part way is `Out_Of_Memory`, not `Malformed`: it says nothing
against the file, which may decode with more memory free or at a smaller
`Max_Side`.

`Imagelib.Encoding` writes, too: `To_PNG` (8-bit RGBA), and the icon
containers an application ships, `To_ICO` (Windows) and `To_ICNS` (macOS),
both holding PNGs -- so one SVG, drawn at each size, gives every icon a
program needs; `Windows_Icon` and `Mac_Icon` do exactly that, at every size
each system asks for.

- `alr build` builds the library; `alr test` builds and runs the suite in
  `tests/`.
- Test fixtures' expected pixels come from independent decoders (PIL, and
  gdk-pixbuf with librsvg for SVG) through `tests/make_expected.py`; those are
  test-time tools only. The SVG text tests also draw in fonts of their own
  (`tests/fixtures/fontdata/fonts`, written by `tests/make_fonts.py`), which
  the suite and `make_expected.py` find through `XDG_DATA_HOME`:
  `XDG_DATA_HOME=$PWD/fixtures/fontdata python3 make_expected.py ...`.
