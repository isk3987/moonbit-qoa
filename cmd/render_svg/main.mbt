///|
/// Encode and decode the synthetic stereo chord signal and emit a standalone
/// SVG waveform + quantization residual comparison chart to stdout.
fn render_demo_svg() -> Result[String, @qoa.QoaError] {
  let pcm = match
    @qoa.generate_signal(
      "stereo_chord",
      samplerate=44100,
      samples_per_channel=4096,
    ) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let (_, decoded, cert) = match @qoa.audit_roundtrip(pcm) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  @qoa.render_waveform_svg(
    pcm,
    decoded,
    cert,
    title="MoonBit QOA — Stereo Chord Waveform & Residual Audit",
    channel=0,
    max_samples=600,
  )
}

///|
fn main {
  match render_demo_svg() {
    Ok(svg) => println(svg)
    Err(e) => {
      let err_out : Json = {
        "ok": ToJson::to_json(false),
        "error": ToJson::to_json(e),
      }
      println(err_out.stringify())
    }
  }
}
