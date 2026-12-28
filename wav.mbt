///|
/// Read an unsigned 16-bit little-endian integer from `bytes` at `offset`.
fn read_u16_le(bytes : Bytes, offset : Int32) -> Int32 {
  bytes[offset].to_int() | (bytes[offset + 1].to_int() << 8)
}

///|
/// Read an unsigned 32-bit little-endian integer from `bytes` at `offset`.
fn read_u32_le(bytes : Bytes, offset : Int32) -> UInt32 {
  bytes[offset].to_int().reinterpret_as_uint() |
  (bytes[offset + 1].to_int().reinterpret_as_uint() << 8) |
  (bytes[offset + 2].to_int().reinterpret_as_uint() << 16) |
  (bytes[offset + 3].to_int().reinterpret_as_uint() << 24)
}

///|
/// Write an unsigned 16-bit little-endian integer into `buf` at `offset`.
fn write_u16_le(buf : FixedArray[Byte], offset : Int32, v : Int32) -> Unit {
  buf[offset] = (v & 0xFF).to_byte()
  buf[offset + 1] = ((v >> 8) & 0xFF).to_byte()
}

///|
/// Write an unsigned 32-bit little-endian integer into `buf` at `offset`.
fn write_u32_le(buf : FixedArray[Byte], offset : Int32, v : UInt32) -> Unit {
  buf[offset] = (v & 0xFFU).to_byte()
  buf[offset + 1] = ((v >> 8) & 0xFFU).to_byte()
  buf[offset + 2] = ((v >> 16) & 0xFFU).to_byte()
  buf[offset + 3] = ((v >> 24) & 0xFFU).to_byte()
}

///|
/// Compare 4 ASCII bytes starting at `offset` against `(a, b, c, d)`.
fn match_fourcc(
  bytes : Bytes,
  offset : Int32,
  a : Byte,
  b : Byte,
  c : Byte,
  d : Byte,
) -> Bool {
  bytes[offset] == a &&
  bytes[offset + 1] == b &&
  bytes[offset + 2] == c &&
  bytes[offset + 3] == d
}

///|
/// Standard Microsoft `KSDATAFORMAT_SUBTYPE_PCM` 16-byte GUID used by `WAVE_FORMAT_EXTENSIBLE`
/// (`00000001-0000-0010-8000-00aa00389b71` in mixed-endian RFC 4122 / WAVE binary layout).
let wav_subformat_pcm_guid : FixedArray[Byte] = [
  b'\x01', b'\x00', b'\x00', b'\x00', b'\x00', b'\x00', b'\x10', b'\x00', b'\x80',
  b'\x00', b'\x00', b'\xAA', b'\x00', b'\x38', b'\x9B', b'\x71',
]

///|
fn default_wav_channel_mask(channels : Int32) -> UInt32 {
  match channels {
    1 => 0x00000004U // FC
    2 => 0x00000003U // FL | FR
    3 => 0x00000007U // FL | FR | FC
    4 => 0x00000033U // FL | FR | BL | BR (quad)
    5 => 0x00000037U // FL | FR | FC | BL | BR
    6 => 0x0000003FU // 5.1 surround
    7 => 0x0000013FU // 6.1 surround
    8 => 0x0000063FU // 7.1 surround
    _ => 0U
  }
}

///|
fn match_pcm_subformat_guid(bytes : Bytes, offset : Int32) -> Bool {
  for i in 0..<16 {
    if bytes[offset + i] != wav_subformat_pcm_guid[i] {
      return false
    }
  }
  true
}

