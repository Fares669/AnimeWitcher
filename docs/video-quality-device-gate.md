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
