import AppKit
import ApplicationServices

// 识别文本注入前台输入框（语音输入"直打"模式，v22）。
// 两级通路（Cadenza TextInserter 生产验证过的顺序）：
//   ① AX：systemWide 焦点元素 → 读 kAXValue → 追加 → 写回（一次整串，最干净）
//      能读现值 = 是文本类元素；能读不能写（部分 web/自绘框拒写）→ 转 ②
//   ② CGEvent 兜底：键盘事件 keyboardSetUnicodeString 分段键入——
//      单次 event 官方硬限约 20 个 UTF-16 unit，超了截断，必须切着发
// 红线：焦点元素读不到 value（不在输入框里）时**不打字**——字符会飞进
// 别人的快捷键；此时文本进剪贴板保底，报给用户 ⌘V。

@MainActor
enum TextInserter {

    /// 打进当前前台焦点输入框；返回 nil=已打进；返回文案=没打进去（文本已在剪贴板）
    @discardableResult
    static func insert(_ text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.25)   // 阶段3#10：per-element 不继承，防无响应 app 拖卡注入
        var el: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &el)
        if focusErr == .success, let focused = el {
            return injectInto(focused, text: text)
        }
        // 兜底（2026-11-16）：Electron/Chromium 懒加载无障碍树——重启后整棵网页树不发布，
        // 焦点查询报 -25212 NoValue（实测 Claude Desktop 复现）。敲醒后重试：
        //   ① 对前台 app 读+设 AXManualAccessibility（Playwright 同款敲门）
        //   ② 浅遍历窗口子树（实测锤几下查询树才肯建）
        //   ③ 醒了再问 systemWide；还不行问 app 级焦点；都不行才落剪贴板
        let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        VoiceLog.log("注入[%@] 焦点查询失败 ret=%d，敲醒无障碍树…", bid, focusErr.rawValue)
        if let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            wakeA11yTree(pid: pid)
            usleep(400_000)   // 给 Chromium 建树时间
            var retry: CFTypeRef?
            if AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &retry) == .success,
               let focused = retry {
                VoiceLog.log("注入[%@] 敲醒成功（systemWide）", bid)
                return injectInto(focused, text: text)
            }
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.25)   // 阶段3#10
            var appFocus: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &appFocus) == .success,
               let focused = appFocus {
                VoiceLog.log("注入[%@] 敲醒成功（app 级焦点兜底）", bid)
                return injectInto(focused, text: text)
            }
        }
        VoiceLog.log("注入[%@] 拿不到焦点元素→剪贴板", bid)
        return fallbackCopy(text, reason: "拿不到焦点输入框")
    }

    /// 拿到焦点元素后的注入原路径（读现值→追加→写回；读不到 value=光标不在输入框）
    private static func injectInto(_ focused: CFTypeRef, text: String) -> String? {
        let axEl = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(axEl, 0.25)   // 阶段3#10：覆盖后续读 value/写回/光标查询
        let bid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"
        var val: CFTypeRef?
        let readErr = AXUIElementCopyAttributeValue(axEl, kAXValueAttribute as CFString, &val)
        if readErr == .success, let current = val as? String {
            let full = current + text
            let setErr = AXUIElementSetAttributeValue(axEl, kAXValueAttribute as CFString, full as CFTypeRef)
            VoiceLog.log("注入[%@] 现值%d字 追加%d字 set=%d", bid, current.utf16.count, text.utf16.count, setErr.rawValue)
            if setErr == .success {
                logCursor(axEl, bid: bid, length: full.utf16.count)   // 只记录不修正（2026-11-15：⌘↓ 修正版在 Claude 里把识别搞崩，已回滚——稳定优先）
                return nil
            }
            typeViaCGEvent(text)   // 能读不能写：键入兜底
            VoiceLog.log("注入[%@] set 失败改键入", bid)
            return nil
        }
        VoiceLog.log("注入[%@] 读 value 失败 ret=%d →剪贴板", bid, readErr.rawValue)
        return fallbackCopy(text, reason: "光标不在输入框里")
    }

    /// 敲醒 Chromium 系 app 的懒加载无障碍树（2026-11-16 Claude Desktop 重启后实测定案：
    /// 树只有 19 个原生元素、网页内容全藏，反复 AX 查询锤过才肯发布）
    private static func wakeA11yTree(pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)   // 阶段3#10：敲不醒 0.25s 快速放弃，落剪贴板兜底
        var tmp: CFTypeRef?
        AXUIElementCopyAttributeValue(app, "AXManualAccessibility" as CFString, &tmp)   // 读也是敲门
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var wins: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &wins) == .success,
              let warr = wins as? [AXUIElement] else { return }
        for w in warr.prefix(2) {
            AXUIElementSetMessagingTimeout(w, 0.25)   // 阶段3#10
            var kids: CFTypeRef?
            guard AXUIElementCopyAttributeValue(w, kAXChildrenAttribute as CFString, &kids) == .success,
                  let karr = kids as? [AXUIElement] else { continue }
            for k in karr.prefix(15) {
                var role: CFTypeRef?
                AXUIElementCopyAttributeValue(k, kAXRoleAttribute as CFString, &role)
                var grand: CFTypeRef?
                AXUIElementCopyAttributeValue(k, kAXChildrenAttribute as CFString, &grand)
            }
        }
    }

    /// 设插入点到末尾，并把 app 真实接受的选区读回来记录（只记录不修正）
    private static func logCursor(_ el: AXUIElement, bid: String, length: Int) {
        var range = CFRange(location: length, length: 0)
        guard let v = AXValueCreate(.cfRange, &range) else { return }
        let setErr = AXUIElementSetAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, v)
        var selVal: CFTypeRef?
        let readErr = AXUIElementCopyAttributeValue(el, kAXSelectedTextRangeAttribute as CFString, &selVal)
        if readErr == .success, let axr = selVal, CFGetTypeID(axr) == AXValueGetTypeID() {
            var r = CFRange()
            if AXValueGetValue(axr as! AXValue, .cfRange, &r) {
                VoiceLog.log("注入[%@] 光标 设=%d 读回 loc=%ld len=%ld（期望 loc=%d）", bid, setErr.rawValue, r.location, r.length, length)
            }
        } else {
            VoiceLog.log("注入[%@] 光标 设=%d 读回失败 ret=%d（app 不支持选区）", bid, setErr.rawValue, readErr.rawValue)
        }
    }

    /// 补发一次回车（keyDown+keyUp，虚拟键 36）。语音直打「回车结束自动发送」用：
    /// 结束时回车被吞键 tap 吃掉了，识别文本注入完成后在这里代按一次 → 目标 app 收到回车触发发送。
    static func pressReturn() {
        guard let src = CGEventSource(stateID: .combinedSessionState) else { return }
        if let down = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: true) {
            down.post(tap: .cghidEventTap)
        }
        usleep(15000)   // down/up 间隔稍大，确保输入框按"完整按键"处理
        if let up = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: false) {
            up.post(tap: .cghidEventTap)
        }
    }

    private static func fallbackCopy(_ text: String, reason: String) -> String? {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        return "\(reason)，文本已放剪贴板（⌘V 粘贴）"
    }

    private static func setString(_ el: AXUIElement, _ s: String) -> Bool {
        AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, s as CFTypeRef) == .success
    }

    /// CGEvent 分段键入（每段 ≤20 UTF-16 units，段间 2ms）
    private static func typeViaCGEvent(_ text: String) {
        guard let src = CGEventSource(stateID: .combinedSessionState) else { return }
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let n = min(20, units.count - i)
            let chunk = Array(units[i..<i + n])
            if let down = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true) {
                down.keyboardSetUnicodeString(stringLength: n, unicodeString: chunk)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) {
                up.keyboardSetUnicodeString(stringLength: n, unicodeString: chunk)
                up.post(tap: .cghidEventTap)
            }
            i += n
            usleep(2000)
        }
    }
}
