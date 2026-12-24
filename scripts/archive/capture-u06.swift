// capture-u06.swift v5 — 贴边收纳：拖窗吸附成把手 → 区域截把手条 → 点把手弹出 → 截弹出态
import CoreGraphics
import ApplicationServices
import Foundation

func allWins(owner: String) -> [(Int, Int, CGRect, String)] {
    var out: [(Int, Int, CGRect, String)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let o = w[kCGWindowOwnerName as String] as? String ?? ""
        guard o.contains(owner) else { continue }
        let id = w[kCGWindowNumber as String] as! Int
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        out.append((id, layer, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), ""))
    }
    return out
}
func textEditWins() -> [(Int, Int, CGRect, String)] {
    (allWins(owner: "文稿编辑") + allWins(owner: "文本编辑")).filter { $0.1 == 0 }
}
func mouse(_ type: CGEventType, _ p: CGPoint) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: .left)
    e?.post(tap: .cghidEventTap)
    usleep(16_000)
}
func drag(_ from: CGPoint, _ to: CGPoint, steps: Int = 50) {
    mouse(.mouseMoved, from); usleep(180_000)
    mouse(.leftMouseDown, from); usleep(180_000)
    for i in 1...steps {
        let t = Double(i) / Double(steps)
        let ease = 1 - pow(1 - t, 2)
        mouse(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * ease, y: from.y + (to.y - from.y) * ease))
        usleep(14_000)
    }
    usleep(150_000)
    mouse(.leftMouseUp, to)
}
func runCmd(_ path: String, _ args: [String]) -> Int32 {
    let p = Process(); p.launchPath = path; p.arguments = args
    p.launch(); p.waitUntilExit()
    return p.terminationStatus
}
func osa(_ s: String) { _ = runCmd("/usr/bin/osascript", ["-e", s]) }
func capRegion(_ r: String, _ out: String) {
    print("  区域截图 → \(out) (exit \(runCmd("/usr/sbin/screencapture", ["-x", "-R\(r)", out])))")
}
func capWindow(_ id: Int, _ out: String) {
    print("  窗口截图 → \(out) (exit \(runCmd("/usr/sbin/screencapture", ["-o", "-l", "\(id)", out])))")
}

let dir = "宣传片/素材/ui-raw"

print("── u06 v5 贴边收纳 ──")
_ = runCmd("/bin/sh", ["-c", "printf '需求评审要点\\n────────────\\n· 版本 0.9 排期：下周三\\n· 视觉稿待确认（侧边栏）\\n· 数据埋点：留存与召回\\n· 风险：审核窗口收紧\\n' > /tmp/promo-note.txt"])
_ = runCmd("/usr/bin/open", ["-a", "TextEdit", "/tmp/promo-note.txt"])
sleep(2)
osa("tell application \"TextEdit\" to activate")
sleep(1)
osa("tell application \"System Events\" to tell process \"TextEdit\"\nset position of front window to {600, 200}\nset size of front window to {900, 520}\nend tell")
sleep(1)
guard let win = textEditWins().max(by: { $0.2.width * $0.2.height < $1.2.width * $1.2.height }), win.2.width > 500 else {
    print("❌ 文档窗口未找到"); exit(1)
}
let winID = win.0
print("  文档窗 id=\(winID): \(Int(win.2.origin.x)),\(Int(win.2.origin.y)) \(Int(win.2.width))x\(Int(win.2.height))")
// 拖标题栏到右缘（松手时窗口右缘 1905：距屏缘 15px，吸附带内）
let grabY = win.2.origin.y + 14
drag(CGPoint(x: win.2.origin.x + win.2.width / 2, y: grabY),
     CGPoint(x: 1455, y: win.2.origin.y + 60))
sleep(2)
guard let h = textEditWins().first(where: { $0.0 == winID }) else {
    print("❌ 收纳后窗口未找到"); osa("tell application \"TextEdit\" to quit saving no"); exit(1)
}
print("  收纳后: \(Int(h.2.origin.x)),\(Int(h.2.origin.y)) \(Int(h.2.width))x\(Int(h.2.height))")
let docked = h.2.origin.x > 1700   // x>1700 = 已吸附成把手（屏内仅剩 ≤24px）
if docked {
    let hy = h.2.origin.y + min(h.2.height / 2, 200)
    capRegion("\(Int(1896)),\(Int(h.2.origin.y)),24,\(Int(min(h.2.height, 420)))", "\(dir)/u06-dock-handle.png")
    _ = runCmd("/usr/sbin/screencapture", ["-x", "/tmp/promo-review/u06-full.png"])
    // 弹出=鼠标悬停屏缘热区（checkMouse 0.08s 轮询，非点击）；贴到 x=1915 确保 x 进热区
    let hover = CGPoint(x: 1915, y: hy)
    mouse(.mouseMoved, hover)
    usleep(400_000)
    mouse(.mouseMoved, CGPoint(x: 1916, y: hy + 4))
    sleep(2)
    if let p = textEditWins().first(where: { $0.0 == winID }) {
        print("  弹出后: \(Int(p.2.origin.x)),\(Int(p.2.origin.y)) \(Int(p.2.width))x\(Int(p.2.height))")
        if p.2.origin.x < 1700 { capWindow(winID, "\(dir)/u06-dock-popped.png") }
        else { print("  ⚠️ 弹出未成功，仅把手态可用") }
    }
} else {
    print("  ⚠️ 未吸附成把手（frame 未贴右缘），本次只存现场")
    capWindow(winID, "/tmp/promo-review/u06-notdocked.png")
}
osa("tell application \"TextEdit\" to quit saving no")
sleep(1)
runCmd("/usr/bin/killall", ["TextEdit"])
print("✅ 完成")
