///|
/// Concatenate an array of `Bytes` buffers into a single contiguous `Bytes` buffer.
pub fn concat_bytes(chunks : Array[Bytes]) -> Bytes {
  let mut total = 0
  for c in chunks {
    total = total + c.length()
  }
  let buf : FixedArray[Byte] = FixedArray::make(total, b'\x00')
  let mut offset = 0
  for c in chunks {
    for i in 0..<c.length() {
      buf[offset + i] = c[i]
    }
    offset = offset + c.length()
  }
  Bytes::makei(total, fn(i) { buf[i] })
}

///|
/// Incremental frame-by-frame QOA stream encoder preserving Sign-Sign LMS state across frames.
/// Supports arbitrary chunk sizes via `push_samples` + `flush`, or explicit per-frame encoding
/// via `encode_frame`. Output bytes are 100% bit-identical to single-shot `encode_pcm`.
pub struct QoaStreamEncoder {
  channels : Int32
  samplerate : Int32
  declared_total_samples : Int32
  lms_states : Array[QoaLms]
  pending : Array[Int32]
  mut encoded_samples_count : Int32
  mut encoded_frames_count : Int32
  mut encoded_sq_error : Int64
}

///|
/// Create a new streaming QOA encoder for `channels` (`1..=8`) and `samplerate` (`1..=16777215`).
/// Leave `total_samples=0` for QOA streaming mode, or provide the known final sample count per channel.
pub fn QoaStreamEncoder::new(
  channels : Int32,
  samplerate : Int32,
  total_samples~ : Int32 = 0,
) -> Result[QoaStreamEncoder, QoaError] {
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  if total_samples < 0 {
    return Err(InvalidSampleCount(0, total_samples))
  }
  let lms_states = Array::makei(channels, fn(_) { QoaLms::new_default() })
  Ok({
    channels,
    samplerate,
    declared_total_samples: total_samples,
    lms_states,
    pending: [],
    encoded_samples_count: 0,
    encoded_frames_count: 0,
    encoded_sq_error: 0L,
  })
}

///|
/// Return the initial 8-byte QOA file header using the `total_samples` passed at construction
/// (`0` indicates QOA streaming mode).
pub fn QoaStreamEncoder::header_bytes(self : QoaStreamEncoder) -> Bytes {
  encode_header(self.declared_total_samples.reinterpret_as_uint())
}

///|
/// Return an updated 8-byte QOA file header stamped with the actual total samples per channel
/// encoded so far (useful for patching the header of a seekable output file after `flush`).
pub fn QoaStreamEncoder::finalize_header(self : QoaStreamEncoder) -> Bytes {
  encode_header(self.encoded_samples_count.reinterpret_as_uint())
}

///|
/// Number of samples per channel already emitted into encoded frames.
pub fn QoaStreamEncoder::encoded_samples(self : QoaStreamEncoder) -> Int32 {
  self.encoded_samples_count
}

///|
/// Number of encoded QOA frames emitted so far.
pub fn QoaStreamEncoder::encoded_frames(self : QoaStreamEncoder) -> Int32 {
  self.encoded_frames_count
}

///|
/// Cumulative integer squared error across all samples emitted into frames so far.
pub fn QoaStreamEncoder::encoded_squared_error(
  self : QoaStreamEncoder,
) -> Int64 {
  self.encoded_sq_error
}

///|
/// Number of buffered (unflushed) samples per channel currently held in the streaming queue.
pub fn QoaStreamEncoder::pending_samples(self : QoaStreamEncoder) -> Int32 {
  self.pending.length() / self.channels
}

///|
/// Inspect a cloned snapshot of the current Sign-Sign LMS state for `channel`.
pub fn QoaStreamEncoder::lms_state(
  self : QoaStreamEncoder,
  channel : Int32,
) -> Result[QoaLms, QoaError] {
  if channel < 0 || channel >= self.channels {
    return Err(
      InvalidParameter(
        "channel index " +
        channel.to_string() +
        " out of range 0..<" +
        self.channels.to_string(),
      ),
    )
  }
  Ok(self.lms_states[channel].clone())
}

