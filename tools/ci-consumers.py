#!/usr/bin/env python3
"""Production CLI contract & boundary test suite for tools/qoa.cjs (24+ real process checks)."""

from __future__ import annotations

import json
import struct
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CLI = ROOT / "tools" / "qoa.cjs"
EX = ROOT / "examples"


def run_cli(args, cwd: Path = ROOT, stdin_bytes: bytes | None = None):
    proc = subprocess.run(
        ["node", str(CLI), *args],
        cwd=str(cwd),
        input=stdin_bytes,
        capture_output=True,
    )
    return (
        proc.returncode,
        proc.stdout.decode("utf-8", errors="replace"),
        proc.stderr.decode("utf-8", errors="replace"),
    )


def main() -> int:
    checks = 0

    # 1. --help exits 0 with schema and key flags documented
    rc, out, _ = run_cli(["--help"])
    assert rc == 0 and "moonbit.qoa.v1" in out and "--exclusive" in out and "--min-snr" in out
    checks += 1

    with tempfile.TemporaryDirectory(prefix="qoa-cli-") as td:
        tdp = Path(td)

        # 2. encode WAV -> QOA with --exclusive atomic publish
        qoa_sine = tdp / "sine_440.qoa"
        rc, out, _ = run_cli(["encode", "--exclusive", str(EX / "sine_440.wav"), str(qoa_sine)])
        assert rc == 0 and qoa_sine.is_file()
        enc = json.loads(out)
        assert enc["ok"] is True and enc["schema"] == "moonbit.qoa.v1"
        assert enc["audit"]["certified"] is True and enc["qoa_bytes"] == qoa_sine.stat().st_size
        checks += 1

        # 3. --exclusive refuses overwrite on second run (exit 2)
        rc2, _, err2 = run_cli(["encode", "--exclusive", str(EX / "sine_440.wav"), str(qoa_sine)])
        assert rc2 == 2 and "exclusive publish" in err2
        checks += 1

        # 4. inspect QOA file returns exact header, frame table, and SHA-256
        rc, out, _ = run_cli(["inspect", str(qoa_sine)])
        assert rc == 0
        insp = json.loads(out)
        assert insp["ok"] is True and insp["schema"] == "moonbit.qoa.v1"
        assert insp["info"]["desc"]["channels"] == 1
        assert insp["info"]["desc"]["samplerate"] == 44100
        assert insp["info"]["desc"]["samples"] == 2000
        assert insp["qoa_sha256_hex"] == enc["audit"]["qoa_sha256_hex"]
        checks += 1

        # 5. inspect with --out + --exclusive writes exact JSON file
        insp_json = tdp / "inspect.json"
        rc, out, _ = run_cli(["inspect", "--out", str(insp_json), "--exclusive", str(qoa_sine)])
        assert rc == 0 and json.loads(insp_json.read_text(encoding="utf-8")) == json.loads(out)
        checks += 1

        # 6. decode QOA -> WAV with --exclusive
        wav_dec = tdp / "sine_decoded.wav"
        rc, out, _ = run_cli(["decode", "--exclusive", str(qoa_sine), str(wav_dec)])
        assert rc == 0 and wav_dec.is_file()
        dec = json.loads(out)
        assert dec["ok"] is True and dec["schema"] == "moonbit.qoa.v1"
        assert dec["decoded_pcm_sha256_hex"] == enc["audit"]["decoded_pcm_sha256_hex"]
        assert wav_dec.read_bytes()[:4] == b"RIFF"
        checks += 1

        # 7. audit WAV vs candidate QOA -> exit 0 + certified
        rc, out, _ = run_cli(["audit", "--min-snr", "50", str(EX / "sine_440.wav"), str(qoa_sine)])
        assert rc == 0
        aud = json.loads(out)
        assert aud["ok"] is True and aud["schema"] == "moonbit.qoa.v1"
        assert aud["audit"]["certified"] is True and aud["audit"]["overall_snr_db"] > 60.0
        checks += 1

        # 8. audit with impossible --min-snr -> exit 3 + certified=False
        rc, out, _ = run_cli(["audit", "--min-snr", "95", str(EX / "sine_440.wav")])
        assert rc == 3
        aud_fail = json.loads(out)
        assert aud_fail["ok"] is True and aud_fail["audit"]["certified"] is False
        checks += 1

        # 9. encode --signal stereo_chord to QOA
        qoa_st = tdp / "stereo.qoa"
        rc, out, _ = run_cli(
            ["encode", "--signal", "stereo_chord", "--samplerate", "48000", "--samples", "3000", str(qoa_st)]
        )
        assert rc == 0 and qoa_st.is_file()
        st = json.loads(out)
        assert st["audit"]["channels"] == 2 and st["audit"]["samplerate"] == 48000
        checks += 1

        # 10. audit --signal white_noise pass (0 dB) and fail (40 dB -> exit 3)
        rc, out, _ = run_cli(["audit", "--signal", "white_noise", "--samples", "1000"])
        assert rc == 0 and json.loads(out)["audit"]["certified"] is True
        checks += 1
        rc, out, _ = run_cli(["audit", "--signal", "white_noise", "--samples", "1000", "--min-snr", "40"])
        assert rc == 3 and json.loads(out)["audit"]["certified"] is False
        checks += 1

        # 11. bench all 8 built-in signals
        rc, out, _ = run_cli(["bench", "all", "--samples", "1000"])
        assert rc == 0
        b = json.loads(out)
        assert b["ok"] is True and b["schema"] == "moonbit.qoa.v1" and b["count"] == 8
        assert isinstance(b["elapsed_ms"], (int, float))
        checks += 1

        # 12. bench single signal with --out
        bench_out = tdp / "bench_6ch.json"
        rc, out, _ = run_cli(["bench", "surround_6ch", "--samples", "1200", "--out", str(bench_out), "--exclusive"])
        assert rc == 0 and json.loads(bench_out.read_text(encoding="utf-8"))["results"][0]["signal"] == "surround_6ch"
        checks += 1

        # 13. svg from WAV with --exclusive
        svg_wav = tdp / "stereo_wav.svg"
        rc, _, _ = run_cli(["svg", "--channel", "1", "--exclusive", str(EX / "stereo_chord.wav"), str(svg_wav)])
        assert rc == 0
        svg_text = svg_wav.read_text(encoding="utf-8")
        assert svg_text.startswith("<svg ") and "CERTIFIED" in svg_text and "</svg>" in svg_text
        checks += 1

        # 14. svg from --signal to stdout
        rc, out, _ = run_cli(["svg", "--signal", "sine_sweep", "--samples", "1024"])
        assert rc == 0 and out.startswith("<svg ") and "sine_sweep" in out
        checks += 1

        # 15. binary stdin '-' for encode, inspect, decode, audit
        wav_bytes = (EX / "stereo_chord.wav").read_bytes()
        rc, out, _ = run_cli(["encode", "-"], stdin_bytes=wav_bytes)
        assert rc == 0 and json.loads(out)["audit"]["channels"] == 2
        checks += 1

        qoa_bytes = qoa_sine.read_bytes()
        rc, out, _ = run_cli(["inspect", "-"], stdin_bytes=qoa_bytes)
        assert rc == 0 and json.loads(out)["qoa_sha256_hex"] == enc["audit"]["qoa_sha256_hex"]
        checks += 1

        rc, out, _ = run_cli(["decode", "-"], stdin_bytes=qoa_bytes)
        assert rc == 0 and json.loads(out)["wav_bytes"] == 4044
        checks += 1

        # 16. empty stdin rejected with exit 2
        rc, _, err = run_cli(["inspect", "-"], stdin_bytes=b"")
        assert rc == 2 and "Empty stdin" in err
        checks += 1

        # 17. Unicode / Chinese + space directory path and cross-CWD invocation
        uni_dir = tdp / "音频 测试"
        uni_dir.mkdir()
        uni_wav = uni_dir / "立体声 和弦.wav"
        uni_wav.write_bytes(wav_bytes)
        uni_qoa = uni_dir / "输出 编码.qoa"
        rc, out, _ = run_cli(["encode", "立体声 和弦.wav", "输出 编码.qoa"], cwd=uni_dir)
        assert rc == 0 and uni_qoa.is_file() and json.loads(out)["audit"]["certified"] is True
        checks += 1

        # 18. Corrupted QOA magic rejected with exit 2 + ok:false + schema
        bad_qoa = tdp / "bad.qoa"
        bad_qoa.write_bytes(b"XXXX0000000000000000")
        rc, out, _ = run_cli(["inspect", str(bad_qoa)])
        assert rc == 2
        jbad = json.loads(out)
        assert jbad["ok"] is False and jbad["schema"] == "moonbit.qoa.v1"
        checks += 1

        # 19. Corrupted WAV rejected with exit 2 + ok:false + schema
        bad_wav = tdp / "bad.wav"
        bad_wav.write_bytes(b"NOT_A_WAV_FILE_DATA")
        rc, out, _ = run_cli(["encode", str(bad_wav)])
        assert rc == 2 and json.loads(out)["ok"] is False
        checks += 1

        # 20. Unknown signal name rejected with exit 2
        rc, out, _ = run_cli(["audit", "--signal", "no_such_signal"])
        assert rc == 2 and json.loads(out)["ok"] is False
        checks += 1

        # 21. Invalid SVG channel index rejected with exit 2
        rc, _, err = run_cli(["svg", "--channel", "7", str(EX / "sine_440.wav")])
        assert rc == 2 and json.loads(err)["ok"] is False
        checks += 1

        # 22. Unknown command, unknown flag, and missing file exit 2
        rc, _, _ = run_cli(["bogus_cmd"])
        assert rc == 2
        checks += 1
        rc, _, _ = run_cli(["inspect", "--bogus-flag", str(qoa_sine)])
        assert rc == 2
        checks += 1
        rc, _, _ = run_cli(["inspect", str(tdp / "missing.qoa")])
        assert rc == 2
        checks += 1

        # 23. encode --streaming -> inspect is_streaming:true -> decode matches static PCM bit-for-bit
        qoa_stream = tdp / "sine_stream.qoa"
        rc, out, _ = run_cli(
            ["encode", "--streaming", "--exclusive", str(EX / "sine_440.wav"), str(qoa_stream)]
        )
        assert rc == 0 and qoa_stream.is_file()
        s_enc = json.loads(out)
        assert s_enc["ok"] is True and s_enc["is_streaming"] is True and s_enc["audit"]["certified"] is True
        checks += 1

        rc, out, _ = run_cli(["inspect", str(qoa_stream)])
        assert rc == 0
        s_insp = json.loads(out)
        assert s_insp["info"]["is_streaming"] is True and s_insp["info"]["desc"]["samples"] == 2000
        checks += 1

        rc, out, _ = run_cli(["decode", str(qoa_stream)])
        assert rc == 0 and json.loads(out)["decoded_pcm_sha256_hex"] == dec["decoded_pcm_sha256_hex"]
        checks += 1

        # 24. Random-access 'seek' on multi-frame stereo QOA across frame boundary (5120)
        qoa_mf = tdp / "stereo_2frame.qoa"
        rc, _, _ = run_cli(
            ["encode", "--signal", "stereo_chord", "--samplerate", "44100", "--samples", "6000", str(qoa_mf)]
        )
        assert rc == 0
        seek_wav = tdp / "seek_cross.wav"
        rc, out, _ = run_cli(
            ["seek", "--start", "5100", "--count", "64", "--exclusive", str(qoa_mf), str(seek_wav)]
        )
        assert rc == 0 and seek_wav.is_file()
        sk = json.loads(out)
        assert sk["ok"] is True and sk["schema"] == "moonbit.qoa.v1"
        assert sk["start_sample"] == 5100 and sk["sample_count"] == 64 and sk["channels"] == 2
        assert sk["wav_bytes"] == 44 + 64 * 2 * 2
        checks += 1

        # 25. 'seek' via binary stdin '-' on streaming QOA file
        rc, out, _ = run_cli(["seek", "--start", "500", "--count", "120", "-"], stdin_bytes=qoa_stream.read_bytes())
        assert rc == 0
        sk_st = json.loads(out)
        assert sk_st["ok"] is True and sk_st["is_streaming"] is True and sk_st["sample_count"] == 120
        checks += 1

        # 26. 'seek' missing args and out-of-range rejected with exit 2
        rc, _, _ = run_cli(["seek", "--start", "0", str(qoa_sine)])
        assert rc == 2
        checks += 1
        rc, out, _ = run_cli(["seek", "--start", "99999", "--count", "10", str(qoa_sine)])
        assert rc == 2 and json.loads(out)["ok"] is False
        checks += 1

        # 27. Real 6-channel (5.1) WAVE_FORMAT_EXTENSIBLE (0xFFFE) WAV accepted end-to-end by CLI encode
        ch6 = 6
        sr6 = 48000
        spc6 = 256
        pcm6_bytes = struct.pack(
            f"<{spc6 * ch6}h",
            *[((i * 173) % 24000) - 12000 for i in range(spc6 * ch6)],
        )
        pcm_guid = bytes([1, 0, 0, 0, 0, 0, 16, 0, 128, 0, 0, 170, 0, 56, 155, 113])
        fmt_ext = struct.pack(
            "<4sIHHIIHHHHI",
            b"fmt ", 40, 0xFFFE, ch6, sr6, sr6 * ch6 * 2, ch6 * 2, 16, 22, 16, 0x3F,
        ) + pcm_guid
        data_ext = struct.pack("<4sI", b"data", len(pcm6_bytes)) + pcm6_bytes
        riff_ext = struct.pack("<4sI4s", b"RIFF", 4 + len(fmt_ext) + len(data_ext), b"WAVE") + fmt_ext + data_ext
        ext_wav = tdp / "surround_51_ext.wav"
        ext_wav.write_bytes(riff_ext)
        rc, out, _ = run_cli(["encode", str(ext_wav)])
        assert rc == 0
        ext_res = json.loads(out)
        assert ext_res["ok"] is True and ext_res["audit"]["channels"] == 6 and ext_res["audit"]["certified"] is True
        checks += 1

    print(f"PASS All {checks} CLI consumer contract & boundary checks passed!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
