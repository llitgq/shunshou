// capture-u02c.swift — ⌘1 框选 → AX 探测工具条按钮 → 点「提字」→ 截 OCR 卡
import CoreGraphics
import ApplicationServices
import AppKit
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
    print("  open exit \(p.terminationStatus)")
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

// AX 探测屏幕某点的元素身份
func axProbe(_ pt: CGPoint) -> String {
    let sys = AXUIElementCreateSystemWide()
    var elRef: AXUIElement?
    let err = AXUIElementCopyElementAtPosition(sys, Float(pt.x), Float(pt.y), &elRef)
    guard err == .success, let el = elRef else { return "err=\(err.rawValue)" }
    var roleRef: CFTypeRef?, titleRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
    AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef)
    var descRef: CFTypeRef?
    AXUIElementCopyAttributeValue(el, kAXDescriptionAttribute as CFString, &descRef)
    let role = roleRef as? String ?? "?"
    let title = titleRef as? String ?? ""
    let desc = descRef as? String ?? ""
    return "[\(role)]「\(title)」desc「\(desc)」"
}

let dir = "宣传片/素材/ui-raw"

print("── u02c OCR 提字卡（AX 探测版）──")
openWithShell("/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/演示报告.html")
sleep(2)
runOSA("tell application \"System Events\" to tell process \"Safari\"\nset position of front window to {0, 25}\nset size of front window to {1920, 1055}\nend tell")
sleep(1)
postKey(18, .maskCommand)   // ⌘1
sleep(1)
drag(CGPoint(x: 200, y: 220), CGPoint(x: 1620, y: 800))
sleep(2)

// 网格探测 y=913 一行的元素身份（工具条第二行），间隔 20px
var target: CGPoint?
for x in stride(from: 660, through: 1160, by: 20) {
    let pt = CGPoint(x: CGFloat(x), y: 913)
    let id = axProbe(pt)
    print("  (\(x),913) → \(id)")
    if id.contains("提字") { target = pt; break }
}
if target == nil {
    // 第二轮：y 可能不在 913，扫 880-940
    for y in stride(from: 870, through: 950, by: 10) {
        let pt = CGPoint(x: 790, y: CGFloat(y))
        let id = axProbe(pt)
        print("  (790,\(y)) → \(id)")
        if id.contains("提字") { target = pt; break }
    }
}
if let pt = target {
    print("  ✓ 点「提字」@ \(pt)")
    mouse(.mouseMoved, pt); usleep(200_000)
    mouse(.leftMouseDown, pt); usleep(80_000)
    mouse(.leftMouseUp, pt)
    sleep(6)
    if let ov = shunshouWinList().first(where: { $0.1 == 1000 }) {
        captureWindow(ov.0, "/tmp/promo-review/u02c-overlay.png")
    } else { print("❌ 覆盖层未找到") }
    postKey(0x35, []); sleep(1); postKey(0x35, [])
} else {
    print("❌ 未探到「提字」，保留现场截覆盖层分析")
    if let ov = shunshouWinList().first(where: { $0.1 == 1000 }) {
        captureWindow(ov.0, "/tmp/promo-review/u02c-nobtn.png")
    }
    postKey(0x35, []); sleep(1); postKey(0x35, [])
}
sleep(1)
let q = Process(); q.launchPath = "/usr/bin/osascript"
q.arguments = ["-e", "tell application \"Safari\" to quit"]
q.launch(); q.waitUntilExit()
print("✅ 完成")
