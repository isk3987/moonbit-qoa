///|
/// FIPS 180-4 SHA-256 round constants `K[0..64]`.
let sha256_k : FixedArray[UInt32] = [
  0x428a2f98U, 0x71374491U, 0xb5c0fbcfU, 0xe9b5dba5U, 0x3956c25bU, 0x59f111f1U, 0x923f82a4U,
  0xab1c5ed5U, 0xd807aa98U, 0x12835b01U, 0x243185beU, 0x550c7dc3U, 0x72be5d74U, 0x80deb1feU,
  0x9bdc06a7U, 0xc19bf174U, 0xe49b69c1U, 0xefbe4786U, 0x0fc19dc6U, 0x240ca1ccU, 0x2de92c6fU,
  0x4a7484aaU, 0x5cb0a9dcU, 0x76f988daU, 0x983e5152U, 0xa831c66dU, 0xb00327c8U, 0xbf597fc7U,
  0xc6e00bf3U, 0xd5a79147U, 0x06ca6351U, 0x14292967U, 0x27b70a85U, 0x2e1b2138U, 0x4d2c6dfcU,
  0x53380d13U, 0x650a7354U, 0x766a0abbU, 0x81c2c92eU, 0x92722c85U, 0xa2bfe8a1U, 0xa81a664bU,
  0xc24b8b70U, 0xc76c51a3U, 0xd192e819U, 0xd6990624U, 0xf40e3585U, 0x106aa070U, 0x19a4c116U,
  0x1e376c08U, 0x2748774cU, 0x34b0bcb5U, 0x391c0cb3U, 0x4ed8aa4aU, 0x5b9cca4fU, 0x682e6ff3U,
  0x748f82eeU, 0x78a5636fU, 0x84c87814U, 0x8cc70208U, 0x90befffaU, 0xa4506cebU, 0xbef9a3f7U,
  0xc67178f2U,
]

///|
fn rotr32(x : UInt32, n : Int32) -> UInt32 {
  (x >> n) | (x << (32 - n))
}

///|
/// Compute the lowercase hexadecimal FIPS 180-4 SHA-256 digest of a byte sequence.
pub fn sha256_hex(data : Bytes) -> String {
  let msg_len = data.length()
  let bit_len = msg_len.to_uint64() * 8UL
  // Total padded length is multiple of 64 bytes: msg_len + 1 + zero_pad + 8
  let rem = (msg_len + 9) % 64
  let pad_zeros = if rem == 0 { 0 } else { 64 - rem }
  let total_len = msg_len + 1 + pad_zeros + 8
  let padded : FixedArray[Byte] = FixedArray::make(total_len, b'\x00')
  for i in 0..<msg_len {
    padded[i] = data[i]
  }
  padded[msg_len] = b'\x80'
  write_u64_be(padded, total_len - 8, bit_len)

  let mut h0 : UInt32 = 0x6a09e667U
  let mut h1 : UInt32 = 0xbb67ae85U
  let mut h2 : UInt32 = 0x3c6ef372U
  let mut h3 : UInt32 = 0xa54ff53aU
  let mut h4 : UInt32 = 0x510e527fU
  let mut h5 : UInt32 = 0x9b05688cU
  let mut h6 : UInt32 = 0x1f83d9abU
  let mut h7 : UInt32 = 0x5be0cd19U

  let w : FixedArray[UInt32] = FixedArray::make(64, 0U)
  let mut block = 0
  while block < total_len {
    for i in 0..<16 {
      let j = block + i * 4
      w[i] = (padded[j].to_int().reinterpret_as_uint() << 24) |
        (padded[j + 1].to_int().reinterpret_as_uint() << 16) |
        (padded[j + 2].to_int().reinterpret_as_uint() << 8) |
        padded[j + 3].to_int().reinterpret_as_uint()
    }
    for i in 16..<64 {
      let s0 = rotr32(w[i - 15], 7) ^ rotr32(w[i - 15], 18) ^ (w[i - 15] >> 3)
      let s1 = rotr32(w[i - 2], 17) ^ rotr32(w[i - 2], 19) ^ (w[i - 2] >> 10)
      w[i] = w[i - 16] + s0 + w[i - 7] + s1
    }

    let mut a = h0
    let mut b = h1
    let mut c = h2
    let mut d = h3
    let mut e = h4
    let mut f = h5
    let mut g = h6
    let mut h = h7

    for i in 0..<64 {
      let s1 = rotr32(e, 6) ^ rotr32(e, 11) ^ rotr32(e, 25)
      let ch = (e & f) ^ (e.lnot() & g)
      let temp1 = h + s1 + ch + sha256_k[i] + w[i]
      let s0 = rotr32(a, 2) ^ rotr32(a, 13) ^ rotr32(a, 22)
      let maj = (a & b) ^ (a & c) ^ (b & c)
      let temp2 = s0 + maj

      h = g
      g = f
      f = e
      e = d + temp1
      d = c
      c = b
      b = a
      a = temp1 + temp2
    }

    h0 = h0 + a
    h1 = h1 + b
    h2 = h2 + c
    h3 = h3 + d
    h4 = h4 + e
    h5 = h5 + f
    h6 = h6 + g
    h7 = h7 + h
    block = block + 64
  }

  let words : FixedArray[UInt32] = [h0, h1, h2, h3, h4, h5, h6, h7]
  let hex_digits = "0123456789abcdef"
  let sb = StringBuilder(capacity=64)
  for word in words {
    for shift_idx in 0..<8 {
      let shift = (7 - shift_idx) * 4
      let nib = ((word >> shift) & 0xFU).reinterpret_as_int()
      sb.write_char(hex_digits[nib].to_int().unsafe_to_char())
    }
  }
  sb.to_string()
}

