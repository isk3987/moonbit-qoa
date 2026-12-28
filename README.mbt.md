# MoonBit QOA Executable Public API Guide (`README.mbt.md`)

All code examples below are executable MoonBit documentation tests (`mbt check`) compiled and executed automatically by `moon test` across JavaScript (`js`), WebAssembly GC (`wasm-gc`), and Native (`native`).

## 1. Bit-Exact QOA Encode, Decode, and Frame Header Inspection

```mbt check
///|
test "readme qoa encode, inspect, and decode roundtrip" {
  let pcm = @qoa.generate_signal(
    "sine_440",
    samplerate=44100,
    samples_per_channel=6000,
  ).unwrap()
  let qoa_bytes = @qoa.encode_pcm(pcm).unwrap()
  assert_eq(qoa_bytes.length(), @qoa.qoa_encoded_size(1, 6000))

  let info = @qoa.inspect_qoa(qoa_bytes).unwrap()
  assert_eq(info.desc.channels, 1)
  assert_eq(info.desc.samplerate, 44100)
  assert_eq(info.desc.samples, 6000)
  assert_eq(info.total_frames, 2)

  let decoded = @qoa.decode_qoa(qoa_bytes).unwrap()
  assert_eq(decoded.samples_per_channel(), 6000)
}
```

## 2. Streaming Chunked Encoding & O(1) Random-Access Seeking

```mbt check
///|
test "readme streaming encoder and O(1) random-access seek decoder" {
  let pcm = @qoa.generate_signal(
    "stereo_chord",
    samplerate=44100,
    samples_per_channel=6000,
  ).unwrap()
  let one_shot = @qoa.encode_pcm(pcm).unwrap()

  // Encode incrementally in arbitrary 777-sample chunks
  let enc = @qoa.QoaStreamEncoder::new(2, 44100).unwrap()
  let frames : Array[Bytes] = []
  let mut cursor = 0
  while cursor < 6000 {
    let take = @qoa.qoa_clamp(777, 0, 6000 - cursor)
    let chunk = Array::makei(take * 2, fn(i) { pcm.samples[cursor * 2 + i] })
    for f in enc.push_samples(chunk).unwrap() {
      frames.push(f)
    }
    cursor = cursor + take
  }
  match enc.flush().unwrap() {
    Some(tail) => frames.push(tail)
    None => ()
  }
  let parts : Array[Bytes] = [enc.finalize_header()]
  for f in frames {
    parts.push(f)
  }
  let streamed = @qoa.concat_bytes(parts)
  assert_eq(streamed, one_shot)

  // Random-access seek across the frame boundary (5120) matches full decode bit-for-bit
  let full = @qoa.decode_qoa(streamed).unwrap()
  let sdec = @qoa.QoaStreamDecoder::new(streamed).unwrap()
  let slice = sdec.decode_range(5100, 60).unwrap()
  for k in 0..<(60 * 2) {
    assert_eq(slice.samples[k], full.samples[5100 * 2 + k])
  }
}
```

## 3. Lossless RIFF/WAVE 16-bit PCM I/O & Quality Audit Certificate

```mbt check
///|
test "readme wav roundtrip and sha256 quality audit certificate" {
  let pcm = @qoa.generate_signal(
    "stereo_chord",
    samplerate=44100,
    samples_per_channel=4000,
  ).unwrap()
  let wav = @qoa.encode_wav(pcm).unwrap()
  let parsed_pcm = @qoa.decode_wav(wav).unwrap()
  assert_eq(parsed_pcm, pcm)

  let (_, _, cert) = @qoa.audit_roundtrip(parsed_pcm, min_snr_db=40.0).unwrap()
  assert_true(cert.certified)
  assert_true(cert.overall_snr_db > 50.0)
  assert_true(cert.compression_ratio > 4.8)
  assert_eq(cert.qoa_sha256_hex.length(), 64)
}
```

## 4. Pure MoonBit SVG Waveform & Quantization Residual Visualization

```mbt check
///|
test "readme svg waveform and residual chart export" {
  let pcm = @qoa.generate_signal(
    "sine_sweep",
    samplerate=44100,
    samples_per_channel=2048,
  ).unwrap()
  let (_, decoded, cert) = @qoa.audit_roundtrip(pcm).unwrap()
  let svg = @qoa.render_waveform_svg(
    pcm,
    decoded,
    cert,
    title="Sine Sweep 100-8000 Hz",
    channel=0,
    max_samples=400,
  ).unwrap()
  assert_true(svg.has_prefix("<svg "))
  assert_true(svg.contains("CERTIFIED"))
  assert_true(svg.contains(cert.qoa_sha256_hex))
}
```

## 5. Multi-Channel `WAVE_FORMAT_EXTENSIBLE` & Ecosystem PCM Interop

```mbt check
///|
test "readme multi-channel extensible wav and planar/f64/bytes pcm interop" {
  let pcm6 = @qoa.generate_signal(
    "surround_6ch",
    samplerate=48000,
    samples_per_channel=512,
  ).unwrap()
  // Standard 5.1 WAVE_FORMAT_EXTENSIBLE (0xFFFE) container round-trip
  let wav_ext = @qoa.encode_wav_extensible(pcm6).unwrap()
  assert_eq(@qoa.decode_wav(wav_ext).unwrap(), pcm6)

  // Zero-dependency bridges for Web Audio API, raw PCM streams, and DSP pipelines
  let raw = pcm6.to_pcm16_le_bytes()
  assert_eq(@qoa.PcmAudio::from_pcm16_le_bytes(6, 48000, raw).unwrap(), pcm6)
  let planar = pcm6.to_planar()
  assert_eq(@qoa.PcmAudio::from_planar(48000, planar).unwrap(), pcm6)
  let norm = pcm6.to_normalized_f64()
  assert_eq(@qoa.PcmAudio::from_normalized_f64(6, 48000, norm).unwrap(), pcm6)
}
```
