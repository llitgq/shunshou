// capture-u05-clipboard.swift — 采集剪贴板面板 真实态A(全列表)/态B(过滤后)
// 运行产物: 宣传片/素材/ui-raw/u05-*.png (screencapture -l 透明底)
import CoreGraphics
import ApplicationServices
import Foundation

func shunshouPanelWindow() -> Int? {
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    var best: (Int, CGFloat)? = nil
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        guard layer == 3 else { continue } // 剪贴板面板在浮动层
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        let id = w[kCGWindowNumber as String] as! Int
        if b["Width"]! > 300 && b["Width"]! < 600 { if best == nil { best = (id, b["Width"]!) } }
    }
    return best?.0
}

func copyItem(_ s: String) {
    let p = Process(); p.launchPath = "/usr/bin/pbcopy"
    let pipe = Pipe(); p.standardInput = pipe; p.launch()
    pipe.fileHandleForWriting.write(s.data(using: .utf8)!)
    pipe.fileHandleForWriting.closeFile(); p.waitUntilExit()
    usleep(350_000)
}

func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(120_000)
}

func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"
try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)

// 1. 预灌剪贴板历史（多样真实内容）
let items = [
    "本季度营收 1,284 万元，环比增长 23%",
    "季度数据报告.md",
    "https://github.com/llitgq/shunshou",
    "#D4AF37 金色色值",
    "会议纪要：周四发版 0.8.1",
    "https://llit.cn/shunshou/",
]
for i in items { copyItem(i) }
print("已预灌 \(items.count) 条历史")

// 2. 呼出面板
postKey(0x09, CGEventFlags([.maskCommand, .maskShift])) // cmd+shift+v
sleep(1)
guard let wid = shunshouPanelWindow() else { print("❌ 面板窗口未找到"); exit(1) }
print("面板窗口 #\(wid)")

// 3. 态A 全列表
captureWindow(wid, "\(dir)/u05-panel-A.png")

// 4. 注入过滤字母 m（0x2E=46）
postKey(0x2E, [])
usleep(500_000)
captureWindow(wid, "\(dir)/u05-panel-B-filter.png")

// 5. esc 关闭
postKey(0x35, []) // esc
print("✅ u05 完成")
