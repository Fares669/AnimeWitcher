"""Offline digest and archive handling tests for the pinned mpv bootstrap."""
from pathlib import Path
import hashlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import windows_mpv


def digest(value: bytes) -> str:
    return hashlib.sha256(value).hexdigest()


class WindowsMpvTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.archive = self.root / "example.zip"
        self.output = self.root / "stage"
        self.dll_bytes = b"fixture for the exact expected DLL"
        self.license_bytes = b"fixture for the exact expected license"
        with zipfile.ZipFile(self.archive, "w") as archive:
            archive.writestr(windows_mpv.DLL, self.dll_bytes)
            archive.writestr("LICENSE.LGPL", self.license_bytes)
            archive.writestr("../do-not-extract", b"not an allowlisted archive member")

    def pins(self, **overrides):
        pins = dict(
            ARCHIVE_SHA256=digest(self.archive.read_bytes()),
            DLL_SHA256=digest(self.dll_bytes),
            LICENSE_SHA256=digest(self.license_bytes),
        )
        return patch.multiple(windows_mpv, **(pins | overrides))

    def test_extracts_only_the_binary_and_license(self):
        with self.pins():
            dll = windows_mpv.prepare(self.output, self.archive)
            self.assertEqual(dll.read_bytes(), self.dll_bytes)
            self.assertEqual((self.output / windows_mpv.LICENSE).read_bytes(), self.license_bytes)
            self.assertEqual(windows_mpv.verify_bundle(self.output), dll)
            self.assertEqual(
                {p.name for p in self.output.iterdir()},
                {windows_mpv.DLL, windows_mpv.LICENSE},
            )
            self.assertFalse((self.root / "do-not-extract").exists())

    def test_rejects_an_archive_or_dll_with_the_wrong_digest(self):
        for key in ("ARCHIVE_SHA256", "DLL_SHA256"):
            with self.subTest(key=key):
                with self.pins(**{key: "0" * 64}), self.assertRaises(ValueError):
                    windows_mpv.prepare(self.output, self.archive)
                self.assertFalse((self.output / windows_mpv.DLL).exists())

    def test_rejects_a_modified_bundled_dll_or_license(self):
        with self.pins():
            for name in (windows_mpv.DLL, windows_mpv.LICENSE):
                with self.subTest(name=name):
                    windows_mpv.prepare(self.output, self.archive)
                    (self.output / name).write_bytes(b"modified build output")
                    with self.assertRaises(ValueError):
                        windows_mpv.verify_bundle(self.output)


if __name__ == "__main__":
    unittest.main()
