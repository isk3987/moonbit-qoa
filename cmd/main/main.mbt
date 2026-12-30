///|
/// Demonstrate end-to-end pure MoonBit QOA encode -> decode -> WAV round-trip ->
/// random-access streaming seek -> quality audit certificate on built-in signals.
fn run_demo_signal(name : String) -> Result[Json, @qoa.QoaError] {
  let pcm = match
    @qoa.generate_signal(name, samplerate=44100, samples_per_channel=8000) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (qoa_bytes, decoded, cert) = match @qoa.audit_roundtrip(pcm) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let wav_bytes = match @qoa.encode_wav(decoded) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let wav_rt = match @qoa.decode_wav(wav_bytes) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let sdec = match @qoa.QoaStreamDecoder::new(qoa_bytes) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let seek_slice = match sdec.decode_range(5100, 40) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  Ok({
    "signal": ToJson::to_json(name),
    "channels": ToJson::to_json(pcm.channels),
    "samplerate": ToJson::to_json(pcm.samplerate),
    "samples_per_channel": ToJson::to_json(pcm.samples_per_channel()),
    "pcm_bytes": ToJson::to_json(cert.pcm_bytes),
    "qoa_bytes": ToJson::to_json(cert.qoa_bytes),
    "wav_bytes": ToJson::to_json(wav_bytes.length()),
    "compression_ratio": ToJson::to_json(cert.compression_ratio),
    "bitrate_bps": ToJson::to_json(cert.bitrate_bps),
    "bits_per_sample": ToJson::to_json(cert.bits_per_sample),
    "snr_db": ToJson::to_json(cert.overall_snr_db),
    "psnr_db": ToJson::to_json(cert.overall_psnr_db),
    "rmse": ToJson::to_json(cert.overall_rmse),
    "max_abs_error": ToJson::to_json(cert.overall_max_abs_error),
    "wav_roundtrip_exact": ToJson::to_json(wav_rt == decoded),
    "stream_seek_samples": ToJson::to_json(seek_slice.samples_per_channel()),
    "qoa_sha256_hex": ToJson::to_json(cert.qoa_sha256_hex),
    "certified": ToJson::to_json(cert.certified),
  })
}

///|
fn main {
  let demo_signals = ["sine_440", "stereo_chord", "surround_6ch"]
  for name in demo_signals {
    match run_demo_signal(name) {
      Ok(out) => println(out.stringify())
      Err(e) => {
        let err_out : Json = {
          "ok": ToJson::to_json(false),
          "signal": ToJson::to_json(name),
          "error": ToJson::to_json(e),
        }
        println(err_out.stringify())
      }
    }
  }
}
