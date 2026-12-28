///|
/// Minimum valid QOA file size in bytes (8-byte file header + 8-byte first frame header peek).
pub const QOA_MIN_FILESIZE : Int32 = 16

///|
/// Maximum number of audio channels supported by the QOA reference codec (`1..=8`).
pub const QOA_MAX_CHANNELS : Int32 = 8

///|
/// Maximum sample rate in Hz representable in the 24-bit QOA frame header (`0xFFFFFF`).
pub const QOA_MAX_SAMPLERATE : Int32 = 16777215

///|
/// Number of PCM samples per channel encoded in a single 64-bit QOA slice.
pub const QOA_SLICE_LEN : Int32 = 20

///|
/// Maximum number of slices per channel in a single QOA frame.
pub const QOA_SLICES_PER_FRAME : Int32 = 256

///|
/// Maximum number of PCM samples per channel in a single QOA frame (`256 * 20 = 5120`).
pub const QOA_FRAME_LEN : Int32 = 5120

///|
/// Number of history samples and adaptive weights in the Sign-Sign LMS predictor.
pub const QOA_LMS_LEN : Int32 = 4

///|
/// Big-endian 4-byte QOA file magic (`"qoaf"` = `0x716F6166`).
pub const QOA_MAGIC : UInt32 = 0x716F6166U

///|
/// Size of the QOA file header in bytes.
pub const QOA_HEADER_SIZE : Int32 = 8

///|
/// Structured error diagnostics returned by QOA and WAV codecs with exact byte offsets where applicable.
#derive(Debug, Eq, ToJson)
pub(all) enum QoaError {
  /// File magic bytes did not match `"qoaf"` (`0x716F6166`). Fields: `(byte_offset, found_magic)`.
  InvalidMagic(Int32, UInt32)
  /// Input buffer ended prematurely. Fields: `(byte_offset, expected_bytes, available_bytes)`.
  TruncatedData(Int32, Int32, Int32)
  /// Channel count outside `1..=8`. Fields: `(byte_offset, channels)`.
  InvalidChannels(Int32, Int32)
  /// Sample rate outside `1..=16777215` Hz. Fields: `(byte_offset, samplerate)`.
  InvalidSampleRate(Int32, Int32)
  /// Sample count invalid (e.g. zero samples in static file or frame > 5120). Fields: `(byte_offset, samples)`.
  InvalidSampleCount(Int32, Int32)
  /// Interleaved sample array length does not match `samples_per_channel * channels`. Fields: `(expected, actual)`.
  SampleBufferLengthMismatch(Int32, Int32)
  /// PCM sample value outside signed 16-bit range `[-32768, 32767]`. Fields: `(sample_index, value)`.
  SampleOutOfRange(Int32, Int32)
  /// Frame header disagrees with file stream descriptor or QOA framing rules. Fields: `(byte_offset, detail)`.
  FrameHeaderMismatch(Int32, String)
  /// Declared frame size does not match `8 + 16*channels + 8*slices*channels`. Fields: `(byte_offset, declared_size, expected_size)`.
  InvalidFrameSize(Int32, Int32, Int32)
  /// Random-access seek target out of range. Fields: `(requested_sample, total_samples)`.
  InvalidSeekTarget(Int32, Int32)
  /// Requested operation requires a seekable or non-empty stream. Fields: `(detail)`.
  StreamingNotSeekable(String)
  /// Malformed or unsupported RIFF/WAVE PCM input. Fields: `(byte_offset, detail)`.
  InvalidWavFormat(Int32, String)
  /// Requested synthetic signal benchmark name is not recognized.
  UnknownSignalName(String)
  /// General invalid API parameter.
  InvalidParameter(String)
}

///|
/// Descriptor for a QOA audio stream (`qoa_desc` metadata).
#derive(Debug, Eq, ToJson)
pub(all) struct QoaDesc {
  channels : Int32
  samplerate : Int32
  samples : Int32
}

///|
/// Interleaved 16-bit signed PCM audio buffer (`[-32768, 32767]` per sample).
#derive(Debug, Eq, ToJson)
pub(all) struct PcmAudio {
  channels : Int32
  samplerate : Int32
  samples : Array[Int32]
}

///|
/// Structural metadata and initial LMS filter state for a single QOA frame.
#derive(Debug, Eq, ToJson)
pub(all) struct QoaFrameInfo {
  frame_index : Int32
  byte_offset : Int32
  frame_size : Int32
  channels : Int32
  samplerate : Int32
  samples : Int32
  slices : Int32
  lms_history : Array[Array[Int32]]
  lms_weights : Array[Array[Int32]]
}

