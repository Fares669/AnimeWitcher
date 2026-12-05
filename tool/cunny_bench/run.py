#!/usr/bin/env python3
"""Offline shader quality benchmark, not a media_kit/device power benchmark."""

import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import signal
import subprocess
import tempfile
import time

import numpy as np
from scipy.ndimage import gaussian_filter
from PIL import Image

from fixture import scene, low_source, planes


ROOT = Path(__file__).resolve().parents[2]
BASE = "0106fd2887ce6fea6eaa0cc97ec33f24f9a5a8a6"
UPSTREAM = "906031bb00c15dd6a6bbbaa21c0eb0b724ca8437"
CASES = {
    "480-720": (854, 480, 1280, 720),
    "480-1080": (854, 480, 1920, 1080),
    "720-1080": (1280, 720, 1920, 1080),
    "1080-1440": (1920, 1080, 2560, 1440),
    "1080-4k": (1920, 1080, 3840, 2160),
    "patch": (256, 144, 512, 288),
}
# Each consumes the same seed frames. 'pan' follows 'clean' with a camera shift.
SCENES = {
    "clean": ("clean", 0),
    "compressed": ("compressed", 0),
    "dark": ("dark", 0),
    "pan": ("clean", 9),
    "repeat": ("clean", 9),
}


def sha(b):
    return hashlib.sha256(b).hexdigest()


def quality(a, b):
    # SSIM as in Wang et al.: Gaussian 11x11, sigma 1.5, population covariance,
    # C1=(.01L)^2, C2=(.03L)^2. Ignore the five-pixel border; sum in float64.
    H, W = a.shape
    L = 219.0
    mse = 0.0
    ss = 0.0
    count = 0
    for start in range(0, H, 128):
        end = min(start + 128, H)
        x = a[start:end].astype(np.float64) - b[start:end]
        mse += np.square(x).sum()
    for start in range(5, H - 5, 128):
        end = min(start + 128, H - 5)
        x = a[start - 5 : end + 5].astype(np.float64) - 16
        y = b[start - 5 : end + 5].astype(np.float64) - 16
        sl = np.s_[5:-5, 5:-5]

        def filt(t):
            return gaussian_filter(t, 1.5, radius=5)[sl]

        mx, my = filt(x), filt(y)
        vx, vy = filt(x * x) - mx * mx, filt(y * y) - my * my
        cov = filt(x * y) - mx * my
        q = (
            (2 * mx * my + (0.01 * L) ** 2)
            * (2 * cov + (0.03 * L) ** 2)
            / ((mx * mx + my * my + (0.01 * L) ** 2) * (vx + vy + (0.03 * L) ** 2))
        )
        ss += q.sum()
        count += q.size
    mse /= H * W
    return (
        round(10 * math.log10(L * L / mse), 4) if mse else None,
        round(ss / count, 6),
    )


