import AppKit
import SwiftUI

// ═══ EverySearch 浮窗：Spotlight 手感 ═══
// 交互定案见 调研-EverySearch-20261221.md 3.6：⌥F toggle 显隐、鼠标所在屏居中偏上、
// Esc/点外/再按热键三路关闭；窗体机制照 ClipboardHistoryPanel（KeyablePanel 生产验证模式）。
@MainActor
final class EverySearchWindowController {
    static let shared = EverySearchWindowController()
    private var panel: KeyablePanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    /// toggle 语义（Spotlight/Raycast 惯例）：已显示时再按热键=关闭，防误按丢查询
    func toggle() {
        if isVisible { close() } else { show() }
    }

    func show() {
        close()
        EverySearchManager.shared.onShowing()

        // 鼠标所在屏，水平居中、垂直偏上（约 1/3 高度处，Spotlight 同位）
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let scr = screen else { return }
        let size = CGSize(width: 680, height: 480)
        let sf = scr.visibleFrame
        let origin = CGPoint(x: sf.midX - size.width / 2,
                             y: sf.minY + sf.height * 0.66 - size.height / 2)
        let p = KeyablePanel(contentRect: CGRect(origin: origin, size: size),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: EverySearchView(onClose: { [weak self] in
            self?.close()
        }))
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        // 键盘只拦 Esc（↑↓/回车放行给 SwiftUI keyboardShortcut）；鼠标点窗外自动关
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.panel?.isVisible == true else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { self.close(); return nil }
                return e
            }
            if let win = e.window, win === self.panel { return e }
            self.close()
            return e
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    func close() {
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        let p = panel
        panel = nil
        p?.orderOut(nil)
    }
}

// ═══ 浮窗视图：搜索栏 / 内容区（进度·空态·结果列表）/ 状态行 ═══
struct EverySearchView: View {
    let onClose: () -> Void

    @ObservedObject private var mgr = EverySearchManager.shared
    @State private var query = ""
    @State private var sel = 0
    @FocusState private var searchFocused: Bool

