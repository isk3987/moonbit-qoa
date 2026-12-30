# MoonBit QOA 项目申报书

## 1. 项目名称

MoonBit QOA：逐字节兼容 `phoboslab/qoa` 规范的纯 MoonBit 音频编解码、流式随机寻址、WAV I/O 与质量审计库（模块名 `isk3987/qoa`）

## 2. 项目简介

MoonBit QOA（`isk3987/qoa`）是开源 C 语言音频格式 **`phoboslab/qoa`（Quite OK Audio，MIT 许可证）** 的 **100% 逐字节兼容（bit-exact）纯 MoonBit 1.0 移植与工程化交付项目**。项目在零第三方运行时依赖（仅依赖 `moonbitlang/core`）、零 C FFI 的前提下，完整忠实实现了 QOA 规范的全部定点数查表（`qoa_quant_tab`、`qoa_scalefactor_tab`、`qoa_reciprocal_tab`、`qoa_dequant_tab`）、4 抽头 Sign-Sign LMS 自适应预测器与权重增长惩罚、向零外舍入定点除法 `qoa_div`、16 档 scale factor 最小均方误差搜索与大端 64-bit slice 位打包；同时向上扩展了**任意分块流式编码器（`QoaStreamEncoder`）**、**O(1) 帧级随机寻址解码器（`QoaStreamDecoder`）**、**零依赖 RIFF/WAVE 16-bit PCM 编解码器**、**纯 MoonBit FIPS 180-4 SHA-256 质量与合规审计证书（`QoaAuditCertificate`）** 以及 **零依赖波形与量化残差对比 SVG 渲染器**。项目支持 JS、Wasm-GC、Native 三个后端，基于 `moonc >= 1.0.0-rc3`，经独立 Python 3 与 C99 `gcc` 基准引擎交叉验证全部用例 **0 字节偏差**。

## 3. 项目方向与通用性说明

- **方向**：开源基础多媒体库移植 / 音频编解码与 DSP 工具链 / CI 质量门禁。
- **通用性与生态复用价值**：QOA 以极简 3.2 bits/sample（约 5 倍压缩比）、固定帧结构（每帧内嵌完整 LMS 状态支持零解码前置开销的 O(1) 帧跳转与因果切片早停解码）和透明听感著称，广泛应用于游戏引擎音效、嵌入式语音/提示音、Web/Wasm 轻量多媒体应用与离线音频处理管线。`isk3987/qoa` 不仅提供纯 MoonBit 编解码器（支持 `1..8` 声道、`1..16,777,215 Hz` 任意长度音频），还内置 `WAVE_FORMAT_PCM` 与多声道 `WAVE_FORMAT_EXTENSIBLE`（`0xFFFE`，兼容 FFmpeg/Windows 5.1/7.1 环绕声 WAV）、`PcmAudio` 生态互操作原语（原始 16-bit LE 字节流、多声道 planar 平面数组、Web Audio API 归一化 `[-1.0, 1.0]` 浮点互转）以及 `js/` CommonJS 导出与零依赖 Node CLI `tools/qoa.cjs`（支持 `encode`/`--streaming`/`decode`/`seek`/`inspect`/`audit`/`bench`/`svg`，versioned JSON schema `"moonbit.qoa.v1"`），可直接被 Web/Wasm-GC 互动音频应用、原生工具链与 CI 回归门禁复用。
- **生态查重与相邻包差异说明（2026-12-28 实时核查）**：截至 2026-12-28，实时检索全量 **4,936 包 `mooncakes.io` 索引**与公开 GitHub MoonBit 仓库，检索结果中 **0 个 QOA（Quite OK Audio）音频编解码包**。音频与相邻格式领域已有包分别覆盖：通用音频封装与 DSP（`Sakuraqwq1/moonaudio@0.3.2`）、WAV 容器工具（`Ridge-Lab/moonwavkit@0.2.0`）、无损 FLAC 编解码（`0717lee/moonflac@0.2.4`、`Sakuraqwq1/moonflac-encoder@0.7.1`）、心理声学有损编码 Opus/MP3（`LL728/moonopus@0.2.2`、`Sakuraqwq1/moonmp3-encoder@0.3.4`）、蓝牙 LE Audio LC3 编解码（`liyun6666/moon_bluetooth_lc3_codec@0.3.3`）、FFmpeg FFI 绑定（`milkbobo/ffmpeg-moonbit@0.5.0`）以及同作者 Dominic Szablewski 设计的 QOI 图像格式实现（`Asterless/MoonQOI@0.1.3`）。与上述相邻包相比：`isk3987/qoa` 专注提供极简纯整数定点 4-tap Sign-Sign LMS 音频编解码——**零 FFT/MDCT 变换开销、零 C FFI、约 5 倍压缩比、每帧自包含状态实现 O(1) 帧级随机寻址，且与上游 C `phoboslab/qoa` (`qoa.h`) 达成 0 字节偏差对齐**；通过标准 16-bit 线性 PCM（`PcmAudio`）与 RIFF/WAVE 接口，下游应用既可独立用于浏览器 Wasm-GC 游戏音效、Web 互动音频与轻量嵌入式场景，也可直接衔接 `Sakuraqwq1/moonaudio`、`Ridge-Lab/moonwavkit` 等生态音频包完成音频资产打包、按帧随机点播与构建期 SNR/SHA-256 自动化验收。

