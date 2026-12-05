"""Generate/check Apple test vectors, not benchmark results.

Use the upstream-GLSL FP32 oracle, not the packed model / Metal kernels.
"""
from pathlib import Path
import sys
import json
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tool" / "cunny"))
from reference import load_glsl, upscale_y  # noqa: E402


def bilinear(a, w, h):
    # Pixel centres with edge replication, independently in destination space.
    yi = np.clip((np.arange(h)+0.5)*a.shape[0]/h-0.5, 0, a.shape[0]-1)
    xi = np.clip((np.arange(w)+0.5)*a.shape[1]/w-0.5, 0, a.shape[1]-1)
    y0, x0 = yi.astype(int), xi.astype(int)
    y1, x1 = np.minimum(y0+1,a.shape[0]-1), np.minimum(x0+1,a.shape[1]-1)
    def mix(a,b,x): return (1-x)*a+x*b
    return mix(mix(a[y0[:,None],x0],a[y0[:,None],x1],(xi-x0)[None,:,None]),
               mix(a[y1[:,None],x0],a[y1[:,None],x1],(xi-x0)[None,:,None]),
               (yi-y0)[:,None,None])


def generate(family, model):
    layers = load_glsl(ROOT / f"assets/cunny/{family}/float" / (model + ".glsl"))
    rgb = np.asarray([[(min(255,24+x*22+y*9), (33+x*31+y*73)%256,
                        (7+136*(x==y)+x*9+y*25)%256) for x in range(7)] for y in range(5)], np.uint8)
    tests = []
    cases = [(14,10,"bt.601","limited"),(11,8,"bt.709","full")]
    if family == "ds":
        cases += [(7,5,"bt.601","limited"),(7,5,"bt.709","full")]
    for w,h,matrix,rng in cases:
        k = np.asarray([.299,.587,.114] if matrix=="bt.601" else [.2126,.7152,.0722], np.float32)
        scale, offset = (219./255,16./255) if rng=="limited" else (1.,0.)
        image = rgb.astype(np.float32)/255
        lr = image @ k * scale + offset
        neural = upscale_y(layers, lr)
        if (w, h) == (rgb.shape[1], rgb.shape[0]):
            # CPU oracle materializes the complete 2x lattice, then reduces
            # adjacent phases BEFORE quantization. The Metal kernel must not
            # need that full-size intermediate to produce matching RGB.
            new_y = neural.reshape(h, 2, w, 2).mean(axis=(1,3))[:,:,None]
        else:
            new_y = bilinear(neural[:,:,None],w,h)
        base = bilinear(image,w,h)
        delta = (new_y - ((base @ k) * scale + offset)[:,:,None]) / scale
        ref = np.rint(np.clip(base+delta,0,1)*255).astype(np.uint8)
        tests.append(dict(outputWidth=w,outputHeight=h,colorMatrix=matrix,videoRange=rng,
                          rgb=ref.ravel().tolist()))
    return dict(model=model,width=7,height=5,inputRGB=rgb.ravel().tolist(),tests=tests)


if __name__ == "__main__":
    for family, model, name in [("soft", "CuNNy-fast-SOFT", "CuNNyMetalColorFixture.json"),
                                ("ds", "CuNNy-fast-DS", "CuNNyMetalDSColorFixture.json")]:
        path = ROOT / "native/anime4k_metal" / name
        text = json.dumps(generate(family, model), sort_keys=True, separators=(",",":")) + "\n"
        if "--check" in sys.argv:
            if path.read_text()!=text: raise SystemExit(f"{name}: fixture differs")
        else:
            path.write_text(text)
