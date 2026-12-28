///|
fn patch_byte(src : Bytes, index : Int32, val : Byte) -> Bytes {
  Bytes::makei(src.length(), fn(i) { if i == index { val } else { src[i] } })
}

///|
fn slice_bytes(src : Bytes, len : Int32) -> Bytes {
  Bytes::makei(len, fn(i) { src[i] })
}

///|
test "strict QOA decoder diagnostics: magic, truncation, invalid header, corrupted frame size" {
  let audio = @qoa.generate_signal("sine_440", samples_per_channel=120).unwrap()
  let valid = @qoa.encode_pcm(audio).unwrap()

  // 1. Too short (< 16 bytes) -> TruncatedData at offset 0
  assert_true(@qoa.decode_qoa(b"qoaf") is Err(TruncatedData(0, 16, 4)))

  // 2. Bad magic -> InvalidMagic at offset 0
  let bad_magic = patch_byte(valid, 0, b'X')
  assert_true(@qoa.decode_qoa(bad_magic) is Err(InvalidMagic(0, _)))

  // 3. Invalid channels = 0 and channels = 9 at offset 8
  let ch0 = patch_byte(valid, 8, b'\x00')
  assert_true(@qoa.decode_qoa(ch0) is Err(InvalidChannels(8, 0)))
  let ch9 = patch_byte(valid, 8, b'\x09')
  assert_true(@qoa.decode_qoa(ch9) is Err(InvalidChannels(8, 9)))

  // 4. Invalid samplerate = 0 at offset 9..11
  let sr0 = patch_byte(
    patch_byte(patch_byte(valid, 9, b'\x00'), 10, b'\x00'),
    11,
    b'\x00',
  )
  assert_true(@qoa.decode_qoa(sr0) is Err(InvalidSampleRate(9, 0)))

  // 5. Truncated frame body -> TruncatedData at offset 8
  let trunc = slice_bytes(valid, valid.length() - 3)
  assert_true(@qoa.decode_qoa(trunc) is Err(TruncatedData(8, _, _)))

  // 6. Corrupted frame_size field -> InvalidFrameSize at offset 14
  let bad_fsize = patch_byte(valid, 15, b'\x01')
  assert_true(@qoa.decode_qoa(bad_fsize) is Err(InvalidFrameSize(14, _, _)))

  // 7. Declared file samples disagrees with frame samples -> FrameHeaderMismatch at offset 4
  let bad_total = patch_byte(valid, 7, b'\x05')
  assert_true(@qoa.decode_qoa(bad_total) is Err(FrameHeaderMismatch(4, _)))

  // 8. Frame samples == 0 -> InvalidSampleCount at offset 12
  let zero_fsamp = patch_byte(patch_byte(valid, 12, b'\x00'), 13, b'\x00')
  assert_true(@qoa.decode_qoa(zero_fsamp) is Err(InvalidSampleCount(12, 0)))
}

