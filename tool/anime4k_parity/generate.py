#!/usr/bin/env python3
"""Regenerate compact RGB8 pixel oracles by executing the bundled GLSL with libmpv.

Linux: build tool/video_quality_bench/probe.c with the command in its header (EGL,
OpenGL and libmpv development packages). Run:
  python3 tool/anime4k_parity/generate.py /path/to/probe > /tmp/fixture.json
  cmp native/anime4k_metal/Anime4KMetalParityFixture.json /tmp/fixture.json

Reference: libmpv 0.40, Mesa llvmpipe 25.0.7, Lanczos3 scale/dscale/cscale (0.7 anti-ringing),
no dither/linear/sigmoid processing. No ML framework or Metal code is used.
"""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[2]
ARCHIVE = ROOT / "assets/anime4k-preview/Anime4K_v4.0.zip"
SHA256 = "139cd282086457c5adc79caf7b75b8b825091d71c9b54958c18745fea62d7ed7"
W, H = 20, 14
CLAMP = "Anime4K_Clamp_Highlights.glsl"
RESTORE_M = "Anime4K_Restore_CNN_M.glsl"
RESTORE_S = "Anime4K_Restore_CNN_S.glsl"
UPSCALE_S = "Anime4K_Upscale_CNN_x2_S.glsl"
DOWNSCALE = ["Anime4K_AutoDownscalePre_x2.glsl", "Anime4K_AutoDownscalePre_x4.glsl"]
# A designed overshoot, not a surrogate for the separate real CNN fixtures.
# Unequal channels and a varying 5x5 peak make both lost stats and early clamp observable.
LIFT = """//!DESC Parity-lift
//!HOOK MAIN
//!BIND MAIN
vec4 hook() {
    return MAIN_tex(MAIN_pos) + vec4(0.25, 0.25, 0.25, 0.0);
}
"""
CASES = [
    ("post-restore-highlight-witness", [CLAMP, "ParityLift.glsl"], W, H),
    ("restore-m-native", [CLAMP, RESTORE_M], W, H),
    ("restore-s-native", [CLAMP, RESTORE_S], W, H),
    ("restore-vl-native", [CLAMP, "Anime4K_Restore_CNN_VL.glsl"], W, H),
    ("restore-m-display-enlarge", [CLAMP, RESTORE_M], W*3//2, H*3//2),
    ("restore-m-display-reduce", [CLAMP, RESTORE_M], W//2, H//2),
    ("mode-a-s-twofold", [CLAMP, RESTORE_S, UPSCALE_S, *DOWNSCALE], W*2, H*2),
    ("mode-a-s-fractional", [CLAMP, RESTORE_S, UPSCALE_S, *DOWNSCALE], W*3//2, H*3//2),
]


def encode(data):
    return base64.b64encode(data).decode("ascii")


def pattern():
    pixels = bytearray()
    for y in range(H):
        for x in range(W):
            base = 40 + (x // 5) * 9 + (y // 4) * 7
            if (x + 2*y) % 17 < 2:
                base += 64
            if (x, y) in ((0, 0), (12, 4), (5, 10)):
                base = 205
            pixels.extend((base + 2*x, base + 2*y, base + (x + y) % 16))
    return bytes(pixels)


def check_witness(src, out):
    # Independent mathematical witness for the two separable statistics
    # passes: the maximum of the original 5×5 neighborhood (not just one
    # row) must bound the post-lift luminance at every pixel.
    luma = [sum(k*c for k, c in zip((.299, .587, .114), src[i:i+3]))
            for i in range(0, len(src), 3)]

    def simulate(vertical_radius):
        values = bytearray()
        for y in range(H):
            for x in range(W):
                i = y*W+x
                peak = max(luma[min(H-1, max(0, y+dy))*W + min(W-1, max(0, x+dx))]
                           for dy in range(-vertical_radius, vertical_radius+1)
                           for dx in range(-2, 3))
                lift = min(255*.25, peak-luma[i])
                values.extend(min(255, max(0, round(c+lift))) for c in src[3*i:3*i+3])
        return values

    assert max(abs(a-b) for a,b in zip(simulate(2), out)) <= 1
    # Guard against a degenerate input. Both intentionally wrong paths
    # must differ by more than eight RGB8 levels on many components.
    early = bytes(min(255, c+64) for c in src)
    for wrong in (simulate(0), early):
        assert sum(abs(a-b) > 8 for a,b in zip(wrong, out)) > len(out)//8


def capture(probe, work, shaders, width, height):
    dest = work / "out.ppm"
    p = subprocess.run(
        [probe, work / "pattern.mkv", ":".join(str(work / s) for s in shaders),
         str(width), str(height), "capture", dest],
        text=True, capture_output=True,
        env={**os.environ, "LIBGL_ALWAYS_SOFTWARE": "1", "EGL_PLATFORM": "surfaceless",
             "AW_PROBE_SCALE":"lanczos", "AW_PROBE_DSCALE":"lanczos", "AW_PROBE_CSCALE":"lanczos",
             "AW_PROBE_RADIUS":"3", "AW_PROBE_RING":"0.7", "AW_PROBE_LINEAR_UP":"no",
             "AW_PROBE_LINEAR_DOWN":"no", "AW_PROBE_CORRECT_DOWN":"yes", "AW_PROBE_SIGMOID":"no"},
        timeout=100)
    if p.returncode:
        raise RuntimeError(f"probe returned {p.returncode}: {p.stderr}\n{p.stdout[-2000:]}")
    for option in ("scale", "dscale", "cscale"):
        assert f"option,{option},lanczos" in p.stdout, f"build the current probe: missing {option} readback"
    assert "repeat,max=0,mae=0.000000" in p.stdout, p.stdout
    header = f"P6\n{width} {height}\n255\n".encode()
    ppm = dest.read_bytes()
    assert ppm.startswith(header) and len(ppm) == len(header) + 3*width*height
    raw = ppm[len(header):]
    rows = [raw[i:i+3*width] for i in range(0, len(raw), 3*width)]
    return b"".join(reversed(rows)), p.stdout


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    probe = Path(sys.argv[1]).resolve()
    src = pattern()
    assert hashlib.sha256(ARCHIVE.read_bytes()).hexdigest() == SHA256
    result = {"sourceWidth": W, "sourceHeight": H, "inputRGB": encode(src),
              "archiveSHA256": SHA256, "inlineShaders": {"ParityLift.glsl": LIFT},
              "cases": []}
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        with zipfile.ZipFile(ARCHIVE) as z:
            for name in {f for _, chain, _, _ in CASES for f in chain if f != "ParityLift.glsl"}:
                (work / name).write_bytes(z.read(name))
        # Metal specializes the two pure-geometry passes; mpv receives
        # their portable equivalents under the same logical names.
        for n in (2, 4):
            (work / f"Anime4K_AutoDownscalePre_x{n}.glsl").write_bytes(
                (ROOT / f"assets/video_scalers/AutoPre-x{n}.glsl").read_bytes())
        (work / "ParityLift.glsl").write_text(LIFT)
        # Exact RGB source: an FFV1 lossless BGR0 frame, no YUV/chroma conversion.
        subprocess.run(["ffmpeg", "-v", "error", "-f", "rawvideo", "-pixel_format", "rgb24",
                        "-video_size", f"{W}x{H}", "-framerate", "24", "-i", "-",
                        "-frames:v", "24", "-c:v", "ffv1", "-threads", "1",
                        "-pix_fmt", "bgr0", "-color_range", "pc", "-colorspace", "rgb",
                        str(work / "pattern.mkv")], input=src*24, check=True)
        off, _ = capture(probe, work, [], W, H)
        assert off == src, "Off control must be bit-exact (including RGB order and orientation)"
        for name, chain, width, height in CASES:
            out, log = capture(probe, work, chain, width, height)
            # Get pass execution order from mpv's trace, not from shader text.
            labels = [l.split("pass 'user shader: ", 1)[1].split(" (rgb)'",1)[0]
                      for l in log.splitlines() if l.startswith("pass 'user shader: ")]
            assert any("Compute-Statistics" in l for l in labels)
            clamp = next(i for i, l in enumerate(labels) if "De-Ring-Clamp" in l)
            main = "Parity-lift" if "witness" in name else "Restore-CNN"
            assert any(main in l for l in labels[:clamp]), (name, labels)
            if UPSCALE_S in chain and width > W:
                assert any("Depth-to-Space" in l for l in labels[:clamp])
            if "fractional" in name:
                assert all(any(f"AW-Lanczos3-AutoPre-x2-{axis}" in l for l in labels[:clamp]) for axis in ("V","H")), labels
            if "witness" in name:
                check_witness(src, out)
            result["cases"].append({"name": name, "shaderFiles": chain, "width": width,
                                    "height": height, "expectedRGB": encode(out)})
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
