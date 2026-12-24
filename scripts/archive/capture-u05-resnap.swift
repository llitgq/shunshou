// capture-u05-resnap.swift — 只重截：呼出 → 打印窗口清单 → 锁定440x508 → 截A → m → 截B
import CoreGraphics
import ApplicationServices
import Foundation

func dumpWins(_ label: String) {
    print("=== \(label) ===")
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as! [[String: Any]]
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner.contains("顺手") || owner.contains("Shunshou") else { continue }
        let id = w[kCGWindowNumber as String] as! Int
        let layer = w[kCGWindowLayer as String] as? Int ?? -1
        let b = w[kCGWindowBounds as String] as! [String: CGFloat]
        let name = w[kCGWindowName as String] as? String ?? ""
        print("  #\(id) L\(layer) \(b["Width"]!)x\(b["Height"]!) @(\(b["X"]!),\(b["Y"]!)) '\(name)'")
    }
}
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
    usleep(150_000)
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"
dumpWins("呼出前")
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(2)
dumpWins("呼出后")
guard let (wid, rect) = findClipPanel() else { print("❌ 未找到 440x508 面板"); exit(1) }
print("锁定 #\(wid) @\(rect)")
captureWindow(wid, "\(dir)/u05-panel-A.png")
postKey(0x2E, [])
usleep(800_000)
captureWindow(wid, "\(dir)/u05-panel-B-filter.png")
postKey(0x35, [])
sleep(1)
dumpWins("关闭后")
print("✅ 重截完成")
