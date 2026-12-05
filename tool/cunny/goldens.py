"""Generate small *luma-only* CPU FP32 numerical witnesses, not benchmark scores."""
import argparse
import json
from pathlib import Path
import numpy as np
from reference import load_glsl, upscale_y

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


def golden():
    result = {}
    luma = np.asarray(INPUT, dtype=np.float32) / 255
    for shader in sorted((ROOT / "assets/cunny/soft/float").glob("*.glsl")):
        result[shader.stem] = np.rint(np.clip(upscale_y(load_glsl(shader), luma), 0, 1)
                                       * 255).astype(np.uint8).ravel().tolist()
    return dict(schema=1, width=7, height=5, input=list(map(int, np.asarray(INPUT).ravel())),
                expected=result)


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
