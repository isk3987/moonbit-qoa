///|
/// Round a floating-point sample to the nearest signed 16-bit PCM integer in `[-32768, 32767]`.
fn round_clamp_s16(v : Double) -> Int32 {
  let r = if v >= 0.0 { (v + 0.5).to_int() } else { (v - 0.5).to_int() }
  qoa_clamp_s16(r)
}

///|
/// List the names of all built-in deterministic synthetic audio benchmark signals.
pub fn available_signals() -> Array[String] {
  [
    "sine_440", "sine_sweep", "stereo_chord", "impulse_step", "white_noise", "silence_clipping",
    "surround_6ch", "octa_8ch",
  ]
}

///|
/// Generate a pure multi-channel sinusoidal test signal with deterministic integer rounding.
pub fn generate_sine(
  channels : Int32,
  samplerate : Int32,
  samples_per_channel : Int32,
  freq_hz : Double,
  amplitude : Double,
) -> Result[PcmAudio, QoaError] {
  if channels < 1 || channels > QOA_MAX_CHANNELS {
    return Err(InvalidChannels(0, channels))
  }
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  if samples_per_channel < 1 {
    return Err(InvalidSampleCount(0, samples_per_channel))
  }
  let sr_d = samplerate.to_double()
  let out = Array::make(samples_per_channel * channels, 0)
  for i in 0..<samples_per_channel {
    let t = i.to_double() / sr_d
    for c in 0..<channels {
      let phase_shift = c.to_double() * 0.5
      let val = @math.sin(2.0 * @math.PI * freq_hz * t + phase_shift) *
        amplitude
      out[i * channels + c] = round_clamp_s16(val)
    }
  }
  Ok({ channels, samplerate, samples: out, })
}

