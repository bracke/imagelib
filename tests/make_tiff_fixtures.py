#!/usr/bin/env python3
"""Write the TIFF test fixtures and their expected pixels.

Test-only: imagelib never runs this. Run from tests/:

    ./make_tiff_fixtures.py

Some fixtures are written by PIL (libtiff's own encoders); the rest are put
together here with struct, for what PIL cannot write: big-endian files,
planar configuration 2, tiles, associated alpha, fill order 2, the old LSB
LZW code order, YCbCr, BigTIFF, and JPEG strips and tiles (streams PIL's
JPEG encoder writes, split here into JPEGTables and abbreviated streams as
libtiff writes them). Expected pixels come from PIL's decode
(make_expected.py), libtiff's for TIFF, except for 16-bit grey, which PIL
clips to 255 where imagelib keeps the high byte; that one is computed here.

The fax fixtures (fax_*.tif) come from libtiff's encoders through PIL and
ImageMagick (`magick`); `./make_tiff_fixtures.py fax` remakes only them.

The orientation fixtures (orient<n>.jpg and orient<n>.tif, n = 1 .. 8) are
made here too; their expected pixels are PIL's ImageOps.exif_transpose.
"""
import os
import random
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import make_expected  # noqa: E402

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures")

SHORT, LONG, RATIONAL, UNDEFINED, LONG8 = 3, 4, 5, 7, 16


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


def write_tiff(name, w, h, tags, chunks, order="<", tiled=False, self_next=False, reverse=False, big=False,
               offset_kind=None):
    """Header, chunk data, out-of-line values, then the one directory: a
    classic TIFF, or a BigTIFF (8-byte offsets and counts) when big. The
    chunks' offsets and counts are LONGs, or offset_kind (LONG8)."""
    if reverse:
        chunks = [reverse_bits(c) for c in chunks]
    word = 8 if big else 4
    offset_code = "Q" if big else "I"
    if big:
        body = bytearray(b"II+\0" if order == "<" else b"MM\0+")
        body += struct.pack(order + "HH", 8, 0) + bytes(8)
    else:
        body = bytearray(b"II*\0" if order == "<" else b"MM\0*")
        body += b"\0\0\0\0"
    offsets = []
    for c in chunks:
        offsets.append(len(body))
        body += c
        if len(body) % 2:
            body += b"\0"
    tags = dict(tags)
    tags[324 if tiled else 273] = (offset_kind or LONG, offsets)
    tags[325 if tiled else 279] = (offset_kind or LONG, [len(c) for c in chunks])
    tags[256] = (LONG, [w])
    tags[257] = (LONG, [h])
    entries = []
    for tag in sorted(tags):
        kind, values = tags[tag]
        if kind == SHORT:
            raw = struct.pack(order + "%dH" % len(values), *values)
        elif kind == LONG:
            raw = struct.pack(order + "%dI" % len(values), *values)
        elif kind == LONG8:
            raw = struct.pack(order + "%dQ" % len(values), *values)
        elif kind == UNDEFINED:
            raw = bytes(values)
        else:
            raw = b"".join(struct.pack(order + "II", n, d) for n, d in values)
        if len(raw) <= word:
            entries.append((tag, kind, len(values), raw.ljust(word, b"\0")))
        else:
            where = len(body)
            body += raw
            if len(body) % 2:
                body += b"\0"
            entries.append((tag, kind, len(values), struct.pack(order + offset_code, where)))
    ifd = len(body)
    if big:
        body[8:16] = struct.pack(order + "Q", ifd)
        body += struct.pack(order + "Q", len(entries))
        for tag, kind, count, value in entries:
            body += struct.pack(order + "HHQ", tag, kind, count) + value
        body += struct.pack(order + "Q", ifd if self_next else 0)
    else:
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
         self_next=False, big=False, offset_kind=None):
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
    return write_tiff(name, w, h, tags, chunks, order, tiled, self_next, reverse, big, offset_kind)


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


# --------------------------------------------------------------------------
# CCITT fax: modified Huffman (2), T.4 (3) and T.6 (4)
# --------------------------------------------------------------------------

