import Foundation
import AppKit

// 语音模型下载器（v22）：两个模型独立管理，走 GitHub release 直链，失败自动切
// gh-proxy 镜像（2026-11-15 实测：直连大文件限速 ~100KB/s、gh-proxy 2.3MB/s、
// hf-mirror 1.2KB/s 判死）。下载完成后 tar 解压、只留模型文件、删临时包。
// 状态：missing → downloading(进度) → ready；删除回 missing。
// 目录：ConfigStore.voiceModelDirPath（默认 ~/Library/Application Support/Shunshou/models，
// 本机开发可指向 A4-Models--模型库，宪章权重唯一存放地）。

@MainActor
final class ModelDownloader: NSObject, ObservableObject {
    static let shared = ModelDownloader()

    enum Phase: Equatable {
        case missing
        case downloading(Double)   // 0~1
        case ready
        case failed(String)
    }

    struct Asset {
        let id: String
        let displayName: String
        let sizeLabel: String
        let archiveURL: String          // GitHub 直连完整 URL（两模型不同 tag：asr-models / punctuation-models）
        let archiveBytes: Int64
        let subDir: String              // models/ 下的子目录
        let keepFiles: [String: String] // 包内文件名 → 落盘文件名

        static let asr = Asset(
            id: "asr", displayName: "语音识别模型（SenseVoice INT8）", sizeLabel: "158MB 压缩包",
            archiveURL: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09.tar.bz2",
            archiveBytes: 165_675_008,
            subDir: "sense-voice-int8",
            keepFiles: ["model.int8.onnx": "model.int8.onnx", "tokens.txt": "tokens.txt"])

        // 实测（2026-11-15）：标点包不在 asr-models tag 下，真身是 punctuation-models tag
        // （asr-models 下挂它 404）；直连与 gh-proxy 均 200。
        // 包内文件名是 model.int8.onnx（不是 model.onnx）——2026-11-15 下载实翻车；
        // 落盘统一改名 model.onnx（punctModelPath 不用跟着变）。
        static let punct = Asset(
            id: "punct", displayName: "标点恢复模型（可选，62MB）", sizeLabel: "62MB 压缩包",
            archiveURL: "https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8.tar.bz2",
            archiveBytes: 64_717_756,
            subDir: "punct-int8",
            keepFiles: ["model.int8.onnx": "model.onnx"])

        // 精准模型（2026-11-16 双模型线，用户拍板"慢一点换精准"）：FireRedASR2 CTC int8。
        // 第三方评测（171 真人+1000 TTS 音频）中文 CER 全场第一档，比 SenseVoice 错误约减半；
        // CPU 推理慢数倍（用户接受）。CTC 单模型（AED 版双文件且 800MB+）。
        // 包内文件名与 C API 走 fire_red_asr_ctc 段——官方 swift-api-examples/fire-red-asr-ctc.swift 确认。
        static let firered = Asset(
            id: "firered", displayName: "精准识别模型（FireRedASR2 INT8，可选）", sizeLabel: "496MB 压缩包",
            archiveURL: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-fire-red-asr2-ctc-zh_en-int8-2026-02-25.tar.bz2",
            archiveBytes: 520_093_697,
            subDir: "fire-red-asr2-ctc-int8",
            keepFiles: ["model.int8.onnx": "model.int8.onnx", "tokens.txt": "tokens.txt"])

        static let all: [Asset] = [.asr, .firered, .punct]
    }

