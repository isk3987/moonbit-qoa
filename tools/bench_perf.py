#!/usr/bin/env python3
"""Measure median end-to-end Release execution times of cmd/audit_suite across JS, Wasm-GC, and Native."""

from __future__ import annotations

import os
import statistics
import subprocess
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def artifact_cmd(target: str) -> list[str]:
    if target == "js":
        return ["node", str(ROOT / "_build" / "js" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite.js")]
    if target == "wasm-gc":
        return ["moonrun", str(ROOT / "_build" / "wasm-gc" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite.wasm")]
    if target == "native":
        exe = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "audit_suite" / (
            "audit_suite.exe" if os.name == "nt" else "audit_suite.exe"
        )
        if not exe.exists():
            exe = ROOT / "_build" / "native" / "release" / "build" / "cmd" / "audit_suite" / "audit_suite"
        return [str(exe)]
    raise ValueError(target)


def main() -> int:
    print("Release end-to-end benchmark: cmd/audit_suite (20 full encode+decode+seek+WAV+SHA-256 workloads, median of 5 runs)")
    for target in ("js", "wasm-gc", "native"):
        cmd = artifact_cmd(target)
        # Warmup
        subprocess.run(cmd, cwd=str(ROOT), check=True, capture_output=True)
        times_ms = []
        for _ in range(5):
            t0 = time.perf_counter()
            subprocess.run(cmd, cwd=str(ROOT), check=True, capture_output=True)
            times_ms.append((time.perf_counter() - t0) * 1000.0)
        med = statistics.median(times_ms)
        mn = min(times_ms)
        print(f"  {target:7s}: median = {med:7.2f} ms (min = {mn:7.2f} ms)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