///|
test "strict PcmAudio, encoder, and streaming seek error diagnostics" {
  // Invalid channels / samplerate / empty / unaligned / out-of-range sample
  assert_true(@qoa.PcmAudio::new(0, 44100, [0]) is Err(InvalidChannels(0, 0)))
  assert_true(
    @qoa.PcmAudio::new(9, 44100, [0, 0, 0, 0, 0, 0, 0, 0, 0])
    is Err(InvalidChannels(0, 9)),
  )
  assert_true(@qoa.PcmAudio::new(1, 0, [0]) is Err(InvalidSampleRate(0, 0)))
  assert_true(
    @qoa.PcmAudio::new(1, 16777216, [0]) is Err(InvalidSampleRate(0, 16777216)),
  )
  assert_true(@qoa.PcmAudio::new(1, 44100, []) is Err(InvalidSampleCount(0, 0)))
  assert_true(
    @qoa.PcmAudio::new(2, 44100, [1, 2, 3])
    is Err(SampleBufferLengthMismatch(4, 3)),
  )
  assert_true(
    @qoa.PcmAudio::new(1, 44100, [0, 32768]) is Err(SampleOutOfRange(1, 32768)),
  )
  assert_true(
    @qoa.PcmAudio::new(1, 44100, [-32769]) is Err(SampleOutOfRange(0, -32769)),
  )

  // Out-of-bounds random seek and range errors
  let audio = @qoa.generate_signal("sine_440", samples_per_channel=100).unwrap()
  let qoa = @qoa.encode_pcm(audio).unwrap()
  let sdec = @qoa.QoaStreamDecoder::new(qoa).unwrap()
  assert_true(sdec.seek_sample(-1) is Err(InvalidSeekTarget(-1, 100)))
  assert_true(sdec.seek_sample(100) is Err(InvalidSeekTarget(100, 100)))
  assert_true(sdec.decode_range(90, 20) is Err(InvalidSeekTarget(109, 100)))
  assert_true(sdec.decode_range(0, 0) is Err(InvalidSampleCount(0, 0)))
  assert_true(sdec.frame_info(5) is Err(InvalidSeekTarget(5, 1)))

  // Unknown signal name
  assert_true(
    @qoa.generate_signal("nonexistent_wave")
    is Err(UnknownSignalName("nonexistent_wave")),
  )
}

///|
test "strict WAV parser diagnostics: bad magic, non-PCM format, unsupported bit depth, truncated data" {
  let audio = @qoa.PcmAudio::new(1, 44100, [0, 100, -100, 200]).unwrap()
  let wav = @qoa.encode_wav(audio).unwrap()

  assert_true(@qoa.decode_wav(b"short") is Err(InvalidWavFormat(0, _)))
  assert_true(
    @qoa.decode_wav(patch_byte(wav, 0, b'X')) is Err(InvalidWavFormat(0, _)),
  )
  assert_true(
    @qoa.decode_wav(patch_byte(wav, 8, b'X')) is Err(InvalidWavFormat(8, _)),
  )
  // Truncated RIFF
  assert_true(
    @qoa.decode_wav(slice_bytes(wav, wav.length() - 2))
    is Err(InvalidWavFormat(4, _)),
  )
  // Non-PCM audio format tag = 3 (IEEE float)
  assert_true(
    @qoa.decode_wav(patch_byte(wav, 20, b'\x03'))
    is Err(InvalidWavFormat(20, _)),
  )
  // 24-bit PCM instead of 16-bit
  assert_true(
    @qoa.decode_wav(patch_byte(wav, 34, b'\x18'))
    is Err(InvalidWavFormat(34, _)),
  )
  // Bad block_align
  assert_true(
    @qoa.decode_wav(patch_byte(wav, 32, b'\x04'))
    is Err(InvalidWavFormat(32, _)),
  )
}

