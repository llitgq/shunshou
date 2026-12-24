# Vendor 说明 — sherpa-onnx 静态库（语音输入依赖）

> 本文档补上 README 承诺的「Vendor 说明」。阶段 1 清场（2026-12-24）建立，
> 库文件丢失/换机时按本文档重拉。

## 用途与链接方式

- 用途：语音输入（⌥V）的离线识别引擎
- 链接：SwiftPM `systemLibrary`（`Vendor/CSherpaOnnx/`，modulemap + shim.h），
  头搜索路径与 13 个 .a 全静态链进二进制（见 `Package.swift` 的
  `swiftSettings`/`linkerSettings`，链接顺序勿动：c-api → core → onnxruntime →
  kaldi 系 → fst 系）。运行时零 dylib 依赖。

## 版本

- **实际版本：v1.12.15**（`strings lib/libsherpa-onnx-core.a` 取证，2026-12-24）
- ⚠️ `Package.swift` 原注释写「v2.0.1」，与二进制取证不符，已更正——当时注释记错

## 来源

- 上游：https://github.com/k2-fsa/sherpa-onnx 官方 releases
- 平台：macOS arm64（Apple Silicon）静态库包
- 重拉时以官方 releases 页 v1.12.15（或决定升级的新版本）的
  darwin/arm64 静态库资产为准，解开后的 `include/` 与 `lib/` 摆进本目录
  （具体资产文件名以 releases 页实际列出为准，此处不臆造）

## 目录结构

```
Vendor/
├── CSherpaOnnx/          # SwiftPM systemLibrary 封装（module.modulemap + shim.h）
└── sherpa-onnx/
    ├── include/sherpa-onnx/c-api/c-api.h   # C API 头（单文件）
    └── lib/*.a           # 13 个静态库，共 89MB
```

## SHA256 对账清单（2026-12-24 计算）

```
7fbc7c3ad6c69cf0e191d2cb35031d3c4aa6f4ec7922a081572537c31c7ff0da  libkaldi-decoder-core.a
1eac5c4384cc6b1190b276f3e22984f616190acdb4143c23dd1a77da829db06f  libkaldi-native-fbank-core.a
7f721a5395bbb884e11b2dd090c48eddb6840eb8f7c16f8e5054b42f49855403  libkissfft-float.a
589e781d544d85267be5d7e74eae68fddd40ba41bf27e9961f867378170f8802  libonnxruntime.a
cb6271b1551ad0ed4c038b8ae72c2908e6873f7512ee981fbf3304b7748fb106  libsherpa-onnx-c-api.a
20f6ecfcb834a5c20c80f23a795741f8269ecd95ddcd080d2fdbf1605fe13f03  libsherpa-onnx-core.a
b965cb9be9fb48051c0e16bf465badbe3bf05c89176e848cac215bb4844e9147  libsherpa-onnx-cxx-api.a
782d52c2c5475568f4e92bdcc8100afa256267272df217694e3e39b2646b4831  libsherpa-onnx-fst.a
eb23f157aa0a5695895ae83a72b9a944f9b68d3e897ff4cbdb7b00d0dfbefd55  libsherpa-onnx-fstfar.a
48fdbf835c0f317aca8c485485b95db4f7af8c89e4b2c28e4b244011350ba89d  libsherpa-onnx-kaldifst-core.a
9df3514af9061c83b0df798c65e27dbb3b99fe913f47047c376c6623ecf073d8  libsherpa-onnx-portaudio_static.a
d39d2199d9a249c7d37687dba612ddef036232cba836ecd4c6f781f4c60b25af  libssentencepiece_core.a
b2e9369e0603156406b37f62c2e59f0466a55d715b0ff483b18d56a6b271d7a2  libutf8proc.a
```

对账命令：`shasum -a 256 Vendor/sherpa-onnx/lib/*.a` 与上表比对；
重拉新版本后 SHA256 必然变化，需同步更新本表。

## 验证库可用

```bash
swift build -c release   # 链接全部 .a，通过即库完好
```
