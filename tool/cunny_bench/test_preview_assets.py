"""Integrity checks for the *bundled* lossless preview pixels. No GPU required."""

import hashlib
import json
from pathlib import Path
import unittest

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]


class PreviewAssets(unittest.TestCase):
    def test_receipts_cover_every_ui_pair(self):
        manifest = json.loads(
            (ROOT / "docs/cunny/benchmarks/preview-samples.json").read_text()
        )
        rows = manifest["renders"]
        folder = ROOT / "assets/images/upscaling"
        self.assertEqual({p.stem for p in folder.glob("*.webp")}, set(rows))
        self.assertEqual(len(rows), 47)
        self.assertEqual(manifest["source_asset"], "assets/images/anime4k_sample.jpg")
        source = ROOT / manifest["source_asset"]
        self.assertEqual(
            hashlib.sha256(source.read_bytes()).hexdigest(),
            manifest["source_asset_sha256"],
        )
        self.assertEqual(manifest["native_output"], manifest["source"])
        self.assertEqual(
            [x * 2 for x in manifest["native_crop"]], manifest["upscale_crop"]
        )

        for name, row in rows.items():
            path = folder / (name + ".webp")
            with self.subTest(name=name), Image.open(path) as image:
                original = name.endswith("original")
                native = name.startswith("native-")
                base = rows["native-original" if native else "original"]
                self.assertEqual(
                    image.size,
                    tuple(manifest["native_output" if native else "upscale_output"]),
                )
                rgb = hashlib.sha256(image.convert("RGB").tobytes()).hexdigest()
                self.assertEqual(rgb, row["rgb_sha256"])
                self.assertEqual(
                    hashlib.sha256(path.read_bytes()).hexdigest(), row["webp_sha256"]
                )
                self.assertEqual((row["registered_passes"] == 0), original)
                if not original:
                    self.assertNotEqual(base["rgb_sha256"], rgb)


if __name__ == "__main__":
    unittest.main()
