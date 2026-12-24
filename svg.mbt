///|
/// Escape XML special characters so arbitrary titles/labels are safe in SVG markup.
fn xml_escape(text : String) -> String {
  let sb = StringBuilder(capacity=text.length() + 16)
  for ch in text {
    match ch {
      '&' => sb.write_string("&amp;")
      '<' => sb.write_string("&lt;")
      '>' => sb.write_string("&gt;")
      '"' => sb.write_string("&quot;")
      '\'' => sb.write_string("&#39;")
      _ => sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Format a finite floating-point number with `decimals` fixed fractional digits (1..=3).
fn fmt_fixed(v : Double, decimals : Int32) -> String {
  let scale = match decimals {
    1 => 10.0
    2 => 100.0
    _ => 1000.0
  }
  let neg = v < 0.0
  let abs_v = if neg { -v } else { v }
  let scaled = (abs_v * scale + 0.5).to_int64()
  let denom = scale.to_int64()
  let whole = scaled / denom
  let frac = scaled % denom
  let frac_str = frac.to_string()
  let sb = StringBuilder(capacity=16)
  if neg {
    sb.write_char('-')
  }
  sb.write_string(whole.to_string())
  sb.write_char('.')
  let pad = decimals - frac_str.length()
  for _ in 0..<pad {
    sb.write_char('0')
  }
  sb.write_string(frac_str)
  sb.to_string()
}

///|
/// Render a standalone, zero-dependency SVG chart comparing original 16-bit PCM against
/// QOA-decoded waveform, magnified quantization residual (`decoded - original`) with `±RMSE`
/// envelope, and residual magnitude histogram + audit metadata banner.
pub fn render_waveform_svg(
  original : PcmAudio,
  decoded : PcmAudio,
  cert : QoaAuditCertificate,
  title~ : String = "MoonBit QOA Waveform & Residual Audit",
  channel~ : Int32 = 0,
  max_samples~ : Int32 = 600,
) -> Result[String, QoaError] {
  if channel < 0 || channel >= original.channels {
    return Err(
      InvalidParameter(
        "SVG channel index " +
        channel.to_string() +
        " out of range 0..<" +
        original.channels.to_string(),
      ),
    )
  }
  if original.samples.length() != decoded.samples.length() ||
    original.channels != decoded.channels {
    return Err(
      SampleBufferLengthMismatch(
        original.samples.length(),
        decoded.samples.length(),
      ),
    )
  }
  if max_samples < 2 {
    return Err(InvalidParameter("max_samples must be >= 2"))
  }

  let orig_ch = match original.channel_samples(channel) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let dec_ch = match decoded.channel_samples(channel) {
    Ok(v) => v
    Err(e) => return Err(e)
  }
  let total_n = orig_ch.length()
  let view_n = qoa_clamp(total_n, 1, max_samples)
  let step = if total_n > view_n {
    total_n.to_double() / view_n.to_double()
  } else {
    1.0
  }

  let mut peak_res = 1
  for i in 0..<total_n {
    let diff = dec_ch[i] - orig_ch[i]
    let a = if diff < 0 { -diff } else { diff }
    if a > peak_res {
      peak_res = a
    }
  }
  let ch_rmse = if channel < cert.channel_metrics.length() {
    cert.channel_metrics[channel].rmse
  } else {
    cert.overall_rmse
  }

  // Build 16-bin residual magnitude histogram across all samples in this channel
  let bins : FixedArray[Int32] = FixedArray::make(16, 0)
  let mut max_bin = 1
  for i in 0..<total_n {
    let diff = dec_ch[i] - orig_ch[i]
    let a = if diff < 0 { -diff } else { diff }
    let b = qoa_clamp(a * 15 / peak_res, 0, 15)
    bins[b] = bins[b] + 1
    if bins[b] > max_bin {
      max_bin = bins[b]
    }
  }

  // Chart layout constants (960 x 560)
  let plot_x = 72.0
  let plot_w = 848.0
  let p1_y = 92.0
  let p1_h = 152.0
  let p1_mid = p1_y + p1_h * 0.5
  let p2_y = 282.0
  let p2_h = 128.0
  let p2_mid = p2_y + p2_h * 0.5
  let p3_y = 446.0
  let p3_h = 70.0

  // Build polyline point strings
  let orig_pts = StringBuilder(capacity=view_n * 14)
  let dec_pts = StringBuilder(capacity=view_n * 14)
  let res_pts = StringBuilder(capacity=view_n * 14)
  let denom_x = if view_n > 1 { (view_n - 1).to_double() } else { 1.0 }

  for k in 0..<view_n {
    let idx = qoa_clamp((k.to_double() * step).to_int(), 0, total_n - 1)
    let x = plot_x + k.to_double() * plot_w / denom_x
    let x_s = fmt_fixed(x, 1)

    let y_orig = p1_mid - orig_ch[idx].to_double() / 32768.0 * (p1_h * 0.45)
    let y_dec = p1_mid - dec_ch[idx].to_double() / 32768.0 * (p1_h * 0.45)
    let res_val = (dec_ch[idx] - orig_ch[idx]).to_double()
    let y_res = p2_mid - res_val / peak_res.to_double() * (p2_h * 0.44)

    if k > 0 {
      orig_pts.write_char(' ')
      dec_pts.write_char(' ')
      res_pts.write_char(' ')
    }
    orig_pts.write_string(x_s)
    orig_pts.write_char(',')
    orig_pts.write_string(fmt_fixed(y_orig, 1))

    dec_pts.write_string(x_s)
    dec_pts.write_char(',')
    dec_pts.write_string(fmt_fixed(y_dec, 1))

    res_pts.write_string(x_s)
    res_pts.write_char(',')
    res_pts.write_string(fmt_fixed(y_res, 1))
  }

  let rmse_half_px = qoa_clamp(
    (ch_rmse / peak_res.to_double() * (p2_h * 0.44)).to_int(),
    1,
    (p2_h * 0.44).to_int(),
  ).to_double()
  let badge_color = if cert.certified { "#10b981" } else { "#ef4444" }
  let badge_text = if cert.certified { "CERTIFIED" } else { "UNVERIFIED" }
  let kbps = fmt_fixed(cert.bitrate_bps / 1000.0, 1)
  let ratio_s = fmt_fixed(cert.compression_ratio, 2)
  let bps_s = fmt_fixed(cert.bits_per_sample, 2)
  let snr_s = fmt_fixed(cert.overall_snr_db, 2)
  let psnr_s = fmt_fixed(cert.overall_psnr_db, 2)
  let rmse_s = fmt_fixed(cert.overall_rmse, 2)

  let sb = StringBuilder(capacity=8192)
  sb.write_string(
    "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 960 560\" width=\"960\" height=\"560\" role=\"img\" aria-label=\"",
  )
  sb.write_string(xml_escape(title))
  sb.write_string("\">\n")
  sb.write_string("  <defs>\n")
  sb.write_string("    <style>\n")
  sb.write_string(
    "      text { font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, monospace; }\n",
  )
  sb.write_string(
    "      .title { font-size: 17px; font-weight: 700; fill: #f8fafc; }\n",
  )
  sb.write_string("      .meta { font-size: 11px; fill: #cbd5e1; }\n")
  sb.write_string(
    "      .panel-title { font-size: 12px; font-weight: 600; fill: #e2e8f0; }\n",
  )
  sb.write_string("      .axis { font-size: 10px; fill: #94a3b8; }\n")
  sb.write_string("    </style>\n")
  sb.write_string("  </defs>\n")

  // Background & header banner
  sb.write_string(
    "  <rect width=\"960\" height=\"560\" fill=\"#0f172a\" rx=\"10\" />\n",
  )
  sb.write_string(
    "  <rect x=\"0\" y=\"0\" width=\"960\" height=\"64\" fill=\"#1e293b\" rx=\"10\" />\n",
  )
  sb.write_string("  <text x=\"24\" y=\"27\" class=\"title\">")
  sb.write_string(xml_escape(title))
  sb.write_string("</text>\n")
  sb.write_string("  <text x=\"24\" y=\"48\" class=\"meta\">")
  sb.write_string(
    cert.channels.to_string() +
    "ch | " +
    cert.samplerate.to_string() +
    " Hz | " +
    cert.samples_per_channel.to_string() +
    " samples/ch | " +
    ratio_s +
    "x (" +
    bps_s +
    " bits/s, " +
    kbps +
    " kbps) | SNR " +
    snr_s +
    " dB | PSNR " +
    psnr_s +
    " dB | RMSE " +
    rmse_s +
    " | PeakErr " +
    cert.overall_max_abs_error.to_string(),
  )
  sb.write_string("</text>\n")
  sb.write_string(
    "  <rect x=\"846\" y=\"16\" width=\"94\" height=\"26\" rx=\"13\" fill=\"" +
    badge_color +
    "\" />\n",
  )
  sb.write_string(
    "  <text x=\"893\" y=\"33\" text-anchor=\"middle\" font-size=\"11\" font-weight=\"700\" fill=\"#0f172a\">" +
    badge_text +
    "</text>\n",
  )

  // Panel 1: Original vs Decoded Waveform
  sb.write_string(
    "  <text x=\"72\" y=\"84\" class=\"panel-title\">Channel " +
    channel.to_string() +
    " Waveform: Original PCM (Blue) vs QOA Decoded (Amber Dashed)</text>\n",
  )
  sb.write_string(
    "  <rect x=\"72\" y=\"92\" width=\"848\" height=\"152\" fill=\"#020617\" stroke=\"#334155\" stroke-width=\"1\" rx=\"4\" />\n",
  )
  sb.write_string(
    "  <line x1=\"72\" y1=\"" +
    fmt_fixed(p1_mid, 1) +
    "\" x2=\"920\" y2=\"" +
    fmt_fixed(p1_mid, 1) +
    "\" stroke=\"#334155\" stroke-dasharray=\"4,4\" />\n",
  )
  sb.write_string(
    "  <text x=\"64\" y=\"104\" text-anchor=\"end\" class=\"axis\">+32767</text>\n",
  )
  sb.write_string(
    "  <text x=\"64\" y=\"" +
    fmt_fixed(p1_mid + 3.0, 1) +
    "\" text-anchor=\"end\" class=\"axis\">0</text>\n",
  )
  sb.write_string(
    "  <text x=\"64\" y=\"240\" text-anchor=\"end\" class=\"axis\">-32768</text>\n",
  )
  sb.write_string(
    "  <polyline fill=\"none\" stroke=\"#38bdf8\" stroke-width=\"1.6\" points=\"" +
    orig_pts.to_string() +
    "\" />\n",
  )
  sb.write_string(
    "  <polyline fill=\"none\" stroke=\"#f59e0b\" stroke-width=\"1.2\" stroke-dasharray=\"4,2\" points=\"" +
    dec_pts.to_string() +
    "\" />\n",
  )

  // Panel 2: Quantization Residual
  sb.write_string(
    "  <text x=\"72\" y=\"274\" class=\"panel-title\">Quantization Residual (Decoded - Original) | Auto-Scaled +- " +
    peak_res.to_string() +
    " LSB | Shaded +-RMSE (" +
    fmt_fixed(ch_rmse, 2) +
    ")</text>\n",
  )
  sb.write_string(
    "  <rect x=\"72\" y=\"282\" width=\"848\" height=\"128\" fill=\"#020617\" stroke=\"#334155\" stroke-width=\"1\" rx=\"4\" />\n",
  )
  sb.write_string(
    "  <rect x=\"72\" y=\"" +
    fmt_fixed(p2_mid - rmse_half_px, 1) +
    "\" width=\"848\" height=\"" +
    fmt_fixed(rmse_half_px * 2.0, 1) +
    "\" fill=\"#22c55e\" fill-opacity=\"0.16\" />\n",
  )
  sb.write_string(
    "  <line x1=\"72\" y1=\"" +
    fmt_fixed(p2_mid, 1) +
    "\" x2=\"920\" y2=\"" +
    fmt_fixed(p2_mid, 1) +
    "\" stroke=\"#334155\" stroke-dasharray=\"4,4\" />\n",
  )
  sb.write_string(
    "  <text x=\"64\" y=\"294\" text-anchor=\"end\" class=\"axis\">+" +
    peak_res.to_string() +
    "</text>\n",
  )
  sb.write_string(
    "  <text x=\"64\" y=\"" +
    fmt_fixed(p2_mid + 3.0, 1) +
    "\" text-anchor=\"end\" class=\"axis\">0</text>\n",
  )
  sb.write_string(
    "  <text x=\"64\" y=\"406\" text-anchor=\"end\" class=\"axis\">-" +
    peak_res.to_string() +
    "</text>\n",
  )
  sb.write_string(
    "  <polyline fill=\"none\" stroke=\"#f43f5e\" stroke-width=\"1.2\" points=\"" +
    res_pts.to_string() +
    "\" />\n",
  )

  // Panel 3: Residual Magnitude Distribution Histogram
  sb.write_string(
    "  <text x=\"72\" y=\"438\" class=\"panel-title\">|Residual| Distribution Histogram (16 Bins, 0 to " +
    peak_res.to_string() +
    " LSB)</text>\n",
  )
  sb.write_string(
    "  <rect x=\"72\" y=\"446\" width=\"848\" height=\"70\" fill=\"#020617\" stroke=\"#334155\" stroke-width=\"1\" rx=\"4\" />\n",
  )
  let bar_slot = plot_w / 16.0
  for b in 0..<16 {
    let frac = bins[b].to_double() / max_bin.to_double()
    let bh = frac * (p3_h - 10.0)
    let bx = plot_x + b.to_double() * bar_slot + 4.0
    let by = p3_y + p3_h - 4.0 - bh
    sb.write_string(
      "  <rect x=\"" +
      fmt_fixed(bx, 1) +
      "\" y=\"" +
      fmt_fixed(by, 1) +
      "\" width=\"" +
      fmt_fixed(bar_slot - 8.0, 1) +
      "\" height=\"" +
      fmt_fixed(bh, 1) +
      "\" fill=\"#818cf8\" rx=\"2\" />\n",
    )
  }

  // Footer with SHA-256 digest
  sb.write_string(
    "  <text x=\"72\" y=\"542\" class=\"axis\">QOA SHA-256: " +
    cert.qoa_sha256_hex +
    " | Frames: " +
    cert.total_frames.to_string() +
    " | Slices: " +
    cert.total_slices.to_string() +
    " | Bytes: " +
    cert.qoa_bytes.to_string() +
    " / " +
    cert.pcm_bytes.to_string() +
    "</text>\n",
  )
  sb.write_string("</svg>\n")
  Ok(sb.to_string())
}
