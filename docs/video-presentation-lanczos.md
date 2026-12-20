# Geometric scaling and its limits
- **Primary playback:** mpv uses Lanczos for geometric up/downscaling (radius 3 and correct-downscaling; 0.7 anti-ringing for enlargement and chroma, 0 for separable minification). It normally uses the same filter for chroma reconstruction. One exception is live **iOS** playback on the pinned mpv 0.36.0: the [VideoToolbox mapper](https://github.com/mpv-player/mpv/blob/v0.36.0/video/out/opengl/hwdec_ios.m#L87-L138) exposes Cb and Cr in red and alpha. The [explicit cscale pass](https://github.com/mpv-player/mpv/blob/v0.36.0/video/out/gpu/video.c#L2299-L2319) drops alpha before Y′CbCr conversion, even with enhancements Off. We select the built-in bilinear **chroma** sampler, which reads both channels, not a bilinear image resize. Other platforms, software swscale/zimg and isolated software-decoded previews keep Lanczos. A libmpv 0.40.0 probe read all three software settings back as `lanczos`. Readback verifies configuration, *not execution*. The [mpv manual](https://mpv.io/manual/stable/#options-scale-antiring) warns that antiring can reintroduce aliasing in separable minification; gpu-next already disables that combination. The separate Linux libmpv route uses the same policy. Native Metal uses its own explicitly tested filter. See [mpv scaling options](https://mpv.io/manual/stable/#options-scale).
- **Optimization and model semantics:** Identical geometry is passed through. Only the two *byte-identified* upstream AutoDownscalePre helpers receive the replacement V/H geometric shader; original bytes remain available to Metal. Moved folders or unknown custom weight files are not rewritten. If an optional helper cannot be materialized, the model's other stages survive and mpv owns final geometry. Geometry is not replaced inside a learned convolution or its texture-coordinate math. A 0.40 software render at 1.5× reported both replacement passes; a downstream `scale=bilinear` trace at identity is a sampler, not an additional resize.
- **Physical area:** The primary plugin normally matches its output texture to the source. It now receives the fitted physical content area (not the whole Flutter canvas with bars) on source, fit and screen changes. Active Apple Metal still receives the separately pinned source-sized input. On iOS, Flutter keeps MediaKit's linear texture sampler: a frame can still be fitted or translated by Flutter while the player holds the previous drawable size or before libmpv publishes a fitted frame. Nearest sampling can create steps on thin lines in those cases. At pixel-aligned 1:1 the linear sampler leaves the frame unchanged. This is not Anime4K or adaptive line processing. Non-geometric metadata updates do not cancel a pending resize. A genuinely bigger target can cost more memory than the old undersized display buffer. The user-selected Stretch mode can still deliberately distort presentation.
- **Settings still:** The source/reference uses anti-aliased separable Lanczos when it is prepared. The swipe view separately renders its *visible* physical crop with a two-pass Flutter runtime shader, only when source or viewport changes. It never resamples in response to dragging the divider or reads pixels back to Dart. At identity, during shader loss, or outside safe allocation bounds it draws decoded pixels 1:1, centered; no substitute filtered comparison. A Linux Flutter pixel test compares an actual asymmetric rendered image with the CPU reference within two channel levels.
- **OS-owned exceptions:** The separate adaptive `video_view` route uses AVPlayer/AVFoundation, Android Media3 or native platform output. Their own decoder/presenter, Flutter external texture/compositor and platform display transforms are not the mpv shader pipeline. The explicitly selected Flutter texture filter does not control how a hardware surface is imported/cropped or the system's HDR display conversion. On Android's pinned MediaKit plugin a resize can recreate WID and seek, so live/nonseekable streams avoid it to preserve continuity. On unsupported output the video remains playable; no claim that the system scaler, external-display overscan or hardware chroma reconstruction is Lanczos. SDR rules do not force a new HDR transfer, brightness or tone mapper.
- A capture on a software Mesa driver, or an mpv property string alone, is not a physical-device performance or native Metal result. Complete the [device acceptance checks](video-quality-device-gate.md).

## Separating minification from anti-ringing

Only `dscale-antiring` changed. With libmpv 0.40 and Mesa EGL softpipe, both arms
executed Lanczos in two passes and kept `correct-downscaling=yes`. On three
above-Nyquist bands (384×216→192×108), luma variation (standard deviation, RGB8
neutral codes) fell from 16.94 / 4.24 / 8.28 to 2.82 / 0.00 / 0.49. The center
two-tap clamp was putting a periodic pattern back into what should be a flat
region. On the independent fine-edge chart, reducing antiring had the opposite
tradeoff: 4K→1080 PSNR 33.03→32.58 dB, mean overshoot 0.206→0.474 codes; at
1440→1080, 34.17→33.66 dB and 0.148→0.400 codes. These are isolated software
renders, not a universal fidelity or phone-performance claim. We prefer proper
anti-aliasing for geometric minification. Native Metal, AutoPre, network
sampling and the iOS VideoToolbox chroma exception are unaffected.

To isolate this option with [the offscreen probe](../tool/video_quality_bench/README.md),
set the normal Lanczos options (`AW_PROBE_RING=0.7`) and compare
`AW_PROBE_DOWN_RING=0.7` with `AW_PROBE_DOWN_RING=0` at a smaller render target.
Use a no-shader chart with markers for a spatial check. The three alias bands
use 127.5 + 95cos at periods 3 pixels (horizontal coordinate), 3 pixels
(diagonal) and 2.5 pixels (horizontal coordinate), with interior statistics
away from the borders and band transitions.
A local build of the tagged mpv 0.36.0 reference also reproduced the
pattern: 17.02 / 4.24 / 8.28 → 2.82 / 0.00 / 0.49 codes. This ran in
Linux EGL, not on VideoToolbox hardware.

For Classic GLSL on legacy GPU/libmpv, a debug build with
`--dart-define=AW_ANIME4K_GLSL_AUDIT=true` can observe a timed final Restore or
Adaptive pass after a settings write. It does not probe when both effects are Off, wait for
verification before playback, force a redraw, or declare a missing sample or
an intentional resize guard a failure. The logged label proves that pass, not
that every configured pass ran.
