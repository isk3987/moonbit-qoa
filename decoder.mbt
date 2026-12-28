///|
/// Parse and validate the 8-byte QOA file header plus a peek at the first frame header.
/// Returns `QoaDesc` (`samples == 0` indicates a streaming QOA file per the QOA spec).
pub fn decode_header(data : Bytes) -> Result[QoaDesc, QoaError] {
  if data.length() < QOA_MIN_FILESIZE {
    return Err(TruncatedData(0, QOA_MIN_FILESIZE, data.length()))
  }
  let file_header = read_u64_be(data, 0)
  let magic = ((file_header >> 32) & 0xFFFFFFFFUL).to_uint()
  if magic != QOA_MAGIC {
    return Err(InvalidMagic(0, magic))
  }
  let samples_u64 = file_header & 0xFFFFFFFFUL
  if samples_u64 > 0x7FFFFFFFUL {
    return Err(InvalidSampleCount(4, -1))
  }
  let samples = samples_u64.to_int()

  let frame_header = read_u64_be(data, QOA_HEADER_SIZE)
  let channels = ((frame_header >> 56) & 0xFFUL).to_int()
  let samplerate = ((frame_header >> 32) & 0xFFFFFFUL).to_int()
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(QOA_HEADER_SIZE, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(QOA_HEADER_SIZE + 1, samplerate))
  }
  Ok({ channels, samplerate, samples, })
}

///|
/// Parse and validate a single QOA frame header and its LMS states at `offset` without
/// decoding the audio slices. Returns `(frame_info, lms_states, next_frame_offset)`.
fn parse_frame_header_and_lms(
  data : Bytes,
  offset : Int32,
  frame_index : Int32,
  expected_channels : Int32?,
  expected_samplerate : Int32?,
) -> Result[(QoaFrameInfo, Array[QoaLms], Int32), QoaError] {
  if offset < 0 || offset + 8 > data.length() {
    let avail = if offset < 0 || offset > data.length() {
      0
    } else {
      data.length() - offset
    }
    return Err(TruncatedData(offset, 8, avail))
  }
  let frame_header = read_u64_be(data, offset)
  let channels = ((frame_header >> 56) & 0xFFUL).to_int()
  let samplerate = ((frame_header >> 32) & 0xFFFFFFUL).to_int()
  let samples = ((frame_header >> 16) & 0xFFFFUL).to_int()
  let frame_size = (frame_header & 0xFFFFUL).to_int()

  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(offset, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(offset + 1, samplerate))
  }
  if samples < 1 || samples > QOA_FRAME_LEN {
    return Err(InvalidSampleCount(offset + 4, samples))
  }
  match expected_channels {
    Some(ec) =>
      if channels != ec {
        return Err(
          FrameHeaderMismatch(
            offset,
            "frame channel count " +
            channels.to_string() +
            " != expected " +
            ec.to_string(),
          ),
        )
      }
    None => ()
  }
  match expected_samplerate {
    Some(es) =>
      if samplerate != es {
        return Err(
          FrameHeaderMismatch(
            offset + 1,
            "frame samplerate " +
            samplerate.to_string() +
            " != expected " +
            es.to_string(),
          ),
        )
      }
    None => ()
  }

  let slices = (samples + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN
  let expected_size = qoa_frame_size(channels, slices)
  if frame_size != expected_size {
    return Err(InvalidFrameSize(offset + 6, frame_size, expected_size))
  }
  if offset + frame_size > data.length() {
    return Err(TruncatedData(offset, frame_size, data.length() - offset))
  }

  let mut p = offset + 8
  let lms_states : Array[QoaLms] = Array(capacity=channels)
  let lms_history : Array[Array[Int32]] = Array(capacity=channels)
  let lms_weights : Array[Array[Int32]] = Array(capacity=channels)
  for _ in 0..<channels {
    let h_word = read_u64_be(data, p)
    p = p + 8
    let w_word = read_u64_be(data, p)
    p = p + 8
    let lms = QoaLms::unpack_u64(h_word, w_word)
    lms_history.push(lms.history_array())
    lms_weights.push(lms.weights_array())
    lms_states.push(lms)
  }

  let info : QoaFrameInfo = {
    frame_index,
    byte_offset: offset,
    frame_size,
    channels,
    samplerate,
    samples,
    slices,
    lms_history,
    lms_weights,
  }
  Ok((info, lms_states, offset + frame_size))
}

