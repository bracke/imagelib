#!/usr/bin/env python3
"""Write the PNG, BMP, ICO, PNM and XPM test fixtures and their expected pixels.

Test-only: imagelib never runs this. Each fixture is written byte by byte here
(PIL cannot write most of the variants: Adam7, low bit depths with tRNS, RLE,
BITFIELDS, PAM...), together with the pixels it encodes, worked out here from
the samples written, independently of imagelib.

The .rgba kept for a fixture is PIL's decode (make_expected.py) wherever PIL
decodes it to exactly those pixels. Where PIL decodes differently -- it keeps
only the high byte of a 16-bit channel, clips 16-bit grey, cannot read PAM or
an XPM with colour names or two characters a pixel, and treats a 32-bit
BI_RGB BMP's fourth byte as padding -- ImageMagick's decode is used if it
agrees with the pixels written, and otherwise those pixels themselves. The
oracle used for each fixture is printed.

    cd tests && ./make_raster_fixtures.py
"""
import os
import random
import struct
import subprocess
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
FIX = os.path.join(HERE, "fixtures")


def write_rgba(path, width, height, rgba):
    with open(path, "wb") as f:
        f.write(struct.pack("<II", width, height))
        f.write(bytes(rgba))


def pil_rgba(path):
    try:
        from PIL import Image
        im = Image.open(path)
        im.seek(0)
        im = im.convert("RGBA")
        return im.width, im.height, im.tobytes()
    except Exception as e:  # noqa: BLE001 -- any failure means "PIL cannot"
        return None


def magick_rgba(path):
    try:
        size = subprocess.run(["identify", "-format", "%w %h\n", path + "[0]"], capture_output=True, check=True,
                              text=True).stdout.split()
        w, h = int(size[0]), int(size[1])
        data = subprocess.run(["convert", path + "[0]", "-depth", "8", "rgba:-"], capture_output=True,
                              check=True).stdout
        return w, h, data
    except Exception:  # noqa: BLE001
        return None


def same(a, b):
    """Whether two decodes agree, not comparing the colour of transparent pixels."""
    if a is None or b is None or a[0] != b[0] or a[1] != b[1] or len(a[2]) != len(b[2]):
        return False
    for i in range(0, len(a[2]), 4):
        if a[2][i + 3] != b[2][i + 3]:
            return False
        if a[2][i + 3] != 0 and a[2][i:i + 3] != b[2][i:i + 3]:
            return False
    return True


def emit(name, data, width, height, rgba):
    """Write fixture name and its .rgba, from the first oracle agreeing with rgba."""
    path = os.path.join(FIX, name)
    with open(path, "wb") as f:
        f.write(data)
    truth = (width, height, bytes(rgba))
    assert len(truth[2]) == 4 * width * height, name
    pil = pil_rgba(path)
    if same(pil, truth):
        subprocess.run([sys.executable, os.path.join(HERE, "make_expected.py"), path], check=True)
        print("%-28s PIL" % name)
        return
    im = magick_rgba(path)
    if same(im, truth):
        write_rgba(path + ".rgba", *im)
        print("%-28s ImageMagick (PIL %s)" % (name, "cannot" if pil is None else "differs"))
        return
    write_rgba(path + ".rgba", *truth)
    print("%-28s written pixels (PIL %s, ImageMagick %s)"
          % (name, "cannot" if pil is None else "differs", "cannot" if im is None else "differs"))


def scale(v, maxval):
    return (v * 255 + maxval // 2) // maxval


# ---------------------------------------------------------------------------
# PNG
# ---------------------------------------------------------------------------

CHANNELS = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}
ADAM7 = [(0, 0, 8, 8), (4, 0, 8, 8), (0, 4, 4, 8), (2, 0, 4, 4), (0, 2, 2, 4), (1, 0, 2, 2), (0, 1, 1, 2)]


def chunk(kind, payload):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


def pack_row(samples, depth):
    if depth == 8:
        return bytes(samples)
    if depth == 16:
        return b"".join(struct.pack(">H", s) for s in samples)
    out, acc, bits = bytearray(), 0, 0
    for s in samples:
        acc = (acc << depth) | s
        bits += depth
        if bits == 8:
            out.append(acc)
            acc, bits = 0, 0
    if bits:
        out.append(acc << (8 - bits))
    return bytes(out)


