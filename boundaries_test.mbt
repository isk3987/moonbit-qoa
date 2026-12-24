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
