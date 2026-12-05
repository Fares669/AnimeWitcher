#!/usr/bin/env python3
"""Real libmpv EGL rendering of the application's SOFT, DS, and NVL shaders.

No network, GPU-speed claim, screenshots or simulated FBO size. The temporary
export is from the production Dart materializer, not a second GLSL translator.
"""

import argparse
from hashlib import sha256
from pathlib import Path
import re
import subprocess as sp
import tempfile

ROOT = Path(__file__).resolve().parents[2]
PRESETS = ("ultraPerformance", "performance", "balanced", "quality", "ultraQuality")
SOFT = ("veryfast", "faster", "fast", "4x12", "4x16")
DS = ("faster", "fast", "2x12", "4x12", "4x16")
# Independent graph witness from the official checkpoints. Do not copy
# //!DESC lines out of the selected shader as the expectation: a mislabeled
# path could otherwise silently map two presets to the same graph.
NVL = (
    ("veryfast", (1, 8, 8, 4, 4)),
    ("faster", (1, 8, 8, 8, 4)),
    ("fast", (1, 12, 12, 8, 4)),
    ("4x12", (3, 12, 12, 12, 12, 12, 12)),
    ("4x16", (3, 16, 16, 16, 16, 16, 12)),
)
SHARPNESS = {
    "light": (0.30, 0.025),
    "medium": (0.55, 0.04),
    "strong": (0.85, 0.06),
    "veryStrong": (1.20, 0.085),
}


def compile_smoke(d):
    flags = sp.check_output(
        ["pkg-config", "--cflags", "--libs", "mpv", "egl", "gl"], text=True
    ).split()
    binary = d / "smoke"
    sp.run(
        [
            "cc",
            "-Wall",
            "-Wextra",
            ROOT / "tool/cunny_mpv/libmpv_smoke.c",
            *flags,
            "-o",
            binary,
        ],
        check=True,
    )
    return binary


def fixture(d, size, gray=False, muted=False):
    w, h = size
    label = "gray" if gray else "muted" if muted else "color"
    video = d / f"{w}x{h}-{label}.mkv"
    vf = r"select=eq(n\,0)"
    if gray:
        # Limited contrast, constant neutral Cb/Cr. This avoids clipping
        # and RGB/chroma resampling obscuring the luma phase-average oracle.
        vf += ",geq=lum='96+20*sin(X*0.8)*cos(Y*0.55)+14*mod(floor(X/4)+floor(Y/3),2)':cb=128:cr=128"
    elif muted:
        # A non-neutral, unclipped SDR fixture for independent chroma parity.
        vf += (
            ",geq=lum='96+20*sin(X*0.8)*cos(Y*0.55)+14*mod(floor(X/4)+floor(Y/3),2)'"
            ":cb='115+6*sin(X*0.52)*cos(Y*0.43)':cr='140+4*cos(X*0.31+Y*0.66)'"
        )
    vf += ",loop=loop=-1:size=1:start=0,setpts=N/(24*TB)"
    sp.run(
        [
            "ffmpeg",
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            f"testsrc2=s={w}x{h}:r=24",
            "-vf",
            vf,
            "-t",
            "1.5",
            "-threads",
            "2",
            "-c:v",
            "ffv1",
            "-pix_fmt",
            "yuv420p",
            "-color_range",
            "tv",
            "-colorspace",
            "bt709",
            "-color_primaries",
            "bt709",
            "-color_trc",
            "bt709",
            str(video),
        ],
        check=True,
        timeout=40,
    )
    return video


def traced_stages(log, positive):
    return {
        label
        for label, timing in re.findall(
            r"pass 'user shader: (CuNNy-[\w-]+(?: : [\w-]+ \(\d+x\d+\))?)"
            r" \([^()]+\)': last (\d+)us",
            log,
        )
        if not positive or int(timing) > 0
    }


