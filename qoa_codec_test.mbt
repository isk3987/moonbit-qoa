///|
test "qoa tables match specification formulas exactly" {
  assert_eq(@qoa.qoa_quant_tab.length(), 17)
  assert_eq(@qoa.qoa_scalefactor_tab.length(), 16)
  assert_eq(@qoa.qoa_reciprocal_tab.length(), 16)
  assert_eq(@qoa.qoa_dequant_tab.length(), 16)
  // Verify reciprocal_tab[s] == ((1 << 16) + sf - 1) / sf
  for s in 0..<16 {
    let sf = @qoa.qoa_scalefactor_tab[s]
    let expected_recip = ((1 << 16) + sf - 1) / sf
    assert_eq(@qoa.qoa_reciprocal_tab[s], expected_recip)
    // Verify dequant symmetry: d[2k] == -d[2k+1]
    assert_eq(@qoa.qoa_dequant_tab[s].length(), 8)
    for k in 0..<4 {
      assert_eq(
        @qoa.qoa_dequant_tab[s][2 * k],
        -@qoa.qoa_dequant_tab[s][2 * k + 1],
      )
    }
  }
}

///|
test "qoa_div rounds non-zero values away from zero and preserves zero" {
  assert_eq(@qoa.qoa_div(0, 0), 0)
  assert_eq(@qoa.qoa_div(0, 15), 0)
  // Small positive/negative values round away from 0 to +1 / -1
  assert_eq(@qoa.qoa_div(1, 15), 1)
  assert_eq(@qoa.qoa_div(-1, 15), -1)
  assert_eq(@qoa.qoa_div(1, 1), 1)
  assert_eq(@qoa.qoa_div(-1, 1), -1)
  // Exact multiples for sf=0 (scalefactor 1, reciprocal 65536)
  assert_eq(@qoa.qoa_div(7, 0), 7)
  assert_eq(@qoa.qoa_div(-7, 0), -7)
  // Scalefactor 15 (sf=2048, reciprocal=32): 2048 -> 1, 4096 -> 2, -6144 -> -3
  assert_eq(@qoa.qoa_div(2048, 15), 1)
  assert_eq(@qoa.qoa_div(4096, 15), 2)
  assert_eq(@qoa.qoa_div(-6144, 15), -3)
}

///|
test "qoa_clamp and qoa_clamp_s16 enforce exact bounds" {
  assert_eq(@qoa.qoa_clamp(-100, -8, 8), -8)
  assert_eq(@qoa.qoa_clamp(100, -8, 8), 8)
  assert_eq(@qoa.qoa_clamp(3, -8, 8), 3)
  assert_eq(@qoa.qoa_clamp_s16(-32769), -32768)
  assert_eq(@qoa.qoa_clamp_s16(-32768), -32768)
  assert_eq(@qoa.qoa_clamp_s16(0), 0)
  assert_eq(@qoa.qoa_clamp_s16(32767), 32767)
  assert_eq(@qoa.qoa_clamp_s16(32768), 32767)
  assert_eq(@qoa.qoa_clamp_s16(100000), 32767)
}

///|
test "lms initial state, predict, update, and pack/unpack roundtrip" {
  let lms = @qoa.QoaLms::new_default()
  assert_eq(lms.history_array(), [0, 0, 0, 0])
  assert_eq(lms.weights_array(), [0, 0, -8192, 16384])
  assert_eq(lms.predict(), 0)
  assert_eq(lms.weights_penalty(), 0)

  // Feed samples and check prediction follows 2*h3 - h2 initially
  lms.update(1000, 0)
  assert_eq(lms.history_array(), [0, 0, 0, 1000])
  assert_eq(lms.predict(), 2000)

  lms.update(2000, -16)
  // delta = -16 >> 4 = -1; histories were [0, 0, 0, 1000] (all >= 0), so all weights += -1
  assert_eq(lms.weights_array(), [-1, -1, -8193, 16383])
  assert_eq(lms.history_array(), [0, 0, 1000, 2000])

  // Pack / unpack preserves signed 16-bit negative values exactly
  let lms2 = @qoa.QoaLms::from_arrays([-32768, -1, 0, 32767], [
    -12345, -1, 8192, 16384,
  ]).unwrap()
  let unpacked = @qoa.QoaLms::unpack_u64(
    lms2.pack_history_u64(),
    lms2.pack_weights_u64(),
  )
  assert_eq(unpacked, lms2)
}

