import AppKit
import SwiftUI

// 图片工具拖放窗：双 Tab——压缩（拖入即压）/ 转换（拖入转格式）。
// 压缩模式（替换源文件/另存为副本）记忆到 config；转换永远另存语义（同目录出目标格式文件）。
// 列表逐文件显示：名字 · 原大小 → 新大小 · 省百分之几 · 状态文案。

@MainActor
final class CompressWindowController {
    static let shared = CompressWindowController()
    private var window: NSWindow?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 460),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "图片工具"
        w.isReleasedWhenClosed = false
        let vc = NSHostingController(rootView: CompressView())
        vc.sizingOptions = .preferredContentSize
        w.contentViewController = vc
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct CompressView: View {
    @ObservedObject private var svc = ImageCompressService.shared

    enum Tab { case compress, convert }
    @State private var tab: Tab = .compress

    // 压缩 tab 状态
    @State private var items: [CompressResult] = []
    @State private var mode: CompressMode = {
        CompressMode(rawValue: ConfigStore.shared.compressModeRaw) ?? .replace
    }()
    @State private var dropActive = false

    // 转换 tab 状态
    @State private var convertItems: [CompressResult] = []
    @State private var target: ImageCompressService.ConvertTarget = .webp
    @State private var convertDropActive = false

    private let okExts = ["png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp"]

    var body: some View {
        VStack(spacing: 0) {
            // Tab 切换
            Picker("", selection: $tab) {
                Text("压缩").tag(Tab.compress)
                Text("转换").tag(Tab.convert)
            }
            .pickerStyle(.segmented)
            .frame(width: 160)
            .padding(.top, 10)

            if tab == .compress {
                compressPane
            } else {
                convertPane
            }

            Spacer(minLength: 0)

            Text(tab == .compress
                 ? "替换模式原件进废纸篓可恢复 · 压完反而变大时自动不动原文件"
                 : "转换在同目录出目标格式文件 · 转 JPG/HEIC 时透明自动垫白底")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.bottom, 10)
        }
        .frame(width: 520, height: 460)
    }

    // ── 压缩面板 ──
    private var compressPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $mode) {
                    ForEach(CompressMode.allCases) { m in
                        Text(m.label).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                .onChange(of: mode) { m in
                    ConfigStore.shared.setCompressMode(m.rawValue)
                }
                Text(mode.hint).font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                if let missing = svc.missingTools.first {
                    Text("缺 \(missing)").font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)

            dropZone(active: dropActive,
                     big: items.isEmpty,
                     title: items.isEmpty ? "把图片拖进来，松手即压" : "继续拖入可追加",
                     sub: items.isEmpty ? "PNG / JPG / GIF / WebP / HEIC / TIFF · 压不小的不动原文件" : nil)
                .dropDestination(for: URL.self) { urls, _ in
                    handleDrop(urls) { u in startCompress(u) }
                } isTargeted: { dropActive = $0 }

            if !items.isEmpty {
                Divider().opacity(0.5).padding(.vertical, 8)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(items) { item in
                            resultRow(item)
                            Divider().opacity(0.2)
                        }
                    }
                }
                let savedBytes = items.reduce(0) { acc, it in
                    guard it.saved, let n = it.newSize else { return acc }
                    return acc + max(0, it.originalSize - n)
                }
                if savedBytes > 0 {
                    HStack {
                        Spacer()
                        Text("共 \(items.count) 个 · 已省 \(byteText(savedBytes))")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
            }
        }
    }

    // ── 转换面板 ──
    private var convertPane: some View {
        VStack(spacing: 0) {
            // 目标格式 chips
            HStack(spacing: 8) {
                Text("转成").font(.system(size: 12.5)).foregroundStyle(.secondary)
                ForEach(ImageCompressService.ConvertTarget.allCases) { t in
                    Button {
                        target = t
                    } label: {
                        Text(t.label)
                            .font(.system(size: 12, weight: target == t ? .semibold : .regular))
                            .foregroundStyle(target == t ? .white : .secondary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(
                                Capsule().fill(target == t
                                    ? Color(nsColor: .controlAccentColor)
                                    : Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)

            dropZone(active: convertDropActive,
                     big: convertItems.isEmpty,
                     title: convertItems.isEmpty ? "拖入图片，转成 \(target.label)" : "继续拖入可追加",
                     sub: convertItems.isEmpty ? "PNG ↔ JPG ↔ WebP ↔ HEIC ↔ TIFF · 同目录出文件，不动原图" : nil)
                .dropDestination(for: URL.self) { urls, _ in
                    handleDrop(urls) { u in startConvert(u) }
                } isTargeted: { convertDropActive = $0 }

            if !convertItems.isEmpty {
                Divider().opacity(0.5).padding(.vertical, 8)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(convertItems) { item in
                            resultRow(item)
                            Divider().opacity(0.2)
                        }
                    }
                }
            }
        }
    }

    // ── 公共件 ──
    private func dropZone(active: Bool, big: Bool, title: String, sub: String?) -> some View {
        HStack {
            Spacer()
            VStack(spacing: 8) {
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: big ? 34 : 20, weight: .light))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
                Text(title)
                    .font(.system(size: 13, weight: big ? .medium : .regular))
                    .foregroundStyle(.secondary)
                if let sub {
                    Text(sub).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .frame(height: big ? 170 : 88)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(active ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.03))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                .foregroundStyle(active ? Color.accentColor : Color.primary.opacity(0.15))
        )
        .padding(.horizontal, 16)
    }

    private func handleDrop(_ urls: [URL], start: @escaping (URL) -> Void) -> Bool {
        let images = urls.filter { okExts.contains($0.pathExtension.lowercased()) }
        guard !images.isEmpty else { return false }
        for u in images { start(u) }
        return true
    }

    private func startCompress(_ url: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let entry = CompressResult(url: url,
                                   originalSize: (attrs?[.size] as? Int) ?? 0,
                                   message: "排队中…")
        items.insert(entry, at: 0)
        let id = entry.id
        Task { @MainActor in
            let r = await ImageCompressService.shared.compress(url, mode: mode)
            if let i = items.firstIndex(where: { $0.id == id }) {
                items[i] = r
            }
        }
    }

    private func startConvert(_ url: URL) {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let entry = CompressResult(url: url,
                                   originalSize: (attrs?[.size] as? Int) ?? 0,
                                   message: "排队中…")
        convertItems.insert(entry, at: 0)
        let id = entry.id
        Task { @MainActor in
            let r = await ImageCompressService.shared.convert(url, target: target)
            if let i = convertItems.firstIndex(where: { $0.id == id }) {
                convertItems[i] = r
            }
        }
    }

    private func resultRow(_ item: CompressResult) -> some View {
        HStack(spacing: 10) {
            Circle().frame(width: 7, height: 7)
                .foregroundStyle(item.isRunning ? Color.accentColor
                                   : (item.saved ? Color.green : Color.secondary))
            Text(item.url.lastPathComponent)
                .font(.system(size: 12.5)).lineLimit(1)
                .help(item.url.path)
            Spacer(minLength: 6)
            if item.isRunning {
                ProgressView().controlSize(.small)
            } else {
                Text("\(byteText(item.originalSize)) → \(byteText(item.newSize ?? item.originalSize))")
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                Text(item.ratioText.isEmpty ? "" : "· \(item.ratioText)")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.green)
            }
            Text(item.message).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
    }

    private func byteText(_ b: Int) -> String {
        b >= 1_000_000 ? String(format: "%.1fMB", Double(b) / 1_000_000)
            : b >= 1000 ? String(format: "%.0fKB", Double(b) / 1000)
            : "\(b)B"
    }
}