def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c


def filter_rows(rows, bpp):
    """Filter each row, cycling through the five filter types."""
    out, prior = bytearray(), bytes(len(rows[0])) if rows else b""
    for n, row in enumerate(rows):
        kind = n % 5
        line = bytearray([kind])
        for i, x in enumerate(row):
            a = row[i - bpp] if i >= bpp else 0
            b = prior[i]
            c = prior[i - bpp] if i >= bpp else 0
            pred = [0, a, b, (a + b) // 2, paeth(a, b, c)][kind]
            line.append((x - pred) & 255)
        out += line
        prior = row
    return bytes(out)


def png(name, width, height, ctype, depth, pixels, palette=None, trns=None, interlace=False, plte_entries=None,
        rgba=None):
    """Write a PNG of pixels (a list of rows of sample tuples) and its expected RGBA."""
    ch = CHANNELS[ctype]
    bpp = max(1, ch * depth // 8)

    def rows_of(xs, ys):
        return [pack_row([s for x in xs for s in pixels[y][x]], depth) for y in ys]

    if interlace:
        raw = b""
        for x0, y0, dx, dy in ADAM7:
            xs, ys = range(x0, width, dx), range(y0, height, dy)
            if len(xs) and len(ys):
                raw += filter_rows(rows_of(xs, ys), bpp)
    else:
        raw = filter_rows(rows_of(range(width), range(height)), bpp)
    comp = zlib.compress(raw, 9)
    half = len(comp) // 2
    data = b"\x89PNG\r\n\x1a\n"
    data += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, depth, ctype, 0, 0, 1 if interlace else 0))
    data += chunk(b"gAMA", struct.pack(">I", 45455))
    data += chunk(b"tEXt", b"Comment\x00an ancillary chunk, skipped")
    if palette is not None:
        data += chunk(b"PLTE", b"".join(bytes(c) for c in palette))
    if trns is not None:
        data += chunk(b"tRNS", trns)
    data += chunk(b"IDAT", comp[:half]) + chunk(b"IDAT", comp[half:])
    data += chunk(b"IEND", b"")

    maxv = (1 << depth) - 1
    out = bytearray()
    for y in range(height):
        for x in range(width):
            p = pixels[y][x]
            if ctype == 3:
                r, g, b = palette[p[0]]
                a = trns[p[0]] if trns is not None and p[0] < len(trns) else 255
                out += bytes([r, g, b, a])
                continue
            s = [scale(v, maxv) for v in p]
            if ctype == 0:
                a = 0 if trns is not None and struct.unpack(">H", trns)[0] == p[0] else 255
                out += bytes([s[0], s[0], s[0], a])
            elif ctype == 2:
                a = 0 if trns is not None and struct.unpack(">HHH", trns) == tuple(p) else 255
                out += bytes(s + [a])
            elif ctype == 4:
                out += bytes([s[0], s[0], s[0], s[1]])
            else:
                out += bytes(s)
    emit(name, data, width, height, out)
    return data


