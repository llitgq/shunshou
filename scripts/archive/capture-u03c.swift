// capture-u03c-u01c.swift — 翻译卡重采 + 覆盖层定位（为提字按钮取坐标）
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
        out.append((id, layer, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), ""))
    }
    return out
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
}
func openWithShell(_ path: String) {
    let p = Process(); p.launchPath = "/usr/bin/open"
    p.arguments = ["-a", "Safari", path]
    p.launch(); p.waitUntilExit()
    print("  open \(path) exit \(p.terminationStatus)")
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}
func findOverlay() -> Int? {
    for (id, l, _, _) in shunshouWinList() where l == 1000 { return id }
    return nil
}

let dir = "宣传片/素材/ui-raw"

// ── 翻译卡重采 ──
print("── u03c 翻译卡 ──")
openWithShell("/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/演示报告.html")
sleep(2)
runOSA("tell application \"System Events\" to tell process \"Safari\"\nset position of front window to {0, 25}\nset size of front window to {1920, 1055}\nend tell")
sleep(1)
let before = Set(shunshouWinList().map(\.0))
postKey(19, .maskCommand)   // ⌘2
sleep(1)
drag(CGPoint(x: 480, y: 180), CGPoint(x: 1560, y: 700))
sleep(4)
if let card = shunshouWinList().first(where: { !before.contains($0.0) && $0.1 == 3 && $0.2.width > 250 }) {
    captureWindow(card.0, "\(dir)/u03-translate-card.png")
} else { print("❌ 翻译卡未出现") }
postKey(0x35, [])
sleep(1)

// ── 覆盖层定位（提字按钮坐标用）──
print("── u01c 覆盖层定位 ──")
postKey(18, .maskCommand)   // ⌘1
sleep(1)
drag(CGPoint(x: 700, y: 300), CGPoint(x: 1300, y: 700))
sleep(2)
if let ov = findOverlay() {
    captureWindow(ov, "/tmp/promo-review/u01-overlay2.png")
} else { print("❌ 覆盖层未找到") }
postKey(0x35, [])
let p = Process(); p.launchPath = "/usr/bin/osascript"
p.arguments = ["-e", "tell application \"Safari\" to quit"]
p.launch(); p.waitUntilExit()
print("✅ 完成")
