// capture-u02u03.swift — OCR/翻译结果卡采集：Safari 全屏打开道具页 → 热键 → 框选 → 截卡
import CoreGraphics
import ApplicationServices
import Foundation

func shunshouWinList() -> [(Int, Int, CGRect, String)] {
    var out: [(Int, Int, CGRect, String)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        let id = w[kCGWindowNumber as String] as! Int
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        let name = w[kCGWindowName as String] as? String ?? ""
        out.append((id, layer, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), name))
    }
    return out
}
func dump(_ label: String) {
    print("=== \(label) ===")
    for (id, l, r, n) in shunshouWinList() { print("  #\(id) L\(l) \(r.width)x\(r.height) @(\(r.minX),\(r.minY)) '\(n)'") }
}
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(150_000)
}
func mouse(_ type: CGEventType, _ p: CGPoint) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    e?.post(tap: .cghidEventTap)
    usleep(16_000)
}
func drag(_ from: CGPoint, _ to: CGPoint, steps: Int = 30) {
    mouse(.mouseMoved, from); usleep(180_000)
    mouse(.leftMouseDown, from); usleep(180_000)
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let ease = 1 - pow(1 - t, 2)
        mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * ease, y: from.y + (to.y - from.y) * ease))
    }
    usleep(150_000)
    mouse(.leftMouseUp, to)
}
func runOSA(_ script: String) {
    let p = Process(); p.launchPath = "/usr/bin/osascript"
    p.arguments = ["-e", script]
    p.launch(); p.waitUntilExit()
    if p.terminationStatus != 0 { print("  osascript exit \(p.terminationStatus)") }
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}
func newWindowsSince(_ before: Set<Int>) -> [(Int, Int, CGRect, String)] {
    shunshouWinList().filter { !before.contains($0.0) }
}

let dir = "宣传片/素材/ui-raw"
let base = "宣传片/素材/props"

// ── u02 OCR ──
print("── u02 OCR ──")
runOSA("tell application \"Safari\"\nactivate\nopen POSIX file \"/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/演示报告.html\"\nend tell")
sleep(2)
runOSA("tell application \"System Events\" to tell process \"Safari\"\nset position of window 1 to {0, 25}\nset size of window 1 to {1920, 1055}\nend tell")
sleep(1)
let before2 = Set(shunshouWinList().map(\.0))
postKey(19, .maskCommand)   // ⌘2 OCR
sleep(1)
drag(CGPoint(x: 480, y: 180), CGPoint(x: 1560, y: 640))
sleep(3)
dump("OCR 后")
let new2 = newWindowsSince(before2)
for (id, _, r, _) in new2 where r.width > 250 {
    captureWindow(id, "\(dir)/u02-ocr-card.png")
    break
}
postKey(0x35, [])   // esc 关卡
sleep(1)

// ── u03 翻译 ──
print("── u03 翻译 ──")
runOSA("tell application \"Safari\"\nactivate\nopen POSIX file \"/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/英文发布说明.html\"\nend tell")
sleep(2)
runOSA("tell application \"System Events\" to tell process \"Safari\"\nset position of window 1 to {0, 25}\nset size of window 1 to {1920, 1055}\nend tell")
sleep(1)
let before3 = Set(shunshouWinList().map(\.0))
postKey(20, .maskCommand)   // ⌘3 翻译
sleep(1)
drag(CGPoint(x: 460, y: 160), CGPoint(x: 1620, y: 700))
sleep(4)
dump("翻译后")
let new3 = newWindowsSince(before3)
for (id, _, r, _) in new3 where r.width > 250 {
    captureWindow(id, "\(dir)/u03-translate-card.png")
    break
}
postKey(0x35, [])
runOSA("tell application \"Safari\" to quit")
print("✅ u02/u03 完成")
