"""Verify real MediaKit staging with LF and Windows-style Git checkouts."""

import argparse
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
PATCH = Path("windows/media_kit/resize_continuity.patch")
INSTALLER = Path("windows/media_kit/install_resize_patch.cmake")
SOURCES = (
    "angle_surface_manager.cc",
    "angle_surface_manager.h",
    "video_output.cc",
    "video_output.h",
)


def lf(data):
    return data.replace(b"\r\n", b"\n")


def verify_checkout(folder, plugin, cmake, autocrlf, original_patch, expected):
    checkout = folder / f"Checkout {autocrlf}"
    checkout.mkdir()
    tracked = [PATCH, INSTALLER]
    if (ROOT / ".gitattributes").is_file():
        tracked.append(Path(".gitattributes"))
    for relative in tracked:
        path = checkout / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(lf((ROOT / relative).read_bytes()))
    sentinel = "ordinary-text.txt"
    (checkout / sentinel).write_bytes(b"ordinary text\n")
    subprocess.run(["git", "init", "-q"], cwd=checkout, check=True)
    subprocess.run(
        ["git", "-c", "core.autocrlf=false", "add", "--",
         *[path.as_posix() for path in tracked], sentinel],
        cwd=checkout, check=True,
    )
    # Force fresh checkout bytes, not Git's same-stat working-tree shortcut.
    for path in (PATCH, INSTALLER, Path(sentinel)):
        (checkout / path).unlink()
    subprocess.run(
        ["git", "-c", f"core.autocrlf={autocrlf}", "checkout-index", "-f", "-a"],
        cwd=checkout, check=True,
    )
    # Prove that Git really performed the checked-out text conversion.
    assert (checkout / sentinel).read_bytes() == (
        b"ordinary text\r\n" if autocrlf == "true" else b"ordinary text\n"
    )

    win = checkout / "windows"
    flutter = win / "flutter"
    installed = flutter / "ephemeral/.plugin_symlinks/media_kit_video"
    shutil.copytree(plugin / "windows", installed / "windows")
    shutil.copyfile(plugin / "pubspec.yaml", installed / "pubspec.yaml")
    stock = {name: (installed / "windows" / name).read_bytes() for name in SOURCES}
    (flutter / "generated_plugins.cmake").write_text(
        "foreach(plugin IN LISTS FLUTTER_PLUGIN_LIST)\n"
        "  add_subdirectory(flutter/ephemeral/.plugin_symlinks/${plugin}/windows plugins/${plugin})\n"
        "endforeach()\n",
        encoding="utf-8",
    )
    (win / "CMakeLists.txt").write_text(
        'cmake_minimum_required(VERSION 3.14)\n'
        'project(WindowsPreviewPluginCheck NONE)\n'
        'include(media_kit/install_resize_patch.cmake)\n'
        'animewitcher_stage_media_kit_video(plugin_rules)\n',
        encoding="utf-8",
    )
    build = checkout / f"Build output {autocrlf}"
    for _ in range(2):
        subprocess.run(
            [cmake, "-S", str(win), "-B", str(build)],
            cwd=checkout, check=True,
        )
        staged = build / "animewitcher_media_kit_video"
        for name in SOURCES:
            assert lf((staged / name).read_bytes()) == expected[name], name
            assert (installed / "windows" / name).read_bytes() == stock[name], name
        assert (checkout / PATCH).read_bytes() == original_patch
    print(f"PASS core.autocrlf={autocrlf}: unchanged LF patch and identical staging twice")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("locked_package", type=lambda path: Path(path).resolve())
    parser.add_argument("--cmake", default="cmake")
    args = parser.parse_args()
    original_patch = lf((ROOT / PATCH).read_bytes())
    with tempfile.TemporaryDirectory(prefix="aw-windows-preview-") as work:
        folder = Path(work)
        expected_dir = folder / "Expected patched source"
        shutil.copytree(args.locked_package / "windows", expected_dir)
        expected_patch = folder / "expected.patch"
        expected_patch.write_bytes(original_patch)
        subprocess.run(
            ["git", "-c", "core.autocrlf=false", "apply",
             "--whitespace=nowarn", str(expected_patch)],
            cwd=expected_dir,
            env={**os.environ, "GIT_CEILING_DIRECTORIES": str(folder)},
            check=True,
        )
        expected = {name: lf((expected_dir / name).read_bytes()) for name in SOURCES}
        for autocrlf in ("false", "true"):
            verify_checkout(folder, args.locked_package, args.cmake,
                            autocrlf, original_patch, expected)


if __name__ == "__main__":
    main()
