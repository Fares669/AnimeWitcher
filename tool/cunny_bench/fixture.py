"""Original, deterministic synthetic SDR test scene. No third-party footage."""

import io
import math
import numpy as np
from PIL import Image, ImageDraw


def scene(size, variant="clean", phase=0):
    """Render a cel-style coastal railway; all coordinates in design units."""
    w, h = size
    k = (w * 2 / 960) if w <= 1920 else (w / 960)
    W, H = round(k * 960), round(k * 540)
    night = variant == "dark"
    im = Image.new("RGB", (W, H))
    d = ImageDraw.Draw(im)

    def pt(x, y):
        return (round((x - phase) * k), round(y * k))

    def pts(a):
        return [pt(*p) for p in a]

    def width(t):
        return max(1, round(t * k))

    def rect(b, c):
        d.rectangle([pt(b[0], b[1]), pt(b[2], b[3])], fill=c)

    def ellipse(b, c):
        d.ellipse([pt(b[0], b[1]), pt(b[2], b[3])], fill=c)

    def line(p, c, t):
        d.line(pts(p), fill=c, width=width(t), joint="curve")

    def poly(p, c):
        d.polygon(pts(p), fill=c)

    def palette(a, b):
        return b if night else a

    sky_top, sky_bottom = (
        ([29, 45, 65], [86, 69, 88]) if night else ([77, 169, 186], [251, 203, 159])
    )
    for y in range(H):
        f = y / H
        c = tuple(round(a * (1 - f) + b * f) for a, b in zip(sky_top, sky_bottom))
        d.line((0, y, W - 1, y), fill=c)
    ellipse((690, 43, 789, 142), palette("#fff0b1", "#c4c6bf"))
    for i in range(13):
        x = (i * 101 + 41) % 990
        y = (i * 13) % 86 + 45
        if night:
            ellipse((x, y, x + 1.5, y + 1.5), "#d0cdc1")
        else:
            c = "#e6d9c1"
            for j in range(4):
                ellipse((x + j * 8, y + abs(j - 1) * 1.5, x + j * 8 + 23, y + 5 + j), c)
    for layer, (base, amp, col) in enumerate(
        [
            (236, 52, palette("#86afaa", "#394659")),
            (260, 48, palette("#64918f", "#384454")),
        ]
    ):
        cr = [
            (
                x,
                base
                - amp * (0.54 + 0.46 * math.sin(x / 73 + layer))
                - 13 * math.sin(x / 21),
            )
            for x in range(-95, 1090, 7)
        ]
        poly(cr + [(1090, 305), (-95, 305)], col)
    rect((-90, 273, 1070, 352), palette("#94b9b1", "#364858"))
    ink = palette("#293f47", "#202a3a")
    for i in range(-2, 33):
        x = i * 36 + int(5 * math.sin(i * 12.3))
        y = 250 + int(18 * math.sin(i * 8.15))
        q = 20 + (i * 7) % 13
        rect((x, y, x + q, 288), palette("#c6bc9d", "#4c4a52"))
        poly(
            [(x - 2, y), (x + q * 0.5, y - 8 - i % 8), (x + q + 2, y)],
            palette("#667e78", "#48404b"),
        )
        for dx in range(3, q - 3, 6):
            for dy in (4, 13):
                rect(
                    (x + dx, y + dy, x + dx + 2, y + dy + 3),
                    palette("#587878", "#988270"),
                )
    for i in range(22):
        x = (i * 71) % 966
        y = 294 + (i * 11) % 48
        line([(x, y), (x + 10 + i % 9, y)], palette("#bed2c4", "#465361"), 0.7)
    rect((-90, 356, 1070, 398), palette("#4d706c", "#3c454d"))
    # Express train: broad flat paint, glazing, small text-like bars and curved ends.
    poly([(-60, 291), (331, 291), (353, 304), (376, 336), (376, 344), (-60, 344)], ink)
    poly(
        [(-60, 294), (330, 294), (347, 304), (369, 334), (369, 339), (-60, 339)],
        palette("#f1d9a9", "#d0b38b"),
    )
    line([(-60, 332), (368, 332)], "#c76f54", 4.2)
    for i in range(-2, 9):
        x = 6 + i * 39
        rect((x, 300, x + 27, 319), ink)
        rect((x + 2, 302, x + 25, 317), palette("#7fa0a4", "#657780"))
        line([(x + 3, 315), (x + 19, 302)], palette("#b7c8bb", "#80918f"), 1)
    for i in range(-3, 19):
        x = i * 65
        line([(x + 12, 352), (x + 31, 387), (x + 73, 352)], ink, 2.1)
    for y in (347, 350, 386):
        line([(-90, y), (1070, y)], ink, 2)
    # Foreground observer in wind; contrasting curved hair, fine wires and scarf.
    poly([(553, 539), (576, 404), (619, 382), (665, 382), (707, 414), (744, 539)], ink)
    poly(
        [(577, 539), (587, 422), (624, 400), (658, 401), (691, 419), (717, 539)],
        palette("#637f71", "#546367"),
    )
    line([(613, 424), (594, 473), (586, 537)], palette("#9ba28a", "#747d77"), 2.5)
    poly([(621, 354), (652, 345), (663, 393), (638, 409), (617, 394)], "#d19c7e")
    ellipse((588, 266, 686, 377), ink)
    ellipse((596, 279, 678, 372), "#edc0a0")
    poly(
        [
            (595, 321),
            (586, 286),
            (602, 263),
            (629, 248),
            (665, 252),
            (684, 272),
            (708, 281),
            (679, 283),
            (691, 300),
            (674, 298),
            (669, 318),
            (658, 289),
            (646, 311),
            (640, 289),
            (617, 317),
            (614, 304),
            (599, 332),
        ],
        ink,
    )
    poly(
        [
            (600, 314),
            (608, 342),
            (604, 364),
            (582, 379),
            (590, 356),
            (568, 370),
            (583, 347),
            (557, 358),
            (581, 337),
        ],
        ink,
    )
    line([(645, 325), (653, 322), (660, 324)], ink, 2.2)
    ellipse((652, 324, 656, 329), ink)
    line([(665, 329), (670, 339), (664, 340)], "#ab7768", 1.25)
    line([(655, 350), (662, 349)], "#9e675f", 1.4)
    poly(
        [(604, 379), (629, 387), (661, 373), (671, 387), (642, 407), (608, 397)],
        "#bf6153",
    )
    poly(
        [
            (619, 391),
            (589, 408),
            (548, 409),
            (517, 428),
            (543, 397),
            (579, 398),
            (605, 386),
        ],
        "#ce705a",
    )
    for x in (-32, 201, 450, 874):
        line([(x + 5, 41), (x + 7, 466)], ink, 4)
        line([(x - 11, 60), (x + 19, 60)], ink, 2)
        for t in (0, 12):
            line([(x - 9 + t, 59), (x - 9 + t, 54)], ink, 1)
    for offset in (0, 12):
        points = [
            (x, 57 + offset + 21 * abs(math.sin((x - 201) / 250 * math.pi)))
            for x in range(-90, 1081, 4)
        ]
        line(points, ink, 1.05)
    for i in range(120):
        x = i * 9 - 50
        y = 491 + 13 * math.sin(i * 0.39)
        line(
            [(x - 3, 546), (x + 6, y), (x + 9, y - 7)],
            palette("#526f63", "#384743"),
            1.1,
        )
    if im.size != size:
        im = im.resize(size, Image.Resampling.LANCZOS)
    return im


