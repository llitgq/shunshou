// capture-u04b.swift — 语音验证版：opt+. → say → opt+. → AX 读 TextEdit 文档文字验证插入
import CoreGraphics
import ApplicationServices
import AppKit
import Foundation

func allWins() -> [(String, Int, CGRect, Int)] {
    var out: [(String, Int, CGRect, Int)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let o = w[kCGWindowOwnerName as String] as? String ?? ""
        let id = w[kCGWindowNumber as String] as! Int
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        out.append((o, id, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), layer))
    }
    return out
}
func textEditWins() -> [(String, Int, CGRect, Int)] {
    allWins().filter { ($0.0.contains("文稿编辑") || $0.0.contains("文本编辑") || $0.0.contains("TextEdit")) && $0.3 == 0 && $0.2.width > 300 }
}
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(150_000)
}
func runCmd(_ path: String, _ args: [String]) -> Int32 {
    let p = Process(); p.launchPath = path; p.arguments = args
    p.launch(); p.waitUntilExit()
    return p.terminationStatus
}
func osa(_ s: String) { _ = runCmd("/usr/bin/osascript", ["-e", s]) }

// AX 读某进程窗口里的文本值
func axReadTexts(appName: String) -> [String] {
    let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName?.contains(appName) == true })
    guard let app else { return [] }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    var winsRef: CFTypeRef?
    AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef)
    guard let wins = winsRef as? [AXUIElement] else { return [] }
    var texts: [String] = []
    func walk(_ el: AXUIElement, _ depth: Int) {
        if depth > 12 { return }
        var roleRef: CFTypeRef?, valRef: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(el, kAXValueAttribute as CFString, &valRef)
        if let role = roleRef as? String, role == "AXTextArea", let v = valRef as? String, !v.isEmpty {
            texts.append(v)
            return
        }
        var kidsRef: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kidsRef)
        if let kids = kidsRef as? [AXUIElement] { for k in kids { walk(k, depth + 1) } }
    }
    for w in wins { walk(w, 0) }
    return texts
}

print("── u04b 语音验证 ──")
osa("set volume output volume 85")
osa("tell application \"TextEdit\"\nactivate\nmake new document\nend tell")
sleep(1)
osa("tell application \"System Events\" to tell process \"TextEdit\"\nset position of front window to {120, 200}\nset size of front window to {860, 560}\nend tell")
sleep(1)
let winDesc = textEditWins().map { w -> String in "id\(w.1):\(Int(w.2.width))x\(Int(w.2.height))" }
print("  TextEdit 窗口: \(winDesc)")
print("  开录音…")
postKey(47, .maskAlternate)
sleep(2)
print("  say…")
_ = runCmd("/usr/bin/say", ["-v", "Tingting", "-r", "200", "本季度营收一千二百八十四万元"])
print("  结束录音…")
postKey(47, .maskAlternate)
sleep(8)
print("  AX 读 TextEdit 文档：\(axReadTexts(appName: "文稿编辑") + axReadTexts(appName: "TextEdit"))")
// 截插入结果
let te = textEditWins().first(where: { $0.2.width > 400 })
if let te {
    print("  截图 exit \(runCmd("/usr/sbin/screencapture", ["-o", "-l", "\(te.1)", "宣传片/素材/ui-raw/u04-voice-textedit.png"]))")
} else {
    print("  窗口清单：")
    for w in allWins() where w.3 == 0 { print("   \(w.0) id=\(w.1) \(Int(w.2.width))x\(Int(w.2.height))") }
    _ = runCmd("/usr/sbin/screencapture", ["-x", "/tmp/promo-review/u04b-fallback.png"])
}
osa("set volume output volume 3")
runCmd("/usr/bin/killall", ["TextEdit"])
print("✅ 完成")
