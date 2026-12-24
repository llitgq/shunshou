// capture-u03b.swift — 截屏翻译卡重采：open 道具页 → 定位窗口 → ⌘2 框选 → 截卡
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
func runOSA(_ script: String) -> String {
    let p = Process(); p.launchPath = "/usr/bin/osascript"
    p.arguments = ["-e", script]
    let pipe = Pipe(); p.standardOutput = pipe
    p.launch(); p.waitUntilExit()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return String(data: data, encoding: .utf8) ?? ""
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"

// Safari 打开中文道具页并定位
let openScript = """
tell application "Safari" to activate
delay 0.5
open POSIX file "/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/演示报告.html"
delay 1.5
tell application "System Events" to tell process "Safari"
  set position of front window to {0, 25}
  set size of front window to {1920, 1055}
end tell
"""
_ = runOSA(openScript)
sleep(1)

let before = Set(shunshouWinList().map(\.0))
postKey(19, .maskCommand)   // ⌘2 截屏翻译
sleep(1)
drag(CGPoint(x: 480, y: 180), CGPoint(x: 1560, y: 700))
sleep(4)
dump("翻译后")
let list = shunshouWinList().filter { !before.contains($0.0) && $0.1 == 3 && $0.2.width > 250 }
for (id, _, _, _) in list {
    captureWindow(id, "\(dir)/u03-translate-card.png")
    break
}
if list.isEmpty {
    // 覆盖层兜底
    for (id, l, _, _) in shunshouWinList() where l == 1000 {
        captureWindow(id, "/tmp/promo-review/u03-overlay.png")
        break
    }
}
postKey(0x35, [])
let q = runOSA("tell application \"Safari\" to quit")
print("✅ u03b 完成 \(q.isEmpty ? "" : q)")
