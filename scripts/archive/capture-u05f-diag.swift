// capture-u05f-diag.swift — 分层诊断：①单条 pbcopy 采样 ②osascript 剪贴板 ③清空按钮点击验证
import CoreGraphics
import ApplicationServices
import Foundation

func shunshouWins(layer: Int) -> [(Int, CGRect)] {
    var out: [(Int, CGRect)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        guard (w[kCGWindowLayer as String] as? Int ?? -1) == layer else { continue }
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        out.append((w[kCGWindowNumber as String] as! Int,
                    CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)))
    }
    return out
}
func panelWindow() -> (Int, CGRect)? {
    for (id, r) in shunshouWins(layer: 3) where r.width > 300 && r.width < 600 { return (id, r) }
    return nil
}
func pbcopyText(_ s: String) {
    let p = Process(); p.launchPath = "/usr/bin/pbcopy"
    let pipe = Pipe(); p.standardInput = pipe; p.launch()
    pipe.fileHandleForWriting.write(s.data(using: .utf8)!)
    pipe.fileHandleForWriting.closeFile(); p.waitUntilExit()
}
func osascriptClipboard(_ s: String) {
    let p = Process(); p.launchPath = "/usr/bin/osascript"
    p.arguments = ["-e", "set the clipboard to \"\(s)\""]
    p.launch(); p.waitUntilExit()
}
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(150_000)
}
func click(_ x: CGFloat, _ y: CGFloat) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let mv = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    mv?.post(tap: .cghidEventTap); usleep(250_000)
    let dn = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    dn?.post(tap: .cghidEventTap); usleep(90_000)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    up?.post(tap: .cghidEventTap); usleep(350_000)
}
func captureWindow(_ id: Int, _ out: String) -> Bool {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    return p.terminationStatus == 0
}
func shotPanel(_ tag: String) -> Bool {
    guard let (wid, _) = panelWindow() else { print("  [\(tag)] 面板不在"); return false }
    return captureWindow(wid, "宣传片/素材/ui-raw/diag-\(tag).png")
}
func openPanel() -> Bool {
    postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
    usleep(900_000)
    return panelWindow() != nil
}
func closePanel() { postKey(0x35, []); usleep(600_000) }

let dir = "宣传片/素材/ui-raw"

// ── 实验1：pbcopy 单条 → 2s → 呼出截图 ──
print("── 实验1: pbcopy 单条采样 ──")
pbcopyText("诊断甲-甲甲甲")
sleep(2)
if openPanel(), shotPanel("exp1-pbcopy") { } else { print("  实验1 呼出失败") }
closePanel(); sleep(1)

// ── 实验2：osascript 单条 → 2s → 呼出截图 ──
print("── 实验2: osascript 单条采样 ──")
osascriptClipboard("诊断乙-乙乙乙")
sleep(2)
if openPanel(), shotPanel("exp2-osascript") { } else { print("  实验2 呼出失败") }
closePanel(); sleep(1)

// ── 实验3：点清空 → 立即连拍 3 张 ──
print("── 实验3: 清空按钮点击验证 ──")
if openPanel(), let (wid, rect) = panelWindow() {
    captureWindow(wid, "\(dir)/diag-exp3-before.png")
    let bx = rect.minX + rect.width - 32   // 清空按钮文字「清空」中心 ≈ 距右 32
    let by = rect.maxY - 18                // 底栏行中心 ≈ 距底 18
    print("  点 (\(bx), \(by))")
    click(bx, by)
    for i in 0..<3 {
        usleep(500_000)
        if panelWindow() != nil { captureWindow(wid, "\(dir)/diag-exp3-after\(i).png") }
        else { print("  面板已关闭（第 \(i) 拍）"); break }
    }
} else { print("  实验3 呼出失败") }
closePanel()
print("✅ 诊断完成")
