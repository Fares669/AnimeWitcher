# CuNNy versus the optimized Anime4K shader pipeline

**Result, not a rollout recommendation.** On the original synthetic SDR animation illustration, CuNNy veryfast SOFT had higher full-frame luma PSNR and SSIM than the optimized Anime4K A/S chain at **all five requested scales**. It did **not** always beat a plain scaler: at 1080p → 1440p, Off was 35.38 dB versus CuNNy's 35.04 dB. At 480p → 720p on the JPEG-degraded case, Anime4K A/S had slightly better SSIM (0.9358 vs 0.9329) despite worse PSNR. The **isolated** Anime4K S upscale also beat CuNNy veryfast on the clean 2× patch (28.98 vs 28.19 dB), unlike the full A/S chain. Do not equate any of these results with longer battery life, a universal viewer preference, or a Metal quality/performance win.

[Full comparison tables](tables.md) · [Per-frame receipts](measurements.json) · [Movie frames](films.md) · [Crop LPIPS](lpips.json) · [Download the labelled comparison](comparison.png) · [Current in-app shader preview: Anime4K and Hybrid](preview.md)

| HR reference | Off / Spline36 | CuNNy veryfast SOFT | Anime4K A/S |
|---|---|---|---|
| ![Reference crop](visual/reference.png) | ![Off, same crop](visual/off.png) | ![CuNNy, same crop](visual/cunny.png) | ![Anime4K, same crop](visual/anime4k.png) |

These are **unresized matching 256×256 crops** from the controlled clean 854×480 → 1280×720 comparison (crop origin 712,306). The dark hair, scarf edge and train wires are useful for noticing changed edge contrast and stair-stepping; the methods do not add true source detail. Against the HR crop, CPU LPIPS v0.1 (SqueezeNet) distances were Off **0.0396170**, CuNNy **0.0305758**, Anime4K **0.0449138** (lower is better). These are not whole-frame LPIPS averages. The scene and its renderings are original test fixtures contributed with this repository; no anime episode is embedded in the player preview.

## What was measured

