///|
test "channel independence: stereo interleaved channels decode identically to independent mono streams" {
  let ch0 = @qoa.generate_signal(
    "sine_440",
    samplerate=44100,
    samples_per_channel=3000,
  ).unwrap()
  let ch1 = @qoa.generate_signal(
    "sine_sweep",
    samplerate=44100,
    samples_per_channel=3000,
  ).unwrap()
  let inter = Array::make(3000 * 2, 0)
  for i in 0..<3000 {
    inter[i * 2] = ch0.samples[i]
    inter[i * 2 + 1] = ch1.samples[i]
  }
  let stereo = @qoa.PcmAudio::new(2, 44100, inter).unwrap()

  let dec0 = @qoa.decode_qoa(@qoa.encode_pcm(ch0).unwrap()).unwrap()
  let dec1 = @qoa.decode_qoa(@qoa.encode_pcm(ch1).unwrap()).unwrap()
  let dec_st = @qoa.decode_qoa(@qoa.encode_pcm(stereo).unwrap()).unwrap()

  assert_eq(dec_st.channel_samples(0).unwrap(), dec0.samples)
  assert_eq(dec_st.channel_samples(1).unwrap(), dec1.samples)
}

///|
test "QoaStreamEncoder manual encode_frame matches single-shot encode_pcm byte-for-byte" {
  let pcm = @qoa.generate_signal(
    "stereo_chord",
    samplerate=44100,
    samples_per_channel=7000,
  ).unwrap()
  let expected = @qoa.encode_pcm(pcm).unwrap()

  let enc = @qoa.QoaStreamEncoder::new(2, 44100, total_samples=7000).unwrap()
  // Frame 0: 5120 samples * 2 channels
  let f0_pcm = Array::makei(5120 * 2, fn(i) { pcm.samples[i] })
  let f1_pcm = Array::makei(1880 * 2, fn(i) { pcm.samples[5120 * 2 + i] })
  let f0_bytes = enc.encode_frame(f0_pcm).unwrap()
  let f1_bytes = enc.encode_frame(f1_pcm).unwrap()
  assert_eq(enc.encoded_samples(), 7000)
  assert_eq(enc.encoded_frames(), 2)
  assert_true(enc.flush().unwrap() is None)

  let assembled = @qoa.concat_bytes([enc.header_bytes(), f0_bytes, f1_bytes])
  assert_eq(assembled, expected)
  // LMS state accessor works for valid channels and rejects invalid channel
  assert_true(enc.lms_state(0) is Ok(_))
  assert_true(enc.lms_state(1) is Ok(_))
  assert_true(enc.lms_state(2) is Err(InvalidParameter(_)))
}

///|
test "QoaStreamEncoder rejects encode_frame when push_samples has buffered samples" {
  let enc = @qoa.QoaStreamEncoder::new(1, 44100).unwrap()
  let _ = enc.push_samples([10, 20, 30]).unwrap()
  assert_eq(enc.pending_samples(), 3)
  assert_true(enc.encode_frame([40, 50]) is Err(InvalidParameter(_)))
  assert_true(enc.flush().unwrap() is Some(_))
  assert_eq(enc.pending_samples(), 0)
  assert_true(enc.flush().unwrap() is None)
}

///|
test "QoaStreamDecoder reverse random frame decode and decode_frame_at direct offset API" {
  let pcm = @qoa.generate_signal(
    "sine_sweep",
    samplerate=44100,
    samples_per_channel=12000,
  ).unwrap()
  let qoa = @qoa.encode_pcm(pcm).unwrap()
  let full = @qoa.decode_qoa(qoa).unwrap()
  let sdec = @qoa.QoaStreamDecoder::new(qoa).unwrap()
  assert_eq(sdec.frame_count(), 3) // 5120 + 5120 + 1760

  // Decode frames out-of-order: 2, 0, 1 without disturbing sequential cursor
  let (f2, i2) = sdec.decode_frame_by_index(2).unwrap()
  let (f0, i0) = sdec.decode_frame_by_index(0).unwrap()
  let (f1, i1) = sdec.decode_frame_by_index(1).unwrap()
  assert_eq(sdec.current_frame_index(), 0)
  assert_eq(i0.samples, 5120)
  assert_eq(i1.samples, 5120)
  assert_eq(i2.samples, 1760)

  let recombined : Array[Int32] = []
  for s in f0 {
    recombined.push(s)
  }
  for s in f1 {
    recombined.push(s)
  }
  for s in f2 {
    recombined.push(s)
  }
  assert_eq(recombined, full.samples)

  // Public decode_frame_at at frame 1 byte offset matches f1 bit-for-bit
  let (direct_f1, direct_info, next_off) = @qoa.decode_frame_at(
    qoa,
    i1.byte_offset,
    expected_channels=Some(1),
    expected_samplerate=Some(44100),
  ).unwrap()
  assert_eq(direct_f1, f1)
  assert_eq(direct_info.samples, 5120)
  assert_eq(next_off, i2.byte_offset)
}