///|
/// Serialize PCM samples as raw signed 16-bit little-endian bytes and return their SHA-256 hex digest.
pub fn sha256_pcm_hex(audio : PcmAudio) -> String {
  let n = audio.samples.length()
  let buf : FixedArray[Byte] = FixedArray::make(n * 2, b'\x00')
  for i in 0..<n {
    let u = audio.samples[i] & 0xFFFF
    buf[i * 2] = (u & 0xFF).to_byte()
    buf[i * 2 + 1] = ((u >> 8) & 0xFF).to_byte()
  }
  sha256_hex(Bytes::makei(n * 2, fn(i) { buf[i] }))
}

///|
/// Per-channel objective audio distortion and fidelity metrics comparing decoded QOA vs original PCM.
#derive(Debug, Eq, ToJson)
pub(all) struct ChannelMetrics {
  channel : Int32
  samples : Int32
  mse : Double
  rmse : Double
  mae : Double
  max_abs_error : Int32
  snr_db : Double
  psnr_db : Double
  signal_rms : Double
}

///|
/// Independent audio quality and QOA specification compliance audit certificate.
#derive(Debug, Eq, ToJson)
pub(all) struct QoaAuditCertificate {
  certified : Bool
  channels : Int32
  samplerate : Int32
  samples_per_channel : Int32
  total_frames : Int32
  total_slices : Int32
  pcm_bytes : Int32
  qoa_bytes : Int32
  compression_ratio : Double
  bitrate_bps : Double
  bits_per_sample : Double
  overall_mse : Double
  overall_rmse : Double
  overall_mae : Double
  overall_max_abs_error : Int32
  overall_snr_db : Double
  overall_psnr_db : Double
  header_valid : Bool
  frames_valid : Bool
  stream_seek_exact : Bool
  wav_roundtrip_exact : Bool
  qoa_sha256_hex : String
  decoded_pcm_sha256_hex : String
  channel_metrics : Array[ChannelMetrics]
  issues : Array[String]
}

///|
fn compute_snr_db(signal_sq_sum : Double, error_sq_sum : Double) -> Double {
  if error_sq_sum <= 0.0 {
    999.0
  } else if signal_sq_sum <= 0.0 {
    0.0
  } else {
    10.0 * @math.log10(signal_sq_sum / error_sq_sum)
  }
}

///|
fn compute_psnr_db(mse : Double) -> Double {
  if mse <= 0.0 {
    999.0
  } else {
    10.0 * @math.log10(32767.0 * 32767.0 / mse)
  }
}