///|
test "encode and decode mono sine wave with exact size and high fidelity" {
  let sr = 44100
  let n = 6000 // spans 2 frames: 5120 + 880 (44 slices)
  let samples = Array::makei(n, fn(i) {
    let phase = 2.0 * @math.PI * 440.0 * i.to_double() / sr.to_double()
    (@math.sin(phase) * 24000.0).to_int()
  })
  let audio = @qoa.PcmAudio::new(1, sr, samples).unwrap()
  let (qoa, enc_err) = @qoa.encode_pcm_with_error(audio).unwrap()
  assert_eq(qoa.length(), @qoa.qoa_encoded_size(1, n))

  // Inspect header and frames
  let info = @qoa.inspect_qoa(qoa).unwrap()
  assert_eq(info.desc.channels, 1)
  assert_eq(info.desc.samplerate, sr)
  assert_eq(info.desc.samples, n)
  assert_eq(info.is_streaming, false)
  assert_eq(info.total_frames, 2)
  assert_eq(info.frames[0].samples, 5120)
  assert_eq(info.frames[0].slices, 256)
  assert_eq(info.frames[1].samples, 880)
  assert_eq(info.frames[1].slices, 44)

  // Decode and verify recorded total squared error matches decoded samples EXACTLY
  let decoded = @qoa.decode_qoa(qoa).unwrap()
  assert_eq(decoded.channels, 1)
  assert_eq(decoded.samplerate, sr)
  assert_eq(decoded.samples.length(), n)
  let mut sum_sq : Int64 = 0L
  for i in 0..<n {
    let d = (samples[i] - decoded.samples[i]).to_int64()
    sum_sq = sum_sq + d * d
  }
  assert_eq(sum_sq, enc_err)
  // Pure sine wave should achieve RMSE < 35 out of 24000 (> 50 dB SNR)
  let rmse = (sum_sq.to_double() / n.to_double()).sqrt()
  assert_true(rmse < 35.0)
}

///|
test "boundary sample counts: 1, 19, 20, 21, 5119, 5120, 5121 across channels 1..8" {
  let lengths = [1, 19, 20, 21, 5119, 5120, 5121]
  for n in lengths {
    let samples = Array::makei(n, fn(i) { i * 733 % 20000 - 10000 })
    let audio = @qoa.PcmAudio::new(1, 22050, samples).unwrap()
    let qoa = @qoa.encode_pcm(audio).unwrap()
    assert_eq(qoa.length(), @qoa.qoa_encoded_size(1, n))
    let dec = @qoa.decode_qoa(qoa).unwrap()
    assert_eq(dec.samples_per_channel(), n)
    assert_eq(dec.channels, 1)
    assert_eq(dec.samplerate, 22050)
  }

  // Test all channel counts 1..=8 with non-full partial slice (37 samples -> 2 slices)
  for ch in 1..<=8 {
    let n = 37
    let samples = Array::makei(n * ch, fn(i) {
      let c = i % ch
      let t = i / ch
      t * (111 + c * 37) % 16000 - 8000
    })
    let audio = @qoa.PcmAudio::new(ch, 48000, samples).unwrap()
    let qoa = @qoa.encode_pcm(audio).unwrap()
    assert_eq(qoa.length(), @qoa.qoa_encoded_size(ch, n))
    let info = @qoa.inspect_qoa(qoa).unwrap()
    assert_eq(info.desc.channels, ch)
    assert_eq(info.total_frames, 1)
    assert_eq(info.frames[0].slices, 2)
    let dec = @qoa.decode_qoa(qoa).unwrap()
    assert_eq(dec.channels, ch)
    assert_eq(dec.samples.length(), n * ch)
  }
}

///|
test "extreme sample rates 1 Hz and 16777215 Hz roundtrip cleanly" {
  for sr in [1, 8000, 44100, 96000, 16777215] {
    let samples = [0, 1000, -1000, 5000, -5000, 12000, -12000]
    let audio = @qoa.PcmAudio::new(1, sr, samples).unwrap()
    let qoa = @qoa.encode_pcm(audio).unwrap()
    let dec = @qoa.decode_qoa(qoa).unwrap()
    assert_eq(dec.samplerate, sr)
    assert_eq(dec.samples_per_channel(), samples.length())
  }
}

