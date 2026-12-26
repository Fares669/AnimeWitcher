"""Build the same disposable plugin copy that CocoaPods compiles."""

import os
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[2]
RELATIVE_SOURCES = Path("ios/background_downloader/Sources/background_downloader")


def stage_plugin_sources(scratch: Path) -> Path:
    """Never patch the fixture or the checked-in vendor in place."""
    plugin = Path(
        os.environ.get("BACKGROUND_DOWNLOADER_PLUGIN_ROOT")
        or ROOT / "packages/background_downloader"
    )
    vendor = scratch / "packages/background_downloader"
    vendor.mkdir(parents=True)
    shutil.copytree(plugin / "ios", vendor / "ios")
    shutil.copy2(plugin / "pubspec.yaml", vendor)
    shutil.copy2(plugin / "LICENSE", vendor)
    ios = scratch / "ios"
    link = ios / ".symlinks/plugins/background_downloader"
    link.parent.mkdir(parents=True)
    link.symlink_to(vendor, target_is_directory=True)

    subprocess.run(
        [
            os.environ.get("RUBY", "ruby"), "-e",
            """
app_ios, ios = ARGV
%w[build_copy compatibility_version continued_session_patch range_resume_patch
   chunk_updates_patch resume_patch].each do |name|
  require File.join(app_ios, "downloader_#{name}.rb")
end

build_copy = stage_background_downloader_ios_build_copy(ios)
write_downloader_compatibility_version(build_copy)
patch_background_downloader_continued_session(build_copy)
patch_background_downloader_range_resume(build_copy)
sources = File.join(build_copy, 'ios/background_downloader/Sources/background_downloader')
patch_background_downloader_chunk_updates(sources)
patch_background_downloader_resumable_failures(sources)
""", str(ROOT / "ios"), str(ios),
        ],
        check=True, timeout=45,
    )
    return link.resolve(strict=True) / RELATIVE_SOURCES
