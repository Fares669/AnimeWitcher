"""Generate small luma and RGB CPU FP32 numerical witnesses, not benchmark scores."""
import argparse
import json
from pathlib import Path
import numpy as np
from lanczos import resize_lanczos
from reference import DS_SHARPNESS, load_glsl, resize_linear, sharpen_ds_y, upscale_rgb, upscale_y

ROOT = Path(__file__).resolve().parents[2]
# Asymmetric row-major top-to-bottom values: range ends, dark gradients, thin
# stroke, hard edges. Odd non-workgroup dimensions exercise all four 2x phases.
INPUT = [
    [0, 0, 17, 58, 117, 226, 255],
    [6, 9, 241, 53, 105, 229, 244],
    [8, 24, 242, 11, 124, 76, 182],
    [255, 35, 40, 47, 159, 73, 16],
    [210, 88, 52, 69, 117, 81, 3],
]


# All these code-value colors have *exactly* the same Rec.709 luma (128).
# A luma-only impostor would see a constant image where NVL sees edges.
_PALETTE = [[15,152,223], [241,104,33], [29,165,53], [227,91,203],
            [159,131,7], [97,125,249], [128,128,128]]
RGB_INPUT = np.array(_PALETTE, dtype=np.uint8)[[
    [0,0,1,1,1,4,0], [0,6,6,1,2,4,0], [0,1,6,1,3,4,0],
    [5,1,1,5,3,3,0], [0,0,2,2,2,0,4],
]]


def golden():
    result = {}
    luma = np.asarray(INPUT, dtype=np.float32) / 255
    native = {}
    sharp = {}
    def quant(y):
        return np.rint(np.clip(y, 0, 1)*255).astype(np.uint8).ravel().tolist()

    rgb, fractional = {}, {}
    for shader in sorted((ROOT / "assets/cunny").glob("*/float/*.glsl")):
        layers = load_glsl(shader)
        if layers[0].cin == 3:
            recon = upscale_rgb(layers, RGB_INPUT.astype(np.float32) / 255)
            rgb[shader.stem] = quant(recon)
            fractional[shader.stem] = dict(width=10, height=7, rgb=quant(resize_lanczos(recon, 10, 7)))
            continue
        y2 = upscale_y(layers, luma)
        result[shader.stem] = quant(y2)
        if shader.stem.endswith("-DS"):
            # Arithmetic mean of the four unquantized output phases of the original
            # 2x model, then (not before!) quantize the single destination sample.
            h, w = luma.shape
            y1 = y2.reshape(h, 2, w, 2).mean(axis=(1,3))
            native[shader.stem] = quant(y1)
            # Sharpen *before* display clipping/quantization. Clipped golden
            # bytes can't be used as input without corrupting local extrema.
            sharp[shader.stem] = {
                name: dict(nativeSize=quant(sharpen_ds_y(y1, name)),
                           upscaled=quant(sharpen_ds_y(y2, name)))
                for name in DS_SHARPNESS
            }
    return dict(schema=1, width=7, height=5, input=list(map(int, np.asarray(INPUT).ravel())),
                expected=result, nativeExpected=native, sharpExpected=sharp, rgbInput=RGB_INPUT.ravel().tolist(),
                rgbExpected=rgb, rgbFractionalExpected=fractional)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    path = ROOT / "assets/cunny/metal/goldens.json"
    expected = json.dumps(golden(), separators=(",", ":"), sort_keys=True) + "\n"
    if args.check:
        if path.read_text() != expected:
            raise SystemExit("fixture differs; compare with the original shader before replacing")
    else:
        path.write_text(expected)
