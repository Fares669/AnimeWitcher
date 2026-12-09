#!/usr/bin/env python3
"""Compare all four real-mpv Adaptive Lines levels with an independent CPU oracle."""
import base64, json
from pathlib import Path
import numpy as np
root = Path(__file__).resolve().parents[2]
ref = json.loads((root / "native/anime4k_metal/Anime4KMetalAdaptiveLinesFixture.json").read_text())
rgb = np.frombuffer(base64.b64decode(ref["inputRGB"]), np.uint8)
rgb = rgb.reshape(ref["sourceHeight"], ref["sourceWidth"], 3).astype(np.float32) / 255
h,w,_ = rgb.shape
Y = rgb @ np.asarray([.2126,.7152,.0722],dtype=np.float32)
padded = np.pad(Y,1,"edge")

def shift(x,y): return padded[1+y:1+y+h,1+x:1+x+w]
def smoothstep(a,b,x):
    t = np.clip((x-a)/(b-a),0,1)
    return t*t*(3-2*t)
def response(a,b,t,u):
    tangent = 1-smoothstep(.015,.075,np.minimum(abs(t-Y),abs(u-Y)))
    return np.maximum(0,np.minimum(a,b)-Y)*tangent

l,r,u,d,ul,dr,ur,dl = [shift(*p) for p in [(-1,0),(1,0),(0,-1),(0,1),(-1,-1),(1,1),(1,-1),(-1,1)]]
v = np.maximum.reduce([response(l,r,u,d),response(u,d,l,r),response(ul,dr,ur,dl),response(ur,dl,ul,dr)])
delta = smoothstep(.14,.37,Y)*smoothstep(.03,.1,v)*(1-smoothstep(.24,.50,v))*np.minimum(.055,.32*v)
assert len(ref["cases"]) == 4
for level, entry in enumerate(ref["cases"], 1):
    assert entry["name"] == f"adaptive-lines-{level}"
    filtered = rgb*(1-level*.25*delta/np.maximum(.001,Y))[...,None]
    actual = np.rint(np.clip(filtered, 0, 1) * 255).astype(np.uint8)
    expected = np.frombuffer(base64.b64decode(entry["expectedRGB"]),np.uint8).reshape(actual.shape)
    error = abs(expected.astype(int)-actual.astype(int))
    print(f"Adaptive Lines level {level}: max {error.max()}, mean {error.mean():.5f} RGB8 values")
    assert error.max() <= 1 and error.mean() < .10
