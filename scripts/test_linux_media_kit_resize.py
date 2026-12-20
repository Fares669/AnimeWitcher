#!/usr/bin/env python3
"""Exercise the locked Linux plugin's real libmpv software resize handoff.

Usage: python3 scripts/test_linux_media_kit_resize.py PLUGIN_ROOT ENGINE_DIR
Requires Linux development headers for GTK, epoxy and libmpv and the Flutter
Linux engine SDK. ENGINE_DIR must contain flutter_linux/ and libflutter_linux_gtk.so.
The texture registrar is an in-process test double, not a Flutter window or GPU.
"""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile


def main():
    plugin, engine = (Path(arg).resolve() for arg in sys.argv[1:])
    root = Path(__file__).resolve().parents[1]
    if "version: 2.0.1" not in (plugin / "pubspec.yaml").read_text().splitlines():
        raise SystemExit("MediaKit resize witness requires media_kit_video 2.0.1")
    with tempfile.TemporaryDirectory(prefix="animewitcher-linux-texture-") as tmp:
        folder = Path(tmp)
        stage = folder / "plugin"
        shutil.copytree(plugin / "linux", stage)
        subprocess.run(["git", "apply", "--unidiff-zero", str(root / "linux/media_kit/resize_continuity.patch")],
                       cwd=stage, check=True)
        video = folder / "synthetic.y4m"
        w, h = 128, 72
        luma = bytes(185 if (x // 16 + y // 9) % 2 else 80
                     for y in range(h) for x in range(w))
        chroma = bytes([128]) * (w * h // 2)
        video.write_bytes(f"YUV4MPEG2 W{w} H{h} F24:1 Ip A1:1 C420jpeg\n".encode()
                          + (b"FRAME\n" + luma + chroma) * 24)
        executable = folder / "resize_probe"
        an = os.environ.get
        flags = shlex.split(subprocess.check_output(
            ["pkg-config", "--cflags", "--libs", "gtk+-3.0", "epoxy"], text=True
        ))
        mpv_flags = shlex.split(an("MPV_FLAGS") or subprocess.check_output(
            ["pkg-config", "--cflags", "--libs", "mpv"], text=True
        ))
        subprocess.run([
            an("CXX", "c++"), "-std=c++17", "-Wall", "-Werror",
            f"-I{engine}", f"-I{stage}", f"-Wl,-rpath,{engine}",
            str(root / "scripts/fixtures/linux_media_kit_resize.cc"),
            *(str(stage / f"{stem}.cc") for stem in
              ("video_output", "video_output_manager", "texture_sw", "texture_gl")),
            *flags, *mpv_flags, str(engine / "libflutter_linux_gtk.so"),
            "-o", str(executable),
        ], check=True)
        subprocess.run([str(executable), str(video)], check=True)


if __name__ == "__main__":
    main()