///|
test "streaming QOA with variable-length frames supports binary-search seek and decode_range" {
  let enc = @qoa.QoaStreamEncoder::new(1, 44100, total_samples=0).unwrap()
  let f0 = enc
    .encode_frame(Array::makei(300, fn(i) { i * 40 % 10000 }))
    .unwrap()
  let f1 = enc
    .encode_frame(Array::makei(1500, fn(i) { i * 73 % 16000 - 8000 }))
    .unwrap()
  let f2 = enc.encode_frame(Array::makei(25, fn(i) { i * 100 - 1200 })).unwrap()
  let stream = @qoa.concat_bytes([enc.header_bytes(), f0, f1, f2])

  let sdec = @qoa.QoaStreamDecoder::new(stream).unwrap()
  assert_eq(sdec.is_streaming(), true)
  assert_eq(sdec.frame_count(), 3)
  assert_eq(sdec.desc().samples, 1825)

  let full = @qoa.decode_qoa(stream).unwrap()
  assert_eq(full.samples_per_channel(), 1825)

  // Seek across variable frame boundaries (frame 0 ends at 300, frame 1 ends at 1800)
  assert_eq(sdec.seek_sample(305).unwrap(), 5)
  assert_eq(sdec.current_frame_index(), 1)
  assert_eq(sdec.seek_sample(1810).unwrap(), 10)
  assert_eq(sdec.current_frame_index(), 2)

  let sub = sdec.decode_range(290, 1525).unwrap()
  assert_eq(sub.samples_per_channel(), 1525)
  for i in 0..<1525 {
    assert_eq(sub.samples[i], full.samples[290 + i])
  }
}

///|
test "streaming QOA mid-stream format change decodes per-frame via QoaStreamDecoder and errors in decode_qoa" {
  let enc1 = @qoa.QoaStreamEncoder::new(1, 22050, total_samples=0).unwrap()
  let enc2 = @qoa.QoaStreamEncoder::new(2, 48000, total_samples=0).unwrap()
  let f0 = enc1.encode_frame(Array::makei(40, fn(i) { i * 100 })).unwrap()
  let f1 = enc2.encode_frame(Array::makei(60, fn(i) { i * 50 - 1500 })).unwrap()
  let stream = @qoa.concat_bytes([@qoa.encode_header(0U), f0, f1])

  // Single-buffer decode_qoa rejects mid-stream format change cleanly
  assert_true(@qoa.decode_qoa(stream) is Err(FrameHeaderMismatch(_, _)))

  // Streaming decoder handles each frame with its own format cleanly
  let sdec = @qoa.QoaStreamDecoder::new(stream).unwrap()
  assert_eq(sdec.frame_count(), 2)
  let (pcm0, info0) = sdec.decode_next_frame().unwrap().unwrap()
  let (pcm1, info1) = sdec.decode_next_frame().unwrap().unwrap()
  assert_eq(info0.channels, 1)
  assert_eq(info0.samplerate, 22050)
  assert_eq(pcm0.length(), 40)
  assert_eq(info1.channels, 2)
  assert_eq(info1.samplerate, 48000)
  assert_eq(pcm1.length(), 60)

  // Exact per-frame duration on variable-rate streaming file: 40/22050 + 30/48000
  let info = @qoa.inspect_qoa(stream).unwrap()
  let expected_dur = 40.0 / 22050.0 + 30.0 / 48000.0
  assert_true((info.duration_sec - expected_dur).abs() < 1.0e-12)

  // decode_range succeeds within uniform segment 1 (samples 40..70, 2ch @ 48000 Hz)
  let seg1 = sdec.decode_range(45, 10).unwrap()
  assert_eq(seg1.channels, 2)
  assert_eq(seg1.samplerate, 48000)
  assert_eq(seg1.samples_per_channel(), 10)
  for k in 0..<(10 * 2) {
    assert_eq(seg1.samples[k], pcm1[5 * 2 + k])
  }

  // decode_range crossing format boundary (segment 0 -> segment 1) rejected fail-closed
  assert_true(sdec.decode_range(35, 15) is Err(FrameHeaderMismatch(_, _)))
}

///|
test "non-final static frame with fewer than 5120 samples is rejected per QOA spec" {
  let enc = @qoa.QoaStreamEncoder::new(1, 44100, total_samples=200).unwrap()
  let f0 = enc.encode_frame(Array::makei(100, fn(i) { i * 10 })).unwrap()
  let f1 = enc.encode_frame(Array::makei(100, fn(i) { i * 20 })).unwrap()
  let bad_static = @qoa.concat_bytes([enc.header_bytes(), f0, f1])
  assert_true(@qoa.inspect_qoa(bad_static) is Err(FrameHeaderMismatch(8, _)))
}

