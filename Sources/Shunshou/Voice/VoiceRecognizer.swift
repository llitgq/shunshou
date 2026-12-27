import Foundation
import CSherpaOnnx

// sherpa-onnx C API 封装（v22）：SenseVoice 离线识别 + 可选标点。
// 全静态链接（Package.swift → CSherpaOnnx systemLibrary），运行时零 dylib。
// 生命周期：load()（懒加载）→ transcribe/punctuate → release()（销毁即归还内存，下次重建）。
// 线程安全（2026-11-16）：load 已后台化（录音先起，模型背后就绪），所有句柄操作走
// stateQueue 串行——后台 load / 识别线程 / 主线程 release 三方不再竞态。
// 参数定案来自 2026-11-15 本机实测 + Cadenza 生产经验：
//   language="zh" 显式普通话（auto 短句误判日韩，21%→12% 错误率）、use_itn=1、threads=2

final class VoiceRecognizer {
    // c-api.h 里句柄类型是纯前置声明（struct 无定义），ClangImporter 不生成该类型，
    // 相关 API 在 Swift 侧统一落为 OpaquePointer
    private var recognizer: OpaquePointer?
    private var punct: OpaquePointer?
    private let stateQueue = DispatchQueue(label: "shunshou.voice.recognizer")
    private(set) var loaded = false

    /// 识别模型二选一（2026-11-16 双模型线）：
    /// senseVoice=极速（默认）；fireRedCtc=精准 FireRedASR2 CTC（CER 约减半，CPU 慢数倍）
    enum ModelKind { case senseVoice, fireRedCtc }
    private(set) var activeKind: ModelKind = .senseVoice

    /// 加载 ASR（必须）+ 标点（可选，模型在才建）。可从后台线程调（stateQueue 串行保护）
    func load(asrModel: String, tokens: String, punctModel: String?, kind: ModelKind = .senseVoice) throws {
        try stateQueue.sync {
            releaseLocked()
            // 雷点修复（阶段3#4）：模型残缺/截断时 sherpa-onnx C 库内部直接 exit(-1)
            // 杀掉整个进程（nm 取证 _exit 符号），guard let 挡不住——必须在进 C 层前拦。
            // 阈值故意保守（远低于真实体积）：拦残缺/空文件，不误伤合法模型。
            // 「下载中断的截断归档」由 ModelDownloader 侧保证（解压完整才落盘）。
            try Self.validateModelFile(asrModel, minBytes: 10 << 20, what: "识别模型")
            try Self.validateModelFile(tokens, minBytes: 1024, what: "tokens")
            if let pm = punctModel { try Self.validateModelFile(pm, minBytes: 1 << 20, what: "标点模型") }
            let modelC = strdup(asrModel)
        let tokensC = strdup(tokens)
        let langC = strdup("zh")
        let providerC = strdup("cpu")
        let decodeC = strdup("greedy_search")
        defer { free(modelC); free(tokensC); free(langC); free(providerC); free(decodeC) }

        var cfg = SherpaOnnxOfflineRecognizerConfig()
        cfg.feat_config.sample_rate = 16000
        cfg.feat_config.feature_dim = 80
        cfg.model_config.tokens = UnsafePointer(tokensC)
        cfg.model_config.num_threads = 2
        cfg.model_config.provider = UnsafePointer(providerC)
        switch kind {
        case .senseVoice:
            // language="zh" 显式普通话（auto 短句误判日韩，21%→12% 错误率）；use_itn 数字归一
            cfg.model_config.sense_voice.model = UnsafePointer(modelC)
            cfg.model_config.sense_voice.language = UnsafePointer(langC)
            cfg.model_config.sense_voice.use_itn = 1
        case .fireRedCtc:
            cfg.model_config.fire_red_asr_ctc.model = UnsafePointer(modelC)
        }
        cfg.decoding_method = UnsafePointer(decodeC)

        guard let rec = SherpaOnnxCreateOfflineRecognizer(&cfg) else {
            throw VoiceError.loadFailed("sherpa-onnx 创建识别器失败（模型文件无效？）")
        }
        recognizer = rec
        loaded = true
        activeKind = kind

        if let pm = punctModel {
            let pmC = strdup(pm)
            let prov2 = strdup("cpu")
            defer { free(pmC); free(prov2) }
            var pcfg = SherpaOnnxOfflinePunctuationConfig()
            pcfg.model.ct_transformer = UnsafePointer(pmC)
            pcfg.model.num_threads = 2
            pcfg.model.provider = UnsafePointer(prov2)
            if let p = SherpaOnnxCreateOfflinePunctuation(&pcfg) {
                punct = p
            } else {
                NSLog("[shunshou] 标点模型加载失败（忽略，无标点输出）")
            }
        }
        NSLog("[shunshou] 语音识别器已加载（punct=\(punct != nil ? "y" : "n")）")
        }
    }

