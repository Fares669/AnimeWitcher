"""Independent geometry reference. Never use as a CNN feature/residual sampler."""
import numpy as np


def resize_lanczos(img, width, height):
    # Work in float64; per-output explicit convolution with replicated edges.
    a = np.asarray(img, dtype=np.float64)
    for axis, target in ((0, height), (1, width)):
        n = a.shape[axis]
        if n == target:
            continue
        moved = np.moveaxis(a, axis, 0)
        step = n / target
        stretch = max(1., step)
        half = int(np.ceil(3 * stretch))
        result = []
        for pos in (np.arange(target) + .5) * step - .5:
            center = int(np.floor(pos))
            span = np.arange(center - half + 1, center + half + 1)
            t = (span - pos) / stretch
            w = np.where(np.abs(t) < 3, np.sinc(t) * np.sinc(t / 3), 0)
            s = np.tensordot(w / w.sum(), moved[np.clip(span, 0, n-1)], axes=1)
            a0, a1 = moved[np.clip([center, center+1], 0, n-1)]
            result.append(.3*s + .7*np.clip(s, np.minimum(a0, a1), np.maximum(a0, a1)))
        a = np.moveaxis(np.asarray(result), 0, axis)
    return a


def display_rgb8(image):
    # Different BLAS reductions may place an FP32 model output within ~1e-5
    # of either side of an exact half RGB8 code. Define a deterministic tie
    # only in that narrow band of this display oracle. Never touch the weights.
    codes = np.clip(np.asarray(image, dtype=np.float64), 0, 1) * 255
    half = np.floor(codes) + .5
    return np.rint(np.where(np.abs(codes-half) < 1e-4, half, codes)).astype(np.uint8)
