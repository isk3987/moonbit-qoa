///|
/// Exact QOA quantization table (`qoa_quant_tab[17]`) mapping clamped scaled residuals
/// in `-8..=8` (indexed via `clamped + 8`) to 3-bit quantized residual codes `0..=7`.
pub let qoa_quant_tab : FixedArray[Int32] = [
  7, 7, 7, 5, 5, 3, 3, 1, 0, 0, 2, 2, 4, 4, 6, 6, 6,
]

///|
/// Exact QOA scalefactor table (`qoa_scalefactor_tab[16]`): `round((s + 1)^2.75)`.
pub let qoa_scalefactor_tab : FixedArray[Int32] = [
  1, 7, 21, 45, 84, 138, 211, 304, 421, 562, 731, 928, 1157, 1419, 1715, 2048,
]

///|
/// Exact QOA .16 fixed-point reciprocal table (`qoa_reciprocal_tab[16]`):
/// `((1 << 16) + scalefactor_tab[s] - 1) / scalefactor_tab[s]`.
pub let qoa_reciprocal_tab : FixedArray[Int32] = [
  65536, 9363, 3121, 1457, 781, 475, 311, 216, 156, 117, 90, 71, 57, 47, 39, 32,
]

///|
/// Exact QOA dequantization table (`qoa_dequant_tab[16][8]`):
/// `round_ties_away_from_zero(scalefactor_tab[s] * dqt[q])` where
/// `dqt = [0.75, -0.75, 2.5, -2.5, 4.5, -4.5, 7.0, -7.0]`.
pub let qoa_dequant_tab : FixedArray[FixedArray[Int32]] = [
  [1, -1, 3, -3, 5, -5, 7, -7],
  [5, -5, 18, -18, 32, -32, 49, -49],
  [16, -16, 53, -53, 95, -95, 147, -147],
  [34, -34, 113, -113, 203, -203, 315, -315],
  [63, -63, 210, -210, 378, -378, 588, -588],
  [104, -104, 345, -345, 621, -621, 966, -966],
  [158, -158, 528, -528, 950, -950, 1477, -1477],
  [228, -228, 760, -760, 1368, -1368, 2128, -2128],
  [316, -316, 1053, -1053, 1895, -1895, 2947, -2947],
  [422, -422, 1405, -1405, 2529, -2529, 3934, -3934],
  [548, -548, 1828, -1828, 3290, -3290, 5117, -5117],
  [696, -696, 2320, -2320, 4176, -4176, 6496, -6496],
  [868, -868, 2893, -2893, 5207, -5207, 8099, -8099],
  [1064, -1064, 3548, -3548, 6386, -6386, 9933, -9933],
  [1286, -1286, 4288, -4288, 7718, -7718, 12005, -12005],
  [1536, -1536, 5120, -5120, 9216, -9216, 14336, -14336],
]

///|
/// Exact QOA fixed-point rounding division (`qoa_div`) using `.16` reciprocals
/// and rounding non-zero quotients away from zero.
pub fn qoa_div(v : Int32, scalefactor : Int32) -> Int32 {
  let reciprocal = qoa_reciprocal_tab[scalefactor]
  let mut n = (v * reciprocal + (1 << 15)) >> 16
  let sign_v = (if v > 0 { 1 } else { 0 }) - (if v < 0 { 1 } else { 0 })
  let sign_n = (if n > 0 { 1 } else { 0 }) - (if n < 0 { 1 } else { 0 })
  n = n + sign_v - sign_n
  n
}

///|
/// Clamp an integer `v` to the inclusive range `[min_val, max_val]`.
pub fn qoa_clamp(v : Int32, min_val : Int32, max_val : Int32) -> Int32 {
  if v < min_val {
    min_val
  } else if v > max_val {
    max_val
  } else {
    v
  }
}

///|
/// Clamp an integer `v` to the signed 16-bit PCM range `[-32768, 32767]`.
pub fn qoa_clamp_s16(v : Int32) -> Int32 {
  if v < -32768 {
    -32768
  } else if v > 32767 {
    32767
  } else {
    v
  }
}

///|
/// Sign-extend the low 16 bits of an integer into a signed 32-bit `Int` in `[-32768, 32767]`.
fn sign_extend_i16(u : Int32) -> Int32 {
  let masked = u & 0xFFFF
  if (masked & 0x8000) != 0 {
    masked - 0x10000
  } else {
    masked
  }
}

///|
/// Read an unsigned 64-bit big-endian integer from `bytes` starting at `offset`.
fn read_u64_be(bytes : Bytes, offset : Int32) -> UInt64 {
  let b0 = bytes[offset].to_int().to_uint64()
  let b1 = bytes[offset + 1].to_int().to_uint64()
  let b2 = bytes[offset + 2].to_int().to_uint64()
  let b3 = bytes[offset + 3].to_int().to_uint64()
  let b4 = bytes[offset + 4].to_int().to_uint64()
  let b5 = bytes[offset + 5].to_int().to_uint64()
  let b6 = bytes[offset + 6].to_int().to_uint64()
  let b7 = bytes[offset + 7].to_int().to_uint64()
  (b0 << 56) |
  (b1 << 48) |
  (b2 << 40) |
  (b3 << 32) |
  (b4 << 24) |
  (b5 << 16) |
  (b6 << 8) |
  b7
}

///|
/// Write an unsigned 64-bit big-endian integer into `buf` starting at `offset`.
fn write_u64_be(buf : FixedArray[Byte], offset : Int32, v : UInt64) -> Unit {
  buf[offset] = ((v >> 56) & 0xFFUL).to_byte()
  buf[offset + 1] = ((v >> 48) & 0xFFUL).to_byte()
  buf[offset + 2] = ((v >> 40) & 0xFFUL).to_byte()
  buf[offset + 3] = ((v >> 32) & 0xFFUL).to_byte()
  buf[offset + 4] = ((v >> 24) & 0xFFUL).to_byte()
  buf[offset + 5] = ((v >> 16) & 0xFFUL).to_byte()
  buf[offset + 6] = ((v >> 8) & 0xFFUL).to_byte()
  buf[offset + 7] = (v & 0xFFUL).to_byte()
}