- App baseline: [perf/autoresearch-100 at 0106fd28](https://github.com/Fares669/AnimeWitcher/tree/0106fd2887ce6fea6eaa0cc97ec33f24f9a5a8a6). The harness executes the app's Dart chain resolver and checks each raw Anime4K file against the pinned ZIP manifest, rather than taking current Anime4K master. A/S includes the unique ordered clamp, restore S, upscale S and two conditional auto-downscale hooks. Conditions still apply; **registered passes aren't all necessarily active**. The C++/Swift Apple implementation was not the renderer here.
- CuNNy: [906031bb](https://github.com/funnyplanter/CuNNy/tree/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437). Use original float/DP4A hooks. A dedicated numeric stratum forces the stock float shader into FP32 or requires its FP16 extension; DP4A uses the *separate upstream quantized weights/hooks*. A CPU Vulkan implementation can execute the integer-dot instruction without possessing an accelerated physical dot-product unit. Only the shader precision path is compared.
- Linux x64; FFmpeg 7.1.5, libplacebo 7.349, **Mesa lavapipe/llvmpipe 25.0.7**, LLVM 19.1.7. Headless software Vulkan, no physical GPU. Python 3.12.16, NumPy 2.3.5, SciPy 1.17.0, Pillow 13.0.0. Software driver is an optional bench-host dependency only. Three llvmpipe threads for scale cases, two for the variant sweep. No network, episode download, hardware decoding, or app UI in the render itself.
- Common input: original vector-style skyline/character drawn at target resolution and antialiased; Lanczos downscale to each source; deterministic conversion to limited-range BT.709 SDR center-sited 8-bit YUV420. Also tested a lower-light palette, secondary JPEG quality-34 degradation, a camera translation and a repeated frame. This is a controlled scene with variants, **not five independent anime titles**. The large-scale matrix uses the clean scene; stress variants run at 480→720 and at the smaller 2× sweep. A separate [archival and modern anime stratum](films.md) uses ten sampled frames from two films (40 additional renders), not the synthetic drawing.
- All configurations import the **same input planes**. libplacebo uses identical spline36 upscale/mitchell downscale, disables dithering, uses packed RGB output (discard unused fourth component), and returns to CPU for metrics only. CuNNy acts on luma with both scale axes strictly above 1.3; its output grid is 2× the input. Non-2× targets still have an ordinary presentation resample. No input condition below the threshold is credited as a quality win.
- Verification: full byte count, packed-layout and Off flat-color/luma sanity checks, all shader descriptions registered, no logged shader/render errors, output distinct from Off, clean and JPEG-encoded rasters distinct, pan repeats bit-identical. An early multi-frame software upload reused a frame on some launches; none of those results is included. Each published capture starts a new process for **one** frame. Output checks alone don't validate synchronization, dropped frames, or job deduplication in the shipping player.
- Predeclared metrics: full-frame gamma-encoded luma PSNR, range 219; SSIM (11×11 Gaussian, sigma 1.5, C1=(.01L)², C2=(.03L)², population covariance, valid windows); separate crop LPIPS on unresized RGB normalized to [-1,1]. Minimize PSNR/SSIM distortions by not selecting a different crop, time, or display scaling per model. The pan statistic compares the change in each output to the change in the reference; it is **not** a motion-compensated flicker score.
- Numeric comparison of the Metal translation, where available, is separate from measuring Apple GPU cost. See [integration notes](../../cunny-upscaling.md).

## Decisions supported by these captures

The five SOFT profiles (veryfast, faster, fast, 4x12, 4x16) have distinct measured outputs. 4x32 is an additional comparison, not a recommended low-end default: its better clean-patch metrics cost more CPU work and peak process RSS in this software run. DS is **not inherently worse**: DS 4x32 wins clean-patch PSNR in this set. It is not a suitable automatic replacement for SOFT without real clip and device coverage. Tiny rounding differences across software FP16/FP32 and DP4A strata do not predict Apple Metal.

| Hardware class | Default today | Next comparison before enabling a model automatically |
|---|---|---|
| Low-power phone / shared-memory GPU | Keep existing engine preference; CuNNy off by default | veryfast and faster versus Off and A/S; sustained thermals and frame time first |
| Mid-range phone / integrated desktop | Same | Test fast and 4x12; include LPIPS, dark scenes, frame pacing and power |
| Discrete or high-end Apple GPU | Same | Test 4x16 and **also** 4x32/DS if there is measured headroom; distinguish hardware DP4A and native Metal |

## Reproduce the included results

These are developer-only commands for a Linux host with working Vulkan, FFmpeg and libplacebo, Dart on PATH, NumPy, SciPy and Pillow. Use the same shipped shader bytes. When using software Vulkan, select its actual ICD using `VK_DRIVER_FILES`; a software device must never be reported as a physical one.

```sh
git clone https://github.com/funnyplanter/CuNNy /tmp/cunny-upstream
git -C /tmp/cunny-upstream checkout --detach 906031bb00c15dd6a6bbbaa21c0eb0b724ca8437
curl -fL https://github.com/bloc97/Anime4K/releases/download/v4.0.1/Anime4K_v4.0.zip -o /tmp/anime4k.zip
echo '139cd282086457c5adc79caf7b75b8b825091d71c9b54958c18745fea62d7ed7  /tmp/anime4k.zip' | sha256sum -c
unzip /tmp/anime4k.zip -d /tmp/anime4k
export OPENBLAS_NUM_THREADS=1
# From the AnimeWitcher checkout:
PY=tool/cunny_bench/run.py
LP_NUM_THREADS=3 python "$PY" --upstream /tmp/cunny-upstream --anime4k /tmp/anime4k --cases 480-720 --visual --out /tmp/aw-full
LP_NUM_THREADS=3 python "$PY" --upstream /tmp/cunny-upstream --anime4k /tmp/anime4k --cases 480-1080,720-1080,1080-1440,1080-4k --scenes clean --out /tmp/aw-full
MODELS='off,anime4k-solo-s,anime4k-a-s,anime4k-a-m,veryfast/soft/auto,faster/soft/auto,fast/soft/auto,4x12/soft/auto,4x16/soft/auto,4x32/soft/auto,faster/ds/auto,fast/ds/auto,4x12/ds/auto,4x16/ds/auto,4x32/ds/auto,veryfast/soft/fp32,veryfast/soft/fp16,veryfast/soft/dp4a,4x12/soft/dp4a,4x12/ds/dp4a'
LP_NUM_THREADS=2 python "$PY" --upstream /tmp/cunny-upstream --anime4k /tmp/anime4k --cases patch --models "$MODELS" --out /tmp/aw-sweep
python tool/cunny_bench/report.py --full /tmp/aw-full --sweep /tmp/aw-sweep --out /tmp/aw-report
```

Optional crop LPIPS uses **PyTorch CPU 2.6.0**, torchvision 0.21.0, lpips 0.1.4, and the [official SqueezeNet checkpoint](https://download.pytorch.org/models/squeezenet1_1-b8a52dc0.pth) pre-staged under `$TORCH_HOME/hub/checkpoints/`. These are **not app dependencies**. Run `python tool/cunny_bench/lpips_crop.py /tmp/aw-full/visual /tmp/aw-report/lpips.json`; see the published receipt for the backbone, linear weights and image SHA-256 digests.

## Outstanding physical-device gates

| Metric | What this report has | What must be collected in real playback |
|---|---|---|
| Average / P95 GPU time, frame pacing, dropped frames | Not measured | Per-frame native GPU timestamps/effect duration, present timestamps and frame ID; match source cadence, display and renderer; exclude warm-up and report dropped frames separately |
| CPU and RAM | Linux *offline FFmpeg process* CPU seconds and peak RSS, including startup | Steady-state player + relevant helper CPU and private/resident memory on the device; compare to the same decoder baseline |
| GPU memory | Not measured | Peak and settled private/shared GPU allocation; account for aliasing on unified memory |
| Battery / power / thermals | Not measured | Measure joules/min and temperature after a fixed warm-up, then at least a 10-minute repeated clip; fix brightness and battery state; alternate A/B and B/A |
| HDR, camera pan, real scene transitions, seeking, duplicate frames | SDR synthetic translation and independently rendered real-clip change pairs | Verify range/transfer with HDR patterns; log actual unique frame IDs, seeks, decoder changes, surface replacement, engine changes, and end-of-playback cleanup |
| Backend admission | Software libplacebo shader rendering, not evidence that the production player selects every tested model/backend | Separate tests for Apple native, Android GLSL, Vulkan standard and Vulkan **accelerated** signed packed DP4A; record active renderer/driver, clip, selected engine, build SHA and output parity |

Use at least three paired runs on each device, same AV decoder, workload, other power settings, presentation size and content. On a physical Mac, see the offscreen companion `scripts/bench_cunny_apple.sh` (it does not replace real playback). Do not compare time in the software test process to a mobile GPU frame budget. Include original and encoded content, thin lines/credits, grain, flat colors/gradients, dark passages and multiple fast-moving shots. Do not call "better quality at equal/lower GPU, CPU, RAM, VRAM and battery" verified until these gates pass.
