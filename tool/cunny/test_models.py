"""Offline developer tests. Run: python3 -m unittest discover -s tool/cunny."""
import json
from pathlib import Path
import struct
import unittest

import numpy as np

from goldens import INPUT, RGB_INPUT, golden
from models import load_glsl, parse_glsl, pack_metal
from lanczos import resize_lanczos
from reference import resize_linear, upscale_rgb, upscale_y
import vendor


def unpack_reference(blob, plane):
    """Independent scalar reading the native ABI exactly as a client would."""
    version, n = struct.unpack_from("<4sI", blob)
    assert version in (b"CNY1", b"CNY2", b"CNY3")
    off = 8
    height, width = plane.shape[:2]
    rgb = version == b"CNY3"
    src = plane if rgb else plane[:, :, np.newaxis]
    for layer in range(n):
        cin, cout = struct.unpack_from("<2I", blob, off)
        off += 8
        bias = np.frombuffer(blob, "<f4", cout, off)
        off += cout * 4
        count = cin * cout * 9
        weights = np.frombuffer(blob, "<f4", count, off).reshape(
            cout // 4, max(1, cin // 4), 3, 3, min(4, cin), 4)
        off += count * 4
        dst = np.empty((height, width, cout))
        for y in range(height):
            for x in range(width):
                pixel = np.zeros(cout)
                for dy in range(3):
                    sy = max(0, min(height-1, y+dy-1))
                    for dx in range(3):
                        sx = max(0, min(width-1, x+dx-1))
                        for group in range(weights.shape[0]):
                            for j in range(cin):
                                pixel[4*group:4*group+4] += float(src[sy,sx,j]) * weights[
                                    group, j//4, dy, dx, j%4]
                dst[y,x] = pixel + bias
        if layer+1 == n:
            src = dst
        elif version != b"CNY2":
            src = np.clip(dst, 0, 1)
        else:
            src = np.maximum(dst, 0)
    assert off == len(blob) and src.shape == (height, width, 12 if rgb else 4)
    phases = np.empty((height*2, width*2, 3) if rgb else (height*2, width*2))
    for y in range(2*height):
        for x in range(2*width):
            fy = np.clip((y+0.5)/2-0.5, 0, height-1)
            fx = np.clip((x+0.5)/2-0.5, 0, width-1)
            ly, lx = int(fy), int(fx)
            wy, wx = fy-ly, fx-lx
            y1, x1 = min(ly+1,height-1), min(lx+1,width-1)
            phase = (y % 2)*2 + (x % 2)
            residual = src[y//2, x//2, phase::4] if rgb else src[y//2, x//2, phase]
            phases[y,x] = residual + (1-wy)*((1-wx)*plane[ly,lx]+wx*plane[ly,x1])+wy*((1-wx)*plane[y1,lx]+wx*plane[y1,x1])
    return phases


class ModelTests(unittest.TestCase):
    def shader(self):
        return next((vendor.ROOT / "assets/cunny/soft/float").glob("*veryfast*"))

    def ds_files(self):
        return sorted((vendor.ROOT / "assets/cunny/ds/float").glob("*.glsl"))

    def test_ds_models_do_not_substitute_soft_or_fake_a_veryfast_preset(self):
        files = self.ds_files()
        self.assertEqual({f.stem for f in files},
                         {f"CuNNy-{model}-DS" for model in (
                             "faster", "fast", "2x12", "4x12", "4x16")})
        plane = np.array(INPUT, np.float32) / 255
        for f in files:
            layers = load_glsl(f)
            packed = pack_metal(layers)
            self.assertEqual(packed, (vendor.ROOT / "assets/cunny/metal" / (f.stem+".cny")).read_bytes())
            self.assertEqual(packed[:4], b"CNY2" if f.stem in (
                "CuNNy-faster-DS", "CuNNy-fast-DS") else b"CNY1")
            np.testing.assert_allclose(upscale_y(layers, plane), unpack_reference(packed, plane),
                                       atol=2e-6, rtol=0)

    def test_native_size_is_box_of_the_float_model_before_quantization(self):
        g = golden()
        h, w = g["height"], g["width"]
        self.assertEqual(set(g["nativeExpected"]), {f.stem for f in self.ds_files()})
        for f in self.ds_files():
            ref = unpack_reference(pack_metal(load_glsl(f)), np.array(INPUT, np.float32)/255)
            pooled = sum(ref[dy::2, dx::2] for dy in (0, 1) for dx in (0, 1)) / 4
            self.assertEqual(pooled.shape, (h, w))
            expected = np.rint(pooled.clip(0, 1)*255).astype(int).ravel().tolist()
            self.assertEqual(expected, g["nativeExpected"][f.stem])
            self.assertNotEqual(expected, g["input"])

    def test_locked_assets(self):
        self.assertGreater(vendor.process(None, False), 0)

    def test_pack_against_scalar_abi_consumer(self):
        plane = np.array(INPUT, np.float32)/255
        model = load_glsl(self.shader())
        np.testing.assert_allclose(upscale_y(model, plane), unpack_reference(pack_metal(model), plane),
                                   atol=1e-6, rtol=0)

    def test_content_based_golden_for_every_native_asset(self):
        self.assertEqual(golden(), json.loads((vendor.ROOT / "assets/cunny/metal/goldens.json").read_text()))

    def test_missing_tap_rejected(self):
        src = self.shader().read_text()
        self.assertIn("r0 += V4(", src)
        with self.assertRaises(ValueError):
            parse_glsl(src.replace("r0 += V4(", "lost += V4(", 1))

    def test_quantized_source_cannot_be_substituted(self):
        with self.assertRaises(ValueError):
            parse_glsl(self.shader().read_text().replace("void hook()", "spirv_instruction\nvoid hook()", 1))

    def test_unsupported_activation_not_encoded_as_clamp(self):
        layers = load_glsl(self.shader())
        layers[0].activation = "max"
        with self.assertRaisesRegex(ValueError, "clipped"):
            pack_metal(layers)

    def test_mixed_storage_rounding_on_asymmetric_inputs(self):
        # FP32 arithmetic with rounded inter-stage storage; this is a numerical
        # storage sensitivity check, not an actual FP16 Metal/GPU execution.
        rng = np.random.default_rng(42)
        planes = [np.asarray(INPUT, np.float32)/255, rng.uniform(size=(17,13)).astype("f4"),
                  np.zeros((1,1), "f4"), np.ones((1,1), "f4")]
        for f in (vendor.ROOT / "assets/cunny").glob("*/float/*.glsl"):
            layers = load_glsl(f)
            rgb = layers[0].cin == 3
            samples = [np.repeat(plane[:, :, None], 3, axis=2) for plane in planes] + [
                RGB_INPUT.astype("f4")/255] if rgb else planes
            up = upscale_rgb if rgb else upscale_y
            for plane in samples:
                expected = up(layers, plane)
                storage = up(layers, plane, half_storage=True)
                self.assertLess(float(np.max(np.abs(expected-storage))), 1/1000)
                quant = lambda a: np.rint(a.clip(0,1)*255).astype(int)
                self.assertLessEqual(np.max(abs(quant(expected)-quant(storage))), 1)

    def test_five_nvl_graphs_match_their_metal_packs_and_reference(self):
        graphs = {
            "veryfast": [1, 8, 8, 4, 4],
            "faster": [1, 8, 8, 8, 4],
            "fast": [1, 12, 12, 8, 4],
            "4x12": [3, 12, 12, 12, 12, 12, 12],
            "4x16": [3, 16, 16, 16, 16, 16, 12],
        }
        directory = vendor.ROOT / "assets/cunny/nvl/float"
        self.assertEqual({f.stem for f in directory.glob("*.glsl")},
                         {f"CuNNy2-{name}-NVL" for name in graphs})
        np.testing.assert_array_equal(RGB_INPUT.astype(int) @ [2126, 7152, 722], 1280000)
        rgb = RGB_INPUT.astype(np.float32)/255
        luma = np.asarray(INPUT, np.float32)/255
        g = golden()
        ds_only = {*g["nativeExpected"], *g["sharpExpected"]}
        q = lambda out: np.rint(out.clip(0,1)*255).astype(int).ravel().tolist()
        seen = set()
        for name, dims in graphs.items():
            stem = f"CuNNy2-{name}-NVL"
            with self.subTest(model=stem):
                path = directory / (stem + ".glsl")
                layers = load_glsl(path)
                self.assertEqual([(layer.cin, layer.cout) for layer in layers],
                                 list(zip(dims, dims[1:])))
                self.assertEqual([layer.activation for layer in layers],
                                 ["clamp"] * (len(layers)-1) + ["linear"])
                blob = (vendor.ROOT / "assets/cunny/metal" / (stem + ".cny")).read_bytes()
                self.assertNotIn(blob, seen)  # presets are different checkpoints
                seen.add(blob)
                is_rgb = dims[0] == 3
                self.assertEqual(blob[:4], b"CNY3" if is_rgb else b"CNY1")
                self.assertEqual(pack_metal(layers), blob)
                self.assertNotIn(stem, ds_only)
                plane = rgb if is_rgb else luma
                oracle = unpack_reference(blob, plane)
                result = (upscale_rgb if is_rgb else upscale_y)(layers, plane)
                np.testing.assert_allclose(result, oracle, atol=2e-6, rtol=0)
                if is_rgb:
                    # An isoluma edge is invisible to a luma CNN, but these
                    # checkpoints emit distinct nonlinear RGB residuals.
                    residual = result - resize_linear(rgb, 14, 10)
                    self.assertGreater(float(abs(residual).max()), .01)
                    for a,b in [(0,1),(0,2),(1,2)]:
                        # 4x12 is subtler on this fixture; retain a threshold
                        # above numerical noise rather than ranking models.
                        self.assertGreater(float(abs(residual[:,:,a]-residual[:,:,b]).max()), .0005)
                    self.assertEqual(q(oracle), g["rgbExpected"][stem])
                    frac = g["rgbFractionalExpected"][stem]
                    self.assertEqual((frac["width"], frac["height"]), (10, 7))
                    self.assertEqual(q(resize_lanczos(oracle, 10, 7)), frac["rgb"])
                    self.assertNotIn(stem, g["expected"])
                else:
                    self.assertEqual(q(oracle), g["expected"][stem])
                    self.assertNotIn(stem, g["rgbExpected"])
                    self.assertNotIn(stem, g["rgbFractionalExpected"])

    def test_rgb_import_rejects_wrong_channel_or_shuffle(self):
        text = (vendor.ROOT / vendor.nvl.SOURCE).read_text()
        for bad in [text.replace("shared V3 G", "shared F G", 1),
                    text.replace("vec3(r0.y, r1.y, r2.y)", "vec3(r0.x, r1.y, r2.y)", 1),
                    text.replace(" : in (3x16)", " : in (1x16)", 1)]:
            with self.assertRaises(ValueError):
                parse_glsl(bad)

    def test_singlepixel_and_border(self):
        layers = load_glsl(self.shader())
        for plane in [np.array([[0.]], np.float32), np.array([[0., .3, 1.]], np.float32)]:
            out = upscale_y(layers, plane)
            self.assertEqual(out.shape, (plane.shape[0]*2, plane.shape[1]*2))
            np.testing.assert_allclose(out, unpack_reference(pack_metal(layers), plane), rtol=0, atol=1e-6)


if __name__ == "__main__":
    unittest.main()