///|
/// Decode a single QOA frame starting at `offset` into `dst` starting at `dst_sample_offset`
/// (in samples-per-channel units). Returns `(frame_info, next_byte_offset)`.
fn decode_frame_into(
  data : Bytes,
  offset : Int32,
  frame_index : Int32,
  expected_channels : Int32?,
  expected_samplerate : Int32?,
  dst : Array[Int32],
  dst_sample_offset : Int32,
) -> Result[(QoaFrameInfo, Int32), QoaError] {
  let (info, lms_states, next_offset) = match
    parse_frame_header_and_lms(
      data, offset, frame_index, expected_channels, expected_samplerate,
    ) {
    Ok(v) => v
    Err(e) => return Err(e)
  }

  let channels = info.channels
  let samples = info.samples
  let mut p = offset + 8 + QOA_LMS_LEN * 4 * channels
  let base_pcm = dst_sample_offset * channels

  let mut sample_index = 0
  while sample_index < samples {
    let slice_end_sample = qoa_clamp(sample_index + QOA_SLICE_LEN, 0, samples)
    for c in 0..<channels {
      let mut s_hi : UInt32 = (data[p].to_int().reinterpret_as_uint() << 24) |
        (data[p + 1].to_int().reinterpret_as_uint() << 16) |
        (data[p + 2].to_int().reinterpret_as_uint() << 8) |
        data[p + 3].to_int().reinterpret_as_uint()
      let mut s_lo : UInt32 = (data[p + 4].to_int().reinterpret_as_uint() << 24) |
        (data[p + 5].to_int().reinterpret_as_uint() << 16) |
        (data[p + 6].to_int().reinterpret_as_uint() << 8) |
        data[p + 7].to_int().reinterpret_as_uint()
      p = p + 8
      let scalefactor = ((s_hi >> 28) & 0xFU).reinterpret_as_int()
      s_hi = (s_hi << 4) | (s_lo >> 28)
      s_lo = s_lo << 4
      let deq_row = qoa_dequant_tab[scalefactor]

      let lms = lms_states[c]
      let mut h0 = lms.h0
      let mut h1 = lms.h1
      let mut h2 = lms.h2
      let mut h3 = lms.h3
      let mut w0 = lms.w0
      let mut w1 = lms.w1
      let mut w2 = lms.w2
      let mut w3 = lms.w3

      let slice_start = base_pcm + sample_index * channels + c
      let slice_end = base_pcm + slice_end_sample * channels + c
      let mut si = slice_start
      while si < slice_end {
        let predicted = (w0 * h0 + w1 * h1 + w2 * h2 + w3 * h3) >> 13
        let quantized = ((s_hi >> 29) & 0x7U).reinterpret_as_int()
        let dequantized = deq_row[quantized]
        let sum = predicted + dequantized
        let reconstructed = if sum < -32768 {
          -32768
        } else if sum > 32767 {
          32767
        } else {
          sum
        }
        dst[si] = reconstructed
        s_hi = (s_hi << 3) | (s_lo >> 29)
        s_lo = s_lo << 3

        let delta = dequantized >> 4
        w0 = w0 + (if h0 < 0 { -delta } else { delta })
        w1 = w1 + (if h1 < 0 { -delta } else { delta })
        w2 = w2 + (if h2 < 0 { -delta } else { delta })
        w3 = w3 + (if h3 < 0 { -delta } else { delta })
        h0 = h1
        h1 = h2
        h2 = h3
        h3 = reconstructed
        si = si + channels
      }

      lms.h0 = h0
      lms.h1 = h1
      lms.h2 = h2
      lms.h3 = h3
      lms.w0 = w0
      lms.w1 = w1
      lms.w2 = w2
      lms.w3 = w3
    }
    sample_index = sample_index + QOA_SLICE_LEN
  }

  Ok((info, next_offset))
}

