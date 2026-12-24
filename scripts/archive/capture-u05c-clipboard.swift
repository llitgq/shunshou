// capture-u05c-clipboard.swift — v3：精确清空 → 2.2s 慢灌 → 态A → 过滤态B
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
    usleep(2_200_000)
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
    mv?.post(tap: .cghidEventTap); usleep(200_000)
    let dn = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    dn?.post(tap: .cghidEventTap); usleep(80_000)
    let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)
    up?.post(tap: .cghidEventTap); usleep(300_000)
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

// 2. 点击清空：先试文字「清空」再试 trash 图标（底部栏 y≈0.945h）
click(rect.minX + rect.width * 0.875, rect.minY + rect.height * 0.945)
sleep(1)
captureWindow(wid, "\(dir)/tmp-clear-check.png")
// 若有确认弹层（居中小窗）再点确认按钮
let list2 = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
for w in list2 {
    let owner = w[kCGWindowOwnerName as String] as? String ?? ""
    if (owner.contains("顺手") || owner.contains("Shunshou")),
       (w[kCGWindowLayer as String] as? Int ?? -1) == 101 {
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        print("  发现 layer101 窗口 \(b["Width"]!)x\(b["Height"]!) @(\(b["X"]!),\(b["Y"]!)) — 疑似确认弹层")
    }
}
sleep(1)

// 3. esc 关闭，重新呼出检查状态
postKey(0x35, [])
sleep(1)
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid2, _) = panelWindow() else { print("❌ 二次呼出失败"); exit(1) }
captureWindow(wid2, "\(dir)/tmp-after-clear.png")

// 4. esc + 慢灌 5 条（2.2s 间隔）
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
sleep(3)
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid3, _) = panelWindow() else { print("❌ 三次呼出失败"); exit(1) }
captureWindow(wid3, "\(dir)/u05-panel-A.png")

// 5. 过滤 m + 回车 → 态B
postKey(0x2E, [])
usleep(400_000)
postKey(0x24, [])
usleep(700_000)
captureWindow(wid3, "\(dir)/u05-panel-B-filter.png")
postKey(0x35, [])
print("✅ u05 v3 完成")
