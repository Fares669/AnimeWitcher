#!/usr/bin/env python3
"""1x math/storage witness on real Anime4K S, M and VL weights; not a Metal benchmark.

Usage: python3 tool/anime4k_color/precision.py > precision-linux.json
Only Python/NumPy needed. Cross-check the decoded kernels and boundary layout
against actual mpv GLSL captures, rather than validating an emulator against itself.
"""
import base64
import hashlib
import json
from pathlib import Path
import re
import zipfile

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "native/anime4k_metal/Anime4KMetalParityFixture.json"
ARCHIVE = ROOT / "assets/anime4k-preview/Anime4K_v4.0.zip"


def params(text, dtype):
    return np.array([float(v.strip()) for v in text.split(",")], dtype)


def forward(source, rgba, arithmetic, storage):
    h, w, _ = rgba.shape
    frames = {"MAIN": rgba.astype(arithmetic)}
    for stage in re.split("^//!DESC ", source, flags=re.M)[1:]:
        binds = {}
        for m in re.finditer(r"^#define (g(?:o)?_\d+)(?:\(x_off, y_off\))? (.*)$", stage, re.M):
            body = m[2]
            key = re.search(r"(\w+)_tex(?:Off)?\(", body)[1]
            binds[m[1]] = (key, -1 if "max(-" in body else (1 if "max(" in body else 0))
        op = re.compile(r"mat4\(([^)]*)\) \* (g(?:o)?_\d+)(?:\(([-.\d]+), ([-.\d]+)\))?;")
        terms = list(op.finditer(stage))
        assert terms and len(terms) == stage.count("mat4(")
        acc = np.zeros((h, w, 4), dtype=arithmetic)
        # Match GLSL mat4 constructors (column major) and statement order.
        for term in terms:
            name, sign = binds[term[2]]
            x = int(float(term[3] or 0)); y = int(float(term[4] or 0))
            vals = frames[name][np.clip(np.arange(h)+y, 0, h-1)[:,None],
                                np.clip(np.arange(w)+x, 0, w-1)].astype(arithmetic)
            if sign:
                vals = np.maximum(vals if sign > 0 else -vals, 0)
            matrix = params(term[1], arithmetic).reshape(4,4)
            # Round each product and addition explicitly. Hardware order/FMA
            # can differ. The software stress case is not device error bound.
            v = np.zeros_like(acc)
            for k in range(4):
                v += vals[:,:,k:k+1] * matrix[k]
            acc += v
        acc += params(re.search(r"result \+= vec4\(([^)]*)\);", stage)[1], arithmetic)
        if "return result + MAIN_tex(MAIN_pos)" in stage:
            acc += frames["MAIN"]
        frames[re.search(r"^//!SAVE (\w+)", stage, re.M)[1]] = acc.astype(storage)
    # The independent mpv fixture includes the real 5x5 encoded-domain Clamp
    # around Restore, even though no geometry changes.
    def luma(x):
        return np.sum(x.astype(arithmetic)[:,:,:3] * np.array([.299,.587,.114], arithmetic),
                      axis=2, dtype=arithmetic)
    stats = luma(rgba).astype(storage)
    padded = np.pad(stats, 2, mode="edge")
    peaks = np.maximum.reduce([padded[dy:dy+h,dx:dx+w] for dy in range(5) for dx in range(5)])
    out = frames["MAIN"].astype(arithmetic)
    correction = np.maximum(luma(out) - peaks.astype(arithmetic), 0)
    return (out[:,:,:3] - correction[:,:,None]).astype(storage).astype(np.float32)


def compare(a, b, *, rgb8=False):
    d = (abs(np.rint(a * 255) - np.rint(b * 255)) if rgb8 else abs(a - b) * 255)
    return dict(mean_rgb8_equivalent=round(float(d.mean()), 5),
                max_rgb8_equivalent=round(float(d.max()), 5),
                above_one_code=int((d > 1).sum()))


def main():
    j = json.loads(FIXTURE.read_text())
    assert hashlib.sha256(ARCHIVE.read_bytes()).hexdigest() == j["archiveSHA256"]
    h,w = j["sourceHeight"], j["sourceWidth"]
    def rgb(x): return np.frombuffer(base64.b64decode(x), np.uint8).reshape(h,w,3).astype("f4")/255
    src = rgb(j["inputRGB"])
    rgba = np.concatenate((src,np.ones((h,w,1),"f4")),axis=2)
    result = {"source":f"{w}x{h} stock GLSL parity fixture, RGB8 FFV1, native size",
              "calculation":"CPU NumPy, explicit per-term rounding; not measured Apple hardware",
              "rows":[], "normalized_u_centers":{}}
    with zipfile.ZipFile(ARCHIVE) as ar:
        for model in ["S","M","VL"]:
            source=ar.read(f"Anime4K_Restore_CNN_{model}.glsl").decode().replace("\r\n","\n")
            off = next(c for c in j["cases"] if c["name"] == f"restore-{model.lower()}-native")
            f32 = forward(source,rgba,np.float32,np.float32)
            halfStore = forward(source,rgba,np.float32,np.float16)
            halfMath = forward(source,rgba,np.float16,np.float16)
            observed=compare(np.clip(f32,0,1),rgb(off["expectedRGB"]),rgb8=True)
            assert observed["max_rgb8_equivalent"] < 1.01, (model,observed)
            result["rows"].append({"model":model, "float32_to_real_mpv_rgb8":observed,
                    "float32_math_half_storage_vs_full_float":compare(halfStore,f32),
                    "half_math_and_storage_float_coords_vs_full_float":compare(halfMath,f32)})
    for width in [1920,2560,3840]:
        exact=(np.arange(width,dtype="f8")+.5)/width
        stats={}
        for dtype in [np.float16,np.float32]:
            sample = exact.astype(dtype).astype("f8")
            stats[np.dtype(dtype).name]={"distinct_centers":len(np.unique(sample)),
                    "max_horizontal_texel_error":round(float(abs(sample-exact).max()*width),6)}
        result["normalized_u_centers"][width]=stats
    print(json.dumps(result,indent=2))


if __name__ == "__main__":
    main()