///|
test "4ch, 5ch, and 7ch multi-frame roundtrip with single-sample tail frame and seek parity" {
  // 4-channel quadraphonic (5137 samples/ch = 5120 full + 17 partial tail slice)
  // 5-channel & 7-channel (5121 samples/ch = 5120 full + 1 single-sample tail frame!)
  let configs : Array[(Int32, Int32, Int32)] = [
    (4, 48000, 5137),
    (5, 44100, 5121),
    (7, 32000, 5121),
  ]
  for cfg in configs {
    let (ch, sr, spc) = cfg
    let pcm = Array::makei(spc * ch, fn(i) {
      let t = i / ch
      let c = i % ch
      ((t * (193 + c * 67)) ^ (c * 131)) % 36000 - 18000
    })
    let audio = @qoa.PcmAudio::new(ch, sr, pcm).unwrap()
    let (qoa, enc_err) = @qoa.encode_pcm_with_error(audio).unwrap()
    assert_eq(qoa.length(), @qoa.qoa_encoded_size(ch, spc))

    let info = @qoa.inspect_qoa(qoa).unwrap()
    assert_eq(info.total_frames, 2)
    assert_eq(info.frames[0].samples, 5120)
    assert_eq(info.frames[1].samples, spc - 5120)
    assert_eq(info.frames[1].slices, 1)

    let dec = @qoa.decode_qoa(qoa).unwrap()
    assert_eq(dec.channels, ch)
    assert_eq(dec.samples_per_channel(), spc)

    // Verify exact cumulative integer squared error accounting
    let mut actual_sq : Int64 = 0L
    for i in 0..<pcm.length() {
      let d = (pcm[i] - dec.samples[i]).to_int64()
      actual_sq = actual_sq + d * d
    }
    assert_eq(actual_sq, enc_err)

    // Streaming chunked encoder must match single-shot encode_pcm byte-for-byte
    let enc = @qoa.QoaStreamEncoder::new(ch, sr).unwrap()
    let chunks : Array[Bytes] = []
    let mut cursor = 0
    while cursor < spc {
      let take = @qoa.qoa_clamp(997, 0, spc - cursor)
      let part = Array::makei(take * ch, fn(k) { pcm[cursor * ch + k] })
      for b in enc.push_samples(part).unwrap() {
        chunks.push(b)
      }
      cursor = cursor + take
    }
    match enc.flush().unwrap() {
      Some(tail) => chunks.push(tail)
      None => fail("expected non-empty tail frame")
    }
    let assembled : Array[Bytes] = [enc.finalize_header()]
    for c in chunks {
      assembled.push(c)
    }
    assert_eq(@qoa.concat_bytes(assembled), qoa)

    // Random-access seek crossing frame 0 -> single-sample/partial frame 1 matches bit-for-bit
    let sdec = @qoa.QoaStreamDecoder::new(qoa).unwrap()
    let start = 5115
    let span = spc - start
    let sub = sdec.decode_range(start, span).unwrap()
    assert_eq(sub.samples_per_channel(), span)
    for k in 0..<(span * ch) {
      assert_eq(sub.samples[k], dec.samples[start * ch + k])
    }
  }
}

///|
test "partial tail slices zero out all unused rightmost bits for lengths 1..=19" {
  for slen in 1..<=19 {
    let pcm = Array::makei(slen, fn(i) { i * 2131 % 30000 - 15000 })
    let audio = @qoa.PcmAudio::new(1, 44100, pcm).unwrap()
    let qoa = @qoa.encode_pcm(audio).unwrap()
    // 8 (file hdr) + 8 (frame hdr) + 16 (LMS) + 8 (1 slice) = 40 bytes
    assert_eq(qoa.length(), 40)
    // Read last 8 bytes (the partial slice) as BE u64
    let mut word : UInt64 = 0UL
    for j in 0..<8 {
      word = (word << 8) | qoa[32 + j].to_int().to_uint64()
    }
    let unused_bits = (20 - slen) * 3
    let mask = (1UL << unused_bits) - 1UL
    assert_eq(word & mask, 0UL)
  }
  // Also verify single-sample stereo frame exact size (8 + 8 + 32 + 16 = 64 bytes)
  let st1 = @qoa.PcmAudio::new(2, 48000, [12345, -23456]).unwrap()
  let qst1 = @qoa.encode_pcm(st1).unwrap()
  assert_eq(qst1.length(), 64)
  assert_eq(@qoa.decode_qoa(qst1).unwrap().samples.length(), 2)
}

