"""Reproduce the original floating-point mpv exports of the pinned NVL models.

Only the frozen Git blobs below are ever used. Shader generation (with
--upstream) is developer-only and requires NumPy. Neither an unpinned
checkpoint nor Python supplied by an alternate working tree is executed.
"""
from __future__ import annotations

import collections
from dataclasses import dataclass
import hashlib
import io
import pickle
from pathlib import Path
import subprocess
import sys
import types
from unittest.mock import patch

REVISION = "906031bb00c15dd6a6bbbaa21c0eb0b724ca8437"


@dataclass(frozen=True)
class NvlProfile:
    model: str
    channels: tuple[int, ...]
    checkpoint_sha256: str
    source_sha256: str

    @property
    def rgb(self) -> bool:
        return self.channels[0] == 3

    @property
    def stem(self) -> str:
        return f"CuNNy2-{self.model}-NVL"

    @property
    def source(self) -> str:
        return f"assets/cunny/nvl/float/{self.stem}.glsl"

    @property
    def checkpoint(self) -> str:
        return f"pretrained/{self.model}-NVL.pickle"


PROFILES = {p.model: p for p in (
    NvlProfile("veryfast", (1, 8, 8, 4, 4),
               "e02a491482c029c48892cc12866bf558636c7ca483b1c45816f2e1f36a0427fa",
               "54811d0a25c4b4be555b436303dce0623ed67d09af66cb29566e6bd32d01ebb4"),
    NvlProfile("faster", (1, 8, 8, 8, 4),
               "e4238068895091a07d9d2d6c95c555e90a5370ad036824347a4105494bfa2c52",
               "8bbb3ce003a6d695fb4e6773494256f0701721f6ebf650e1819109a151efbb34"),
    NvlProfile("fast", (1, 12, 12, 8, 4),
               "aaa827382ff33e5344d5ce448895d3078919f634c05a088dc7fd2286abd4107f",
               "b44a33095fa7077d2b0f7e259997ff55e26be930d3302f44169721e2fe00fd3f"),
    NvlProfile("4x12", (3, 12, 12, 12, 12, 12, 12),
               "6f38b884b030d9a4984a112881499903cc6b8034c22e6e2c1d166fa52a839215",
               "3c09ec87c715d3184d54f58219ab2e3575e2c5ae0663cc3c83d0238233f3697c"),
    NvlProfile("4x16", (3, 16, 16, 16, 16, 16, 12),
               "4bb8ef648d026d2b1fd887c2f7e9849a0a04c3d8d24335e3583203ff0e347f6b",
               "d332e101eb5e6229b87ba75ccf8f7eded57ce15f37032b7153fdad3f4d47d455"),
)}
# The original 4x16 reference fixture is still checked independently.
SOURCE = PROFILES["4x16"].source
PINS = {
    **{p.checkpoint: p.checkpoint_sha256 for p in PROFILES.values()},
    "common.py": "8b0783ea54f52eeb8c734dcd99205a08d722df653c76503d04aa669e227a6bdc",
    "mpv.py": "94700b12b8c325f418a763781f346f52ed719b9675460fa1617084b15d977a0e",
}


def pinned_blob(repo: Path, path: str) -> bytes:
    data = subprocess.check_output(["git", "-C", str(repo), "show", f"{REVISION}:{path}"])
    if hashlib.sha256(data).hexdigest() != PINS[path]:
        raise ValueError(f"unrecognized NVL upstream blob: {path}")
    return data


def generate(repo: Path, profile: NvlProfile) -> bytes:
    # Production and the ordinary offline vendor check need no NumPy.
    import numpy as np
    # These pinned pickles use only three reconstruction globals.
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

    coeffs = PinnedWeights(io.BytesIO(pinned_blob(repo, profile.checkpoint))).load()
    shapes = [tensor.shape for key, tensor in coeffs.items() if key.endswith(".weight")]
    expected = [(o, i, 3, 3) for i, o in zip(profile.channels, profile.channels[1:])]
    if ((coeffs["rgb"], coeffs["quant"], coeffs["quant-8"]) != (profile.rgb, True, False)
            or shapes != expected):
        raise ValueError(f"unexpected NVL checkpoint geometry/activation: {profile.model}")
    # Use the exact reviewed exporter from pinned Git objects, never import an
    # arbitrary checkout/module or the generic pickle.load() entry point.
    common = types.ModuleType("common")
    exec(compile(pinned_blob(repo, "common.py"), "pinned/common.py", "exec"), common.__dict__)
    exporter = types.ModuleType("mpv")
    with patch.dict(sys.modules, {"common": common}):
        exec(compile(pinned_blob(repo, "mpv.py"), "pinned/mpv.py", "exec"), exporter.__dict__)
        common.init()
        name = f"{profile.model}-NVL"
        _, shader = exporter.main(coeffs, types.SimpleNamespace(
            name=name, stem=name, rgb=profile.rgb, quant=True, quant_8=False, extra=[]), False)
    data = shader.encode("utf-8")
    if hashlib.sha256(data).hexdigest() != profile.source_sha256:
        raise ValueError(f"NVL exporter output differs: {profile.model}")
    return data
