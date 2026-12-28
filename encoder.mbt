///|
/// Encode the 8-byte big-endian QOA file header: `"qoaf"` magic + 32-bit total samples per channel.
/// Pass `0U` for a streaming QOA header where total sample count is unknown in advance.
pub fn encode_header(total_samples : UInt32) -> Bytes {
  let buf : FixedArray[Byte] = FixedArray::make(QOA_HEADER_SIZE, b'\x00')
  let word = (QOA_MAGIC.to_uint64() << 32) | total_samples.to_uint64()
  write_u64_be(buf, 0, word)
  Bytes::makei(QOA_HEADER_SIZE, fn(i) { buf[i] })
}

///|
/// Internal bit-exact QOA frame encoder writing directly into `out` at `out_offset`.
/// Updates `lms_states` in place and returns `(bytes_written, cumulative_squared_error)`.
fn encode_frame_into(
  samples : Array[Int32],
  sample_start_frame : Int32,
  frame_len : Int32,
  channels : Int32,
  samplerate : Int32,
  lms_states : Array[QoaLms],
  out : FixedArray[Byte],
  out_offset : Int32,
) -> (Int32, Int64) {
  let slices = (frame_len + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN
  let frame_size = qoa_frame_size(channels, slices)
  let prev_scalefactor : FixedArray[Int32] = FixedArray::make(
    QOA_MAX_CHANNELS,
    0,
  )
  let mut p = out_offset

  // Write 8-byte big-endian frame header
  let header_word = (channels.to_uint64() << 56) |
    (samplerate.to_uint64() << 32) |
    (frame_len.to_uint64() << 16) |
    frame_size.to_uint64()
  write_u64_be(out, p, header_word)
  p = p + 8

  // Write 16-byte LMS state per channel (history then weights)
  for c in 0..<channels {
    write_u64_be(out, p, lms_states[c].pack_history_u64())
    p = p + 8
    write_u64_be(out, p, lms_states[c].pack_weights_u64())
    p = p + 8
  }

  let mut total_error : Int64 = 0L
  let base_pcm_index = sample_start_frame * channels
  let mut sample_index = 0
  while sample_index < frame_len {
    let slice_len = qoa_clamp(QOA_SLICE_LEN, 0, frame_len - sample_index)
    for c in 0..<channels {
      let slice_start = base_pcm_index + sample_index * channels + c
      let slice_end = base_pcm_index + (sample_index + slice_len) * channels + c
      let cur_lms = lms_states[c]
      let init_h0 = cur_lms.h0
      let init_h1 = cur_lms.h1
      let init_h2 = cur_lms.h2
      let init_h3 = cur_lms.h3
      let init_w0 = cur_lms.w0
      let init_w1 = cur_lms.w1
      let init_w2 = cur_lms.w2
      let init_w3 = cur_lms.w3

      let mut best_rank : Double = 1.0e30
      let mut best_error : Double = 0.0
      let mut best_slice_hi : UInt32 = 0U
      let mut best_slice_lo : UInt32 = 0U
      let mut best_h0 = init_h0
      let mut best_h1 = init_h1
      let mut best_h2 = init_h2
      let mut best_h3 = init_h3
      let mut best_w0 = init_w0
      let mut best_w1 = init_w1
      let mut best_w2 = init_w2
      let mut best_w3 = init_w3
      let mut best_scalefactor = 0
      let prev_sf = prev_scalefactor[c]

      // Search all 16 scalefactors starting from the previous slice's winner.
      // Exact integer rank/error fit in 37 bits (<= 8.66e10 << 2^53), so IEEE-754 Double
      // is 100% exact while avoiding 64-bit integer allocation overhead on JS/Wasm-GC.
      for sfi in 0..<16 {
        let scalefactor = (sfi + prev_sf) & 15
        let reciprocal = qoa_reciprocal_tab[scalefactor]
        let deq_row = qoa_dequant_tab[scalefactor]

        let mut h0 = init_h0
        let mut h1 = init_h1
        let mut h2 = init_h2
        let mut h3 = init_h3
        let mut w0 = init_w0
        let mut w1 = init_w1
        let mut w2 = init_w2
        let mut w3 = init_w3

        let mut slice_hi : UInt32 = 0U
        let mut slice_lo : UInt32 = scalefactor.reinterpret_as_uint()
        let mut current_rank : Double = 0.0
        let mut current_error : Double = 0.0

        let mut si = slice_start
        while si < slice_end {
          let sample = samples[si]
          let predicted = (w0 * h0 + w1 * h1 + w2 * h2 + w3 * h3) >> 13
          let residual = sample - predicted

          // Inlined bit-exact qoa_div(residual, scalefactor) using hoisted reciprocal
          let mut scaled = (residual * reciprocal + (1 << 15)) >> 16
          let sign_v = (if residual > 0 { 1 } else { 0 }) -
            (if residual < 0 { 1 } else { 0 })
          let sign_n = (if scaled > 0 { 1 } else { 0 }) -
            (if scaled < 0 { 1 } else { 0 })
          scaled = scaled + sign_v - sign_n

          let clamped = if scaled < -8 {
            -8
          } else if scaled > 8 {
            8
          } else {
            scaled
          }
          let quantized = qoa_quant_tab[clamped + 8]
          let dequantized = deq_row[quantized]
          let sum = predicted + dequantized
          let reconstructed = if sum < -32768 {
            -32768
          } else if sum > 32767 {
            32767
          } else {
            sum
          }

          let mut weights_penalty = (
              (w0 * w0 + w1 * w1 + w2 * w2 + w3 * w3) >> 18
            ) -
            0x8FF
          if weights_penalty < 0 {
            weights_penalty = 0
          }

          let err_d = (sample - reconstructed).to_double()
          let error_sq = err_d * err_d
          let wp_sq = (weights_penalty * weights_penalty).to_double()

          current_rank = current_rank + error_sq + wp_sq
          current_error = current_error + error_sq
          if current_rank >= best_rank {
            break
          }

          let delta = dequantized >> 4
          w0 = w0 + (if h0 < 0 { -delta } else { delta })
          w1 = w1 + (if h1 < 0 { -delta } else { delta })
          w2 = w2 + (if h2 < 0 { -delta } else { delta })
          w3 = w3 + (if h3 < 0 { -delta } else { delta })
          h0 = h1
          h1 = h2
          h2 = h3
          h3 = reconstructed

          slice_hi = (slice_hi << 3) | (slice_lo >> 29)
          slice_lo = (slice_lo << 3) | quantized.reinterpret_as_uint()
          si = si + channels
        }

        if current_rank < best_rank {
          best_rank = current_rank
          best_error = current_error
          best_slice_hi = slice_hi
          best_slice_lo = slice_lo
          best_h0 = h0
          best_h1 = h1
          best_h2 = h2
          best_h3 = h3
          best_w0 = w0
          best_w1 = w1
          best_w2 = w2
          best_w3 = w3
          best_scalefactor = scalefactor
        }
      }

      prev_scalefactor[c] = best_scalefactor
      cur_lms.h0 = best_h0
      cur_lms.h1 = best_h1
      cur_lms.h2 = best_h2
      cur_lms.h3 = best_h3
      cur_lms.w0 = best_w0
      cur_lms.w1 = best_w1
      cur_lms.w2 = best_w2
      cur_lms.w3 = best_w3
      total_error = total_error + best_error.to_int64()

      // Left-align partial final slice so unused rightmost 3-bit slots are zero
      let best_slice = (
          (best_slice_hi.to_uint64() << 32) | best_slice_lo.to_uint64()
        ) <<
        ((QOA_SLICE_LEN - slice_len) * 3)
      write_u64_be(out, p, best_slice)
      p = p + 8
    }
    sample_index = sample_index + QOA_SLICE_LEN
  }

  (p - out_offset, total_error)
}

///|
/// Encode a single QOA frame (`1..=5120` samples per channel) using and updating `lms_states`.
/// `sample_offset` is in samples-per-channel units into the interleaved `samples` array.
pub fn encode_frame(
  samples : Array[Int32],
  sample_offset : Int32,
  frame_len : Int32,
  channels : Int32,
  samplerate : Int32,
  lms_states : Array[QoaLms],
) -> Result[Bytes, QoaError] {
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  if frame_len < 1 || frame_len > QOA_FRAME_LEN {
    return Err(InvalidSampleCount(0, frame_len))
  }
  if sample_offset < 0 {
    return Err(InvalidParameter("sample_offset must be >= 0"))
  }
  if lms_states.length() != channels {
    return Err(
      InvalidParameter(
        "lms_states length must equal channels (" + channels.to_string() + ")",
      ),
    )
  }
  let needed = (sample_offset + frame_len) * channels
  if needed > samples.length() {
    return Err(SampleBufferLengthMismatch(needed, samples.length()))
  }
  let start_idx = sample_offset * channels
  for i in start_idx..<needed {
    let s = samples[i]
    if s < -32768 || s > 32767 {
      return Err(SampleOutOfRange(i, s))
    }
  }
  let slices = (frame_len + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN
  let frame_size = qoa_frame_size(channels, slices)
  let buf : FixedArray[Byte] = FixedArray::make(frame_size, b'\x00')
  let (written, _) = encode_frame_into(
    samples, sample_offset, frame_len, channels, samplerate, lms_states, buf, 0,
  )
  Ok(Bytes::makei(written, fn(i) { buf[i] }))
}

///|
/// Encode a complete 16-bit interleaved PCM audio buffer into a bit-exact QOA bitstream,
/// returning `(qoa_bytes, total_squared_error)`.
pub fn encode_pcm_with_error(
  audio : PcmAudio,
) -> Result[(Bytes, Int64), QoaError] {
  match audio.validate() {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let channels = audio.channels
  let samplerate = audio.samplerate
  let total_samples = audio.samples_per_channel()
  let encoded_size = qoa_encoded_size(channels, total_samples)
  let buf : FixedArray[Byte] = FixedArray::make(encoded_size, b'\x00')

  // Write 8-byte file header
  let file_header = (QOA_MAGIC.to_uint64() << 32) | total_samples.to_uint64()
  write_u64_be(buf, 0, file_header)

  // Initialize LMS filter states per channel
  let lms_states : Array[QoaLms] = Array::makei(channels, fn(_) {
    QoaLms::new_default()
  })

  let mut p = QOA_HEADER_SIZE
  let mut total_error : Int64 = 0L
  let mut sample_index = 0
  while sample_index < total_samples {
    let frame_len = qoa_clamp(QOA_FRAME_LEN, 0, total_samples - sample_index)
    let (written, frame_err) = encode_frame_into(
      audio.samples,
      sample_index,
      frame_len,
      channels,
      samplerate,
      lms_states,
      buf,
      p,
    )
    p = p + written
    total_error = total_error + frame_err
    sample_index = sample_index + frame_len
  }

  Ok((Bytes::makei(p, fn(i) { buf[i] }), total_error))
}

///|
/// Encode a complete 16-bit interleaved PCM audio buffer into a bit-exact QOA bitstream
/// matching `phoboslab/qoa` (`qoa_encode`) byte-for-byte.
pub fn encode_pcm(audio : PcmAudio) -> Result[Bytes, QoaError] {
  match encode_pcm_with_error(audio) {
    Ok((bytes, _)) => Ok(bytes)
    Err(e) => Err(e)
  }
}