///|
test "adversarial multi-frame corruption: frame-2 mismatch, oversized samples, truncation, trailing bytes" {
  // 5200 mono samples -> frame 0 (5120 samples, 2072 B at offset 8), frame 1 (80 samples at offset 2080)
  let audio = @qoa.generate_signal("sine_440", samples_per_channel=5200).unwrap()
  let valid = @qoa.encode_pcm(audio).unwrap()
  let f1_off = 8 + @qoa.qoa_max_frame_size(1)
  assert_eq(f1_off, 2080)

  // 1. Frame 1 channel mismatch (1 -> 2) at offset 2080
  assert_true(
    @qoa.decode_qoa(patch_byte(valid, f1_off, b'\x02'))
    is Err(FrameHeaderMismatch(2080, _)),
  )

  // 2. Frame 1 samplerate mismatch at offset 2081
  assert_true(
    @qoa.decode_qoa(patch_byte(valid, f1_off + 1, b'\x01'))
    is Err(FrameHeaderMismatch(2081, _)),
  )

  // 3. Frame 1 declared samples = 5121 (0x1401 > QOA_FRAME_LEN 5120) at offset 2084
  let over_samp = patch_byte(
    patch_byte(valid, f1_off + 4, b'\x14'),
    f1_off + 5,
    b'\x01',
  )
  assert_true(@qoa.decode_qoa(over_samp) is Err(InvalidSampleCount(2084, 5121)))

  // 4. Frame 1 truncated mid-slice
  let trunc_f1 = slice_bytes(valid, valid.length() - 5)
  assert_true(@qoa.decode_qoa(trunc_f1) is Err(TruncatedData(2080, _, _)))

  // 5a. Trailing garbage bytes after a partial final frame -> FrameHeaderMismatch at frame 1
  let with_tail = @qoa.concat_bytes([valid, b"\x00\x00\x00\x00"])
  assert_true(@qoa.decode_qoa(with_tail) is Err(FrameHeaderMismatch(2080, _)))

  // 5b. Trailing garbage bytes after a full 5120-sample static frame -> TruncatedData(2080, 8, 4)
  let exact_frame = @qoa.generate_signal("sine_440", samples_per_channel=5120).unwrap()
  let exact_qoa = @qoa.encode_pcm(exact_frame).unwrap()
  let exact_with_tail = @qoa.concat_bytes([exact_qoa, b"\x00\x00\x00\x00"])
  assert_true(
    @qoa.decode_qoa(exact_with_tail) is Err(TruncatedData(2080, 8, 4)),
  )

  // 6. Frame 0 inflated frame_size (+8 bytes) -> InvalidFrameSize at offset 14
  let cur_lo = valid[15].to_int()
  let inflated = patch_byte(valid, 15, ((cur_lo + 8) & 0xFF).to_byte())
  assert_true(@qoa.decode_qoa(inflated) is Err(InvalidFrameSize(14, _, _)))
}

///|
test "decoder stays strictly s16-clamped under extreme adversarial LMS header weights and sf=15 slices" {
  // Hand-craft a valid 1-frame, 1-slice (20 samples) mono QOA file with extreme LMS state
  // history = [-32768, 32767, -32768, 32767], weights = [32767, -32768, 32767, -32768]
  // slice = sf 15 (0xF) + alternating max positive (6) and max negative (7) residuals
  let raw : Bytes = b"qoaf\x00\x00\x00\x14" + // magic + 20 samples
    b"\x01\x00\xac\x44\x00\x14\x00\x20" + // 1ch, 44100Hz, 20 samples, 32B frame
    b"\x80\x00\x7f\xff\x80\x00\x7f\xff" + // history [-32768, 32767, -32768, 32767]
    b"\x7f\xff\x80\x00\x7f\xff\x80\x00" + // weights [32767, -32768, 32767, -32768]
    b"\xfd\xf7\xdf\x7d\xf7\xdf\x7d\xf7" // sf=15, high-energy residuals
  let dec = @qoa.decode_qoa(raw).unwrap()
  assert_eq(dec.samples.length(), 20)
  for s in dec.samples {
    assert_true(s >= -32768 && s <= 32767)
  }
}