///|
/// Complete structural inspection report for a QOA bitstream.
#derive(Debug, Eq, ToJson)
pub(all) struct QoaFileInfo {
  desc : QoaDesc
  is_streaming : Bool
  file_size : Int32
  total_frames : Int32
  total_slices : Int32
  bitrate_bps : Double
  bits_per_sample : Double
  duration_sec : Double
  frames : Array[QoaFrameInfo]
}

///|
/// Compute the exact byte size of a QOA frame for `channels` and `slices` per channel:
/// `8 + 4 * 4 * channels + 8 * slices * channels`.
pub fn qoa_frame_size(channels : Int32, slices : Int32) -> Int32 {
  8 + QOA_LMS_LEN * 4 * channels + 8 * slices * channels
}

///|
/// Compute the maximum byte size of a full 256-slice QOA frame for `channels`.
pub fn qoa_max_frame_size(channels : Int32) -> Int32 {
  qoa_frame_size(channels, QOA_SLICES_PER_FRAME)
}

///|
/// Compute the exact encoded file size in bytes for a static QOA stream with
/// `channels` channels (`1..=8`) and `samples_per_channel` samples per channel.
pub fn qoa_encoded_size(channels : Int32, samples_per_channel : Int32) -> Int32 {
  if channels < 1 || channels > QOA_MAX_CHANNELS || samples_per_channel <= 0 {
    return 0
  }
  let num_frames = (samples_per_channel + QOA_FRAME_LEN - 1) / QOA_FRAME_LEN
  let num_slices = (samples_per_channel + QOA_SLICE_LEN - 1) / QOA_SLICE_LEN
  QOA_HEADER_SIZE +
  num_frames * 8 +
  num_frames * QOA_LMS_LEN * 4 * channels +
  num_slices * 8 * channels
}

///|
/// Construct and validate a `PcmAudio` buffer, ensuring valid channel count (`1..=8`),
/// sample rate (`1..=16777215`), non-empty channel-aligned length, and 16-bit signed bounds.
pub fn PcmAudio::new(
  channels : Int32,
  samplerate : Int32,
  samples : Array[Int32],
) -> Result[PcmAudio, QoaError] {
  let audio : PcmAudio = { channels, samplerate, samples, }
  match audio.validate() {
    Ok(_) => Ok(audio)
    Err(e) => Err(e)
  }
}

///|
/// Validate `PcmAudio` metadata, interleaved length alignment, and 16-bit PCM sample bounds.
pub fn PcmAudio::validate(self : PcmAudio) -> Result[Unit, QoaError] {
  if self.channels < 1 || self.channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, self.channels))
  }
  if self.samplerate < 1 || self.samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, self.samplerate))
  }
  if self.samples.length() == 0 {
    return Err(InvalidSampleCount(0, 0))
  }
  if self.samples.length() % self.channels != 0 {
    let expected = (self.samples.length() / self.channels + 1) * self.channels
    return Err(SampleBufferLengthMismatch(expected, self.samples.length()))
  }
  for i in 0..<self.samples.length() {
    let s = self.samples[i]
    if s < -32768 || s > 32767 {
      return Err(SampleOutOfRange(i, s))
    }
  }
  Ok(())
}

///|
/// Return the number of samples per channel.
pub fn PcmAudio::samples_per_channel(self : PcmAudio) -> Int32 {
  if self.channels <= 0 {
    0
  } else {
    self.samples.length() / self.channels
  }
}

///|
/// Return audio duration in seconds.
pub fn PcmAudio::duration_sec(self : PcmAudio) -> Double {
  if self.samplerate <= 0 {
    0.0
  } else {
    self.samples_per_channel().to_double() / self.samplerate.to_double()
  }
}

///|
/// Return the QOA descriptor (`QoaDesc`) corresponding to this PCM buffer.
pub fn PcmAudio::desc(self : PcmAudio) -> QoaDesc {
  {
    channels: self.channels,
    samplerate: self.samplerate,
    samples: self.samples_per_channel(),
  }
}

///|
/// Extract a single channel's samples as a contiguous array (`0 <= channel < channels`).
pub fn PcmAudio::channel_samples(
  self : PcmAudio,
  channel : Int32,
) -> Result[Array[Int32], QoaError] {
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
  let n = self.samples_per_channel()
  let out = Array::make(n, 0)
  for i in 0..<n {
    out[i] = self.samples[i * self.channels + channel]
  }
  Ok(out)
}