///|
/// Encode a validated 16-bit signed interleaved `PcmAudio` buffer into a canonical
/// 44-byte-header RIFF/WAVE PCM 16-bit little-endian byte stream (`wFormatTag = 1`).
pub fn encode_wav(audio : PcmAudio) -> Result[Bytes, QoaError] {
  match audio.validate() {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let data_bytes = audio.samples.length() * 2
  let total_bytes = 44 + data_bytes
  let riff_chunk_size = (36 + data_bytes).reinterpret_as_uint()
  let byte_rate = (audio.samplerate.to_int64() * audio.channels.to_int64() * 2L).to_uint()
  let block_align = audio.channels * 2

  let buf : FixedArray[Byte] = FixedArray::make(total_bytes, b'\x00')
  // "RIFF"
  buf[0] = b'R'
  buf[1] = b'I'
  buf[2] = b'F'
  buf[3] = b'F'
  write_u32_le(buf, 4, riff_chunk_size)
  // "WAVE"
  buf[8] = b'W'
  buf[9] = b'A'
  buf[10] = b'V'
  buf[11] = b'E'
  // "fmt "
  buf[12] = b'f'
  buf[13] = b'm'
  buf[14] = b't'
  buf[15] = b' '
  write_u32_le(buf, 16, 16U)
  write_u16_le(buf, 20, 1) // PCM format tag = 1
  write_u16_le(buf, 22, audio.channels)
  write_u32_le(buf, 24, audio.samplerate.reinterpret_as_uint())
  write_u32_le(buf, 28, byte_rate)
  write_u16_le(buf, 32, block_align)
  write_u16_le(buf, 34, 16) // 16 bits per sample
  // "data"
  buf[36] = b'd'
  buf[37] = b'a'
  buf[38] = b't'
  buf[39] = b'a'
  write_u32_le(buf, 40, data_bytes.reinterpret_as_uint())

  let mut p = 44
  for s in audio.samples {
    let u = s & 0xFFFF
    buf[p] = (u & 0xFF).to_byte()
    buf[p + 1] = ((u >> 8) & 0xFF).to_byte()
    p = p + 2
  }
  Ok(Bytes::makei(total_bytes, fn(i) { buf[i] }))
}

///|
/// Encode a validated 16-bit signed interleaved `PcmAudio` buffer using Microsoft's
/// `WAVE_FORMAT_EXTENSIBLE` (`wFormatTag = 0xFFFE`, 40-byte `fmt ` chunk with
/// `KSDATAFORMAT_SUBTYPE_PCM`), the standard container format for multi-channel
/// (3ch–8ch surround, e.g. 5.1 / 7.1) WAV interchange with FFmpeg, SoX, and DAWs.
pub fn encode_wav_extensible(
  audio : PcmAudio,
  channel_mask~ : UInt32? = None,
) -> Result[Bytes, QoaError] {
  match audio.validate() {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  let data_bytes = audio.samples.length() * 2
  let total_bytes = 68 + data_bytes
  let riff_chunk_size = (60 + data_bytes).reinterpret_as_uint()
  let byte_rate = (audio.samplerate.to_int64() * audio.channels.to_int64() * 2L).to_uint()
  let block_align = audio.channels * 2
  let mask = match channel_mask {
    Some(m) => m
    None => default_wav_channel_mask(audio.channels)
  }

  let buf : FixedArray[Byte] = FixedArray::make(total_bytes, b'\x00')
  // "RIFF"
  buf[0] = b'R'
  buf[1] = b'I'
  buf[2] = b'F'
  buf[3] = b'F'
  write_u32_le(buf, 4, riff_chunk_size)
  // "WAVE"
  buf[8] = b'W'
  buf[9] = b'A'
  buf[10] = b'V'
  buf[11] = b'E'
  // "fmt " (40 bytes)
  buf[12] = b'f'
  buf[13] = b'm'
  buf[14] = b't'
  buf[15] = b' '
  write_u32_le(buf, 16, 40U)
  write_u16_le(buf, 20, 0xFFFE) // WAVE_FORMAT_EXTENSIBLE
  write_u16_le(buf, 22, audio.channels)
  write_u32_le(buf, 24, audio.samplerate.reinterpret_as_uint())
  write_u32_le(buf, 28, byte_rate)
  write_u16_le(buf, 32, block_align)
  write_u16_le(buf, 34, 16) // wBitsPerSample
  write_u16_le(buf, 36, 22) // cbSize
  write_u16_le(buf, 38, 16) // wValidBitsPerSample
  write_u32_le(buf, 40, mask) // dwChannelMask
  for i in 0..<16 {
    buf[44 + i] = wav_subformat_pcm_guid[i]
  }
  // "data"
  buf[60] = b'd'
  buf[61] = b'a'
  buf[62] = b't'
  buf[63] = b'a'
  write_u32_le(buf, 64, data_bytes.reinterpret_as_uint())

  let mut p = 68
  for s in audio.samples {
    let u = s & 0xFFFF
    buf[p] = (u & 0xFF).to_byte()
    buf[p + 1] = ((u >> 8) & 0xFF).to_byte()
    p = p + 2
  }
  Ok(Bytes::makei(total_bytes, fn(i) { buf[i] }))
}

///|
/// Decode a RIFF/WAVE 16-bit signed little-endian linear PCM byte stream into `PcmAudio`.
/// Supports both classic `WAVE_FORMAT_PCM` (`wFormatTag = 1`) and multi-channel
/// `WAVE_FORMAT_EXTENSIBLE` (`wFormatTag = 0xFFFE` with `KSDATAFORMAT_SUBTYPE_PCM`
/// and 16 valid bits per sample, as written by FFmpeg/Windows/DAWs for 5.1/7.1 surround).
/// Automatically skips non-`fmt ` / non-`data` metadata chunks (`LIST`, `INFO`, `JUNK`,
/// `bext`, `fact`, `cue `, etc.) while enforcing RIFF even-byte word alignment and
/// fail-closed rejection of non-PCM, non-16-bit, corrupt `byte_rate`, or duplicate chunks.
pub fn decode_wav(data : Bytes) -> Result[PcmAudio, QoaError] {
  if data.length() < 12 {
    return Err(
      InvalidWavFormat(
        0,
        "WAV input too short (" +
        data.length().to_string() +
        " bytes, need >= 12)",
      ),
    )
  }
  if !match_fourcc(data, 0, b'R', b'I', b'F', b'F') {
    return Err(InvalidWavFormat(0, "missing RIFF magic header"))
  }
  if !match_fourcc(data, 8, b'W', b'A', b'V', b'E') {
    return Err(InvalidWavFormat(8, "missing WAVE format identifier"))
  }
  let riff_size_u = read_u32_le(data, 4)
  if riff_size_u < 4U {
    return Err(
      InvalidWavFormat(
        4,
        "invalid RIFF container size " +
        riff_size_u.to_string() +
        " (must be >= 4)",
      ),
    )
  }
  let riff_end_i64 = 8L + riff_size_u.to_int64()
  if riff_end_i64 > data.length().to_int64() {
    return Err(
      InvalidWavFormat(
        4,
        "truncated RIFF container: declared " +
        riff_end_i64.to_string() +
        " bytes, available " +
        data.length().to_string(),
      ),
    )
  }
  let riff_end = riff_end_i64.to_int()

  let mut found_fmt = false
  let mut found_data = false
  let mut channels = 0
  let mut samplerate = 0
  let mut bits_per_sample = 0
  let mut block_align = 0
  let mut data_offset = 0
  let mut data_size = 0

  let mut offset = 12
  while offset + 8 <= riff_end {
    let chunk_size_u = read_u32_le(data, offset + 4)
    let payload_start = offset + 8
    let payload_end_i64 = payload_start.to_int64() + chunk_size_u.to_int64()
    if payload_end_i64 > riff_end.to_int64() {
      return Err(
        InvalidWavFormat(offset, "WAV chunk extends past end of RIFF container"),
      )
    }
    let chunk_size = chunk_size_u.reinterpret_as_int()

    if match_fourcc(data, offset, b'f', b'm', b't', b' ') {
      if found_fmt {
        return Err(InvalidWavFormat(offset, "duplicate 'fmt ' chunk in WAV"))
      }
      if chunk_size < 16 {
        return Err(
          InvalidWavFormat(
            offset,
            "fmt chunk too small (" +
            chunk_size.to_string() +
            " bytes, need >= 16)",
          ),
        )
      }
      let audio_format = read_u16_le(data, payload_start)
      if audio_format != 1 && audio_format != 0xFFFE {
        return Err(
          InvalidWavFormat(
            payload_start,
            "unsupported WAV audio format tag " +
            audio_format.to_string() +
            " (only PCM tag 1 or WAVE_FORMAT_EXTENSIBLE 0xFFFE PCM is supported)",
          ),
        )
      }
      channels = read_u16_le(data, payload_start + 2)
      let sr_u = read_u32_le(data, payload_start + 4)
      let byte_rate_u = read_u32_le(data, payload_start + 8)
      block_align = read_u16_le(data, payload_start + 12)
      bits_per_sample = read_u16_le(data, payload_start + 14)

      if channels < 1 || channels > QOA_MAX_CHANNELS {
        return Err(InvalidChannels(payload_start + 2, channels))
      }
      if sr_u == 0U || sr_u > QOA_MAX_SAMPLERATE.reinterpret_as_uint() {
        return Err(
          InvalidSampleRate(payload_start + 4, sr_u.reinterpret_as_int()),
        )
      }
      samplerate = sr_u.reinterpret_as_int()
      if bits_per_sample != 16 {
        return Err(
          InvalidWavFormat(
            payload_start + 14,
            "unsupported WAV bit depth " +
            bits_per_sample.to_string() +
            " (only 16-bit PCM is supported)",
          ),
        )
      }
      if block_align != channels * 2 {
        return Err(
          InvalidWavFormat(
            payload_start + 12,
            "invalid WAV block_align " +
            block_align.to_string() +
            " (expected " +
            (channels * 2).to_string() +
            ")",
          ),
        )
      }
      let expected_byte_rate = (samplerate.to_int64() * block_align.to_int64()).to_uint()
      if byte_rate_u != expected_byte_rate {
        return Err(
          InvalidWavFormat(
            payload_start + 8,
            "invalid WAV byte_rate " +
            byte_rate_u.to_string() +
            " (expected " +
            expected_byte_rate.to_string() +
            ")",
          ),
        )
      }

      if audio_format == 0xFFFE {
        if chunk_size < 40 {
          return Err(
            InvalidWavFormat(
              offset,
              "WAVE_FORMAT_EXTENSIBLE fmt chunk too small (" +
              chunk_size.to_string() +
              " bytes, need >= 40)",
            ),
          )
        }
        let cb_size = read_u16_le(data, payload_start + 16)
        if cb_size < 22 || 18 + cb_size > chunk_size {
          return Err(
            InvalidWavFormat(
              payload_start + 16,
              "invalid WAVE_FORMAT_EXTENSIBLE cbSize " + cb_size.to_string(),
            ),
          )
        }
        let valid_bits = read_u16_le(data, payload_start + 18)
        if valid_bits != 0 && valid_bits != 16 {
          return Err(
            InvalidWavFormat(
              payload_start + 18,
              "unsupported WAVE_FORMAT_EXTENSIBLE wValidBitsPerSample " +
              valid_bits.to_string() +
              " (only 16-bit PCM is supported)",
            ),
          )
        }
        if !match_pcm_subformat_guid(data, payload_start + 24) {
          return Err(
            InvalidWavFormat(
              payload_start + 24,
              "unsupported WAVE_FORMAT_EXTENSIBLE SubFormat GUID (only KSDATAFORMAT_SUBTYPE_PCM is supported)",
            ),
          )
        }
      } else if chunk_size >= 18 {
        let cb_size = read_u16_le(data, payload_start + 16)
        if cb_size != 0 {
          return Err(
            InvalidWavFormat(
              payload_start + 16,
              "unsupported non-zero cbSize " +
              cb_size.to_string() +
              " in PCM fmt chunk",
            ),
          )
        }
      }
      found_fmt = true
    } else if match_fourcc(data, offset, b'd', b'a', b't', b'a') {
      if found_data {
        return Err(InvalidWavFormat(offset, "duplicate 'data' chunk in WAV"))
      }
      found_data = true
      data_offset = payload_start
      data_size = chunk_size
    }

    // Advance past payload plus RIFF even-byte padding if chunk_size is odd
    let pad = chunk_size & 1
    let next_i64 = payload_end_i64 + pad.to_int64()
    if next_i64 > riff_end.to_int64() {
      offset = riff_end
    } else {
      offset = next_i64.to_int()
    }
  }

  if !found_fmt {
    return Err(InvalidWavFormat(12, "WAV missing required 'fmt ' chunk"))
  }
  if !found_data {
    return Err(InvalidWavFormat(12, "WAV missing required 'data' chunk"))
  }
  if data_size == 0 {
    return Err(InvalidSampleCount(data_offset, 0))
  }
  let frame_bytes = channels * 2
  if data_size % frame_bytes != 0 {
    return Err(
      InvalidWavFormat(
        data_offset,
        "WAV data chunk length (" +
        data_size.to_string() +
        " bytes) is not aligned to " +
        frame_bytes.to_string() +
        "-byte sample frames",
      ),
    )
  }

  let total_samples = data_size / 2
  let samples = Array::make(total_samples, 0)
  for i in 0..<total_samples {
    let u = read_u16_le(data, data_offset + i * 2)
    samples[i] = sign_extend_i16(u)
  }
  Ok({ channels, samplerate, samples, })
}
