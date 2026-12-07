# Anime4K-only playback

The former model option is removed from the UI, settings, app assets, Dart/Metal
runtime and Apple linker integration. Removed or unknown saved engine values
resolve to Off without replacing the user's saved Anime4K mode, size, shader
folder, or adaptive line level. Existing saved Anime4K on/off behavior survives.
The original Anime4K dialog and player sheet are used; line darkening adds
five independent SDR levels, including when Anime4K is off (subject to renderer
support). The first launch does not load any retired model.

This change keeps the known-good iOS chroma exception, the paused redraw, and
Classic source-grid/fitted-drawable behavior. Apple framework binaries and
headers are unchanged. Windows preview/release already pins mpv 0.42.0; Linux
uses its installed libmpv. The Android Gradle bundle is still the pinned
MediaKit v1.1.11 archive. The renderer experiment is not a production switch.

The experimental Linux comparison built upstream mpv 0.42.0 (client API 2.6)
and post-merge revision `37d7b139af0a00027b46b2435fa7d108014c820f` (2.7). On
matched 720p SDR frames in an embedded OpenGL software host, stable 0.42 and
2.7 explicitly set to `gpu` were identical for Off and Restore S. In the 2.7
build, `gpu-next` differed by at most two RGB codes from `gpu` and did not
improve reference similarity in that comparison. These results do not imply
device parity or speed; the iOS VideoToolbox decoder/color chart and
hardware-guided test order remain in [the device gate](video-quality-device-gate.md).

For a small phone, begin with a single Restore S. A/M or B/S can fit different
sources. Comparisons across four works showed no single winner on the tested
blurred scenes. No default was promoted based on these tests.
