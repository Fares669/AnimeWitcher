# Captured shader comparisons

Auto = upstream float shader; not a claim that a particular physical device uses FP16. A/S and A/M = full optimized Anime4K mode A as resolved by the pinned app, not an arbitrary stock chain.

## Five requested scale cases: original clean scene

| Input → display | Off: PSNR / SSIM | Anime4K A/S: PSNR / SSIM | CuNNy veryfast SOFT: PSNR / SSIM |
|---|---:|---:|---:|
| 854x480 → 1280x720 | 33.15 / 0.9732 | 32.19 / 0.9707 | 33.66 / 0.9813 |
| 854x480 → 1920x1080 | 30.72 / 0.9523 | 29.32 / 0.9431 | 32.06 / 0.9720 |
| 1280x720 → 1920x1080 | 35.27 / 0.9836 | 33.05 / 0.9779 | 35.99 / 0.9896 |
| 1920x1080 → 2560x1440 | 35.38 / 0.9865 | 32.33 / 0.9813 | 35.04 / 0.9885 |
| 1920x1080 → 3840x2160 | 33.43 / 0.9764 | 31.04 / 0.9720 | 35.46 / 0.9874 |

## Same 854×480 → 1280×720 content under different conditions

| Configuration | JPEG-compressed PSNR / SSIM | Dark PSNR / SSIM | Pan Δ error¹ | Repeated frame equal² |
|---|---:|---:|---:|---|
| off | 30.55 / 0.9172 | 40.38 / 0.9905 | 1.9445 | True |
| anime4k-a-s | 30.25 / 0.9358 | 39.08 / 0.9860 | 2.3012 | True |
| veryfast/soft/auto | 31.07 / 0.9329 | 40.88 / 0.9922 | 1.6098 | True |

## Individual models and pipelines: 256×144 → 512×288

Five independently rendered inputs per row (clean, JPEG-compressed, dark, pan, identical pan repeated). The last two columns describe the *entire one-frame offline FFmpeg software process*, including GPU initialization, compilation and readback. CPU seconds are not frame times; RSS is not VRAM, and neither is a device-power proxy. Medians of the five launches.

| Model / pipeline | Clean PSNR / SSIM | Compressed PSNR / SSIM | Dark PSNR / SSIM | Pan Δ error¹ | Process CPU s | Process RSS MiB |
|---|---:|---:|---:|---:|---:|---:|
| off | 27.30 / 0.8724 | 25.89 / 0.7802 | 32.48 / 0.9421 | 4.5608 | 0.327 | 114.5 |
| anime4k-solo-s | 28.98 / 0.9165 | 26.45 / 0.7969 | 34.12 / 0.9560 | 3.8073 | 0.445 | 116.1 |
| anime4k-a-s | 26.62 / 0.8517 | 25.52 / 0.7859 | 32.29 / 0.9371 | 5.1921 | 0.480 | 125.2 |
| anime4k-a-m | 26.04 / 0.8438 | 25.21 / 0.7890 | 32.10 / 0.9371 | 5.0100 | 0.622 | 138.0 |
| veryfast/soft/auto | 28.19 / 0.9013 | 26.30 / 0.7955 | 33.78 / 0.9557 | 3.8966 | 0.378 | 116.7 |
| faster/soft/auto | 28.33 / 0.9049 | 26.40 / 0.7976 | 34.12 / 0.9573 | 3.8029 | 0.347 | 117.3 |
| fast/soft/auto | 28.56 / 0.9093 | 26.49 / 0.7986 | 34.31 / 0.9589 | 3.7057 | 0.434 | 117.8 |
| 4x12/soft/auto | 29.09 / 0.9226 | 26.68 / 0.8028 | 34.93 / 0.9625 | 3.5583 | 0.619 | 120.2 |
| 4x16/soft/auto | 29.43 / 0.9301 | 26.66 / 0.8022 | 35.29 / 0.9652 | 3.3946 | 0.933 | 126.3 |
| 4x32/soft/auto | 30.05 / 0.9416 | 26.75 / 0.8069 | 35.78 / 0.9691 | 3.0830 | 3.272 | 171.9 |
| faster/ds/auto | 29.11 / 0.9228 | 26.55 / 0.8089 | 34.91 / 0.9622 | 3.5557 | 0.374 | 117.2 |
| fast/ds/auto | 29.35 / 0.9274 | 26.58 / 0.8125 | 34.83 / 0.9617 | 3.4680 | 0.484 | 117.9 |
| 4x12/ds/auto | 30.04 / 0.9394 | 26.79 / 0.8172 | 35.64 / 0.9654 | 3.1922 | 0.854 | 120.3 |
| 4x16/ds/auto | 30.33 / 0.9435 | 26.85 / 0.8199 | 35.95 / 0.9688 | 3.0681 | 1.288 | 126.4 |
| 4x32/ds/auto | 31.03 / 0.9530 | 27.00 / 0.8274 | 36.26 / 0.9720 | 2.7992 | 6.941 | 172.6 |
| veryfast/soft/fp32 | 28.19 / 0.9013 | 26.30 / 0.7955 | 33.78 / 0.9556 | 3.8960 | 0.319 | 117.0 |
| veryfast/soft/fp16 | 28.19 / 0.9013 | 26.30 / 0.7955 | 33.78 / 0.9557 | 3.8966 | 0.411 | 116.9 |
| veryfast/soft/dp4a | 28.21 / 0.9010 | 26.29 / 0.7945 | 33.77 / 0.9549 | 3.9133 | 0.335 | 117.0 |
| 4x12/soft/dp4a | 29.09 / 0.9222 | 26.67 / 0.8022 | 34.91 / 0.9616 | 3.6123 | 0.539 | 120.5 |
| 4x12/ds/dp4a | 30.01 / 0.9384 | 26.78 / 0.8170 | 35.64 / 0.9649 | 3.2447 | 0.545 | 120.9 |

¹ Mean absolute error of the change in output luma relative to the reference change between clean and translated images (8-bit luma codes, lower better). It does not measure optical-flow flicker or end-to-end video stability.

² Identical RGB bytes on two independent launches. Not evidence of runtime frame deduplication.

All PSNR values are luma dB; SSIM is luma, unitless. See [method and device gates](README.md) and [input/shader/output hashes and per-run receipts](measurements.json).
