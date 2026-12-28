#!/usr/bin/env node
"use strict";

const crypto = require("node:crypto");
const fs = require("node:fs");
const path = require("node:path");

const HELP_TEXT = `moonbit-qoa CLI (Bit-Exact Pure MoonBit QOA Audio Codec & Audit Suite)

Usage:
  node tools/qoa.cjs --help
  node tools/qoa.cjs encode [--streaming] [--out <file> [--exclusive]] <input.wav | -> [output.qoa]
  node tools/qoa.cjs encode --signal <name> [--samplerate <hz>] [--samples <n>] [--out <file> [--exclusive]] [output.qoa]
  node tools/qoa.cjs decode [--out <file> [--exclusive]] <input.qoa | -> [output.wav]
  node tools/qoa.cjs seek --start <sample> --count <n> [--out <file> [--exclusive]] <input.qoa | -> [output.wav]
  node tools/qoa.cjs inspect [--out <file> [--exclusive]] <input.qoa | ->
  node tools/qoa.cjs audit [--min-snr <dB>] [--out <file> [--exclusive]] <input.wav | -> [candidate.qoa]
  node tools/qoa.cjs audit --signal <name> [--min-snr <dB>] [--samplerate <hz>] [--samples <n>] [--out <file> [--exclusive]]
  node tools/qoa.cjs bench [--samplerate <hz>] [--samples <n>] [--out <file> [--exclusive]] [signal | all]
  node tools/qoa.cjs svg [--channel <ch>] [--max-samples <n>] [--exclusive] <input.wav | -> [output.svg]
  node tools/qoa.cjs svg --signal <name> [--channel <ch>] [--max-samples <n>] [--samplerate <hz>] [--samples <n>] [--exclusive] [output.svg]

Options:
  --signal <name>      Use built-in synthetic signal (sine_440, sine_sweep, stereo_chord,
                       impulse_step, white_noise, silence_clipping, surround_6ch, octa_8ch)
  --streaming          Emit QOA streaming file header (samples = 0) when encoding WAV input
  --start <sample>     Zero-based start sample per channel for random-access 'seek'
  --count <n>          Number of samples per channel to extract in 'seek'
  --samplerate <hz>    Sample rate for --signal / bench (default: 44100)
  --samples <n>        Samples per channel for --signal / bench (default: 8000)
  --min-snr <dB>       Minimum required SNR (dB) for audit certification gate (default: 0)
  --channel <ch>       Channel index for SVG waveform plot (default: 0)
  --max-samples <n>    Maximum plotted points in SVG waveform (default: 600)
  --out <file>         Save JSON summary output to <file> (or primary output for encode/decode/seek/svg)
  --exclusive          Publish output file atomically via temp file + hard link; fail if target exists

JSON Schema:
  All JSON responses include "schema": "moonbit.qoa.v1".

Exit codes:
  0  Success / valid / audit certified
  2  Usage, file I/O, exclusive output collision, or QOA/WAV format/validation error
  3  Audit certification failed (e.g. SNR below --min-snr threshold)
`;

function loadCore() {
  const root = path.resolve(__dirname, "..");
  const candidates = [
    path.join(root, "_build", "js", "release", "build", "js", "js.js"),
    path.join(root, "_build", "js", "debug", "build", "js", "js.js"),
  ];
  for (const p of candidates) {
    if (fs.existsSync(p)) {
      return require(p);
    }
  }
  console.error(
    "Compiled MoonBit JS bundle not found. Run: moon build --target js --release"
  );
  process.exit(2);
}

function readBinaryInput(argPath) {
  let raw;
  if (argPath === "-") {
    try {
      raw = fs.readFileSync(0);
    } catch (err) {
      console.error(`Failed to read stdin: ${err.message}`);
      process.exit(2);
    }
    if (raw.length === 0) {
      console.error("Empty stdin binary input");
      process.exit(2);
    }
  } else {
    try {
      raw = fs.readFileSync(argPath);
    } catch (err) {
      console.error(`Failed to read file '${argPath}': ${err.message}`);
      process.exit(2);
    }
  }
  return new Uint8Array(raw.buffer, raw.byteOffset, raw.byteLength);
}

