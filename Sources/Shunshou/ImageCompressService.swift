import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// 图片压缩引擎（插件式第五功能，对标 ImageOptim 的本地压缩）：
// 不重造算法，调成熟开源 CLI——PNG=pngquant（视觉无损减色，通常省 60-80%）、
// JPEG=mozjpeg cjpeg（重编码，省 10-30%）、GIF=gifsicle（O3 无损）。
// CLI 路径解析顺序：app bundle 内 Resources/cli/（发布形态，零依赖）→ /opt/homebrew/bin（开发形态）。
// 两种落盘模式（同 ImageOptim）：replace=替换源文件（原件进废纸篓可恢复）、saveAs=另存「-压缩」后缀。
// 「预览重截变小」的等效实现也在数据层：CLI 重编码同样丢掉冗余 alpha/元数据/低效压缩历史，
// 且不经过屏幕渲染，无 Retina 缩放清晰度损失。

enum CompressMode: String, CaseIterable, Identifiable {
    case replace   // 替换源文件（原件进废纸篓，可恢复）
    case saveAs    // 另存为「原名-压缩.ext」

    var id: String { rawValue }
    var label: String {
        switch self {
        case .replace: return "替换源文件"
        case .saveAs: return "另存为副本"
        }
    }
    var hint: String {
        switch self {
        case .replace: return "原件进废纸篓，可恢复"
        case .saveAs: return "同目录多出一份压缩版"
        }
    }
}

struct CompressResult: Identifiable {
    let id = UUID()
    let url: URL
    let originalSize: Int
    var newSize: Int?            // nil=失败或没变小
    var message: String          // 逐文件状态文案
    var saved: Bool = false      // 是否已落盘（替换或另存都算）
    var isRunning: Bool = true

    /// 省 62% 这类百分比文案
    var ratioText: String {
        guard let n = newSize, originalSize > 0 else { return "" }
        let pct = Int((1.0 - Double(n) / Double(originalSize)) * 100)
        return pct > 0 ? "省 \(pct)%" : "基本不变"
    }
}