///|
/// Construct a validated `PcmAudio` buffer from raw interleaved signed 16-bit
/// little-endian PCM bytes (`data.length()` must be a positive multiple of `2 * channels`).
pub fn PcmAudio::from_pcm16_le_bytes(
  channels : Int32,
  samplerate : Int32,
  data : Bytes,
) -> Result[PcmAudio, QoaError] {
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  if data.length() == 0 {
    return Err(InvalidSampleCount(0, 0))
  }
  let frame_bytes = channels * 2
  if data.length() % frame_bytes != 0 {
    let expected = (data.length() / frame_bytes + 1) * frame_bytes
    return Err(SampleBufferLengthMismatch(expected, data.length()))
  }
  let total_samples = data.length() / 2
  let samples = Array::make(total_samples, 0)
  for i in 0..<total_samples {
    let u = data[i * 2].to_int() | (data[i * 2 + 1].to_int() << 8)
    samples[i] = sign_extend_i16(u)
  }
  Ok({ channels, samplerate, samples, })
}

///|
/// Serialize this `PcmAudio` buffer as raw interleaved signed 16-bit little-endian PCM bytes.
pub fn PcmAudio::to_pcm16_le_bytes(self : PcmAudio) -> Bytes {
  let n = self.samples.length()
  let buf : FixedArray[Byte] = FixedArray::make(n * 2, b'\x00')
  for i in 0..<n {
    let u = self.samples[i] & 0xFFFF
    buf[i * 2] = (u & 0xFF).to_byte()
    buf[i * 2 + 1] = ((u >> 8) & 0xFF).to_byte()
  }
  Bytes::makei(n * 2, fn(i) { buf[i] })
}

///|
/// Construct a validated `PcmAudio` buffer from planar per-channel sample arrays
/// (e.g. audio engine / DSP channel buffers where `channel_buffers[c][i]` is sample `i` of channel `c`).
pub fn PcmAudio::from_planar(
  samplerate : Int32,
  channel_buffers : Array[Array[Int32]],
) -> Result[PcmAudio, QoaError] {
  let channels = channel_buffers.length()
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  let spc = channel_buffers[0].length()
  if spc == 0 {
    return Err(InvalidSampleCount(0, 0))
  }
  for c in 1..<channels {
    if channel_buffers[c].length() != spc {
      return Err(SampleBufferLengthMismatch(spc, channel_buffers[c].length()))
    }
  }
  let samples = Array::make(spc * channels, 0)
  for i in 0..<spc {
    for c in 0..<channels {
      let s = channel_buffers[c][i]
      if s < -32768 || s > 32767 {
        return Err(SampleOutOfRange(i * channels + c, s))
      }
      samples[i * channels + c] = s
    }
  }
  Ok({ channels, samplerate, samples, })
}

///|
/// Deinterleave this `PcmAudio` buffer into planar per-channel arrays (`Array[Array[Int32]]`).
pub fn PcmAudio::to_planar(self : PcmAudio) -> Array[Array[Int32]] {
  let spc = self.samples_per_channel()
  let ch = self.channels
  Array::makei(ch, fn(c) {
    Array::makei(spc, fn(i) { self.samples[i * ch + c] })
  })
}

///|
/// Construct a validated `PcmAudio` buffer from interleaved normalized floating-point
/// samples in `[-1.0, 1.0]` (Web Audio API / DSP convention), clamping out-of-band magnitudes
/// to `[-32768, 32767]` and rejecting `NaN` or `Infinity` fail-closed.
pub fn PcmAudio::from_normalized_f64(
  channels : Int32,
  samplerate : Int32,
  normalized : Array[Double],
) -> Result[PcmAudio, QoaError] {
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  if normalized.length() == 0 {
    return Err(InvalidSampleCount(0, 0))
  }
  if normalized.length() % channels != 0 {
    let expected = (normalized.length() / channels + 1) * channels
    return Err(SampleBufferLengthMismatch(expected, normalized.length()))
  }
  let samples = Array::make(normalized.length(), 0)
  for i in 0..<normalized.length() {
    let v = normalized[i]
    if v.is_nan() || v.is_inf() {
      return Err(
        InvalidParameter(
          "non-finite floating-point PCM sample at index " + i.to_string(),
        ),
      )
    }
    let scaled = if v <= -1.0 {
      -32768
    } else if v >= 1.0 {
      32767
    } else if v >= 0.0 {
      qoa_clamp_s16((v * 32767.0 + 0.5).to_int())
    } else {
      qoa_clamp_s16((v * 32768.0 - 0.5).to_int())
    }
    samples[i] = scaled
  }
  Ok({ channels, samplerate, samples, })
}

///|
/// Convert interleaved 16-bit signed PCM samples to normalized `[-1.0, 1.0]` floating-point
/// values (`sample / 32768.0` for negative, `sample / 32767.0` for positive) for Web Audio / DSP interop.
pub fn PcmAudio::to_normalized_f64(self : PcmAudio) -> Array[Double] {
  Array::makei(self.samples.length(), fn(i) {
    let s = self.samples[i]
    if s < 0 {
      s.to_double() / 32768.0
    } else {
      s.to_double() / 32767.0
    }
  })
}
