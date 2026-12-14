import AppKit
import SwiftUI

// 空输入翻译窗：划词热键按下但没选中文字时，不再警告音收场，而是弹一个空白输入窗直接打字。
// 回车直翻（2026-11-23 用户拍板：Enter=翻译、Shift+Enter=换行，⌘↩ 保留同义；
// 旧设计 ⌘↩ 翻译/Enter 换行）。IME 组合中的回车放行先上屏注音（与 FreezeEditor 同款判断）。
// 出结果复用 OcrResultPanel（渠道/自动互译/自动复制全走现成链路），本窗只管收字。

@MainActor
final class TranslateInputPanel {
    static let shared = TranslateInputPanel()
    private var panel: KeyablePanel?
    private var box: InputBox?          // 输入内容放 panel 层：回车监听器与 SwiftUI 视图共享同一份
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    /// nearMouse=true 贴鼠标弹（划词浮窗位置=鼠标附近时）；否则锚状态栏 logo 正下方
    func show(nearMouse: Bool) {
        close()
        let size = CGSize(width: 430, height: 150)
        var origin: CGPoint
        if nearMouse {
            // 与 OcrResultPanel 同款定位：鼠标右下，贴底翻转向上
            let m = NSEvent.mouseLocation
            guard let scr = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else {
                return
            }
            origin = CGPoint(x: m.x + 18, y: m.y - size.height - 18)
            origin.x = min(max(origin.x, scr.frame.minX + 12), scr.frame.maxX - size.width - 12)
            if origin.y < scr.frame.minY + 12 { origin.y = m.y + 24 }
        } else {
            guard let anchor = AppDelegate.statusBarAnchor() else { return }
            let scrFrame = anchor.screen.frame
            origin = CGPoint(x: anchor.rect.midX - size.width / 2,
                             y: anchor.rect.minY - size.height - 6)
            origin.x = min(max(origin.x, scrFrame.minX + 12), scrFrame.maxX - size.width - 12)
        }
        let rect = CGRect(origin: origin, size: size)
        let p = KeyablePanel(contentRect: rect, styleMask: [.borderless],
                             backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let box = InputBox()
        self.box = box
        p.contentView = NSHostingView(rootView: TranslateInputView(
            box: box,
            onSubmit: { [weak self] in self?.submit() },
            onClose: { [weak self] in self?.close() }))
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        // 键盘：Esc 关窗、回车直翻（⇧↩/IME 组合/⌘⌃⌥ 组合放行）；鼠标：点窗外自动关
        // （与 OcrResultPanel 同款 transient 手感）
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.panel?.isVisible == true else { return e }
            if e.type == .keyDown {
                if e.keyCode == 53 {   // Esc 关窗
                    self.close()
                    return nil
                }
                if e.keyCode == 36 {   // 回车直翻（2026-11-23 用户拍板）
                    let mods = e.modifierFlags
                    if mods.contains(.command) || mods.contains(.control) || mods.contains(.option) {
                        return e   // ⌘↩ 等组合：走隐藏按钮/系统语义
                    }
                    if mods.contains(.shift) { return e }   // ⇧↩=换行，放行给 TextEditor
                    if let fe = self.panel?.firstResponder as? NSTextView, fe.hasMarkedText() {
                        return e   // IME 组合中：回车先上屏注音
                    }
                    self.submit()
                    return nil
                }
                return e
            }
            if let win = e.window, win === self.panel { return e }   // 点输入窗自己：放行
            self.close()
            return e
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    /// 回车/⌘↩/翻译按钮三口共用的提交：收窗 → 进 OcrResultPanel 自动翻译
    func submit() {
        guard let box else { return }
        let t = box.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        close()
        let lines = t.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .map { OcrLine(text: $0, confidence: 1.0) }
        OcrResultPanel.shared.show(lines: lines, autoTranslate: true,
                                   nearMouse: ConfigStore.shared.textTranslateNearMouse)
    }

    func close() {
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        let p = panel
        panel = nil
        box = nil
        p?.orderOut(nil)
    }
}

// 输入内容容器：panel 层监听器要读文字触发直翻，与 SwiftUI 视图共享同一份
private final class InputBox: ObservableObject {
    @Published var text = ""
}

// 输入卡：与翻译结果卡同色深底（白字可读是红线）；↩ 直翻、⇧↩ 换行
private struct TranslateInputView: View {
    @ObservedObject var box: InputBox
    let onSubmit: () -> Void
    let onClose: () -> Void
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $box.text)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.9))
                    .scrollContentBackground(.hidden)
                    .focused($fieldFocused)
                if box.text.isEmpty {
                    Text("输入要翻译的文字…")
                        .font(.system(size: 14))
                        .foregroundStyle(.white.opacity(0.35))
                        .padding(.top, 8).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
            HStack {
                Text("↩ 翻译 · ⇧↩ 换行 · Esc 关闭")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                Button {
                    onSubmit()
                } label: {
                    Text("翻译")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.black.opacity(0.85))
                        .padding(.horizontal, 16).padding(.vertical, 4)
                        .background(Capsule().fill(Color(red: 0.20, green: 0.78, blue: 0.35)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(TranslateCardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 4)
        .onAppear {
            DispatchQueue.main.async { fieldFocused = true }   // 弹出即可直接打字
        }
        // 隐藏按钮承接 ⌘↩（与 OcrCardView 的 ⌘R/⌘D 同款机制）；光杆回车被监听器接走直翻，
        // ⇧↩ 放行给 TextEditor 换行
        .background(
            Button("翻译提交") { onSubmit() }
                .keyboardShortcut(.return, modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        )
    }
}
