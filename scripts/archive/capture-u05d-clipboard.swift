// capture-u05d-clipboard.swift — v4：截确认弹层找按钮 → 清空 → 慢灌 → 态A/B
import CoreGraphics
import ApplicationServices
import Foundation

func shunshouWindows(layer: Int) -> [(Int, CGRect)] {
    var out: [(Int, CGRect)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        guard (w[kCGWindowLayer as String] as? Int ?? -1) == layer else { continue }
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        out.append((w[kCGWindowNumber as String] as! Int,
                    CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!)))
    }
    return out
}
func panelWindow() -> (Int, CGRect)? {
    for (id, r) in shunshouWindows(layer: 3) where r.width > 300 && r.width < 600 { return (id, r) }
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
    print("  截图 → \(out)")
}

let dir = "宣传片/素材/ui-raw"

// 1. 呼出 → 点清空
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid, rect) = panelWindow() else { print("❌ 面板未找到"); exit(1) }
click(rect.minX + rect.width * 0.875, rect.minY + rect.height * 0.945)
sleep(1)

// 2. 截确认弹层
let confirmWins = shunshouWindows(layer: 101)
if let (cid, crect) = confirmWins.first {
    print("弹层 #\(cid) @\(crect)")
    captureWindow(cid, "\(dir)/tmp-confirm.png")
    // 点弹层底部主按钮：常见在右下（按钮宽~110，距右~40，高~40）
    let bx = crect.maxX - 75, by = crect.maxY - 32
    print("  点确认 (\(bx), \(by))")
    click(bx, by)
    sleep(1)
    // 若点错（点了取消），弹层可能还在——补截一眼
    if let (cid2, _) = shunshouWindows(layer: 101).first {
        print("  弹层仍在，试左按钮")
        click(crect.maxX - 190, crect.maxY - 32)
        sleep(1)
        _ = cid2
    }
} else {
    print("⚠️ 无弹层（可能已直接清空）")
}

// 3. esc 全关 → 呼出验证空
postKey(0x35, []); sleep(1)
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid2, _) = panelWindow() else { print("❌ 呼出失败"); exit(1) }
captureWindow(wid2, "\(dir)/tmp-after-clear.png")
postKey(0x35, []); sleep(1)

// 4. 慢灌 5 条
let items = [
    "本季度营收 1,284 万元，环比增长 23%",
    "季度数据报告.md",
    "https://github.com/llitgq/shunshou",
    "#D4AF37 金色色值",
    "会议纪要：周四发版 0.8.1",
]
for i in items { copyItem(i) }
sleep(3)

// 5. 呼出 → 态A → 过滤 → 态B
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid3, _) = panelWindow() else { print("❌ 呼出失败2"); exit(1) }
captureWindow(wid3, "\(dir)/u05-panel-A.png")
postKey(0x2E, [])   // m
usleep(400_000)
postKey(0x24, [])   // return
usleep(700_000)
captureWindow(wid3, "\(dir)/u05-panel-B-filter.png")
postKey(0x35, [])
print("✅ u05 v4 完成")
