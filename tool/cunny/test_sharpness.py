"""Numerical and tile-bound tests; do not imply Apple hardware validation."""
import unittest

import numpy as np

from goldens import INPUT, ROOT, golden
from reference import DS_SHARPNESS, load_glsl, sharpen_ds_y, upscale_y


class DsSharpnessTests(unittest.TestCase):
    def test_bounds_and_constant_luma(self):
        rng = np.random.default_rng(1080)
        p = rng.uniform(-0.15, 1.15, size=(17, 15)).astype(np.float32)
        flat = np.full((9, 7), 0.367, np.float32)
        self.assertIs(sharpen_ds_y(p, "original"), p)
        for name, (amount, limit) in DS_SHARPNESS.items():
            np.testing.assert_array_equal(sharpen_ds_y(flat, name), flat)
            y = sharpen_ds_y(p, name)
            self.assertLessEqual(np.abs(y - p).max(), limit + 1e-7)
            self.assertGreater(np.abs(y - p).max(), 0.01)
            h, w = p.shape
            for j in range(h):
                for i in range(w):
                    c = p[j, i]
                    n = p[max(0, j - 1), i]
                    s = p[min(h - 1, j + 1), i]
                    l = p[j, max(0, i - 1)]
                    r = p[j, min(w - 1, i + 1)]
                    d = max(-limit, min(limit, amount * (c - (n+s+l+r)/4)))
                    bounded = max(min(c,n,s,l,r), min(max(c,n,s,l,r), c+d))
                    self.assertAlmostEqual(y[j, i], bounded, places=6)

    def test_goldens_distinguish_the_hardware_gate_from_ignored_modes(self):
        g = golden()
        self.assertEqual(len(g["sharpExpected"]), 5)
        for ds, outputs in g["sharpExpected"].items():
            self.assertTrue(ds.endswith("-DS"))
            self.assertEqual(set(outputs), set(DS_SHARPNESS))
            plane = np.asarray(INPUT, np.float32) / 255
            layers = load_glsl(ROOT / "assets/cunny/ds/float" / (ds + ".glsl"))
            mixed2x = upscale_y(layers, plane, half_storage=True)
            h, w = plane.shape
            mixed1x = mixed2x.reshape(h, 2, w, 2).mean(axis=(1,3))
            for size, base in (("nativeSize", g["nativeExpected"][ds]),
                               ("upscaled", g["expected"][ds])):
                p = np.asarray(base)
                l = np.asarray(outputs["light"][size])
                m = np.asarray(outputs["medium"][size])
                self.assertEqual(l.shape, p.shape)
                self.assertEqual(m.shape, p.shape)
                # The actual Metal gate allows two codes numerical error.
                # Demand a witness outside that tolerance for an ignored mode
                # and outside tolerance even after simulated FP16 storage
                # is given to a wrongly selected sharpen amount.
                self.assertGreater(np.abs(l - p).max(), 2)
                self.assertGreater(np.abs(m - p).max(), 2)
                mixed = mixed1x if size == "nativeSize" else mixed2x
                for mode, ok, wrong in (("light", l, m), ("medium", m, l)):
                    quantized = np.rint(sharpen_ds_y(mixed, mode).clip(0, 1)*255).astype(int).ravel()
                    self.assertLessEqual(np.abs(quantized - ok).max(), 1)
                    self.assertGreater(np.abs(quantized - wrong).max(), 2)

    def test_tile_span_covers_axial_and_fractional_neighbors(self):
        sizes = [(n, n) for n in range(1, 257)]
        for n in [*range(1,257),719,1021,1079,1080,1920,3840,4096]:
            # Include exact grid and extremal near-threshold/partial groups.
            sizes += [(2*n,out) for out in range(13*n//10+1, 2*n+1)
                      if n <= 256 or out in {13*n//10+1, 3*n//2, 2*n-1, 2*n}]
        for lattice, dst in sizes:
            samples = (np.arange(dst,dtype=np.float32)+np.float32(0.5)) * +                (np.float32(lattice)/np.float32(dst)) - np.float32(0.5)
            center = np.floor(samples).astype(int)
            first = (np.arange(dst) // 8) * 8
            last = np.minimum(first + 7, dst - 1)
            lo, hi = center[first] - 1, center[last] + 1 + (lattice != dst)
            self.assertLessEqual((hi-lo).max()+1, 16)
            self.assertGreaterEqual((center-lo).min(), 1)
            self.assertLessEqual((center-hi).max(), -1-(lattice!=dst))


if __name__ == "__main__":
    unittest.main()
