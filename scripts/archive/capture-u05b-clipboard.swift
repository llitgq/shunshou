// capture-u05b-clipboard.swift — 剪贴板素材重采 v2：清空历史 → 慢灌 → 呼出 → 截A → 过滤+回车 → 截B
import CoreGraphics
import ApplicationServices
import Foundation

func panelWindow() -> (Int, CGRect)? {
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        guard (w[kCGWindowLayer as String] as? Int ?? -1) == 3 else { continue }
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        let id = w[kCGWindowNumber as String] as! Int
        if b["Width"]! > 300 && b["Width"]! < 600 {
            return (id, CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!))
        }
    }
    return nil
}

func copyItem(_ s: String) {
    let p = Process(); p.launchPath = "/usr/bin/pbcopy"
    let pipe = Pipe(); p.standardInput = pipe; p.launch()
    pipe.fileHandleForWriting.write(s.data(using: .utf8)!)
    pipe.fileHandleForWriting.closeFile(); p.waitUntilExit()
    usleep(800_000)
}

func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(150_000)
}

func click(_ x: CGFloat, _ y: CGFloat) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let mv = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    mv?.post(tap: .cghidEventTap); usleep(150_000)
    let dn = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    dn?.post(tap: .cghidEventTap); usleep(60_000)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    up?.post(tap: .cghidEventTap); usleep(200_000)
}

func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"

// 1. 呼出面板
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid, rect) = panelWindow() else { print("❌ 面板未找到"); exit(1) }
print("面板 #\(wid) @\(rect)")

// 2. 点「清空」按钮（右下角，按钮文字区约相对 (0.84w, 0.925h)）
let clearPt = CGPoint(x: rect.minX + rect.width * 0.84, y: rect.minY + rect.height * 0.925)
click(clearPt.x, clearPt.y)
sleep(1)
// 确认清空：可能有确认弹层——截图看一眼再决定
captureWindow(wid, "\(dir)/tmp-clear-check.png")

// 3. esc 关掉，重新呼出（清空后状态干净）
postKey(0x35, [])
sleep(1)
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid2, rect2) = panelWindow() else { print("❌ 二次呼出失败"); exit(1) }
print("面板 #\(wid2) @\(rect2)")
captureWindow(wid2, "\(dir)/u05-panel-A.png")

// 4. esc，灌演示内容（慢速），再呼出截态A
postKey(0x35, [])
sleep(1)
let items = [
    "本季度营收 1,284 万元，环比增长 23%",
    "季度数据报告.md",
    "https://github.com/llitgq/shunshou",
    "#D4AF37 金色色值",
    "会议纪要：周四发版 0.8.1",
]
for i in items { copyItem(i) }
sleep(2)
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid3, _) = panelWindow() else { print("❌ 三次呼出失败"); exit(1) }
captureWindow(wid3, "\(dir)/u05-panel-A.png")

// 5. 过滤词 m + 回车
postKey(0x2E, []) // m
usleep(400_000)
postKey(0x24, []) // return
usleep(600_000)
captureWindow(wid3, "\(dir)/u05-panel-B-filter.png")
// esc 关闭（回车可能执行了复制，esc 退面板）
postKey(0x35, [])
print("✅ u05 v2 完成")
