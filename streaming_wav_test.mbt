///|
test "streaming encoder with arbitrary irregular chunk sizes is byte-identical to encode_pcm" {
  let ch = 2
  let sr = 44100
  let total = 11307 // spans 3 frames: 5120 + 5120 + 1067 (54 slices, last slice 7 samples)
  let pcm = Array::makei(total * ch, fn(i) {
    let t = i / ch
    let c = i % ch
    if c == 0 {
      t * 919 % 40000 - 20000
    } else {
      ((t * 547) ^ (t << 2)) % 36000 - 18000
    }
  })
  let audio = @qoa.PcmAudio::new(ch, sr, pcm).unwrap()
  let expected_qoa = @qoa.encode_pcm(audio).unwrap()

  // Feed samples in bizarre prime chunk sizes: 1, 7, 19, 311, 5120, 3000, remaining
  let enc = @qoa.QoaStreamEncoder::new(ch, sr).unwrap()
  let chunk_sizes = [1, 7, 19, 311, 5120, 3000, 10000]
  let chunks : Array[Bytes] = []
  let mut cursor = 0
  let mut ci = 0
  while cursor < total {
    let take = @qoa.qoa_clamp(
      chunk_sizes[ci % chunk_sizes.length()],
      0,
      total - cursor,
    )
    let slice = Array::makei(take * ch, fn(k) { pcm[cursor * ch + k] })
    let emitted = enc.push_samples(slice).unwrap()
    for b in emitted {
      chunks.push(b)
    }
    cursor = cursor + take
    ci = ci + 1
  }
  match enc.flush().unwrap() {
    Some(last_frame) => chunks.push(last_frame)
    None => fail("expected non-empty final partial frame")
  }
  assert_eq(enc.encoded_samples(), total)
  assert_eq(enc.encoded_frames(), 3)
  assert_eq(enc.pending_samples(), 0)

  // Assemble with finalize_header() -> MUST be 100% byte-for-byte identical to encode_pcm!
  let all_static : Array[Bytes] = [enc.finalize_header()]
  for c in chunks {
    all_static.push(c)
  }
  let streamed_static = @qoa.concat_bytes(all_static)
  assert_eq(streamed_static, expected_qoa)

  // Also test streaming header (samples == 0) mode via QoaStreamDecoder & decode_qoa
  let all_stream : Array[Bytes] = [enc.header_bytes()]
  for c in chunks {
    all_stream.push(c)
  }
  let streamed_zero_hdr = @qoa.concat_bytes(all_stream)
  let info = @qoa.inspect_qoa(streamed_zero_hdr).unwrap()
  assert_eq(info.is_streaming, true)
  assert_eq(info.desc.samples, total)
  assert_eq(info.total_frames, 3)

  let dec_static = @qoa.decode_qoa(expected_qoa).unwrap()
  let dec_stream = @qoa.decode_qoa(streamed_zero_hdr).unwrap()
  assert_eq(dec_stream, dec_static)
}

