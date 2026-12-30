#!/usr/bin/env python3
"""
Independent Clean-Room Python 3 (+ optional C99 gcc) Bit-Exact QOA Oracle & 3-Backend Parity Harness.

Verifies:
1. Byte-for-byte integrity of root LICENSE against official OSI Apache-2.0 SHA-256,
   plus verbatim upstream phoboslab/qoa MIT attribution in NOTICE and SOURCES.md.
2. Independent Clean-Room Python 3 QOA specification encoder & decoder (stdlib only)
   producing 0-byte difference (identical length, exact hex, exact SHA-256, exact decoded
   PCM SHA-256, and exact total squared error) against MoonBit across:
     - All 12 pure-integer boundary & multi-channel cases (1..5121 samples, 1..8 ch, 1..16777215 Hz)
     - Both binary WAV fixtures (`examples/sine_440.wav`, `examples/stereo_chord.wav`)
3. Automatic C99 reference cross-check when `gcc` is available on PATH: compiles an isolated
   C99 QOA reference harness in a temp directory and confirms 0-byte difference across C99,
   Python 3, and MoonBit JS / Wasm-GC / Native.
4. Full 3-backend release parity (`js`, `wasm-gc`, `native`) across all 20 `cmd/audit_suite`
   workloads (8 synthetic audio benchmarks + 12 boundary conformance cases): 0-byte bitstream
   drift and < 1e-12 floating-point metric drift.
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import struct
import subprocess
import tempfile
import wave
from pathlib import Path
from typing import List, Tuple

ROOT = Path(__file__).resolve().parents[1]
OFFICIAL_APACHE_2_0_SHA256 = (
    "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30"
)

# ---------------------------------------------------------------------------
# Independent Clean-Room Python 3 QOA Specification Implementation
# ---------------------------------------------------------------------------

QOA_MAGIC = 0x716F6166
QOA_SLICE_LEN = 20
QOA_SLICES_PER_FRAME = 256
QOA_FRAME_LEN = QOA_SLICES_PER_FRAME * QOA_SLICE_LEN
QOA_LMS_LEN = 4

QUANT_TAB = (7, 7, 7, 5, 5, 3, 3, 1, 0, 0, 2, 2, 4, 4, 6, 6, 6)
RECIPROCAL_TAB = (
    65536, 9363, 3121, 1457, 781, 475, 311, 216,
    156, 117, 90, 71, 57, 47, 39, 32,
)
DEQUANT_TAB = (
    (1, -1, 3, -3, 5, -5, 7, -7),
    (5, -5, 18, -18, 32, -32, 49, -49),
    (16, -16, 53, -53, 95, -95, 147, -147),
    (34, -34, 113, -113, 203, -203, 315, -315),
    (63, -63, 210, -210, 378, -378, 588, -588),
    (104, -104, 345, -345, 621, -621, 966, -966),
    (158, -158, 528, -528, 950, -950, 1477, -1477),
    (228, -228, 760, -760, 1368, -1368, 2128, -2128),
    (316, -316, 1053, -1053, 1895, -1895, 2947, -2947),
    (422, -422, 1405, -1405, 2529, -2529, 3934, -3934),
    (548, -548, 1828, -1828, 3290, -3290, 5117, -5117),
    (696, -696, 2320, -2320, 4176, -4176, 6496, -6496),
    (868, -868, 2893, -2893, 5207, -5207, 8099, -8099),
    (1064, -1064, 3548, -3548, 6386, -6386, 9933, -9933),
    (1286, -1286, 4288, -4288, 7718, -7718, 12005, -12005),
    (1536, -1536, 5120, -5120, 9216, -9216, 14336, -14336),
)


def s32(v: int) -> int:
    v &= 0xFFFFFFFF
    return v - 0x100000000 if v >= 0x80000000 else v


def s16(v: int) -> int:
    v &= 0xFFFF
    return v - 0x10000 if v >= 0x8000 else v


def clamp(v: int, lo: int, hi: int) -> int:
    return lo if v < lo else (hi if v > hi else v)


def qoa_div_py(v: int, sf: int) -> int:
    recip = RECIPROCAL_TAB[sf]
    n = s32(s32(v * recip) + (1 << 15)) >> 16
    n = n + ((1 if v > 0 else 0) - (1 if v < 0 else 0)) - ((1 if n > 0 else 0) - (1 if n < 0 else 0))
    return n


def qoa_encode_py(samples: List[int], channels: int, samplerate: int) -> Tuple[bytes, int]:
    total_samples = len(samples) // channels
    out = bytearray()
    out.extend(struct.pack(">Q", (QOA_MAGIC << 32) | total_samples))
    lms_h = [[0, 0, 0, 0] for _ in range(channels)]
    lms_w = [[0, 0, -(1 << 13), 1 << 14] for _ in range(channels)]
    total_error = 0

    for frame_start in range(0, total_samples, QOA_FRAME_LEN):
        frame_len = min(QOA_FRAME_LEN, total_samples - frame_start)
        slices = (frame_len + QOA_SLICE_LEN - 1) // QOA_SLICE_LEN
        frame_size = 8 + QOA_LMS_LEN * 4 * channels + 8 * slices * channels
        prev_sf = [0] * channels

        fh = (channels << 56) | (samplerate << 32) | (frame_len << 16) | frame_size
        out.extend(struct.pack(">Q", fh))
        for c in range(channels):
            hw = 0
            ww = 0
            for i in range(4):
                hw = (hw << 16) | (lms_h[c][i] & 0xFFFF)
                ww = (ww << 16) | (lms_w[c][i] & 0xFFFF)
            out.extend(struct.pack(">QQ", hw, ww))

        for s_idx in range(0, frame_len, QOA_SLICE_LEN):
            slice_len = min(QOA_SLICE_LEN, frame_len - s_idx)
            for c in range(channels):
                slice_start = (frame_start + s_idx) * channels + c
                slice_end = (frame_start + s_idx + slice_len) * channels + c
                init_h0, init_h1, init_h2, init_h3 = lms_h[c]
                init_w0, init_w1, init_w2, init_w3 = lms_w[c]

                best_rank = (1 << 64) - 1
                best_err = (1 << 64) - 1
                best_slice = 0
                best_h = (init_h0, init_h1, init_h2, init_h3)
                best_w = (init_w0, init_w1, init_w2, init_w3)
                best_sf = 0

                for sfi in range(16):
                    sf = (sfi + prev_sf[c]) & 15
                    deq_row = DEQUANT_TAB[sf]
                    h0, h1, h2, h3 = init_h0, init_h1, init_h2, init_h3
                    w0, w1, w2, w3 = init_w0, init_w1, init_w2, init_w3
                    sl = sf
                    cur_rank = 0
                    cur_err = 0

                    for si in range(slice_start, slice_end, channels):
                        sample = samples[si]
                        pred = s32(w0 * h0 + w1 * h1 + w2 * h2 + w3 * h3) >> 13
                        residual = sample - pred
                        scaled = qoa_div_py(residual, sf)
                        clamped = clamp(scaled, -8, 8)
                        q = QUANT_TAB[clamped + 8]
                        dq = deq_row[q]
                        rec = clamp(pred + dq, -32768, 32767)

                        wp = (s32(w0 * w0 + w1 * w1 + w2 * w2 + w3 * w3) >> 18) - 0x8FF
                        if wp < 0:
                            wp = 0
                        err = sample - rec
                        err_sq = err * err
                        cur_rank += err_sq + s32(wp * wp)
                        cur_err += err_sq
                        if cur_rank > best_rank:
                            break

                        delta = dq >> 4
                        w0 = s32(w0 + (-delta if h0 < 0 else delta))
                        w1 = s32(w1 + (-delta if h1 < 0 else delta))
                        w2 = s32(w2 + (-delta if h2 < 0 else delta))
                        w3 = s32(w3 + (-delta if h3 < 0 else delta))
                        h0, h1, h2, h3 = h1, h2, h3, rec
                        sl = (sl << 3) | q

                    if cur_rank < best_rank:
                        best_rank = cur_rank
                        best_err = cur_err
                        best_slice = sl
                        best_h = (h0, h1, h2, h3)
                        best_w = (w0, w1, w2, w3)
                        best_sf = sf

                prev_sf[c] = best_sf
                lms_h[c] = list(best_h)
                lms_w[c] = list(best_w)
                total_error += best_err
                best_slice <<= (QOA_SLICE_LEN - slice_len) * 3
                out.extend(struct.pack(">Q", best_slice))

    return bytes(out), total_error


def qoa_decode_py(data: bytes) -> Tuple[int, int, List[int]]:
    fh, = struct.unpack_from(">Q", data, 0)
    assert (fh >> 32) == QOA_MAGIC
    total_samples = fh & 0xFFFFFFFF
    p = 8
    first_hdr, = struct.unpack_from(">Q", data, p)
    channels = (first_hdr >> 56) & 0xFF
    samplerate = (first_hdr >> 32) & 0xFFFFFF
    out = [0] * (total_samples * channels)
    sample_cursor = 0

    while p < len(data):
        frame_hdr, = struct.unpack_from(">Q", data, p)
        p += 8
        f_ch = (frame_hdr >> 56) & 0xFF
        f_sr = (frame_hdr >> 32) & 0xFFFFFF
        f_samples = (frame_hdr >> 16) & 0xFFFF
        assert f_ch == channels and f_sr == samplerate
        lms_h = []
        lms_w = []
        for _ in range(channels):
            hw, ww = struct.unpack_from(">QQ", data, p)
            p += 16
            lms_h.append([s16(hw >> 48), s16(hw >> 32), s16(hw >> 16), s16(hw)])
            lms_w.append([s16(ww >> 48), s16(ww >> 32), s16(ww >> 16), s16(ww)])

        for s_idx in range(0, f_samples, QOA_SLICE_LEN):
            slice_end_s = min(s_idx + QOA_SLICE_LEN, f_samples)
            for c in range(channels):
                sl, = struct.unpack_from(">Q", data, p)
                p += 8
                sf = (sl >> 60) & 0xF
                sl = (sl << 4) & 0xFFFFFFFFFFFFFFFF
                deq_row = DEQUANT_TAB[sf]
                h0, h1, h2, h3 = lms_h[c]
                w0, w1, w2, w3 = lms_w[c]
                for idx in range(s_idx, slice_end_s):
                    pred = s32(w0 * h0 + w1 * h1 + w2 * h2 + w3 * h3) >> 13
                    q = (sl >> 61) & 0x7
                    dq = deq_row[q]
                    rec = clamp(pred + dq, -32768, 32767)
                    out[(sample_cursor + idx) * channels + c] = rec
                    sl = (sl << 3) & 0xFFFFFFFFFFFFFFFF
                    delta = dq >> 4
                    w0 = s32(w0 + (-delta if h0 < 0 else delta))
                    w1 = s32(w1 + (-delta if h1 < 0 else delta))
                    w2 = s32(w2 + (-delta if h2 < 0 else delta))
                    w3 = s32(w3 + (-delta if h3 < 0 else delta))
                    h0, h1, h2, h3 = h1, h2, h3, rec
                lms_h[c] = [h0, h1, h2, h3]
                lms_w[c] = [w0, w1, w2, w3]
        sample_cursor += f_samples

    assert sample_cursor == total_samples
    return channels, samplerate, out


def deterministic_int_pcm_py(channels: int, samples_per_channel: int, seed: int) -> List[int]:
    out = [0] * (samples_per_channel * channels)
    state = seed & 0xFFFFFFFF
    for t in range(samples_per_channel):
        for c in range(channels):
            state = (state ^ ((state << 13) & 0xFFFFFFFF)) & 0xFFFFFFFF
            state = (state ^ (state >> 17)) & 0xFFFFFFFF
            state = (state ^ ((state << 5) & 0xFFFFFFFF)) & 0xFFFFFFFF
            saw = ((t * (137 + c * 53)) % 24000) - 12000
            jit = (state & 0xFF) - 128
            if t % 64 == 0 and c == 0:
                v = 32767 if (t // 64) % 2 == 0 else -32768
            else:
                v = clamp(saw + jit * 12, -32768, 32767)
            out[t * channels + c] = v
    return out


def pcm_sha256_py(samples: List[int]) -> str:
    raw = struct.pack(f"<{len(samples)}h", *samples)
    return hashlib.sha256(raw).hexdigest()


# ---------------------------------------------------------------------------
# Optional Independent C99 Reference Harness (compiled in temp dir via gcc)
# ---------------------------------------------------------------------------

C99_HARNESS_SRC = r"""
/*
 * SPDX-License-Identifier: Apache-2.0
 * Original clean-room C99 QOA specification test harness authored for moonbit-qoa
 * (implementing the MIT-licensed QOA format specification; zero code copied from
 * upstream phoboslab/qoa qoa.h). Compiled only inside an ephemeral temp directory
 * during offline verification and excluded from the published Mooncakes package
 * via `.moonignore`.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static const int q_tab[17] = {7,7,7,5,5,3,3,1,0,0,2,2,4,4,6,6,6};
static const int r_tab[16] = {65536,9363,3121,1457,781,475,311,216,156,117,90,71,57,47,39,32};
static const int d_tab[16][8] = {
    {1,-1,3,-3,5,-5,7,-7}, {5,-5,18,-18,32,-32,49,-49},
    {16,-16,53,-53,95,-95,147,-147}, {34,-34,113,-113,203,-203,315,-315},
    {63,-63,210,-210,378,-378,588,-588}, {104,-104,345,-345,621,-621,966,-966},
    {158,-158,528,-528,950,-950,1477,-1477}, {228,-228,760,-760,1368,-1368,2128,-2128},
    {316,-316,1053,-1053,1895,-1895,2947,-2947}, {422,-422,1405,-1405,2529,-2529,3934,-3934},
    {548,-548,1828,-1828,3290,-3290,5117,-5117}, {696,-696,2320,-2320,4176,-4176,6496,-6496},
    {868,-868,2893,-2893,5207,-5207,8099,-8099}, {1064,-1064,3548,-3548,6386,-6386,9933,-9933},
    {1286,-1286,4288,-4288,7718,-7718,12005,-12005}, {1536,-1536,5120,-5120,9216,-9216,14336,-14336}
};

static inline int qdiv(int v, int sf) {
    int n = (v * r_tab[sf] + (1 << 15)) >> 16;
    return n + ((v > 0) - (v < 0)) - ((n > 0) - (n < 0));
}
static inline int qclamp(int v, int lo, int hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline void wr64(uint8_t *b, size_t *p, uint64_t v) {
    for (int i = 0; i < 8; i++) b[(*p)++] = (uint8_t)((v >> (56 - i * 8)) & 0xFF);
}

int main(int argc, char **argv) {
    if (argc != 5) return 2;
    int ch = atoi(argv[1]);
    int sr = atoi(argv[2]);
    FILE *fi = fopen(argv[3], "rb");
    FILE *fo = fopen(argv[4], "wb");
    if (!fi || !fo) return 3;
    fseek(fi, 0, SEEK_END);
    long fsz = ftell(fi);
    fseek(fi, 0, SEEK_SET);
    size_t n_elem = (size_t)fsz / 2;
    int16_t *pcm = (int16_t*)malloc(n_elem * sizeof(int16_t));
    if (fread(pcm, 2, n_elem, fi) != n_elem) return 4;
    fclose(fi);

    unsigned int total_samples = (unsigned int)(n_elem / (size_t)ch);
    unsigned int num_frames = (total_samples + 5119) / 5120;
    unsigned int num_slices = (total_samples + 19) / 20;
    size_t out_sz = 8 + (size_t)num_frames * (8 + 16 * (size_t)ch) + (size_t)num_slices * 8 * (size_t)ch;
    uint8_t *out = (uint8_t*)malloc(out_sz);
    size_t p = 0;
    wr64(out, &p, ((uint64_t)0x716F6166ULL << 32) | total_samples);

    int h[8][4] = {{0}}, w[8][4] = {{0}};
    for (int c = 0; c < ch; c++) { w[c][2] = -(1 << 13); w[c][3] = 1 << 14; }

    for (unsigned int fstart = 0; fstart < total_samples; fstart += 5120) {
        unsigned int flen = total_samples - fstart < 5120 ? total_samples - fstart : 5120;
        unsigned int slices = (flen + 19) / 20;
        unsigned int fsize = 8 + 16 * (unsigned int)ch + 8 * slices * (unsigned int)ch;
        int prev_sf[8] = {0};
        wr64(out, &p, ((uint64_t)ch << 56) | ((uint64_t)sr << 32) | ((uint64_t)flen << 16) | fsize);
        for (int c = 0; c < ch; c++) {
            uint64_t hw = 0, ww = 0;
            for (int i = 0; i < 4; i++) {
                hw = (hw << 16) | (uint16_t)(h[c][i] & 0xFFFF);
                ww = (ww << 16) | (uint16_t)(w[c][i] & 0xFFFF);
            }
            wr64(out, &p, hw); wr64(out, &p, ww);
        }
        for (unsigned int si0 = 0; si0 < flen; si0 += 20) {
            unsigned int slen = flen - si0 < 20 ? flen - si0 : 20;
            for (int c = 0; c < ch; c++) {
                uint64_t best_rank = ~(uint64_t)0, best_slice = 0;
                int bh[4], bw[4], bsf = 0;
                for (int sfi = 0; sfi < 16; sfi++) {
                    int sf = (sfi + prev_sf[c]) & 15;
                    int lh[4] = {h[c][0], h[c][1], h[c][2], h[c][3]};
                    int lw[4] = {w[c][0], w[c][1], w[c][2], w[c][3]};
                    uint64_t sl = (uint64_t)sf, rank = 0;
                    for (unsigned int k = 0; k < slen; k++) {
                        int sample = pcm[(fstart + si0 + k) * (unsigned int)ch + (unsigned int)c];
                        int pred = (lw[0]*lh[0] + lw[1]*lh[1] + lw[2]*lh[2] + lw[3]*lh[3]) >> 13;
                        int q = q_tab[qclamp(qdiv(sample - pred, sf), -8, 8) + 8];
                        int dq = d_tab[sf][q];
                        int rec = qclamp(pred + dq, -32768, 32767);
                        int wp = ((lw[0]*lw[0] + lw[1]*lw[1] + lw[2]*lw[2] + lw[3]*lw[3]) >> 18) - 0x8FF;
                        if (wp < 0) wp = 0;
                        long long err = (long long)sample - (long long)rec;
                        rank += (uint64_t)(err * err) + (uint64_t)(wp * wp);
                        if (rank > best_rank) break;
                        int delta = dq >> 4;
                        for (int i = 0; i < 4; i++) lw[i] += lh[i] < 0 ? -delta : delta;
                        lh[0] = lh[1]; lh[1] = lh[2]; lh[2] = lh[3]; lh[3] = rec;
                        sl = (sl << 3) | (uint64_t)q;
                    }
                    if (rank < best_rank) {
                        best_rank = rank; best_slice = sl; bsf = sf;
                        for (int i = 0; i < 4; i++) { bh[i] = lh[i]; bw[i] = lw[i]; }
                    }
                }
                prev_sf[c] = bsf;
                for (int i = 0; i < 4; i++) { h[c][i] = bh[i]; w[c][i] = bw[i]; }
                best_slice <<= (20 - slen) * 3;
                wr64(out, &p, best_slice);
            }
        }
    }
    fwrite(out, 1, p, fo);
    fclose(fo);
    free(out); free(pcm);
    return 0;
}
"""


def run_audit_suite_backend(target: str) -> dict[str, dict]:
    if target == "js":
        cmd = ["node", str(ROOT / "_build" / "js" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite.js")]
    elif target == "wasm-gc":
        cmd = ["moonrun", str(ROOT / "_build" / "wasm-gc" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite.wasm")]
    elif target == "native":
        exe = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite.exe"
        if not exe.exists():
            exe = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite"
        cmd = [str(exe)]
    else:
        raise ValueError(target)
    proc = subprocess.run(cmd, cwd=str(ROOT), check=True, capture_output=True, text=True, encoding="utf-8")
    records = {}
    for line in proc.stdout.splitlines():
        line = line.strip()
        if line.startswith("{"):
            rec = json.loads(line)
            records[rec["case_id"]] = rec
    assert len(records) == 20, f"Expected 20 audit_suite records on {target}, got {len(records)}"
    return records


def verify_license_and_notice() -> None:
    lic = ROOT / "LICENSE"
    assert lic.is_file(), "Missing root LICENSE"
    sha = hashlib.sha256(lic.read_bytes()).hexdigest()
    assert sha == OFFICIAL_APACHE_2_0_SHA256, f"LICENSE SHA-256 mismatch: {sha}"
    notice = (ROOT / "NOTICE").read_text(encoding="utf-8")
    assert "Dominic Szablewski" in notice and "MIT License" in notice and "phoboslab/qoa" in notice
    sources = (ROOT / "SOURCES.md").read_text(encoding="utf-8")
    assert "phoboslab/qoa" in sources and OFFICIAL_APACHE_2_0_SHA256 in sources
    print(f"PASS License & Attribution verified (OSI Apache-2.0 SHA-256 exact, 11358B, upstream MIT NOTICE present)")


def main() -> int:
    verify_license_and_notice()

    # 1. Run compiled release cmd/audit_suite across JS, Wasm-GC, and Native
    backends = {}
    for target in ("js", "wasm-gc", "native"):
        backends[target] = run_audit_suite_backend(target)

    # 2. Verify 0-byte bitstream parity and < 1e-12 float drift across all 3 backends (20 cases)
    js_rec = backends["js"]
    max_float_drift = 0.0
    for cid, base in js_rec.items():
        assert base["certified"] is True, f"{cid} not certified"
        assert base["stream_seek_exact"] is True, f"{cid} stream seek failed"
        assert base["wav_roundtrip_exact"] is True, f"{cid} wav roundtrip failed"
        for target in ("wasm-gc", "native"):
            cur = backends[target][cid]
            for k in (
                "channels",
                "samplerate",
                "samples_per_channel",
                "orig_pcm_sha256",
                "qoa_bytes",
                "qoa_sha256",
                "decoded_pcm_sha256",
                "stream_seek_exact",
                "wav_roundtrip_exact",
                "certified",
            ):
                assert cur[k] == base[k], (
                    f"3-backend mismatch on {cid}.{k}: js={base[k]} vs {target}={cur[k]}"
                )
            if base["suite"] == "signal":
                assert cur["overall_max_abs_error"] == base["overall_max_abs_error"]
                for fk in ("compression_ratio", "bitrate_bps", "overall_snr_db", "overall_psnr_db", "overall_rmse"):
                    drift = abs(cur[fk] - base[fk])
                    if drift > max_float_drift:
                        max_float_drift = drift
                    assert drift < 1e-12, f"Float drift {drift} on {cid}.{fk}"
    print(
        f"PASS 3-Backend Parity (js / wasm-gc / native): 20/20 cases 0-byte bitstream drift, "
        f"max float metric drift = {max_float_drift:.3e}"
    )

    # 3. Compile optional C99 reference harness if gcc is available
    gcc_path = shutil.which("gcc")
    c99_dir = None
    c99_exe = None
    if gcc_path:
        c99_dir = Path(tempfile.mkdtemp(prefix="qoa-c99-oracle-"))
        c_file = c99_dir / "qoa_ref.c"
        c99_exe = c99_dir / ("qoa_ref.exe" if os.name == "nt" else "qoa_ref")
        c_file.write_text(C99_HARNESS_SRC, encoding="utf-8")
        subprocess.run([gcc_path, "-O2", "-std=c99", str(c_file), "-o", str(c99_exe)], check=True)

    try:
        # 4. Verify all 12 boundary & multi-channel cases bit-for-bit against Python 3 (+ C99) oracle
        boundary_count = 0
        for cid, mbt in js_rec.items():
            if mbt["suite"] != "boundary":
                continue
            ch = mbt["channels"]
            sr = mbt["samplerate"]
            spc = mbt["samples_per_channel"]
            seed = mbt["seed"]
            pcm = deterministic_int_pcm_py(ch, spc, seed)
            assert pcm_sha256_py(pcm) == mbt["orig_pcm_sha256"], f"PCM gen mismatch on {cid}"

            py_qoa, py_err = qoa_encode_py(pcm, ch, sr)
            py_qoa_sha = hashlib.sha256(py_qoa).hexdigest()
            assert len(py_qoa) == mbt["qoa_bytes"], f"Size mismatch on {cid}"
            assert py_qoa_sha == mbt["qoa_sha256"], f"QOA SHA-256 mismatch on {cid}"
            assert str(py_err) == mbt["enc_total_sq_error"], f"Total sq error mismatch on {cid}"
            if mbt["qoa_hex"]:
                assert py_qoa.hex() == mbt["qoa_hex"], f"QOA hex mismatch on {cid}"

            dec_ch, dec_sr, dec_pcm = qoa_decode_py(py_qoa)
            assert dec_ch == ch and dec_sr == sr
            assert pcm_sha256_py(dec_pcm) == mbt["decoded_pcm_sha256"], f"Decoded PCM mismatch on {cid}"

            if c99_exe is not None and c99_dir is not None:
                in_raw = c99_dir / f"{cid}.pcm"
                out_qoa = c99_dir / f"{cid}.qoa"
                in_raw.write_bytes(struct.pack(f"<{len(pcm)}h", *pcm))
                subprocess.run([str(c99_exe), str(ch), str(sr), str(in_raw), str(out_qoa)], check=True)
                c_bytes = out_qoa.read_bytes()
                assert c_bytes == py_qoa, f"C99 vs Python/MoonBit byte mismatch on {cid}"

            boundary_count += 1

        c_note = " + C99 gcc" if c99_exe else ""
        print(
            f"PASS Boundary & Multi-Channel Oracle (Python 3{c_note} vs MoonBit 3 backends): "
            f"{boundary_count}/{boundary_count} cases 0-byte diff"
        )

        # 5. Verify binary WAV fixtures end-to-end via Node CLI vs Python 3 (+ C99) oracle
        cli = ROOT / "tools" / "qoa.cjs"
        with tempfile.TemporaryDirectory(prefix="qoa-wav-oracle-") as td:
            tdp = Path(td)
            for wav_name in ("sine_440.wav", "stereo_chord.wav"):
                wav_path = ROOT / "examples" / wav_name
                with wave.open(str(wav_path), "rb") as wf:
                    ch = wf.getnchannels()
                    sr = wf.getframerate()
                    sw = wf.getsampwidth()
                    nf = wf.getnframes()
                    assert sw == 2
                    raw_pcm = wf.readframes(nf)
                pcm = list(struct.unpack(f"<{nf * ch}h", raw_pcm))

                # Encode via MoonBit Node CLI
                cli_qoa = tdp / (wav_name + ".qoa")
                cli_wav = tdp / (wav_name + ".dec.wav")
                r_enc = subprocess.run(
                    ["node", str(cli), "encode", str(wav_path), str(cli_qoa)],
                    cwd=str(ROOT),
                    check=True,
                    capture_output=True,
                    text=True,
                )
                enc_meta = json.loads(r_enc.stdout)
                mbt_qoa_bytes = cli_qoa.read_bytes()

                # Encode via Python 3 oracle
                py_qoa, _ = qoa_encode_py(pcm, ch, sr)
                assert mbt_qoa_bytes == py_qoa, f"WAV fixture {wav_name}: MoonBit vs Python QOA bytes differ!"

                # Cross-check with C99 oracle if gcc available
                if c99_exe is not None and c99_dir is not None:
                    in_raw = c99_dir / f"{wav_name}.pcm"
                    out_qoa = c99_dir / f"{wav_name}.qoa"
                    in_raw.write_bytes(raw_pcm)
                    subprocess.run([str(c99_exe), str(ch), str(sr), str(in_raw), str(out_qoa)], check=True)
                    assert out_qoa.read_bytes() == mbt_qoa_bytes, f"WAV fixture {wav_name}: C99 mismatch!"

                # Decode via MoonBit Node CLI and compare decoded WAV PCM against Python decoder
                subprocess.run(
                    ["node", str(cli), "decode", str(cli_qoa), str(cli_wav)],
                    cwd=str(ROOT),
                    check=True,
                    capture_output=True,
                    text=True,
                )
                with wave.open(str(cli_wav), "rb") as wf:
                    dec_raw = wf.readframes(wf.getnframes())
                mbt_dec_pcm = list(struct.unpack(f"<{len(dec_raw) // 2}h", dec_raw))
                _, _, py_dec_pcm = qoa_decode_py(py_qoa)
                assert mbt_dec_pcm == py_dec_pcm, f"WAV fixture {wav_name}: decoded PCM differs!"
                print(
                    f"  PASS WAV fixture {wav_name:16s} | qoa={len(mbt_qoa_bytes):5d}B | "
                    f"SNR={enc_meta['audit']['overall_snr_db']:5.2f} dB | "
                    f"sha256={enc_meta['audit']['qoa_sha256_hex'][:16]} | 0-byte diff (MoonBit == Python{c_note})"
                )

            # 6. Verify 6-channel (5.1) & 8-channel (7.1) WAVE_FORMAT_EXTENSIBLE (0xFFFE) WAVs vs Python + C99
            pcm_guid = bytes([1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113])
            for label, ch, sr, spc, mask, seed in (
                ("surround_51_ext.wav", 6, 48000, 520, 0x3F, 0x51515151),
                ("surround_71_ext.wav", 8, 96000, 317, 0x63F, 0x71717171),
            ):
                pcm = deterministic_int_pcm_py(ch, spc, seed)
                raw_pcm = struct.pack(f"<{len(pcm)}h", *pcm)
                fmt_ext = struct.pack(
                    "<4sIHHIIHHHHI",
                    b"fmt ", 40, 0xFFFE, ch, sr, sr * ch * 2, ch * 2, 16, 22, 16, mask,
                ) + pcm_guid
                data_ext = struct.pack("<4sI", b"data", len(raw_pcm)) + raw_pcm
                wav_bytes = struct.pack("<4sI4s", b"RIFF", 4 + len(fmt_ext) + len(data_ext), b"WAVE") + fmt_ext + data_ext
                wav_p = tdp / label
                qoa_p = tdp / (label + ".qoa")
                wav_p.write_bytes(wav_bytes)
                subprocess.run(
                    ["node", str(cli), "encode", str(wav_p), str(qoa_p)],
                    cwd=str(ROOT),
                    check=True,
                    capture_output=True,
                    text=True,
                )
                mbt_qoa = qoa_p.read_bytes()
                py_qoa, _ = qoa_encode_py(pcm, ch, sr)
                assert mbt_qoa == py_qoa, f"WAVE_FORMAT_EXTENSIBLE {label}: MoonBit vs Python mismatch!"
                if c99_exe is not None and c99_dir is not None:
                    in_raw = c99_dir / f"{label}.pcm"
                    out_qoa = c99_dir / f"{label}.qoa"
                    in_raw.write_bytes(raw_pcm)
                    subprocess.run([str(c99_exe), str(ch), str(sr), str(in_raw), str(out_qoa)], check=True)
                    assert out_qoa.read_bytes() == mbt_qoa, f"WAVE_FORMAT_EXTENSIBLE {label}: C99 mismatch!"
                print(
                    f"  PASS Extensible WAV {label:20s} | {ch}ch | qoa={len(mbt_qoa):5d}B | "
                    f"0-byte diff (MoonBit == Python{c_note})"
                )

            # 7. Verify multi-frame CLI --streaming encode & cross-frame 'seek' vs Python 3 oracle
            mf_pcm = deterministic_int_pcm_py(2, 6000, 0x2468ACE1)
            mf_wav = tdp / "mf_stereo.wav"
            with wave.open(str(mf_wav), "wb") as wf:
                wf.setnchannels(2)
                wf.setsampwidth(2)
                wf.setframerate(44100)
                wf.writeframes(struct.pack(f"<{len(mf_pcm)}h", *mf_pcm))
            mf_qoa_stream = tdp / "mf_stereo_stream.qoa"
            subprocess.run(
                ["node", str(cli), "encode", "--streaming", str(mf_wav), str(mf_qoa_stream)],
                cwd=str(ROOT),
                check=True,
                capture_output=True,
                text=True,
            )
            mf_seek_wav = tdp / "mf_seek_5100_64.wav"
            subprocess.run(
                ["node", str(cli), "seek", "--start", "5100", "--count", "64", str(mf_qoa_stream), str(mf_seek_wav)],
                cwd=str(ROOT),
                check=True,
                capture_output=True,
                text=True,
            )
            py_mf_qoa, _ = qoa_encode_py(mf_pcm, 2, 44100)
            # Streaming QOA differs from static QOA ONLY in bytes 4..8 (samples == 0 vs 6000)
            stream_bytes = mf_qoa_stream.read_bytes()
            assert stream_bytes[:4] == b"qoaf" and stream_bytes[4:8] == b"\x00\x00\x00\x00"
            assert stream_bytes[8:] == py_mf_qoa[8:], "Streaming QOA frame payload differed from Python oracle!"
            _, _, py_mf_dec = qoa_decode_py(py_mf_qoa)
            with wave.open(str(mf_seek_wav), "rb") as wf:
                seek_raw = wf.readframes(wf.getnframes())
            seek_pcm = list(struct.unpack(f"<{len(seek_raw) // 2}h", seek_raw))
            expected_slice = py_mf_dec[5100 * 2 : (5100 + 64) * 2]
            assert seek_pcm == expected_slice, "Cross-frame CLI seek PCM differed from Python oracle slice!"
            print(
                "  PASS Streaming & Cross-Frame Seek Oracle (6000 stereo samples, seek 5100+64): "
                "0-byte payload diff & 0-sample seek diff"
            )
    finally:
        if c99_dir is not None and c99_dir.exists():
            shutil.rmtree(c99_dir, ignore_errors=True)

    print("PASS All independent oracle, C99/Python bit-exactness, 3-backend parity, and LICENSE checks passed!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