///|
/// Generate one of the 8 built-in deterministic synthetic benchmark signals for QOA testing:
/// - `"sine_440"`: 1-ch 440 Hz pure sinusoid
/// - `"sine_sweep"`: 1-ch 100 Hz -> 8000 Hz linear chirp
/// - `"stereo_chord"`: 2-ch stereo harmonic A-major triad with amplitude envelope
/// - `"impulse_step"`: 1-ch periodic impulses and square step transitions (LMS penalty stress)
/// - `"white_noise"`: 1-ch deterministic integer xorshift32 broadband noise
/// - `"silence_clipping"`: 1-ch silence (`0`), `±1` dither, ramp, and full-scale `-32768/+32767` clipping
/// - `"surround_6ch"`: 6-ch (5.1) interleaved multi-frequency signal
/// - `"octa_8ch"`: 8-ch (7.1 max QOA channels) interleaved harmonic signal
pub fn generate_signal(
  name : String,
  samplerate~ : Int32 = 44100,
  samples_per_channel~ : Int32 = 8000,
) -> Result[PcmAudio, QoaError] {
  if samplerate < 1 || samplerate > QOA_MAX_SAMPLERATE {
    return Err(InvalidSampleRate(0, samplerate))
  }
  if samples_per_channel < 1 {
    return Err(InvalidSampleCount(0, samples_per_channel))
  }
  let n = samples_per_channel
  let sr_d = samplerate.to_double()
  let n_d = n.to_double()

  match name {
    "sine_440" => generate_sine(1, samplerate, n, 440.0, 24000.0)
    "sine_sweep" => {
      let out = Array::make(n, 0)
      let f0 = 100.0
      let f1 = 8000.0
      let dur = n_d / sr_d
      for i in 0..<n {
        let t = i.to_double() / sr_d
        let phase = 2.0 * @math.PI * (f0 * t + 0.5 * (f1 - f0) * t * t / dur)
        out[i] = round_clamp_s16(@math.sin(phase) * 22000.0)
      }
      Ok({ channels: 1, samplerate, samples: out, })
    }
    "stereo_chord" => {
      let out = Array::make(n * 2, 0)
      for i in 0..<n {
        let t = i.to_double() / sr_d
        let env = 0.15 + 0.85 * @math.sin(@math.PI * i.to_double() / n_d)
        let left = (
            @math.sin(2.0 * @math.PI * 440.0 * t) * 0.50 +
            @math.sin(2.0 * @math.PI * 554.37 * t) * 0.30 +
            @math.sin(2.0 * @math.PI * 659.25 * t) * 0.20
          ) *
          26000.0 *
          env
        let right = (
            @math.sin(2.0 * @math.PI * 220.0 * t) * 0.45 +
            @math.sin(2.0 * @math.PI * 659.25 * t) * 0.35 +
            @math.sin(2.0 * @math.PI * 880.0 * t + 0.4) * 0.20
          ) *
          26000.0 *
          env
        out[i * 2] = round_clamp_s16(left)
        out[i * 2 + 1] = round_clamp_s16(right)
      }
      Ok({ channels: 2, samplerate, samples: out, })
    }
    "impulse_step" => {
      let out = Array::make(n, 0)
      for i in 0..<n {
        let phase = i % 400
        let v = if phase == 20 {
          30000
        } else if phase == 21 {
          -30000
        } else if phase >= 100 && phase < 200 {
          18000
        } else if phase >= 200 && phase < 300 {
          -18000
        } else if phase >= 320 && phase < 360 {
          (phase - 340) * 1200
        } else {
          0
        }
        out[i] = qoa_clamp_s16(v)
      }
      Ok({ channels: 1, samplerate, samples: out, })
    }
    "white_noise" => {
      // Pure integer xorshift32 PRNG for 100% deterministic noise across all backends
      let out = Array::make(n, 0)
      let mut state : UInt32 = 0x9E3779B9U
      for i in 0..<n {
        state = state ^ (state << 13)
        state = state ^ (state >> 17)
        state = state ^ (state << 5)
        let raw = (state & 0xFFFFU).reinterpret_as_int()
        out[i] = sign_extend_i16(raw)
      }
      Ok({ channels: 1, samplerate, samples: out, })
    }
    "silence_clipping" => {
      let out = Array::make(n, 0)
      let q = if n >= 4 { n / 4 } else { 1 }
      for i in 0..<n {
        let v = if i < q {
          0 // pure digital silence
        } else if i < 2 * q {
          if i % 2 == 0 {
            1
          } else {
            -1
          } // +/-1 LSB dither
        } else if i < 3 * q {
          // linear ramp across full signed 16-bit range
          let frac = (i - 2 * q).to_double() / q.to_double()
          round_clamp_s16(-32768.0 + frac * 65535.0)
        } else if i % 4 == 0 || i % 4 == 1 {
          32767 // hard positive full-scale clipping
        } else {
          -32768 // hard negative full-scale clipping
        }
        out[i] = qoa_clamp_s16(v)
      }
      Ok({ channels: 1, samplerate, samples: out, })
    }
    "surround_6ch" => {
      let freqs : FixedArray[Double] = [
        261.63, 329.63, 392.0, 65.41, 523.25, 659.25,
      ]
      let amps : FixedArray[Double] = [
        18000.0, 18000.0, 20000.0, 26000.0, 14000.0, 14000.0,
      ]
      let out = Array::make(n * 6, 0)
      for i in 0..<n {
        let t = i.to_double() / sr_d
        for c in 0..<6 {
          let val = @math.sin(
              2.0 * @math.PI * freqs[c] * t + c.to_double() * 0.3,
            ) *
            amps[c]
          out[i * 6 + c] = round_clamp_s16(val)
        }
      }
      Ok({ channels: 6, samplerate, samples: out, })
    }
    "octa_8ch" => {
      let freqs : FixedArray[Double] = [
        220.0, 277.18, 329.63, 55.0, 440.0, 554.37, 659.25, 880.0,
      ]
      let out = Array::make(n * 8, 0)
      for i in 0..<n {
        let t = i.to_double() / sr_d
        for c in 0..<8 {
          let val = (
              @math.sin(2.0 * @math.PI * freqs[c] * t) * 0.7 +
              @math.sin(2.0 * @math.PI * freqs[c] * 1.5 * t + c.to_double()) *
              0.3
            ) *
            19000.0
          out[i * 8 + c] = round_clamp_s16(val)
        }
      }
      Ok({ channels: 8, samplerate, samples: out, })
    }
    _ => Err(UnknownSignalName(name))
  }
}
