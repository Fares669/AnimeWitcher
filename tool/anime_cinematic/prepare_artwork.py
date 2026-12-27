"""Prepare public artwork for the Black Clover UI preview (not app assets).

The app renders these as isolated image-cache fixtures, never as live downloads
from the test. Keep URLs pinned so a service response cannot introduce a new
network target. Record any substitute in the artifact manifest.
"""

import hashlib
import io
import json
import random
import sys
import urllib.error
import urllib.request
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps


ANILIST = "https://s4.anilist.co/file/anilistcdn"
TVDB = "https://artworks.thetvdb.com/banners"
MAX_BYTES = 5 * 1024 * 1024
Image.MAX_IMAGE_PIXELS = 12_000_000
ARTWORK = {
    "banner": (
        (1920, 1080),
        (
            f"{TVDB}/series/331753/backgrounds/5f28da5d508c9.jpg",
            f"{ANILIST}/media/anime/banner/97940-1URQdQ4U1a0b.jpg",
        ),
    ),
    "poster": (
        (680, 1000),
        (
            f"{TVDB}/v4/series/331753/posters/60f9d40c43dbc.jpg",
            f"{ANILIST}/media/anime/cover/large/bx97940-fyh8o7gNbha0.png",
        ),
    ),
    # Keep the orientation assets separate so the fixture really exercises
    # a portrait AniList cover and a distinct AniList wide fallback.
    "anilist-portrait": (
        (460, 650),
        (f"{ANILIST}/media/anime/cover/large/bx97940-fyh8o7gNbha0.png",),
    ),
    "anilist-banner": (
        (1900, 400),
        (f"{ANILIST}/media/anime/banner/97940-1URQdQ4U1a0b.jpg",),
    ),
    "logo": (
        (800, 310),
        (
            f"{TVDB}/v4/series/331753/clearlogo/611c1ac05c2f2.png",
            "https://taizen.moe/i/a/97940/logo?v=018522f9",
        ),
    ),
    **{
        f"episode-{i}": (
            (400, 225),
            (f"{TVDB}/episodes/331753/{tvdb_id}.jpg",),
        )
        for i, tvdb_id in enumerate(
            (6279071, 6279072, 6279073, 6279074, 6279075, 6319767, 6319768, 6319769),
            start=1,
        )
    },
    "asta": (
        (230, 330),
        (f"{ANILIST}/character/large/b123285-tKijiuQErDS0.png",),
    ),
    "yuno": (
        (230, 330),
        (f"{ANILIST}/character/large/b123284-w6kIFYnTclMd.png",),
    ),
    "noelle": (
        (230, 330),
        (f"{ANILIST}/character/large/b123283-7nJHtKha0LSm.png",),
    ),
    "film": (
        (230, 330),
        (f"{ANILIST}/media/anime/cover/medium/bx131680-gjs8mMQPmkOQ.png",),
    ),
    "sequel": (
        (230, 330),
        (f"{ANILIST}/media/anime/cover/medium/bx195604-tSZcfKbVqSEG.jpg",),
    ),
    "spinoff": (
        (230, 330),
        (f"{ANILIST}/media/anime/cover/medium/bx110318-woH5gOEK638l.jpg",),
    ),
}


class NoRedirect(urllib.request.HTTPRedirectHandler):
    """A moved asset should fall back, not make a request to a different URL."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


OPENER = urllib.request.build_opener(NoRedirect)


def fetch(url, *, alpha):
    request = urllib.request.Request(
        url, headers={"User-Agent": "AnimeWitcher-CI-preview/1.0"}
    )
    with OPENER.open(request, timeout=15) as response:
        if not response.headers.get_content_type().startswith("image/"):
            raise ValueError("response is not an image")
        body = response.read(MAX_BYTES + 1)
    if len(body) > MAX_BYTES:
        raise ValueError("image exceeds download budget")
    with Image.open(io.BytesIO(body)) as source:
        if source.format not in {"JPEG", "PNG", "WEBP"}:
            raise ValueError("unexpected image format")
        image = ImageOps.exif_transpose(source).convert("RGBA" if alpha else "RGB")
    if min(image.size) < 32:
        raise ValueError("asset dimensions too small")
    if alpha:
        min_a, max_a = image.getchannel("A").getextrema()
        if min_a != 0 or max_a < 128:
            raise ValueError("logo has no useful transparency")
    image.thumbnail((1920, 1280), Image.Resampling.LANCZOS)
    return image


def substitute(name, size):
    """Deterministic non-anime art if a provider is unavailable."""
    w, h = size
    if name == "logo":
        pic = Image.new("RGBA", size)
        pen = ImageDraw.Draw(pic)
        font = ImageFont.truetype(
            "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf", 64
        )
        pen.multiline_text(
            (w / 2, h / 2),
            "BLACK CLOVER\nPreview title",
            font=font,
            fill=(255, 238, 209, 255),
            stroke_fill=(15, 17, 24, 255),
            stroke_width=4,
            anchor="mm",
            align="center",
            spacing=8,
        )
        return pic

    rng = random.Random(name)
    pic = Image.new("RGB", size, (24, 18, 34))
    pen = ImageDraw.Draw(pic)
    for y in range(h):
        t = y / h
        pen.line((0, y, w, y), (int(108 - 88 * t), int(54 - 34 * t), int(114 - 89 * t)))
    pen.ellipse(
        (w * 0.5, h * 0.13, w * 0.82, h * 0.13 + w * 0.32),
        fill=(183, 120, 109),
    )
    for y, color in ((0.57, (64, 39, 63)), (0.72, (44, 32, 54)), (0.85, (25, 27, 43))):
        ridge = [(i * w / 8, (y - rng.random() * 0.24) * h) for i in range(9)]
        pen.polygon([*ridge, (w, h), (0, h)], fill=color)
    return pic


def main():
    output = Path(sys.argv[1])
    output.mkdir(parents=True, exist_ok=True)
    manifest = {}

    for name, (size, urls) in ARTWORK.items():
        image = None
        origin = "generic fixture fallback"
        for url in urls:
            try:
                image = fetch(url, alpha=name == "logo")
            except (
                OSError,
                ValueError,
                urllib.error.URLError,
                Image.DecompressionBombError,
            ) as exc:
                print(f"{name}: {url} failed validation ({exc})", file=sys.stderr)
            else:
                origin = url
                break
        if image is None:
            image = substitute(name, size)
        path = output / f"{name}.png"
        image.save(path)
        manifest[name] = {
            "source": origin,
            "width": image.width,
            "height": image.height,
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        }
        print(f"{name}: {image.width}×{image.height} · {origin}", flush=True)
    (output / "artwork-sources.json").write_text(
        json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )


if __name__ == "__main__":
    main()