def load_shader(model, args):
    if model == "off":
        return b"", {}
    if model.startswith("anime4k-"):
        mode, quality_name = model.split("-")[1:]
        if mode == "solo":
            names = ["Anime4K_Upscale_CNN_x2_" + quality_name.upper() + ".glsl"]
        else:
            names = subprocess.check_output(
                [
                    args.dart,
                    str(ROOT / "tool/cunny_bench/chain.dart"),
                    str(args.anime4k),
                    mode,
                    quality_name,
                ],
                text=True,
            ).splitlines()
        inventory = (
            ROOT / "lib/features/player/data/anime4k_download.dart"
        ).read_text()
        chunks = []
        for name in names:
            blob = (args.anime4k / name).read_bytes()
            git_sha = hashlib.sha1(
                b"blob " + str(len(blob)).encode() + b"\0" + blob
            ).hexdigest()
            entry = re.search(
                re.escape("'" + name + "'")
                + r"\s*:\s*Anime4kExpectedShader\(\s*size:\s*(\d+),\s*gitBlobSha1:\s*'([a-f0-9]+)'",
                inventory,
            )
            if not entry or (int(entry[1]), entry[2]) != (len(blob), git_sha):
                raise ValueError(f"not the exact pinned Anime4K asset: {name}")
            chunks.append(blob)
        return b"\n".join(chunks), {n: sha(b) for n, b in zip(names, chunks)}
    model_name, family, precision = model.split("/")
    base = args.upstream / "mpv" / family
    p = base / (
        ("dp4a/" if precision == "dp4a" else "")
        + f"CuNNy-{model_name}-{family.upper()}"
        + ("-Q" if precision == "dp4a" else "")
        + ".glsl"
    )
    b = p.read_bytes()
    git_blob_id = subprocess.check_output(
        [
            "git",
            "-C",
            str(args.upstream),
            "rev-parse",
            UPSTREAM + ":" + str(p.relative_to(args.upstream)),
        ],
        text=True,
    ).strip()
    if (
        hashlib.sha1(b"blob " + str(len(b)).encode() + b"\0" + b).hexdigest()
        != git_blob_id
    ):
        raise ValueError(f"not the exact pinned CuNNy model: {p.name}")
    h = sha(b)
    if precision == "fp16":
        # Fail the shader instead of silently compiling its vec4 branch.
        b = b.replace(
            b"#extension GL_EXT_shader_explicit_arithmetic_types_float16 : enable",
            b"#extension GL_EXT_shader_explicit_arithmetic_types_float16 : require",
        )
        if b": require" not in b:
            raise ValueError("missing FP16 guard")
        # glslang can advertise an extension at compile time but hardware still must accept pipeline.
    elif precision == "fp32":
        b = b.replace(
            b"#ifdef GL_EXT_shader_explicit_arithmetic_types_float16", b"#if 0"
        )
    elif precision not in {"auto", "dp4a"}:
        raise ValueError(precision)
    return b, {str(p.relative_to(args.upstream)): h}


def render(wd, dims, frames, shader):
    sw, sh, w, h = dims
    (wd / "candidate.glsl").write_bytes(shader)
    vf = (
        f"pad=iw+32:ih+32:0:0,crop={sw}:{sh}:0:0,format=yuv420p,hwupload,libplacebo=w={w}:h={h}:format=rgb0:"
        "upscaler=spline36:downscaler=mitchell:dithering=none:normalize_sar=0"
        + (":custom_shader_path=candidate.glsl" if shader else "")
        + ",hwdownload,format=rgb0"
    )
    cmd = [
        "ffmpeg",
        "-hide_banner",
        "-nostdin",
        "-v",
        "repeat+verbose",
        "-y",
        "-init_hw_device",
        "vulkan=bench:0",
        "-filter_hw_device",
        "bench",
        "-threads",
        "1",
        "-filter_threads",
        "1",
        "-f",
        "rawvideo",
        "-pixel_format",
        "yuv420p",
        "-framerate",
        "24",
        "-video_size",
        f"{sw}x{sh}",
        "-color_range",
        "tv",
        "-colorspace",
        "bt709",
        "-color_primaries",
        "bt709",
        "-color_trc",
        "bt709",
        "-chroma_sample_location",
        "center",
        "-i",
        "input.raw",
        "-vf",
        vf,
        "-fps_mode",
        "passthrough",
        "-frames:v",
        str(frames),
        "-threads",
        "1",
        "-pix_fmt",
        "rgb0",
        "-f",
        "rawvideo",
        "output.raw",
    ]
    # rusage is for this exact subprocess; never count other parallel jobs.
    with (wd / "ffmpeg.log").open("w") as err:
        t = time.monotonic()
        p = subprocess.Popen(
            cmd, cwd=wd, stdout=subprocess.DEVNULL, stderr=err, start_new_session=True
        )
        try:
            _, st, usage = os.wait4(p.pid, 0)
        except BaseException:
            os.killpg(p.pid, signal.SIGTERM)
            p.wait()
            raise
        wall = time.monotonic() - t
        p.returncode = os.waitstatus_to_exitcode(st)
    log = (wd / "ffmpeg.log").read_text(errors="replace")
    bad = re.findall(
        r"^.*(?:\b(?:error:|failed to (?!create .*shader_cache)|failed (?:rendering|compiling|executing|creating|parsing|dispatching)|hook failed|unrecognized command|unknown expression|unrecognized (?:hook|parameter)|disabling shader)).*$",
        log,
        re.I | re.M,
    )
    expected = shader.count(b"//!DESC ")
    registered = log.count("Registering hook pass:")
    if p.returncode or bad or expected != registered:
        raise RuntimeError(
            f"exit={p.returncode}, passes={registered}/{expected}; "
            + ("; ".join(bad[:5]) or log[-700:])
        )
    if (wd / "output.raw").stat().st_size != w * h * 4 * frames:
        raise RuntimeError("wrong frame count/shape")
    return {
        "device": re.search(r"Device Name:\s*([^\n]+)", log)[1].strip(),
        "registered_passes": registered,
        "process_wall_s": round(wall, 4),
        "process_cpu_s": round(usage.ru_utime + usage.ru_stime, 4),
        "process_peak_rss_mib": round(usage.ru_maxrss / 1024, 2),
    }


