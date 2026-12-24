// capture-u05-resnap2.swift — 态B重截：呼出 → shift+m（大写直通）→ 截过滤态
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
    usleep(150_000)
}
func captureWindow(_ id: Int, _ out: String) {
    let p = Process(); p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(id)", out]
    p.launch(); p.waitUntilExit()
    print("  截图 → \(out) (exit \(p.terminationStatus))")
}

let dir = "宣传片/素材/ui-raw"
postKey(0x09, CGEventFlags([.maskCommand, .maskShift]))
sleep(1)
guard let (wid, _) = findClipPanel() else { print("❌ 面板未呼出"); exit(1) }
postKey(0x2E, .maskShift) // shift+m 大写直通
usleep(1_000_000)
captureWindow(wid, "\(dir)/u05-panel-B-filter.png")
postKey(0x35, [])
print("✅ 态B重截完成")
