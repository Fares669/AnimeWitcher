"""Install and verify the official, pinned Windows x64 libmpv."""
from __future__ import annotations

import argparse
import ctypes
import hashlib
import os
from pathlib import Path
import shutil
import sys
import tempfile
from urllib.request import urlopen
import zipfile


VERSION = "0.42.0"
ARCHIVE = f"libmpv-v{VERSION}-x86_64-w64-mingw32-lgpl.zip"
URL = f"https://github.com/mpv-player/mpv/releases/download/v{VERSION}/{ARCHIVE}"
ARCHIVE_SHA256 = "8e5f77430efc53ef175804ba6618527e3af0448a0dcabf04d3cc72659d1a6fce"
DLL = "libmpv-2.dll"
DLL_SHA256 = "94fb87247732c59915cd59808bc582e843a71c22214b7b6c1e5563aa8149cef4"
LICENSE = "libmpv-LICENSE.LGPL"
LICENSE_SHA256 = "72b672113d642cbb8ef5dcc76938db801983c56e50b1400ab930f1a64d6dc8d9"


def check_sha256(path: Path, expected: str) -> None:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    actual = digest.hexdigest()
    if actual != expected:
        raise ValueError(f"{path.name}: expected SHA-256 {expected}, got {actual}")


def verify_bundle(directory: Path) -> Path:
    dll = directory / DLL
    check_sha256(dll, DLL_SHA256)
    check_sha256(directory / LICENSE, LICENSE_SHA256)
    return dll


def probe_runtime(dll: Path) -> None:
    # CI runs this against the DLL Flutter actually bundled, rather than a
    # library left in the download cache or somewhere on PATH.
    mpv = ctypes.CDLL(str(dll.resolve()))
    mpv.mpv_client_api_version.restype = ctypes.c_ulong
    if mpv.mpv_client_api_version() >> 16 != 2:
        raise RuntimeError("The bundled libmpv does not have client ABI 2")
    mpv.mpv_create.restype = ctypes.c_void_p
    mpv.mpv_destroy.argtypes = [ctypes.c_void_p]
    mpv.mpv_destroy.restype = None
    mpv.mpv_set_option_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p, ctypes.c_char_p]
    mpv.mpv_initialize.argtypes = [ctypes.c_void_p]
    mpv.mpv_get_property_string.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
    mpv.mpv_get_property_string.restype = ctypes.c_void_p
    mpv.mpv_free.argtypes = [ctypes.c_void_p]
    mpv.mpv_free.restype = None
    # The Flutter texture renderer requires these entrypoints as well.
    for symbol in ("mpv_render_context_create", "mpv_render_context_render"):
        getattr(mpv, symbol)
    handle = mpv.mpv_create()
    if not handle:
        raise RuntimeError("mpv_create failed")
    try:
        for key, value in ((b"config", b"no"), (b"vo", b"null"), (b"ao", b"null")):
            if mpv.mpv_set_option_string(handle, key, value) < 0:
                raise RuntimeError(f"Could not configure libmpv smoke probe: {key!r}")
        if mpv.mpv_initialize(handle) < 0:
            raise RuntimeError("mpv_initialize failed")
        version = mpv.mpv_get_property_string(handle, b"mpv-version")
        if not version:
            raise RuntimeError("Could not read the bundled mpv version")
        try:
            actual = ctypes.string_at(version).decode()
        finally:
            mpv.mpv_free(version)
        if actual != f"mpv v{VERSION}":
            raise RuntimeError(f"Expected mpv v{VERSION}, got {actual}")
    finally:
        mpv.mpv_destroy(handle)


def prepare(directory: Path, archive: Path | None = None) -> Path:
    directory = directory.resolve()
    directory.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=directory, prefix="mpv-stage-") as temp:
        staging = Path(temp)
        if archive is None:
            archive = staging / ARCHIVE
            with urlopen(URL, timeout=90) as response, archive.open("wb") as target:
                shutil.copyfileobj(response, target)
        check_sha256(archive, ARCHIVE_SHA256)
        with zipfile.ZipFile(archive) as source:
            for member, name in ((DLL, DLL), ("LICENSE.LGPL", LICENSE)):
                with source.open(member) as binary, (staging / name).open("wb") as target:
                    shutil.copyfileobj(binary, target)
        verify_bundle(staging)
        for name in (DLL, LICENSE):
            (staging / name).replace(directory / name)
    return verify_bundle(directory)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    install = commands.add_parser("prepare")
    install.add_argument("directory", type=Path)
    install.add_argument("--archive", type=Path, help="Reuse a local copy of the exact official ZIP")
    verify = commands.add_parser("verify")
    verify.add_argument("directory", type=Path)
    args = parser.parse_args()
    if args.command == "prepare":
        dll = prepare(args.directory, args.archive)
        if env_file := os.environ.get("GITHUB_ENV"):
            with Path(env_file).open("a", encoding="utf-8") as file:
                file.write(f"ANIMEWITCHER_WINDOWS_MPV_DLL={dll}\n")
    else:
        dll = verify_bundle(args.directory)
        if sys.platform == "win32":
            probe_runtime(dll)
    print(f"Verified mpv v{VERSION} archive or bundle: {dll}")


if __name__ == "__main__":
    main()