/// 压缩/转换全局并发闸（压缩窗+转换窗共用一个额度）：
/// 批量拖入几十个文件时每个 entry 各起一个 Task，CLI/ImageIO 全部同时开跑会把机器拖死。
/// 闸放服务层而不是窗口层：两个窗口共享额度，语义=「整机最多同时压 2 张」；
/// entry 初始文案「排队中…」天然匹配排队语义，UI 零改动。
private actor CompressGate {
    static let shared = CompressGate()
    private let permits = 2
    private var running = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        if running < permits {
            running += 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// 释放名额：有等待者则直接转交（running 不减），否则归还
    func release() {
        if !waiters.isEmpty {
            waiters.removeFirst().resume()
        } else {
            running -= 1
        }
    }
}

@MainActor
final class ImageCompressService: ObservableObject {
    static let shared = ImageCompressService()

    private let brewBin = "/opt/homebrew/bin"

    // CLI 探测：bundle 优先，brew 兜底（缓存一次结果）
    // mozjpeg 是 keg-only：cjpeg 不进 /opt/homebrew/bin，须直接指向 opt 路径
    private let extraPaths = ["cjpeg": "/opt/homebrew/opt/mozjpeg/bin/cjpeg"]
    private var cache: [String: String?] = [:]
    private func locate(_ name: String) -> String? {
        if let hit = cache[name] { return hit }
        // 同名不同命血案（2026-11-14 实测）：/opt/homebrew/bin/cjpeg 可能是 jpeg-turbo 的
        // （brew 装依赖时顺手链入），它读不出部分标准 JPEG（报 Unrecognized input file format）。
        // 压缩算法我们要的也是 mozjpeg 的 trellis——所以 extraPaths 的精确路径优先于 brew bin。
        var candidates: [String?] = [Bundle.main.resourceURL?.appendingPathComponent("cli/\(name)").path]
        if let extra = extraPaths[name] { candidates.append(extra) }
        candidates.append("\(brewBin)/\(name)")
        let path = candidates.compactMap { $0 }.first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
        cache[name] = path
        return path
    }

    var missingTools: [String] {
        ["pngquant", "cjpeg", "gifsicle", "cwebp"].filter { locate($0) == nil }
    }

    /// 单文件压缩入口。异步起 CLI，压到临时文件，成功且变小才落盘。
    /// 并发闸外壳：批量拖入时排队（最多 2 个同时在压），本体在 compressInner。
    func compress(_ url: URL, mode: CompressMode) async -> CompressResult {
        await CompressGate.shared.acquire()
        let r = await compressInner(url, mode: mode)
        await CompressGate.shared.release()
        return r
    }

    private func compressInner(_ url: URL, mode: CompressMode) async -> CompressResult {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let originalSize = (attrs?[.size] as? Int) ?? 0
        var result = CompressResult(url: url, originalSize: originalSize, message: "压缩中…")
        guard originalSize > 0, FileManager.default.isReadableFile(atPath: url.path) else {
            result.isRunning = false
            result.message = "无法读取文件（权限受限）"
            return result
        }

        let ext = url.pathExtension.lowercased()
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("shunshou-c-\(UUID().uuidString).\(ext)")

        // ── 分流一：系统格式走 ImageIO 重编码通道（零外部依赖）——webp/heic/tiff ──
        // 重编码同样丢元数据/冗余（「预览重截变小」的数据层等效），质量可调
        let ioQuality: Double? = {
            switch ext {
            case "heic", "heif": return 0.75
            case "tiff", "tif": return 0.85
            default: return nil
            }
        }()

        if let q = ioQuality {
            let ok = await runImageIO { try Self.reencode(src: url, dst: tmp, quality: q) }
            guard ok, FileManager.default.fileExists(atPath: tmp.path) else {
                try? FileManager.default.removeItem(at: tmp)
                result.isRunning = false
                result.message = "压缩失败（ImageIO）"
                return result
            }
        } else {
            // ── 分流二：专业 CLI——png/jpg/gif ──
            let tool: String
            let args: [String]
            switch ext {
            case "png":
                guard let bin = locate("pngquant") else {
                    result.message = "缺 pngquant（brew install pngquant）"; result.isRunning = false; return result
                }
                tool = bin
                // --quality=60-85：低于 60 不输出（exit 99）→ 视为已是最优；--speed=1 最慢最好；--strip 丢元数据
                args = ["--quality=60-85", "--speed=1", "--strip", "--force", "--output"]
            case "jpg", "jpeg":
                guard let bin = locate("cjpeg") else {
                    result.message = "缺 mozjpeg（brew install mozjpeg）"; result.isRunning = false; return result
                }
                tool = bin
                args = ["-quality", "82", "-outfile"]
            case "gif":
                guard let bin = locate("gifsicle") else {
                    result.message = "缺 gifsicle（brew install gifsicle）"; result.isRunning = false; return result
                }
                tool = bin
                args = ["-O3", "--colors", "256", "-o"]
            case "webp":
                // macOS ImageIO 只能读 webp 不能写——编码必须 cwebp（libwebp）
                guard let bin = locate("cwebp") else {
                    result.message = "缺 cwebp（brew install libwebp）"; result.isRunning = false; return result
                }
                tool = bin
                // cwebp 语法是「输入 -o 输出」（与其他工具相反），参数整体自组
                args = ["-q", "80", "-quiet", url.path, "-o", tmp.path]
            default:
                result.message = "暂不支持 .\(ext)（PNG/JPG/GIF/WebP/HEIC/TIFF）"; result.isRunning = false; return result
            }

            let (exit, stderr) = await runProcess(tool, args: ext == "webp" ? args : args + [tmp.path, url.path])
            // exit 99 = pngquant 质量不达标拒绝输出（原文件已经够优）——不是错误
            guard exit == 0, FileManager.default.fileExists(atPath: tmp.path) else {
                try? FileManager.default.removeItem(at: tmp)
                result.isRunning = false
                if exit == 99 {
                    result.message = "已是最优，跳过"
                } else {
                    let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(140)
                    result.message = detail.isEmpty ? "压缩失败（exit \(exit)）" : "失败：\(detail)"
                    NSLog("[shunshou] 压缩失败 \(url.lastPathComponent) exit=\(exit) stderr=\(stderr)")
                }
                return result
            }
        }

        let newAttrs = try? FileManager.default.attributesOfItem(atPath: tmp.path)
        let newSize = (newAttrs?[.size] as? Int) ?? 0
        guard newSize > 0, newSize < originalSize else {
            try? FileManager.default.removeItem(at: tmp)
            result.isRunning = false
            result.message = "已是最优，跳过"
            result.newSize = originalSize
            return result
        }

        // 落盘：替换（原件进废纸篓）或另存（-压缩 后缀，重名加序号）
        do {
            let finalURL: URL
            switch mode {
            case .replace:
                var trashed: NSURL?
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
                try FileManager.default.moveItem(at: tmp, to: url)
                finalURL = url
            case .saveAs:
                var target = url.deletingPathExtension()
                target = URL(fileURLWithPath: target.path + "-压缩." + ext)
                var n = 2
                while FileManager.default.fileExists(atPath: target.path) {
                    let base = url.deletingPathExtension().lastPathComponent
                    target = URL(fileURLWithPath: url.deletingLastPathComponent()
                        .appendingPathComponent("\(base)-压缩-\(n).\(ext)").path)
                    n += 1
                }
                try FileManager.default.moveItem(at: tmp, to: target)
                finalURL = target
            }
            result.isRunning = false
            result.saved = true
            result.newSize = newSize
            result.message = mode == .replace ? "已替换原件" : "已存「\(finalURL.lastPathComponent)」"
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            result.isRunning = false
            result.message = "落盘失败：\(error.localizedDescription)"
        }
        return result
    }

    /// CLI 子进程：后台队列起 Process，async 返回 (exitCode, stderr)——失败时 stderr 上屏给用户。
    /// 60s 看门狗（阶段3#8）：CLI 卡死（损坏大图/CLI bug）不再无限占住并发闸名额。
    private func runProcess(_ launchPath: String, args: [String]) async -> (Int32, String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: launchPath)
                p.arguments = args
                p.standardOutput = FileHandle.nullDevice
                let errPipe = Pipe()
                p.standardError = errPipe
                do {
                    try p.run()
                } catch {
                    cont.resume(returning: (-1, error.localizedDescription))
                    return
                }
                // 看门狗：60s 先 terminate，5s 宽限后强杀（正常压缩几秒完成，60s = 卡死）
                let watchdog = DispatchWorkItem {
                    guard p.isRunning else { return }
                    p.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: watchdog)
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()   // 阻塞到 EOF（退出或被杀）
                p.waitUntilExit()
                watchdog.cancel()
                var errText = String(data: errData, encoding: .utf8) ?? ""
                if errText.isEmpty, p.terminationReason == .uncaughtSignal {
                    errText = "进程异常终止（60s 超时或崩溃）"
                }
                cont.resume(returning: (p.terminationStatus, errText))
            }
        }
    }

    /// ImageIO 工作包到后台队列执行，async 返回成功与否
    private func runImageIO(_ work: @escaping () throws -> Bool) async -> Bool {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    cont.resume(returning: try work())
                } catch {
                    NSLog("[shunshou] ImageIO 失败: \(error)")
                    cont.resume(returning: false)
                }
            }
        }
    }

    // ── 格式转换（ImageIO 全格式互通：PNG/JPG/WebP/HEIC/TIFF 任意转任意）──

    enum ConvertTarget: String, CaseIterable, Identifiable {
        case png, jpg, webp, heic, tiff
        var id: String { rawValue }
        var ext: String { rawValue }
        var label: String { rawValue.uppercased() }
        /// 目标格式是否支持透明（不支持的先合成白底，否则黑底/失败）
        var supportsAlpha: Bool { self == .png || self == .webp }
    }

    /// 任意图片转目标格式：同目录出「原名.ext」（重名加序号），永远不替换源文件
    /// 并发闸外壳与压缩同额度（压缩+转换合计最多 2 个同时在跑）
    func convert(_ url: URL, target: ConvertTarget) async -> CompressResult {
        await CompressGate.shared.acquire()
        let r = await convertInner(url, target: target)
        await CompressGate.shared.release()
        return r
    }

    private func convertInner(_ url: URL, target: ConvertTarget) async -> CompressResult {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let originalSize = (attrs?[.size] as? Int) ?? 0
        var result = CompressResult(url: url, originalSize: originalSize, message: "转换中…")
        let srcExt = url.pathExtension.lowercased()
        if srcExt == target.ext || (srcExt == "jpeg" && target.ext == "jpg") || (srcExt == "heif" && target.ext == "heic") {
            result.isRunning = false
            result.message = "源已是 \(target.label)"
            return result
        }

        // 输出路径：同名换扩展名，重名加序号
        let dir = url.deletingLastPathComponent()
        let base = url.deletingPathExtension().lastPathComponent
        var dst = dir.appendingPathComponent("\(base).\(target.ext)")
        var n = 2
        while FileManager.default.fileExists(atPath: dst.path) {
            dst = dir.appendingPathComponent("\(base)-\(n).\(target.ext)")
            n += 1
        }

        let ok = await runImageIO { try Self.convertImage(src: url, dst: dst, target: target) }
        guard ok, FileManager.default.fileExists(atPath: dst.path) else {
            result.isRunning = false
            result.message = "转换失败（源格式损坏或系统不支持）"
            return result
        }
        let newAttrs = try? FileManager.default.attributesOfItem(atPath: dst.path)
        result.isRunning = false
        result.saved = true
        result.newSize = (newAttrs?[.size] as? Int) ?? 0
        result.message = "已存「\(dst.lastPathComponent)」"
        return result
    }

    /// 读源 → （需要时白底合成）→ 写目标格式。
    /// webp 目标走 cwebp（系统 ImageIO 无 webp 编码器）；其余 ImageIO 全通。
    static func convertImage(src: URL, dst: URL, target: ConvertTarget) throws -> Bool {
        if target.ext == "webp" { return try encodeWebp(src: src, dst: dst) }
        guard let srcRef = CGImageSourceCreateWithURL(src as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(srcRef, 0, nil) else { return false }
        let final = target.supportsAlpha ? img : flattened(img)
        guard let uti = UTType(filenameExtension: target.ext)?.identifier,
              let dstRef = CGImageDestinationCreateWithURL(dst as CFURL, uti as CFString, 1, nil) else { return false }
        let q: Double = target.ext == "png" || target.ext == "tiff" ? 1.0 : 0.85
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: q]
        CGImageDestinationAddImage(dstRef, final, props as CFDictionary)
        return CGImageDestinationFinalize(dstRef)
    }

    /// cwebp 编码。cwebp 吃 png/jpg/tiff/webp 输入；gif/heic 等先经 ImageIO 解码落临时 png。
    private static func encodeWebp(src: URL, dst: URL) throws -> Bool {
        var input = src
        var tmp: URL?
        let srcExt = src.pathExtension.lowercased()
        if !["png", "jpg", "jpeg", "tif", "tiff", "webp"].contains(srcExt) {
            let t = FileManager.default.temporaryDirectory
                .appendingPathComponent("shunshou-w-\(UUID().uuidString).png")
            guard let s = CGImageSourceCreateWithURL(src as CFURL, nil),
                  let img = CGImageSourceCreateImageAtIndex(s, 0, nil),
                  let uti = UTType(filenameExtension: "png")?.identifier,
                  let d = CGImageDestinationCreateWithURL(t as CFURL, uti as CFString, 1, nil) else { return false }
            CGImageDestinationAddImage(d, img, nil)
            guard CGImageDestinationFinalize(d) else { return false }
            input = t
            tmp = t
        }
        defer { if let t = tmp { try? FileManager.default.removeItem(at: t) } }
        let bin = ([Bundle.main.resourceURL?.appendingPathComponent("cli/cwebp").path,
                    "/opt/homebrew/bin/cwebp"].compactMap { $0 }).first {
            FileManager.default.isExecutableFile(atPath: $0)
        } ?? "/opt/homebrew/bin/cwebp"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: bin)
        p.arguments = ["-q", "85", "-quiet", input.path, "-o", dst.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// 透明合成白底（转 JPG/HEIC 用：这两个格式不吃 alpha，直接写会黑底）
    private static func flattened(_ img: CGImage) -> CGImage {
        guard img.alphaInfo != .none else { return img }
        let w = img.width, h = img.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return img }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? img
    }

    /// ImageIO 重编码（webp/heic/tiff 压缩通道）：同格式重写，丢元数据、降质量
    static func reencode(src: URL, dst: URL, quality: Double) throws -> Bool {
        guard let srcRef = CGImageSourceCreateWithURL(src as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(srcRef, 0, nil) else { return false }
        guard let uti = UTType(filenameExtension: dst.pathExtension)?.identifier,
              let dstRef = CGImageDestinationCreateWithURL(dst as CFURL, uti as CFString, 1, nil) else { return false }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dstRef, img, props as CFDictionary)
        return CGImageDestinationFinalize(dstRef)
    }
}
