"""Measure registered, independently rendered RGB frames from a local SDR reference.
No downloading or redistribution: supply a legally available copy via --input.
"""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from PIL import Image

from fixture import planes
from run import BASE, UPSTREAM, load_shader, quality, render, sha


def get_frame(path, at, size, small=False):
    w, h = size
    cmd = [
        "ffmpeg",
        "-nostdin",
        "-v",
        "error",
        "-ss",
        f"{at:.3f}",
        "-threads",
        "1",
        "-i",
        str(path),
        "-map",
        "0:v:0",
        "-an",
        "-sn",
        "-frames:v",
        "1",
    ]
    if small:
        cmd += ["-vf", f"scale={w}:{h}:flags=area"]
    cmd += ["-threads", "1", "-pix_fmt", "rgb24", "-f", "rawvideo", "-"]
    b = subprocess.check_output(cmd)
    if len(b) != w * h * 3:
        raise ValueError(f"frame unavailable at {at}")
    return Image.frombytes("RGB", (w, h), b)


def film(args):
    with args.input.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    if digest != args.sha256:
        raise ValueError("input SHA mismatch")
    probe = json.loads(
        subprocess.check_output(
            [
                "ffprobe",
                "-v",
                "error",
                "-select_streams",
                "v:0",
                "-show_entries",
                "stream=width,height,codec_name,avg_frame_rate,color_space,color_transfer,color_range:format=duration",
                "-of",
                "json",
                str(args.input),
            ]
        )
    )
    stream = probe["streams"][0]
    size = (stream["width"], stream["height"])
    if stream.get("color_transfer") in {"smpte2084", "arib-std-b67"}:
        raise ValueError("SDR clips only")
    dur = float(probe["format"]["duration"])
    # For 2x, center-crop at most three edge pixels per dimension to accommodate even YUV420.
    w, h = (n // 4 * 4 for n in size)
    target = (w, h)
    if args.scale == "3:2":
        w, h = (n // 6 * 6 for n in size)
        target = (w, h)
        source = (w * 2 // 3, h * 2 // 3)
    else:
        source = (w // 2, h // 2)
    left = (size[0] - w) // 2
    top = (size[1] - h) // 2
    # Before model evaluation: choose the highest-change sample among fixed pairs
    # no greater than 25 code values average (large-cut screen, not proof of motion).
    candidates = []
    for i in range(1, 10):
        t = round(dur * i / 10, 3)
        step = 0.16
        a = np.array(get_frame(args.input, t, (96, 64), True), dtype=float)
        b = np.array(get_frame(args.input, t + step, (96, 64), True), dtype=float)
        delta = float(np.abs(b - a).mean())
        if 0.25 < delta <= 25:
            candidates.append((delta, t, t + step))
    if not candidates:
        raise ValueError("no eligible changing pair by predefined rule")
    d, p, q = max(candidates)
    times = [round(dur * q, 3) for q in (0.25, 0.5, 0.75)] + [p, round(q, 3)]
    frames = [
        get_frame(args.input, t, size).crop((left, top, left + w, top + h))
        for t in times
    ]
    refs = [planes(f, False)[0] for f in frames]
    source_bytes = []
    for f in frames:
        lr = f.resize(source, Image.Resampling.LANCZOS)
        source_bytes.append(b"".join(p.tobytes() for p in planes(lr, True)))
    data = {
        "input_sha256": digest,
        "baseline": BASE,
        "upstream": UPSTREAM,
        "clip": args.title,
        "probe": probe,
        "sampling": "three quartiles and largest absolute downsampled-pixel change among 9 decile pairs 160ms apart, capped at 25/255",
        "motion_probe_mae_rgb": round(d, 4),
        "timestamp_seconds": times,
        "target": target,
        "source": source,
        "center_crop_left_top": [left, top],
        "hr_rgb_sha256": [sha(f.tobytes()) for f in frames],
        "input_yuv420_sha256": [sha(f) for f in source_bytes],
        "models": {},
    }
    with tempfile.TemporaryDirectory(prefix="cunny-clip-") as tmp:
        tmp = Path(tmp)
        off = None
        for model in args.models.split(","):
            shader, blobs = load_shader(model, args)
            zs = []
            measure = []
            for i, b in enumerate(source_bytes):
                (tmp / "input.raw").write_bytes(b)
                proc = render(tmp, (*source, *target), 1, shader)
                raw = np.memmap(
                    tmp / "output.raw", mode="r", dtype=np.uint8, shape=(h, w, 4)
                )
                rgb = Image.fromarray(np.ascontiguousarray(raw[:, :, :3]))
                del raw
                y = planes(rgb, False)[0]
                zs.append(y)
                ps, ss = quality(y, refs[i])
                measure.append(
                    {
                        "psnr_y_db": ps,
                        "ssim_y": ss,
                        "rgb_sha256": sha(rgb.tobytes()),
                        "registered_passes": proc["registered_passes"],
                        "device": proc["device"],
                    }
                )
            if model == "off":
                off = [m["rgb_sha256"] for m in measure]
            elif not off or all(a == b["rgb_sha256"] for a, b in zip(off, measure)):
                raise RuntimeError("no demonstrated effect versus Off")
            e = (zs[-1].astype(np.int16) - zs[-2]) - (
                refs[-1].astype(np.int16) - refs[-2]
            )
            data["models"][model] = {
                "source_blobs": blobs,
                "per_frame": measure,
                "motion_pair_error_mae_y": round(float(np.abs(e).mean()), 4),
            }
            print(args.title, model, [m["psnr_y_db"] for m in measure], flush=True)
    args.output.write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for a in ("input", "upstream", "anime4k", "output"):
        p.add_argument("--" + a, type=Path, required=True)
    p.add_argument("--sha256", required=True)
    p.add_argument("--title", required=True)
    p.add_argument("--scale", choices=("3:2", "2:1"), default="3:2")
    p.add_argument(
        "--models", default="off,anime4k-a-s,veryfast/soft/auto,4x16/soft/auto"
    )
    p.add_argument("--dart", default="dart")
    film(p.parse_args())
