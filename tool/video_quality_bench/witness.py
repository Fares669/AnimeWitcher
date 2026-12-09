"""Independent spatial admission checks; not image-quality scores."""
import re
from pathlib import Path

import numpy as np
from PIL import Image

CHART_SWATCH_RGB8 = ((18, 23, 37), (50, 58, 68), (191, 198, 207), (236, 224, 202))
# Constant limited-range Y′ and an independent sweep of each chroma axis.
CHROMA_Y = 128
CHROMA_CB_CR = ((128, 128), (92, 128), (164, 128),
                (128, 92), (128, 164), (100, 156))


def chroma_rgb8():
    """Analytical Rec.709 limited-range Y′CbCr -> full-range nonlinear RGB."""
    uv = (np.array(CHROMA_CB_CR, dtype=np.float64) - 128) * (255 / 224)
    cb, cr = uv.T
    yn = (CHROMA_Y - 16) * (255 / 219)
    r, b = yn + 2 * (1 - .2126) * cr, yn + 2 * (1 - .0722) * cb
    g = (yn - .2126 * r - .0722 * b) / .7152
    return np.clip(np.rint(np.column_stack((r, g, b))), 0, 255)


def fixture_kind(source):
    match = re.fullmatch(r'(chart|chroma)-[0-9]+\.mkv', Path(source).name)
    return match[1] if match else None


def rgb_thumb(image):
    return np.asarray(image.resize((64, 36), Image.Resampling.BOX))


def thumbnail_witness(actual, expected):
    if actual.shape != (36, 64, 3) or actual.shape != expected.shape:
        raise ValueError('expected matching 64x36 RGB8 thumbnails')
    candidate, source = (p.astype(np.float64).mean(axis=-1) for p in (actual, expected))
    correlation = (float(np.corrcoef(candidate.flat, source.flat)[0, 1])
                   if min(candidate.std(), source.std()) > 2 else 0.)
    errors = abs(actual.astype(np.int16) - expected.astype(np.int16))
    return {'correlation': correlation,
            'thumbnail_mae_8bit': float(errors.mean()),
            'thumbnail_rgb_mae_8bit': errors.mean(axis=(0, 1)).tolist()}


def valid_thumbnail(stats, corr=.88, mae=18):
    return (stats['correlation'] > corr and stats['thumbnail_mae_8bit'] < mae and
            max(stats['thumbnail_rgb_mae_8bit']) < 1.5 * mae)


def whole_line_repeat_fraction(image):
    """Largest near-identical whole row/column pair rate on either parity."""
    h, w, _ = image.shape
    # Ignore border expansion and letterboxing. Compare in int16 to avoid unsigned wrap.
    crop = image[h // 12:11 * h // 12, w // 12:11 * w // 12].astype(np.int16)
    rates = []
    for axis in (0, 1):
        duplicate = np.all(abs(np.diff(crop, axis=axis)) <= 1, axis=(1 - axis, 2))
        rates.append(max(float(duplicate[p::2].mean()) for p in (0, 1)))
    return rates


def swatches(image, centers, expected):
    h, w, _ = image.shape
    radius = max(1, min(h, w) // 80)
    actual = []
    for fx, fy in centers:
        x, y = round(fx * w), round(fy * h)
        actual.append(np.median(image[y-radius:y+radius+1, x-radius:x+radius+1], axis=(0, 1)))
    actual = np.asarray(actual)
    return {'expected_rgb8': np.asarray(expected).tolist(), 'actual_rgb8': actual.tolist(),
            'max_abs_rgb_error_8bit': float(abs(actual - expected).max())}


def fixture_witness(image, kind):
    """Full-size line and flat chroma witnesses on known charts only."""
    if kind is None:
        return {}, []
    if min(image.shape[:2]) < 36:
        raise ValueError('fixture witness needs a raster of at least 36x36')
    if kind == 'chroma':
        centers = [((k % 3 + .5) / 3, (k // 3 + .5) / 2) for k in range(6)]
        colors = swatches(image, centers, chroma_rgb8())
        return {'chroma_swatches': colors}, (
            ['independent Cb/Cr swatches mismatch'] if colors['max_abs_rgb_error_8bit'] > 6 else [])
    if kind != 'chart':
        raise ValueError(f'unknown fixture kind {kind!r}')
    colors = swatches(image, [((k + .5) / 4, .045) for k in range(4)], CHART_SWATCH_RGB8)
    rows, cols = whole_line_repeat_fraction(image)
    failures = []
    # The validated chart has visible variation in both axes; even with one
    # code tolerance the valid fixed-size and scaled captures are under 24%.
    # Do not impose this rule on arbitrary anime, intentional pixel art or letterboxing.
    if max(rows, cols) >= .9:
        failures.append('full-resolution repeated row/column pattern')
    if colors['max_abs_rgb_error_8bit'] > 6:
        failures.append('geometry chart RGB swatches mismatch')
    return {'row_repeat_fraction': rows, 'column_repeat_fraction': cols,
            'chart_swatches': colors}, failures
