// capture-u05-last.swift — u05 收尾：清空 → 重灌 → 态A → 选中报告.md回车复制 → 粘贴搜索 → 态B
import CoreGraphics
import ApplicationServices
import Foundation

func findClipPanel() -> (Int, CGRect)? {
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        guard (w[kCGWindowLayer as String] as? Int ?? -1) == 3 else { continue }
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        if b["Width"]! == 440 && b["Height"]! >= 500 && b["Height"]! <= 515 {
            return (w[kCGWindowNumber as String] as! Int,
                    CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!))
        }
    }
    return nil
}
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(160_000)
}
func click(_ x: CGFloat, _ y: CGFloat) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let mv = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    mv?.post(tap: .cghidEventTap); usleep(250_000)
    let dn = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    dn?.post(tap: .cghidEventTap); usleep(90_000)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    up?.post(tap: .cghidEventTap); usleep(350_000)
}
func osascriptClipboard(_ s: String) {
    let p = Process(); p.launchPath = "/usr/bin/osascript"
    p.arguments = ["-e", "set the clipboard to \"\(s)\""]
    p.launch(); p.waitUntilExit()
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"

// 1. 清空历史
postKey(0x09, CGEventFlags([.maskCommand, .maskShift])); sleep(1)
if let (_, rect) = findClipPanel() {
    click(rect.maxX - 32, rect.maxY - 18)   // 清空按钮（已验证坐标）
    sleep(1)
}
postKey(0x35, []); sleep(1)

// 2. 灌 5 条
let items = [
    "本季度营收 1,284 万元，环比增长 23%",
    "季度数据报告.md",
    "https://github.com/llitgq/shunshou",
    "#D4AF37 金色色值",
    "会议纪要：周四发版 0.8.1",
]
for i in items { osascriptClipboard(i); usleep(1_600_000) }
print("灌毕等 45s")
sleep(45)

// 3. 呼出 → 态A
postKey(0x09, CGEventFlags([.maskCommand, .maskShift])); sleep(1)
guard let (wid, _) = findClipPanel() else { print("❌ 呼出失败"); exit(1) }
captureWindow(wid, "\(dir)/u05-panel-A.png")

// 4. down×3 选中「季度数据报告.md」（列表序：会议纪要/D4AF37/github/报告.md/营收）→ 回车复制回
for _ in 0..<3 { postKey(0x7D, []) }   // down
usleep(300_000)
postKey(0x24, [])                       // return → copyBack + 关面板
sleep(1)

// 5. 等 6s（浮顶时间显示自然）→ 重呼出 → cmd+v 粘贴搜索 → 截 B
sleep(6)
postKey(0x09, CGEventFlags([.maskCommand, .maskShift])); sleep(1)
guard let (wid2, _) = findClipPanel() else { print("❌ 二次呼出失败"); exit(1) }
postKey(0x09, .maskCommand)             // cmd+v 粘贴「季度数据报告.md」
usleep(1_000_000)
captureWindow(wid2, "\(dir)/u05-panel-B-filter.png")
postKey(0x35, [])
print("✅ u05 最终完成")