## 4. 预期使用场景

1. **浏览器 Wasm-GC / 游戏与原生应用的轻量音频编解码、生态互操作与 O(1) 随机寻址**
   通过 `encode_pcm` / `decode_qoa` 或 `QoaStreamEncoder`（支持任意不规则块长 `push_samples` + `flush` 与精确平方误差 `encoded_squared_error`）将 16-bit PCM/WAV（含 5.1/7.1 `WAVE_FORMAT_EXTENSIBLE`）压缩约 5 倍；通过 `PcmAudio::from_pcm16_le_bytes`/`to_planar`/`from_normalized_f64` 直接对接 Web Audio API 与生态音频库；播放端使用 `QoaStreamDecoder::seek_sample` 与因果切片早停 `decode_range`（及 CLI `tools/qoa.cjs seek --start 5100 --count 64`）在 O(1) 时间内精准定位任意采样区间（跨帧边界逐采样一致），无需从头解码整个音频文件。
2. **自动化音频转码、帧级结构体检与 CI SNR 回归审计门禁**
   使用 `tools/qoa.cjs encode [--streaming]/decode/seek/inspect/audit/bench` 或 `audit_roundtrip` 对音频资源执行自动化压缩，输出包含压缩比、码率（bps 与 bits/sample）、逐声道与全局 MSE/RMSE/MAE/峰值误差/SNR(dB)/PSNR(dB)、多点前向/回退流式寻址一致性、WAV 无损往返校验及 SHA-256 比特流摘要的 `QoaAuditCertificate`（严格失败关闭拒绝 `NaN`/`Inf` 阈值、声道错配与负 SNR 劣质流），配合 `--min-snr` 确定性退出码（`0`/`2`/`3`）与 `--exclusive` 原子发布接入 CI 门禁。
3. **音频量化误差诊断与教学可视化**
   调用 `render_waveform_svg` 或 `cmd/render_svg` / `tools/qoa.cjs svg` 一键输出零依赖单文件 SVG 工程图，直观对比原始 PCM 与 QOA 解码波形、自动缩放量化残差曲线（含 `±RMSE` 包络带）及 16 区间残差幅值直方图。

## 5. 已实现的核心功能与验证结果