///|
test "WAV decoder supports extended 18-byte fmt chunk and data-before-fmt ordering" {
  let audio = @qoa.PcmAudio::new(1, 16000, [-32768, -100, 0, 100, 32767]).unwrap()
  let base_wav = @qoa.encode_wav(audio).unwrap()
  // Extract data chunk (bytes 36..end)
  let data_chunk = Bytes::makei(base_wav.length() - 36, fn(i) {
    base_wav[36 + i]
  })
  // Build 18-byte PCM fmt chunk (with 2-byte cbSize = 0)
  let fmt18 = Bytes::makei(26, fn(i) {
    if i == 4 {
      b'\x12' // 18
    } else if i < 24 {
      base_wav[12 + i]
    } else {
      b'\x00'
    }
  })
  // Put data chunk BEFORE fmt18 chunk
  let body = @qoa.concat_bytes([b"WAVE", data_chunk, fmt18])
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
  let reordered = @qoa.concat_bytes([riff_hdr, body])
  assert_eq(@qoa.decode_wav(reordered).unwrap(), audio)

  // Missing fmt or missing data chunk diagnosed cleanly
  let no_data_body = @qoa.concat_bytes([b"WAVE", fmt18])
  let no_data_len = no_data_body.length()
  let no_data_hdr = Bytes::makei(8, fn(i) {
    match i {
      0 => b'R'
      1 => b'I'
      2 => b'F'
      3 => b'F'
      4 => (no_data_len & 0xFF).to_byte()
      5 => ((no_data_len >> 8) & 0xFF).to_byte()
      6 => ((no_data_len >> 16) & 0xFF).to_byte()
      _ => ((no_data_len >> 24) & 0xFF).to_byte()
    }
  })
  assert_true(
    @qoa.decode_wav(@qoa.concat_bytes([no_data_hdr, no_data_body]))
    is Err(InvalidWavFormat(12, _)),
  )
}

///|
test "long 4-frame multi-channel stream preserves exact encoder/decoder error accounting" {
  let n = 15500 // 5120 + 5120 + 5120 + 140 = 4 frames
  let pcm = @qoa.generate_signal(
    "stereo_chord",
    samplerate=48000,
    samples_per_channel=n,
  ).unwrap()
  let (qoa, enc_err) = @qoa.encode_pcm_with_error(pcm).unwrap()
  assert_eq(qoa.length(), @qoa.qoa_encoded_size(2, n))
  let info = @qoa.inspect_qoa(qoa).unwrap()
  assert_eq(info.total_frames, 4)
  assert_eq(info.frames[3].samples, 140)
  assert_eq(info.frames[3].slices, 7)

  let (dec, cert) = @qoa.audit_qoa_against_pcm(pcm, qoa, min_snr_db=45.0).unwrap()
  assert_true(cert.certified)
  assert_true(cert.compression_ratio > 4.9)
  let mut actual_sq : Int64 = 0L
  for i in 0..<pcm.samples.length() {
    let d = (pcm.samples[i] - dec.samples[i]).to_int64()
    actual_sq = actual_sq + d * d
  }
  assert_eq(actual_sq, enc_err)
}

///|
test "PcmAudio metadata helpers and render_waveform_svg error bounds" {
  let pcm = @qoa.PcmAudio::new(2, 44100, [100, -100, 200, -200]).unwrap()
  assert_eq(pcm.samples_per_channel(), 2)
  assert_eq(pcm.desc().channels, 2)
  assert_eq(pcm.desc().samples, 2)
  assert_true(pcm.duration_sec() > 0.0)
  assert_eq(pcm.channel_samples(0).unwrap(), [100, 200])
  assert_eq(pcm.channel_samples(1).unwrap(), [-100, -200])
  assert_true(pcm.channel_samples(-1) is Err(InvalidParameter(_)))
  assert_true(pcm.channel_samples(2) is Err(InvalidParameter(_)))

  let (_, dec, cert) = @qoa.audit_roundtrip(pcm).unwrap()
  assert_true(
    @qoa.render_waveform_svg(pcm, dec, cert, channel=-1)
    is Err(InvalidParameter(_)),
  )
  assert_true(
    @qoa.render_waveform_svg(pcm, dec, cert, channel=2)
    is Err(InvalidParameter(_)),
  )
  assert_true(
    @qoa.render_waveform_svg(pcm, dec, cert, max_samples=1)
    is Err(InvalidParameter(_)),
  )
  let svg = @qoa.render_waveform_svg(pcm, dec, cert, max_samples=2).unwrap()
  assert_true(svg.has_prefix("<svg "))
}
