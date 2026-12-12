#!/usr/bin/env python3
"""Write the expected pixels of a test fixture, from an independent decoder.

Test-only: imagelib never runs this. Raster formats go through PIL; SVG goes
through gdk-pixbuf with librsvg (the decoder imagelib replaces), at the size
given. The output is a .rgba file: width and height as 32-bit little-endian,
then RGBA bytes, straight alpha, row-major.

    make_expected.py fixtures/x.png                -> fixtures/x.png.rgba
    make_expected.py fixtures/x.svg 48 48          -> fixtures/x.svg.48.rgba
    make_expected.py --pil-size 32 fixtures/x.tif  -> PIL decode, resized (LANCZOS) -- avoid for exact tests
"""
import struct
import sys


def write(path, width, height, rgba):
    with open(path, "wb") as f:
        f.write(struct.pack("<II", width, height))
        f.write(rgba)


def raster(src):
    from PIL import Image
    im = Image.open(src)
    im.seek(0)
    im = im.convert("RGBA")
    write(src + ".rgba", im.width, im.height, im.tobytes())


def svg(src, width, height):
    import gi
    gi.require_version("GdkPixbuf", "2.0")
    from gi.repository import GdkPixbuf
    pb = GdkPixbuf.Pixbuf.new_from_file_at_scale(src, width, height, False)
    if not pb.get_has_alpha():
        pb = pb.add_alpha(False, 0, 0, 0)
    stride, w, h = pb.get_rowstride(), pb.get_width(), pb.get_height()
    data = pb.get_pixels()
    rows = b"".join(data[y * stride: y * stride + 4 * w] for y in range(h))
    write("%s.%d.rgba" % (src, width), w, h, rows)


if __name__ == "__main__":
    args = sys.argv[1:]
    if args[0].endswith((".svg", ".svgz")):
        svg(args[0], int(args[1]), int(args[2]))
    else:
        raster(args[0])
