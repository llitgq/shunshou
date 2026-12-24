// capture-u01-annotation.swift — ⌘1 截图 → 拖拽框选 → dump 窗口找工具条 → 截图
import CoreGraphics
import ApplicationServices
import Foundation

func dumpShunshou(_ label: String) {
    print("=== \(label) ===")
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        let id = w[kCGWindowNumber as String] as! Int
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        let name = w[kCGWindowName as String] as? String ?? ""
        print("  #\(id) L\(layer) \(b["Width"]!)x\(b["Height"]!) @(\(b["X"]!),\(b["Y"]!)) '\(name)'")
    }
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
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

dumpShunshou("⌘1 前")
postKey(18, .maskCommand)   // ⌘1 截图标注
sleep(1)
dumpShunshou("⌘1 后（框选模式）")
drag(CGPoint(x: 700, y: 300), CGPoint(x: 1300, y: 700))
sleep(2)
dumpShunshou("框选后（工具条应出现）")

// 找工具条窗口：小尺寸横条（宽 200-700、高 <120）的顺手窗口
let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
var found = false
for w in list {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
    let id = w[kCGWindowNumber as String] as! Int
    let b = w[kCGWindowBounds as String] as! [String: CGFloat]
    let bw = b["Width"]!, bh = b["Height"]!
    if bw > 150 && bw < 800 && bh < 130 {
        print(">> 疑似工具条 #\(id) \(bw)x\(bh)")
        captureWindow(id, "宣传片/素材/ui-raw/u01-toolbar.png")
        found = true
    }
}
if !found { print("⚠️ 未找到工具条窗口，全屏截一张排查") }
let p2 = Process(); p2.launchPath = "/usr/sbin/screencapture"
p2.arguments = ["-x", "/tmp/promo-review/u01-fullscreen.png"]
p2.launch(); p2.waitUntilExit()
postKey(0x35, [])   // esc 退出标注
print("✅ u01 采集尝试完成")