def required(stem, native=False, sharpness=None):
    depth = 4 if stem.split("-")[1] in ("4x12", "4x16") else 2
    route = "native" if native else "shuffle"
    return {
        f"{stem}-in",
        *(f"{stem}-conv{i}" for i in range(1, depth + 1)),
        f"{stem}-out-{route}{'-sharp-input' if sharpness else ''}",
        *([f"{stem}-sharp-{route}-{sharpness}"] if sharpness else []),
    }


def required_nvl(model, channels):
    names = ("in", *(f"conv{i}" for i in range(1, len(channels) - 2)), "out-shuffle")
    return {
        f"CuNNy-{model}-NVL : {name} ({a}x{b})"
        for name, a, b in zip(names, channels[:-1], channels[1:], strict=True)
    }


def capture(binary, d, video, shader, src, fbo, labels, *, forbid_untimed=False):
    out = d / "last.ppm"
    p = sp.run(
        [str(binary), str(video), str(shader or ""), *map(str, fbo), str(out)],
        capture_output=True,
        timeout=115,
    )
    err = p.stderr.decode(errors="replace")
    witness = f"decoded={src[0]}x{src[1]}, FBO={fbo[0]}x{fbo[1]},"
    if p.returncode or witness not in err:
        raise RuntimeError(
            f"render failure or unexpected source/target sizes: {err[-2000:]}"
        )
    stages = traced_stages(p.stdout.decode(), positive=not forbid_untimed)
    if stages != labels:
        raise RuntimeError(
            f"expected stages {labels}, got {stages}: {err}\n"
            f"last trace lines: {p.stdout.decode().splitlines()[-8:]}"
        )
    data = out.read_bytes().split(b"\n", 3)[-1]
    # Both the color bars and neutral sinusoid cover this same-aspect FBO.
    # A one-row sliver can have many levels: sample every 37th pixel to
    # reject partially black driver readback, not merely an all-black frame.
    probe = range(0, len(data) - 2, 3 * 37)
    visible = sum(max(data[i], data[i + 1], data[i + 2]) > 12 for i in probe)
    if (
        len(data) != fbo[0] * fbo[1] * 3
        or len(set(data)) < 16
        or visible < 0.9 * len(probe)
    ):
        raise RuntimeError("empty, flat, partial or truncated RGB readback")
    return data


def changed(before, after):
    changes = sum(a != b for a, b in zip(before, after))
    if not changes:
        raise RuntimeError("active timed stages, but RGB identical to control")
    return changes


def check_parity(up2, native, size):
    """Compare native RGB to an independently rendered ordinary DS 2x result.

    For unclipped neutral grayscale, a box average on encoded luma commutes
    with the fixed display transfer used here (no color management or HDR).
    Small rounding error is expected from the two RGBA8 framebuffer readbacks.
    """
    w, h = size
    worst = 0
    for y in range(h):
        for x in range(w):
            i = ((y * 2) * w * 2 + x * 2) * 3
            j = (y * w + x) * 3
            for c in range(3):
                mean = sum(up2[k + c] for k in (i, i + 3, i + w * 6, i + w * 6 + 3)) / 4
                worst = max(worst, abs(native[j + c] - mean))
    if worst > 2:
        raise RuntimeError(
            f"native vs mean of upstream 2x phases: max RGB error {worst}"
        )
    return worst


def check_sharpness(original, sharpened, size, level):
    """Independent axial reference, in 8-bit RGB on our neutral SDR fixture."""
    w, h = size
    amount, limit = SHARPNESS[level]
    # LUMA is normalized video code value. Neutral limited-range BT.709 is
    # affine in the encoded output here: y=[16,235] maps to RGB=[0,255].
    cap = limit * 255 * (255 / 219)
    worst = 0
    for y in range(h):
        for x in range(w):
            i = (y * w + x) * 3
            pixels = (
                (max(y - 1, 0) * w + x) * 3,
                (min(y + 1, h - 1) * w + x) * 3,
                (y * w + max(x - 1, 0)) * 3,
                (y * w + min(x + 1, w - 1)) * 3,
            )
            for c in range(3):
                center = original[i + c]
                axial = [original[p + c] for p in pixels]
                lower, upper = min(center, *axial), max(center, *axial)
                correction = amount * (center - sum(axial) / 4)
                expected = min(upper, max(lower, center + min(cap, max(-cap, correction))))
                observed = sharpened[i + c]
                worst = max(worst, abs(expected - observed))
                if observed < lower - 1 or observed > upper + 1:
                    raise RuntimeError(f"{level} introduced a new local extremum")
    if worst > 2:
        raise RuntimeError(f"{level} vs bounded unsharp oracle: max RGB error {worst}")
    return worst


