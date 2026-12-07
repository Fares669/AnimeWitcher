"""Generate/check Apple test vectors, not benchmark results.

Use the upstream-GLSL FP32 oracle, not the packed model / Metal kernels.
"""
from pathlib import Path
import sys
import json
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tool" / "cunny"))
from lanczos import resize_lanczos
from reference import load_glsl, sharpen_ds_y, upscale_y  # noqa: E402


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
    sw, sh = (13, 9) if family == "ds" else (7, 5)
    rgb = np.asarray([[(min(255,24+x*22+y*9), (33+x*31+y*73)%256,
                        (7+136*(x==y)+x*9+y*25)%256) for x in range(sw)] for y in range(sh)], np.uint8)
    alpha = np.asarray([[(91+11*x+17*y)%256 for x in range(sw)] for y in range(sh)], np.uint8)
    tests = []
    cases = [(14,10,"bt.601","limited","original"),(11,8,"bt.709","full","original")]
    if family == "ds":
        # Odd source and target dimensions cross hardware tile boundaries
        # in both axes; 17x12 is just over the minimum allowed scale.
        cases = [(26,18,"bt.601","limited","original"),(17,12,"bt.709","full","original"),
                 (13,9,"bt.601","limited","original"),(13,9,"bt.709","full","original"),
                 (13,9,"bt.601","limited","light"),(13,9,"bt.709","full","medium"),
                 (17,12,"bt.709","full","light"),(17,12,"bt.601","limited","medium"),
                 (26,18,"bt.601","limited","light"),(26,18,"bt.709","full","medium")]
    for w,h,matrix,rng,sharp in cases:
        k = np.asarray([.299,.587,.114] if matrix=="bt.601" else [.2126,.7152,.0722], np.float32)
        scale, offset = (219./255,16./255) if rng=="limited" else (1.,0.)
        image = rgb.astype(np.float32)/255
        lr = image @ k * scale + offset
        neural = upscale_y(layers, lr)
        if (w, h) == (rgb.shape[1], rgb.shape[0]):
            # CPU oracle materializes the complete 2x lattice, then reduces
            # adjacent phases BEFORE quantization. The Metal kernel must not
            # need that full-size intermediate to produce matching RGB.
            neural = neural.reshape(h, 2, w, 2).mean(axis=(1,3))
        sharpened = sharpen_ds_y(neural, sharp)
        # Reconstruct the model's original (native DS or 2x) pixel lattice
        # first. The model's RGB/chroma skip samples keep their linear math.
        lh, lw = sharpened.shape
        base = bilinear(image,lw,lh)
        delta = (sharpened[:,:,None] - ((base @ k) * scale + offset)[:,:,None]) / scale
        ref = np.rint(np.clip(resize_lanczos(base+delta,w,h),0,1)*255).astype(np.uint8)
        test = dict(outputWidth=w,outputHeight=h,colorMatrix=matrix,videoRange=rng,rgb=ref.ravel().tolist())
        if family == "ds":
            test["dsSharpness"] = sharp
            a = resize_lanczos(bilinear(alpha.astype(np.float32)[:,:,None],lw,lh),w,h)
            test["alpha"] = np.rint(np.clip(a,0,255)).astype(np.uint8).ravel().tolist()
        tests.append(test)
    result = dict(model=model,width=sw,height=sh,inputRGB=rgb.ravel().tolist(),tests=tests)
    if family == "ds":
        result["inputAlpha"] = alpha.ravel().tolist()
    return result


if __name__ == "__main__":
    for family, model, name in [("soft", "CuNNy-fast-SOFT", "CuNNyMetalColorFixture.json"),
                                ("ds", "CuNNy-fast-DS", "CuNNyMetalDSColorFixture.json")]:
        path = ROOT / "native/anime4k_metal" / name
        text = json.dumps(generate(family, model), sort_keys=True, separators=(",",":")) + "\n"
        if "--check" in sys.argv:
            if path.read_text()!=text: raise SystemExit(f"{name}: fixture differs")
        else:
            path.write_text(text)
