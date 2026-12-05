"""CPU oracle for one *model*, not a media player, hardware timer or power test.

Uses float32 on code values (not linear-light RGB), before any output
quantization, HDR transfer function or target-size resampling. Packed texture
layout is intentionally not used in this implementation. NumPy is needed only
for development/testing; this is never run by AnimeWitcher.
"""
from __future__ import annotations

import numpy as np
from numpy.lib.stride_tricks import sliding_window_view

from models import Layer, load_glsl  # re-export load_glsl for benchmark callers


def _tensors(layer: Layer):
    taps = np.empty((3, 3, layer.cin, layer.cout), dtype=np.float32)
    width = min(layer.cin, 4)
    for (out, inp, y, x), coeff in layer.taps.items():
        taps[y, x, inp*4:inp*4+width, out*4:out*4+4] = np.asarray(coeff).reshape(width, 4)
    return taps, np.array(layer.bias, dtype=np.float32)


def _convolve(layers: list[Layer], src: np.ndarray, half_storage: bool) -> np.ndarray:
    height, width, _ = src.shape
    for layer in layers:
        taps, bias = _tensors(layer)
        halo = np.pad(src, ((1, 1), (1, 1), (0, 0)), mode="edge")
        windows = sliding_window_view(halo, (3, 3), axis=(0, 1))
        src = np.empty((height, width, layer.cout), dtype=np.float32)
        # Bound temporary packing even if called on a full-size benchmark frame.
        for y in range(0, height, 16):
            band = src[y:y+16]
            band[:] = np.einsum("xyihk,hkio->xyo", windows[y:y+16], taps, optimize=True) + bias
        if layer.activation == "clamp":
            np.clip(src, 0, 1, out=src)
        elif layer.activation == "max":
            np.maximum(src, 0, out=src)
        elif layer.activation != "linear":
            raise ValueError("invalid activation")
        if half_storage:
            src = src.astype(np.float16).astype(np.float32)
    return src


def upscale_y(layers: list[Layer], luma: np.ndarray, *, half_storage: bool = False) -> np.ndarray:
    """Apply the model; optional FP16 intermediate *storage* simulates rounding, not a Metal run."""
    luma = np.asarray(luma, dtype=np.float32)
    if luma.ndim != 2 or not luma.size or not np.isfinite(luma).all():
        raise ValueError("expected finite nonempty Y plane")
    if layers[0].cin != 1 or layers[-1].cout != 4:
        raise ValueError("not a LUMA upscaler")
    height, width = luma.shape
    src = _convolve(layers, luma[:, :, np.newaxis], half_storage)
    # Equivalent to LUMA_tex at normalized output pixel centers, CLAMP_TO_EDGE.
    p = np.pad(luma, 1, mode="edge")
    result = np.empty((height * 2, width * 2), dtype=np.float32)
    for sy, dy in enumerate((-1, 1)):
        for sx, dx in enumerate((-1, 1)):
            def shifted(y, x):
                return p[1+y:1+y+height, 1+x:1+x+width]
            base = (9*luma + 3*shifted(dy, 0) + 3*shifted(0, dx) + shifted(dy, dx)) / 16
            result[sy::2, sx::2] = base + src[:, :, sy*2+sx]
    return result


def resize_linear(img: np.ndarray, width: int, height: int) -> np.ndarray:
    """Clamp-to-edge at normalized output pixel centers, without output clipping."""
    h, w, _ = img.shape
    # y0/x0 are clamped *after* taking the floor at the left/top edges.
    xy = lambda n, dst: (np.arange(dst, dtype=np.float32) + 0.5) * (n/dst) - 0.5
    x, y = xy(w, width), xy(h, height)
    x0, y0 = np.floor(x).astype(int), np.floor(y).astype(int)
    fx, fy = (x - x0).astype(np.float32)[None, :, None], (y - y0).astype(np.float32)[:, None, None]
    x1, y1 = np.clip(x0+1, 0, w-1), np.clip(y0+1, 0, h-1)
    x0, y0 = np.clip(x0, 0, w-1), np.clip(y0, 0, h-1)
    row0 = (1-fx) * img[y0[:, None], x0] + fx * img[y0[:, None], x1]
    row1 = (1-fx) * img[y1[:, None], x0] + fx * img[y1[:, None], x1]
    return (1-fy) * row0 + fy * row1


def upscale_rgb(layers: list[Layer], rgb: np.ndarray, *, half_storage: bool = False) -> np.ndarray:
    """NVL's nonlinear RGB signal, not Y plus resampled chroma. No alpha input."""
    src = np.asarray(rgb, dtype=np.float32)
    if (src.ndim != 3 or src.shape[2] != 3 or not src.size or not np.isfinite(src).all()
            or layers[0].cin != 3 or layers[-1].cout != 12):
        raise ValueError("expected finite RGB input and twelve subpixel residuals")
    h, w, _ = src.shape
    residuals = _convolve(layers, src, half_storage)
    phases = residuals.reshape(h, w, 3, 2, 2)
    return resize_linear(src, 2*w, 2*h) + phases.transpose(0, 3, 1, 4, 2).reshape(2*h, 2*w, 3)


DS_SHARPNESS = {
    "light": (0.30, 0.025),
    "medium": (0.55, 0.04),
    "strong": (0.85, 0.06),
    "veryStrong": (1.20, 0.085),
}


def sharpen_ds_y(luma: np.ndarray, name: str) -> np.ndarray:
    """CPU reference on the unquantized 1x or 2x DS luma lattice."""
    if name == "original":
        return luma
    amount, limit = DS_SHARPNESS[name]
    border = np.pad(luma, 1, mode="edge")
    axial = np.stack((border[:-2, 1:-1], border[2:, 1:-1],
                      border[1:-1, :-2], border[1:-1, 2:]))
    delta = np.clip(amount * (luma - axial.mean(axis=0)), -limit, limit)
    return np.clip(luma + delta, np.minimum(luma, axial.min(axis=0)),
                   np.maximum(luma, axial.max(axis=0)))
