"""Optional *crop-only* reference LPIPS (v0.1, SqueezeNet), CPU float32.
No implicit network download: put the verified official backbone in TORCH_HOME
as documented. Perceptual scores are not whole-frame or physical-device tests.
"""

import argparse
from hashlib import sha256
import json
from pathlib import Path
import numpy as np
from PIL import Image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("images", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    import torch
    import torchvision
    import lpips
    from importlib.metadata import version

    backbone = Path(torch.hub.get_dir()) / "checkpoints/squeezenet1_1-b8a52dc0.pth"
    if not backbone.is_file() or not sha256(
        backbone.read_bytes()
    ).hexdigest().startswith("b8a52dc0"):
        raise RuntimeError(
            "pre-stage official SqueezeNet 1.1 backbone; refusing unpinned download"
        )
    linear = Path(lpips.__file__).parent / "weights/v0.1/squeeze.pth"
    torch.set_num_threads(1)
    torch.use_deterministic_algorithms(True)
    net = lpips.LPIPS(net="squeeze", version="0.1", verbose=False).eval()

    def load(n):
        a = np.array(
            Image.open(args.images / (n + ".png")).convert("RGB"), dtype=np.float32
        )
        assert a.shape == (256, 256, 3)
        return torch.from_numpy(a.transpose(2, 0, 1).copy()).unsqueeze(0) / 127.5 - 1

    out = {
        "net": "LPIPS v0.1 SqueezeNet, RGB [-1,1], native unresized 256px center-right crop",
        "torch": torch.__version__,
        "torchvision": torchvision.__version__,
        "lpips": version("lpips"),
        "squeezenet_sha256": sha256(backbone.read_bytes()).hexdigest(),
        "linear_sha256": sha256(linear.read_bytes()).hexdigest(),
        "images": {
            n: sha256((args.images / (n + ".png")).read_bytes()).hexdigest()
            for n in ("reference", "off", "cunny", "anime4k")
        },
        "distances": {},
    }
    with torch.inference_mode():
        hr = load("reference")
        for n in ("reference", "off", "cunny", "anime4k"):
            out["distances"][n] = round(net(hr, load(n)).item(), 7)
    assert out["distances"]["reference"] == 0
    args.output.write_text(json.dumps(out, indent=2) + "\n")
    print(out)


if __name__ == "__main__":
    main()