///|
test "adversarial WAV diagnostics: chunk overrun, zero data, unaligned data, short fmt, bad ch/sr" {
  let audio = @qoa.PcmAudio::new(2, 44100, [100, -100, 200, -200]).unwrap()
  let wav = @qoa.encode_wav(audio).unwrap()

  // 1. Subchunk size extends past RIFF container end
  let overrun = patch_byte(wav, 43, b'\x10')
  assert_true(@qoa.decode_wav(overrun) is Err(InvalidWavFormat(36, _)))

  // 2. Zero-length data chunk (data_size = 0) -> InvalidSampleCount
  let zero_data = patch_byte(
    patch_byte(wav, 40, b'\x00'),
    4,
    b'\x24', // RIFF size = 36
  )
  assert_true(@qoa.decode_wav(zero_data) is Err(InvalidSampleCount(44, 0)))

  // 3. Unaligned data chunk (5 bytes on stereo 4-byte sample frame)
  let unaligned = patch_byte(wav, 40, b'\x05')
  assert_true(@qoa.decode_wav(unaligned) is Err(InvalidWavFormat(44, _)))

  // 4. Truncated fmt chunk (size = 12 < 16)
  let short_fmt = patch_byte(wav, 16, b'\x0c')
  assert_true(@qoa.decode_wav(short_fmt) is Err(InvalidWavFormat(12, _)))

  // 5. Unsupported channel count = 9 and sample rate = 0 inside WAV fmt
  assert_true(
    @qoa.decode_wav(patch_byte(wav, 22, b'\x09')) is Err(InvalidChannels(22, 9)),
  )
  let wav_sr0 = patch_byte(
    patch_byte(
      patch_byte(patch_byte(wav, 24, b'\x00'), 25, b'\x00'),
      26,
      b'\x00',
    ),
    27,
    b'\x00',
  )
  assert_true(@qoa.decode_wav(wav_sr0) is Err(InvalidSampleRate(24, 0)))
}

///|
test "streaming seek_frame bounds, rewind idempotency, and audit metadata mismatch rejection" {
  let pcm = @qoa.generate_signal("sine_440", samples_per_channel=6000).unwrap()
  let qoa = @qoa.encode_pcm(pcm).unwrap()
  let sdec = @qoa.QoaStreamDecoder::new(qoa).unwrap()
  assert_eq(sdec.frame_count(), 2)

  // Invalid seek_frame targets rejected fail-closed
  assert_true(sdec.seek_frame(-1) is Err(InvalidSeekTarget(-1, 2)))
  assert_true(sdec.seek_frame(3) is Err(InvalidSeekTarget(3, 2)))

  // Seek to EOF (frame_count) yields is_eof=true and Ok(None)
  sdec.seek_frame(2).unwrap()
  assert_true(sdec.is_eof())
  assert_eq(sdec.current_sample_index(), 6000)
  assert_true(sdec.decode_next_frame().unwrap() is None)

  // Rewind to frame 0 and decode twice -> identical PCM
  sdec.seek_frame(0).unwrap()
  let (pass1, _) = sdec.decode_next_frame().unwrap().unwrap()
  sdec.seek_frame(0).unwrap()
  let (pass2, _) = sdec.decode_next_frame().unwrap().unwrap()
  assert_eq(pass1, pass2)

  // audit_qoa_against_pcm rejects mismatched length reference PCM
  let shorter = @qoa.generate_signal("sine_440", samples_per_channel=100).unwrap()
  assert_true(
    @qoa.audit_qoa_against_pcm(shorter, qoa)
    is Err(SampleBufferLengthMismatch(100, 6000)),
  )
}

