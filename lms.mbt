///|
/// Fixed-point 4-tap Sign-Sign Least Mean Squares (LMS) adaptive predictor state
/// for a single QOA audio channel (`qoa_lms_t`).
#derive(Debug, Eq, ToJson)
pub(all) struct QoaLms {
  mut h0 : Int32
  mut h1 : Int32
  mut h2 : Int32
  mut h3 : Int32
  mut w0 : Int32
  mut w1 : Int32
  mut w2 : Int32
  mut w3 : Int32
}

///|
/// Create the canonical QOA initial LMS state for the start of encoding:
/// `history = [0, 0, 0, 0]`, `weights = [0, 0, -8192, 16384]`.
pub fn QoaLms::new_default() -> QoaLms {
  { h0: 0, h1: 0, h2: 0, h3: 0, w0: 0, w1: 0, w2: -(1 << 13), w3: 1 << 14, }
}

///|
/// Construct a `QoaLms` state from 4-element `history` and `weights` arrays.
pub fn QoaLms::from_arrays(
  history : Array[Int32],
  weights : Array[Int32],
) -> Result[QoaLms, QoaError] {
  if history.length() != QOA_LMS_LEN || weights.length() != QOA_LMS_LEN {
    return Err(
      InvalidParameter(
        "QoaLms requires exactly 4 history and 4 weights entries",
      ),
    )
  }
  Ok({
    h0: history[0],
    h1: history[1],
    h2: history[2],
    h3: history[3],
    w0: weights[0],
    w1: weights[1],
    w2: weights[2],
    w3: weights[3],
  })
}

///|
/// Clone this LMS state into an independent value.
pub fn QoaLms::clone(self : QoaLms) -> QoaLms {
  {
    h0: self.h0,
    h1: self.h1,
    h2: self.h2,
    h3: self.h3,
    w0: self.w0,
    w1: self.w1,
    w2: self.w2,
    w3: self.w3,
  }
}

///|
/// Return the 4 history samples (oldest first, most recent last).
pub fn QoaLms::history_array(self : QoaLms) -> Array[Int32] {
  [self.h0, self.h1, self.h2, self.h3]
}

///|
/// Return the 4 adaptive weights (corresponding to `history_array()`).
pub fn QoaLms::weights_array(self : QoaLms) -> Array[Int32] {
  [self.w0, self.w1, self.w2, self.w3]
}

///|
/// Predict the next PCM sample (`qoa_lms_predict`):
/// `sum(weights[i] * history[i]) >> 13`.
pub fn QoaLms::predict(self : QoaLms) -> Int32 {
  let prediction = self.w0 * self.h0 +
    self.w1 * self.h1 +
    self.w2 * self.h2 +
    self.w3 * self.h3
  prediction >> 13
}

///|
/// Update LMS weights and shift reconstructed sample into history (`qoa_lms_update`):
/// `delta = residual >> 4`, `weights[i] += history[i] < 0 ? -delta : delta`.
pub fn QoaLms::update(self : QoaLms, sample : Int32, residual : Int32) -> Unit {
  let delta = residual >> 4
  self.w0 = self.w0 + (if self.h0 < 0 { -delta } else { delta })
  self.w1 = self.w1 + (if self.h1 < 0 { -delta } else { delta })
  self.w2 = self.w2 + (if self.h2 < 0 { -delta } else { delta })
  self.w3 = self.w3 + (if self.h3 < 0 { -delta } else { delta })
  self.h0 = self.h1
  self.h1 = self.h2
  self.h2 = self.h3
  self.h3 = sample
}

///|
/// Compute the QOA encoder LMS weight-growth penalty (`weights_penalty`),
/// preventing unbounded weight blowup and pops/clicks.
pub fn QoaLms::weights_penalty(self : QoaLms) -> Int32 {
  let sum_sq = self.w0 * self.w0 +
    self.w1 * self.w1 +
    self.w2 * self.w2 +
    self.w3 * self.w3
  let p = (sum_sq >> 18) - 0x8FF
  if p < 0 {
    0
  } else {
    p
  }
}

///|
/// Pack the 4 history samples as a big-endian 64-bit word (4 x 16-bit big-endian).
pub fn QoaLms::pack_history_u64(self : QoaLms) -> UInt64 {
  ((self.h0 & 0xFFFF).to_uint64() << 48) |
  ((self.h1 & 0xFFFF).to_uint64() << 32) |
  ((self.h2 & 0xFFFF).to_uint64() << 16) |
  (self.h3 & 0xFFFF).to_uint64()
}

///|
/// Pack the 4 weights as a big-endian 64-bit word (4 x 16-bit big-endian).
pub fn QoaLms::pack_weights_u64(self : QoaLms) -> UInt64 {
  ((self.w0 & 0xFFFF).to_uint64() << 48) |
  ((self.w1 & 0xFFFF).to_uint64() << 32) |
  ((self.w2 & 0xFFFF).to_uint64() << 16) |
  (self.w3 & 0xFFFF).to_uint64()
}

///|
/// Unpack a `QoaLms` state from big-endian 64-bit history and weights words,
/// sign-extending each 16-bit signed integer.
pub fn QoaLms::unpack_u64(history : UInt64, weights : UInt64) -> QoaLms {
  {
    h0: sign_extend_i16(((history >> 48) & 0xFFFFUL).to_int()),
    h1: sign_extend_i16(((history >> 32) & 0xFFFFUL).to_int()),
    h2: sign_extend_i16(((history >> 16) & 0xFFFFUL).to_int()),
    h3: sign_extend_i16((history & 0xFFFFUL).to_int()),
    w0: sign_extend_i16(((weights >> 48) & 0xFFFFUL).to_int()),
    w1: sign_extend_i16(((weights >> 32) & 0xFFFFUL).to_int()),
    w2: sign_extend_i16(((weights >> 16) & 0xFFFFUL).to_int()),
    w3: sign_extend_i16((weights & 0xFFFFUL).to_int()),
  }
}
