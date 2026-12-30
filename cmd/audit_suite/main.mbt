///|
fn bytes_hex(b : Bytes) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder(capacity=b.length() * 2)
  for i in 0..<b.length() {
    let v = b[i].to_int()
    sb.write_char(digits[(v >> 4) & 0xF].to_int().unsafe_to_char())
    sb.write_char(digits[v & 0xF].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
/// Deterministic integer PCM generator matching the offline Python/C oracle identically
/// (zero floating-point trig dependency) for exact byte-level conformance verification.
fn deterministic_int_pcm(
  channels : Int32,
  samplerate : Int32,
  samples_per_channel : Int32,
  seed : UInt32,
) -> Result[@qoa.PcmAudio, @qoa.QoaError] {
  let total = samples_per_channel * channels
  let samples = Array::make(total, 0)
  let mut state = seed
  for t in 0..<samples_per_channel {
    for c in 0..<channels {
      state = state ^ (state << 13)
      state = state ^ (state >> 17)
      state = state ^ (state << 5)
      // Blend smooth sawtooth/triangle ramp with deterministic integer perturbation
      let saw = t * (137 + c * 53) % 24000 - 12000
      let jit = (state & 0xFFU).reinterpret_as_int() - 128
      let v = if t % 64 == 0 && c == 0 {
        if t / 64 % 2 == 0 {
          32767
        } else {
          -32768
        }
      } else {
        @qoa.qoa_clamp_s16(saw + jit * 12)
      }
      samples[t * channels + c] = v
    }
  }
  @qoa.PcmAudio::new(channels, samplerate, samples)
}

///|
fn run_signal_case(name : String) -> Result[Json, @qoa.QoaError] {
  let pcm = match
    @qoa.generate_signal(name, samplerate=44100, samples_per_channel=6000) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (qoa_bytes, _, cert) = match @qoa.audit_roundtrip(pcm) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let orig_pcm_sha = @qoa.sha256_pcm_hex(pcm)
  Ok({
    "suite": ToJson::to_json("signal"),
    "case_id": ToJson::to_json(name),
    "channels": ToJson::to_json(pcm.channels),
    "samplerate": ToJson::to_json(pcm.samplerate),
    "samples_per_channel": ToJson::to_json(pcm.samples_per_channel()),
    "orig_pcm_sha256": ToJson::to_json(orig_pcm_sha),
    "qoa_bytes": ToJson::to_json(qoa_bytes.length()),
    "qoa_sha256": ToJson::to_json(cert.qoa_sha256_hex),
    "decoded_pcm_sha256": ToJson::to_json(cert.decoded_pcm_sha256_hex),
    "compression_ratio": ToJson::to_json(cert.compression_ratio),
    "bitrate_bps": ToJson::to_json(cert.bitrate_bps),
    "bits_per_sample": ToJson::to_json(cert.bits_per_sample),
    "overall_snr_db": ToJson::to_json(cert.overall_snr_db),
    "overall_psnr_db": ToJson::to_json(cert.overall_psnr_db),
    "overall_rmse": ToJson::to_json(cert.overall_rmse),
    "overall_max_abs_error": ToJson::to_json(cert.overall_max_abs_error),
    "stream_seek_exact": ToJson::to_json(cert.stream_seek_exact),
    "wav_roundtrip_exact": ToJson::to_json(cert.wav_roundtrip_exact),
    "certified": ToJson::to_json(cert.certified),
  })
}

///|
fn run_boundary_case(
  cid : String,
  ch : Int32,
  sr : Int32,
  spc : Int32,
  seed : UInt32,
) -> Result[Json, @qoa.QoaError] {
  let pcm = match deterministic_int_pcm(ch, sr, spc, seed) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (qoa_bytes, enc_err) = match @qoa.encode_pcm_with_error(pcm) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (_, cert) = match @qoa.audit_qoa_against_pcm(pcm, qoa_bytes) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let hex_opt : String = if qoa_bytes.length() <= 256 {
    bytes_hex(qoa_bytes)
  } else {
    ""
  }
  Ok({
    "suite": ToJson::to_json("boundary"),
    "case_id": ToJson::to_json(cid),
    "channels": ToJson::to_json(ch),
    "samplerate": ToJson::to_json(sr),
    "samples_per_channel": ToJson::to_json(spc),
    "seed": ToJson::to_json(seed),
    "orig_pcm_sha256": ToJson::to_json(@qoa.sha256_pcm_hex(pcm)),
    "qoa_bytes": ToJson::to_json(qoa_bytes.length()),
    "qoa_sha256": ToJson::to_json(cert.qoa_sha256_hex),
    "decoded_pcm_sha256": ToJson::to_json(cert.decoded_pcm_sha256_hex),
    "enc_total_sq_error": ToJson::to_json(enc_err.to_string()),
    "qoa_hex": ToJson::to_json(hex_opt),
    "stream_seek_exact": ToJson::to_json(cert.stream_seek_exact),
    "wav_roundtrip_exact": ToJson::to_json(cert.wav_roundtrip_exact),
    "certified": ToJson::to_json(cert.certified),
  })
}

///|
/// Run the complete QOA benchmark and boundary conformance audit suite, printing one
/// structured JSON record per case for cross-backend and external oracle verification.
fn main {
  // Part 1: All 8 synthetic audio signals (6000 samples/ch -> 2 frames)
  for name in @qoa.available_signals() {
    match run_signal_case(name) {
      Ok(rec) => println(rec.stringify())
      Err(e) => {
        let err_out : Json = {
          "suite": ToJson::to_json("signal"),
          "case_id": ToJson::to_json(name),
          "ok": ToJson::to_json(false),
          "error": ToJson::to_json(e),
        }
        println(err_out.stringify())
      }
    }
  }

  // Part 2: Pure-integer deterministic boundary & multi-channel matrix for exact C/Python/MoonBit byte parity
  let boundary_cases : Array[(String, Int32, Int32, Int32, UInt32)] = [
    ("edge_1ch_1samp", 1, 8000, 1, 0x11111111U),
    ("edge_1ch_19samp", 1, 22050, 19, 0x22222222U),
    ("edge_1ch_20samp", 1, 44100, 20, 0x33333333U),
    ("edge_1ch_21samp", 1, 48000, 21, 0x44444444U),
    ("edge_2ch_37samp", 2, 44100, 37, 0x55555555U),
    ("edge_1ch_5119samp", 1, 44100, 5119, 0x66666666U),
    ("edge_1ch_5120samp", 1, 44100, 5120, 0x77777777U),
    ("edge_1ch_5121samp", 1, 44100, 5121, 0x88888888U),
    ("edge_6ch_300samp", 6, 48000, 300, 0x99999999U),
    ("edge_8ch_257samp", 8, 96000, 257, 0xAAAAAAA1U),
    ("edge_sr_min_1hz", 1, 1, 45, 0xBBBBBBB2U),
    ("edge_sr_max_16777215hz", 2, 16777215, 45, 0xCCCCCCC3U),
  ]

  for spec in boundary_cases {
    let (cid, ch, sr, spc, seed) = spec
    match run_boundary_case(cid, ch, sr, spc, seed) {
      Ok(rec) => println(rec.stringify())
      Err(e) => {
        let err_out : Json = {
          "suite": ToJson::to_json("boundary"),
          "case_id": ToJson::to_json(cid),
          "ok": ToJson::to_json(false),
          "error": ToJson::to_json(e),
        }
        println(err_out.stringify())
      }
    }
  }
}