def low_source(img, source_size, variant):
    lo = img.resize(source_size, Image.Resampling.LANCZOS)
    if variant == "compressed":
        with io.BytesIO() as buf:
            lo.save(buf, "JPEG", quality=34, subsampling=2, optimize=False)
            buf.seek(0)
            lo = Image.open(buf).convert("RGB")
    return lo


def planes(img, subsample):
    """Rec.709 limited-range Y'CbCr, chroma 2x2 BOX to centered 4:2:0."""
    r, g, b = (np.asarray(c, dtype=np.float32) / 255 for c in img.split())
    y = 0.2126 * r + 0.7152 * g + 0.0722 * b

    def u8(x):
        return np.clip(np.rint(x), 0, 255).astype(np.uint8)

    luma = u8(16 + 219 * y)
    cb = u8(128 + 112 * (b - y) / (1 - 0.0722))
    cr = u8(128 + 112 * (r - y) / (1 - 0.2126))
    if subsample:
        cb, cr = (
            np.asarray(
                Image.fromarray(c).resize(
                    (img.width // 2, img.height // 2), Image.Resampling.BOX
                )
            )
            for c in (cb, cr)
        )
    return luma, cb, cr


def to_rgb(p):
    y = (p[0].astype(np.float32) - 16) / 219
    cb = (p[1].astype(np.float32) - 128) / 224
    cr = (p[2].astype(np.float32) - 128) / 224
    r = y + 1.5748 * cr
    b = y + 1.8556 * cb
    g = (y - 0.2126 * r - 0.0722 * b) / 0.7152
    return Image.fromarray(
        np.uint8(np.clip(np.rint(np.stack([r, g, b], axis=-1) * 255), 0, 255))
    )
