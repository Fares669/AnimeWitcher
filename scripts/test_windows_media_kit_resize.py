"""Generate and run the Windows MediaKit lifecycle witness with the real patch."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("locked_package", type=Path)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="aw-windows-resize-") as work:
        work = Path(work)
        staged = work / "plugin"
        shutil.copytree(args.locked_package / "windows", staged)
        patch = ROOT / "windows/media_kit/resize_continuity.patch"
        subprocess.run(["git", "apply", str(patch)], cwd=staged, check=True)
        code = "\n".join(
            re.sub(r"^#include .*\n", "", (staged / file).read_text(), flags=re.M)
            for file in ("video_output.h", "video_output.cc")
        )
        template = (ROOT / "scripts/fixtures/windows_media_kit_resize.cc").read_text()
        witness = work / "witness.cc"
        witness.write_text(template.replace("// INSERT_VIDEO_OUTPUT", code))
        executable = work / "witness"
        subprocess.run(
            [os.environ.get("CXX", "c++"), "-std=c++17", "-Wall", "-Wextra",
             "-Wno-reorder", str(witness), "-o", str(executable)],
            check=True,
        )
        subprocess.run([executable], check=True)


if __name__ == "__main__":
    main()
