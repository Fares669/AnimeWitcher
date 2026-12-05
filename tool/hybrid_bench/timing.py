"""Interleaved trials of real moving footage; all numeric times are host wall ms."""
import argparse
import hashlib
import json
import random
import subprocess
from pathlib import Path

PRESETS = ("ultraPerformance", "performance", "balanced", "quality", "ultraQuality")
SMALL = ["off", "restore"] + [
    f"{family}-{preset}" for family in ("nvl", "hybrid") for preset in PRESETS
]
NATIVE = ["off", "restore", "hybrid-native"]


def shader(root, arm):
    name = {
        "off": None,
        "restore": "Restore.glsl",
        "hybrid-native": "hybrid-native.glsl",
    }.get(arm, f"{arm}-bt.709-limited.glsl" if arm.startswith("hybrid-") else f"{arm}.glsl")
    return root / name if name else None


def digest(path):
    if path is None:
        return None
    with path.open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def run(probe, shader_dir, small, native, output):
    args = list()
    for trial in (1, 2, 3):
        arms = [("480-720", small, 1280, 720, a) for a in SMALL]
        arms.extend(("1080-native", native, 1920, 1080, a) for a in NATIVE)
        random.Random(4200 + trial).shuffle(arms)
        args.extend((trial, *arm) for arm in arms)
    data = {
        "source_sha256": {"480-720": digest(small), "1080-native": digest(native)},
        "shader_sha256": {a: digest(shader(shader_dir, a)) for a in set(SMALL + NATIVE)},
        "runs": [],
    }
    for trial, case, source, w, h, arm in args:
        file = shader(shader_dir, arm)
        p = subprocess.run(
            [probe, source, file or "", str(w), str(h), "timing", "-"],
            capture_output=True, text=True, timeout=100, check=True,
        )
        lines = [line.split(",") for line in p.stdout.splitlines()]
        samples = [v for v in lines if v[0] == "frame"]
        assert [int(r[1]) for r in samples] == list(range(1, 13)), p.stdout
        (summary,) = [row for row in lines if row[0] == "summary"]
        (size,) = [row for row in lines if row[0] == "decoded"]
        assert list(map(int, size[1:])) == ([854, 480] if case == "480-720" else [1920, 1080])
        data.setdefault("renderer", p.stderr.splitlines()[0])
        data["runs"].append({
            "trial": trial, "case": case, "arm": arm, "render_ms": [float(f[2]) for f in samples],
            "completion_gap_ms": [float(f[3]) for f in samples], "window_wall_ms": float(summary[1]),
            "window_process_cpu_ms": float(summary[2]), "peak_rss_kib": int(summary[3]),
            "vo_drop_delta": int(summary[4]), "decoder_drop_delta": int(summary[5]),
        })
        tmp = output.with_suffix(".partial")
        tmp.write_text(json.dumps(data, separators=(",", ":"), sort_keys=True) + "\n")
        print(trial, case, arm, f"{float(summary[1])/12:.1f} ms/gap", flush=True)
    tmp.replace(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("probe", "shader-dir", "small", "native", "output"):
        parser.add_argument("--" + name, type=Path, required=True)
    run(**vars(parser.parse_args()))
