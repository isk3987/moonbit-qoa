# MoonBit QOA (`isk3987/qoa`)

**Bit-exact pure MoonBit 1.0 port of [QOA — Quite OK Audio](https://github.com/phoboslab/qoa) (`phoboslab/qoa`)** with streaming chunked encoding, O(1) causal early-stop random-access seeking, zero-dependency RIFF/WAVE 16-bit PCM (`WAVE_FORMAT_PCM` + `WAVE_FORMAT_EXTENSIBLE`) I/O, ecosystem PCM interop, SHA-256 audio quality audit certificates, and standalone SVG waveform/residual visualization.

- **Published Package**: Live on [mooncakes.io (`isk3987/qoa@0.2.1`)](https://mooncakes.io/docs/isk3987/qoa) — install via `moon add isk3987/qoa@0.2.1`
- **100% Bit-Exact Conformance**: Matches upstream `phoboslab/qoa` (`qoa.h`, commit `bc0589710ff6aa2f50e08fb4d0a815d567bc0f3e`) **byte-for-byte (0-byte difference)** across every lookup table, 4-tap Sign-Sign LMS prediction/update, 32-bit `qoa_div` rounding-away-from-zero semantics, LMS weight-growth penalty, previous-slice scalefactor search order, and big-endian 64-bit slice bit-packing.
- **Pure MoonBit 1.0 (`moonc >= 1.0.0-rc3`)**: Zero third-party runtime dependencies (`moonbitlang/core` only), zero C FFI, zero `unwrap()`/`panic()`/`abort()` across all non-test `.mbt` modules, zero warnings (`--deny-warn`) across **JavaScript (`js`)**, **WebAssembly GC (`wasm-gc`)**, and **Native (`native`)** in both debug and `--release` modes.
- **Full Delivery Loop**: Modular root package + frozen `pkg.generated.mbti` + streaming encoder/decoder + RIFF/WAVE codec + SHA-256 audit certificates + SVG waveform renderer + 3 runnable `cmd/` demos + CommonJS foreign library (`js/`) + zero-dependency Node.js CLI (`tools/qoa.cjs`) + standalone external consumer (`examples/public_consumer/`) + independent Python 3 & C99 `gcc` oracle verification.
- **License & Attribution**: Licensed under the verbatim OSI **Apache License, Version 2.0** ([`LICENSE`](LICENSE)), with full upstream `phoboslab/qoa` MIT copyright and permission notice preserved in [`NOTICE`](NOTICE) and file-by-file provenance in [`SOURCES.md`](SOURCES.md) (offline `verification/` excluded from published archive via [`.moonignore`](.moonignore)).

## Feature Matrix

| Capability | Module / Tool | Key API / Command | Verification |
| --- | --- | --- | --- |
| **Bit-Exact QOA Codec (`1..8` ch, `1..16.7M Hz`)** | `encoder.mbt`, `decoder.mbt`, `lms.mbt`, `qoa_tables.mbt` | `encode_pcm`, `encode_pcm_with_error`, `decode_qoa`, `inspect_qoa` | 0-byte diff vs `phoboslab/qoa` (`qoa.h`) + Python 3 + C99 `gcc` |
| **Streaming Encode & Causal Early-Stop O(1) Seek** | `streaming.mbt` | `QoaStreamEncoder`, `QoaStreamDecoder::seek_sample`, `decode_range` | Bit-exact vs single-shot `encode_pcm` & full `decode_qoa` |
| **RIFF/WAVE 16-bit PCM & `WAVE_FORMAT_EXTENSIBLE`** | `wav.mbt` | `encode_wav`, `encode_wav_extensible`, `decode_wav` | 1ch–8ch (5.1/7.1) + `JUNK`/`LIST`/`INFO` skipping + fail-closed checks |
| **Web Audio / DSP Ecosystem PCM Interop** | `types.mbt` | `from_pcm16_le_bytes`, `to_planar`, `from_normalized_f64` | Lossless round-trip + fail-closed `NaN`/`Inf` rejection |
| **FIPS 180-4 SHA-256 Quality Audit & SVG Charts** | `audit.mbt`, `svg.mbt`, `signals.mbt` | `audit_roundtrip`, `audit_qoa_against_pcm`, `render_waveform_svg` | NIST SHA-256 vectors + multi-probe seek + XML-escaped SVG |
| **Zero-Dep Node.js CLI & External Consumer** | `js/api.mbt`, `tools/qoa.cjs`, `examples/public_consumer/` | `encode [--streaming]`, `decode`, `seek`, `inspect`, `audit`, `bench`, `svg` | 35 CLI subprocess checks + 3-backend isolated `moon work` consumer |

---

## Key Features

1. **Bit-Exact QOA Specification Codec (`qoa_tables.mbt`, `lms.mbt`, `encoder.mbt`, `decoder.mbt`)**
   - Exact specification lookup tables: `qoa_quant_tab[17]`, `qoa_scalefactor_tab[16]`, `qoa_reciprocal_tab[16]`, `qoa_dequant_tab[16][8]`.
   - Zero-allocation inline 4-tap Sign-Sign LMS predictor (`QoaLms`) with initial weights `[0, 0, -8192, 16384]`, `weights_penalty`, and `qoa_clamp_s16`.
   - Full support for `1..=8` channels, sample rates `1..=16,777,215 Hz`, arbitrary sample lengths (including partial final slices `< 20` and partial final frames `< 5120`), and exact cumulative squared-error reporting (`encode_pcm_with_error`).
   - Strict byte-offset error diagnostics (`QoaError`: `InvalidMagic`, `TruncatedData`, `InvalidChannels`, `InvalidSampleRate`, `InvalidSampleCount`, `InvalidFrameSize`, `FrameHeaderMismatch`, `SampleOutOfRange`, `InvalidSeekTarget`, `InvalidWavFormat`).
2. **Streaming Encoder & Causal Early-Stop Random-Access Seeking Decoder (`streaming.mbt`)**
   - `QoaStreamEncoder`: incremental chunked `push_samples` + `flush` (accepting arbitrary chunk sizes), explicit per-frame `encode_frame`, and exact cumulative `encoded_squared_error()`, producing 100% byte-identical output to single-shot `encode_pcm` plus streaming (`samples == 0`) or patched static (`finalize_header`) headers.
   - `QoaStreamDecoder`: frame-indexed bitstream validator with `decode_next_frame`, out-of-order `decode_frame_by_index`, O(1) `seek_sample` on static QOA files (O(log F) binary search on variable-frame streaming files), and causal slice early-stopping `decode_range` (stops immediately once the requested slice window finishes rather than decoding trailing slices in the frame).
3. **Zero-Dependency RIFF/WAVE 16-bit PCM (`WAVE_FORMAT_PCM` + `WAVE_FORMAT_EXTENSIBLE`) & Ecosystem Interop (`wav.mbt`, `types.mbt`)**
   - Canonical 44-byte `encode_wav` (`wFormatTag = 1`) and 68-byte `encode_wav_extensible` (`wFormatTag = 0xFFFE`, `KSDATAFORMAT_SUBTYPE_PCM` with standard 1ch–7.1 speaker masks).
   - Strict fail-closed `decode_wav` supporting both `WAVE_FORMAT_PCM` and multi-channel `WAVE_FORMAT_EXTENSIBLE` (FFmpeg/Windows/DAW 5.1 & 7.1 WAVs), cleanly skipping arbitrary metadata chunks (`LIST`, `INFO`, `JUNK`, `bext`, `fact`, `cue `, etc.) with RIFF even-byte alignment, while rejecting non-PCM GUIDs, non-16-bit depths, corrupt `byte_rate`, or duplicate chunks with exact byte-offset diagnostics.
   - Direct `PcmAudio` ecosystem bridge primitives for Web Audio API, game engines, and MoonBit DSP stacks (`from_pcm16_le_bytes`/`to_pcm16_le_bytes`, `from_planar`/`to_planar`, `from_normalized_f64`/`to_normalized_f64`).
4. **Synthetic Signal Suite, SHA-256 Quality Audit & SVG Visualizer (`signals.mbt`, `audit.mbt`, `svg.mbt`)**
   - 8 built-in deterministic audio test signals: `sine_440`, `sine_sweep`, `stereo_chord`, `impulse_step`, `white_noise`, `silence_clipping`, `surround_6ch` (5.1), and `octa_8ch` (7.1).
   - Pure MoonBit FIPS 180-4 `sha256_hex` + independent `QoaAuditCertificate` computing compression ratio, bitrate (bps & bits/sample), per-channel and overall MSE / RMSE / MAE / peak error / SNR (dB) / PSNR (dB), structural framing validation, random-access seek parity, and lossless WAV round-trip verification.
   - Pure MoonBit `render_waveform_svg` generating XML-escaped standalone `<svg>` charts displaying original vs. decoded waveforms, auto-scaled quantization residual with `±RMSE` band, residual histogram, and SHA-256 digest banner.

---

## Installation & Quick Start

Requires MoonBit `moonc >= 1.0.0-rc3`. Published live on [mooncakes.io (`isk3987/qoa@0.2.1`)](https://mooncakes.io/docs/isk3987/qoa).

```bash
moon add isk3987/qoa@0.2.1
```

### MoonBit Library Usage

See [`README.mbt.md`](README.mbt.md) for 5 executable `mbt check` documentation tests verified automatically by `moon test`. Minimal example:

```moonbit
let pcm = @qoa.generate_signal("stereo_chord", samplerate=44100, samples_per_channel=8000).unwrap()
let (qoa_bytes, decoded, cert) = @qoa.audit_roundtrip(pcm, min_snr_db=45.0).unwrap()
assert_true(cert.certified)
let wav_bytes = @qoa.encode_wav(decoded).unwrap()
let sdec = @qoa.QoaStreamDecoder::new(qoa_bytes).unwrap()
let window = sdec.decode_range(5100, 64).unwrap() // O(1) random seek across frame boundary
let svg = @qoa.render_waveform_svg(pcm, decoded, cert).unwrap()
```

### Runnable `cmd/` Examples

```bash
# End-to-end encode -> decode -> WAV round-trip -> streaming seek -> audit summary
moon run cmd/main --target js
moon run cmd/main --target wasm-gc
moon run cmd/main --target native

# Full 20-case benchmark & boundary conformance matrix (JSONL)
moon run cmd/audit_suite --target native

# Standalone SVG waveform & quantization residual chart
moon run cmd/render_svg --target wasm-gc > qoa_waveform.svg
```

### Zero-Dependency Node.js CLI (`tools/qoa.cjs`)

First build the JS release bundle (`moon build --target js --release`), then invoke `tools/qoa.cjs`:

```bash
node tools/qoa.cjs --help
node tools/qoa.cjs encode examples/sine_440.wav out.qoa
node tools/qoa.cjs encode --streaming examples/sine_440.wav out_stream.qoa
node tools/qoa.cjs inspect out.qoa
node tools/qoa.cjs decode out.qoa out_decoded.wav
node tools/qoa.cjs seek --start 500 --count 120 out.qoa window.wav
node tools/qoa.cjs audit --min-snr 50 examples/sine_440.wav out.qoa
node tools/qoa.cjs bench all --samples 2000
node tools/qoa.cjs svg --channel 0 examples/stereo_chord.wav waveform.svg
```

All JSON outputs follow the versioned schema `"schema": "moonbit.qoa.v1"`, support `--out <file>` and `--exclusive` atomic publish (temp file + `fsync` + hard-link refusing overwrites), binary stdin via `-`, and deterministic exit codes (`0` success/certified, `2` usage/IO/format error, `3` audit certification gate failed).

---

## Reproducible Verification

```bash
# 1. Compiler minimum version gate (>= 1.0.0-rc3)
python3 tools/check-moonc-version.py

# 2. Formatting, public API interface snapshot (.mbti), and multi-target check
moon fmt --check
moon info --target wasm-gc
moon check --target all --deny-warn

# 3. Full test suite (48 tests incl. 5 README.mbt.md doc tests) on all 3 backends (debug + --release)
moon test --target js --deny-warn
moon test --target wasm-gc --deny-warn
moon test --target native --deny-warn
moon test --target js --release --deny-warn
moon test --target wasm-gc --release --deny-warn
moon test --target native --release --deny-warn

# 4. Release builds on all 3 backends
moon build --target js --release --deny-warn
moon build --target wasm-gc --release --deny-warn
moon build --target native --release --deny-warn

# 5. Mooncakes package archive (.moonignore verified) + 10 adversarial mutant rejections
moon package --list
python3 tools/ci-package.py

# 6. Node.js CLI contracts (35 checks) & standalone public-package consumer on 3 backends
python3 tools/ci-consumers.py
python3 tools/ci-public-consumer.py

# 7. Independent Python 3 + C99 gcc bit-exact oracle, 3-backend parity & LICENSE SHA-256 check
python3 verification/verify_oracle.py

# 8. Release end-to-end performance benchmark
python3 tools/bench_perf.py
```

### Verified Highlights (Full Tables in [`VALIDATION.md`](VALIDATION.md))

- **Bit-Exact Conformance**: **0-byte difference** between MoonBit (`js`, `wasm-gc`, `native`), Python 3 oracle, and C99 `gcc` oracle across all 12 boundary/multi-channel cases (`1..5121` samples, `1..8` channels, `1..16,777,215 Hz`), both classic WAV fixtures (`examples/sine_440.wav`, `examples/stereo_chord.wav`), 6ch (5.1) & 8ch (7.1) `WAVE_FORMAT_EXTENSIBLE` WAVs, and streaming (`samples == 0`) + cross-frame `seek` extraction, plus verified golden vectors against `gcc -O2`-compiled upstream `phoboslab/qoa` (`qoa.h`).
- **3-Backend Parity**: **0-byte bitstream drift** across all 20 `cmd/audit_suite` workloads (max floating-point metric drift `3.553e-15`).
- **Audio Quality (`6000` samples/ch @ `44.1 kHz`)**: `sine_440` `68.52 dB` SNR (`4.89x`), `sine_sweep` `71.38 dB` SNR (`4.89x`), `stereo_chord` `63.30 dB` SNR (`4.91x`), `surround_6ch` `47.91 dB` SNR (`4.93x`), `octa_8ch` `55.89 dB` SNR (`4.93x`).
- **Release Throughput (`cmd/audit_suite`, 20 full workloads incl. forward cross-frame & backward rewind seek audit, `moonc v1.0.0-rc3`, median of 5 runs)**: Native **`35.15 ms`** (min `29.88 ms`), Wasm-GC **`71.87 ms`** (min `66.88 ms`), JS **`215.37 ms`** (min `185.12 ms`).

---

## Project Layout

```text
moonbit-qoa/
├── .github/workflows/ci.yml      # Full 12-step CI pipeline (rc3, 3-backend debug & --release)
├── .moonignore                   # Excludes offline verification/ and build artifacts from published ZIP
├── LICENSE                       # Verbatim OSI Apache-2.0 (11,358 B, SHA-256 verified)
├── NOTICE                        # Apache-2.0 notice + verbatim upstream phoboslab/qoa MIT license
├── SOURCES.md                    # Specification, upstream port, and fixture provenance
├── VALIDATION.md                 # Full verification matrix, 3-backend parity & performance report
├── PROPOSAL.md                   # Formal hackathon project proposal
├── README.md / README.mbt.md     # Documentation & 5 executable `mbt check` doc tests
├── moon.mod / moon.pkg           # MoonBit 1.0 module & package configuration
├── pkg.generated.mbti            # Frozen public API interface snapshot
├── types.mbt                     # Constants, QoaDesc, PcmAudio, QoaFrameInfo, QoaError
├── qoa_tables.mbt                # Exact QOA lookup tables, qoa_div, clamp, BE u64 helpers
├── lms.mbt                       # 4-tap Sign-Sign LMS predictor & weight penalty
├── encoder.mbt / decoder.mbt     # Bit-exact static/frame QOA encoder, decoder, inspector
├── streaming.mbt                 # QoaStreamEncoder & O(1) random-access QoaStreamDecoder
├── wav.mbt                       # Zero-dependency RIFF/WAVE 16-bit PCM LE codec
├── signals.mbt                   # 8 deterministic synthetic audio test signals
├── audit.mbt                     # Pure MoonBit SHA-256 & QoaAuditCertificate
├── svg.mbt                       # Pure MoonBit SVG waveform & quantization residual renderer
├── *_test.mbt / *_wbtest.mbt     # 43 unit, golden-vector, conformance, adversarial boundary & whitebox tests
├── cmd/{main,audit_suite,render_svg}/  # 3 runnable multi-backend CLI examples
├── js/                           # CommonJS foreign_library exports
├── examples/{sine_440.wav,stereo_chord.wav,public_consumer/}
├── tools/                        # qoa.cjs CLI + compiler/package/consumer/perf gates
└── verification/verify_oracle.py # Independent Python 3 + C99 gcc oracle & 3-backend parity
```

---

## Scope & Explicit Non-Goals

- Supports uncompressed 16-bit signed linear PCM RIFF/WAVE (`wFormatTag = 1`, `BitsPerSample = 16`, `1..=8` channels) and multi-channel `WAVE_FORMAT_EXTENSIBLE` (`wFormatTag = 0xFFFE` with `KSDATAFORMAT_SUBTYPE_PCM` and 16 valid bits per sample). Non-PCM WAV encodings (IEEE 32-bit float, 24-bit/32-bit PCM, ADPCM, non-PCM extensible GUIDs) are rejected fail-closed with explicit `InvalidWavFormat` byte-offset errors.
- Supports `1..=8` channels matching `QOA_MAX_CHANNELS` in upstream `phoboslab/qoa`.
- Does not include OS audio device playback/capture drivers, lossless audio compression (FLAC/ALAC), or perceptual psychoacoustic codecs (Opus/MP3/AAC).
