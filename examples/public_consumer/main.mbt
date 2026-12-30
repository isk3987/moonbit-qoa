///|
/// Standalone external consumer module exercising the public `isk3987/qoa` API
/// across JS, Wasm-GC, and Native backends via `moon work`.
fn run_public_consumer() -> Result[Json, @qoa.QoaError] {
  // 1. Stereo chord encode -> decode -> audit
  let stereo = match
    @qoa.generate_signal(
      "stereo_chord",
      samplerate=44100,
      samples_per_channel=6000,
    ) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (qoa_bytes, decoded, cert) = match
    @qoa.audit_roundtrip(stereo, min_snr_db=45.0) {
    Ok(v) => v
    Err(e) => return Err(e)
  }

  // 2. Streaming encoder matches single-shot encode_pcm byte-for-byte
  let enc = match @qoa.QoaStreamEncoder::new(2, 44100) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let chunks : Array[Bytes] = []
  let mut cursor = 0
  while cursor < 6000 {
    let take = @qoa.qoa_clamp(1000, 0, 6000 - cursor)
    let part = Array::makei(take * 2, fn(i) { stereo.samples[cursor * 2 + i] })
    let emitted = match enc.push_samples(part) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    for b in emitted {
      chunks.push(b)
    }
    cursor = cursor + take
  }
  match enc.flush() {
    Ok(Some(tail)) => chunks.push(tail)
    Ok(None) => ()
    Err(e) => return Err(e)
  }
  let all_parts : Array[Bytes] = [enc.finalize_header()]
  for c in chunks {
    all_parts.push(c)
  }
  let streamed = @qoa.concat_bytes(all_parts)
  let stream_exact = streamed == qoa_bytes

  // 3. Random-access seek across frame boundary (5120)
  let sdec = match @qoa.QoaStreamDecoder::new(qoa_bytes) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let range = match sdec.decode_range(5100, 64) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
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
  let wav = match @qoa.encode_wav(decoded) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let wav_rt = match @qoa.decode_wav(wav) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let wav_exact = wav_rt == decoded

  // 5. 8-channel surround WAVE_FORMAT_EXTENSIBLE + PCM interop + QOA inspect
  let octa = match
    @qoa.generate_signal(
      "octa_8ch",
      samplerate=48000,
      samples_per_channel=500,
    ) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let octa_wav_ext = match @qoa.encode_wav_extensible(octa) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let octa_rt = match @qoa.decode_wav(octa_wav_ext) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let octa_bytes_rt = match
    @qoa.PcmAudio::from_pcm16_le_bytes(8, 48000, octa.to_pcm16_le_bytes()) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let octa_planar_rt = match @qoa.PcmAudio::from_planar(48000, octa.to_planar()) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let octa_f64_rt = match
    @qoa.PcmAudio::from_normalized_f64(8, 48000, octa.to_normalized_f64()) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let pcm_interop_exact = octa_rt == octa &&
    octa_bytes_rt == octa &&
    octa_planar_rt == octa &&
    octa_f64_rt == octa
  let octa_qoa = match @qoa.encode_pcm(octa) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let octa_info = match @qoa.inspect_qoa(octa_qoa) {
    Ok(v) => v
    Err(e) => return Err(e)
  }

  // 6. SVG waveform & residual visualization
  let svg = match
    @qoa.render_waveform_svg(
      stereo,
      decoded,
      cert,
      title="Public Consumer Audit",
      channel=0,
      max_samples=400,
    ) {
    Ok(v) => v
    Err(e) => return Err(e)
  }

  Ok({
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
  })
}

///|
fn main {
  match run_public_consumer() {
    Ok(payload) => println(payload.stringify())
    Err(e) => {
      let err_out : Json = {
        "ok": ToJson::to_json(false),
        "error": ToJson::to_json(e),
      }
      println(err_out.stringify())
    }
  }
}