///|
/// Decode only the first `max_samples` (`1..=frame.samples`) samples per channel of a
/// validated QOA frame at `offset` directly into `dst` (for samples in `[skip_samples, max_samples)`),
/// stopping immediately once the requested slice window completes (causal QOA prefix decoding).
fn decode_frame_window_into(
  data : Bytes,
  offset : Int32,
  frame_samples : Int32,
  channels : Int32,
  skip_samples : Int32,
  take_samples : Int32,
  dst : Array[Int32],
  dst_sample_offset : Int32,
) -> Unit {
  let limit_samples = skip_samples + take_samples
  let mut p = offset + 8
  let lms_states : Array[QoaLms] = Array(capacity=channels)
  for _ in 0..<channels {
    let h_word = read_u64_be(data, p)
    let w_word = read_u64_be(data, p + 8)
    p = p + 16
    lms_states.push(QoaLms::unpack_u64(h_word, w_word))
  }

  let mut sample_index = 0
  while sample_index < limit_samples && sample_index < frame_samples {
    let slice_end_sample = if sample_index + QOA_SLICE_LEN < frame_samples {
      sample_index + QOA_SLICE_LEN
    } else {
      frame_samples
    }
    let slice_limit = if slice_end_sample < limit_samples {
      slice_end_sample
    } else {
      limit_samples
    }
    for c in 0..<channels {
      let mut s_hi : UInt32 = (data[p].to_int().reinterpret_as_uint() << 24) |
        (data[p + 1].to_int().reinterpret_as_uint() << 16) |
        (data[p + 2].to_int().reinterpret_as_uint() << 8) |
        data[p + 3].to_int().reinterpret_as_uint()
      let mut s_lo : UInt32 = (data[p + 4].to_int().reinterpret_as_uint() << 24) |
        (data[p + 5].to_int().reinterpret_as_uint() << 16) |
        (data[p + 6].to_int().reinterpret_as_uint() << 8) |
        data[p + 7].to_int().reinterpret_as_uint()
      p = p + 8
      let scalefactor = ((s_hi >> 28) & 0xFU).reinterpret_as_int()
      s_hi = (s_hi << 4) | (s_lo >> 28)
      s_lo = s_lo << 4
      let deq_row = qoa_dequant_tab[scalefactor]

      let lms = lms_states[c]
      let mut h0 = lms.h0
      let mut h1 = lms.h1
      let mut h2 = lms.h2
      let mut h3 = lms.h3
      let mut w0 = lms.w0
      let mut w1 = lms.w1
      let mut w2 = lms.w2
      let mut w3 = lms.w3

      let mut s = sample_index
      while s < slice_limit {
        let predicted = (w0 * h0 + w1 * h1 + w2 * h2 + w3 * h3) >> 13
        let quantized = ((s_hi >> 29) & 0x7U).reinterpret_as_int()
        let dequantized = deq_row[quantized]
        let sum = predicted + dequantized
        let reconstructed = if sum < -32768 {
          -32768
        } else if sum > 32767 {
          32767
        } else {
          sum
        }
        if s >= skip_samples {
          dst[(dst_sample_offset + (s - skip_samples)) * channels + c] = reconstructed
        }
        s_hi = (s_hi << 3) | (s_lo >> 29)
        s_lo = s_lo << 3

        let delta = dequantized >> 4
        w0 = w0 + (if h0 < 0 { -delta } else { delta })
        w1 = w1 + (if h1 < 0 { -delta } else { delta })
        w2 = w2 + (if h2 < 0 { -delta } else { delta })
        w3 = w3 + (if h3 < 0 { -delta } else { delta })
        h0 = h1
        h1 = h2
        h2 = h3
        h3 = reconstructed
        s = s + 1
      }

      lms.h0 = h0
      lms.h1 = h1
      lms.h2 = h2
      lms.h3 = h3
      lms.w0 = w0
      lms.w1 = w1
      lms.w2 = w2
      lms.w3 = w3
    }
    sample_index = sample_index + QOA_SLICE_LEN
  }
}

