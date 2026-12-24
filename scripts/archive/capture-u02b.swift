// capture-u02b.swift — OCR 提字卡：⌘1 框选 → 点工具条「提字」(784,913) → 截覆盖层裁剪 OCR 卡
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
    print("  open exit \(p.terminationStatus)")
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"

print("── u02b OCR 提字卡 ──")
openWithShell("/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/演示报告.html")
sleep(2)
runOSA("tell application \"System Events\" to tell process \"Safari\"\nset position of front window to {0, 25}\nset size of front window to {1920, 1055}\nend tell")
sleep(1)
postKey(18, .maskCommand)   // ⌘1 截图
sleep(1)
drag(CGPoint(x: 200, y: 220), CGPoint(x: 1620, y: 800))
sleep(2)
// 点工具条「提字」（源码推算：工具条中心 (910,896)，面板 520 宽，第二行首组 → (784,913)）
let btn = CGPoint(x: 784, y: 913)
mouse(.mouseMoved, btn); usleep(200_000)
mouse(.leftMouseDown, btn); usleep(80_000)
mouse(.leftMouseUp, btn)
sleep(6)   // Vision 识别 + 自动翻译
// 截覆盖层（layer 1000，OCR 卡画在其中屏幕中心）
if let ov = shunshouWinList().first(where: { $0.1 == 1000 }) {
    captureWindow(ov.0, "/tmp/promo-review/u02-full-overlay.png")
    postKey(0x35, []); sleep(1); postKey(0x35, [])
} else {
    print("❌ 覆盖层未找到")
    postKey(0x35, [])
}
sleep(1)
let q = Process(); q.launchPath = "/usr/bin/osascript"
q.arguments = ["-e", "tell application \"Safari\" to quit"]
q.launch(); q.waitUntilExit()
print("✅ 完成")
