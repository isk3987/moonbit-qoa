# Validation & Verification Report (`VALIDATION.md`)

This document records the reproducible bit-exact verification matrix, 3-backend parity measurements, release performance benchmarks, CLI contract results, package archive mutant gate results, and compatibility boundaries for **`isk3987/qoa` (`moonbit-qoa`) `v0.2.1`**.

---

## 1. Verified Toolchain & Environment

- **MoonBit Compiler**: `moonc >= 1.0.0-rc3` (enforced by [`tools/check-moonc-version.py`](tools/check-moonc-version.py); verified locally on `moonc v1.0.0-rc3+59b6157b9` / `moon 0.1.20261218` and configured for GitHub Actions `ubuntu-24.04` CI).
- **Compilation Backends**: JavaScript (`js`), WebAssembly GC (`wasm-gc`), and Native (`native`) — all checked, tested (debug AND `--release`), and release-built with `--deny-warn` and zero warnings.
- **Runtime Dependencies**: Zero third-party dependencies (`moonbitlang/core` only), zero C FFI.
- **License & Attribution Integrity**:
  - Root [`LICENSE`](LICENSE) matches official OSI Apache License 2.0 verbatim (`11,358` bytes, SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`).
  - [`NOTICE`](NOTICE) and [`SOURCES.md`](SOURCES.md) preserve the verbatim upstream `phoboslab/qoa` MIT copyright (`Copyright (c) 2023 Dominic Szablewski`) and permission notice.

---

## 2. Bit-Exact Verification vs. Upstream `phoboslab/qoa`, Python 3 & C99 Oracles

[`verification/verify_oracle.py`](verification/verify_oracle.py) verifies **0-byte difference** across MoonBit (`js`, `wasm-gc`, `native`), an independent Clean-Room Python 3 QOA reference codec (stdlib only), and a temporary C99 QOA reference binary compiled with `gcc -O2 -std=c99`:

```bash
python3 verification/verify_oracle.py
```

### 2.1 Upstream `phoboslab/qoa` (`qoa.h`) Direct Golden Vectors (`qoa_codec_test.mbt`)

Verified directly against `gcc -O2`-compiled upstream `phoboslab/qoa` (`qoa.h`, commit `bc0589710ff6aa2f50e08fb4d0a815d567bc0f3e`, SHA-256 `7b2396063eb960b10001db7db28ba25e284d4e772191968012e612dc8834952c`), including exact 32-bit `qoa_div` wraparound behavior on full-scale `±32768` transitions:

| Vector | Format | QOA Size | Exact Total Squared Error | Bitstream Diff vs `qoa.h` | Decoded PCM Diff vs `qoa.h` | Status |
| --- | --- | :---: | :---: | :---: | :---: | :---: |
| `EXTREME40` | `1ch / 44100 Hz / 40` (silence + `±32768` clip + impulse) | `48 B` | `19,505,034,311` | **0 bytes** | **0 samples** | **PASS** |
| `STEREO23` | `2ch / 48000 Hz / 23` (3-sample partial tail slice) | `80 B` | `24,176,207` | **0 bytes** | **0 samples** | **PASS** |
| `SINGLE1` | `1ch / 8000 Hz / 1` (single-sample stream) | `40 B` | `115,600` | **0 bytes** | **0 samples** | **PASS** |

### 2.2 Boundary & Multi-Channel Conformance Matrix (12/12 Cases, 0-Byte Diff vs. Python 3 + C99 `gcc`)

| Case ID | Channels | Sample Rate | Samples/ch | QOA Bytes | QOA SHA-256 (Prefix) | Diff vs Python 3 | Diff vs C99 `gcc` | 3-Backend Drift |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `edge_1ch_1samp` | 1 | `8,000 Hz` | 1 | `40 B` | `85633046bf468d91` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_1ch_19samp` | 1 | `22,050 Hz` | 19 | `40 B` | `9ff8540bb9d412b3` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_1ch_20samp` | 1 | `44,100 Hz` | 20 | `40 B` | `ef59a03a93d77b67` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_1ch_21samp` | 1 | `48,000 Hz` | 21 | `48 B` | `b70bceec63f46cd1` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_2ch_37samp` | 2 | `44,100 Hz` | 37 | `80 B` | `7677fd5148a206b3` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_1ch_5119samp` | 1 | `44,100 Hz` | 5,119 | `2,080 B` | `428fbd55b0ab9077` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_1ch_5120samp` | 1 | `44,100 Hz` | 5,120 | `2,080 B` | `163d104d52187586` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_1ch_5121samp` | 1 | `44,100 Hz` | 5,121 | `2,112 B` | `7549a7f641e93418` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_6ch_300samp` | 6 | `48,000 Hz` | 300 | `832 B` | `6d8b7aa6f99ae300` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_8ch_257samp` | 8 | `96,000 Hz` | 257 | `976 B` | `d85bddf979cc01da` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_sr_min_1hz` | 1 | `1 Hz` | 45 | `56 B` | `e6e46a48eff421cd` | **0 bytes** | **0 bytes** | **0 bytes** |
| `edge_sr_max_16777215hz` | 2 | `16,777,215 Hz` | 45 | `96 B` | `59f84fdda571db9c` | **0 bytes** | **0 bytes** | **0 bytes** |

### 2.3 End-to-End Binary WAV Fixture Verification (CLI vs. Python 3 + C99 `gcc`)

| WAV Fixture | Format | QOA Size | SNR (dB) | QOA SHA-256 (Prefix) | Bitstream Diff (MoonBit vs Python & C99) | Decoded PCM Diff |
| --- | --- | :---: | :---: | :---: | :---: | :---: |
| `examples/sine_440.wav` | `1ch / 44100 Hz / 2000` | `832 B` | `64.25 dB` | `f5b1dfbcd6785493` | **0 bytes** | **0 samples** |
| `examples/stereo_chord.wav` | `2ch / 44100 Hz / 2000` | `1,648 B` | `62.58 dB` | `aba99074848be76b` | **0 bytes** | **0 samples** |
| `surround_51_ext.wav` (`0xFFFE`) | `6ch / 48000 Hz / 520` | `1,360 B` | — | Verified live | **0 bytes** | **0 samples** |
| `surround_71_ext.wav` (`0xFFFE`) | `8ch / 96000 Hz / 317` | `1,168 B` | — | Verified live | **0 bytes** | **0 samples** |
| `mf_stereo_stream.qoa` + `seek 5100+64` | `2ch / 44100 Hz / 6000` | Streaming | — | Payload + seek | **0 bytes** | **0 samples** |

---

## 3. Synthetic Audio Benchmark Audit Matrix & 3-Backend Parity (`cmd/audit_suite`)

All **8 synthetic benchmark signals** (`44,100 Hz`, `6,000` samples/channel = 2 frames `5120 + 880`) verified across `js`, `wasm-gc`, and `native`:
- **Cross-Backend Bitstream Drift (`js` vs `wasm-gc` vs `native`)**: **0 bytes** across all 20 workloads (identical `orig_pcm_sha256`, `qoa_sha256`, `decoded_pcm_sha256`, and `overall_max_abs_error`).
- **Max Floating-Point Metric Drift (`js` vs `wasm-gc` vs `native`)**: **`3.553e-15`** (IEEE-754 double-precision rounding limit).

| Signal | Ch | QOA Bytes | Ratio | Bits/Sample | Bitrate (kbps) | SNR (dB) | PSNR (dB) | RMSE | Peak Err | Seek & WAV Exact | QOA SHA-256 (Prefix) |
| --- | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: | :---: |
| `sine_440` | 1 | `2,456 B` | `4.89x` | `3.27` | `144.4` | `68.52` | `74.23` | `6.37` | `330` | Yes / Yes | `0685d168aac5bf99` |
| `sine_sweep` | 1 | `2,456 B` | `4.89x` | `3.27` | `144.4` | `71.38` | `77.85` | `4.20` | `44` | Yes / Yes | `29ab807a9c319aaf` |
| `stereo_chord` | 2 | `4,888 B` | `4.91x` | `3.26` | `287.4` | `63.30` | `75.24` | `5.67` | `50` | Yes / Yes | `d2c696cdaee36857` |
| `impulse_step` | 1 | `2,456 B` | `4.89x` | `3.27` | `144.4` | `16.08` | `23.70` | `2139.77` | `35,053` | Yes / Yes | `7a6143d0d372eb8a` |
| `white_noise` | 1 | `2,456 B` | `4.89x` | `3.27` | `144.4` | `4.91` | `9.81` | `10589.07` | `53,919` | Yes / Yes | `ff661de24e132dfb` |
| `silence_clipping` | 1 | `2,456 B` | `4.89x` | `3.27` | `144.4` | `13.78` | `18.55` | `3869.83` | `65,535` | Yes / Yes | `48330a36bf1c7817` |
| `surround_6ch` | 6 | `14,616 B` | `4.93x` | `3.25` | `859.4` | `47.91` | `55.74` | `53.48` | `6,030` | Yes / Yes | `3fe005331cfefc07` |
| `octa_8ch` | 8 | `19,480 B` | `4.93x` | `3.25` | `1145.4` | `55.89` | `65.99` | `16.44` | `1,033` | Yes / Yes | `3fad725ba8daa5fb` |

---

## 4. Test Suite Coverage (48 Tests Across All 3 Backends)

All **48 tests** pass on `js`, `wasm-gc`, and `native` in both debug and `--release` modes under `--deny-warn`:

| Test File | Tests | Scope |
| --- | :---: | --- |
| `qoa_codec_test.mbt` | 8 | Lookup table formulas, `qoa_div`, `qoa_clamp_s16`, LMS predict/update/pack/unpack, multi-frame sine round-trip, boundary lengths (`1, 19, 20, 21, 5119, 5120, 5121`), `1..8` channels, `1..16777215 Hz`, and 3 exact upstream `phoboslab/qoa` C golden vectors |
| `invariants_wbtest.mbt` | 4 | White-box big-endian u64 helpers, `sign_extend_i16`, negative arithmetic right shifts, `weights_penalty` activation threshold, and encoder/decoder LMS frame-boundary lockstep |
| `streaming_wav_test.mbt` | 6 | Arbitrary irregular chunk streaming encoder parity & `encoded_squared_error` vs `encode_pcm_with_error`, `QoaStreamDecoder` random seek & early-stop `decode_range` parity, RIFF/WAVE lossless round-trip & odd-padded `JUNK`/`LIST` chunk skipping, 1ch/2ch/6ch(5.1)/8ch(7.1) `WAVE_FORMAT_EXTENSIBLE` round-trip, and `PcmAudio` PCM16 LE bytes / planar / normalized `f64` interop |
| `audit_svg_test.mbt` | 5 | FIPS 180-4 SHA-256 NIST vectors, all 8 synthetic signal audit certificates, transparent SNR + XML-escaped SVG generation, `min_snr_db` certification gate rejection, and fail-closed `NaN`/`Inf`/channel-mismatch/negative-SNR/silence guards |
| `boundaries_test.mbt` | 10 | Strict byte-offset QOA decoder & multi-frame corruption diagnostics, 4ch/5ch/7ch multi-frame + single-sample tail frame seek parity, partial tail slice unused-bit zeroing (`1..=19`), adversarial extreme LMS/sf=15 s16-clamp stability, WAV & `WAVE_FORMAT_EXTENSIBLE` fail-closed diagnostics (`IEEE_FLOAT` GUID, invalid `wValidBitsPerSample`, corrupt `byte_rate`, duplicate chunks, chunk overrun/unaligned/short-fmt), `NaN`/`Inf` f64 & `Int32` seek overflow safety |
| `conformance_test.mbt` | 10 | Channel independence invariant, manual `encode_frame` parity, buffered `push_samples` guard, out-of-order `decode_frame_by_index` & `decode_frame_at`, variable-frame streaming binary-search seek, mid-stream format change per-frame duration/bitrate & intra-segment `decode_range`, non-final static frame rejection, extended 18-byte `fmt ` & `data`-before-`fmt ` WAV parsing, 4-frame (`15,500` samples) exact squared-error accounting, SVG parameter bounds |
| `README.mbt.md` | 5 | Executable `mbt check` public API & ecosystem interop documentation tests |

---

## 5. Release Performance Benchmarks

Measured via [`tools/bench_perf.py`](tools/bench_perf.py) under `moonc v1.0.0-rc3+59b6157b9` running the full 20-case `cmd/audit_suite` release binary (end-to-end process wall time, median of 5 runs after warmup, including full PCM generation, QOA encoding with pure 32-bit/exact-f64 inner loop, decoding, multi-point forward cross-frame + backward rewind seek verification with causal slice early-stopping, WAV round-trip, SHA-256 hashing, and JSON output):

| Backend | Median Wall Time (20 Full Workloads) | Min Wall Time | Relative Speed vs JS |
| --- | :---: | :---: | :---: |
| **Native (`native --release`)** | **`35.15 ms`** | `29.88 ms` | **`6.13x`** |
| **WebAssembly GC (`wasm-gc --release`)** | **`71.87 ms`** | `66.88 ms` | **`3.00x`** |
| **JavaScript (`js --release`)** | **`215.37 ms`** | `185.12 ms` | `1.00x` |

---

## 6. Packaging, CLI Contracts & External Consumer Gates

- **Mooncakes Package Archive (`tools/ci-package.py`)**: Verifies the real `moon package --list` ZIP archive (`isk3987-qoa-0.2.1.zip`), `.moonignore` exclusion of offline `verification/`, OSI Apache-2.0 `LICENSE` SHA-256, upstream MIT `NOTICE` presence, exact MoonBit source sync, and rejects **10 adversarial mutant ZIP archives** (`missing-readme`, `altered-license`, `missing-notice`, `credential`, `build-artifact`, `unsafe-path`, `missing-encoder`, `stale-decoder`, `extra-source`, `leaked-verification`).
- **Node.js CLI Contracts (`tools/ci-consumers.py`)**: **35 real subprocess checks** covering `--help`, `encode` (including `--streaming` & 6ch 5.1 `WAVE_FORMAT_EXTENSIBLE` WAV), `decode`, `seek` (`--start`/`--count` cross-frame & stdin `-` & bounds errors), `inspect`, `audit`, `bench`, `svg`, `--signal`, `--min-snr` exit `0`/`3`, `--out`, `--exclusive` atomic publish + overwrite refusal exit `2`, binary stdin `-`, Unicode + space paths across CWD, corrupted QOA/WAV inputs, and `"schema": "moonbit.qoa.v1"`.
- **Standalone Public Consumer (`tools/ci-public-consumer.py`)**: Isolated `moon work` workspace importing `"isk3987/qoa@0.2.1"` via `examples/public_consumer/` (declaring `license = "Apache-2.0"`), passing `--deny-warn` with zero `unwrap()` and exercising `encode_wav_extensible`, `PcmAudio` bytes/planar/f64 interop, streaming encode/seek, and SVG rendering with **0-byte diff** (`qoa=4888B`, `sha256=d2c696cdaee36857`, `snr=63.30 dB`, `svg=18436B`) on JS, Wasm-GC, and Native.

---

## 7. Explicit Non-Goals & Compatibility Boundaries

- **WAV Format Scope**: Supports 16-bit signed linear PCM WAV (`wFormatTag = 1`, `BitsPerSample = 16`, `1..=8` channels) and multi-channel `WAVE_FORMAT_EXTENSIBLE` (`wFormatTag = 0xFFFE`, `KSDATAFORMAT_SUBTYPE_PCM`, 16 valid bits per sample). IEEE float, 24-bit/32-bit PCM, ADPCM, and non-PCM extensible GUIDs are rejected fail-closed with `InvalidWavFormat`.
- **Channel Limit**: Matches `phoboslab/qoa` (`QOA_MAX_CHANNELS = 8`, covering Mono through 7.1 surround).
- **Out-of-Scope Domains**: Real-time OS audio hardware I/O drivers, lossless audio formats (FLAC/ALAC), and perceptual psychoacoustic codecs (Opus/MP3/AAC).