def check_unchanged_chroma(original, sharpened):
    changed(original, sharpened)
    worst = 0
    for i in range(0, len(original), 3):
        deltas = [sharpened[i + c] - original[i + c] for c in range(3)]
        worst = max(worst, max(deltas) - min(deltas))
    if worst > 2:
        raise RuntimeError(f"sharpening shifted the chroma: max RGB delta spread {worst}")
    return worst


def check_nvl(binary, d, prepared):
    size = (64, 48)
    video = fixture(d, size)
    full, fractional, below = (128, 96), (96, 72), (80, 60)
    targets = (full, fractional, below, size)

    def render(path, target, stages=()):
        return capture(
            binary, d, video, path, size, target, set(stages), forbid_untimed=not stages
        )

    baseline = {target: render(None, target) for target in targets}
    fingerprints = set()
    for preset, (model, channels) in zip(PRESETS, NVL, strict=True):
        path = prepared / "nvl" / f"{preset}.glsl"
        stages = required_nvl(model, channels)
        output = render(path, full, stages)
        count = changed(baseline[full], output)
        fingerprint = sha256(output).hexdigest()
        if fingerprint in fingerprints:
            raise RuntimeError(f"{preset} rendered the same 2x bytes as another preset")
        fingerprints.add(fingerprint)
        changed(baseline[fractional], render(path, fractional, stages))
        for target in (size, below):
            output = render(path, target)
            # Registering a dormant MAIN hook can change GL's combine path
            # rounding; do not mistake a one-code-value variation for an
            # active network. Positive stage evidence must still be empty.
            error = max(abs(a - b) for a, b in zip(baseline[target], output))
            if error > 1:
                raise RuntimeError(f"{preset} bypass at {target} differs by {error}/255")
        print(
            f"CuNNy2 {model}: {len(stages)} timed "
            f"{'RGB' if channels[0] == 3 else 'luma'} stages at 2x/1.5x; "
            f"{count}/{len(baseline[full])} changed channels at 2x; "
            "1x/1.25x bypass confirmed"
        )


