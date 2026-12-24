///|
/// White-box invariant tests verifying internal bit-level endian helpers,
/// sign-extension, arithmetic right shifts, LMS weight penalty, and encoder/decoder lockstep.
test "wb: big-endian u64 read/write roundtrip and byte order" {
  let buf : FixedArray[Byte] = FixedArray::make(16, b'\x00')
  let v : UInt64 = 0x716F616601234567UL
  write_u64_be(buf, 4, v)
  assert_eq(buf[4], b'\x71') // 'q'
  assert_eq(buf[5], b'\x6F') // 'o'
  assert_eq(buf[6], b'\x61') // 'a'
  assert_eq(buf[7], b'\x66') // 'f'
  assert_eq(buf[8], b'\x01')
  assert_eq(buf[9], b'\x23')
  assert_eq(buf[10], b'\x45')
  assert_eq(buf[11], b'\x67')
  let bytes = Bytes::makei(16, fn(i) { buf[i] })
  assert_eq(read_u64_be(bytes, 4), v)
}

///|
test "wb: sign_extend_i16 and arithmetic right shift on negative integers" {
  assert_eq(sign_extend_i16(0x0000), 0)
  assert_eq(sign_extend_i16(0x7FFF), 32767)
  assert_eq(sign_extend_i16(0x8000), -32768)
  assert_eq(sign_extend_i16(0xFFFF), -1)
  assert_eq(sign_extend_i16(0xE000), -8192)
  assert_eq(sign_extend_i16(0x4000), 16384)
  // Arithmetic right shift must floor toward -infinity (identical to C two's complement)
  assert_eq(-1 >> 4, -1)
  assert_eq(-16 >> 4, -1)
  assert_eq(-17 >> 4, -2)
  assert_eq(-1 >> 13, -1)
  assert_eq(-8192 >> 13, -1)
  assert_eq(-8193 >> 13, -2)
}

///|
test "wb: weights_penalty activates above threshold 0x8FF << 18" {
  let lms = QoaLms::new_default()
  assert_eq(lms.weights_penalty(), 0)
  // Set weights so sum(w^2) == 4 * 14000^2 = 784,000,000 -> >>18 = 2990 -> 2990 - 2303 = 687
  let heavy = QoaLms::from_arrays([0, 0, 0, 0], [14000, 14000, 14000, 14000]).unwrap()
  assert_eq(heavy.weights_penalty(), (784000000 >> 18) - 0x8FF)
  assert_true(heavy.weights_penalty() > 0)
}

///|
test "wb: encoder and decoder maintain identical LMS state across frame boundaries" {
  // 5200 samples spans frame 0 (5120) and frame 1 (80)
  let samples = Array::makei(5200 * 2, fn(i) {
    let t = i / 2
    let c = i % 2
    if c == 0 {
      t * 173 % 30000 - 15000
    } else {
      ((t * 311) ^ (t << 3)) % 28000 - 14000
    }
  })
  let audio = PcmAudio::new(2, 44100, samples).unwrap()
  let qoa = encode_pcm(audio).unwrap()
  let info = inspect_qoa(qoa).unwrap()
  assert_eq(info.total_frames, 2)

  // Decode frame 0 manually and verify its ending LMS state equals frame 1's header LMS state
  let dst = Array::make(5120 * 2, 0)
  let (f0_info, lms0, _) = parse_frame_header_and_lms(
    qoa,
    QOA_HEADER_SIZE,
    0,
    Some(2),
    Some(44100),
  ).unwrap()
  assert_eq(f0_info.samples, 5120)
  assert_eq(lms0[0].weights_array(), [0, 0, -8192, 16384])
  assert_eq(lms0[1].weights_array(), [0, 0, -8192, 16384])

  // Step through frame 0 decoding explicitly via QoaLms methods to confirm lockstep with fast loop
  let mut p = QOA_HEADER_SIZE + 8 + 16 * 2
  let mut si_frame = 0
  while si_frame < 5120 {
    for c in 0..<2 {
      let mut slice = read_u64_be(qoa, p)
      p = p + 8
      let sf = ((slice >> 60) & 0xFUL).to_int()
      slice = slice << 4
      for k in 0..<20 {
        let pred = lms0[c].predict()
        let q = ((slice >> 61) & 0x7UL).to_int()
        let dq = qoa_dequant_tab[sf][q]
        let rec = qoa_clamp_s16(pred + dq)
        dst[(si_frame + k) * 2 + c] = rec
        slice = slice << 3
        lms0[c].update(rec, dq)
      }
    }
    si_frame = si_frame + 20
  }

  // Frame 1's stored LMS state must equal truncated 16-bit sign-extended ending LMS of frame 0
  let f1 = info.frames[1]
  for c in 0..<2 {
    let expected_h = [
      sign_extend_i16(lms0[c].h0),
      sign_extend_i16(lms0[c].h1),
      sign_extend_i16(lms0[c].h2),
      sign_extend_i16(lms0[c].h3),
    ]
    let expected_w = [
      sign_extend_i16(lms0[c].w0),
      sign_extend_i16(lms0[c].w1),
      sign_extend_i16(lms0[c].w2),
      sign_extend_i16(lms0[c].w3),
    ]
    assert_eq(f1.lms_history[c], expected_h)
    assert_eq(f1.lms_weights[c], expected_w)
  }

  // Also verify decoded samples match decode_qoa bit-for-bit on frame 0
  let full = decode_qoa(qoa).unwrap()
  for i in 0..<(5120 * 2) {
    assert_eq(full.samples[i], dst[i])
  }
}