- **100% 逐字节兼容 QOA 核心编解码器**：精确移植 `qoa.h` 全部常量、查表、Sign-Sign LMS 预测/更新、防爆音 `weights_penalty`、32-bit 定点 `qoa_div` 及大端 64-bit 打包；内层 16 档 scale factor 搜索与解码热循环采用纯 32 位位打包 + 精确 IEEE-754 双精度秩累加（零堆分配、零 `UInt64` 内层装箱），覆盖 `1..=8` 声道（单声道至 7.1 环绕）、`1..=16,777,215 Hz` 采样率与任意非整 slice/frame 尾帧，并提供带精确字节偏移的 `QoaError` 严格边界诊断。
- **流式编解码、因果早停随机寻址、全场景 RIFF/WAVE 与质量审计可视化**：提供 `QoaStreamEncoder`（与单次 `encode_pcm` 输出 0 字节差异，支持流式头 `samples=0`、回填头 `finalize_header` 与精确 `encoded_squared_error`）、`QoaStreamDecoder`（静态文件 O(1) / 变长流式文件 O(log F) 寻址、多采样率流逐帧精确时长计算与因果切片早停 `decode_range`）、兼容 `WAVE_FORMAT_PCM` 与多声道 `WAVE_FORMAT_EXTENSIBLE`（`0xFFFE` + `KSDATAFORMAT_SUBTYPE_PCM`）及跳过任意 `JUNK`/`LIST`/`INFO` 扩展块的严格失败关闭 16-bit PCM WAV 读写器、`PcmAudio` 字节流/平面数组/归一化浮点互转原语、8 类确定性合成测试信号、纯 MoonBit FIPS 180-4 SHA-256 摘要、严格失败关闭 `QoaAuditCertificate` 及 XML 安全转义 SVG 渲染器。
- **完整验证闭环**：
  - **编译器与三后端测试**：`moonc >= 1.0.0-rc3` 强校验（已在 `moonc v1.0.0-rc3+59b6157b9` / `moon 0.1.20261218` 下实测全绿）、`moon fmt --check`、冻结 `.mbti` 接口校验、全仓非测试 `.mbt` 零 `unwrap()`/`panic()`/`abort()`、**48 项** MoonBit 测试（8 项核心编解码与直接对照 `gcc -O2` 编译上游 `qoa.h` 的黄金向量测试、4 项白盒不变式、10 项对抗/多声道/WAV 扩展块与整数溢出防护测试、10 项深度一致性测试、6 项流式与生态互操作测试、5 项严格审计测试及 **5 项** `README.mbt.md` 可执行文档测试）在 `js` / `wasm-gc` / `native` 三后端 **debug 与 `--release` 双模式** `--deny-warn` 全绿通过。
  - **独立 Python 3 + C99 `gcc` 逐字节交叉验证（`verification/verify_oracle.py`）**：12 项边界/多声道/极限采样率用例（`1..5121` 样本、`1..8` 声道、`1..16777215 Hz`）、2 份经典 WAV 样例（`examples/sine_440.wav`、`examples/stereo_chord.wav`）、2 份 6ch(5.1)/8ch(7.1) `WAVE_FORMAT_EXTENSIBLE` 环绕声 WAV 以及流式编码（`samples=0`）+ 跨帧 `seek 5100+64` 均在 MoonBit 三后端、独立 Python 3 参考实现与独立 C99 `gcc` 参考实现之间达到 **0 字节 / 0 采样偏差**；全部 20 项 `cmd/audit_suite` 用例三后端比特流偏差 **0 字节**，浮点指标最大漂移仅 **`3.553e-15`**。
  - **发布包、CLI 与外部消费门禁**：通过 `.moonignore` 排除离线 `verification/` 目录，`moon package --list` + `tools/ci-package.py` 验证真包与 OSI Apache-2.0 `LICENSE` SHA-256 并拒绝 **10 项对抗变异包**（含防 `verification/` 泄露门禁）；`tools/ci-consumers.py` 通过 **35 项** Node CLI 真实子进程契约测试（含 `--streaming`、`seek` 与 5.1 `WAVE_FORMAT_EXTENSIBLE` WAV）；`tools/ci-public-consumer.py` 在隔离 `moon work` 工作区三后端实跑 `examples/public_consumer` 逐字节一致。
  - **Release 端到端实测性能（`moonc v1.0.0-rc3`，20 项全量音频审计任务含前向跨帧+回退寻址验证，5 次中位数）**：Native **`35.15 ms`**（min `29.88 ms`）、Wasm-GC **`71.87 ms`**（min `66.88 ms`）、JS **`215.37 ms`**（min `185.12 ms`）。
  - **非目标边界**：不支持非 16-bit 线性 PCM WAV（如 24-bit/32-bit PCM、IEEE Float、ADPCM 或非 PCM 的可扩展 GUID）、不支持超过 8 声道、不包含声卡硬件驱动或无损/心理声学编码器（FLAC/Opus/MP3）。