def check(binary, d, prepared, full_hd):
    small, large = (64, 48), (128, 96)
    fixture1 = fixture(d, small)

    def render(path, target, stages):
        return capture(binary, d, fixture1, path, small, target, stages)

    base2 = render(None, large, set())
    base1 = render(None, small, set())
    for i, p in enumerate(PRESETS):
        soft = prepared / "soft" / f"{p}.glsl"
        ds = prepared / "ds" / f"{p}.glsl"
        native = prepared / "ds-native" / f"{p}.glsl"
        a, b = f"CuNNy-{SOFT[i]}-SOFT", f"CuNNy-{DS[i]}-DS"
        # Standard assets stay conditional even for DS. Native resolution is
        # a separately selected plan; an old 2x trace cannot admit it.
        for shader, stem in ((soft, a), (ds, b)):
            changed(base2, render(shader, large, required(stem)))
        n = render(native, small, required(b, True))
        print(
            f"{b}: 1x {changed(base1, n)} of {len(base1)} channels differ vs Off; "
            f"2x {a} and {b} confirmed"
        )
    for mode in ("soft", "ds", *(f"ds-{level}" for level in SHARPNESS)):
        if base1 != render(prepared / mode / "ultraPerformance.glsl", small, set()):
            raise RuntimeError(f"{mode} conditional 2x unexpectedly changed a 1x frame")
    down = (48, 36)
    changed(
        render(None, down, set()),
        render(
            prepared / "ds-native/ultraPerformance.glsl",
            down,
            required("CuNNy-faster-DS", True),
        ),
    )
    print("0.75x FBO: native DS executed; output differs from Off")

    gray = fixture(d, small, gray=True)
    for i, p in enumerate(PRESETS):
        stem = f"CuNNy-{DS[i]}-DS"
        full = capture(
            binary, d, gray, prepared / "ds" / f"{p}.glsl", small, large, required(stem)
        )
        one = capture(
            binary,
            d,
            gray,
            prepared / "ds-native" / f"{p}.glsl",
            small,
            small,
            required(stem, True),
        )
        print(
            f"{stem}: max 1x error vs 2x phase mean = {check_parity(full, one, small)}/255"
        )
        for mode, is_native, original, target in (
            ("ds", False, full, large),
            ("ds-native", True, one, small),
        ):
            prev_magnitude = 0
            for level in SHARPNESS:
                output = capture(
                    binary,
                    d,
                    gray,
                    prepared / f"{mode}-{level}" / f"{p}.glsl",
                    small,
                    target,
                    required(stem, is_native, level),
                )
                count = changed(original, output)
                error = check_sharpness(original, output, target, level)
                magnitude = sum(abs(a - b) for a, b in zip(original, output))
                if magnitude <= prev_magnitude:
                    raise RuntimeError(f"{level} is not visibly stronger than the previous level")
                prev_magnitude = magnitude
                print(
                    f"{stem}/{mode}/{level}: {count} changed RGB channels, "
                    f"max error vs bounded oracle = {error:.3f}/255"
                )

    muted = fixture(d, small, muted=True)
    stem = "CuNNy-faster-DS"
    muted_base = capture(
        binary, d, muted, prepared / "ds-native/ultraPerformance.glsl",
        small, small, required(stem, True),
    )
    muted_sharp = capture(
        binary, d, muted, prepared / "ds-native-veryStrong/ultraPerformance.glsl",
        small, small, required(stem, True, "veryStrong"),
    )
    print(f"Non-neutral SDR: RGB delta spread ≤ {check_unchanged_chroma(muted_base, muted_sharp)}/255")

    if full_hd:
        size = (1920, 1080)
        hd = fixture(d, size)
        base = capture(binary, d, hd, None, size, size, set())
        native = capture(
            binary,
            d,
            hd,
            prepared / "ds-native/ultraPerformance.glsl",
            size,
            size,
            required("CuNNy-faster-DS", True),
        )
        print(
            f"1080p→1080p (unscaled FBO): {changed(base, native)}/{len(base)} channels differ; "
            f"Off={sha256(base).hexdigest()}, DS={sha256(native).hexdigest()}"
        )
        for level in SHARPNESS:
            sharp = capture(
                binary,
                d,
                hd,
                prepared / f"ds-native-{level}/ultraPerformance.glsl",
                size,
                size,
                required("CuNNy-faster-DS", True, level),
            )
            print(
                f"1080p→1080p DS {level}: {changed(native, sharp)}/{len(native)} channels "
                f"differ vs original DS; SHA-256={sha256(sharp).hexdigest()}"
            )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--binary", type=Path, help="already built libmpv_smoke executable"
    )
    parser.add_argument(
        "--prepared-dir", type=Path, help="output of export_shaders_test.dart"
    )
    parser.add_argument("--flutter", default="flutter")
    parser.add_argument(
        "--quick", action="store_true", help="omit only the full-size 1080p test"
    )
    parser.add_argument(
        "--nvl-only", action="store_true", help="render only the five NVL presets"
    )
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as work:
        d = Path(work)
        prepared = args.prepared_dir
        if not prepared:
            prepared = d / "export"
            prepared.mkdir()
            sp.run(
                [
                    args.flutter,
                    "test",
                    "--no-pub",
                    f"--dart-define=CUNNY_TEST_EXPORT={prepared}",
                    "tool/cunny_mpv/export_shaders_test.dart",
                ],
                cwd=ROOT,
                check=True,
            )
        binary = args.binary or compile_smoke(d)
        check_nvl(binary, d, prepared)
        if not args.nvl_only:
            check(binary, d, prepared, not args.quick)


if __name__ == "__main__":
    main()
