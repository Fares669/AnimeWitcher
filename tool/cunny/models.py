"""Read the pinned CuNNy *floating point mpv export*, not arbitrary GLSL.

Each layer is a 3x3 cross-correlation with edge replication. The generated
shader reuses s0_*/s1_* registers across four-channel feature groups; resolve
each assignment before reading a coefficient. M4 constructors are column-major.
The input here is data: no shader/generator code or upstream pickle is executed.
"""
from __future__ import annotations

import math
import re
import struct
from dataclasses import dataclass
from pathlib import Path


@dataclass
class Layer:
    cin: int
    cout: int
    activation: str
    bias: list[float]
    # (out_group, in_group, kernel_y, kernel_x) -> (in_lane, out_lane) flat
    taps: dict[tuple[int, int, int, int], list[float]]


def _numbers(s: str, expected: int) -> list[float]:
    vals = [float(v) for v in s.split(",")]
    if len(vals) != expected or not all(math.isfinite(v) for v in vals):
        raise ValueError(f"expected {expected} finite constants")
    return vals


def load_glsl(path: Path | str) -> list[Layer]:
    return parse_glsl(Path(path).read_text(encoding="utf-8"))


def parse_glsl(source: str) -> list[Layer]:
    stages = source.split("//!DESC ")[1:]
    if not stages:
        raise ValueError("no named CuNNy stages")
    layers = []
    for no, stage in enumerate(stages):
        final = no == len(stages) - 1
        if ("//!HOOK LUMA\n" not in stage or "spirv_instruction" in stage
                or ("-out-shuffle\n" in stage) != final):
            raise ValueError(f"not supported floating-point CuNNy LUMA pass {no}")
        groups = re.search(r"shared (V4|F) G\[(\d+)\]\[10\]\[10\];", stage)
        registers = re.search(r"^\s*V4 (r0(?:, r\d+)*);", stage, re.M)
        if groups is None or registers is None:
            raise ValueError(f"unrecognized feature-tile shape in pass {no}")
        cin = int(groups[2]) * (1 if groups[1] == "F" else 4)
        cout = 4 * len(registers[1].split(","))
        if cin != (layers[-1].cout if no else 1) or (final and cout != 4):
            raise ValueError("unsupported layer chain")
        terms = {}
        biases = {}
        aliases = {}
        acts = {}
        # Read actual register use, not the topology suggested by the filename.
        for statement in stage.split(";"):
            for reg, group, y, x in re.findall(
                    r"(s\d+_\d+_\d+) = G\[(\d+)\]\[xy\.y\+(\d+)\]\[xy\.x\+(\d+)\]",
                    statement):
                aliases[reg] = (int(group), int(y), int(x))
            op = re.search(r"\br(\d+) \+= (.+?)\s*$", statement)
            if op:
                out = int(op[1])
                coeff = re.fullmatch(r"(M4|V4)\(([^()]*)\) \* (s\d+_\d+_\d+)", op[2])
                bias = re.fullmatch(r"V4\(([^()]*)\)", op[2])
                if coeff:
                    key = (out, *aliases[coeff[3]])
                    if key in terms or ((coeff[1] == "M4") != (cin != 1)):
                        raise ValueError(f"invalid or duplicate tap {key} in pass {no}")
                    terms[key] = _numbers(coeff[2], 4 if cin == 1 else 16)
                elif bias and out not in biases:
                    biases[out] = _numbers(bias[1], 4)
                else:
                    raise ValueError(f"unknown accumulator in pass {no}")
            act = re.search(r"\br(\d+) = (clamp|max)\(r(\d+), V4\(0\.0\)(, V4\(1\.0\))?\)\s*$", statement)
            if act:
                if act[1] != act[3] or bool(act[4]) != (act[2] == "clamp"):
                    raise ValueError("bad activation")
                acts[int(act[1])] = act[2]
        expected = {(o, i, y, x) for o in range(cout // 4)
                    for i in range(max(1, cin // 4)) for y in range(3) for x in range(3)}
        if set(terms) != expected:
            raise ValueError(f"incomplete 3x3 tensor in pass {no}; refusing to guess")
        if (set(acts) != (set() if final else set(range(cout // 4)))
                or len(set(acts.values())) > 1):
            raise ValueError("unsupported/missing activation")
        bias_values = [v for i in range(cout // 4) for v in biases.get(i, [0.0] * 4)]
        layers.append(Layer(cin, cout, next(iter(acts.values()), "linear"), bias_values, terms))
    return layers


def pack_metal(layers: list[Layer]) -> bytes:
    """Little-endian FP32 constants. CNY1 = clipped, CNY2 = ReLU hidden layers.

    The upstream faster/fast DS networks contain unbounded ReLUs. Represent
    their activation explicitly; emitting a CNY1 file would silently change
    the neural network, even if the kernel compiled and produced an image.
    """
    hidden = {layer.activation for layer in layers[:-1]}
    if (len(layers) < 2 or layers[-1].activation != "linear"
            or hidden not in ({"clamp"}, {"max"})):
        raise ValueError("expected uniformly clipped or ReLU hidden layers and a linear residual")
    magic = b"CNY1" if hidden == {"clamp"} else b"CNY2"
    data = bytearray(magic + struct.pack("<I", len(layers)))
    for layer in layers:
        data.extend(struct.pack("<II", layer.cin, layer.cout))
        data.extend(struct.pack(f"<{layer.cout}f", *layer.bias))
        for key in sorted(layer.taps):  # outGroup, inGroup, kernelY, kernelX
            v = layer.taps[key]
            data.extend(struct.pack(f"<{len(v)}f", *v))  # input lane then output lane
    return bytes(data)