///|
test "fail-closed WAVE_FORMAT_EXTENSIBLE, byte_rate, duplicate chunks, and PCM interop guards" {
  let audio = @qoa.PcmAudio::new(6, 48000, Array::make(6 * 10, 100)).unwrap()
  let wav_ext = @qoa.encode_wav_extensible(audio).unwrap()

  // 1. WAVE_FORMAT_EXTENSIBLE with IEEE_FLOAT SubFormat GUID (0x03 instead of 0x01 at byte 44) -> rejected
  assert_true(
    @qoa.decode_wav(patch_byte(wav_ext, 44, b'\x03'))
    is Err(InvalidWavFormat(44, _)),
  )
  // 2. Invalid wValidBitsPerSample = 12 at byte 38 -> rejected
  assert_true(
    @qoa.decode_wav(patch_byte(wav_ext, 38, b'\x0C'))
    is Err(InvalidWavFormat(38, _)),
  )
  // 3. Invalid cbSize = 10 (< 22) at byte 36 -> rejected
  assert_true(
    @qoa.decode_wav(patch_byte(wav_ext, 36, b'\x0A'))
    is Err(InvalidWavFormat(36, _)),
  )
  // 4. Corrupt byte_rate at byte 28 -> rejected
  assert_true(
    @qoa.decode_wav(patch_byte(wav_ext, 28, b'\x01'))
    is Err(InvalidWavFormat(28, _)),
  )
  // 5. Invalid RIFF size < 4 -> rejected
  let tiny_riff = b"RIFF\x02\x00\x00\x00WAVE"
  assert_true(@qoa.decode_wav(tiny_riff) is Err(InvalidWavFormat(4, _)))

  // 6. Duplicate fmt chunk rejected fail-closed
  let mono = @qoa.PcmAudio::new(1, 44100, [10, 20]).unwrap()
  let base_wav = @qoa.encode_wav(mono).unwrap()
  let fmt_chunk = Bytes::makei(24, fn(i) { base_wav[12 + i] })
  let data_chunk = Bytes::makei(base_wav.length() - 36, fn(i) {
    base_wav[36 + i]
  })
  let dup_fmt_body = @qoa.concat_bytes([
    b"WAVE", fmt_chunk, fmt_chunk, data_chunk,
  ])
  let dup_len = dup_fmt_body.length()
  let dup_hdr = Bytes::makei(8, fn(i) {
    match i {
      0 => b'R'
      1 => b'I'
      2 => b'F'
      3 => b'F'
      4 => (dup_len & 0xFF).to_byte()
      5 => ((dup_len >> 8) & 0xFF).to_byte()
      6 => ((dup_len >> 16) & 0xFF).to_byte()
      _ => ((dup_len >> 24) & 0xFF).to_byte()
    }
  })
  assert_true(
    @qoa.decode_wav(@qoa.concat_bytes([dup_hdr, dup_fmt_body]))
    is Err(InvalidWavFormat(_, _)),
  )

  // 7. Non-finite f64 (NaN / Inf) and misaligned PCM interop rejected fail-closed
  assert_true(
    @qoa.PcmAudio::from_normalized_f64(1, 44100, [0.0 / 0.0])
    is Err(InvalidParameter(_)),
  )
  assert_true(
    @qoa.PcmAudio::from_normalized_f64(1, 44100, [1.0 / 0.0])
    is Err(InvalidParameter(_)),
  )
  assert_true(
    @qoa.PcmAudio::from_planar(44100, [[1, 2], [3]])
    is Err(SampleBufferLengthMismatch(2, 1)),
  )
  assert_true(
    @qoa.PcmAudio::from_pcm16_le_bytes(2, 44100, b"\x00\x00\x00")
    is Err(SampleBufferLengthMismatch(4, 3)),
  )

  // 8. Int32 overflow safety in decode_range and invalid channel guard in qoa_encoded_size
  let qoa_mono = @qoa.encode_pcm(mono).unwrap()
  let sdec = @qoa.QoaStreamDecoder::new(qoa_mono).unwrap()
  assert_true(sdec.decode_range(1, 2147483647) is Err(InvalidSeekTarget(_, 2)))
  assert_eq(@qoa.qoa_encoded_size(0, 100), 0)
  assert_eq(@qoa.qoa_encoded_size(9, 100), 0)
}
