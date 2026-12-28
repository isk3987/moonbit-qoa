# References, Upstream Port Attribution & Provenance (`SOURCES.md`)

`isk3987/qoa` (`moonbit-qoa`) is a bit-exact, pure MoonBit (`moonc >= 1.0.0-rc1`) port of the **QOA ("Quite OK Audio")** lossy audio format originally designed and implemented in C by Dominic Szablewski (`phoboslab/qoa`), licensed under the **Apache License, Version 2.0** (`LICENSE`), accompanied by [`NOTICE`](NOTICE), with **zero third-party runtime dependencies** (`moonbitlang/core` only) and zero C FFI.

## License Integrity

- Root [`LICENSE`](LICENSE) is the **verbatim, unmodified official OSI Apache License 2.0 text** (`https://www.apache.org/licenses/LICENSE-2.0.txt`, 11,358 bytes, 202 lines, SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`), continuously verified on every CI run by `tools/verify-package.py` and `verification/verify_oracle.py`.
- Upstream `phoboslab/qoa` MIT copyright and full permission notice are preserved verbatim in [`NOTICE`](NOTICE) per Apache-2.0 Section 4(d) and the MIT License conditions.

## Upstream Project & Specifications Referenced

1. **QOA — The "Quite OK Audio" Format (`phoboslab/qoa`)**
   - Author: Dominic Szablewski (`https://phoboslab.org`)
   - Upstream Repository: `https://github.com/phoboslab/qoa` (`qoa.h`, commit `4f52be92c0ee4ae4fa7c179f64fe5fd1616b2df8` / 2023 specification)
   - Upstream License: **MIT License** (`Copyright (c) 2023 Dominic Szablewski`, preserved verbatim in [`NOTICE`](NOTICE))
   - Ported Bit-Exact Components:
     - File header (`"qoaf"` magic `0x716F6166`, big-endian 32-bit sample count) & frame header (channels, 24-bit sample rate, 16-bit frame samples, 16-bit frame byte size).
     - Lookup tables: `qoa_quant_tab[17]`, `qoa_scalefactor_tab[16]`, `qoa_reciprocal_tab[16]`, and `qoa_dequant_tab[16][8]`.
     - Fixed-point 4-tap Sign-Sign LMS predictor (`qoa_lms_predict`, `qoa_lms_update`), initial weights `[0, 0, -8192, 16384]`, rounding-away-from-zero `qoa_div`, `qoa_clamp_s16`, LMS weight-growth penalty (`weights_penalty`), and previous-slice scalefactor search ordering.
     - Big-endian 64-bit slice bit-packing (4-bit `sf_quant` + 20 × 3-bit quantized residuals, left-aligned on partial final slices).

2. **RIFF / WAVE PCM & `WAVE_FORMAT_EXTENSIBLE` Format (Microsoft / IBM Multimedia Programming Interface Specification 1.0, 1991 & Multiple Channel Audio Data and WAVE Files)**
   - Public industry specification implemented from scratch in `wav.mbt` for 16-bit signed little-endian linear PCM (`wFormatTag = 1`) and multi-channel `WAVE_FORMAT_EXTENSIBLE` (`wFormatTag = 0xFFFE`, `KSDATAFORMAT_SUBTYPE_PCM`), including arbitrary non-audio chunk skipping (`LIST`, `INFO`, `JUNK`, `bext`, `fact`, `cue `, etc.) with RIFF even-byte word alignment and fail-closed `byte_rate`/duplicate-chunk validation.

3. **SHA-256 Digest (NIST FIPS PUB 180-4, Secure Hash Standard)**
   - Public-domain U.S. Federal specification implemented from scratch in pure MoonBit in `audit.mbt` for deterministic bitstream digesting across JavaScript, Wasm-GC, and Native targets.

## Synthetic Audio Signals & Fixture Provenance

All synthetic audio benchmarks in `signals.mbt` and binary fixtures under `examples/` are **100% original mathematical waveforms** generated deterministically by `isk3987/qoa` itself and licensed under Apache-2.0. **No third-party copyrighted audio samples, recordings, or external `.wav`/`.qoa` files are copied or redistributed.**

| Asset / Signal | File / Function | Provenance Category | License | Description |
| --- | --- | --- | --- | --- |
| `sine_440` | `signals.mbt` / `examples/sine_440.wav` | Original Synthetic | Apache-2.0 | 440 Hz mono sinusoid (44,100 Hz, 16-bit PCM) |
| `sine_sweep` | `signals.mbt` | Original Synthetic | Apache-2.0 | 100 Hz → 8,000 Hz mono linear frequency chirp |
| `stereo_chord` | `signals.mbt` / `examples/stereo_chord.wav` | Original Synthetic | Apache-2.0 | 2-channel stereo A-major triad with envelope |
| `impulse_step` | `signals.mbt` | Original Synthetic | Apache-2.0 | Sharp impulses + square step transitions (LMS penalty stress) |
| `white_noise` | `signals.mbt` | Original Synthetic | Apache-2.0 | Deterministic SplitMix32/LCG broadband noise |
| `silence_clipping` | `signals.mbt` | Original Synthetic | Apache-2.0 | Silence (`0`), ±1 dither, and full-scale `-32768`/`+32767` clipping |
| `surround_6ch` | `signals.mbt` | Original Synthetic | Apache-2.0 | 6-channel (5.1) interleaved multi-frequency signal |
| `octa_8ch` | `signals.mbt` | Original Synthetic | Apache-2.0 | 8-channel (7.1 max QOA channels) interleaved signal |

## Offline Independent Reference Verification

- [`verification/verify_oracle.py`](verification/verify_oracle.py) implements an independent Python 3 QOA encoder/decoder oracle (standard library only, zero pip dependencies) and, when a C compiler (`gcc`) is available on the host, additionally compiles an isolated temporary C99 QOA reference harness to confirm **0-byte difference** across C99, Python, and MoonBit (`js`, `wasm-gc`, and `native`) release outputs. No external C source code is bundled or linked into the MoonBit runtime.
