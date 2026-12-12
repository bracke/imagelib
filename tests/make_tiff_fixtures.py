#!/usr/bin/env python3
"""Write the TIFF test fixtures and their expected pixels.

Test-only: imagelib never runs this. Run from tests/:

    ./make_tiff_fixtures.py

Some fixtures are written by PIL (libtiff's own encoders); the rest are put
together here with struct, for what PIL cannot write: big-endian files,
planar configuration 2, tiles, associated alpha, fill order 2, the old LSB
LZW code order, YCbCr. Expected pixels come from PIL's decode
(make_expected.py), except for 16-bit grey, which PIL clips to 255 where
imagelib keeps the high byte; that one is computed here.
"""
import os
import random
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_expected  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")

SHORT, LONG, RATIONAL = 3, 4, 5


# --------------------------------------------------------------------------
# Compressors
# --------------------------------------------------------------------------

def packbits(data):
    out = bytearray()
    i = 0
    while i < len(data):
        run = 1
        while i + run < len(data) and run < 128 and data[i + run] == data[i]:
            run += 1
        if run >= 3:
            out += bytes([257 - run, data[i]])
            i += run
            continue
        j = i
        while j < len(data) and j - i < 128 and not (
                j + 2 < len(data) and data[j] == data[j + 1] == data[j + 2]):
            j += 1
        out.append(j - i - 1)
        out += data[i:j]
        i = j
    return bytes(out)


def lzw(data, old_style=False):
    """TIFF LZW: MSB first with the early width change, or the old LSB order."""
    early = 0 if old_style else 1
    out = bytearray()
    acc = 0
    held = 0

    def width(next_code):
        n = next_code - 1 + early
        return 9 if n < 512 else 10 if n < 1024 else 11 if n < 2048 else 12

    def put(code, w):
        nonlocal acc, held
        if old_style:
            acc |= code << held
            held += w
            while held >= 8:
                out.append(acc & 0xFF)
                acc >>= 8
                held -= 8
        else:
            acc = (acc << w) | code
            held += w
            while held >= 8:
                out.append((acc >> (held - 8)) & 0xFF)
                held -= 8
            acc &= (1 << held) - 1

    table = {bytes([i]): i for i in range(256)}
    next_code = 258
    put(256, 9)
    w = b""
    for b in data:
        wc = w + bytes([b])
        if wc in table:
            w = wc
            continue
        put(table[w], width(next_code))
        table[wc] = next_code
        next_code += 1
        w = bytes([b])
        if next_code >= 4093:
            put(256, width(next_code))
            table = {bytes([i]): i for i in range(256)}
            next_code = 258
    if w:
        put(table[w], width(next_code))
        next_code += 1
    put(257, width(next_code))
    if held:
        if old_style:
            out.append(acc & 0xFF)
        else:
            out.append((acc << (8 - held)) & 0xFF)
    return bytes(out)


def reverse_bits(data):
    return bytes(int("{:08b}".format(b)[::-1], 2) for b in data)


COMPRESSORS = {
    1: lambda d: d,
    5: lzw,
    8: zlib.compress,
    32946: zlib.compress,
    32773: packbits,
}


# --------------------------------------------------------------------------
# Writer
# --------------------------------------------------------------------------

def pack_row(values, bps, order):
    if bps == 8:
        return bytes(values)
    if bps == 16:
        return struct.pack(order + "%dH" % len(values), *values)
    out = bytearray()
    acc = 0
    held = 0
    for v in values:
        acc = (acc << bps) | v
        held += bps
        if held == 8:
            out.append(acc)
            acc = held = 0
    if held:
        out.append(acc << (8 - held))
    return bytes(out)