function writeFileOutput(destPath, content, exclusive) {
  const resolved = path.resolve(destPath);
  const parent = path.dirname(resolved);
  const buf = Buffer.isBuffer(content) ? content : Buffer.from(content, "utf8");
  if (!exclusive) {
    try {
      fs.writeFileSync(resolved, buf);
      return;
    } catch (err) {
      console.error(`Failed to write '${destPath}': ${err.message}`);
      process.exit(2);
    }
  }
  // Exclusive atomic publish: write sibling temp file, fsync, close, hard-link, unlink temp
  const tmpName = `.qoa-tmp-${process.pid}-${crypto.randomBytes(6).toString("hex")}`;
  const tmpPath = path.join(parent, tmpName);
  let fd = null;
  let linked = false;
  try {
    fd = fs.openSync(tmpPath, "wx", 0o644);
    fs.writeFileSync(fd, buf);
    fs.fsyncSync(fd);
    fs.closeSync(fd);
    fd = null;
    fs.linkSync(tmpPath, resolved);
    linked = true;
  } catch (err) {
    if (fd !== null) {
      try {
        fs.closeSync(fd);
      } catch (_) {}
    }
    try {
      if (fs.existsSync(tmpPath)) {
        fs.unlinkSync(tmpPath);
      }
    } catch (_) {}
    console.error(`Failed exclusive publish to '${destPath}': ${err.message}`);
    process.exit(2);
  }
  try {
    fs.unlinkSync(tmpPath);
  } catch (err) {
    console.error(
      `Published '${destPath}' but failed cleaning temp '${tmpPath}': ${err.message}`
    );
    process.exit(2);
  }
  if (!linked) {
    process.exit(2);
  }
}

function writeStdoutAndExit(text, exitCode) {
  process.stdout.on("error", (err) => {
    console.error(`stdout: ${err.message}`);
    process.exit(2);
  });
  process.stdout.write(text, () => {
    process.exit(exitCode);
  });
}

function parseIntOpt(name, raw) {
  if (!/^-?\d+$/.test(raw)) {
    console.error(`${name} must be an integer, got '${raw}'`);
    process.exit(2);
  }
  const n = Number(raw);
  if (!Number.isSafeInteger(n)) {
    console.error(`${name} out of integer range: '${raw}'`);
    process.exit(2);
  }
  return n;
}

function parseFloatOpt(name, raw) {
  const n = Number(raw);
  if (!Number.isFinite(n)) {
    console.error(`${name} must be a finite number, got '${raw}'`);
    process.exit(2);
  }
  return n;
}

function parseFlags(args) {
  let exclusive = false;
  let streaming = false;
  let outPath = null;
  let signalName = null;
  let startSample = null;
  let sampleCount = null;
  let samplerate = 44100;
  let samples = 8000;
  let minSnr = 0.0;
  let channel = 0;
  let maxSamples = 600;
  const positional = [];

  for (let i = 0; i < args.length; i++) {
    const tok = args[i];
    if (tok === "--exclusive") {
      exclusive = true;
    } else if (tok === "--streaming") {
      streaming = true;
    } else if (tok === "--start") {
      if (i + 1 >= args.length) {
        console.error("--start requires an integer sample index");
        process.exit(2);
      }
      startSample = parseIntOpt("--start", args[++i]);
    } else if (tok === "--count") {
      if (i + 1 >= args.length) {
        console.error("--count requires an integer sample count");
        process.exit(2);
      }
      sampleCount = parseIntOpt("--count", args[++i]);
    } else if (tok === "--out") {
      if (i + 1 >= args.length) {
        console.error("--out requires a destination path");
        process.exit(2);
      }
      outPath = args[++i];
    } else if (tok === "--signal") {
      if (i + 1 >= args.length) {
        console.error("--signal requires a signal name");
        process.exit(2);
      }
      signalName = args[++i];
    } else if (tok === "--samplerate") {
      if (i + 1 >= args.length) {
        console.error("--samplerate requires an integer Hz value");
        process.exit(2);
      }
      samplerate = parseIntOpt("--samplerate", args[++i]);
    } else if (tok === "--samples") {
      if (i + 1 >= args.length) {
        console.error("--samples requires an integer sample count");
        process.exit(2);
      }
      samples = parseIntOpt("--samples", args[++i]);
    } else if (tok === "--min-snr") {
      if (i + 1 >= args.length) {
        console.error("--min-snr requires a numeric dB threshold");
        process.exit(2);
      }
      minSnr = parseFloatOpt("--min-snr", args[++i]);
    } else if (tok === "--channel") {
      if (i + 1 >= args.length) {
        console.error("--channel requires an integer channel index");
        process.exit(2);
      }
      channel = parseIntOpt("--channel", args[++i]);
    } else if (tok === "--max-samples") {
      if (i + 1 >= args.length) {
        console.error("--max-samples requires an integer sample limit");
        process.exit(2);
      }
      maxSamples = parseIntOpt("--max-samples", args[++i]);
    } else if (tok.startsWith("--")) {
      console.error(`Unknown option '${tok}'. Use --help.`);
      process.exit(2);
    } else {
      positional.push(tok);
    }
  }
  return {
    exclusive,
    streaming,
    outPath,
    signalName,
    startSample,
    sampleCount,
    samplerate,
    samples,
    minSnr,
    channel,
    maxSamples,
    positional,
  };
}