///|
/// Encode a single explicit QOA frame containing `1..=5120` samples per channel
/// (length of `interleaved_pcm` must be `frame_len * channels`).
pub fn QoaStreamEncoder::encode_frame(
  self : QoaStreamEncoder,
  interleaved_pcm : Array[Int32],
) -> Result[Bytes, QoaError] {
  if self.pending.length() > 0 {
    return Err(
      InvalidParameter(
        "cannot call encode_frame while buffered push_samples data is pending; call flush first",
      ),
    )
  }
  if interleaved_pcm.length() == 0 {
    return Err(InvalidSampleCount(0, 0))
  }
  if interleaved_pcm.length() % self.channels != 0 {
    let expected = (interleaved_pcm.length() / self.channels + 1) *
      self.channels
    return Err(SampleBufferLengthMismatch(expected, interleaved_pcm.length()))
  }
  let frame_len = interleaved_pcm.length() / self.channels
  if frame_len > QOA_FRAME_LEN {
    return Err(InvalidSampleCount(0, frame_len))
  }
  for i in 0..<interleaved_pcm.length() {
    let s = interleaved_pcm[i]
    if s < -32768 || s > 32767 {
      return Err(SampleOutOfRange(i, s))
    }
  }
  let slices = (frame_len + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN
  let frame_size = qoa_frame_size(self.channels, slices)
  let buf : FixedArray[Byte] = FixedArray::make(frame_size, b'\x00')
  let (written, frame_err) = encode_frame_into(
    interleaved_pcm,
    0,
    frame_len,
    self.channels,
    self.samplerate,
    self.lms_states,
    buf,
    0,
  )
  self.encoded_samples_count = self.encoded_samples_count + frame_len
  self.encoded_frames_count = self.encoded_frames_count + 1
  self.encoded_sq_error = self.encoded_sq_error + frame_err
  Ok(Bytes::makei(written, fn(i) { buf[i] }))
}

///|
/// Push an arbitrary-length interleaved PCM chunk into the stream encoder, emitting zero or more
/// complete 5120-sample QOA frames immediately and buffering any remainder until more samples arrive
/// or `flush()` is called.
pub fn QoaStreamEncoder::push_samples(
  self : QoaStreamEncoder,
  interleaved_pcm : Array[Int32],
) -> Result[Array[Bytes], QoaError] {
  if interleaved_pcm.length() == 0 {
    return Ok([])
  }
  if interleaved_pcm.length() % self.channels != 0 {
    let expected = (interleaved_pcm.length() / self.channels + 1) *
      self.channels
    return Err(SampleBufferLengthMismatch(expected, interleaved_pcm.length()))
  }
  for i in 0..<interleaved_pcm.length() {
    let s = interleaved_pcm[i]
    if s < -32768 || s > 32767 {
      return Err(SampleOutOfRange(i, s))
    }
  }
  for s in interleaved_pcm {
    self.pending.push(s)
  }

  let frame_elems = QOA_FRAME_LEN * self.channels
  let emitted : Array[Bytes] = []
  let mut consumed_elems = 0
  while self.pending.length() - consumed_elems >= frame_elems {
    let frame_size = qoa_max_frame_size(self.channels)
    let buf : FixedArray[Byte] = FixedArray::make(frame_size, b'\x00')
    let sample_start = consumed_elems / self.channels
    let (written, frame_err) = encode_frame_into(
      self.pending,
      sample_start,
      QOA_FRAME_LEN,
      self.channels,
      self.samplerate,
      self.lms_states,
      buf,
      0,
    )
    emitted.push(Bytes::makei(written, fn(i) { buf[i] }))
    consumed_elems = consumed_elems + frame_elems
    self.encoded_samples_count = self.encoded_samples_count + QOA_FRAME_LEN
    self.encoded_frames_count = self.encoded_frames_count + 1
    self.encoded_sq_error = self.encoded_sq_error + frame_err
  }

  if consumed_elems > 0 {
    let remaining = self.pending.length() - consumed_elems
    for i in 0..<remaining {
      self.pending[i] = self.pending[consumed_elems + i]
    }
    self.pending.truncate(remaining)
  }
  Ok(emitted)
}

///|
/// Flush any remaining buffered samples (`1..=5119` samples per channel) as the final QOA frame.
/// Returns `Ok(None)` if no samples are pending.
pub fn QoaStreamEncoder::flush(
  self : QoaStreamEncoder,
) -> Result[Bytes?, QoaError] {
  if self.pending.length() == 0 {
    return Ok(None)
  }
  let frame_len = self.pending.length() / self.channels
  let slices = (frame_len + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN
  let frame_size = qoa_frame_size(self.channels, slices)
  let buf : FixedArray[Byte] = FixedArray::make(frame_size, b'\x00')
  let (written, frame_err) = encode_frame_into(
    self.pending,
    0,
    frame_len,
    self.channels,
    self.samplerate,
    self.lms_states,
    buf,
    0,
  )
  self.pending.clear()
  self.encoded_samples_count = self.encoded_samples_count + frame_len
  self.encoded_frames_count = self.encoded_frames_count + 1
  self.encoded_sq_error = self.encoded_sq_error + frame_err
  Ok(Some(Bytes::makei(written, fn(i) { buf[i] })))
}

///|
/// Frame-indexed QOA stream decoder supporting sequential frame decoding, frame-level
/// structural integrity inspection, O(1) random-access seek on static streams (and O(log F)
/// seek on indexed streaming files), and bit-exact arbitrary sample-range extraction.
pub struct QoaStreamDecoder {
  data : Bytes
  info : QoaFileInfo
  frame_start_samples : Array[Int32]
  mut cursor_frame : Int32
}

///|
/// Open and validate a QOA bitstream for streaming and random-access decoding.
pub fn QoaStreamDecoder::new(
  data : Bytes,
) -> Result[QoaStreamDecoder, QoaError] {
  let info = match inspect_qoa(data) {
    Ok(i) => i
    Err(e) => return Err(e)
  }
  let starts : Array[Int32] = Array(capacity=info.frames.length())
  let mut acc = 0
  for f in info.frames {
    starts.push(acc)
    acc = acc + f.samples
  }
  Ok({ data, info, frame_start_samples: starts, cursor_frame: 0, })
}

///|
/// Return complete structural metadata for the opened QOA stream.
pub fn QoaStreamDecoder::file_info(self : QoaStreamDecoder) -> QoaFileInfo {
  self.info
}

///|
/// Return the stream descriptor (`channels`, `samplerate`, `samples`).
pub fn QoaStreamDecoder::desc(self : QoaStreamDecoder) -> QoaDesc {
  self.info.desc
}

///|
/// Whether the opened bitstream had a streaming file header (`samples == 0`).
pub fn QoaStreamDecoder::is_streaming(self : QoaStreamDecoder) -> Bool {
  self.info.is_streaming
}

///|
/// Total number of validated frames in the stream.
pub fn QoaStreamDecoder::frame_count(self : QoaStreamDecoder) -> Int32 {
  self.info.frames.length()
}

///|
/// Current zero-based frame cursor (`0..=frame_count()`).
pub fn QoaStreamDecoder::current_frame_index(self : QoaStreamDecoder) -> Int32 {
  self.cursor_frame
}

///|
/// Current sample-per-channel position at the start of the frame cursor.
pub fn QoaStreamDecoder::current_sample_index(self : QoaStreamDecoder) -> Int32 {
  if self.cursor_frame >= self.frame_start_samples.length() {
    self.info.desc.samples
  } else {
    self.frame_start_samples[self.cursor_frame]
  }
}

///|
/// Return `true` when all frames have been consumed.
pub fn QoaStreamDecoder::is_eof(self : QoaStreamDecoder) -> Bool {
  self.cursor_frame >= self.info.frames.length()
}

///|
/// Return metadata for a specific frame index.
pub fn QoaStreamDecoder::frame_info(
  self : QoaStreamDecoder,
  frame_index : Int32,
) -> Result[QoaFrameInfo, QoaError] {
  if frame_index < 0 || frame_index >= self.info.frames.length() {
    return Err(InvalidSeekTarget(frame_index, self.info.frames.length()))
  }
  Ok(self.info.frames[frame_index])
}

///|
/// Decode an arbitrary frame by index without modifying the sequential frame cursor.
/// Because every QOA frame embeds its starting LMS state, any frame decodes independently.
pub fn QoaStreamDecoder::decode_frame_by_index(
  self : QoaStreamDecoder,
  frame_index : Int32,
) -> Result[(Array[Int32], QoaFrameInfo), QoaError] {
  if frame_index < 0 || frame_index >= self.info.frames.length() {
    return Err(InvalidSeekTarget(frame_index, self.info.frames.length()))
  }
  let f = self.info.frames[frame_index]
  let out = Array::make(f.samples * f.channels, 0)
  let exp_ch : Int32? = if self.info.is_streaming {
    None
  } else {
    Some(self.info.desc.channels)
  }
  let exp_sr : Int32? = if self.info.is_streaming {
    None
  } else {
    Some(self.info.desc.samplerate)
  }
  match
    decode_frame_into(
      self.data,
      f.byte_offset,
      frame_index,
      exp_ch,
      exp_sr,
      out,
      0,
    ) {
    Ok((info, _)) => Ok((out, info))
    Err(e) => Err(e)
  }
}

///|
/// Decode the next frame at the current cursor and advance the cursor by 1.
/// Returns `Ok(None)` at end of stream.
pub fn QoaStreamDecoder::decode_next_frame(
  self : QoaStreamDecoder,
) -> Result[(Array[Int32], QoaFrameInfo)?, QoaError] {
  if self.cursor_frame >= self.info.frames.length() {
    return Ok(None)
  }
  match self.decode_frame_by_index(self.cursor_frame) {
    Ok(res) => {
      self.cursor_frame = self.cursor_frame + 1
      Ok(Some(res))
    }
    Err(e) => Err(e)
  }
}

///|
/// Position the frame cursor directly at `frame_index` (`0..=frame_count()`).
pub fn QoaStreamDecoder::seek_frame(
  self : QoaStreamDecoder,
  frame_index : Int32,
) -> Result[Unit, QoaError] {
  if frame_index < 0 || frame_index > self.info.frames.length() {
    return Err(InvalidSeekTarget(frame_index, self.info.frames.length()))
  }
  self.cursor_frame = frame_index
  Ok(())
}

///|
/// Seek to the frame containing `sample_index` (`0 <= sample_index < total_samples`)
/// and return the sample offset within that frame.
/// Static QOA files use O(1) arithmetic indexing (`sample_index / 5120`);
/// variable-frame streaming files use O(log F) binary search over indexed frame starts.
pub fn QoaStreamDecoder::seek_sample(
  self : QoaStreamDecoder,
  sample_index : Int32,
) -> Result[Int32, QoaError] {
  let total = self.info.desc.samples
  if sample_index < 0 || sample_index >= total {
    return Err(InvalidSeekTarget(sample_index, total))
  }
  if !self.info.is_streaming {
    let fi = sample_index / QOA_FRAME_LEN
    let in_frame = sample_index % QOA_FRAME_LEN
    self.cursor_frame = fi
    return Ok(in_frame)
  }
  // Binary search over frame_start_samples for variable-size streaming frames
  let mut lo = 0
  let mut hi = self.frame_start_samples.length() - 1
  let mut ans = 0
  while lo <= hi {
    let mid = lo + (hi - lo) / 2
    if self.frame_start_samples[mid] <= sample_index {
      ans = mid
      lo = mid + 1
    } else {
      hi = mid - 1
    }
  }
  self.cursor_frame = ans
  Ok(sample_index - self.frame_start_samples[ans])
}

///|
/// Randomly seek to `start_sample` and decode exactly `sample_count` samples per channel,
/// decoding only the minimal overlapping frames. Guaranteed bit-identical to slicing `decode_qoa`.
pub fn QoaStreamDecoder::decode_range(
  self : QoaStreamDecoder,
  start_sample : Int32,
  sample_count : Int32,
) -> Result[PcmAudio, QoaError] {
  let total = self.info.desc.samples
  if sample_count <= 0 {
    return Err(InvalidSampleCount(0, sample_count))
  }
  // Overflow-safe bounds check (avoids Int32 wraparound on start_sample + sample_count)
  if start_sample < 0 ||
    start_sample >= total ||
    sample_count > total - start_sample {
    let bad_end = if start_sample < 0 {
      start_sample
    } else {
      let end64 = start_sample.to_int64() + sample_count.to_int64() - 1L
      if end64 > 0x7FFFFFFFL {
        0x7FFFFFFF
      } else {
        end64.to_int()
      }
    }
    return Err(InvalidSeekTarget(bad_end, total))
  }
  let mut in_frame_offset = match self.seek_sample(start_sample) {
    Ok(off) => off
    Err(e) => return Err(e)
  }
  // Use the starting frame's channels/samplerate so multi-segment streaming files can
  // extract uniform windows from any segment while still rejecting mid-range changes.
  let first_info = self.info.frames[self.cursor_frame]
  let channels = first_info.channels
  let samplerate = first_info.samplerate
  let out = Array::make(sample_count * channels, 0)
  let mut written_samples = 0

  while written_samples < sample_count {
    if self.cursor_frame >= self.info.frames.length() {
      return Err(
        TruncatedData(self.data.length(), sample_count - written_samples, 0),
      )
    }
    let finfo = self.info.frames[self.cursor_frame]
    self.cursor_frame = self.cursor_frame + 1
    if finfo.channels != channels || finfo.samplerate != samplerate {
      return Err(
        FrameHeaderMismatch(
          finfo.byte_offset,
          "format changed mid-range in streaming QOA file",
        ),
      )
    }
    let avail = finfo.samples - in_frame_offset
    let take = qoa_clamp(sample_count - written_samples, 0, avail)
    decode_frame_window_into(
      self.data,
      finfo.byte_offset,
      finfo.samples,
      channels,
      in_frame_offset,
      take,
      out,
      written_samples,
    )
    written_samples = written_samples + take
    in_frame_offset = 0
  }

  Ok({ channels, samplerate, samples: out, })
}