    private static let relFmt: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private var current: ESResult? {
        guard !mgr.results.isEmpty, mgr.results.indices.contains(sel) else { return nil }
        return mgr.results[sel]
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            Divider().opacity(0.25)
            content
            Divider().opacity(0.25)
            statusBar
        }
        .frame(width: 680, height: 480)
        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 4)
        .onAppear { searchFocused = true }
        .onChange(of: query) { _ in
            sel = 0
            mgr.setQuery(query)
        }
        .onChange(of: mgr.sortKey) { _ in sel = 0 }
        .background(shortcuts)
    }

    // ── 搜索栏（ClipboardHistoryView.searchBar 同款骨架）──
    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.45))
            TextField("搜索文件… 空格分隔多个词 · ext:png · size:>100mb · !排除 · a|b", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.9))
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                }
                .buttonStyle(.plain)
                .help("清空")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
    }

    @ViewBuilder private var content: some View {
        if (mgr.phase == .building || mgr.phase == .restoring) && mgr.indexedCount == 0 {
            // 首建/恢复中（真没东西可搜）：输入照常可用，结果区显示进度（不阻塞打字）。
            // 重建期间旧索引还在（indexedCount > 0）→ 走下方结果视图照常搜（阶段6 旧快照可搜）
            VStack(spacing: 10) {
                ProgressView()
                    .controlSize(.regular)
                Text(mgr.progressText.isEmpty ? "正在构建索引…" : mgr.progressText)
                    .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.55))
                Text("构建完成会自动执行你输入的词")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.35))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
            // 空查询：索引状态卡
            VStack(spacing: 8) {
                Image(systemName: "sparkle.magnifyingglass")
                    .font(.system(size: 28)).foregroundStyle(.white.opacity(0.3))
                Text("已索引 \(mgr.indexedCount) 个文件 · 输入即搜")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.5))
                Text("↑↓ 选择 · ⏎ 打开 · ⌘⏎ 在 Finder 中显示 · Esc 关闭")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.35))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if mgr.results.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "questionmark.folder")
                    .font(.system(size: 26)).foregroundStyle(.white.opacity(0.3))
                Text(mgr.phase == .ready ? "没找到匹配的文件" : "索引就绪后自动出结果")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.5))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(mgr.results.enumerated()), id: \.element.id) { i, r in
                        row(r, selected: i == sel)
                            .id(r.id)
                    }
                }
                .padding(6)
            }
        }
    }

    // ── 结果行：图标 / 名称 / 目录路径 / 大小 / 修改时间 ──
    private func row(_ r: ESResult, selected: Bool) -> some View {
        let tint: Color = r.isDir ? Color(hue: 0.58, saturation: 0.28, brightness: 0.66) : .primary
        return HStack(spacing: 10) {
            Image(systemName: r.sfSymbol)
                .font(.system(size: 16))
                .foregroundStyle(r.isDir ? Color.white.opacity(0.55) : .white.opacity(0.45))
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.name + (r.isDir ? "/" : ""))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(tint.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(r.dirPath.isEmpty ? "/" : r.dirPath)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.35))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(r.isDir ? "文件夹" : ByteCountFormatter.string(fromByteCount: Int64(r.size), countStyle: .file))
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.4))
                Text(Self.relFmt.localizedString(for: Date(timeIntervalSince1970: r.mtime), relativeTo: Date()))
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.3))
            }
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(selected ? Color.white.opacity(0.12) : .clear))
        .contentShape(Rectangle())
        .onTapGesture { sel = mgr.results.firstIndex(where: { $0.id == r.id }) ?? 0 }
        .onTapGesture(count: 2) { act { mgr.open($0) } }
        .contextMenu {
            Button("打开") { act { mgr.open($0) } }
            Button("在 Finder 中显示") { act { mgr.reveal($0) } }
            Divider()
            Button("拷贝路径") { act { mgr.copyPath($0) } }
            Button("拷贝文件") { act { mgr.copyFile($0) } }
        }
    }

    /// 对当前选中项执行动作后关窗（⏎/⌘⏎/双击/右键动作统一出口）
    private func act(_ fn: @escaping (ESResult) -> Void) {
        guard let r = current else { return }
        fn(r)
        onClose()
    }

    // ── 底部状态行 ──
    private var statusBar: some View {
        HStack(spacing: 10) {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty && mgr.totalHits > 0 {
                Text("\(mgr.totalHits) 条 · \(mgr.elapsedText)")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.4))
            }
            if mgr.phase == .building || mgr.phase == .restoring {
                // 重建/恢复进行中（有旧索引可搜时进度走这里，不打断结果区）
                Text(mgr.progressText.isEmpty ? "索引重建中，结果为旧索引…" : mgr.progressText)
                    .font(.system(size: 11)).foregroundStyle(.orange.opacity(0.75))
                    .lineLimit(1)
            } else {
                Text("索引 \(mgr.indexedCount)\(mgr.indexSourceText.isEmpty ? "" : " · " + mgr.indexSourceText)")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.3))
                    .lineLimit(1)
            }
            Spacer()
            // 排序（M2）：名称=本地化标准序 · 大小/修改时间=降序
            Menu {
                Button("按名称") { mgr.setSort(.name) }
                Button("按大小（大在前）") { mgr.setSort(.size) }
                Button("按修改时间（新在前）") { mgr.setSort(.mtime) }
            } label: {
                Text(sortLabel)
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 86)
            Menu {
                Button("我的用户文件夹") { mgr.setScope(disk: false) }
                Button("整个磁盘") { mgr.setScope(disk: true) }
            } label: {
                Text(mgr.scopeIsDisk ? "整个磁盘" : "用户文件夹")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 96)
            Button {
                mgr.rebuild()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help("重建索引")
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    private var sortLabel: String {
        switch mgr.sortKey {
        case .name: return "名称排序"
        case .size: return "大小排序"
        case .mtime: return "时间排序"
        }
    }

    // ── 键盘导航（隐藏按钮承接，ClipboardHistoryView 同款手法）──
    private var shortcuts: some View {
        VStack {
            Button("上") { move(-1) }
                .keyboardShortcut(.upArrow, modifiers: [])
            Button("下") { move(1) }
                .keyboardShortcut(.downArrow, modifiers: [])
            Button("打开") { act { mgr.open($0) } }
                .keyboardShortcut(.return, modifiers: [])
            Button("Finder") { act { mgr.reveal($0) } }
                .keyboardShortcut(.return, modifiers: .command)
            Button("拷文件") { act { mgr.copyFile($0) } }
                .keyboardShortcut("c", modifiers: .command)
            Button("拷路径") { act { mgr.copyPath($0) } }
                .keyboardShortcut("c", modifiers: [.command, .shift])
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private func move(_ delta: Int) {
        guard !mgr.results.isEmpty else { return }
        sel = min(max(sel + delta, 0), mgr.results.count - 1)
    }
}
