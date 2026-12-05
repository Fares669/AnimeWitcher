"""Build the lossless, recorded before/after crops used by the unified player UI.

Use the same pinned upstream CuNNy/Anime4K bundles as run.py. Not a player
benchmark: captures use the same bundled still as the legacy Anime4K preview.
"""

import argparse
import hashlib
import json
from pathlib import Path
import tempfile

import numpy as np
from PIL import Image

from fixture import planes
from run import BASE, ROOT, UPSTREAM, load_shader, render


SOFT = ("veryfast", "faster", "fast", "4x12", "4x16")
PRESETS = ("ultraPerformance", "performance", "balanced", "quality", "ultraQuality")
DS = ("faster", "fast", "2x12", "4x12", "4x16")
RECEIPT = ROOT / "docs/cunny/benchmarks/preview-samples.json"
ASSETS = ROOT / "assets/images/upscaling"
SOURCE_ASSET = ROOT / "assets/images/anime4k_sample.jpg"
SIZE = 256
# Preserve the entire framing of the existing square Anime4K sample.
CROP = (0, 0, SIZE * 2, SIZE * 2)


def sha(data):
    return hashlib.sha256(data).hexdigest()


def writers(native):
    if native:
        yield "native-original", "off"
        for model in DS:
            yield f"native-ds-{model}", f"{model}/ds/fp32"
        return
    yield "original", "off"
    for family, models in (("soft", SOFT), ("ds", DS)):
        for model in models:
            yield f"{family}-{model}", f"{model}/{family}/fp32"
    for mode in ("a", "b", "c", "aa", "bb", "ca"):
        for q in ("s", "m", "l", "vl", "ul"):
            yield f"anime4k-{mode}-{q}", f"anime4k-{mode}-{q}"


def build(args):
    ASSETS.mkdir(parents=True, exist_ok=True)
    with Image.open(SOURCE_ASSET) as sample:
        if sample.width != sample.height:
            raise ValueError("the existing Anime4K preview must remain square")
        preview = sample.convert("RGB").resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    src = b"".join(p.tobytes() for p in planes(preview, True))
    receipt = json.loads(RECEIPT.read_text()) if RECEIPT.exists() else {}
    receipt.update(
        base=BASE,
        upstream=UPSTREAM,
        input_yuv420_sha256=sha(src),
        source_asset=str(SOURCE_ASSET.relative_to(ROOT)),
        source_asset_sha256=sha(SOURCE_ASSET.read_bytes()),
        source=[SIZE, SIZE],
        upscale_output=[SIZE * 2, SIZE * 2],
        upscale_crop=list(CROP),
        native_output=[SIZE, SIZE],
        native_crop=[n // 2 for n in CROP],
    )
    rows = receipt.setdefault("renders", {})
    if args.section == "all":
        rows.clear()
    for native in (
        [False, True] if args.section == "all" else [args.section == "native"]
    ):
        w = h = SIZE if native else SIZE * 2
        box = tuple(n // 2 for n in CROP) if native else CROP
        with tempfile.TemporaryDirectory(prefix="cunny-preview-") as temp:
            path = Path(temp)
            (path / "input.raw").write_bytes(src)
            baseline = None
            # A and A+A, for example, resolve to the *same* chain at S. Reuse
            # only identical shader bytes; never copy a different filter's image.
            seen = {}
            for name, spec in writers(native):
                shader, _ = load_shader(spec, args)
                if native and shader:
                    preset = PRESETS[DS.index(spec.split("/")[0])]
                    shader = (
                        args.materialized / "ds-native" / f"{preset}.glsl"
                    ).read_bytes()
                    label = f"//!DESC CuNNy-{spec.split('/')[0]}-DS-out-native".encode()
                    if (
                        label not in shader
                        or b"//!WHEN OUTPUT.w LUMA.w / 1.3 >" in shader
                    ):
                        raise ValueError(
                            f"{preset} is not the native-size player materialization"
                        )
                signature = sha(shader)
                if signature not in seen:
                    stats = render(path, (SIZE, SIZE, w, h), 1, shader)
                    data = np.fromfile(path / "output.raw", dtype=np.uint8).reshape(
                        h, w, 4
                    )
                    img = Image.fromarray(np.ascontiguousarray(data[:, :, :3])).crop(
                        box
                    )
                    crop = sha(img.tobytes())
                    if baseline is None:
                        if shader or not img.getbbox():
                            raise ValueError("invalid unfiltered reference")
                        baseline = crop
                    elif crop == baseline:
                        raise ValueError(f"{name} produced precisely the off pixels")
                    seen[signature] = img, stats, crop
                img, stats, crop = seen[signature]
                target = ASSETS / (name + ".webp")
                img.save(target, "WEBP", lossless=True, method=6)
                with Image.open(target) as saved:
                    assert saved.convert("RGB").tobytes() == img.tobytes()
                rows[name] = dict(
                    rgb_sha256=crop,
                    webp_sha256=sha(target.read_bytes()),
                    shader_sha256=signature,
                    registered_passes=stats["registered_passes"],
                )
                RECEIPT.write_text(json.dumps(receipt, sort_keys=True, indent=2) + "\n")
                print(name, crop[:10], flush=True)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--upstream", type=Path, required=True)
    p.add_argument("--anime4k", type=Path, required=True)
    p.add_argument("--dart", default="dart")
    p.add_argument("--section", choices=["upscaled", "native", "all"], default="all")
    p.add_argument(
        "--materialized",
        type=Path,
        help="directory from the production shader exporter",
    )
    args = p.parse_args()
    if args.section != "upscaled" and not args.materialized:
        p.error(
            "--materialized is required for native-size DS; see docs/cunny/benchmarks/preview.md"
        )
    build(args)
