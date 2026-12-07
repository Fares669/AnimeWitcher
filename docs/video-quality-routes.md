# AnimeWitcher / VyseTV: measured video-path differences

Reference baselines: AnimeWitcher `6de51af95ca7e86635d9621267b040f13b5ea350` and VyseTV `872fee82e63263ff311f783996d93bd049cef73b`. This is a pipeline comparison, not a reconstruction of somebody else's settings from a screenshot.

## Same model, different surrounding pipeline

| Route | Preset chain | Notes |
| --- | --- | --- |
| [VyseTV Anime4K](https://gitlab.com/ayman707-ux/vysetv/-/blob/872fee82e63263ff311f783996d93bd049cef73b/lib/mpv/extras/picture_effects.dart#L28-40) | Clamp Highlights → Restore M | Neural upscalers are present in assets, but absent from this preset. mpv / platform still scales on demand. |
| VyseTV Anime4K High Quality | Clamp Highlights → Restore VL | Same policy, different network. |
| AnimeWitcher classic A | Clamp Highlights → Restore at selected tier → conditional CNN upscale and AutoDownscale stages | At source size, an M setting is the appropriate counterpart for the regular VyseTV preset. |
| AnimeWitcher Hybrid | Restore S and conditional CuNNy2 | Not equivalent to either VyseTV preset. |

Matched Git blob hashes for Restore M (`7f5ea9d87da38b7db82a5e115c5fd0980ed72f5e`) and VL (`0810c8d5691f5ea4bfb6dcf85c02fdb703e2dbb6`). The weights are not re-trained or changed to imitate a screenshot. Clamp Highlights differs only in CRLF vs LF.

A matched prior control rendered four timings from Morevna through libmpv 0.40 and llvmpipe with identical SDR source, viewport, filter and render settings: the regular VyseTV chain vs full AnimeWitcher A M at source size differed by at most **1/255** in any RGB channel. At 720p→1080p the conditional CNN enlarged in A M but not in VyseTV; some pixels differed by up to 62–68/255 while mean signed luma differences in every scene stayed below 0.06/255. This is measured in offscreen software, not in the two applications on an iPhone.

## Deliberate non-goals

- Do not use global gamma, level, or tone-map changes to imitate a darker screenshot.
- Do not change the mathematical linear samplers, trained parameters, channel order, or border semantics of the learned stages.
- Do not equate reported mpv option values with the actual behavior of an external OS presenter.
- Do not claim physical color, GPU, dropped-frame, battery, thermal, or HDR acceptance using RGB8 offscreen or hosted compilation alone. See [the physical-device gate](video-quality-device-gate.md).
