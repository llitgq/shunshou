// capture-u01b.swift — ⌘1 → 拖拽框选 → 截整个覆盖层窗口（透明底，含选区+工具条）
import CoreGraphics
import ApplicationServices
import Foundation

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
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

postKey(18, .maskCommand)   // ⌘1
sleep(1)
drag(CGPoint(x: 700, y: 300), CGPoint(x: 1300, y: 700))
sleep(2)
// 找 L1000 覆盖层
let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
var overlayId: Int? = nil
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
    let layer = w[kCGWindowLayer as String] as? Int ?? -1
    if layer == 1000 {
        overlayId = w[kCGWindowNumber as String] as! Int
        break
    }
}
if let id = overlayId {
    captureWindow(id, "宣传片/素材/ui-raw/u01-overlay.png")
} else {
    print("❌ 未找到覆盖层")
}
postKey(0x35, [])   // esc 退出
print("✅ u01b 完成")
