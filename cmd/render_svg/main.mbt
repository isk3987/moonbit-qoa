///|
/// Encode and decode the synthetic stereo chord signal and emit a standalone
/// SVG waveform + quantization residual comparison chart to stdout.
fn main {
  let pcm = @qoa.generate_signal(
    "stereo_chord",
    samplerate=44100,
    samples_per_channel=4096,
  ).unwrap()
  let (_, decoded, cert) = @qoa.audit_roundtrip(pcm).unwrap()
  let svg = @qoa.render_waveform_svg(
    pcm,
    decoded,
    cert,
    title="MoonBit QOA — Stereo Chord Waveform & Residual Audit",
    channel=0,
    max_samples=600,
  ).unwrap()
  println(svg)
}