## 6. 移植忠实度与扩展说明

核心 QOA 编解码算法（查表、Sign-Sign LMS、定点除法、权重惩罚与大端 64-bit 帧/片格式）严格逐位移植自 Dominic Szablewski 的 `phoboslab/qoa`（MIT 许可证）；在此之上，流式缓冲编码器、帧索引 O(1) 随机寻址解码器、RIFF/WAVE 16-bit PCM 编解码器、8 类确定性测试信号、FIPS 180-4 SHA-256 审计证书、SVG 波形/残差可视化、Node.js CLI 封装与全量测试/验证体系均为纯 MoonBit 与独立脚本原创工程实现。

## 7. 依赖与开源合规说明

- **运行时依赖**：零第三方依赖（仅依赖标准库 `moonbitlang/core`），零 C FFI。
- **上游来源与许可归属**：移植自 `phoboslab/qoa`（`https://github.com/phoboslab/qoa`，实测对齐 `qoa.h` 提交 `bc0589710ff6aa2f50e08fb4d0a815d567bc0f3e`，`MIT License`，`Copyright (c) 2023 Dominic Szablewski`）。上游完整 MIT 版权与许可文本已逐字保留于仓库 `NOTICE` 与 `SOURCES.md`。
- **合成样例数据来源**：`signals.mbt` 中 8 类音频信号及 `examples/sine_440.wav`、`examples/stereo_chord.wav` 均为本项目数学合成的原创测试音频（Apache-2.0，经逐字节复现验证与 `signals.mbt` 100% 一致），未拷贝任何第三方受版权保护音频文件。
- **离线对照工具与包归档隔离**：`verification/verify_oracle.py` 已通过根目录 `.moonignore` 严格排除在 `mooncakes.io` 发布归档之外（由 `tools/ci-package.py` 机械守卫）；仅使用 Python 3 标准库及本项目净室原创（Apache-2.0）的临时 C99 对照脚本在离线验收临时目录运行，不拷贝、链接或随 MoonBit 包分发任何上游或第三方 C 代码。
- **本项目许可证**：`Apache-2.0`（根目录 `LICENSE` 为 OSI 官方 11,358 字节原文，SHA-256 `cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30`，CI 持续校验）。

## 8. 仓库与提交记录

- **目标仓库**：`https://github.com/isk3987/moonbit-qoa`
- **Mooncakes 模块**：`isk3987/qoa@0.2.1`（已正式发布至 [mooncakes.io](https://mooncakes.io/docs/isk3987/qoa)，支持 `moon add isk3987/qoa@0.2.1`，线上校验和 `31a79f482a67eec152b2acbeb8efca22f90a2598089864ee86ae890b12c08d94`，已配置 `.moonignore` 排除离线 `verification/` 并通过 `moon package --list` 及 10 项对抗变异归档门禁）
- **提交记录与 CI 证据**：`main` 分支按模块与验证阶段规范提交（**19 个清晰提交**，无空提交、无构建产物污染），配套完整 GitHub Actions 12 步 CI 工作流（`.github/workflows/ci.yml`，含 `moonc >= 1.0.0-rc3` 与三后端 debug + `--release` 测试），已全绿通过 CI 验收（[GitHub Actions Run 52773398314](https://github.com/isk3987/moonbit-qoa/actions/runs/52773398314)）。