    @Published private(set) var phases: [String: Phase] = [:]   // asset.id → phase

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private lazy var session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 3600
        return URLSession(configuration: cfg, delegate: nil, delegateQueue: nil)
    }()

    override private init() {
        super.init()
        for a in Asset.all { phases[a.id] = Self.isOnDisk(a) ? .ready : .missing }
    }

    /// 存储目录变更等场景重算状态（下载中的资产不动）
    func refreshAvailability() {
        for a in Asset.all where phases[a.id]?.isDownloading != true {
            phases[a.id] = Self.isOnDisk(a) ? .ready : .missing
        }
    }

    // MARK: 路径

    nonisolated static func modelsRoot() -> String { ConfigStore.shared.voiceModelDirPath }

    nonisolated static func modelDir(_ a: Asset) -> String {
        modelsRoot() + "/" + a.subDir
    }

    /// ASR 模型文件路径（VoiceEngine 加载用）
    static var senseVoiceModelPath: String? {
        let p = modelDir(.asr) + "/model.int8.onnx"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }
    static var tokensPath: String? {
        let p = modelDir(.asr) + "/tokens.txt"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }
    /// 标点模型文件路径（可选）。nonisolated：纯路径计算（FileManager 只读检查），后台加载闭包直接取
    nonisolated static var punctModelPath: String? {
        let p = modelDir(.punct) + "/model.onnx"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }
    /// 精准模型（FireRedASR2 CTC）文件路径（2026-11-16 双模型线）
    static var fireRedModelPath: String? {
        let p = modelDir(.firered) + "/model.int8.onnx"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }
    static var fireRedTokensPath: String? {
        let p = modelDir(.firered) + "/tokens.txt"
        return FileManager.default.fileExists(atPath: p) ? p : nil
    }

    static func isOnDisk(_ a: Asset) -> Bool {
        for keep in a.keepFiles.values {
            guard FileManager.default.fileExists(atPath: modelDir(a) + "/" + keep) else { return false }
        }
        return true
    }

    // MARK: 下载（GitHub 直连 → gh-proxy 镜像，两源重试）

    func download(_ a: Asset) {
        guard phases[a.id]?.isDownloading != true else { return }
        phases[a.id] = .downloading(0)
        // GitHub 直连 → gh-proxy 镜像兜底（2026-11-15 实测 gh-proxy 对大文件不限速）
        let urls = [
            a.archiveURL,
            "https://gh-proxy.com/" + a.archiveURL,
        ]
        tryDownload(a, urls: urls, index: 0)
    }

    private func tryDownload(_ a: Asset, urls: [String], index: Int) {
        guard index < urls.count else {
            phases[a.id] = .failed("两个源都失败了，检查网络后重试")
            return
        }
        let url = URL(string: urls[index])!
        NSLog("[shunshou] 语音模型下载开始：%@（源 %d）", a.id, index + 1)
        let task = session.downloadTask(with: url) { [weak self] tmp, resp, err in
            Task { @MainActor in
                guard let self else { return }
                if let tmp, let http = resp as? HTTPURLResponse, http.statusCode == 200 {
                    self.extract(a, archive: tmp)
                } else {
                    let why = err?.localizedDescription ?? "HTTP \(String(describing: (resp as? HTTPURLResponse)?.statusCode))"
                    NSLog("[shunshou] 语音模型下载失败（源 %d）：%@", index + 1, why)
                    self.tryDownload(a, urls: urls, index: index + 1)
                }
            }
        }
        // 进度回调：KVO 观测 countOfBytesReceived（downloadTask 闭包版无 delegate 回调）
        task.progress.addObserver(self, forKeyPath: "fractionCompleted", options: [.initial], context: nil)
        tasks[a.id] = task
        task.resume()
    }

    override nonisolated func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                           change: [NSKeyValueChangeKey: Any]?,
                                           context: UnsafeMutableRawPointer?) {
        if keyPath == "fractionCompleted", let progress = object as? Progress {
            let f = progress.fractionCompleted
            Task { @MainActor in
                for (id, task) in self.tasks where task.progress === progress {
                    self.phases[id] = .downloading(f)
                }
            }
        }
    }

    func cancel(_ a: Asset) {
        tasks[a.id]?.cancel()
        tasks[a.id]?.progress.removeObserver(self, forKeyPath: "fractionCompleted")
        tasks[a.id] = nil
        phases[a.id] = Self.isOnDisk(a) ? .ready : .missing
    }

    func delete(_ a: Asset) {
        cancel(a)
        let dir = Self.modelDir(a)
        try? FileManager.default.removeItem(atPath: dir)
        phases[a.id] = .missing
        NSLog("[shunshou] 语音模型已删除：%@", a.id)
    }

    // MARK: 解压落位（2026-11-21 修：496MB bz2 单核解压几十秒，之前同步跑在主线程
    // 把整个 app（菜单栏/面板）冻成菊花——解压挪 global 队列，完了回主线程只做状态收尾）

    private func extract(_ a: Asset, archive tmp: URL) {
        let dir = Self.modelDir(a)
        let work = Self.modelsRoot() + "/.extract-\(a.id)"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let error = Self.doExtract(a, archive: tmp, dir: dir, work: work)
            Task { @MainActor in self?.finishExtract(a, dir: dir, work: work, error: error) }
        }
    }

    /// 纯后台段：挪包 + tar 解压 + 挑 keepFiles 落位 + 清 work（包内有一层目录：包名/文件）。
    /// 返回 nil=成功；非 nil=失败原因。不碰任何 MainActor 状态。
    private nonisolated static func doExtract(_ a: Asset, archive tmp: URL,
                                              dir: String, work: String) -> String? {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? fm.removeItem(atPath: work)
        try? fm.createDirectory(atPath: work, withIntermediateDirectories: true)
        // tar xjf 解压（临时包挪进 work 里解，macOS 自带 bsdtar 处理 bz2）
        let localArchive = work + "/pkg.tar.bz2"
        do {
            try fm.moveItem(at: tmp, to: URL(fileURLWithPath: localArchive))
        } catch {
            return "挪包失败：\(error.localizedDescription)"
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        p.arguments = ["-xjf", localArchive, "-C", work]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = pipe
        do {
            try p.run()
        } catch {
            return "解压启动失败：\(error.localizedDescription)"
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            return "解压失败（tar 退出码 \(p.terminationStatus)）"
        }
        // 两阶段落位（阶段3#5 修先删后移血案：旧代码 try? removeItem 删旧模型后再
        // try? moveItem，失败被吞 → 模型没了还报成功）。第一阶段全部暂存 .new，
        // 任何失败即中止且旧模型分毫未动；第二阶段同目录换名交接，单文件可回滚。
        // 同目录 rename 极少失败（磁盘满已在第一阶段被拦），中途失败会留下部分
        // 新旧混合 → 报错 + phases=.failed，用户重下即全量重来。
        var staged: [(dest: String, found: String)] = []
        for (inner, dest) in a.keepFiles {
            let found = fm.enumerator(atPath: work)?.compactMap { $0 as? String }
                .last { ($0 as NSString).lastPathComponent == inner }
            guard let found else {
                for s in staged { try? fm.removeItem(atPath: dir + "/" + s.dest + ".new") }
                return "包里没找到 \(inner)"
            }
            let newTmp = dir + "/" + dest + ".new"
            try? fm.removeItem(atPath: newTmp)
            do {
                try fm.moveItem(atPath: work + "/" + found, toPath: newTmp)
            } catch {
                for s in staged { try? fm.removeItem(atPath: dir + "/" + s.dest + ".new") }
                return "暂存 \(dest) 失败：\(error.localizedDescription)（旧模型未动）"
            }
            staged.append((dest, found))
        }
        for s in staged {
            let destPath = dir + "/" + s.dest
            let newTmp = destPath + ".new"
            let oldTmp = destPath + ".old"
            do {
                try? fm.removeItem(atPath: oldTmp)
                if fm.fileExists(atPath: destPath) {
                    try fm.moveItem(atPath: destPath, toPath: oldTmp)
                }
                try fm.moveItem(atPath: newTmp, toPath: destPath)
                try? fm.removeItem(atPath: oldTmp)
            } catch {
                if !fm.fileExists(atPath: destPath), fm.fileExists(atPath: oldTmp) {
                    try? fm.moveItem(atPath: oldTmp, toPath: destPath)   // 回滚保旧
                }
                try? fm.removeItem(atPath: newTmp)
                return "落位 \(s.dest) 失败：\(error.localizedDescription)（旧文件已保留，可重试下载）"
            }
        }
        try? fm.removeItem(atPath: work)   // 成功路径顺手清；失败路径留给 finishExtract 清
        return nil
    }

    @MainActor
    private func finishExtract(_ a: Asset, dir: String, work: String, error: String?) {
        if let error {
            try? FileManager.default.removeItem(atPath: work)
            phases[a.id] = .failed(error)
            return
        }
        phases[a.id] = .ready
        NSLog("[shunshou] 语音模型就位：%@ → %@", a.id, dir)
        VoiceEngine.shared.modelAvailabilityChanged()
    }
}

extension ModelDownloader.Phase {
    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }
}
