///|
/// Standalone external consumer module exercising the public `isk3987/qoa` API
/// across JS, Wasm-GC, and Native backends via `moon work`.
fn main {
  // 1. Stereo chord encode -> decode -> audit
  let stereo = @qoa.generate_signal(
    "stereo_chord",
    samplerate=44100,
    samples_per_channel=6000,
  ).unwrap()
  let (qoa_bytes, decoded, cert) = @qoa.audit_roundtrip(stereo, min_snr_db=45.0).unwrap()

  // 2. Streaming encoder matches single-shot encode_pcm byte-for-byte
  let enc = @qoa.QoaStreamEncoder::new(2, 44100).unwrap()
  let chunks : Array[Bytes] = []
  let mut cursor = 0
  while cursor < 6000 {
    let take = @qoa.qoa_clamp(1000, 0, 6000 - cursor)
    let part = Array::makei(take * 2, fn(i) { stereo.samples[cursor * 2 + i] })
    for b in enc.push_samples(part).unwrap() {
      chunks.push(b)
    }
    cursor = cursor + take
  }
  match enc.flush().unwrap() {
    Some(tail) => chunks.push(tail)
    None => ()
  }
  let all_parts : Array[Bytes] = [enc.finalize_header()]
  for c in chunks {
    all_parts.push(c)
  }
  let streamed = @qoa.concat_bytes(all_parts)
  let stream_exact = streamed == qoa_bytes

  // 3. Random-access seek across frame boundary (5120)
  let sdec = @qoa.QoaStreamDecoder::new(qoa_bytes).unwrap()
  let range = sdec.decode_range(5100, 64).unwrap()
  let mut seek_exact = range.samples_per_channel() == 64
  if seek_exact {
    for i in 0..<(64 * 2) {
      if range.samples[i] != decoded.samples[5100 * 2 + i] {
        seek_exact = false
        break
      }
    }
  }

  // 4. WAV lossless round-trip
  let wav = @qoa.encode_wav(decoded).unwrap()
  let wav_rt = @qoa.decode_wav(wav).unwrap()
  let wav_exact = wav_rt == decoded

  // 5. 8-channel surround WAVE_FORMAT_EXTENSIBLE + PCM interop + QOA inspect
  let octa = @qoa.generate_signal(
    "octa_8ch",
    samplerate=48000,
    samples_per_channel=500,
  ).unwrap()
  let octa_wav_ext = @qoa.encode_wav_extensible(octa).unwrap()
  let octa_rt = @qoa.decode_wav(octa_wav_ext).unwrap()
  let pcm_interop_exact = octa_rt == octa &&
    @qoa.PcmAudio::from_pcm16_le_bytes(8, 48000, octa.to_pcm16_le_bytes()).unwrap() ==
    octa &&
    @qoa.PcmAudio::from_planar(48000, octa.to_planar()).unwrap() == octa &&
    @qoa.PcmAudio::from_normalized_f64(8, 48000, octa.to_normalized_f64()).unwrap() ==
    octa
  let octa_qoa = @qoa.encode_pcm(octa).unwrap()
  let octa_info = @qoa.inspect_qoa(octa_qoa).unwrap()

  // 6. SVG waveform & residual visualization
  let svg = @qoa.render_waveform_svg(
    stereo,
    decoded,
    cert,
    title="Public Consumer Audit",
    channel=0,
    max_samples=400,
  ).unwrap()

  let payload : Json = {
    "ok": ToJson::to_json(true),
    "certified": ToJson::to_json(cert.certified),
    "qoa_bytes": ToJson::to_json(qoa_bytes.length()),
    "qoa_sha256_hex": ToJson::to_json(cert.qoa_sha256_hex),
    "decoded_pcm_sha256_hex": ToJson::to_json(cert.decoded_pcm_sha256_hex),
    "stream_encode_exact": ToJson::to_json(stream_exact),
    "stream_seek_exact": ToJson::to_json(seek_exact),
    "wav_roundtrip_exact": ToJson::to_json(wav_exact),
    "pcm_interop_exact": ToJson::to_json(pcm_interop_exact),
    "overall_snr_db": ToJson::to_json(cert.overall_snr_db),
    "compression_ratio": ToJson::to_json(cert.compression_ratio),
    "octa_channels": ToJson::to_json(octa_info.desc.channels),
    "octa_qoa_bytes": ToJson::to_json(octa_qoa.length()),
    "svg_bytes": ToJson::to_json(svg.length()),
  }
  println(payload.stringify())
}
