// probe-statusitem.swift — 试错点击菜单栏候选找到顺手主面板入口
import CoreGraphics
import ApplicationServices
import Foundation

func shunshouWins() -> [(Int, Int, CGRect)] {
    var out: [(Int, Int, CGRect)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        let id = w[kCGWindowNumber as String] as! Int
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        out.append((id, layer, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)))
    }
    return out
}
func mouse(_ type: CGEventType, _ p: CGPoint) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    e?.post(tap: .cghidEventTap)
    usleep(16_000)
}
func click(_ p: CGPoint) {
    mouse(.mouseMoved, p); usleep(150_000)
    mouse(.leftMouseDown, p); usleep(60_000)
    mouse(.leftMouseUp, p)
}
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(120_000)
}

// 候选：控制中心归属的窄 status item（顺手图标）
let candidates: [Int] = [1719, 1688, 1650, 1606, 1418, 1490, 1522]
for x in candidates {
    print("试 x=\(x) …")
    click(CGPoint(x: CGFloat(x) + 18, y: 15))
    sleep(1)
    let wins = shunshouWins().filter { $0.1 <= 3 && $0.2.width > 200 }
    if let panel = wins.first {
        print("✅ 命中！面板窗口 id=\(panel.0) layer=\(panel.1) \(Int(panel.2.width))x\(Int(panel.2.height)) @ \(Int(panel.2.origin.x)),\(Int(panel.2.origin.y))")
        break
    }
    postKey(0x35, [])   // esc 关掉误开的系统面板
    usleep(400_000)
}
print("探测完成")