    /// C 层前置校验：文件存在且非明显截断（下载中断残留的典型形态是远小于正常体积）
    private static func validateModelFile(_ path: String, minBytes: Int, what: String) throws {
        let attrs = try? FileManager.default.attributesOfItem(atPath: path)
        let size = (attrs?[.size] as? Int) ?? 0
        guard size >= minBytes else {
            throw VoiceError.loadFailed("\(what)缺失或残缺（\(URL(fileURLWithPath: path).lastPathComponent)，\(size) 字节）——请到设置→语音重新下载模型")
        }
    }

    func release() {
        stateQueue.sync { releaseLocked() }
    }

    /// 只在 stateQueue 内调（load/release 均走它）
    private func releaseLocked() {
        if let r = recognizer { SherpaOnnxDestroyOfflineRecognizer(r); recognizer = nil }
        if let p = punct { SherpaOnnxDestroyOfflinePunctuation(p); punct = nil }
        loaded = false
    }

    deinit { release() }

    /// 16kHz 单声道裸样本 → 识别文本（耗时 ~0.1s/10s 音频，后台队列调用）
    func transcribe(samples: [Float]) -> String? {
        stateQueue.sync {
        guard let rec = recognizer, !samples.isEmpty else { return nil }
        guard let stream = SherpaOnnxCreateOfflineStream(rec) else { return nil }
        defer { SherpaOnnxDestroyOfflineStream(stream) }
        samples.withUnsafeBufferPointer { buf in
            SherpaOnnxAcceptWaveformOffline(stream, 16000, buf.baseAddress, Int32(samples.count))
        }
        SherpaOnnxDecodeOfflineStream(rec, stream)
        guard let result = SherpaOnnxGetOfflineStreamResult(stream) else { return nil }
        defer { SherpaOnnxDestroyOfflineRecognizerResult(result) }
        guard let textC = result.pointee.text else { return nil }
        let out = String(cString: textC).trimmingCharacters(in: .whitespacesAndNewlines)
        return activeKind == .fireRedCtc ? Self.cleanCtcOutput(out) : out
        }
    }

    /// FireRedASR2-CTC 输出净化（2026-11-16）：sherpa 解码不滤特殊 token——
    /// 静音会吐 `<sil>`（含 `< sil >` 带空格变体），噪声/犹豫段冒英文子词碎片（S 之类）。
    /// 整段只剩单字母或空 → 返回 nil（上层丢段，不注入）。只对精准档生效，极速档零改动。
    private static func cleanCtcOutput(_ s: String) -> String? {
        guard let re = try? NSRegularExpression(
            pattern: "<\\s*/?\\s*(?:sil|blank|unk|unk_lang2?|pad|sos|eos|s)\\s*>",
            options: .caseInsensitive) else { return s }
        var t = re.stringByReplacingMatches(in: s, options: [],
                                            range: NSRange(s.startIndex..., in: s),
                                            withTemplate: " ")
        t = t.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.joined(separator: " ")
        guard !t.isEmpty else { return nil }
        // 整段只剩孤零零一个英文字母 = 噪声碎片段（两个字母以上如 OK 是真说的，保留）
        if t.count == 1, t.utf8.first.flatMap({ (65...90).contains($0) || (97...122).contains($0) }) == true {
            return nil
        }
        return t
    }

    /// 标点恢复（未加载标点模型时原样返回）
    func punctuate(_ text: String) -> String {
        stateQueue.sync {
        guard let p = punct else { return text }
        guard let out = SherpaOfflinePunctuationAddPunct(p, text) else { return text }
        defer { SherpaOfflinePunctuationFreeText(out) }
        return String(cString: out)
        }
    }

    enum VoiceError: LocalizedError {
        case loadFailed(String)
        var errorDescription: String? {
            if case .loadFailed(let m) = self { return m }
            return nil
        }
    }
}
