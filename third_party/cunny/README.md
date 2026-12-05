# CuNNy model sources, notices and reproduction

AnimeWitcher uses the **pre-exported SOFT and DS shaders** and **reproducibly exported CuNNy2 4×16 NVL shader** by funnyplanter from
[CuNNy, pinned at 906031bb00c15dd6a6bbbaa21c0eb0b724ca8437](https://github.com/funnyplanter/CuNNy/tree/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437).
There is no remote model download at runtime, external inference service,
PyTorch dependency in the player, or deserialization of an upstream pickle in the app.
The complete tensor values used at inference are readable in
the original, licensed shader sources for [SOFT](../../assets/cunny/soft/float),
[DS](../../assets/cunny/ds/float) and [NVL](../../assets/cunny/nvl/float).
No training data, checkpoint from another family, or weights reconstructed from
screenshots are used.

## Source and variants

The [upstream mpv folder](https://github.com/funnyplanter/CuNNy/tree/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437/mpv)
contains pre-generated **SOFT** and **DS** families. They are separate trained
models; switching between them is not a cheap parameter change. SOFT is
intended for anti-aliasing; DS is intended to denoise and sharpen.
The upstream `pretrained` folder at this pin contains *NVL* pickles, **not**
checkpoints for the SOFT/DS exports. Substituting these would change the
mathematical function. The [exporter](https://github.com/funnyplanter/CuNNy/blob/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437/mpv.py)
and [training architecture](https://github.com/funnyplanter/CuNNy/blob/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437/train.py)
explain the topology. The exporter is used only for the separate NVL family, not to rebuild the pre-exported SOFT/DS sources. The upstream B-series benchmark weights under `results/` are yet
another family. Its published rankings are not benchmarks of this application.

### CuNNy2 4×16 NVL (one fixed RGB model)

The **CuNNy2** label follows [Magpie’s naming for the retrained family](https://github.com/Blinue/Magpie/pull/1147).
This is the separate RGB [`4x16-NVL.pickle`](https://github.com/funnyplanter/CuNNy/blob/906031bb00c15dd6a6bbbaa21c0eb0b724ca8437/pretrained/4x16-NVL.pickle),
not luma-only SOFT/DS, not a sharpness level, and not a smaller NVL model
substituted for the tested model. The six MAIN compute passes run on nonlinear
RGB values after host luma/chroma reconstruction. The input consumes all three
channels, the four hidden convolution passes work on 16 features each, and
the last convolution emits twelve residuals organized as **R[TL,TR,BL,BR],
G[TL,TR,BL,BR], B[TL,TR,BL,BR]**. Hidden features clip to [0,1]. Each
subpixel residual is added to the corresponding bilinear RGB sample; the
upstream RGB shader emits opaque alpha. This is a 2× network, not a
native-resolution sharpening filter. The published GLSL guard requires both
output axes to exceed 1.3× their input axes.

The original generated GLSL (`CuNNy2-4x16-NVL.glsl`, SHA-256
`d332e101eb5e6229b87ba75ccf8f7eded57ce15f37032b7153fdad3f4d47d455`)
is the redistribution source for the derived Metal asset. The app does not load
serialized Python objects. For developer reproducibility, [nvl.py](../../tool/cunny/nvl.py)
takes Git blobs from the exact pinned revision and verifies the SHA-256 of
`mpv.py`, `common.py` and the checkpoint
(`4bb8ef648d026d2b1fd887c2f7e9849a0a04c3d8d24335e3583203ff0e347f6b`)
before decoding it with a restricted class whitelist and invoking the original
exporter. The Metal pack uses the **exported coefficients and biases**,
including upstream decimal formatting and omitted bias terms, not alternative
quantization, training-time floats or guessed per-channel offsets.
The GLSL and CNY3 pack are independently fingerprinted in the manifest.

Verification of the pinned NVL source under Mesa 25.0.7 llvmpipe (OpenGL
software rendering, FP32) dispatched all six compute passes on a 7×5 isoluma
chroma-edge pattern, a 1×1 zero and 17×9 RGB noise. The maximum absolute
channel error versus the dense CPU reference was 8.35e-7; displayed RGB8
values matched exactly. The native pack also matched an independent scalar
reader in the offline test. These are numerical checks, **not** iPhone, GPU
throughput, battery, or visual superiority claims.

The following are graph **properties** decoded from the standard SOFT source.
The width list is the number of input, hidden, then residual channels.
MACs count scalar 3×3 convolution multiplications per source pixel only;
they omit gather/load, nonlinearities, resampling, conversion, and dispatch.
Neither MACs nor pass count establish hardware throughput or battery usage.

| Model | Channel sequence | Passes | MACs/source pixel | Standard paired source at this pin |
|---|---|---:|---:|---|
| veryfast | 1→8→8→4→4 | 4 | 1,080 | SOFT; no DS veryfast mpv export |
| faster | 1→8→8→8→4 | 4 | 1,512 | SOFT and DS |
| fast | 1→12→12→8→4 | 4 | 2,556 | SOFT and DS |
| 4x12 | 1→12→12→12→12→12→4 | 6 | 5,724 | SOFT and DS |
| 4x16 | 1→16→16→16→16→16→4 | 6 | 9,936 | SOFT and DS |
| 4x32 | 1→32→32→32→32→32→4 | 6 | 38,304 | SOFT and DS |

Original SOFT shaders in this set perform an edge-clamped LUMA-only 3×3
convolution, clip hidden features to [0,1], add a four-phase residual to the
bilinear luma skip at 2× and leave chroma to the host. The DS fast/faster
exports instead use an **unbounded ReLU**; CNY2 encodes that distinction
rather than silently using the clipped activation. The floating-point source
requests optional FP16 with an FP32 alternative. Quantized Q exports encode
packed signed integer dot products with SPIR-V, not merely half-width float
coefficients. The SOFT subset above has Q exports at this pin; DS Q exports
begin at the numbered models. HLSL/Magpie is not redistributed.

## What is shipped and how to verify it

`assets/cunny/models.json` lists the shipped original shader/weight assets and
SHA-256 of their exact bytes. The two five-preset columns, ordered from
Ultra Performance to Ultra Quality, load independent trained weights:

| Preset | SOFT | DS |
|---|---|---|
| Ultra Performance | veryfast | faster |
| Performance | faster | fast |
| Balanced | fast | 2x12 |
| Quality | 4x12 | 4x12 |
| Ultra Quality | 4x16 | 4x16 |

CuNNy2 is a separate fixed 4×16 NVL choice, not five differently labeled copies of a model.
The native derivatives and small numerical reference fixtures are included.
There is no veryfast-DS mpv export at this revision. 4x32 and quantized Q
weights are **not** payload dependencies: they can be independently evaluated
from the pinned upstream tree. In
particular, the pinned media_kit libmpv render context on Windows/Linux
does not establish an active gpu-next/Vulkan DP4A route; fetching arbitrary
DP4A weights would not provide that capability. `assets/cunny/licenses/` is distributed as a
Flutter asset, including the complete LGPLv3 and GPLv3 texts. The original
shader headers identify **LGPL-3.0-or-later**, copyright (c) 2024 funnyplanter.
Raw shader exports are copied without edits. Pure FP32 compatibility shaders
(where supported) are deterministically derived by selecting the existing
standard shader's FP32 macro branch; they are marked as modified and retain
the copyright notice. This avoids putting an optional extension directive in a
host-generated shader after declarations; no coefficient is substituted.

Opt-in native-size DS is an AnimeWitcher adaptation, not a purported
upstream 1x model. The same trained model computes the four phase residuals
and adds their bilinearly interpolated luma samples as usual. The final
kernel instead writes their arithmetic mean **before** clipping/quantizing,
one native-size luminance sample per source pixel. Neither backend needs a
double-width × double-height luma intermediate for this mode, and chroma
does not enter the neural network. On mpv, the [source adapter](../../lib/features/player/data/cunny_model_assets.dart)
changes the dispatch/output extent of the final hook, removes the original
minimum-upscale guards from the explicitly requested native DS chain, and
preserves the original notice. SOFT retains its original guards. The cache
keys for native-size DS, DS upscaling and legacy FP32 are separate.

`assets/cunny/metal/*.cny` is an AnimeWitcher derivative under the same license,
not an upstream format. It contains only the exported floating coefficients
(represented as IEEE-754 binary32), dimensions and biases. Trained values are
neither retrained nor requantized. Little-endian layout:

* magic `CNY1` (clipped luma), `CNY2` (unbounded ReLU luma) or `CNY3` (clipped **RGB** 4×16 NVL), then uint32 layer count. `CNY2` is an older luma **file format**, not the CuNNy2 model family;
* for each layer, uint32 input/output channel counts, followed by float32
  biases (one per output), then float32 coefficients ordered
  `[outputGroup][inputGroup][kernelY][kernelX][inputLane][outputLane]`;
* groups contain four channels except for the initial scalar luma input (three input lanes for RGB); kernel
  size is 3×3. The last outputs are four residuals per output channel (top-left, top-right, bottom-left,
  bottom-right). The output bias is applied **before** the bilinear skip.
* A pack has one hidden activation throughout. Mixed, missing, or unknown
  activations and Q shaders must not be fed to this packer.

Rebuild/verify on a clean checkout (git + Python 3.10+ with NumPy for regeneration; independent of Flutter):

```sh
git clone https://github.com/funnyplanter/CuNNy.git ../CuNNy
python3 -m pip install numpy  # developer-only, for the upstream NVL exporter
python3 tool/cunny/vendor.py --upstream ../CuNNy --write
python3 tool/cunny/vendor.py --upstream ../CuNNy
# Subsequent offline integrity + pack-format check, without the upstream clone:
python3 tool/cunny/vendor.py
```

The importer opens blobs at the full pinned SHA, **not** files from a mutable
branch or the upstream working tree. A model change requires an explicit
review of the new source, license and tensor layout; update the pin and model
selection, regenerate the manifest and Metal assets, regenerate the independent
numerical fixtures, rerun the parity/device tests, then build AnimeWitcher in
the usual way. A local modification can use `pack_metal(load_glsl(path))` in
`tool/cunny/models.py`; replace the modified shader and derivative in a source
checkout, regenerate corresponding hashes and golden files, and rebuild.
Retain changed-file notices rather than purporting that modified assets are
still the pinned originals. Do not copy a different floating or quantized
payload over a manifest entry.

Development checks (NumPy needed for numerical tests; ModernGL/glcontext only
for the optional standalone EGL check):

```sh
python3 -m pip install numpy
OPENBLAS_NUM_THREADS=1 python3 -m unittest discover -s tool/cunny -v
OPENBLAS_NUM_THREADS=1 python3 tool/cunny/goldens.py --check
python3 -m pip install moderngl==5.12.0 glcontext==3.0.0
OPENBLAS_NUM_THREADS=1 python3 tool/cunny/check_gl.py
```

The GL check supplies the specific mpv texture-binding macros to the original
floating-point kernel bodies with extension declarations placed in the
prelude, then compares their direct output to an independent CPU calculation
using dense, unpacked tensors. This is **not** the complete mpv pipeline. The
Metal deployment witness is an asymmetric odd-sized 7×5 luma image; all 140
expected clipped uint8 samples per 2x model are row-major in `metal/goldens.json`.
Each DS model also has 35 independently computed native-size reference samples.
For NVL, every input pixel of the additional 7×5 chroma-edge witness has **exactly
the same Rec.709 luma**, but the RGB edges and phase residuals differ. The
fixture stores all 420 channel values at 2× and a separate bilinear 10×7
presentation of the floating 2× result. This catches luma-only substitution,
channel swaps and pixel-shuffle transposition in the Metal path.
Actual Apple GPU and physical-player validation are separate from this check. No training package is needed by these
checks, and no optional test dependencies are part of the app.

## Distribution checklist (not a platform-license certification)

* Preserve the CuNNy copyright/redistribution and no-warranty headers,
  prominent modifications/dates, and **both** license texts with redistributions.
  Document that the application uses CuNNy and provide notices in the UI when
  third-party notices are displayed.
* When distributing a binary or repacked derivative, make the matching
  editable source, this importer, native integration and corresponding
  application/build/replacement material available for the **same revision**
  using a license-compliant distribution method. Keep the ability to rebuild
  or replace modified LGPL components; don't forbid reverse engineering to
  debug modifications or impose further restrictions.
* The assets are user-readable source files, not a proprietary bundled model
  service. AnimeWitcher retains its own project license. A downloadable shader
  alone does **not** establish compliance for an arbitrary signed binary,
  store DRM or locked device. Before a binary release, its distributor must
  verify the chosen [LGPLv3 §§3–4 distribution/recombination option](https://www.gnu.org/licenses/lgpl-3.0.html)
  and required installation information where applicable under GPLv3; do not
  present this source PR as clearance for a particular store.

## Source-kernel numerical check from this integration

Mesa 25.0.7-2+deb13u1, OpenGL 4.5 core, llvmpipe LLVM 19.1.7 (software
renderer), no arithmetic-FP16 extension; RGBA32F shader intermediate textures.
For every row below the original arithmetic ran for three independent inputs:
a 7×5 asymmetric ramp/edge and extremes (`goldens.py`), a 1×1 zero, and
17×9 uniform [0,1) noise from NumPy default_rng(42). All inputs, including
the ones not multiples of eight, exercised edge-halo and shuffle handling.
Values are maximum absolute error in unquantized normalized Y versus the
dense CPU FP32 reference. Rounded/clipped uint8 max error was **zero for
all rows**. This compares implementations of **the same weights**, not their
perceptual quality; it is not an Apple device or performance measurement.

| Variant | SOFT max error | DS max error |
|---|---:|---:|
| veryfast | 5.37e-7 | no upstream DS export |
| faster | 4.77e-7 | 5.97e-7 |
| fast | 5.37e-7 | 5.97e-7 |
| 4x12 | 4.77e-7 | 4.77e-7 |
| 4x16 | 4.18e-7 | 4.48e-7 |
| 4x32 (evaluation only) | 4.77e-7 | 6.86e-7 |

To reproduce the entire original 11-model sweep after cloning the pinned
upstream, pass its five DS and six SOFT `.glsl` inputs explicitly to
`tool/cunny/check_gl.py` (omit the `dp4a/` subfolders). With no arguments
it checks the shipped subset. The CPU test suite separately checks *simulated*
FP16 intermediate storage with FP32 arithmetic. Across the same six SOFT
models and four test planes (7×5 asymmetric, 17×13 deterministic noise, solid
black and solid white), the worst float deviation from full FP32 was 0.000390,
and the worst final uint8 deviation was one code point. This does not measure
an FP16 shader's runtime or establish the accuracy of an actual Metal kernel.


**Native-size DS validation.** On the same OpenGL software driver, the exact
Dart-adapted DS final pass was separately checked against a dense FP32 run of
the original 2x model **followed by** a 2×2 floating-point area average, on
all three inputs above. All 15 (5 models × 3 inputs) matched byte-for-byte
after 8-bit display quantization; the largest unquantized absolute luma
difference was 2.39e-7. The 2x inputs of all ten bundled profiles (including
DS 2x12) likewise matched the reference after display quantization. To check
the adapted bodies, pass `--native-dir DIR` to `tool/cunny/check_gl.py`;
`DIR/CuNNy-<model>-DS.glsl` must hold the actual
`cunnyNativeSizeDsSource` outputs. No battery, RAM or device GPU claim
follows from this numeric test.
