import AppKit
import ApplicationServices

// ═══ 划词翻译取词模块（⌥D，2026-11-19）═══
// 两级取词：
//   A. AX 直读——systemWide 焦点元素取 kAXSelectedText，不碰剪贴板，原生 app 大多有效；
//      Chromium 系树懒加载/网页正文常取不到（见交接 v30 的 -25212 坑），落到 B。
//   B. 模拟 ⌘C（kVK_ANSI_C=8）——复制前存剪贴板快照 + 挂剪贴板历史静默窗，取到文本
//      立刻恢复原剪贴板：用户剪贴板无感、历史不混入划词内容（Easydict 同款恢复语义）。
// 都取不到（无选中 / 密码框等安全输入）返回 nil，调用方警告音提示。
@MainActor
enum TextPicker {

    static func selectedText() async -> String? {
        if let s = axSelectedText(), !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return s
        }
        return await viaCmdC()
    }

    // ── A：AX 直读 ──
    private static func axSelectedText() -> String? {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.25)   // 阶段3#10：per-element 不继承，防无响应 app 拖卡选区查询
        var foc: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &foc) == .success,
              let el = foc else { return nil }
        let axEl = el as! AXUIElement
        AXUIElementSetMessagingTimeout(axEl, 0.25)  // 焦点元素同款（后续读 SelectedText 打到目标 app）
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axEl, kAXSelectedTextAttribute as CFString, &val) == .success,
              let s = val as? String else { return nil }
        return s
    }

    // ── B：模拟 ⌘C 兜底 ──
    private static func viaCmdC() async -> String? {
        let pb = NSPasteboard.general
        let saved = ClipboardSnapshot.capture()
        ClipboardManager.shared.beginSuppression()
        defer {
            saved.restore()
            ClipboardManager.shared.endSuppression()
        }

        let before = pb.changeCount
        if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0x08, keyDown: true) {
            down.flags = .maskCommand
            down.post(tap: .cgSessionEventTap)
        }
        try? await Task.sleep(nanoseconds: 30_000_000)   // down→up 留间隔，别贴死
        if let up = CGEvent(keyboardEventSource: nil, virtualKey: 0x08, keyDown: false) {
            up.flags = .maskCommand
            up.post(tap: .cgSessionEventTap)
        }
        // 目标 app 写剪贴板有延迟：多轮短等，总窗 ~0.4s；changeCount 没动 = 没复制成功
        for _ in 0..<8 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if pb.changeCount != before, let s = pb.string(forType: .string),
               !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
        }
        return nil
    }
}

// 剪贴板快照：全 items × 全 types 存 data，恢复保真（多 item 复制如 BBEdit/Edge 不丢）
private struct ClipboardSnapshot {
    private let items: [[String: Data]]

    static func capture() -> ClipboardSnapshot {
        let pb = NSPasteboard.general
        let list = (pb.pasteboardItems ?? []).map { item -> [String: Data] in
            var d: [String: Data] = [:]
            for t in item.types {
                if let data = item.data(forType: t) { d[t.rawValue] = data }
            }
            return d
        }
        return ClipboardSnapshot(items: list)
    }

    func restore() {
        let pb = NSPasteboard.general
        pb.clearContents()
        for d in items {
            let item = NSPasteboardItem()
            for (raw, data) in d {
                item.setData(data, forType: NSPasteboard.PasteboardType(rawValue: raw))
            }
            pb.writeObjects([item])
        }
    }
}
