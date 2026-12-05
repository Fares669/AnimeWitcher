# On-demand in-app original/effect comparison

The unified picture settings start the renderer only when the comparison is
opened. Both sides come from the same existing `assets/images/anime4k_sample.jpg`.
They use matching dimensions and full framing. The original shows the
decoded still at its normal scale, not a second filter pass. The input is prepared at
256×256; Anime4K and CuNNy SOFT use 512×512 and CuNNy DS can also retain
256×256. The current engine, model or Anime4K tier, DS scale, and DS
sharpness select the render. Moving the divider changes the clip only: it
does not rerender, decode a new file, or update playback settings.

The preview runs independently from the episode player. It uses the actual
Metal kernels on supported Apple builds, or a separately admitted libmpv
renderer when available. On libmpv, a short sequence of at most five
identical rasters warms the offscreen renderer; the job returns after its
first valid result. It does not paint a plain scaled image as if
neural processing ran. Unsupported devices display an unavailable result.
There is no network dependency: the Anime4K fallback cache is materialized
from the exact pinned MIT release archive, outside the playback shader
directory, without changing settings. The shader packs already bundled
for CuNNy are used without substituting a preview model.

Only a bounded set of recent results is retained in the preview session.
Changing selection invalidates stale results, closing releases preview
state, and no effect is run per slider step. The static 47 WebP images
(9,029,492 bytes) are no longer bundled. The added pinned Anime4K archive
is 776,303 bytes; the original JPEG was already present. The net asset
difference is 8,253,189 bytes before application compression, not a
measured signed IPA or a device-performance result.

Verify the archive and comparison behavior with
`flutter test test/features/player/anime4k_preview_assets_test.dart test/features/settings/presentation/upscaling_comparison_test.dart`.
Native runtime checks are separate from physical-device thermals and
battery measurements.
