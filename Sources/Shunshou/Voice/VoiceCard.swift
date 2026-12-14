import SwiftUI
import AppKit

// 识别结果卡片（v22 MVP）：识别文本进可编辑卡片（二次整理场所），
// 改完复制/关闭。修正学习闭环抓卡片里的修改——识别结果直接注入的话
// 用户在别人输入框里的修改抓不到也不该抓（Cadenza TextInserter 注入通路
// 已验证可行，留作后续"丝滑直出"选项）。
// 修正 diff：common prefix/suffix 剥离取改动片段（"用 CL 帮我"→"用 Claude 帮我"
// → oldSeg="CL" newSeg="Claude" → 入词表 alias/term）。
// 交互：文本被改后出现"记住这个修正"按钮，点了才入库（用户确认式，不静默）。

@MainActor
final class VoiceCardController {
    static let shared = VoiceCardController()
    private var panel: KeyablePanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    func show(original: String, fixed: String, onSend: ((String) -> Void)? = nil) {
        self.onSend = onSend
        fixedText = fixed
        liveText = fixed
        let view = NSHostingView(rootView: VoiceCardView(
            original: original, initial: fixed,
            onTextChanged: { [weak self] in self?.liveText = $0 },
            onClose: { [weak self] in self?.close() }))
        present(content: view, size: CGSize(width: 460, height: 230))
    }

    /// 「没改字按回车=直接发送」（2026-11-16）：引擎侧注入流程；nil=不启用（错误卡）
    private var onSend: ((String) -> Void)?
    private var fixedText = ""   // 卡片初始文本（词表替换后），判断"没改"的基准
    private var liveText = ""    // 当前文本（View 实时上报）

    /// 错误反馈卡（模型没下载/没麦克风/太短/没听清……任何阶段失败都走这，
    /// 不弹的话用户按了 ⌥V 没反应会以为坏了）
    func showError(_ message: String) {
        let view = NSHostingView(rootView: VoiceErrorCard(
            message: message, onClose: { [weak self] in self?.close() }))
        present(content: view, size: CGSize(width: 400, height: 112))
    }

    private func present(content: NSView, size: CGSize) {
        close()
        // 跟鼠标所在屏（视线屏），与 VoiceHUD 同策略：焦点屏多屏下可能弹错屏（20261121）
        let m = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else { return }
        let origin = CGPoint(x: screen.frame.midX - size.width / 2,
                             y: screen.frame.midY - size.height / 2 - 80)   // 居中偏下，别挡视线
        let p = KeyablePanel(contentRect: CGRect(origin: origin, size: size),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = content
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.panel?.isVisible == true else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 { self.close(); return nil }   // Esc 关（⏎ 留给 TextEditor 换行）
                if e.keyCode == 36 || e.keyCode == 76 {
                    // 没改字 + 焦点不在编辑框：回车=直接发送（引擎侧走直打同款注入，先关卡再注入）
                    if !(self.panel?.firstResponder is NSTextView), self.liveText == self.fixedText {
                        let send = self.onSend
                        let text = self.liveText
                        self.close()
                        send?(text)
                        return nil
                    }
                }
                return e
            }
            if let win = e.window, win === self.panel { return e }
            self.close()
            return e
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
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

struct VoiceCardView: View {
    let original: String       // 识别原文（词表替换前）
    let initial: String        // 初始显示文本（标点+词表替换后）
    var onTextChanged: (String) -> Void = { _ in }
    let onClose: () -> Void

    @State private var text: String
    @State private var rememberedCount = 0   // 记住条数（多处 diff 后可能一卡多条）
    @State private var rememberFail: String?   // 记住失败的原因（橙字显示，2026-11-15 加：之前静默失败用户以为记住了）

    init(original: String, initial: String,
         onTextChanged: @escaping (String) -> Void = { _ in },
         onClose: @escaping () -> Void) {
        self.original = original
        self.initial = initial
        self.onTextChanged = onTextChanged
        self.onClose = onClose
        _text = State(initialValue: initial)
    }

    private var edited: Bool { text != initial }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "mic.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                Text("语音输入").font(.system(size: 12.5, weight: .semibold))
                Text("可直接编辑 · 没改按 ⏎ 直接发送").font(.system(size: 11)).foregroundStyle(.tertiary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 14)).foregroundStyle(.tertiary)
                }.buttonStyle(.plain)
            }
            TextEditor(text: $text)
                .font(.system(size: 14))
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                .frame(minHeight: 96)
                .onChange(of: text) { onTextChanged($0) }

            HStack(spacing: 8) {
                if edited, rememberedCount == 0 {
                    Button {
                        let r = Self.rememberEdit(original: original, edited: text)
                        if r.learned > 0 {
                            rememberedCount = r.learned
                            rememberFail = nil
                        } else {
                            rememberFail = r.reason
                        }
                    } label: {
                        Label("记住这个修正", systemImage: "book.closed")
                            .font(.system(size: 11.5))
                    }.buttonStyle(.bordered)
                }
                if rememberedCount > 0 {
                    Label(rememberedCount == 1 ? "已记住修正" : "已记住 \(rememberedCount) 处修正",
                          systemImage: "checkmark.circle.fill")
                        .font(.system(size: 11.5)).foregroundStyle(.green)
                }
                if let f = rememberFail, rememberedCount == 0 {
                    Label(f, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5)).foregroundStyle(.orange)
                        .lineLimit(2)
                }
                Spacer()
                Button {
                    copyOut()
                } label: {
                    Label("复制", systemImage: "doc.on.doc")
                        .font(.system(size: 12, weight: .medium))
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .help("改过词的话，复制时会自动记住这个修正（不用先点左边按钮）")
            }
            if edited, rememberedCount == 0 {
                Text("改过词 · 直接复制也会自动记住（几处改动都能记）")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }

    /// 复制出口（2026-11-15 改一键）：改过词就自动记住修正（多处也逐条记），成败都不拦复制——
    /// 主流程优先，记住失败的原因在按钮区有橙字、在日志里有记录
    private func copyOut() {
        if edited {
            let r = Self.rememberEdit(original: original, edited: text)
            rememberedCount = r.learned
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        onClose()
    }

    /// 多处改动版（2026-11-15）：字符级 diff 拆出全部「甲→乙」替换对，逐条入词表。
    /// 返回 (成功条数, 全失败时的原因)——失败必须给原因，静默=用户以为记住了（实翻车）。
    /// 限额 8 处/卡：正常说话一处卡不会超，超了说明是重写不是修正，不值得养词表。
    static func rememberEdit(original: String, edited: String) -> (learned: Int, reason: String) {
        let pairs = VocabStore.diffReplacements(original, edited)
        guard !pairs.isEmpty else {
            return (0, "没抓到换的词——纯加标点/删词记不了，只记「甲改成乙」")
        }
        var learned = 0
        var firstReason: String?
        for (oldSeg, newSeg) in pairs.prefix(8) {
            if VocabStore.shared.addOrUpdate(term: newSeg, alias: oldSeg) {
                learned += 1
            } else if firstReason == nil {
                firstReason = "「\(oldSeg)→\(newSeg)」不合规（超长或含特殊字符）"
            }
        }
        return (learned, learned > 0 ? "" : (firstReason ?? "没记成（词表可能已满）"))
    }
}

/// 错误反馈小卡：⚠️ + 文案 + 知道了（Esc/点外也能关）
struct VoiceErrorCard: View {
    let message: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15)).foregroundStyle(.orange)
            Text(message).font(.system(size: 12.5)).lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Button("知道了") { onClose() }
                .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}
