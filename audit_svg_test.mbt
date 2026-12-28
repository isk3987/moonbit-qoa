///|
test "FIPS 180-4 SHA-256 matches NIST test vectors" {
  assert_eq(
    @qoa.sha256_hex(b""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    @qoa.sha256_hex(b"abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    @qoa.sha256_hex(b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
}

///|
test "all 8 synthetic signals pass QOA roundtrip, streaming seek, WAV roundtrip, and audit certificate" {
  let names = @qoa.available_signals()
  assert_eq(names.length(), 8)
  for name in names {
    let audio = @qoa.generate_signal(
      name,
      samplerate=44100,
      samples_per_channel=6000,
    ).unwrap()
    let (qoa_bytes, decoded, cert) = @qoa.audit_roundtrip(audio).unwrap()
    assert_true(cert.certified)
    assert_true(cert.header_valid)
    assert_true(cert.frames_valid)
    assert_true(cert.stream_seek_exact)
    assert_true(cert.wav_roundtrip_exact)
    assert_eq(cert.qoa_bytes, qoa_bytes.length())
    assert_eq(cert.qoa_sha256_hex.length(), 64)
    assert_eq(cert.decoded_pcm_sha256_hex.length(), 64)
    assert_eq(cert.channel_metrics.length(), audio.channels)
    assert_eq(decoded.channels, audio.channels)
    assert_eq(decoded.samples_per_channel(), 6000)
    // Compression ratio for 6000 samples should be close to 5x (> 4.8x)
    assert_true(cert.compression_ratio > 4.8)
    assert_true(cert.bits_per_sample > 3.1 && cert.bits_per_sample < 3.4)
  }
}

///|
test "sine_440 and stereo_chord achieve high transparent SNR > 40 dB and render valid XML-escaped SVG" {
  let sine = @qoa.generate_signal("sine_440", samples_per_channel=8000).unwrap()
  let (_, sine_dec, sine_cert) = @qoa.audit_roundtrip(sine, min_snr_db=40.0).unwrap()
  assert_true(sine_cert.certified)
  assert_true(sine_cert.overall_snr_db > 45.0)
  assert_true(sine_cert.overall_psnr_db > 45.0)

  let stereo = @qoa.generate_signal("stereo_chord", samples_per_channel=8000).unwrap()
  let (_, stereo_dec, stereo_cert) = @qoa.audit_roundtrip(
    stereo,
    min_snr_db=35.0,
  ).unwrap()
  assert_true(stereo_cert.certified)
  assert_eq(stereo_cert.channel_metrics.length(), 2)
  assert_true(stereo_cert.channel_metrics[0].snr_db > 35.0)
  assert_true(stereo_cert.channel_metrics[1].snr_db > 35.0)

  // Render SVG with XML special characters in title to verify escaping
  let svg = @qoa.render_waveform_svg(
    stereo,
    stereo_dec,
    stereo_cert,
    title="Stereo <Chord> & \"QOA\" 'Audit'",
    channel=1,
    max_samples=400,
  ).unwrap()
  assert_true(svg.has_prefix("<svg "))
  assert_true(svg.contains("</svg>"))
  assert_true(
    svg.contains("Stereo &lt;Chord&gt; &amp; &quot;QOA&quot; &#39;Audit&#39;"),
  )
  assert_true(svg.contains("CERTIFIED"))
  assert_true(svg.contains(stereo_cert.qoa_sha256_hex))
  assert_true(sine_dec.samples.length() == 8000)
}

///|
test "audit_roundtrip fails certification when min_snr_db threshold exceeds achieved SNR" {
  let noise = @qoa.generate_signal("white_noise", samples_per_channel=2000).unwrap()
  let (_, _, cert) = @qoa.audit_roundtrip(noise, min_snr_db=80.0).unwrap()
  assert_eq(cert.certified, false)
  assert_true(cert.issues.length() >= 1)
}

///|
test "audit_qoa_against_pcm fail-closed guards: NaN/Inf threshold, channel mismatch, negative SNR, silence" {
  let sine = @qoa.generate_signal("sine_440", samples_per_channel=200).unwrap()
  let qoa_mono = @qoa.encode_pcm(sine).unwrap()

  // 1. Non-finite min_snr_db rejected fail-closed
  assert_true(
    @qoa.audit_qoa_against_pcm(sine, qoa_mono, min_snr_db=0.0 / 0.0)
    is Err(InvalidParameter(_)),
  )
  assert_true(
    @qoa.audit_qoa_against_pcm(sine, qoa_mono, min_snr_db=1.0 / 0.0)
    is Err(InvalidParameter(_)),
  )

  // 2. Same total sample elements (200) but different channel count (2ch x 100 vs 1ch x 200) rejected fail-closed
  let stereo_same_len = @qoa.PcmAudio::new(2, 44100, sine.samples).unwrap()
  assert_true(
    @qoa.audit_qoa_against_pcm(stereo_same_len, qoa_mono)
    is Err(FrameHeaderMismatch(_, _)),
  )

  // 3. Inverted candidate QOA produces negative SNR (~ -6 dB) -> fails even at default min_snr_db = 0.0!
  let inverted = @qoa.PcmAudio::new(
    1,
    44100,
    Array::makei(200, fn(i) { -sine.samples[i] }),
  ).unwrap()
  let qoa_inv = @qoa.encode_pcm(inverted).unwrap()
  let (_, bad_cert) = @qoa.audit_qoa_against_pcm(sine, qoa_inv).unwrap()
  assert_true(bad_cert.overall_snr_db < 0.0)
  assert_eq(bad_cert.certified, false)
  assert_true(bad_cert.issues.length() >= 1)

  // 4. Pure digital silence achieves 0.0 dB SNR (> 85 dB PSNR) and passes default min_snr_db = 0.0
  let silence = @qoa.PcmAudio::new(1, 44100, Array::make(200, 0)).unwrap()
  let (_, _, sil_cert) = @qoa.audit_roundtrip(silence).unwrap()
  assert_eq(sil_cert.certified, true)
  assert_true(sil_cert.overall_psnr_db > 85.0)
}
