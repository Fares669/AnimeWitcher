"""Deterministic metrics, input identity, clip branch pin and receipt gates."""

from pathlib import Path
import hashlib
import json
import unittest

import numpy as np
from PIL import Image

from fixture import planes, scene, low_source
from run import quality

DOC = Path(__file__).resolve().parents[2] / "docs/cunny/benchmarks"


class Metrics(unittest.TestCase):
    def test_constant_one_code_luma_error(self):
        a = np.full((139, 38), 64, np.uint8)
        p, s = quality(a, a + 1)
        self.assertAlmostEqual(p, 20 * np.log10(219), places=4)
        self.assertTrue(0.999 < s < 1)
        self.assertEqual(quality(a, a), (None, 1.0))

    def test_known_bt709_and_centered_chroma(self):
        y, u, v = planes(Image.new("RGB", (12, 10), "red"), True)
        self.assertEqual(y.min(), 63)
        self.assertTrue(np.all(u == 102))
        self.assertTrue(np.all(v == 240))
        self.assertEqual(u.shape, (5, 6))

    def test_clean_compressed_dark_pan_and_repeat(self):
        im = scene((256, 144))
        lo = low_source(im, (128, 72), "clean")
        self.assertNotEqual(
            lo.tobytes(), low_source(im, (128, 72), "compressed").tobytes()
        )
        self.assertNotEqual(im.tobytes(), scene((256, 144), "dark").tobytes())
        pan = scene((256, 144), "clean", 9).tobytes()
        self.assertNotEqual(im.tobytes(), pan)
        self.assertEqual(pan, scene((256, 144), "clean", 9).tobytes())

    def test_receipt_identity(self):
        rows = json.loads((DOC / "measurements.json").read_text())["results"]
        self.assertEqual(len(rows), 35)
        self.assertEqual(sum(len(r["preparations"]) for r in rows), 127)
        for r in rows:
            self.assertEqual(r["status"], "measured")
            if "repeat" in r["scores"]:
                self.assertTrue(r["repeat_bit_identical"])
                self.assertNotEqual(
                    r["scores"]["clean"]["rgb_sha256"],
                    r["scores"]["compressed"]["rgb_sha256"],
                )
            if r["model"] != "off":
                self.assertGreater(r["registered_passes"], 0)
                off = next(
                    k for k in rows if k["case"] == r["case"] and k["model"] == "off"
                )
                self.assertEqual(off["input_sha256"], r["input_sha256"])
                self.assertNotEqual(
                    off["scores"]["clean"]["rgb_sha256"],
                    r["scores"]["clean"]["rgb_sha256"],
                )

    def test_movie_pairs(self):
        for name in ("morevna", "namakura"):
            payload = json.loads((DOC / (name + ".json")).read_text())
            self.assertEqual(len(payload["timestamp_seconds"]), 5)
            self.assertGreater(len(set(payload["input_yuv420_sha256"])), 2)
            models = payload["models"]
            self.assertEqual(len(models), 4)
            for key, model in models.items():
                frames = model["per_frame"]
                self.assertEqual(len(frames), 5)
                for frame in frames:
                    self.assertGreater(frame["psnr_y_db"], 20)
                if key != "off":
                    self.assertGreater(frames[0]["registered_passes"], 0)
                    self.assertNotEqual(
                        frames[0]["rgb_sha256"],
                        models["off"]["per_frame"][0]["rgb_sha256"],
                    )

    def test_preview_hash_and_lpips_control(self):
        lp = json.loads((DOC / "lpips.json").read_text())
        self.assertEqual(lp["distances"]["reference"], 0.0)
        for name, digest in lp["images"].items():
            p = DOC / "visual" / (name + ".png")
            self.assertEqual(hashlib.sha256(p.read_bytes()).hexdigest(), digest)
            with Image.open(p) as im:
                self.assertEqual(im.size, (256, 256))


if __name__ == "__main__":
    unittest.main()