def chunks_of(px, w, h, spp, bps, order, planar, cw, ch, tiled, predictor, compress):
    """px[y][x] is a tuple of spp sample values; returns the encoded chunks."""
    planes = list(range(spp)) if planar else [None]
    across = (w + cw - 1) // cw if tiled else 1
    down = (h + ch - 1) // ch
    result = []
    for plane in planes:
        for d in range(down):
            for a in range(across):
                rows = ch if tiled else min(ch, h - d * ch)
                data = bytearray()
                for r in range(rows):
                    y = d * ch + r
                    vals = []
                    for c in range(cw if tiled else w):
                        x = a * cw + c
                        inside = x < w and y < h
                        samples = px[y][x] if inside else (0,) * spp
                        vals += [samples[plane]] if plane is not None else list(samples)
                    if predictor == 2:
                        step = 1 if plane is not None else spp
                        mod = 1 << bps
                        vals = vals[:step] + [(vals[i] - vals[i - step]) % mod for i in range(step, len(vals))]
                    data += pack_row(vals, bps, order)
                result.append(compress(bytes(data)))
    return result


def write_tiff(name, w, h, tags, chunks, order="<", tiled=False, self_next=False, reverse=False):
    """Header, chunk data, out-of-line values, then the one directory."""
    if reverse:
        chunks = [reverse_bits(c) for c in chunks]
    body = bytearray(b"II*\0" if order == "<" else b"MM\0*")
    body += b"\0\0\0\0"
    offsets = []
    for c in chunks:
        offsets.append(len(body))
        body += c
        if len(body) % 2:
            body += b"\0"
    tags = dict(tags)
    tags[324 if tiled else 273] = (LONG, offsets)
    tags[325 if tiled else 279] = (LONG, [len(c) for c in chunks])
    tags[256] = (LONG, [w])
    tags[257] = (LONG, [h])
    entries = []
    for tag in sorted(tags):
        kind, values = tags[tag]
        if kind == SHORT:
            raw = struct.pack(order + "%dH" % len(values), *values)
        elif kind == LONG:
            raw = struct.pack(order + "%dI" % len(values), *values)
        else:
            raw = b"".join(struct.pack(order + "II", n, d) for n, d in values)
        if len(raw) <= 4:
            entries.append((tag, kind, len(values), raw.ljust(4, b"\0")))
        else:
            where = len(body)
            body += raw
            if len(body) % 2:
                body += b"\0"
            entries.append((tag, kind, len(values), struct.pack(order + "I", where)))
    ifd = len(body)
    body[4:8] = struct.pack(order + "I", ifd)
    body += struct.pack(order + "H", len(entries))
    for tag, kind, count, value in entries:
        body += struct.pack(order + "HHI", tag, kind, count) + value
    body += struct.pack(order + "I", ifd if self_next else 0)
    path = os.path.join(OUT, name)
    with open(path, "wb") as f:
        f.write(body)
    return path


def make(name, px, w, h, spp, bps, photometric, *, order="<", planar=False, tile=None, rows=None,
         compression=1, predictor=1, extra=None, colormap=None, reverse=False, more=None, old_lzw=False,
         self_next=False):
    tiled = tile is not None
    cw, ch = tile if tiled else (w, rows or h)
    compress = (lambda d: lzw(d, True)) if old_lzw else COMPRESSORS[compression]
    chunks = chunks_of(px, w, h, spp, bps, order, planar, cw, ch, tiled, predictor, compress)
    tags = {
        258: (SHORT, [bps] * spp),
        259: (SHORT, [compression]),
        262: (SHORT, [photometric]),
        277: (SHORT, [spp]),
        284: (SHORT, [2 if planar else 1]),
    }
    if tiled:
        tags[322] = (LONG, [cw])
        tags[323] = (LONG, [ch])
    else:
        tags[278] = (LONG, [ch])
    if predictor != 1:
        tags[317] = (SHORT, [predictor])
    if extra is not None:
        tags[338] = (SHORT, extra)
    if colormap is not None:
        tags[320] = (SHORT, colormap)
    if reverse:
        tags[266] = (SHORT, [2])
    tags.update(more or {})
    return write_tiff(name, w, h, tags, chunks, order, tiled, self_next, reverse)


# --------------------------------------------------------------------------
# Pictures
# --------------------------------------------------------------------------

rng = random.Random(1234)


def picture(w, h, spp, maximum, noise=0):
    """Gradients in every sample, some noise, so codes and runs both occur."""
    def sample(x, y, s):
        v = (x * (s + 1) * 37 + y * (3 - s % 3) * 23) % 256 * (maximum + 1) // 256
        if noise:
            v = (v + rng.randrange(noise)) % (maximum + 1)
        return v
    return [[tuple(sample(x, y, s) for s in range(spp)) for x in range(w)] for y in range(h)]


