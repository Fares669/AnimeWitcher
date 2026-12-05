"""Lossless 1:1 inspection collage of the four committed crops (no AI imagery)."""

import argparse
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont


def make(images, out):
    base = Image.new("RGB", (1088, 362), "#18242d")
    draw = ImageDraw.Draw(base)
    title = ImageFont.load_default(size=20)
    label = ImageFont.load_default(size=15)
    small = ImageFont.load_default(size=12)
    draw.text(
        (20, 12), "AnimeWitcher  |  Same frame, four views", font=title, fill="#f1f3eb"
    )
    draw.text(
        (20, 41),
        "854 x 480 to 1280 x 720  /  256 px unresized crop  /  software Vulkan, SDR",
        font=small,
        fill="#c0d0ce",
    )
    items = [
        ("reference.png", "Original high-resolution reference"),
        ("off.png", "Off  /  Spline36"),
        ("anime4k.png", "Anime4K  /  optimized A/S"),
        ("cunny.png", "CuNNy  /  veryfast SOFT"),
    ]
    for i, (name, caption) in enumerate(items):
        with Image.open(images / name) as im:
            if im.size != (256, 256):
                raise ValueError(name)
            x = 16 + i * 266
            base.paste(im, (x, 69))
            draw.text((x, 334), caption, font=label, fill="#f1f3eb")
    base.save(out, optimize=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("images", type=Path)
    p.add_argument("output", type=Path)
    a = p.parse_args()
    make(a.images, a.output)
