"""Numerically check upstream floating mpv compute bodies through OpenGL 4.3.

Developer-only EGL test (numpy, moderngl, glcontext). Implements just the mpv
bindings used by this pinned set; this is not a test of a particular player's
VO or the native Metal kernel. The shader body/coefficients execute unchanged
under the driver; the independent CPU path uses ordinary unpacked tensors.
"""
from __future__ import annotations

import argparse
from pathlib import Path
import re
import sys

import moderngl
import numpy as np

from reference import load_glsl, upscale_y, upscale_rgb
from goldens import INPUT, RGB_INPUT, ROOT


def dispatch(context, source, samples):
    h, w = samples.shape[:2]
    base = "MAIN" if samples.ndim == 3 else "LUMA"
    live = []
    try:
        # Keep logical orientation identical for upload/readback; do not flip
        # only one boundary relative to the CPU input.
        def texture(size, components=4, data=None):
            tex = context.texture(size, components, data=data, dtype="f4")
            live.append(tex)
            tex.repeat_x = tex.repeat_y = False
            tex.filter = (moderngl.LINEAR, moderngl.LINEAR)
            return tex

        names = {base: texture((w, h), 3 if base == "MAIN" else 1, samples.astype("f4").tobytes())}
        stages = source.split("//!DESC ")[1:]
        if not stages:
            raise ValueError("no named stages")
        for stage in stages:
            # Behaves like the mpv generated main when the 2x WHEN is true.
            if f"//!HOOK {base}\n" not in stage or "spirv_instruction" in stage:
                raise ValueError("unexpected hook or non-float model")
            block_x, block_y, wx, wy = map(int, re.search(
                r"^//!COMPUTE (\d+) (\d+) (\d+) (\d+)$", stage, re.M).groups())
            def dimension(tag, key, initial):
                m = re.search(rf"^//!{tag} {base}\.{key}(?: (\d+) \*)?$", stage, re.M)
                if not m:
                    raise ValueError(f"unrecognized {tag}")
                return initial * int(m[1] or "1")
            ow, oh = dimension("WIDTH", "w", w), dimension("HEIGHT", "h", h)
            bindings = re.findall(r"^//!BIND (\w+)$", stage, re.M)
            save = re.search(r"^//!SAVE (\w+)$", stage, re.M)
            declarations = [f"layout(local_size_x={wx},local_size_y={wy}) in;",
                            "layout(rgba32f, binding=0) writeonly uniform image2D out_image;"]
            for unit, name in enumerate(bindings):
                names[name].use(location=unit)
                sym = f"tex{unit}"
                declarations += [f"layout(binding={unit}) uniform sampler2D {sym};",
                                 f"#define {name}_raw {sym}",
                                 f"#define {name}_size vec2(textureSize({sym},0))",
                                 f"#define {name}_mul 1.0",
                                 f"#define {name}_pt (1.0 / {name}_size)",
                                 f"#define {name}_tex(p) textureLod({sym},p,0.0)",
                                 f"#define {name}_gather(p,c) textureGather({sym},p,c)"]
            lines = stage.splitlines()[1:]
            ext = [s for s in lines if s.startswith("#extension")]
            body = [s for s in lines if not s.startswith("#extension") and not s.startswith("//!")]
            program = context.compute_shader("\n".join(
                ["#version 430 core", *ext, *declarations, *body, "void main(){hook();}"]))
            live.append(program)
            dst = texture((ow, oh))
            dst.bind_to_image(0, read=False, write=True)
            program.run((ow + block_x - 1) // block_x, (oh + block_y - 1) // block_y)
            context.memory_barrier()
            if save:
                names[save[1]] = dst
        rgba = np.frombuffer(dst.read(), dtype="f4").reshape(oh, ow, 4)
        if base == "MAIN" and not np.all(rgba[:, :, 3] == 1):
            raise ValueError("RGB NVL failed to write opaque output")
        return (rgba[:, :, :3] if base == "MAIN" else rgba[:, :, 0]).copy()
    finally:
        for resource in reversed(live):
            resource.release()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("shaders", nargs="*", type=Path)
    parser.add_argument("--native-dir", type=Path, help=(
        "also execute actual Dart-materialized native-size DS .glsl files from this directory; "
        "expected basename CuNNy-{model}-DS.glsl"))
    args = parser.parse_args()
    ctx = moderngl.create_standalone_context(require=430, backend="egl")
    fp16 = 'GL_EXT_shader_explicit_arithmetic_types_float16' in ctx.extensions
    print(ctx.info["GL_RENDERER"], ctx.info["GL_VERSION"], "arithmetic:", "fp16" if fp16 else "fp32")
    seed = np.random.default_rng(42)
    # Tiny asymmetric fixture and dimensions straddling a workgroup.
    fixtures = [np.array(INPUT, np.float32)/255, np.zeros((1, 1), np.float32),
                seed.uniform(size=(9, 17)).astype(np.float32)]
    rgb_fixtures = [RGB_INPUT.astype("f4")/255, np.zeros((1, 1, 3), "f4"),
                    seed.uniform(size=(9, 17, 3)).astype("f4")]
    bad = False
    for shader in args.shaders or sorted((ROOT / "assets/cunny").glob("*/float/*.glsl")):
        layers = load_glsl(shader)
        maximum = diff_u8 = 0
        rgb = layers[0].cin == 3
        for plane in (rgb_fixtures if rgb else fixtures):
            a = (upscale_rgb if rgb else upscale_y)(layers, plane)
            b = dispatch(ctx, shader.read_text(), plane)
            if b.shape != a.shape or not np.isfinite(b).all():
                raise RuntimeError(f"invalid shader result: {shader}")
            maximum = max(maximum, float(np.max(np.abs(a-b))))
            u8 = lambda z: np.rint(z.clip(0, 1)*255).astype(np.int32)
            diff_u8 = max(diff_u8, int(np.max(np.abs(u8(a)-u8(b)))))
        print(f"{shader.name}: {len(layers)} passes, max |float diff|={maximum:.8g},"
              f" max |u8 diff|={diff_u8}")
        bad |= (maximum > (2/255 if fp16 else 1e-4) or diff_u8 > (2 if fp16 else 1))
        if args.native_dir and shader.stem.endswith("-DS"):
            native_body = (args.native_dir / shader.name).read_text()
            if "//!DESC "+shader.stem+"-out-native" not in native_body:
                raise ValueError(f"{shader.name}: not the native-size output shader")
            maximum = diff_u8 = 0
            for plane in fixtures:
                h,w = plane.shape
                y2 = upscale_y(layers, plane)
                expected = y2.reshape(h,2,w,2).mean(axis=(1,3))
                actual = dispatch(ctx, native_body, plane)
                if actual.shape != (h,w) or not np.isfinite(actual).all():
                    raise RuntimeError(f"invalid native-size output: {shader}")
                maximum = max(maximum, float(np.max(np.abs(actual-expected))))
                diff_u8 = max(diff_u8, int(np.max(np.abs(u8(actual)-u8(expected)))))
            print(f"{shader.name}: native-size vs FP32 2x-box ref: max |float diff|={maximum:.8g},"
                  f" max |u8 diff|={diff_u8}")
            bad |= (maximum > (2/255 if fp16 else 1e-4) or diff_u8 > (2 if fp16 else 1))
    return int(bad)


if __name__ == "__main__":
    sys.exit(main())