///|
test "QoaStreamDecoder random seek and decode_range match full decode bit-for-bit" {
  let ch = 3
  let sr = 48000
  let total = 10500 // 3 frames: 5120, 5120, 260
  let pcm = Array::makei(total * ch, fn(i) {
    let t = i / ch
    let c = i % ch
    t * (251 + c * 97) % 30000 - 15000
  })
  let audio = @qoa.PcmAudio::new(ch, sr, pcm).unwrap()
  let qoa = @qoa.encode_pcm(audio).unwrap()
  let full = @qoa.decode_qoa(qoa).unwrap()

  let sdec = @qoa.QoaStreamDecoder::new(qoa).unwrap()
  assert_eq(sdec.frame_count(), 3)
  assert_eq(sdec.is_streaming(), false)
  assert_eq(sdec.current_frame_index(), 0)
  assert_eq(sdec.current_sample_index(), 0)

  // Sequential decode frame by frame matches full decode
  let seq_pcm : Array[Int32] = []
  while !sdec.is_eof() {
    let (fpcm, _) = sdec.decode_next_frame().unwrap().unwrap()
    for s in fpcm {
      seq_pcm.push(s)
    }
  }
  assert_eq(seq_pcm, full.samples)
  assert_true(sdec.decode_next_frame().unwrap() is None)

  // Random seek and decode_range across multiple interesting slices:
  // 1) inside frame 0, 2) crossing frame 0->1 boundary, 3) crossing frame 1->2 into partial tail,
  // 4) exact last sample, 5) full file
  let ranges = [
    (0, 17),
    (5105, 40),
    (5119, 5122),
    (10230, 270),
    (10499, 1),
    (0, total),
  ]
  for r in ranges {
    let (start, count) = r
    let sub = sdec.decode_range(start, count).unwrap()
    assert_eq(sub.channels, ch)
    assert_eq(sub.samplerate, sr)
    assert_eq(sub.samples_per_channel(), count)
    for k in 0..<(count * ch) {
      assert_eq(sub.samples[k], full.samples[start * ch + k])
    }
  }

  // Verify seek_sample returns exact in-frame offset
  assert_eq(sdec.seek_sample(5125).unwrap(), 5)
  assert_eq(sdec.current_frame_index(), 1)
  assert_eq(sdec.current_sample_index(), 5120)
}

///|
test "WAV encode/decode lossless roundtrip and skipping non-audio metadata chunks" {
  let samples = [-32768, -12345, -1, 0, 1, 12345, 32767, -20000]
  let audio = @qoa.PcmAudio::new(2, 44100, samples).unwrap()
  let wav = @qoa.encode_wav(audio).unwrap()
  assert_eq(wav.length(), 44 + samples.length() * 2)
  let decoded = @qoa.decode_wav(wav).unwrap()
  assert_eq(decoded, audio)

  // Construct a WAV containing an odd-length JUNK chunk (5 bytes + 1 pad byte)
  // before 'fmt ' and a LIST metadata chunk after 'data'
  let junk_hdr : Bytes = b"JUNK\x05\x00\x00\x00hello\x00"
  let list_chunk : Bytes = b"LIST\x04\x00\x00\x00INFO"
  let fmt_chunk = Bytes::makei(24, fn(i) { wav[12 + i] })
  let data_chunk = Bytes::makei(wav.length() - 36, fn(i) { wav[36 + i] })
  let body = @qoa.concat_bytes([
    b"WAVE", junk_hdr, fmt_chunk, data_chunk, list_chunk,
  ])
  let riff_len = body.length()
  let riff_hdr = Bytes::makei(8, fn(i) {
    match i {
      0 => b'R'
      1 => b'I'
      2 => b'F'
      3 => b'F'
      4 => (riff_len & 0xFF).to_byte()
      5 => ((riff_len >> 8) & 0xFF).to_byte()
      6 => ((riff_len >> 16) & 0xFF).to_byte()
      _ => ((riff_len >> 24) & 0xFF).to_byte()
    }
  })
  let complex_wav = @qoa.concat_bytes([riff_hdr, body])
  let parsed = @qoa.decode_wav(complex_wav).unwrap()
  assert_eq(parsed, audio)
}

