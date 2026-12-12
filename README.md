# imagelib

Native Ada 2022 image decoding, with no C library: PNG, JPEG (through
[jpeglib](../jpeglib)), GIF (through [giflib](../giflib)), BMP, ICO, PNM, XPM,
TIFF (classic and BigTIFF; uncompressed, PackBits, LZW, Deflate and JPEG) and
WebP, and SVG at icon grade, to straight-alpha RGBA scaled to the size asked
for. It replaces gdk-pixbuf in launcher and files.

A photo is turned upright as its orientation says -- a JPEG's EXIF block, a
TIFF's Orientation tag -- before it is scaled, as browsers and most viewers
show it (gdk-pixbuf's plain loader did not). `Orient => False` gives the
pixels as stored; `Extent` reports the size `Decode` will give, so with the
same `Orient`.

SVG covers what icon themes draw with, filters, patterns, markers and text
included (see `src/imagelib-codecs-svg.ads`). Text is drawn from the fonts'
own outlines -- TrueType `glyf`, and CFF or CFF2 charstrings in `.otf` fonts,
CID-keyed ones included -- read by imagelib itself, in fonts found by scanning
the usual font directories once per process (no fontconfig, no FreeType);
without an installed font, text is left out.

```ada
Imagelib.Decode_File ("icon.svg", Image, Status, Max_Side => 48);
```

Every decode is bounded (`Imagelib.Limits`): an image declaring more pixels
than allowed is refused from its header, before anything is allocated, and
nothing raises on bad input -- the `Outcome` says what happened.

- `alr build` builds the library; `alr test` builds and runs the suite in
  `tests/`.
- Test fixtures' expected pixels come from independent decoders (PIL, and
  gdk-pixbuf with librsvg for SVG) through `tests/make_expected.py`; those are
  test-time tools only. The SVG text tests also draw in fonts of their own
  (`tests/fixtures/fontdata/fonts`, written by `tests/make_fonts.py`), which
  the suite and `make_expected.py` find through `XDG_DATA_HOME`:
  `XDG_DATA_HOME=$PWD/fixtures/fontdata python3 make_expected.py ...`.
