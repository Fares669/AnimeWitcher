#!/usr/bin/env python3
"""Independent SDR chart: run actual reference GLSL on Linux FFmpeg/libplacebo Vulkan.

No footage, network, GPU timing or Apple device required. Fixes YCbCr BT.709,
limited range, chroma siting, scaler, source and destination; toggles only the
transfer domain and hooks. Only one variable differs within each comparison.
Needs ffmpeg with Vulkan/libplacebo and NumPy. Specify VK_DRIVER_FILES for a
software-only test. Output is JSON, including signed luma differences in code
values, not perceptual scores. Panel interiors isolate global shift from filters'
legitimate behavior on real edges. No interpolation used to compare arms.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess as sp
import tempfile
import zipfile

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = ROOT / "assets/anime4k-preview/Anime4K_v4.0.zip"
SHA = "139cd282086457c5adc79caf7b75b8b825091d71c9b54958c18745fea62d7ed7"
W, H = 192, 128


def chart():
    # Limited-range bars, neutral and chromatic, with dark hair-line motifs
    # only in the lower half. Flat regions are at least 16 source pixels wide.
    bars = np.array([21, 33, 54, 80, 107, 134, 153, 171, 190, 204, 219, 231])
    y = np.broadcast_to(np.repeat(bars, 16), (H, W)).copy()
    yy, xx = np.mgrid[:H, :W]
    lines = (yy > H // 2 + 5) & (((xx + yy) % 29 < 2) | ((xx - yy) % 41 == 0))
    y[lines] = np.maximum(16, y[lines] - 33)
    u = np.full((H // 2, W // 2), 128)
    v = u.copy()
    u[H // 4:, :W // 4], v[H // 4:, :W // 4] = 146, 111
    return b"".join(x.astype("u1").tobytes() for x in (y, u, v))


def render(work, inp, w, h, domain, name):
    linear, sigmoid = {"encoded": (0, 0), "linear": (1, 0), "sigmoid": (1, 1)}[domain]
    vf = (
        f"format=yuv420p,hwupload,libplacebo=w={w}:h={h}:format=yuv420p:"
        "upscaler=lanczos:downscaler=hermite:normalize_sar=0:deband=0:"
        "dithering=none:peak_detect=0:"
        f"disable_linear={1-linear}:sigmoid={sigmoid}"
    )
    if name != "off":
        vf += f":custom_shader_path={name}.glsl"
    vf += ",hwdownload,format=yuv420p"
    cmd = ["ffmpeg", "-v", "error", "-nostdin", "-init_hw_device", "vulkan=v:0",
           "-filter_hw_device", "v", "-threads", "1", "-filter_threads", "1",
           "-f", "rawvideo", "-pixel_format", "yuv420p", "-video_size", f"{W}x{H}",
           "-color_range", "tv", "-colorspace", "bt709", "-color_primaries", "bt709",
           "-color_trc", "bt709", "-chroma_sample_location", "left", "-i", "pipe:0",
           "-vf", vf, "-frames:v", "1", "-pix_fmt", "yuv420p", "-threads", "1",
           "-f", "rawvideo", "pipe:1"]
    output = sp.run(cmd, input=inp, cwd=work, capture_output=True, timeout=60)
    if output.returncode:
        raise RuntimeError(output.stderr.decode())
    assert len(output.stdout) == w*h*3//2
    return np.frombuffer(output.stdout[:w*h], "u1").reshape(h, w).astype("i2")


def metrics(result, control, w, h):
    # Signed difference for the SAME domain/scale and same remaining shader.
    d = result - control
    row = h // 4
    flat = [int(d[row, int((i + .5)*w/12)]) for i in range(12)]
    return {"bar_Y_delta": flat, "whole_mean_Y_delta": round(float(d.mean()), 4),
            "whole_max_abs_Y_delta": int(abs(d).max())}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    assert hashlib.sha256(ARCHIVE.read_bytes()).hexdigest() == SHA
    inp = chart()
    result = {"source_sha256": hashlib.sha256(inp).hexdigest(),
              "input": f"{W}x{H} limited YUV420P BT.709, chroma left",
              "ffmpeg": sp.check_output(["ffmpeg", "-version"], text=True).splitlines()[0],
              "case_notes": "All deltas in limited luma code values. Native1x, 1.5x up, half down. libplacebo enables linear light for downsampling or sigmoid up; not for upscale with sigmoid off just by setting disable_linear=0.",
              "rows": []}
    with tempfile.TemporaryDirectory() as d:
        wd = Path(d)
        with zipfile.ZipFile(ARCHIVE) as archive:
            clamp = archive.read("Anime4K_Clamp_Highlights.glsl")
            restore = archive.read("Anime4K_Restore_CNN_M.glsl")
        # Domain witness: same statistics, coefficients and R'G'B' math, but
        # run the final comparison in encoded MAIN after Restore. This is a
        # diagnostic shader, NEVER a replacement for the shipped weights.
        stats, final = clamp.rsplit(b"//!DESC Anime4K-v4.0-De-Ring-Clamp", 1)
        final = b"//!DESC domain-control" + final.replace(b"//!HOOK PREKERNEL", b"//!HOOK MAIN")
        for name, shader in [("clamp",clamp), ("restore",restore),
                             ("both",clamp + b"\n" + restore),
                             ("same_domain", stats + b"\n" + final),
                             ("both_same_domain", stats + b"\n" + restore + b"\n" + final)]:
            (wd/f"{name}.glsl").write_bytes(shader)
        for (w,h) in [(W,H), (W*3//2,H*3//2), (W//2,H//2)]:
            for domain in ["encoded", "linear", "sigmoid"]:
                out = {n: render(wd,inp,w,h,domain,n) for n in ("off","clamp","restore","both","same_domain","both_same_domain")}
                result["rows"].append({"target":[w,h], "domain_policy":domain,
                         "post_vs_pre_transform_clamp":metrics(out["clamp"],out["same_domain"],w,h),
                         "post_vs_pre_transform_clamp_with_restore":metrics(out["both"],out["both_same_domain"],w,h),
                         "clamp_minus_off":metrics(out["clamp"],out["off"],w,h),
                         "clamp_restore_minus_restore":metrics(out["both"],out["restore"],w,h)})
    serialized = json.dumps(result, indent=2) + "\n"
    if args.out:
        args.out.write_text(serialized)
    else:
        print(serialized, end="")

if __name__ == "__main__":
    main()