///|
/// Decode a single QOA frame located at `offset` in `data`.
/// Returns `(interleaved_pcm_samples, frame_info, next_byte_offset)`.
pub fn decode_frame_at(
  data : Bytes,
  offset : Int32,
  expected_channels~ : Int32? = None,
  expected_samplerate~ : Int32? = None,
) -> Result[(Array[Int32], QoaFrameInfo, Int32), QoaError] {
  let (info_preview, _, _) = match
    parse_frame_header_and_lms(
      data, offset, 0, expected_channels, expected_samplerate,
    ) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let out = Array::make(info_preview.samples * info_preview.channels, 0)
  match
    decode_frame_into(
      data, offset, 0, expected_channels, expected_samplerate, out, 0,
    ) {
    Ok((info, next_offset)) => Ok((out, info, next_offset))
    Err(e) => Err(e)
  }
}

///|
/// Inspect an entire QOA bitstream without allocating the PCM output buffer,
/// validating every frame header, frame size, LMS state, and total sample count.
pub fn inspect_qoa(data : Bytes) -> Result[QoaFileInfo, QoaError] {
  let desc = match decode_header(data) {
    Ok(d) => d
    Err(e) => return Err(e)
  }
  let is_streaming = desc.samples == 0
  let frames : Array[QoaFrameInfo] = []
  let mut offset = QOA_HEADER_SIZE
  let mut frame_index = 0
  let mut total_samples = 0
  let mut total_slices = 0

  while offset < data.length() {
    let exp_ch : Int32? = if is_streaming { None } else { Some(desc.channels) }
    let exp_sr : Int32? = if is_streaming {
      None
    } else {
      Some(desc.samplerate)
    }
    let (info, _, next_offset) = match
      parse_frame_header_and_lms(data, offset, frame_index, exp_ch, exp_sr) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    if !is_streaming &&
      next_offset < data.length() &&
      info.samples != QOA_FRAME_LEN {
      return Err(
        FrameHeaderMismatch(
          offset,
          "non-final static frame must contain exactly 5120 samples, found " +
          info.samples.to_string(),
        ),
      )
    }
    frames.push(info)
    total_samples = total_samples + info.samples
    total_slices = total_slices + info.slices
    offset = next_offset
    frame_index = frame_index + 1
  }

  if frames.length() == 0 {
    return Err(InvalidSampleCount(QOA_HEADER_SIZE, 0))
  }
  if !is_streaming && total_samples != desc.samples {
    return Err(
      FrameHeaderMismatch(
        4,
        "header declared " +
        desc.samples.to_string() +
        " samples per channel, but frames contain " +
        total_samples.to_string(),
      ),
    )
  }

  let effective_samples = if is_streaming {
    total_samples
  } else {
    desc.samples
  }
  let effective_desc : QoaDesc = {
    channels: desc.channels,
    samplerate: desc.samplerate,
    samples: effective_samples,
  }
  // Sum exact per-frame duration and channel-samples so variable-format streaming files
  // report exact duration_sec, bitrate_bps, and bits_per_sample
  let mut duration_sec = 0.0
  let mut total_channel_samples = 0.0
  for f in frames {
    duration_sec = duration_sec +
      f.samples.to_double() / f.samplerate.to_double()
    total_channel_samples = total_channel_samples +
      f.samples.to_double() * f.channels.to_double()
  }
  let bits = data.length().to_double() * 8.0
  let bitrate_bps = if duration_sec > 0.0 { bits / duration_sec } else { 0.0 }
  let bits_per_sample = if total_channel_samples > 0.0 {
    bits / total_channel_samples
  } else {
    0.0
  }

  Ok({
    desc: effective_desc,
    is_streaming,
    file_size: data.length(),
    total_frames: frames.length(),
    total_slices,
    bitrate_bps,
    bits_per_sample,
    duration_sec,
    frames,
  })
}

