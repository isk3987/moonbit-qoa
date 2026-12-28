///|
const SCHEMA_V1 : String = "moonbit.qoa.v1"

///|
let b64_alphabet : String = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

///|
fn bytes_to_base64(data : Bytes) -> String {
  let n = data.length()
  let out_len = (n + 2) / 3 * 4
  let sb = StringBuilder(capacity=out_len)
  let mut i = 0
  while i < n {
    let b0 = data[i].to_int()
    let has1 = i + 1 < n
    let has2 = i + 2 < n
    let b1 = if has1 { data[i + 1].to_int() } else { 0 }
    let b2 = if has2 { data[i + 2].to_int() } else { 0 }
    let triple = (b0 << 16) | (b1 << 8) | b2
    sb.write_char(b64_alphabet[(triple >> 18) & 0x3F].to_int().unsafe_to_char())
    sb.write_char(b64_alphabet[(triple >> 12) & 0x3F].to_int().unsafe_to_char())
    if has1 {
      sb.write_char(
        b64_alphabet[(triple >> 6) & 0x3F].to_int().unsafe_to_char(),
      )
    } else {
      sb.write_char('=')
    }
    if has2 {
      sb.write_char(b64_alphabet[triple & 0x3F].to_int().unsafe_to_char())
    } else {
      sb.write_char('=')
    }
    i = i + 3
  }
  sb.to_string()
}

///|
fn error_envelope(e : @qoa.QoaError) -> Json {
  {
    "ok": ToJson::to_json(false),
    "schema": ToJson::to_json(SCHEMA_V1),
    "error": ToJson::to_json(e),
  }
}

///|
/// Decode a 16-bit PCM WAV buffer, encode to bit-exact QOA, audit quality, and return JSON.
#export_name("encode_wav_json")
pub fn encode_wav_json(wav_bytes : Bytes) -> String {
  let out : Json = match @qoa.decode_wav(wav_bytes) {
    Err(e) => error_envelope(e)
    Ok(pcm) =>
      match @qoa.audit_roundtrip(pcm) {
        Err(e) => error_envelope(e)
        Ok((qoa_bytes, _, cert)) =>
          {
            "ok": ToJson::to_json(true),
            "schema": ToJson::to_json(SCHEMA_V1),
            "qoa_base64": ToJson::to_json(bytes_to_base64(qoa_bytes)),
            "audit": ToJson::to_json(cert),
          }
      }
  }
  out.stringify()
}

///|
/// Generate a built-in synthetic signal, encode to QOA and WAV, audit quality, and return JSON.
#export_name("encode_signal_json")
pub fn encode_signal_json(
  name : String,
  samplerate : Int32,
  samples_per_channel : Int32,
) -> String {
  let out : Json = match
    @qoa.generate_signal(name, samplerate~, samples_per_channel~) {
    Err(e) => error_envelope(e)
    Ok(pcm) =>
      match @qoa.audit_roundtrip(pcm) {
        Err(e) => error_envelope(e)
        Ok((qoa_bytes, _, cert)) =>
          match @qoa.encode_wav(pcm) {
            Err(e) => error_envelope(e)
            Ok(wav_bytes) =>
              {
                "ok": ToJson::to_json(true),
                "schema": ToJson::to_json(SCHEMA_V1),
                "signal": ToJson::to_json(name),
                "qoa_base64": ToJson::to_json(bytes_to_base64(qoa_bytes)),
                "wav_base64": ToJson::to_json(bytes_to_base64(wav_bytes)),
                "audit": ToJson::to_json(cert),
              }
          }
      }
  }
  out.stringify()
}

///|
/// Decode a QOA bitstream to 16-bit PCM RIFF/WAVE bytes and return JSON with file info.
#export_name("decode_qoa_to_wav_json")
pub fn decode_qoa_to_wav_json(qoa_bytes : Bytes) -> String {
  let out : Json = match @qoa.inspect_qoa(qoa_bytes) {
    Err(e) => error_envelope(e)
    Ok(info) =>
      match @qoa.decode_qoa(qoa_bytes) {
        Err(e) => error_envelope(e)
        Ok(pcm) =>
          match @qoa.encode_wav(pcm) {
            Err(e) => error_envelope(e)
            Ok(wav_bytes) =>
              {
                "ok": ToJson::to_json(true),
                "schema": ToJson::to_json(SCHEMA_V1),
                "wav_base64": ToJson::to_json(bytes_to_base64(wav_bytes)),
                "wav_bytes": ToJson::to_json(wav_bytes.length()),
                "qoa_sha256_hex": ToJson::to_json(@qoa.sha256_hex(qoa_bytes)),
                "decoded_pcm_sha256_hex": ToJson::to_json(
                  @qoa.sha256_pcm_hex(pcm),
                ),
                "info": ToJson::to_json(info),
              }
          }
      }
  }
  out.stringify()
}