def png_fixtures():
    rnd = random.Random(1)
    w, h = 13, 11
    for ctype, depths in [(0, [1, 2, 4, 8, 16]), (2, [8, 16]), (3, [1, 2, 4, 8]), (4, [8, 16]), (6, [8, 16])]:
        for depth in depths:
            maxv = (1 << depth) - 1
            ch = CHANNELS[ctype]
            if ctype == 3:
                n = min(1 << depth, 40)
                palette = [(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(n)]
                pixels = [[(rnd.randrange(n),) for _ in range(w)] for _ in range(h)]
            else:
                palette = None
                pixels = [[tuple(rnd.randrange(maxv + 1) for _ in range(ch)) for _ in range(w)] for _ in range(h)]
            base = "png_c%d_d%d" % (ctype, depth)
            png(base + ".png", w, h, ctype, depth, pixels, palette)
            png(base + "_adam7.png", w, h, ctype, depth, pixels, palette, interlace=True)
            # tRNS on every type that may have it.
            if ctype == 0:
                key = pixels[3][4][0]
                png(base + "_trns.png", w, h, ctype, depth, pixels, trns=struct.pack(">H", key))
            elif ctype == 2:
                key = pixels[5][6]
                png(base + "_trns.png", w, h, ctype, depth, pixels, trns=struct.pack(">HHH", *key))
            elif ctype == 3:
                alphas = bytes(rnd.randrange(256) for _ in range(min(len(palette), 5)))
                png(base + "_trns.png", w, h, ctype, depth, pixels, palette, trns=alphas, interlace=depth == 2)
    # A palette with fewer entries than 2^depth (3 of 16), and tiny Adam7
    # images whose passes are partly empty.
    pal = [(255, 0, 0), (0, 255, 0), (0, 0, 255)]
    png("png_short_palette.png", 7, 5, 3, 4, [[((x + y) % 3,) for x in range(7)] for y in range(5)], pal)
    png("png_adam7_1x1.png", 1, 1, 6, 8, [[(10, 20, 30, 40)]], interlace=True)
    small = png("png_adam7_3x2.png", 3, 2, 2, 8, [[(x * 80, y * 100, 7, ) for x in range(3)] for y in range(2)],
                interlace=True)
    # A critical chunk no decoder knows, its CRC right: no pixels expected.
    with open(os.path.join(FIX, "png_unknown_critical.png"), "wb") as f:
        f.write(small[:33] + chunk(b"QUUX", b"must be understood") + small[33:])


# ---------------------------------------------------------------------------
# BMP
# ---------------------------------------------------------------------------

def bmp_file(dib):
    """A file header before a DIB whose pixels follow its header and palette (offset given)."""
    header, offset = dib
    return b"BM" + struct.pack("<IHHI", 14 + len(header), 0, 0, 14 + offset) + header


def info_header(size, w, h, bits, compression, colours=0, masks=None, image_size=0):
    hdr = struct.pack("<IiiHHIIiiII", size, w, h, 1, bits, compression, image_size, 2835, 2835, colours, 0)
    if size >= 52:
        m = list(masks or [0, 0, 0, 0]) + [0] * 4
        hdr += struct.pack("<III", *m[:3])
        if size >= 56:
            hdr += struct.pack("<I", m[3])
        hdr += bytes(size - len(hdr))
        if size >= 108:
            hdr = hdr[:56] + struct.pack("<I", 0x73524742) + hdr[60:]  # 'sRGB'
    return hdr


def rows_bmp(w, h, bits, row_bytes, top_down=False):
    stride = (w * bits + 31) // 32 * 4
    order = range(h) if top_down else range(h - 1, -1, -1)
    return b"".join(row_bytes(y).ljust(stride, b"\x00") for y in order)


def pack_indices(row, bits):
    return pack_row(row, bits)


def bmp_fixtures():
    rnd = random.Random(2)
    w, h = 11, 7

    # Paletted, 1/4/8 bits, BITMAPINFOHEADER; and 1 bit with a BITMAPCOREHEADER.
    for bits in (1, 4, 8):
        n = min(1 << bits, 50)
        pal = [(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(n)]
        idx = [[rnd.randrange(n) for _ in range(w)] for _ in range(h)]
        hdr = info_header(40, w, h, bits, 0, colours=n)
        table = b"".join(bytes([b, g, r, 0]) for r, g, b in pal)
        pix = rows_bmp(w, h, bits, lambda y: pack_indices(idx[y], bits))
        data = bmp_file((hdr + table + pix, len(hdr) + len(table)))
        emit("bmp_%d.bmp" % bits, data, w, h, b"".join(bytes(pal[i]) + b"\xff" for r in idx for i in r))
        if bits == 1:
            core = struct.pack("<IHHHH", 12, w, h, 1, 1)
            table3 = b"".join(bytes([b, g, r]) for r, g, b in pal)
            data = bmp_file((core + table3 + pix, len(core) + len(table3)))
            emit("bmp_core_1.bmp", data, w, h, b"".join(bytes(pal[i]) + b"\xff" for r in idx for i in r))

    # 24 bits, bottom-up and top-down.
    px = [[(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(w)] for _ in range(h)]
    truth = b"".join(bytes(p) + b"\xff" for r in px for p in r)

    def bgr(y):
        return b"".join(bytes([b, g, r]) for r, g, b in px[y])
    hdr = info_header(40, w, h, 24, 0)
    emit("bmp_24.bmp", bmp_file((hdr + rows_bmp(w, h, 24, bgr), len(hdr))), w, h, truth)
    hdr = info_header(40, w, -h, 24, 0)
    emit("bmp_24_topdown.bmp", bmp_file((hdr + rows_bmp(w, h, 24, bgr, True), len(hdr))), w, h, truth)

    # 32 bits BI_RGB: the fourth byte all zero (opaque), then with alpha.
    hdr = info_header(40, w, h, 32, 0)

    def bgrx(y):
        return b"".join(bytes([b, g, r, 0]) for r, g, b in px[y])
    emit("bmp_32.bmp", bmp_file((hdr + rows_bmp(w, h, 32, bgrx), len(hdr))), w, h, truth)
    al = [[rnd.randrange(256) for _ in range(w)] for _ in range(h)]

    def bgra(y):
        return b"".join(bytes([b, g, r, al[y][x]]) for x, (r, g, b) in enumerate(px[y]))
    emit("bmp_32_alpha.bmp", bmp_file((hdr + rows_bmp(w, h, 32, bgra), len(hdr))), w, h,
         b"".join(bytes(px[y][x]) + bytes([al[y][x]]) for y in range(h) for x in range(w)))

    # 16 bits: 555 BI_RGB, and 565 BITFIELDS (masks after a 40-byte header).
    v5 = [[(rnd.randrange(32), rnd.randrange(32), rnd.randrange(32)) for _ in range(w)] for _ in range(h)]
    hdr = info_header(40, w, h, 16, 0)
    pix = rows_bmp(w, h, 16, lambda y: b"".join(struct.pack("<H", r << 10 | g << 5 | b) for r, g, b in v5[y]))
    emit("bmp_16_555.bmp", bmp_file((hdr + pix, len(hdr))), w, h,
         b"".join(bytes([scale(r, 31), scale(g, 31), scale(b, 31), 255]) for row in v5 for r, g, b in row))
    v6 = [[(rnd.randrange(32), rnd.randrange(64), rnd.randrange(32)) for _ in range(w)] for _ in range(h)]
    hdr = info_header(40, w, h, 16, 3) + struct.pack("<III", 0xF800, 0x07E0, 0x001F)
    pix = rows_bmp(w, h, 16, lambda y: b"".join(struct.pack("<H", r << 11 | g << 5 | b) for r, g, b in v6[y]))
    emit("bmp_16_565.bmp", bmp_file((hdr + pix, len(hdr))), w, h,
         b"".join(bytes([scale(r, 31), scale(g, 63), scale(b, 31), 255]) for row in v6 for r, g, b in row))

    # V4 with BITFIELDS (no alpha), V5 with an alpha mask, top-down.
    hdr = info_header(108, w, h, 32, 3, masks=[0x0000FF00, 0x00FF0000, 0xFF000000, 0])
    pix = rows_bmp(w, h, 32, lambda y: b"".join(bytes([0, r, g, b]) for r, g, b in px[y]))
    emit("bmp_v4_bitfields.bmp", bmp_file((hdr + pix, len(hdr))), w, h, truth)
    hdr = info_header(124, w, -h, 32, 3, masks=[0x00FF0000, 0x0000FF00, 0x000000FF, 0xFF000000])
    emit("bmp_v5_alpha.bmp", bmp_file((hdr + rows_bmp(w, h, 32, bgra, True), len(hdr))), w, h,
         b"".join(bytes(px[y][x]) + bytes([al[y][x]]) for y in range(h) for x in range(w)))

    # RLE8 and RLE4: encoded runs, absolute runs (odd and even), end of line,
    # end of bitmap.
    pal = [(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(16)]
    rw, rh = 14, 6
    idx = []
    for y in range(rh):
        row = [3] * 5 + [rnd.randrange(16) for _ in range(rw - 5)]
        idx.append(row)
    table = b"".join(bytes([b, g, r, 0]) for r, g, b in pal)
    truth = b"".join(bytes(pal[i]) + b"\xff" for r in idx for i in r)

    def rle8_row(row):
        out = bytes([5, row[0]])
        rest = row[5:]
        k = 4 if len(rest) % 2 == 0 else 3  # an absolute run of 3 (odd, padded) or 4
        out += bytes([0, k]) + bytes(rest[:k]) + (b"\x00" if k % 2 else b"")
        for i in rest[k:]:
            out += bytes([1, i])
        return out + b"\x00\x00"
    body = b"".join(rle8_row(idx[y]) for y in range(rh - 1, -1, -1)) + b"\x00\x01"
    hdr = info_header(40, rw, rh, 8, 1, colours=16, image_size=len(body))
    emit("bmp_rle8.bmp", bmp_file((hdr + table + body, len(hdr) + len(table))), rw, rh, truth)

    def rle4_row(row):
        out = bytes([5, row[0] << 4 | row[0]])
        rest = row[5:]
        k = 5  # an absolute run of 5 nibbles: 3 bytes, padded to 4
        nib = rest[:k] + [0]
        out += bytes([0, k]) + bytes(nib[i] << 4 | nib[i + 1] for i in range(0, 6, 2)) + b"\x00"
        tail = rest[k:]
        for i in range(0, len(tail), 2):
            pair = tail[i:i + 2]
            if len(pair) == 2:
                out += bytes([2, pair[0] << 4 | pair[1]])
            else:
                out += bytes([1, pair[0] << 4])
        return out + b"\x00\x00"
    body = b"".join(rle4_row(idx[y]) for y in range(rh - 1, -1, -1)) + b"\x00\x01"
    hdr = info_header(40, rw, rh, 4, 2, colours=16, image_size=len(body))
    emit("bmp_rle4.bmp", bmp_file((hdr + table + body, len(hdr) + len(table))), rw, rh, truth)


# ---------------------------------------------------------------------------
# ICO
# ---------------------------------------------------------------------------

def icon_dib(w, h, bits, pixels, mask, palette=None):
    """A DIB for an icon: height doubled, colours then the 1-bit AND mask, bottom-up."""
    hdr = info_header(40, w, 2 * h, bits, 0, colours=len(palette) if palette else 0)
    table = b"".join(bytes([b, g, r, 0]) for r, g, b in palette) if palette else b""
    if bits <= 8:
        xor = rows_bmp(w, h, bits, lambda y: pack_row(pixels[y], bits))
    elif bits == 24:
        xor = rows_bmp(w, h, 24, lambda y: b"".join(bytes([b, g, r]) for r, g, b in pixels[y]))
    else:
        xor = rows_bmp(w, h, 32, lambda y: b"".join(bytes([b, g, r, a]) for r, g, b, a in pixels[y]))
    andm = rows_bmp(w, h, 1, lambda y: pack_row(mask[y], 1))
    return hdr + table + xor + andm


def ico(entries, kind=1):
    """An ICO (kind 1) or CUR (kind 2) of (width, height, bits, image bytes)."""
    out = struct.pack("<HHH", 0, kind, len(entries))
    offset = 6 + 16 * len(entries)
    table, body = b"", b""
    for w, h, bits, img in entries:
        planes, count = (1, bits) if kind == 1 else (w // 2, h // 2)
        table += struct.pack("<BBBBHHII", w % 256, h % 256, 0, 0, planes, count, len(img), offset + len(body))
        body += img
    return out + table + body


def ico_fixtures():
    rnd = random.Random(3)

    # DIB + mask: a 16x16 8-bit, the chosen 20x20 24-bit with a mask, and a
    # 20x20 8-bit (equal size, shallower).
    def masked(w, h):
        return [[1 if (x * y) % 5 == 1 else 0 for x in range(w)] for y in range(h)]
    pal = [(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(30)]
    small = icon_dib(16, 16, 8, [[rnd.randrange(30) for _ in range(16)] for _ in range(16)], masked(16, 16), pal)
    same_size = icon_dib(20, 20, 8, [[rnd.randrange(30) for _ in range(20)] for _ in range(20)], masked(20, 20), pal)
    px = [[(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(20)] for _ in range(20)]
    mask = masked(20, 20)
    big = icon_dib(20, 20, 24, px, mask)
    truth = b"".join(bytes(px[y][x]) + (b"\x00" if mask[y][x] else b"\xff") for y in range(20) for x in range(20))
    emit("ico_dib_mask.ico", ico([(16, 16, 8, small), (20, 20, 24, big), (20, 20, 8, same_size)]), 20, 20, truth)

    # A 32-bit DIB with alpha: the mask does not apply.
    pa = [[(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(12)]
          for _ in range(12)]
    dib32 = icon_dib(12, 12, 32, pa, [[1] * 12 for _ in range(12)])
    emit("ico_dib_alpha.ico", ico([(12, 12, 32, dib32)]), 12, 12, b"".join(bytes(p) for r in pa for p in r))

    # A PNG entry, the largest, among DIB ones.
    pp = [[(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(24)]
          for _ in range(24)]
    png_bytes = png("ico_inner.png", 24, 24, 6, 8, pp)
    os.remove(os.path.join(FIX, "ico_inner.png"))
    os.remove(os.path.join(FIX, "ico_inner.png.rgba"))
    emit("ico_png.ico", ico([(16, 16, 8, small), (24, 24, 32, png_bytes)]), 24, 24,
         b"".join(bytes(p) for r in pp for p in r))

    # A cursor: its entry fields hold the hot spot, not planes and depth.
    emit("cur_dib.cur", ico([(20, 20, 24, big)], kind=2), 20, 20, truth)


# ---------------------------------------------------------------------------
# PNM
# ---------------------------------------------------------------------------

def pnm_fixtures():
    rnd = random.Random(4)
    w, h = 9, 5
    bits = [[rnd.randrange(2) for _ in range(w)] for _ in range(h)]
    bw = b"".join((b"\x00\x00\x00\xff" if b else b"\xff\xff\xff\xff") for r in bits for b in r)
    hdr = "P1\n# a comment\n%d %d\n" % (w, h)
    body = "\n".join("".join("%d" % b for b in r) if y % 2 else " ".join("%d" % b for b in r)
                     for y, r in enumerate(bits))
    emit("pnm_p1.pbm", (hdr + body + "\n").encode(), w, h, bw)
    emit("pnm_p4.pbm", ("P4\n%d %d\n" % (w, h)).encode() + b"".join(pack_row(r, 1) for r in bits), w, h, bw)

    for maxval in (255, 100, 65535):
        grey = [[rnd.randrange(maxval + 1) for _ in range(w)] for _ in range(h)]
        rgb = [[[rnd.randrange(maxval + 1) for _ in range(3)] for _ in range(w)] for _ in range(h)]
        tg = b"".join(bytes([scale(v, maxval)] * 3 + [255]) for r in grey for v in r)
        tc = b"".join(bytes([scale(c, maxval) for c in p] + [255]) for r in rgb for p in r)
        sfx = "" if maxval == 255 else "_%d" % maxval
        fmt = ">H" if maxval > 255 else ">B"
        emit("pnm_p2%s.pgm" % sfx, ("P2 #c\n%d %d\n%d\n" % (w, h, maxval)
                                    + "\n".join(" ".join(str(v) for v in r) for r in grey) + "\n").encode(), w, h, tg)
        emit("pnm_p3%s.ppm" % sfx, ("P3\n%d %d # size\n%d\n" % (w, h, maxval)
                                    + "\n".join(" ".join(str(c) for p in r for c in p) for r in rgb)
                                    + "\n").encode(), w, h, tc)
        emit("pnm_p5%s.pgm" % sfx, ("P5\n%d %d\n%d\n" % (w, h, maxval)).encode()
             + b"".join(struct.pack(fmt, v) for r in grey for v in r), w, h, tg)
        emit("pnm_p6%s.ppm" % sfx, ("P6\n#c\n%d %d\n%d\n" % (w, h, maxval)).encode()
             + b"".join(struct.pack(fmt, c) for r in rgb for p in r for c in p), w, h, tc)

    def pam(name, tupl, depth, maxval):
        px = [[[rnd.randrange(maxval + 1) for _ in range(depth)] for _ in range(w)] for _ in range(h)]
        fmt = ">H" if maxval > 255 else ">B"
        data = ("P7\nWIDTH %d\nHEIGHT %d\n# a comment\nDEPTH %d\nMAXVAL %d\nTUPLTYPE %s\nENDHDR\n"
                % (w, h, depth, maxval, tupl)).encode()
        data += b"".join(struct.pack(fmt, c) for r in px for p in r for c in p)
        out = bytearray()
        for r in px:
            for p in r:
                s = [scale(c, maxval) for c in p]
                if depth <= 2:
                    out += bytes([s[0]] * 3 + ([s[1]] if depth == 2 else [255]))
                else:
                    out += bytes(s + ([] if depth == 4 else [255]))
        emit(name, data, w, h, out)
    pam("pam_bw.pam", "BLACKANDWHITE", 1, 1)
    pam("pam_bw_alpha.pam", "BLACKANDWHITE_ALPHA", 2, 1)
    pam("pam_grey.pam", "GRAYSCALE", 1, 255)
    pam("pam_grey_alpha.pam", "GRAYSCALE_ALPHA", 2, 65535)
    pam("pam_rgb.pam", "RGB", 3, 255)
    pam("pam_rgb_alpha.pam", "RGB_ALPHA", 4, 255)


# ---------------------------------------------------------------------------
# XPM
# ---------------------------------------------------------------------------

def x11_names():
    table = {}
    with open("/usr/share/X11/rgb.txt") as f:
        for line in f:
            if line.startswith("!") or not line.strip():
                continue
            parts = line.split(None, 3)
            table[parts[3].strip().lower().replace(" ", "")] = (int(parts[0]), int(parts[1]), int(parts[2]))
    return table


def xpm_fixtures():
    names = x11_names()
    rnd = random.Random(5)

    def xpm(name, w, h, cpp, colours, hot=False):
        """colours: list of (key spec text, rgba)."""
        keys = []
        alphabet = ".#abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+@"
        for i in range(len(colours)):
            k = ""
            n = i
            for _ in range(cpp):
                k = alphabet[n % len(alphabet)] + k
                n //= len(alphabet)
            keys.append(k)
        idx = [[rnd.randrange(len(colours)) for _ in range(w)] for _ in range(h)]
        lines = ["/* XPM */", "static char * %s[] = {" % name.split(".")[0], "/* columns rows colors cpp */",
                 '"%d %d %d %d%s",' % (w, h, len(colours), cpp, " 3 4" if hot else "")]
        for k, (spec, _) in zip(keys, colours):
            lines.append('"%s\t%s",' % (k, spec))
        lines.append("/* pixels */")
        for y in range(h):
            lines.append('"%s"%s' % ("".join(keys[i] for i in idx[y]), "," if y < h - 1 else "};"))
        data = ("\n".join(lines) + "\n").encode()
        emit(name, data, w, h, b"".join(bytes(colours[i][1]) for r in idx for i in r))

    xpm("xpm_hex.xpm", 8, 6, 1, [("c #FF0000", (255, 0, 0, 255)), ("c #00ff80", (0, 255, 128, 255)),
                                 ("c None", (0, 0, 0, 0)), ("c #123456", (0x12, 0x34, 0x56, 255))])
    picks = ["red", "darkslategray", "lightgoldenrodyellow", "navy", "gray50", "medium sea green"]
    cols = []
    for i, n in enumerate(picks):
        r, g, b = names[n.replace(" ", "")]
        spelled = n if i % 2 else n.upper().replace("A", "a")
        cols.append(("c %s" % spelled, (r, g, b, 255)))
    cols.append(("s mask c none m white", (0, 0, 0, 0)))
    cols.append(("m black g4 #888 g #A0A0A0 c #1F2E3D", (0x1F, 0x2E, 0x3D, 255)))
    cols.append(("m white g #A0A0A0", (0xA0, 0xA0, 0xA0, 255)))
    cols.append(("c #FFFF00000000", (255, 0, 0, 255)))
    cols.append(("c #fa0", (0xFF, 0xAA, 0x00, 255)))
    xpm("xpm_names.xpm", 10, 7, 1, cols, hot=True)
    many = [("c #%02X%02X%02X" % c, c + (255,)) for c in
            [(rnd.randrange(256), rnd.randrange(256), rnd.randrange(256)) for _ in range(70)]]
    many[3] = ("c None", (0, 0, 0, 0))
    xpm("xpm_cpp2.xpm", 12, 9, 2, many)


if __name__ == "__main__":
    os.makedirs(FIX, exist_ok=True)
    png_fixtures()
    bmp_fixtures()
    ico_fixtures()
    pnm_fixtures()
    xpm_fixtures()
