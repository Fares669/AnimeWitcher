"""Combine complete, gated rows into a portable evidence file + human tables."""

import argparse
import json
from pathlib import Path
from statistics import median

SEQUENCE = ("480-720", "480-1080", "720-1080", "1080-1440", "1080-4k")
SHADERS = ("off", "anime4k-a-s", "veryfast/soft/auto")
SWEEP = (
    "off",
    "anime4k-solo-s",
    "anime4k-a-s",
    "anime4k-a-m",
    *(
        f"{m}/{s}/auto"
        for s in ("soft", "ds")
        for m in ("veryfast", "faster", "fast", "4x12", "4x16", "4x32")
        if m != "veryfast" or s == "soft"
    ),
    "veryfast/soft/fp32",
    "veryfast/soft/fp16",
    "veryfast/soft/dp4a",
    "4x12/soft/dp4a",
    "4x12/ds/dp4a",
)


def report(full, sweep, out):
    out.mkdir(parents=True, exist_ok=True)
    env = {
        k: json.loads((d / "run.json").read_text())
        for k, d in [("full", full), ("sweep", sweep)]
    }
    rows = []

    def load(d, case, model):
        x = json.loads((d / f"{case}_{model.replace('/', '-')}.json").read_text())
        assert (x["case"], x["model"]) == (case, model)
        return x

    for case in SEQUENCE:
        rows.extend(load(full, case, m) for m in SHADERS)
    rows.extend(load(sweep, "patch", m) for m in SWEEP)
    lut = {(r["case"], r["model"]): r for r in rows}
    for r in rows:
        assert r["input_sha256"] == lut[r["case"], "off"]["input_sha256"]
        if r["status"] == "measured" and "repeat" in r["scores"]:
            assert r["repeat_bit_identical"] is True
            assert (
                r["scores"]["clean"]["rgb_sha256"]
                != r["scores"]["compressed"]["rgb_sha256"]
            )
    payload = {"contexts": env, "results": rows}
    (out / "measurements.json").write_text(json.dumps(payload, indent=2) + "\n")
    text = [
        "# Captured shader comparisons",
        "",
        "Auto = upstream float shader; not a claim that a particular physical device uses FP16. "
        "A/S and A/M = full optimized Anime4K mode A as resolved by the pinned app, not an arbitrary stock chain.",
        "",
        "## Five requested scale cases: original clean scene",
        "",
        "| Input → display | Off: PSNR / SSIM | Anime4K A/S: PSNR / SSIM | CuNNy veryfast SOFT: PSNR / SSIM |",
        "|---|---:|---:|---:|",
    ]

    def qual(x, k):
        if x["status"] != "measured":
            return "not measured"
        y = x["scores"][k]
        return f"{y['psnr_y_db']:.2f} / {y['ssim_y']:.4f}"

    for case in SEQUENCE:
        x = lut[case, "off"]
        text.append(
            "| "
            + " | ".join(
                [x["input"] + " → " + x["output"]]
                + [qual(lut[case, m], "clean") for m in SHADERS]
            )
            + " |"
        )
    text += [
        "",
        "## Same 854×480 → 1280×720 content under different conditions",
        "",
        "| Configuration | JPEG-compressed PSNR / SSIM | Dark PSNR / SSIM | Pan Δ error¹ | Repeated frame equal² |",
        "|---|---:|---:|---:|---|",
    ]
    for m in SHADERS:
        r = lut["480-720", m]
        text.append(
            f"| {m} | {qual(r, 'compressed')} | {qual(r, 'dark')} | {r.get('pan_temporal_error_mae_y', '—')} | {r.get('repeat_bit_identical', '—')} |"
        )
    text += [
        "",
        "## Individual models and pipelines: 256×144 → 512×288",
        "",
        "Five independently rendered inputs per row (clean, JPEG-compressed, dark, pan, identical pan repeated). "
        "The last two columns describe the *entire one-frame offline FFmpeg software process*, including GPU initialization, compilation and readback. "
        "CPU seconds are not frame times; RSS is not VRAM, and neither is a device-power proxy. Medians of the five launches.",
        "",
        "| Model / pipeline | Clean PSNR / SSIM | Compressed PSNR / SSIM | Dark PSNR / SSIM | Pan Δ error¹ | Process CPU s | Process RSS MiB |",
        "|---|---:|---:|---:|---:|---:|---:|",
    ]
    for m in SWEEP:
        r = lut["patch", m]
        if r["status"] == "measured":
            p = r["preparations"]
            text.append(
                f"| {m} | {qual(r, 'clean')} | {qual(r, 'compressed')} | {qual(r, 'dark')} | {r['pan_temporal_error_mae_y']:.4f} | {median(x['process_cpu_s'] for x in p):.3f} | {median(x['process_peak_rss_mib'] for x in p):.1f} |"
            )
        else:
            text.append(f"| {m} | Not measured | — | — | — | — | — |")
    text += [
        "",
        "¹ Mean absolute error of the change in output luma relative to the reference change between clean and translated images (8-bit luma codes, lower better). It does not measure optical-flow flicker or end-to-end video stability.",
        "",
        "² Identical RGB bytes on two independent launches. Not evidence of runtime frame deduplication.",
        "",
        "All PSNR values are luma dB; SSIM is luma, unitless. See [method and device gates](README.md) and [input/shader/output hashes and per-run receipts](measurements.json).",
        "",
    ]
    (out / "tables.md").write_text("\n".join(text))


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    for n in ("full", "sweep", "out"):
        p.add_argument("--" + n, required=True, type=Path)
    report(**vars(p.parse_args()))