///|
/// Independently audit an encoded QOA bitstream against its original 16-bit PCM reference,
/// verifying structural framing, random-access streaming seek parity, lossless WAV round-trip,
/// SHA-256 bitstream digests, and per-channel / overall MSE, RMSE, MAE, peak error, SNR, and PSNR.
pub fn audit_qoa_against_pcm(
  original : PcmAudio,
  qoa_bytes : Bytes,
  min_snr_db~ : Double = 0.0,
) -> Result[(PcmAudio, QoaAuditCertificate), QoaError] {
  if min_snr_db.is_nan() || min_snr_db.is_inf() {
    return Err(InvalidParameter("min_snr_db must be a finite number"))
  }
  match original.validate() {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let info = match inspect_qoa(qoa_bytes) {
    Ok(i) => i
    Err(e) => return Err(e)
  }
  let decoded = match decode_qoa(qoa_bytes) {
    Ok(d) => d
    Err(e) => return Err(e)
  }

  if decoded.channels != original.channels {
    return Err(
      FrameHeaderMismatch(
        QOA_HEADER_SIZE,
        "QOA channel count " +
        decoded.channels.to_string() +
        " != original PCM channels " +
        original.channels.to_string(),
      ),
    )
  }
  if decoded.samples.length() != original.samples.length() {
    return Err(
      SampleBufferLengthMismatch(
        original.samples.length(),
        decoded.samples.length(),
      ),
    )
  }

  let issues : Array[String] = []
  let header_valid = info.desc.channels == original.channels &&
    info.desc.samplerate == original.samplerate &&
    info.desc.samples == original.samples_per_channel()
  if !header_valid {
    issues.push("QOA stream header metadata disagrees with original PCM")
  }

  // Verify random-access streaming seek decoder across forward cross-boundary/tail jump
  // and backward rewind to frame 0.
  let stream_seek_exact = match QoaStreamDecoder::new(qoa_bytes) {
    Err(_) => false
    Ok(sdec) => {
      let total = original.samples_per_channel()
      let probes : Array[(Int32, Int32)] = []
      if total > QOA_FRAME_LEN + 17 {
        let cross = QOA_FRAME_LEN - 13
        probes.push((cross, qoa_clamp(total - cross, 1, 64)))
        probes.push((0, qoa_clamp(total, 1, 16)))
      } else if total > 25 {
        let mid = total / 2
        probes.push((mid, qoa_clamp(total - mid, 1, 32)))
        probes.push((0, 16))
      } else {
        probes.push((0, total))
      }

      let mut all_exact = true
      for probe in probes {
        let (start, span) = probe
        match sdec.decode_range(start, span) {
          Err(_) => {
            all_exact = false
            break
          }
          Ok(sub) => {
            if sub.samples.length() != span * original.channels {
              all_exact = false
              break
            }
            for k in 0..<(span * original.channels) {
              if sub.samples[k] !=
                decoded.samples[start * original.channels + k] {
                all_exact = false
                break
              }
            }
            if !all_exact {
              break
            }
          }
        }
      }
      all_exact
    }
  }
  if !stream_seek_exact {
    issues.push("QoaStreamDecoder random-access seek deviated from full decode")
  }

  // Verify decoded PCM survives RIFF/WAVE encode -> decode losslessly
  let wav_roundtrip_exact = match encode_wav(decoded) {
    Err(_) => false
    Ok(wav_bytes) =>
      match decode_wav(wav_bytes) {
        Ok(rt) => rt == decoded
        Err(_) => false
      }
  }
  if !wav_roundtrip_exact {
    issues.push("RIFF/WAVE lossless round-trip verification failed")
  }

  let ch = original.channels
  let spc = original.samples_per_channel()
  let channel_metrics : Array[ChannelMetrics] = Array(capacity=ch)

  let mut total_sig_sq = 0.0
  let mut total_err_sq = 0.0
  let mut total_abs_err = 0.0
  let mut overall_max_err = 0

  for c in 0..<ch {
    let mut ch_sig_sq = 0.0
    let mut ch_err_sq = 0.0
    let mut ch_abs_err = 0.0
    let mut ch_max_err = 0
    for i in 0..<spc {
      let orig_s = original.samples[i * ch + c]
      let dec_s = decoded.samples[i * ch + c]
      let diff = dec_s - orig_s
      let abs_diff = if diff < 0 { -diff } else { diff }
      if abs_diff > ch_max_err {
        ch_max_err = abs_diff
      }
      let orig_d = orig_s.to_double()
      let diff_d = diff.to_double()
      ch_sig_sq = ch_sig_sq + orig_d * orig_d
      ch_err_sq = ch_err_sq + diff_d * diff_d
      ch_abs_err = ch_abs_err + abs_diff.to_double()
    }
    if ch_max_err > overall_max_err {
      overall_max_err = ch_max_err
    }
    total_sig_sq = total_sig_sq + ch_sig_sq
    total_err_sq = total_err_sq + ch_err_sq
    total_abs_err = total_abs_err + ch_abs_err

    let spc_d = spc.to_double()
    let ch_mse = ch_err_sq / spc_d
    channel_metrics.push({
      channel: c,
      samples: spc,
      mse: ch_mse,
      rmse: ch_mse.sqrt(),
      mae: ch_abs_err / spc_d,
      max_abs_error: ch_max_err,
      snr_db: compute_snr_db(ch_sig_sq, ch_err_sq),
      psnr_db: compute_psnr_db(ch_mse),
      signal_rms: (ch_sig_sq / spc_d).sqrt(),
    })
  }

  let total_elems_d = original.samples.length().to_double()
  let overall_mse = total_err_sq / total_elems_d
  let overall_rmse = overall_mse.sqrt()
  let overall_mae = total_abs_err / total_elems_d
  let overall_snr_db = compute_snr_db(total_sig_sq, total_err_sq)
  let overall_psnr_db = compute_psnr_db(overall_mse)

  if overall_snr_db < min_snr_db {
    issues.push(
      "overall SNR " +
      overall_snr_db.to_string() +
      " dB below minimum threshold " +
      min_snr_db.to_string() +
      " dB",
    )
  }

  let pcm_bytes = original.samples.length() * 2
  let qoa_len = qoa_bytes.length()
  let compression_ratio = if qoa_len > 0 {
    pcm_bytes.to_double() / qoa_len.to_double()
  } else {
    0.0
  }

  let frames_valid = info.total_frames >= 1 && info.total_slices >= 1
  if !frames_valid {
    issues.push("invalid frame or slice counts")
  }

  let cert : QoaAuditCertificate = {
    certified: issues.length() == 0,
    channels: ch,
    samplerate: original.samplerate,
    samples_per_channel: spc,
    total_frames: info.total_frames,
    total_slices: info.total_slices,
    pcm_bytes,
    qoa_bytes: qoa_len,
    compression_ratio,
    bitrate_bps: info.bitrate_bps,
    bits_per_sample: info.bits_per_sample,
    overall_mse,
    overall_rmse,
    overall_mae,
    overall_max_abs_error: overall_max_err,
    overall_snr_db,
    overall_psnr_db,
    header_valid,
    frames_valid,
    stream_seek_exact,
    wav_roundtrip_exact,
    qoa_sha256_hex: sha256_hex(qoa_bytes),
    decoded_pcm_sha256_hex: sha256_pcm_hex(decoded),
    channel_metrics,
    issues,
  }
  Ok((decoded, cert))
}

///|
/// Encode `original` to QOA, decode it back, and produce a complete `QoaAuditCertificate`.
pub fn audit_roundtrip(
  original : PcmAudio,
  min_snr_db~ : Double = 0.0,
) -> Result[(Bytes, PcmAudio, QoaAuditCertificate), QoaError] {
  let qoa_bytes = match encode_pcm(original) {
    Ok(b) => b
    Err(e) => return Err(e)
  }
  match audit_qoa_against_pcm(original, qoa_bytes, min_snr_db~) {
    Ok((decoded, cert)) => Ok((qoa_bytes, decoded, cert))
    Err(e) => Err(e)
  }
}