function main() {
  const argv = process.argv.slice(2);
  if (
    argv.length === 0 ||
    (argv.length === 1 && (argv[0] === "--help" || argv[0] === "-h"))
  ) {
    writeStdoutAndExit(HELP_TEXT, 0);
    return;
  }

  const cmd = argv[0];
  const opts = parseFlags(argv.slice(1));
  const core = loadCore();

  if (cmd === "encode") {
    let resStr;
    let binDest = null;
    if (opts.signalName !== null) {
      resStr = core.encode_signal_json(
        opts.signalName,
        opts.samplerate,
        opts.samples
      );
      binDest = opts.outPath || (opts.positional.length >= 1 ? opts.positional[0] : null);
    } else {
      if (opts.positional.length < 1) {
        console.error("Usage: encode <input.wav | -> [output.qoa]");
        process.exit(2);
      }
      const wavBytes = readBinaryInput(opts.positional[0]);
      resStr = opts.streaming
        ? core.encode_wav_streaming_json(wavBytes)
        : core.encode_wav_json(wavBytes);
      binDest = opts.outPath || (opts.positional.length >= 2 ? opts.positional[1] : null);
    }
    const parsed = JSON.parse(resStr);
    if (!parsed.ok) {
      writeStdoutAndExit(resStr + "\n", 2);
      return;
    }
    const qoaBuf = Buffer.from(parsed.qoa_base64, "base64");
    if (binDest) {
      writeFileOutput(binDest, qoaBuf, opts.exclusive);
    }
    const summary = {
      ok: true,
      schema: parsed.schema,
      is_streaming: Boolean(parsed.is_streaming),
      output_path: binDest,
      qoa_bytes: qoaBuf.length,
      audit: parsed.audit,
    };
    writeStdoutAndExit(JSON.stringify(summary) + "\n", 0);
  } else if (cmd === "seek") {
    if (
      opts.positional.length < 1 ||
      opts.startSample === null ||
      opts.sampleCount === null
    ) {
      console.error(
        "Usage: seek --start <sample> --count <n> [--out <file> [--exclusive]] <input.qoa | -> [output.wav]"
      );
      process.exit(2);
    }
    const qoaBytes = readBinaryInput(opts.positional[0]);
    const resStr = core.seek_qoa_range_json(
      qoaBytes,
      opts.startSample,
      opts.sampleCount
    );
    const parsed = JSON.parse(resStr);
    if (!parsed.ok) {
      writeStdoutAndExit(resStr + "\n", 2);
      return;
    }
    const wavBuf = Buffer.from(parsed.wav_base64, "base64");
    const binDest =
      opts.outPath || (opts.positional.length >= 2 ? opts.positional[1] : null);
    if (binDest) {
      writeFileOutput(binDest, wavBuf, opts.exclusive);
    }
    const summary = {
      ok: true,
      schema: parsed.schema,
      output_path: binDest,
      start_sample: parsed.start_sample,
      sample_count: parsed.sample_count,
      channels: parsed.channels,
      samplerate: parsed.samplerate,
      total_samples: parsed.total_samples,
      is_streaming: parsed.is_streaming,
      wav_bytes: wavBuf.length,
      qoa_sha256_hex: parsed.qoa_sha256_hex,
      window_pcm_sha256_hex: parsed.window_pcm_sha256_hex,
    };
    writeStdoutAndExit(JSON.stringify(summary) + "\n", 0);
  } else if (cmd === "decode") {
    if (opts.positional.length < 1) {
      console.error("Usage: decode <input.qoa | -> [output.wav]");
      process.exit(2);
    }
    const qoaBytes = readBinaryInput(opts.positional[0]);
    const resStr = core.decode_qoa_to_wav_json(qoaBytes);
    const parsed = JSON.parse(resStr);
    if (!parsed.ok) {
      writeStdoutAndExit(resStr + "\n", 2);
      return;
    }
    const wavBuf = Buffer.from(parsed.wav_base64, "base64");
    const binDest =
      opts.outPath || (opts.positional.length >= 2 ? opts.positional[1] : null);
    if (binDest) {
      writeFileOutput(binDest, wavBuf, opts.exclusive);
    }
    const summary = {
      ok: true,
      schema: parsed.schema,
      output_path: binDest,
      wav_bytes: wavBuf.length,
      qoa_sha256_hex: parsed.qoa_sha256_hex,
      decoded_pcm_sha256_hex: parsed.decoded_pcm_sha256_hex,
      info: parsed.info,
    };
    writeStdoutAndExit(JSON.stringify(summary) + "\n", 0);
  } else if (cmd === "inspect") {
    if (opts.positional.length < 1) {
      console.error("Usage: inspect <input.qoa | ->");
      process.exit(2);
    }
    const qoaBytes = readBinaryInput(opts.positional[0]);
    const resStr = core.inspect_qoa_json(qoaBytes);
    const parsed = JSON.parse(resStr);
    const code = parsed.ok ? 0 : 2;
    if (opts.outPath && parsed.ok) {
      writeFileOutput(opts.outPath, resStr + "\n", opts.exclusive);
    }
    writeStdoutAndExit(resStr + "\n", code);
  } else if (cmd === "audit") {
    let resStr;
    if (opts.signalName !== null) {
      resStr = core.audit_signal_json(
        opts.signalName,
        opts.samplerate,
        opts.samples,
        opts.minSnr
      );
    } else {
      if (opts.positional.length < 1) {
        console.error("Usage: audit [--min-snr <dB>] <input.wav | -> [candidate.qoa]");
        process.exit(2);
      }
      const wavBytes = readBinaryInput(opts.positional[0]);
      if (opts.positional.length >= 2) {
        const qoaBytes = readBinaryInput(opts.positional[1]);
        resStr = core.audit_wav_vs_qoa_json(wavBytes, qoaBytes, opts.minSnr);
      } else {
        resStr = core.audit_wav_json(wavBytes, opts.minSnr);
      }
    }
    const parsed = JSON.parse(resStr);
    const code = !parsed.ok ? 2 : parsed.audit.certified ? 0 : 3;
    if (opts.outPath && parsed.ok) {
      writeFileOutput(opts.outPath, resStr + "\n", opts.exclusive);
    }
    writeStdoutAndExit(resStr + "\n", code);
  } else if (cmd === "bench") {
    const target = opts.positional.length >= 1 ? opts.positional[0] : "all";
    const t0 = process.hrtime.bigint();
    const resStr = core.bench_signals_json(target, opts.samplerate, opts.samples);
    const elapsedMs = Number(process.hrtime.bigint() - t0) / 1e6;
    const parsed = JSON.parse(resStr);
    if (!parsed.ok) {
      writeStdoutAndExit(resStr + "\n", 2);
      return;
    }
    parsed.elapsed_ms = Number(elapsedMs.toFixed(3));
    const finalJson = JSON.stringify(parsed) + "\n";
    if (opts.outPath) {
      writeFileOutput(opts.outPath, finalJson, opts.exclusive);
    }
    writeStdoutAndExit(finalJson, 0);
  } else if (cmd === "svg") {
    let out;
    let dest = null;
    if (opts.signalName !== null) {
      out = core.render_svg_from_signal(
        opts.signalName,
        opts.samplerate,
        opts.samples,
        opts.channel,
        opts.maxSamples
      );
      dest = opts.outPath || (opts.positional.length >= 1 ? opts.positional[0] : null);
    } else {
      if (opts.positional.length < 1) {
        console.error("Usage: svg <input.wav | -> [output.svg]");
        process.exit(2);
      }
      const wavBytes = readBinaryInput(opts.positional[0]);
      const title =
        opts.positional[0] === "-"
          ? "MoonBit QOA — Stdin WAV Audit"
          : `MoonBit QOA — ${path.basename(opts.positional[0])}`;
      out = core.render_svg_from_wav(wavBytes, title, opts.channel, opts.maxSamples);
      dest = opts.outPath || (opts.positional.length >= 2 ? opts.positional[1] : null);
    }
    if (!out.startsWith("<svg")) {
      process.stderr.write(out + "\n");
      process.exit(2);
    }
    if (dest) {
      writeFileOutput(dest, out, opts.exclusive);
      process.exit(0);
    } else {
      writeStdoutAndExit(out, 0);
    }
  } else {
    console.error(`Unknown command '${cmd}'. Use --help.`);
    process.exit(2);
  }
}

main();