def alpha_picture(w, h, premultiplied):
    rows = []
    for y in range(h):
        row = []
        for x in range(w):
            a = (x * 17 + y * 5) % 256
            if x % 7 == 0:
                a = 0
            if y % 5 == 0:
                a = 255
            r, g, b = (x * 9) % 256, (y * 11) % 256, ((x + y) * 7) % 256
            if premultiplied:
                r, g, b = r * a // 255, g * a // 255, b * a // 255
            row.append((r, g, b, a))
        rows.append(row)
    return rows


def expected(path):
    make_expected.raster(path)


def main():
    from PIL import Image
    os.makedirs(OUT, exist_ok=True)

    # Written by PIL through libtiff.
    def pil_image(mode, w, h):
        im = Image.new(mode, (w, h))
        bands = len(im.getbands())
        maximum = 1 if mode == "1" else 255
        px = picture(w, h, bands, maximum, noise=3)
        im.putdata([p if bands > 1 else p[0] for row in px for p in row])
        return im

    rgb = pil_image("RGB", 40, 30)
    for name, kw in [("rgb_lzw.tif", dict(compression="tiff_lzw")),
                     ("rgb_lzw_predictor.tif", dict(compression="tiff_lzw", tiffinfo={317: 2, 278: 7})),
                     ("rgb_adobe_deflate.tif", dict(compression="tiff_adobe_deflate", tiffinfo={278: 8}))]:
        path = os.path.join(OUT, name)
        rgb.save(path, **kw)
        expected(path)
    for mode, name, kw in [("RGBA", "rgba_deflate.tif", dict(compression="tiff_deflate")),
                           ("L", "grey_packbits.tif", dict(compression="packbits", tiffinfo={278: 5})),
                           ("1", "bilevel.tif", dict()),
                           ("CMYK", "cmyk.tif", dict()),
                           ("LA", "grey_alpha_lzw.tif", dict(compression="tiff_lzw"))]:
        path = os.path.join(OUT, name)
        pil_image(mode, 23, 17).save(path, **kw)
        expected(path)
    palette = pil_image("L", 21, 13).convert("P")
    palette.putpalette([(i * 7) % 256 for i in range(768)])
    path = os.path.join(OUT, "palette8_lzw.tif")
    palette.save(path, compression="tiff_lzw")
    expected(path)

    # Put together here, decoded by PIL for the expected pixels.
    expected(make("mm_rgb16_planar_deflate_predictor.tif", picture(19, 11, 3, 65535, noise=50), 19, 11, 3, 16, 2,
                  order=">", planar=True, rows=4, compression=8, predictor=2))
    expected(make("rgb16_lzw.tif", picture(13, 9, 3, 65535, noise=50), 13, 9, 3, 16, 2, rows=4, compression=5))
    expected(make("mm_rgb_tiles_packbits.tif", picture(37, 21, 3, 255, noise=2), 37, 21, 3, 8, 2,
                  order=">", tile=(16, 16), compression=32773))
    expected(make("rgba_tiles_planar_lzw.tif", alpha_picture(20, 18, False), 20, 18, 4, 8, 2,
                  planar=True, tile=(16, 16), compression=5, extra=[2]))
    expected(make("rgba_associated.tif", alpha_picture(15, 9, True), 15, 9, 4, 8, 2, extra=[1], rows=3))
    expected(make("rgba_no_extra_tag.tif", alpha_picture(11, 7, False), 11, 7, 4, 8, 2))
    expected(make("rgbx_unspecified.tif", alpha_picture(11, 7, False), 11, 7, 4, 8, 2, extra=[0],
                  compression=32946))
    expected(make("grey_predictor_lzw.tif", picture(33, 14, 1, 255, noise=4), 33, 14, 1, 8, 1,
                  rows=5, compression=5, predictor=2))
    expected(make("grey_old_lzw.tif", picture(64, 40, 1, 255, noise=40), 64, 40, 1, 8, 1, compression=5,
                  old_lzw=True))
    expected(make("grey_new_lzw_long.tif", picture(64, 40, 1, 255, noise=40), 64, 40, 1, 8, 1, compression=5))
    expected(make("grey4_whiteiszero_mm.tif", picture(13, 7, 1, 15), 13, 7, 1, 4, 0, order=">", rows=3))
    expected(make("grey2.tif", picture(11, 5, 1, 3), 11, 5, 1, 2, 1, compression=32773))
    expected(make("bilevel_fillorder2.tif", picture(21, 6, 1, 1, noise=2), 21, 6, 1, 1, 1, reverse=True))
    expected(make("bilevel_fillorder2_lzw.tif", picture(21, 6, 1, 1, noise=2), 21, 6, 1, 1, 0, reverse=True,
                  compression=5))
    cmap4 = [(i * 4111) % 65536 for i in range(16)] + [(i * 997) % 65536 for i in range(16)] + \
        [(65535 - i * 4000) for i in range(16)]
    expected(make("mm_palette4_lzw.tif", picture(15, 8, 1, 15, noise=3), 15, 8, 1, 4, 3, order=">",
                  compression=5, colormap=cmap4))
    cmap1 = [0x1234, 0xFF00, 0x8000, 0x00FF, 0xABCD, 0x4321]
    expected(make("palette1.tif", picture(17, 4, 1, 1, noise=2), 17, 4, 1, 1, 3, colormap=cmap1))
    expected(make("cmyk_tiles_deflate.tif", picture(18, 17, 4, 255, noise=5), 18, 17, 4, 8, 5,
                  tile=(16, 16), compression=8))
    expected(make("self_ifd.tif", picture(9, 6, 3, 255), 9, 6, 3, 8, 2, self_next=True))

    # YCbCr 2x2, Y Y Y Y Cb Cr blocks, deflated (PIL hands it to libtiff).
    w, h = 10, 6
    ycc = bytearray()
    for by in range(0, h, 2):
        for bx in range(0, w, 2):
            for dy in range(2):
                for dx in range(2):
                    ycc.append(40 + ((bx + dx) * 17 + (by + dy) * 23) % 180)
            ycc += bytes([128 + (bx * 13) % 60 - 30, 128 + (by * 17 + bx * 5) % 60 - 30])
    expected(write_tiff("ycbcr22_deflate.tif", w, h, {
        258: (SHORT, [8, 8, 8]), 259: (SHORT, [8]), 262: (SHORT, [6]), 277: (SHORT, [3]),
        278: (LONG, [h]), 284: (SHORT, [1]), 530: (SHORT, [2, 2])}, [zlib.compress(bytes(ycc))]))

    # 16-bit grey: imagelib keeps the high byte, where PIL clips to 255.
    px = picture(12, 5, 1, 65535, noise=1000)
    path = make("grey16_mm.tif", px, 12, 5, 1, 16, 1, order=">")
    make_expected.write(path + ".rgba", 12, 5,
                        b"".join(bytes([p[0] >> 8] * 3 + [255]) for row in px for p in row))

    # Refused: strips past the end, compressions not decoded.
    path = make("strip_past_end.tif", picture(8, 4, 1, 255), 8, 4, 1, 8, 1)
    data = bytearray(open(path, "rb").read())
    # The one strip's offset is the LONG at the start of the 273 entry's value.
    ifd = struct.unpack("<I", data[4:8])[0]
    for e in range(struct.unpack("<H", data[ifd:ifd + 2])[0]):
        at = ifd + 2 + 12 * e
        if struct.unpack("<H", data[at:at + 2])[0] == 273:
            data[at + 8:at + 12] = struct.pack("<I", len(data) + 100)
    open(path, "wb").write(data)
    # A few bytes declaring 8000 x 8000 (within the limits): refused before
    # the 64 Mpx are allocated, since its strip cannot expand to them.
    write_tiff("huge_claim.tif", 8000, 8000, {
        258: (SHORT, [8]), 259: (SHORT, [5]), 262: (SHORT, [1]), 277: (SHORT, [1]),
        278: (LONG, [8000])}, [lzw(bytes(100))])
    make("ccitt.tif", picture(8, 4, 1, 1), 8, 4, 1, 1, 0, compression=1, more={259: (SHORT, [4])})


if __name__ == "__main__":
    main()