///|
/// Decode a complete QOA bitstream (static or constant-format streaming) into
/// interleaved 16-bit signed `PcmAudio`, bit-exact with `phoboslab/qoa` (`qoa_decode`).
pub fn decode_qoa(data : Bytes) -> Result[PcmAudio, QoaError] {
  let info = match inspect_qoa(data) {
    Ok(i) => i
    Err(e) => return Err(e)
  }
  let channels = info.desc.channels
  let samplerate = info.desc.samplerate
  // Ensure uniform format when assembling a single PcmAudio buffer from a streaming file
  for frame in info.frames {
    if frame.channels != channels || frame.samplerate != samplerate {
      return Err(
        FrameHeaderMismatch(
          frame.byte_offset,
          "streaming file changes channels/samplerate mid-stream; use QoaStreamDecoder",
        ),
      )
    }
  }
  let total_samples = info.desc.samples
  let pcm = Array::make(total_samples * channels, 0)
  let mut sample_cursor = 0
  for i in 0..<info.frames.length() {
    let f = info.frames[i]
    let mut p = f.byte_offset + 8
    let lms_states : Array[QoaLms] = Array(capacity=channels)
    for _ in 0..<channels {
      let h_word = read_u64_be(data, p)
      let w_word = read_u64_be(data, p + 8)
      p = p + 16
      lms_states.push(QoaLms::unpack_u64(h_word, w_word))
    }
    let samples = f.samples
    let base_pcm = sample_cursor * channels
    let mut sample_index = 0
    while sample_index < samples {
      let slice_end_sample = if sample_index + QOA_SLICE_LEN < samples {
        sample_index + QOA_SLICE_LEN
      } else {
        samples
      }
      for c in 0..<channels {
        let mut s_hi : UInt32 = (data[p].to_int().reinterpret_as_uint() << 24) |
          (data[p + 1].to_int().reinterpret_as_uint() << 16) |
          (data[p + 2].to_int().reinterpret_as_uint() << 8) |
          data[p + 3].to_int().reinterpret_as_uint()
        let mut s_lo : UInt32 = (
            data[p + 4].to_int().reinterpret_as_uint() << 24
          ) |
          (data[p + 5].to_int().reinterpret_as_uint() << 16) |
          (data[p + 6].to_int().reinterpret_as_uint() << 8) |
          data[p + 7].to_int().reinterpret_as_uint()
        p = p + 8
        let scalefactor = ((s_hi >> 28) & 0xFU).reinterpret_as_int()
        s_hi = (s_hi << 4) | (s_lo >> 28)
        s_lo = s_lo << 4
        let deq_row = qoa_dequant_tab[scalefactor]

        let lms = lms_states[c]
        let mut h0 = lms.h0
        let mut h1 = lms.h1
        let mut h2 = lms.h2
        let mut h3 = lms.h3
        let mut w0 = lms.w0
        let mut w1 = lms.w1
        let mut w2 = lms.w2
        let mut w3 = lms.w3

        let mut si = base_pcm + sample_index * channels + c
        let slice_end = base_pcm + slice_end_sample * channels + c
        while si < slice_end {
          let predicted = (w0 * h0 + w1 * h1 + w2 * h2 + w3 * h3) >> 13
          let quantized = ((s_hi >> 29) & 0x7U).reinterpret_as_int()
          let dequantized = deq_row[quantized]
          let sum = predicted + dequantized
          let reconstructed = if sum < -32768 {
            -32768
          } else if sum > 32767 {
            32767
          } else {
            sum
          }
          pcm[si] = reconstructed
          s_hi = (s_hi << 3) | (s_lo >> 29)
          s_lo = s_lo << 3

          let delta = dequantized >> 4
          w0 = w0 + (if h0 < 0 { -delta } else { delta })
          w1 = w1 + (if h1 < 0 { -delta } else { delta })
          w2 = w2 + (if h2 < 0 { -delta } else { delta })
          w3 = w3 + (if h3 < 0 { -delta } else { delta })
          h0 = h1
          h1 = h2
          h2 = h3
          h3 = reconstructed
          si = si + channels
        }

        lms.h0 = h0
        lms.h1 = h1
        lms.h2 = h2
        lms.h3 = h3
        lms.w0 = w0
        lms.w1 = w1
        lms.w2 = w2
        lms.w3 = w3
      }
      sample_index = sample_index + QOA_SLICE_LEN
    }
    sample_cursor = sample_cursor + samples
  }
  Ok({ channels, samplerate, samples: pcm, })
}