def run(args):
    out = args.out
    out.mkdir(parents=True, exist_ok=True)
    if (
        subprocess.check_output(
            ["git", "-C", str(args.upstream), "rev-parse", "HEAD"], text=True
        ).strip()
        != UPSTREAM
    ):
        raise ValueError("wrong CuNNy upstream pin")
    for file in ("anime4k.dart", "anime4k_download.dart"):
        rel = "lib/features/player/data/" + file
        pinned = subprocess.check_output(
            ["git", "-C", str(ROOT), "show", BASE + ":" + rel]
        )
        if (ROOT / rel).read_bytes() != pinned:
            raise ValueError(
                "baseline resolver/manifest differs from benchmark pin: " + rel
            )
    info = {
        "bench_schema": 1,
        "app_base": BASE,
        "upstream": UPSTREAM,
        "ffmpeg": subprocess.check_output(
            ["ffmpeg", "-version"], text=True
        ).splitlines()[0],
        "LP_NUM_THREADS": os.environ.get("LP_NUM_THREADS"),
        "label": "Offline shader renders; process times include initialization, compilation and readback. Not playback/GPU times.",
    }
    (out / "run.json").write_text(json.dumps(info, indent=2) + "\n")
    for case in args.cases.split(","):
        dims = CASES[case]
        sw, sh, w, h = dims
        with tempfile.TemporaryDirectory(prefix="cunny-render-") as wd:
            wd = Path(wd)
            scenes = args.scenes.split(",")
            refs = []
            source_bytes = []
            for key in scenes:
                variant, phase = SCENES[key]
                hr = scene((w, h), variant, phase)
                lr = low_source(hr, (sw, sh), variant)
                source_bytes.append(b"".join(p.tobytes() for p in planes(lr, True)))
                refs.append(planes(hr, False)[0])
            src_hash = sha(b"".join(source_bytes))
            off_hash = None
            for model in args.models.split(","):
                row = {
                    "case": case,
                    "input": f"{sw}x{sh}",
                    "output": f"{w}x{h}",
                    "model": model,
                    "input_sha256": src_hash,
                }
                try:
                    shader, blobs = load_shader(model, args)
                    row["sources"] = blobs
                    row["combined_shader_sha256"] = sha(shader) if shader else None
                    # A fresh process per source avoids asynchronous multi-plane upload reuse on
                    # software Vulkan. It is intentionally not an in-playback timing workflow.
                    scores = {}
                    ys = []
                    per_frame = []
                    for i, key in enumerate(scenes):
                        (wd / "input.raw").write_bytes(source_bytes[i])
                        proc = render(wd, dims, 1, shader)
                        per_frame.append(proc)
                        output = np.memmap(
                            wd / "output.raw", mode="r", dtype=np.uint8, shape=(h, w, 4)
                        )
                        # For before/after, export the same *unaltered* pixels: a crop, never independently resized.
                        if not np.any(output[:, :, :3]):
                            raise RuntimeError("empty packed RGB output")
                        rgb = Image.fromarray(np.ascontiguousarray(output[:, :, :3]))
                        if args.visual and i == 0:
                            vis = out / "visual"
                            vis.mkdir(exist_ok=True)
                            if case == args.cases.split(",")[0]:
                                arr = rgb
                                t = min(256, h)
                                crop_x = int(w * 0.657) - t // 2
                                crop_y = int(h * 0.603) - t // 2
                                p = {
                                    "off": "off",
                                    "veryfast/soft/auto": "cunny",
                                    "anime4k-a-s": "anime4k",
                                }.get(model)
                                if p:
                                    arr.crop(
                                        (crop_x, crop_y, crop_x + t, crop_y + t)
                                    ).save(vis / f"{p}.png")
                                    if p == "off":
                                        scene((w, h), *SCENES[key]).crop(
                                            (crop_x, crop_y, crop_x + t, crop_y + t)
                                        ).save(vis / "reference.png")
                        a = planes(rgb, False)[0]
                        ys.append(a)
                        b = refs[i]
                        psnr, ssim = quality(a, b)
                        if model == "off" and (
                            psnr is None
                            or psnr < 20
                            or abs(float(a.mean()) - float(b.mean())) > 4
                        ):
                            raise RuntimeError(
                                "unexpected off-control color/luma or layout"
                            )
                        scores[key] = {
                            "psnr_y_db": psnr,
                            "ssim_y": ssim,
                            "luma_sha256": sha(a.tobytes()),
                            "rgb_sha256": sha(rgb.tobytes()),
                        }
                        del output
                    if (
                        "clean" in scores
                        and "compressed" in scores
                        and scores["clean"]["rgb_sha256"]
                        == scores["compressed"]["rgb_sha256"]
                    ):
                        raise RuntimeError(
                            "distinct clean/compressed inputs produced identical output"
                        )
                    row.update(
                        device=proc["device"],
                        registered_passes=proc["registered_passes"],
                        preparations=per_frame,
                    )
                    if model == "off":
                        off_hash = scores[scenes[0]]["luma_sha256"]
                    elif off_hash is None:
                        raise RuntimeError("missing off control")
                    elif off_hash == scores[scenes[0]]["luma_sha256"]:
                        raise RuntimeError(
                            "output identical to off (no active effect demonstrated)"
                        )
                    if "repeat" in scores and "pan" in scores:
                        row["repeat_bit_identical"] = (
                            scores["pan"]["rgb_sha256"]
                            == scores["repeat"]["rgb_sha256"]
                        )
                    if "pan" in scores and "clean" in scores:
                        ic, ip = scenes.index("clean"), scenes.index("pan")
                        # Residual change, NOT optical-flow flicker; compare both to same-location HR temporal delta.
                        resid = (ys[ip].astype(np.int16) - ys[ic]) - (
                            refs[ip].astype(np.int16) - refs[ic]
                        )
                        row["pan_temporal_error_mae_y"] = round(
                            float(np.abs(resid).mean()), 4
                        )
                    row.update(status="measured", scores=scores)
                except (RuntimeError, FileNotFoundError) as e:
                    row.update(status="unavailable", reason=str(e))
                file = out / f"{case}_{model.replace('/', '-')}.json"
                file.write_text(json.dumps(row, indent=2) + "\n")
                print(
                    case,
                    model,
                    row["status"],
                    row.get("scores", {}).get(scenes[0], {}).get("psnr_y_db"),
                    row.get("reason", "")[:190],
                    flush=True,
                )


def cli():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument(
        "--anime4k",
        type=Path,
        required=True,
        help="extracted official app-pinned v4.0.1 zip",
    )
    p.add_argument(
        "--upstream", type=Path, required=True, help="pinned clean CuNNy git checkout"
    )
    p.add_argument("--dart", default="dart")
    p.add_argument("--out", type=Path, required=True)
    p.add_argument("--cases", default=",".join(k for k in CASES if k != "patch"))
    p.add_argument("--models", default="off,anime4k-a-s,veryfast/soft/auto")
    p.add_argument("--scenes", default="clean,compressed,dark,pan,repeat")
    p.add_argument("--visual", action="store_true")
    a = p.parse_args()
    if a.models.split(",")[0] != "off":
        p.error("off must be first to reject silent bypass")
    a.upstream = a.upstream.resolve()
    a.anime4k = a.anime4k.resolve()
    run(a)


if __name__ == "__main__":
    cli()