///|
/// Decode a 16-bit PCM (or WAVE_FORMAT_EXTENSIBLE PCM) WAV buffer, encode to streaming QOA
/// (`samples == 0` header via `QoaStreamEncoder`), audit quality, and return JSON.
#export_name("encode_wav_streaming_json")
pub fn encode_wav_streaming_json(wav_bytes : Bytes) -> String {
  let out : Json = match @qoa.decode_wav(wav_bytes) {
    Err(e) => error_envelope(e)
    Ok(pcm) =>
      match
        @qoa.QoaStreamEncoder::new(
          pcm.channels,
          pcm.samplerate,
          total_samples=0,
        ) {
        Err(e) => error_envelope(e)
        Ok(enc) => {
          let parts : Array[Bytes] = [enc.header_bytes()]
          match enc.push_samples(pcm.samples) {
            Err(e) => error_envelope(e)
            Ok(frames) => {
              for f in frames {
                parts.push(f)
              }
              match enc.flush() {
                Err(e) => error_envelope(e)
                Ok(tail_opt) => {
                  match tail_opt {
                    Some(tail) => parts.push(tail)
                    None => ()
                  }
                  let qoa_bytes = @qoa.concat_bytes(parts)
                  match @qoa.audit_qoa_against_pcm(pcm, qoa_bytes) {
                    Err(e) => error_envelope(e)
                    Ok((_, cert)) =>
                      {
                        "ok": ToJson::to_json(true),
                        "schema": ToJson::to_json(SCHEMA_V1),
                        "is_streaming": ToJson::to_json(true),
                        "qoa_base64": ToJson::to_json(
                          bytes_to_base64(qoa_bytes),
                        ),
                        "audit": ToJson::to_json(cert),
                      }
                  }
                }
              }
            }
          }
        }
      }
  }
  out.stringify()
}

///|
/// Randomly seek to `start_sample` in a QOA bitstream and decode `sample_count` samples/ch
/// using O(1) static (or O(log F) streaming) frame indexing, returning WAV + SHA-256 metadata.
#export_name("seek_qoa_range_json")
pub fn seek_qoa_range_json(
  qoa_bytes : Bytes,
  start_sample : Int32,
  sample_count : Int32,
) -> String {
  let out : Json = match @qoa.QoaStreamDecoder::new(qoa_bytes) {
    Err(e) => error_envelope(e)
    Ok(sdec) => {
      let info = sdec.file_info()
      match sdec.decode_range(start_sample, sample_count) {
        Err(e) => error_envelope(e)
        Ok(window) =>
          match @qoa.encode_wav(window) {
            Err(e) => error_envelope(e)
            Ok(wav_bytes) =>
              {
                "ok": ToJson::to_json(true),
                "schema": ToJson::to_json(SCHEMA_V1),
                "start_sample": ToJson::to_json(start_sample),
                "sample_count": ToJson::to_json(sample_count),
                "channels": ToJson::to_json(window.channels),
                "samplerate": ToJson::to_json(window.samplerate),
                "total_samples": ToJson::to_json(info.desc.samples),
                "is_streaming": ToJson::to_json(info.is_streaming),
                "wav_base64": ToJson::to_json(bytes_to_base64(wav_bytes)),
                "wav_bytes": ToJson::to_json(wav_bytes.length()),
                "qoa_sha256_hex": ToJson::to_json(@qoa.sha256_hex(qoa_bytes)),
                "window_pcm_sha256_hex": ToJson::to_json(
                  @qoa.sha256_pcm_hex(window),
                ),
              }
          }
      }
    }
  }
  out.stringify()
}

///|
/// Inspect QOA bitstream headers, frame table, LMS states, bitrate, and SHA-256 without full PCM decode.
#export_name("inspect_qoa_json")
pub fn inspect_qoa_json(qoa_bytes : Bytes) -> String {
  let out : Json = match @qoa.inspect_qoa(qoa_bytes) {
    Err(e) => error_envelope(e)
    Ok(info) =>
      {
        "ok": ToJson::to_json(true),
        "schema": ToJson::to_json(SCHEMA_V1),
        "qoa_sha256_hex": ToJson::to_json(@qoa.sha256_hex(qoa_bytes)),
        "info": ToJson::to_json(info),
      }
  }
  out.stringify()
}

///|
/// Audit a WAV buffer through QOA encode -> decode -> WAV round-trip and return a `QoaAuditCertificate`.
#export_name("audit_wav_json")
pub fn audit_wav_json(wav_bytes : Bytes, min_snr_db : Double) -> String {
  let out : Json = match @qoa.decode_wav(wav_bytes) {
    Err(e) => error_envelope(e)
    Ok(pcm) =>
      match @qoa.audit_roundtrip(pcm, min_snr_db~) {
        Err(e) => error_envelope(e)
        Ok((_, _, cert)) =>
          {
            "ok": ToJson::to_json(true),
            "schema": ToJson::to_json(SCHEMA_V1),
            "audit": ToJson::to_json(cert),
          }
      }
  }
  out.stringify()
}

