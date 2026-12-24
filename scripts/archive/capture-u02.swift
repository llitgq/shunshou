// capture-u02.swift — OCR 提字卡：⌘1 框选 → 工具条「提字」→ 截 OCR 结果卡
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
func runOSA(_ script: String) {
    let p = Process(); p.launchPath = "/usr/bin/osascript"
    p.arguments = ["-e", script]
    p.launch(); p.waitUntilExit()
}

// ── AX 找「提字」按钮 ──
func axFindButton(named target: String) -> CGPoint? {
    let apps = NSWorkspace.shared.runningApplications
    guard let app = apps.first(where: { $0.localizedName?.contains("顺手") == true || $0.localizedName?.contains("Shunshou") == true }) else {
        print("  ❌ 未找到 Shunshou 进程"); return nil
    }
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    var windowsRef: CFTypeRef?
    AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef)
    guard let windows = windowsRef as? [AXUIElement] else { return nil }
    var found: CGPoint?
    func walk(_ el: AXUIElement, _ depth: Int) {
        if found != nil || depth > 10 { return }
        var roleRef: CFTypeRef?, titleRef: CFTypeRef?, posRef: CFTypeRef?, sizeRef: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &roleRef)
        AXUIElementCopyAttributeValue(el, kAXTitleAttribute as CFString, &titleRef)
        AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef)
        AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef)
        let role = roleRef as? String ?? ""
        let title = titleRef as? String ?? ""
        if role == "AXButton" && title.contains(target) {
            var pos = CGPoint.zero, size = CGSize.zero
            if let pv = posRef, CFGetTypeID(pv) == AXValueGetTypeID() { AXValueGetValue(pv as! AXValue, .cgPoint, &pos) }
            if let sv = sizeRef, CFGetTypeID(sv) == AXValueGetTypeID() { AXValueGetValue(sv as! AXValue, .cgSize, &size) }
            found = CGPoint(x: pos.x + size.width / 2, y: pos.y + size.height / 2)
            print("  AX 按钮「\(title)」中心 (\(Int(found!.x)),\(Int(found!.y)))")
            return
        }
        var kidsRef: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &kidsRef)
        if let kids = kidsRef as? [AXUIElement] { for k in kids { walk(k, depth + 1) } }
    }
    for w in windows { walk(w, 0) }
    return found
}

let dir = "宣传片/素材/ui-raw"

print("── u02 OCR 提字卡 ──")
openWithShell("/Users/macmini/a1-agent-local-file/a5-project/261122-Shunshou/宣传片/素材/props/演示报告.html")
sleep(2)
runOSA("tell application \"System Events\" to tell process \"Safari\"\nset position of front window to {0, 25}\nset size of front window to {1920, 1055}\nend tell")
sleep(1)
let before = Set(shunshouWinList().map(\.0))
postKey(18, .maskCommand)   // ⌘1 截图
sleep(1)
drag(CGPoint(x: 200, y: 220), CGPoint(x: 1620, y: 800))
sleep(2)
// 点工具条「提字」
guard let btn = axFindButton(named: "提字") else {
    print("❌ 未找到提字按钮"); postKey(0x35, []); exit(1)
}
mouse(.mouseMoved, btn); usleep(200_000)
mouse(.leftMouseDown, btn); usleep(80_000)
mouse(.leftMouseUp, btn)
sleep(6)   // Vision 识别 + 自动翻译
if let card = shunshouWinList().first(where: { !before.contains($0.0) && $0.1 <= 3 && $0.2.width > 300 && $0.2.height > 150 }) {
    captureWindow(card.0, "\(dir)/u02-ocr-card.png")
    print("  卡窗口: layer=\(card.1) \(Int(card.2.width))x\(Int(card.2.height))")
} else {
    print("❌ OCR 卡未出现，当前窗口：")
    for (id, l, r, _) in shunshouWinList() { print("  id=\(id) layer=\(l) \(Int(r.width))x\(Int(r.height))") }
}
postKey(0x35, [])   // esc 关卡/退出覆盖层
sleep(1)
postKey(0x35, [])
sleep(1)
let q = Process(); q.launchPath = "/usr/bin/osascript"
q.arguments = ["-e", "tell application \"Safari\" to quit"]
q.launch(); q.waitUntilExit()
print("✅ 完成")
