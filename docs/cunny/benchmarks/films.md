# Published anime: matched-reference frame checks

To check whether the synthetic edge result generalized, we rendered the **same five sampled images per title** through four pipelines on the same headless software Vulkan host. This adds 40 checked renders. These are native-resolution **decoded WebM frames**, not lossless studio masters. Comparing back to the encoded source measures reconstruction, not personal preference or faithfulness to the original print. No frames, footage, music, or subtitles from either film are redistributed in this repository.

| Footage (coded output) | Configuration | Mean Y-PSNR dB | Mean Y-SSIM | Change-pair residual MAE¹ |
|---|---|---:|---:|---:|
| Morevna, 1280×720 → 1920×1080 | Off / Spline36 | 47.63 | 0.99708 | 0.4055 |
| | Full Anime4K A/S | 40.64 | 0.99117 | 0.7490 |
| | CuNNy veryfast SOFT | 47.44 | 0.99699 | 0.4034 |
| | CuNNy 4x16 SOFT | 47.91 | 0.99725 | 0.3924 |
| Namakura Gatana, 680×530 → 1360×1060 | Off / Spline36 | 38.64 | 0.98895 | 0.7346 |
| | Full Anime4K A/S | 30.13 | 0.95843 | 1.8665 |
| | CuNNy veryfast SOFT | 38.23 | 0.98966 | 0.8322 |
| | CuNNy 4x16 SOFT | 39.00 | 0.99107 | 0.8065 |

¹ Lower is better. Two changing images, **not consecutive presentations or motion-compensated flicker**. Means in the other columns weight all five images equally; two are from the same short interval. Sample counts and simulated compute are insufficient for a statistical or physical-device performance ranking.

**Interpretation:** veryfast beat optimized A/S on mean PSNR in these two samples but **lost to Off** on mean PSNR for both. The heavier 4x16 gained only 0.28 dB and 0.36 dB on average over Off; this is not by itself a reason to burn additional power. Even 4x16 had a worse change-pair metric than Off on the archival film. Grain and sharpening alter pixel error; choose a different restoration objective before reading one score as aesthetic superiority.

## Input, selection and reproducibility

- [Morevna Episode 3](https://morevnaproject.org/anime/episode-3/) (Morevna Project; director Konstantin Dmitriev, lead artist Anastasia Mayzhegisheva), [3.0.2 English Wikimedia file](https://commons.wikimedia.org/wiki/File:Morevna_Episode_3.0.2_(English).webm). [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) per the creators. The measurements used the video stream only. [Exact file digest, frame times, input/output hashes and per-frame scores](morevna.json).
- [Namakura Gatana / The Dull Sword](https://animation.filmarchives.jp/en/works/view/100183), Jun'ichi Kōuchi, 1917; digitized, restored and tinted print. [Publicly available WebM and provenance](https://commons.wikimedia.org/wiki/File:Kouichi_Jun%27ichi_-_Namakura_Gatana_(1917)_-_4-minute_restored_version.webm). Measured coded pixels, not the catalogue thumbnail dimensions. Audio and restoration footage are not shipped. [Exact digest, times, hashes and scores](namakura.json).
- Reproducible selection independent of the model: sample 25%, 50%, 75% of stream duration. For the pair, inspect 96×64 proxies at each decile and 160 ms later, select the greatest mean absolute RGB change in (0.25, 25] on an 8-bit scale. This intentionally reduces static-frame/large-edit dominance without claiming to eliminate edits. Use FFmpeg input seeking with accurate decode; discard audio. Each native RGB reference is Lanczos-downsampled and converted to the identical BT.709 4:2:0 input for all models, independent one-frame software render, no pictures shared between processes.
- File metadata from these VP8 copies lacks full color tags. Comparing within the **same** decode and SDR working space makes this a controlled reconstruction check, not validation of unknown archival transfer functions or HDR.

After obtaining a local copy of each original WebM, use the same environment variables/backend/paths as [the main benchmark](README.md):

```sh
python tool/cunny_bench/clip.py --input /tmp/morevna.webm --title 'Morevna Episode 3.0.2 (English)' --sha256 a2ab98462b2385144547b83805503d25adb4a0d20496584356884216d9a965d0 --upstream /tmp/cunny-upstream --anime4k /tmp/anime4k --output /tmp/morevna.json
python tool/cunny_bench/clip.py --input /tmp/namakura.webm --title 'Namakura Gatana (The Dull Sword), restored version' --sha256 8791c43485d6089da9417e7849a363a7c6ded185f6e20744a784be78a1d5af0c --scale 2:1 --upstream /tmp/cunny-upstream --anime4k /tmp/anime4k --output /tmp/namakura.json
```