def fax_picture(w, h):
    """A bilevel page: text-like strokes, a frame, long runs (and, on a wide
    page, runs past 2560, for the extended make-up codes), some noise."""
    from PIL import Image, ImageDraw
    im = Image.new("1", (w, h), 1)
    d = ImageDraw.Draw(im)
    d.rectangle([1, 1, w - 2, h - 2], outline=0)
    for i in range(0, w, 11):
        d.line([i, 3, i + h // 2, h - 4], fill=0, width=1 + i % 3)
    d.ellipse([w // 4, h // 5, w // 2, h // 2], outline=0, fill=0)
    d.text((5, h // 2), "Fax 0123 Ag", fill=0)
    px = im.load()
    noise = random.Random(w)
    for _ in range(w * h // 40):
        x, y = noise.randrange(w), noise.randrange(h)
        px[x, y] = 1 - px[x, y]
    return im


def fax_fixtures():
    """Fax-compressed bilevel TIFFs from libtiff's encoders, through PIL and
    ImageMagick, with odd widths: each compression and T.4 option, strips,
    tiles, fill order 2, WhiteIsZero and BlackIsZero. Expected pixels are
    PIL's decode. Then hostile ones: a run past the row's end, a missing
    EOL, a cut strip."""
    import subprocess
    page = fax_picture(203, 67)
    wide = fax_picture(2701, 9)
    pil = [("fax_g4.tif", page, dict(compression="group4")),
           ("fax_g4_strips.tif", page, dict(compression="group4", tiffinfo={278: 9})),
           ("fax_g4_wide.tif", wide, dict(compression="group4")),
           ("fax_g3_1d.tif", page, dict(compression="group3")),
           ("fax_g3_2d.tif", page, dict(compression="group3", tiffinfo={292: 1, 278: 10})),
           ("fax_g3_2d_aligned.tif", page, dict(compression="group3", tiffinfo={292: 5})),
           ("fax_g3_wide.tif", wide, dict(compression="group3", tiffinfo={292: 1})),
           ("fax_mh.tif", page, dict(compression="tiff_ccitt", tiffinfo={278: 20}))]
    for name, im, kw in pil:
        path = os.path.join(OUT, name)
        im.save(path, **kw)
        expected(path)
    png = os.path.join(OUT, "fax_source.png")
    page.save(png)
    magick = [("fax_magick_g3.tif", ["-compress", "Fax"]),
              ("fax_magick_g4_tiles.tif", ["-compress", "Group4", "-define", "tiff:tile-geometry=64x32"]),
              ("fax_magick_g4_fillorder2.tif", ["-compress", "Group4", "-define", "tiff:fill-order=lsb"]),
              ("fax_magick_g3_whiteiszero.tif", ["-compress", "Fax", "-define", "quantum:polarity=min-is-white",
                                                 "-define", "tiff:rows-per-strip=16"])]
    for name, args in magick:
        path = os.path.join(OUT, name)
        subprocess.run(["magick", png, "-type", "bilevel"] + args + [path], check=True)
        expected(path)
    os.remove(png)

    # Hostile: hand-made T.6 and T.4 strips (bits written MSB first).
    def bits(text):
        text = text.replace(" ", "")
        text += "0" * (-len(text) % 8)
        return bytes(int(text[i:i + 8], 2) for i in range(0, len(text), 8))
    tags = {258: (SHORT, [1]), 262: (SHORT, [0]), 277: (SHORT, [1])}
    # Width 8: a horizontal code (001) with a white run of 20 (0001000), past the row.
    write_tiff("fax_run_past_row.tif", 8, 2, {**tags, 259: (SHORT, [4]), 278: (LONG, [2])},
               [bits("001 0001000 0011 1 1 1 1")])
    # T.4 1D: the first row begins with EOL, the second has none.
    write_tiff("fax_missing_eol.tif", 8, 2, {**tags, 259: (SHORT, [3]), 278: (LONG, [2])},
               [bits("000000000001 10011 10011")])
    # T.6 cut after its first row of 64 rows.
    write_tiff("fax_cut.tif", 8, 64, {**tags, 259: (SHORT, [4]), 278: (LONG, [64])}, [bits("1")])


# --------------------------------------------------------------------------
# JPEG in TIFF
# --------------------------------------------------------------------------

def jpeg_of(im, subsampling, stored_rgb=False):
    """A baseline JPEG of im by PIL's encoder (standard Huffman tables, so
    every chunk shares them). stored_rgb: the RGB samples are written as
    they are, not converted to YCbCr, as a TIFF with photometric RGB holds
    them (PIL takes a YCbCr image's samples as already converted)."""
    import io
    from PIL import Image
    if stored_rgb:
        im = Image.frombytes("YCbCr", im.size, im.tobytes())
    out = io.BytesIO()
    im.save(out, "JPEG", quality=90, subsampling=subsampling)
    return out.getvalue()


def split_jpeg(data):
    """A whole JPEG stream as libtiff writes one into a TIFF: its tables
    (SOI, DQT, DHT, EOI) and the abbreviated stream (SOI, SOF, SOS ...
    EOI); APPn and COM segments are dropped."""
    assert data[:2] == b"\xff\xd8"
    tables, frame = bytearray(b"\xff\xd8"), bytearray(b"\xff\xd8")
    i = 2
    while True:
        marker = data[i + 1]
        length = struct.unpack(">H", data[i + 2:i + 4])[0]
        segment = data[i:i + 2 + length]
        if marker == 0xDA:
            frame += data[i:]
            break
        if marker in (0xDB, 0xC4):
            tables += segment
        elif marker in (0xC0, 0xC1, 0xDD):
            frame += segment
        i += 2 + length
    return bytes(tables + b"\xff\xd9"), bytes(frame)


def renamed(frame, ids):
    """An abbreviated stream with its components' identifiers replaced, in
    the frame header and the scan header."""
    frame = bytearray(frame)
    i = 2
    while True:
        marker = frame[i + 1]
        length = struct.unpack(">H", frame[i + 2:i + 4])[0]
        if marker == 0xC0:
            for c in range(frame[i + 9]):
                frame[i + 10 + 3 * c] = ids[c]
        elif marker == 0xDA:
            for c in range(frame[i + 4]):
                frame[i + 5 + 2 * c] = ids[c]
            return bytes(frame)
        i += 2 + length


def padded(im, box):
    """The part of im in box, its last row and column repeated where box
    goes past it, as an encoder pads a block (black would be an edge)."""
    x0, y0, x1, y1 = box
    part = im.crop((x0, y0, min(x1, im.width), min(y1, im.height)))
    out = im.crop(box)
    out.paste(part, (0, 0))
    for x in range(part.width, out.width):
        out.paste(part.crop((part.width - 1, 0, part.width, part.height)), (x, 0))
    for y in range(part.height, out.height):
        out.paste(out.crop((0, part.height - 1, out.width, part.height)), (0, y))
    return out


def jpeg_tiff(name, im, photometric, *, tile=None, rows=None, subsampling=0, stored_rgb=False, ids=None,
              full_last=False, order="<", big=False, more=None):
    """A JPEG-compressed TIFF of im: each strip (rows high; the last one
    rows high when full_last, past the image) or tile a stream of its own,
    sharing one JPEGTables."""
    w, h = im.size
    spp = len(im.getbands())
    if tile:
        cw, ch = tile
        boxes = [(x, y, x + cw, y + ch) for y in range(0, h, ch) for x in range(0, w, cw)]
    else:
        ch = rows or h
        boxes = [(0, y, w, y + (ch if full_last else min(ch, h - y))) for y in range(0, h, ch)]
    shared, chunks = None, []
    for box in boxes:
        tables, frame = split_jpeg(jpeg_of(padded(im, box), subsampling, stored_rgb))
        assert shared in (None, tables), "the chunks' tables differ"
        shared = tables
        chunks.append(renamed(frame, ids) if ids else frame)
    tags = {
        258: (SHORT, [8] * spp),
        259: (SHORT, [7]),
        262: (SHORT, [photometric]),
        277: (SHORT, [spp]),
        284: (SHORT, [1]),
        347: (UNDEFINED, list(shared)),
    }
    if tile:
        tags[322] = (LONG, [tile[0]])
        tags[323] = (LONG, [tile[1]])
    else:
        tags[278] = (LONG, [ch])
    if photometric == 6:
        tags[530] = (SHORT, [2, 2] if subsampling == 2 else [1, 1])
    tags.update(more or {})
    return write_tiff(name, w, h, tags, chunks, order, tile is not None, big=big,
                      offset_kind=LONG8 if big else None)


def photo(w, h):
    """A smooth picture, as JPEG is meant for: no two places alike, so a
    strip or tile out of place shows, but no hard edge in its colour, where
    jpeglib's chroma upsampling (replicated) and libjpeg's (interpolated)
    part by far more than the suite allows."""
    import math
    from PIL import Image
    im = Image.new("RGB", (w, h))
    im.putdata([(int(40 + 180 * x / w), int(30 + 190 * y / h),
                 int(128 + 90 * math.sin(x / 7.0) * math.cos(y / 5.0)))
                for y in range(h) for x in range(w)])
    return im


def jpeg_fixtures():
    from PIL import Image
    im = photo(40, 30)

    # Written by PIL through libtiff: RGB (components R, G, B), grey, and
    # YCbCr (1, 2, 3), each in strips.
    for mode, name in [("RGB", "jpeg_rgb.tif"), ("L", "jpeg_grey.tif"), ("YCbCr", "jpeg_ycbcr.tif")]:
        path = os.path.join(OUT, name)
        (im.convert(mode) if mode != "YCbCr" else im.convert("YCbCr")).save(
            path, compression="jpeg", tiffinfo={278: 16})
        expected(path)

    # Put together here, decoded by libtiff (through PIL).
    expected(jpeg_tiff("jpeg_ycbcr420_strips.tif", im, 6, rows=16, subsampling=2))
    expected(jpeg_tiff("jpeg_ycbcr420_full_last.tif", im, 6, rows=16, subsampling=2, full_last=True))
    expected(jpeg_tiff("mm_jpeg_ycbcr420_tiles.tif", im, 6, tile=(16, 16), subsampling=2, order=">"))
    expected(jpeg_tiff("jpeg_grey_tiles.tif", im.convert("L"), 1, tile=(16, 16)))
    # The photometric tag, not the stream, says what it holds: RGB samples
    # whose components are named 1, 2, 3 (a JPEG reader would take them
    # for YCbCr), and YCbCr whose components are named R, G, B.
    expected(jpeg_tiff("jpeg_rgb_ids123.tif", im, 2, rows=8, stored_rgb=True))
    expected(jpeg_tiff("jpeg_ycbcr_ids_rgb.tif", im, 6, rows=16, subsampling=2, ids=b"RGB"))
    expected(jpeg_tiff("bigtiff_jpeg_ycbcr420.tif", im, 6, rows=16, subsampling=2, big=True))

    # Old-style JPEG (compression 6): one whole JFIF stream, which
    # JPEGInterchangeFormat points at; the strip is the same stream.
    stream = jpeg_of(im, 2)
    expected(old_jpeg("old_jpeg_interchange.tif", im.size, stream))

    # Old-style with no JPEGInterchangeFormat: the strip a whole stream.
    expected(old_jpeg("old_jpeg_strip.tif", im.size, stream, interchange=False))

    # A few hundred bytes declaring 8000 x 8000 (within the limits), as JPEG.
    tables, frame = split_jpeg(jpeg_of(Image.new("L", (16, 16)), 0))
    write_tiff("jpeg_huge_claim.tif", 8000, 8000, {
        258: (SHORT, [8]), 259: (SHORT, [7]), 262: (SHORT, [1]), 277: (SHORT, [1]),
        278: (LONG, [8000]), 347: (UNDEFINED, list(tables))}, [frame])


def old_jpeg(name, size, stream, interchange=True):
    """An old-style JPEG TIFF: the stream first, then the directory; the
    stream is the one strip, and JPEGInterchangeFormat's when interchange."""
    w, h = size
    body = bytearray(b"II*\0\0\0\0\0")
    where = len(body)
    body += stream
    if len(body) % 2:
        body += b"\0"
    tags = {256: (LONG, w), 257: (LONG, h), 258: (SHORT, 8), 259: (SHORT, 6), 262: (SHORT, 6),
            273: (LONG, where), 277: (SHORT, 3), 278: (LONG, h), 279: (LONG, len(stream))}
    if interchange:
        tags.update({513: (LONG, where), 514: (LONG, len(stream))})
    bps_at = len(body)
    body += struct.pack("<3H", 8, 8, 8)
    ifd = len(body)
    body[4:8] = struct.pack("<I", ifd)
    body += struct.pack("<H", len(tags))
    for tag in sorted(tags):
        kind, value = tags[tag]
        if tag == 258:
            body += struct.pack("<HHII", tag, SHORT, 3, bps_at)
        elif kind == SHORT:
            body += struct.pack("<HHIHH", tag, kind, 1, value, 0)
        else:
            body += struct.pack("<HHII", tag, kind, 1, value)
    body += struct.pack("<I", 0)
    path = os.path.join(OUT, name)
    with open(path, "wb") as f:
        f.write(body)
    return path


# --------------------------------------------------------------------------
# BigTIFF
# --------------------------------------------------------------------------

def bigtiff_fixtures():
    expected(make("bigtiff_rgb_lzw.tif", picture(23, 13, 3, 255, noise=3), 23, 13, 3, 8, 2, rows=5,
                  compression=5, big=True, offset_kind=LONG8))
    # PIL reads no big-endian BigTIFF (it takes the version from the wrong
    # byte): the expected pixels are its decode of the little-endian twin.
    px = picture(37, 21, 3, 255, noise=2)
    twin = make("twin.tif", px, 37, 21, 3, 8, 2, tile=(16, 16), compression=8, big=True)
    expected(twin)
    path = make("mm_bigtiff_tiles_deflate.tif", px, 37, 21, 3, 8, 2, order=">", tile=(16, 16), compression=8,
                big=True)
    os.replace(twin + ".rgba", path + ".rgba")
    os.remove(twin)
    expected(make("bigtiff_rgba_planar_packbits.tif", alpha_picture(20, 18, False), 20, 18, 4, 8, 2,
                  planar=True, rows=7, compression=32773, extra=[2], big=True, offset_kind=LONG8))
    # Refused: a strip past the end, and a strip count past any file.
    for name, field, value in [("bigtiff_strip_past_end.tif", 12, None),
                               ("bigtiff_huge_count.tif", 4, 2 ** 64 - 1)]:
        path = make(name, picture(8, 4, 1, 255), 8, 4, 1, 8, 1, big=True, offset_kind=LONG8)
        data = bytearray(open(path, "rb").read())
        ifd = struct.unpack("<Q", data[8:16])[0]
        for e in range(struct.unpack("<Q", data[ifd:ifd + 8])[0]):
            at = ifd + 8 + 20 * e
            if struct.unpack("<H", data[at:at + 2])[0] == 273:
                data[at + field:at + field + 8] = struct.pack("<Q", value if value else len(data) + 100)
        open(path, "wb").write(data)
    # The same few bytes declaring 8000 x 8000 as huge_claim.tif.
    write_tiff("bigtiff_huge_claim.tif", 8000, 8000, {
        258: (SHORT, [8]), 259: (SHORT, [5]), 262: (SHORT, [1]), 277: (SHORT, [1]),
        278: (LONG, [8000])}, [lzw(bytes(100))], big=True, offset_kind=LONG8)


# --------------------------------------------------------------------------
# Orientation
# --------------------------------------------------------------------------

def orientation_fixtures():
    """A 12 x 7 picture with no symmetry, under each of the eight
    orientations, as a JPEG (EXIF; chroma not subsampled, its edges being
    hard) and a TIFF (tag 274)."""
    from PIL import Image, ImageOps
    im = Image.new("RGB", (12, 7))
    im.putdata([(x * 21, y * 36, 200 if (x < 3 and y < 2) else 40) for y in range(7) for x in range(12)])
    for n in range(1, 9):
        exif = Image.Exif()
        exif[0x0112] = n
        jpg = os.path.join(OUT, "orient%d.jpg" % n)
        im.save(jpg, "JPEG", quality=95, subsampling=0, exif=exif)
        tif = os.path.join(OUT, "orient%d.tif" % n)
        im.save(tif, "TIFF", tiffinfo={274: n})
        for path in (jpg, tif):
            upright = ImageOps.exif_transpose(Image.open(path)).convert("RGBA")
            make_expected.write(path + ".rgba", upright.width, upright.height, upright.tobytes())


if __name__ == "__main__":
    if sys.argv[1:] == ["fax"]:
        fax_fixtures()
        sys.exit()
    main()
    jpeg_fixtures()
    bigtiff_fixtures()
    orientation_fixtures()
    fax_fixtures()
