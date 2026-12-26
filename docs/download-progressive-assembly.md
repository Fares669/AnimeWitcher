# Progressive assembly for multipart downloads

Progressive assembly is the normal behavior for multipart downloads on this
branch. There is no user setting or build flag to switch it off. This does
not change the user's controls: pause, resume, and cancel remain available.

* iOS uses AnimeWitcher's durable coordinator for validated ranges.
* Android keeps version 9.8.1 of the downloader's native task runner.
* Linux, Windows, and macOS keep that package version's desktop Dart owner.
* Single-part downloads and servers without a usable multipart path do not
  use early assembly. No direct byte network engine was added.

A worker copies only a **fully downloaded, validated, writer-settled** range
to its offset; ordinary networking is still owned by background_downloader.
Original part files remain the resume evidence until publication. Scratch is
not an authority and never substitutes for the package's pause checkpoints
or for iOS's independent live-file hash and durable ready marker. Missing
space evidence, occupied destinations, or a stale/changed input must not
cause an overwrite or deletion of another file. If early staging isn't safe
or isn't useful, the regular final assembler reads the original parts.
Per-range allocation is bounded; the combined stage can still approach an
extra output file in space and can contend with the active downloader.

A Linux 128 MiB fixture for the iOS coordinator staged 112 MiB before the
last range and reduced the median wait after the last part from 2.47 to
2.16 s in quiet conditions; some concurrent I/O samples regressed. Those
measurements do not apply to all platforms or promise better network speed.
Device checks for iOS lock-screen suspension, macOS/Windows filesystems and
Android WorkManager stop/restart remain distinct from Linux fixtures.

The exact [vendored downloader version and source](../packages/background_downloader/UPSTREAM.md)
are recorded with the license and iOS checksums.
