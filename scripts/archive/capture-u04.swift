// capture-u04.swift — 语音输入：TextEdit 聚焦 → opt+. 开录音 → say 外放 → 截 HUD → opt+. 结束 → 截插入结果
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
func postKey(_ key: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .combinedSessionState)
    let d = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true); d?.flags = flags; d?.post(tap: .cghidEventTap)
    usleep(30_000)
    let u = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false); u?.flags = flags; u?.post(tap: .cghidEventTap)
    usleep(150_000)
}
func runCmd(_ path: String, _ args: [String]) -> Int32 {
    let p = Process(); p.launchPath = path; p.arguments = args
    p.launch(); p.waitUntilExit()
    return p.terminationStatus
}
func osa(_ script: String) {
    _ = runCmd("/usr/bin/osascript", ["-e", script])
}
func captureWindow(_ id: Int, _ out: String) {
    print("  截图 → \(out) (exit \(runCmd("/usr/sbin/screencapture", ["-o", "-l", "\(id)", out])))")
}

let dir = "宣传片/素材/ui-raw"

print("── u04 语音输入 ──")
// 1. 音量拉到 85（外放拾音用）
osa("set volume output volume 85")
// 2. TextEdit 新文档
osa("tell application \"TextEdit\"\nactivate\nmake new document\nend tell")
sleep(1)
osa("tell application \"System Events\" to tell process \"TextEdit\"\nset position of front window to {120, 200}\nset size of front window to {860, 560}\nend tell")
sleep(1)
// 3. 开录音（用户热键 opt+keycode47）
print("  开录音…")
postKey(47, .maskAlternate)
sleep(2)
// 4. say 外放（Tingting 同步说完约 4-5 秒）
print("  say 外放…")
_ = runCmd("/usr/bin/say", ["-v", "Tingting", "-r", "170", "本季度营收一千二百八十四万元，环比增长百分之二十三"])
sleep(1)
// 5. 截 HUD（录音仍在进行，toggle 未结束）
if let hud = allWins(owner: "顺手").first(where: { $0.1 == 3 && $0.2.height < 220 && $0.2.width > 150 }) {
    print("  HUD: \(Int(hud.2.width))x\(Int(hud.2.height)) @ \(Int(hud.2.origin.x)),\(Int(hud.2.origin.y))")
    captureWindow(hud.0, "\(dir)/u04-voice-hud.png")
} else {
    print("❌ HUD 未找到，窗口列表：")
    for (id, l, r, _) in allWins(owner: "顺手") { print("   id=\(id) layer=\(l) \(Int(r.width))x\(Int(r.height))") }
}
// 6. 结束录音
print("  结束录音…")
postKey(47, .maskAlternate)
sleep(8)   // 本地识别+插入
// 7. 截 TextEdit（插入结果；中文系统窗口 owner =「文本编辑」）
if let te = allWins(owner: "文本编辑").first(where: { $0.1 == 0 && $0.2.width > 300 })
    ?? allWins(owner: "TextEdit").first(where: { $0.1 == 0 && $0.2.width > 300 }) {
    captureWindow(te.0, "\(dir)/u04-voice-textedit.png")
} else {
    print("❌ TextEdit 窗口未找到，截全屏留档")
    _ = runCmd("/usr/sbin/screencapture", ["-x", "/tmp/promo-review/u04-fallback.png"])
}
// 8. 清理：音量复原+杀 TextEdit（避免保存弹窗）
osa("set volume output volume 3")
runCmd("/usr/bin/killall", ["TextEdit"])
print("✅ 完成")
