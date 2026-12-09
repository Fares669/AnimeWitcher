# Player video-quality acceptance on physical devices

Use the same locally available SDR/HDR clips at the same timestamps in both players. Record the device, OS, app commits, the decoder dimensions and the fitted physical video area. Set both players to the same fit/crop, turn ambient lighting off, and use the same display settings. Avoid messenger-resized screenshots. Do not mix screenshots and raw framebuffer captures in a numerical comparison.

## Comparisons in order

1. **Off vs Off.** Compare VyseTV and AnimeWitcher before blaming the shaders. An existing difference calls for checking decoding, levels, transfer, color spaces and presenter first.
2. **Restore-only vs restore-only.** For VyseTV regular use Restore M; for its high quality use VL. Choose A M or A VL in AnimeWitcher with no spatial enlargement at 1×. Check reported source/target geometry and actual active passes. Compare S separately rather than as an equivalent.
3. **Renderer.** Hold the model, geometry, matrix, range and transfer constant. Compare AnimeWitcher's Classic Metal, the identical shader chain in mpv, and the previous branch build. Use SDR for Classic Metal. Test PQ and HLG against Off and matched mpv GLSL and check route selection as well as color.
4. **Filter and order.** Compare scaled Off, restore-before-resize, and resize-before-restore for 480p→1080p, 720p→1080p, 1080p→1080p, 1080p→1440p and 4K→1080p. Resize is expected to bypass at identity. Record whether the relevant backend could honor each requested option.
5. **Line strength.** Repeat with all five strengths. Include thin adjacent dark lines, faint lines, intentional depth-of-field blur, uniform tones, dark gradients, fine hair and eyelashes. A change that joins lines, darkens whole flat areas, or increases ringing is not a quality win.
6. **Playback.** Test switching engines and line strengths on the exact paused frame, replaying the same clip, repeated seek, rotation, pictures with black bars, app background/resume, and streamed/downloaded playback. Verify timestamps and subtitles stay continuous.

## Evidence to record

Use a clean reference only where one exists. Compare luminance/line thickness, edge and gradient error, PSNR/SSIM, halo extent, color changes, and stability across adjacent frames. Use pixel-aligned, full-resolution crops and note any platform-dependent screenshot transforms.

Collect median and P95 render time, dropped frames, frame pacing, resident memory and Metal allocated resources, and device power/temperature in repeated, alternating runs at fixed brightness and refresh rate. Compare a warm interval and a sustained interval. Run on a supported iPhone and a lower-end platform; Apple CI compilation or paravirtual Metal is not evidence that these device gates passed. On iOS record the actual case where the branch build switches from Metal to mpv, including whether the displayed surface supports the source bit depth. Do not file unsupported system compositing as an app Lanczos stage.

## Isolate an mpv version change from a renderer change

The default for the **standalone** player is `gpu-next` in [mpv v0.42.0](https://github.com/mpv-player/mpv/releases/tag/v0.42.0). That does not choose the embedded MediaKit render API. Keep builds identical except the intended variable, and reject comparisons that silently use another decoder or render route:

| Arm | Changes vs previous arm | Required route evidence |
| --- | --- | --- |
| A | Exact current app, locked mpv 0.36.0 iOS binary | `mpv-version`, actual `current-vo=libmpv`, iOS render API/context and `hwdec-current=videotoolbox`; keep the known chroma compatibility policy |
| B | Upgrade mpv and its required dependencies only, in the same embedded MediaKit entry point | Same render API/context and active hardware decoder; record libmpv, FFmpeg and libplacebo versions and immutable app/library identities |
| C / D | Same new libmpv build, deliberate `gpu` vs `gpu-next` experiment | Two independently confirmed native renderer routes plus active hardware decoder, or mark unsupported. A `vo` option only reporting a requested preference is not success. Do not compare one standalone process to an embedded app as a one-variable experiment |

Use the [mpv property reference](https://mpv.io/manual/stable/#property-list) and confirm startup log for the active context, renderer and hardware import. A decoder advertised in a build, requested via `hwdec`, or confirmed on another platform does not qualify as active on the tested iPhone. A diagnostic copy or software path can help localize a defect, but report it separately from direct VideoToolbox decode. A new mpv version is not a reason to remove the [old chroma compatibility guard](ios-live-chroma-compatibility.md) until the direct hardware route and separate chroma axes pass.

### Fixed-frame H.264 color witness

```sh
python3 tool/video_quality_bench/device_fixture.py "$E/device-fixture"
```

This produces normal H.264 High Profile MP4s at 720p, 1080p and 2160p, 8-bit 4:2:0 Rec.709 limited-range. The manifest contains the clip SHA-256, three decoded-frame hashes and patch medians, independently varied Cb/Cr, and expected RGB swatch centers. Copy the *same* local assets to each arm; do not use separate streams or FFV1 for the hardware-route proof. Name captures by build SHA, app mode, actual fitted physical dimensions, decoder/renderer/context, filename and PTS. At 1 s the rendered picture is held for comparison; start playback, pause, switch picture mode, step/seek to 2 s, and reopen a second chart to check reconfiguration. Use known unrotated square-pixel sources; if the phone cannot hit an exact 1× fitted grid, use a test viewport and log the actual grid rather than labeling it 1×.

Start all comparisons in **Off** with Adaptive Lines also Off. Check swatches far from seams: at constant Y′, the Cb-only pair must preserve separate blue/yellow components and the Cr-only pair separate red/cyan components. Convert captures to the same known RGB space first if the capture color profiles differ; never compare a display screenshot with a raw FBO as if they were interchangeable. Crop the identical physical video rectangle without player controls. After color and geometry pass, repeat the same A/M restoration chain at matched resolution to avoid comparing different model weights. Score exact FFmpeg-verified frame hashes for source alignment; the visual/capture analysis is a separate step. The still chart is not suitable for speed, dropped-frame, or temporal judgments: use a local moving clip with fixed PTS, same display brightness and power mode, randomized paired warm runs and a longer sustained trace. Keep native processor timings, end-to-end frame pacing, decoder/presenter drops, and energy separate.