///|
test "WAVE_FORMAT_EXTENSIBLE (0xFFFE) 16-bit PCM roundtrip across 1ch, 2ch, 6ch (5.1), and 8ch (7.1)" {
  for ch in [1, 2, 6, 8] {
    let spc = 128
    let samples = Array::makei(spc * ch, fn(i) {
      let t = i / ch
      let c = i % ch
      if t == 0 && c == 0 {
        -32768
      } else if t == 1 && c == 0 {
        32767
      } else {
        t * (211 + c * 43) % 30000 - 15000
      }
    })
    let audio = @qoa.PcmAudio::new(ch, 48000, samples).unwrap()
    let wav_ext = @qoa.encode_wav_extensible(audio).unwrap()
    assert_eq(wav_ext.length(), 68 + samples.length() * 2)
    // Verify wFormatTag == 0xFFFE at byte 20..21
    assert_eq(wav_ext[20], b'\xFE')
    assert_eq(wav_ext[21], b'\xFF')
    assert_eq(@qoa.decode_wav(wav_ext).unwrap(), audio)

    // Also accept wValidBitsPerSample == 0 (spec alias for wBitsPerSample)
    let valid_zero = Bytes::makei(wav_ext.length(), fn(i) {
      if i == 38 || i == 39 {
        b'\x00'
      } else {
        wav_ext[i]
      }
    })
    assert_eq(@qoa.decode_wav(valid_zero).unwrap(), audio)
  }
}

///|
test "PcmAudio ecosystem interop: raw PCM16 LE bytes, planar channels, and normalized f64 roundtrips" {
  let samples = [
    -32768, 32767, -16384, 16384, -1, 0, 1, 12345, -12345, 500, -500, 0,
  ]
  let audio = @qoa.PcmAudio::new(3, 44100, samples).unwrap()

  // 1. Raw 16-bit signed LE PCM bytes roundtrip
  let raw = audio.to_pcm16_le_bytes()
  assert_eq(raw.length(), samples.length() * 2)
  assert_eq(@qoa.PcmAudio::from_pcm16_le_bytes(3, 44100, raw).unwrap(), audio)

  // 2. Planar per-channel roundtrip
  let planar = audio.to_planar()
  assert_eq(planar.length(), 3)
  assert_eq(planar[0], [-32768, 16384, 1, 500])
  assert_eq(planar[1], [32767, -1, 12345, -500])
  assert_eq(planar[2], [-16384, 0, -12345, 0])
  assert_eq(@qoa.PcmAudio::from_planar(44100, planar).unwrap(), audio)

  // 3. Normalized [-1.0, 1.0] f64 roundtrip (Web Audio API / DSP convention)
  let norm = audio.to_normalized_f64()
  assert_eq(norm[0], -1.0)
  assert_eq(norm[1], 1.0)
  assert_eq(norm[5], 0.0)
  let rt_f64 = @qoa.PcmAudio::from_normalized_f64(3, 44100, norm).unwrap()
  assert_eq(rt_f64, audio)

  // Clamping out-of-range finite floats [-1.5, +1.5]
  let clamped = @qoa.PcmAudio::from_normalized_f64(1, 44100, [-1.5, 1.5]).unwrap()
  assert_eq(clamped.samples, [-32768, 32767])
}

///|
test "QoaStreamEncoder encoded_squared_error matches single-shot encode_pcm_with_error exactly" {
  let pcm = @qoa.generate_signal(
    "stereo_chord",
    samplerate=44100,
    samples_per_channel=6000,
  ).unwrap()
  let (expected_qoa, expected_err) = @qoa.encode_pcm_with_error(pcm).unwrap()

  let enc = @qoa.QoaStreamEncoder::new(2, 44100).unwrap()
  let frames : Array[Bytes] = []
  let mut cursor = 0
  while cursor < 6000 {
    let take = @qoa.qoa_clamp(839, 0, 6000 - cursor)
    let chunk = Array::makei(take * 2, fn(k) { pcm.samples[cursor * 2 + k] })
    for b in enc.push_samples(chunk).unwrap() {
      frames.push(b)
    }
    cursor = cursor + take
  }
  match enc.flush().unwrap() {
    Some(tail) => frames.push(tail)
    None => fail("expected tail frame")
  }
  assert_eq(enc.encoded_squared_error(), expected_err)
  let parts : Array[Bytes] = [enc.finalize_header()]
  for f in frames {
    parts.push(f)
  }
  assert_eq(@qoa.concat_bytes(parts), expected_qoa)
}
