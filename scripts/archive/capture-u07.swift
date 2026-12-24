// u07 v3：systemwide 位置探测找「扫描我的用户文件夹」按钮→点击→等完成→截 treemap
import AppKit
import ApplicationServices
import CoreGraphics

func click(_ p: CGPoint) {
    let d = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)!
    let u = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)!
    d.post(tap: .cghidEventTap); usleep(70000); u.post(tap: .cghidEventTap)
}

func axVal(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef? = nil
    AXUIElementCopyAttributeValue(el, attr as CFString, &v)
    return v
}

func frame(_ el: AXUIElement) -> (CGPoint, CGSize)? {
    guard let pv = axVal(el, kAXPositionAttribute as String), CFGetTypeID(pv) == AXValueGetTypeID(),
          let sv = axVal(el, kAXSizeAttribute as String), CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
    AXValueGetValue(sv as! AXValue, .cgSize, &sz)
    return (pt, sz)
}

func label(_ el: AXUIElement) -> String {
    let t = (axVal(el, kAXTitleAttribute as String) as? String) ?? ""
    if !t.isEmpty { return t }
    let v = (axVal(el, kAXValueAttribute as String) as? String) ?? ""
    if !v.isEmpty { return v }
    return (axVal(el, kAXDescriptionAttribute as String) as? String) ?? ""
}

let systemWide = AXUIElementCreateSystemWide()

func probeText(_ contains: String, region: (x0: Int, x1: Int, y0: Int, y1: Int)) -> (CGPoint, CGSize)? {
    var y = region.y0
    while y <= region.y1 {
        var x = region.x0
        while x <= region.x1 {
            var el: AXUIElement? = nil
            let r = AXUIElementCopyElementAtPosition(systemWide, Float(x), Float(y), &el)
            if r == .success, let e = el {
                let l = label(e)
                if l.contains(contains) {
                    if let f = frame(e) { return f }
                }
            }
            x += 12
        }
        y += 12
    }
    return nil
}

func capWindow(_ wid: CGWindowID, _ out: String) {
    let p = Process()
    p.launchPath = "/usr/sbin/screencapture"
    p.arguments = ["-o", "-l", "\(wid)", out]
    try? p.run(); p.waitUntilExit()
}

func shunshouWins() -> [(CGWindowID, CGRect)] {
    var out: [(CGWindowID, CGRect)] = []
    let list = CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list {
        let owner = w[kCGWindowOwnerName as String] as? String ?? ""
        guard owner == "Shunshou" || owner == "顺手" else { continue }
        guard w[kCGWindowLayer as String] as? Int ?? 0 == 0 else { continue }
        let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
        let fr = CGRect(x: (b["X"] as? Double ?? 0), y: (b["Y"] as? Double ?? 0),
                        width: (b["Width"] as? Double ?? 0), height: (b["Height"] as? Double ?? 0))
        out.append((CGWindowID(w[kCGWindowNumber as String] as? Int ?? 0), fr))
    }
    return out
}

// 窗口在 (515,125) 940x672。按钮区：内容区中下部
if let btn = probeText("扫描我的用户文件夹", region: (520, 1450, 400, 700)) {
    let c = CGPoint(x: btn.0.x + btn.1.width / 2, y: btn.0.y + btn.1.height / 2)
    print("点扫描我的用户文件夹 \(btn.0) \(btn.1) → \(c)")
    click(c)
} else {
    print("!! 位置探测没找到主按钮，试工具栏「开始扫描」")
    if let b2 = probeText("开始扫描", region: (520, 1450, 150, 300)) {
        let c = CGPoint(x: b2.0.x + b2.1.width / 2, y: b2.0.y + b2.1.height / 2)
        print("点开始扫描 \(c)"); click(c)
    } else { exit(1) }
}

// 轮询等完成
var done = false
let systemWide2 = AXUIElementCreateSystemWide()
func visibleText(_ contains: String) -> Bool {
    var y = 150
    while y <= 780 {
        var x = 520
        while x <= 1450 {
            var el: AXUIElement? = nil
            if AXUIElementCopyElementAtPosition(systemWide2, Float(x), Float(y), &el) == .success, let e = el {
                if label(e).contains(contains) { return true }
            }
            x += 40
        }
        y += 40
    }
    return false
}
for i in 0..<90 {
    usleep(2_000_000)
    if visibleText("重新扫描") || visibleText("耗时") || visibleText("个文件") {
        print("完成 @\((i+1)*2)s"); done = true; break
    }
    if i % 5 == 0 { print("  [\((i+1)*2)s] 等待中…") }
}
sleep(2)
let wins = shunshouWins().filter { $0.1.width > 400 }
if let bf = wins.max(by: { $0.1.width * $0.1.height < $1.1.width * $1.1.height }) {
    capWindow(bf.0, "宣传片/素材/ui-raw/u07-bigfiles-done.png")
    print("已截 frame=\(bf.1)")
}
print(done ? "OK" : "!! 未确认完成")