///|
/// Audit an existing QOA bitstream directly against a reference 16-bit PCM WAV file.
#export_name("audit_wav_vs_qoa_json")
pub fn audit_wav_vs_qoa_json(
  wav_bytes : Bytes,
  qoa_bytes : Bytes,
  min_snr_db : Double,
) -> String {
  let out : Json = match @qoa.decode_wav(wav_bytes) {
    Err(e) => error_envelope(e)
    Ok(pcm) =>
      match @qoa.audit_qoa_against_pcm(pcm, qoa_bytes, min_snr_db~) {
        Err(e) => error_envelope(e)
        Ok((_, cert)) =>
          {
            "ok": ToJson::to_json(true),
            "schema": ToJson::to_json(SCHEMA_V1),
            "audit": ToJson::to_json(cert),
          }
      }
  }
  out.stringify()
}

///|
/// Audit a built-in synthetic signal against optional `min_snr_db` gate.
#export_name("audit_signal_json")
pub fn audit_signal_json(
  name : String,
  samplerate : Int32,
  samples_per_channel : Int32,
  min_snr_db : Double,
) -> String {
  let out : Json = match
    @qoa.generate_signal(name, samplerate~, samples_per_channel~) {
    Err(e) => error_envelope(e)
    Ok(pcm) =>
      match @qoa.audit_roundtrip(pcm, min_snr_db~) {
        Err(e) => error_envelope(e)
        Ok((_, _, cert)) =>
          {
            "ok": ToJson::to_json(true),
            "schema": ToJson::to_json(SCHEMA_V1),
            "signal": ToJson::to_json(name),
            "audit": ToJson::to_json(cert),
          }
      }
  }
  out.stringify()
}

///|
/// Run benchmark suite for one signal or `"all"` built-in synthetic signals, returning JSON.
#export_name("bench_signals_json")
pub fn bench_signals_json(
  target : String,
  samplerate : Int32,
  samples_per_channel : Int32,
) -> String {
  let names = if target == "all" { @qoa.available_signals() } else { [target] }
  let entries : Array[Json] = []
  for name in names {
    match @qoa.generate_signal(name, samplerate~, samples_per_channel~) {
      Err(e) => return error_envelope(e).stringify()
      Ok(pcm) =>
        match @qoa.audit_roundtrip(pcm) {
          Err(e) => return error_envelope(e).stringify()
          Ok((_, _, cert)) =>
            entries.push({
              "signal": ToJson::to_json(name),
              "audit": ToJson::to_json(cert),
            })
        }
    }
  }
  let out : Json = {
    "ok": ToJson::to_json(true),
    "schema": ToJson::to_json(SCHEMA_V1),
    "count": ToJson::to_json(entries.length()),
    "results": Json::array(entries),
  }
  out.stringify()
}

///|
/// Render waveform & quantization residual SVG chart from a 16-bit PCM WAV buffer (or JSON error).
#export_name("render_svg_from_wav")
pub fn render_svg_from_wav(
  wav_bytes : Bytes,
  title : String,
  channel : Int32,
  max_samples : Int32,
) -> String {
  match @qoa.decode_wav(wav_bytes) {
    Err(e) => error_envelope(e).stringify()
    Ok(pcm) =>
      match @qoa.audit_roundtrip(pcm) {
        Err(e) => error_envelope(e).stringify()
        Ok((_, decoded, cert)) =>
          match
            @qoa.render_waveform_svg(
              pcm,
              decoded,
              cert,
              title~,
              channel~,
              max_samples~,
            ) {
            Err(e) => error_envelope(e).stringify()
            Ok(svg) => svg
          }
      }
  }
}

///|
/// Render waveform & quantization residual SVG chart from a built-in synthetic signal (or JSON error).
#export_name("render_svg_from_signal")
pub fn render_svg_from_signal(
  name : String,
  samplerate : Int32,
  samples_per_channel : Int32,
  channel : Int32,
  max_samples : Int32,
) -> String {
  match @qoa.generate_signal(name, samplerate~, samples_per_channel~) {
    Err(e) => error_envelope(e).stringify()
    Ok(pcm) =>
      match @qoa.audit_roundtrip(pcm) {
        Err(e) => error_envelope(e).stringify()
        Ok((_, decoded, cert)) =>
          match
            @qoa.render_waveform_svg(
              pcm,
              decoded,
              cert,
              title="MoonBit QOA — " + name,
              channel~,
              max_samples~,
            ) {
            Err(e) => error_envelope(e).stringify()
            Ok(svg) => svg
          }
      }
  }
}
