"""Reproduce the ORIGINAL 4x16-NVL RGB float usershader; not a runtime loader.

Only the frozen Git blobs below are ever used. Shader generation (with
--upstream) is developer-only and requires NumPy. Neither an unpinned
checkpoint nor Python supplied by an alternate working tree is executed.
"""
from __future__ import annotations

import collections
import hashlib
import io
import pickle
from pathlib import Path
import subprocess
import sys
import types
from unittest.mock import patch

REVISION = "906031bb00c15dd6a6bbbaa21c0eb0b724ca8437"
STEM = "CuNNy2-4x16-NVL"
SOURCE = f"assets/cunny/nvl/float/{STEM}.glsl"
SOURCE_SHA256 = "d332e101eb5e6229b87ba75ccf8f7eded57ce15f37032b7153fdad3f4d47d455"
CHECKPOINT = "pretrained/4x16-NVL.pickle"
PINS = {
    CHECKPOINT: "4bb8ef648d026d2b1fd887c2f7e9849a0a04c3d8d24335e3583203ff0e347f6b",
    "common.py": "8b0783ea54f52eeb8c734dcd99205a08d722df653c76503d04aa669e227a6bdc",
    "mpv.py": "94700b12b8c325f418a763781f346f52ed719b9675460fa1617084b15d977a0e",
}


def pinned_blob(repo: Path, path: str) -> bytes:
    data = subprocess.check_output(["git", "-C", str(repo), "show", f"{REVISION}:{path}"])
    if hashlib.sha256(data).hexdigest() != PINS[path]:
        raise ValueError(f"unrecognized NVL upstream blob: {path}")
    return data


def generate(repo: Path) -> bytes:
    # Production and the ordinary offline vendor check need no NumPy.
    import numpy as np
    # This pickle uses only three whitelisted reconstruction globals.
    try:
        from numpy._core.numeric import _frombuffer
    except ImportError:  # NumPy 1.x module spelling
        from numpy.core.numeric import _frombuffer
    permitted = {("collections", "OrderedDict"): collections.OrderedDict,
                 ("numpy", "dtype"): np.dtype,
                 ("numpy.core.numeric", "_frombuffer"): _frombuffer}

    class PinnedWeights(pickle.Unpickler):
        def find_class(self, module, name):
            if (module, name) not in permitted:
                raise pickle.UnpicklingError(f"unexpected checkpoint global: {module}.{name}")
            return permitted[module, name]

    coeffs = PinnedWeights(io.BytesIO(pinned_blob(repo, CHECKPOINT))).load()
    if (coeffs["rgb"], coeffs["quant"], coeffs["quant-8"]) != (True, True, False):
        raise ValueError("not the pinned RGB / clipped / non-DP4A checkpoint")
    # Use the exact reviewed exporter from pinned Git objects, never import an
    # arbitrary checkout/module or the generic pickle.load() entry point.
    common = types.ModuleType("common")
    exec(compile(pinned_blob(repo, "common.py"), "pinned/common.py", "exec"), common.__dict__)
    exporter = types.ModuleType("mpv")
    with patch.dict(sys.modules, {"common": common}):
        exec(compile(pinned_blob(repo, "mpv.py"), "pinned/mpv.py", "exec"), exporter.__dict__)
        common.init()
        _, shader = exporter.main(coeffs, types.SimpleNamespace(
            name="4x16-NVL", stem="4x16-NVL", rgb=True, quant=True, quant_8=False, extra=[]), False)
    data = shader.encode("utf-8")
    if hashlib.sha256(data).hexdigest() != SOURCE_SHA256:
        raise ValueError("NVL exporter output differs; refusing to replace the tested RGB model")
    return data
