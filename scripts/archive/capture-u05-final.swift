// capture-u05-final.swift — 剪贴板素材终采：osascript 灌条 → 态A → 过滤态B；附菜单栏图标探测
import CoreGraphics
import ApplicationServices
import Foundation

func shunshouWins(layer: Int) -> [(Int, CGRect, String)] {
    var out: [(Int, CGRect, String)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        guard layer == layerArg(layer) else { continue }
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        out.append((w[kCGWindowNumber as String] as! Int,
                    CGRect(x: b["X"]!, y: b["Y"]!, width: b["Width"]!, height: b["Height"]!), owner))
    }
    return out
}
func layerArg(_ l: Int) -> Int { l } // 占位避免闭包捕获复杂度
func panelWindow() -> (Int, CGRect)? {
    for (id, r, _) in shunshouWins(layer: 3) where r.width > 300 && r.width < 600 { return (id, r) }
    return nil
}
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(150_000)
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

// ── 菜单栏图标探测（layer 25 = status item）──
print("── 菜单栏图标窗口（layer 25）──")
for (id, r, owner) in shunshouWins(layer: 25) {
    print("  statusitem #\(id) \(r.width)x\(r.height) @(\(r.origin.x),\(r.origin.y))")
    if r.width < 80 && r.height < 60 {
        captureWindow(id, "\(dir)/u09-menubar-icon.png")
    }
}

// ── u05 终采 ──
print("── u05 终采 ──")
let items = [
    "本季度营收 1,284 万元，环比增长 23%",
    "季度数据报告.md",
    "https://github.com/llitgq/shunshou",
    "#D4AF37 金色色值",
    "会议纪要：周四发版 0.8.1",
]
for i in items {
    osascriptClipboard(i)
    usleep(1_600_000)
}
print("灌毕，等 45s 让时间戳自然（最早条 ≈1分钟前）")
sleep(45)

// 呼出 → 态A
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid, _) = panelWindow() else { print("❌ 面板未呼出"); exit(1) }
captureWindow(wid, "\(dir)/u05-panel-A.png")

// 过滤词 m（实时过滤，不回车）→ 态B
postKey(0x2E, [])
usleep(800_000)
captureWindow(wid, "\(dir)/u05-panel-B-filter.png")

// esc 关闭
postKey(0x35, [])
print("✅ u05 终采完成")