///|
fn bytes_to_hex(b : Bytes) -> String {
  let digits = "0123456789abcdef"
  let sb = StringBuilder(capacity=b.length() * 2)
  for i in 0..<b.length() {
    let v = b[i].to_int()
    sb.write_char(digits[(v >> 4) & 0xF].to_int().unsafe_to_char())
    sb.write_char(digits[v & 0xF].to_int().unsafe_to_char())
  }
  sb.to_string()
}

///|
test "bit-exact golden vectors match upstream phoboslab/qoa C reference" {
  // Vector 1: EXTREME40 (silence + full-scale alternating +/-32767/-32768 + impulse + pseudo-random)
  let s1 = Array::makei(40, fn(i) {
    if i < 10 {
      0
    } else if i < 20 {
      if i % 2 == 0 {
        32767
      } else {
        -32768
      }
    } else if i == 25 {
      32767
    } else if i == 26 {
      -32768
    } else {
      i * 12345 % 65536 - 32768
    }
  })
  let a1 = @qoa.PcmAudio::new(1, 44100, s1).unwrap()
  let (q1, e1) = @qoa.encode_pcm_with_error(a1).unwrap()
  assert_eq(q1.length(), 48)
  assert_eq(e1, 19505034311L)
  assert_eq(
    bytes_to_hex(q1),
    "716f6166000000280100ac4400280028000000000000000000000000e000400000d10d023fffffff0dbfdffff6ffedff",
  )
  let d1 = @qoa.decode_qoa(q1).unwrap()
  assert_eq(d1.samples, [
    1, -1, 0, 0, 1, -1, 0, 1, 0, 0, -8, -23, -45, -74, -110, -153, -203, -261, -327,
    -401, -469, -531, -601, -679, -752, -834, -925, -1026, -1138, -1262, -1385, -1507,
    -1643, -1794, -1961, -2132, -2308, -2504, -2722, -2965,
  ])

  // Vector 2: STEREO23 (2ch, 48000 Hz, 23 samples with 3-sample partial second slice)
  let s2 = Array::make(23 * 2, 0)
  for i in 0..<23 {
    s2[i * 2] = i * 1000 - 11000
    s2[i * 2 + 1] = 12000 - i * 950
  }
  let a2 = @qoa.PcmAudio::new(2, 48000, s2).unwrap()
  let (q2, e2) = @qoa.encode_pcm_with_error(a2).unwrap()
  assert_eq(q2.length(), 80)
  assert_eq(e2, 24176207L)
  assert_eq(
    bytes_to_hex(q2),
    "716f6166000000170200bb8000170048000000000000000000000000e0004000000000000000000000000000e0004000ef89698208201040ddc900804820120a5f000000000000009e80000000000000",
  )
  let d2 = @qoa.decode_qoa(q2).unwrap()
  assert_eq(d2.samples, [
    -12005, 9933, -10905, 10684, -9092, 10368, -6976, 8730, -7947, 7501, -4393, 7021,
    -4384, 5464, -3095, 4725, -2969, 5037, -1532, 4453, -1378, 2792, 23, 2045, 30,
    223, 1254, -620, 3585, -403, 4253, -1235, 5861, -3136, 5833, -4023, 6674, -6013,
    8511, -4608, 9163, -6836, 10099, -7894, 10951, -8540,
  ])

  // Vector 3: SINGLE1 (1 sample mono, 8000 Hz)
  let a3 = @qoa.PcmAudio::new(1, 8000, [-12345]).unwrap()
  let (q3, e3) = @qoa.encode_pcm_with_error(a3).unwrap()
  assert_eq(q3.length(), 40)
  assert_eq(e3, 115600L)
  assert_eq(
    bytes_to_hex(q3),
    "716f61660000000101001f4000010020000000000000000000000000e0004000ee00000000000000",
  )
  let d3 = @qoa.decode_qoa(q3).unwrap()
  assert_eq(d3.samples, [-12005])
}
