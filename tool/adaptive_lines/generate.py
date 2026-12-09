#!/usr/bin/env python3
"""Regenerate the adaptive-line reference fixture from real mpv software GL.
Usage: python3 tool/adaptive_lines/generate.py path/to/probe
Requires ffmpeg, Dart, libmpv, EGL, and the compatible probe documented in
tool/anime4k_parity/generate.py. No external images, weights or Apple runtime.
"""
import json, subprocess, sys, tempfile
from pathlib import Path
from importlib.util import spec_from_file_location, module_from_spec

ROOT = Path(__file__).resolve().parents[2]
spec = spec_from_file_location("parity", ROOT / "tool/anime4k_parity/generate.py")
parity = module_from_spec(spec)
spec.loader.exec_module(parity)
W, H = 24, 18


def sample(x, y):
    if y >= 15:  # a coloured border also exercises partially filled GPU groups
        return (x*11 % 255, x*23 % 255, x*39 % 255)
    if x < 12:
        if y < 9:
            if x in (3, 5): return (152,144,136)
            if x == 9: return (16,16,16)
            return (192,184,176)
        return (25,25,25) if x == 3 else (41,41,41)
    if y < 6: return (190+abs(x-18),)*3
    return (110 if x < 17 else 155,)*3


def main():
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    probe = Path(sys.argv[1]).resolve()
    src = bytes(v for y in range(H) for x in range(W) for v in sample(x,y))
    def pix(data,x,y):
        i = 3*(W*y+x)
        return data[i:i+3]
    chart = dict(sourceWidth=W, sourceHeight=H, inputRGB=parity.encode(src), inlineShaders={}, cases=[])
    with tempfile.TemporaryDirectory() as t:
        p = Path(t)
        subprocess.run(["dart", str(ROOT/"tool/adaptive_lines/emit.dart"), str(p)], check=True)
        subprocess.run(["ffmpeg","-v","error","-f","rawvideo","-pixel_format","rgb24",
            "-video_size",f"{W}x{H}","-framerate","24","-i","-","-frames:v","24",
            "-c:v","ffv1","-threads","1","-pix_fmt","bgr0","-color_range","pc",
            "-colorspace","rgb",str(p/"pattern.mkv")], input=src*24,check=True)
        original,_ = parity.capture(probe,p,[],W,H)
        assert original == src
        for strength in range(1, 5):
            name = f"Adaptive-{strength}.glsl"
            out,trace = parity.capture(probe,p,[name],W,H)
            assert "AW-Adaptive-Lines-v1" in trace
            for x,y in [(4,4),(1,4),(9,4),(3,13),(18,3),(16,12),(17,12)]:
                assert pix(src,x,y)==pix(out,x,y)
            assert sum(pix(out,3,4)) < sum(pix(src,3,4)) and pix(out,3,4)==pix(out,5,4)
            print(f"{strength}: stroke {list(pix(src,3,4))} -> {list(pix(out,3,4))}; guards intact")
            chart["inlineShaders"][name]=(p/name).read_text()
            chart["cases"].append(dict(name=f"adaptive-lines-{strength}", shaderFiles=[name],
                width=W,height=H,expectedRGB=parity.encode(out)))
    path = ROOT / "native/anime4k_metal/Anime4KMetalAdaptiveLinesFixture.json"
    path.write_text(json.dumps(chart, indent=2) + "\n")


if __name__ == "__main__":
    main()
