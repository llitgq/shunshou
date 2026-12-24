// u07 等待扫描完成并截图：「正在扫描」文本消失→截 treemap done
import AppKit
import ApplicationServices
import CoreGraphics

func axVal(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef? = nil
    AXUIElementCopyAttributeValue(el, attr as CFString, &v)
    return v
}

func label(_ el: AXUIElement) -> String {
    let t = (axVal(el, kAXTitleAttribute as String) as? String) ?? ""
    if !t.isEmpty { return t }
    let v = (axVal(el, kAXValueAttribute as String) as? String) ?? ""
    if !v.isEmpty { return v }
    return (axVal(el, kAXDescriptionAttribute as String) as? String) ?? ""
}

let systemWide = AXUIElementCreateSystemWide()
func visibleText(_ contains: String) -> Bool {
    var y = 150
    while y <= 790 {
        var x = 520
        while x <= 1450 {
            var el: AXUIElement? = nil
            if AXUIElementCopyElementAtPosition(systemWide, Float(x), Float(y), &el) == .success, let e = el {
                if label(e).contains(contains) { return true }
            }
            x += 36
        }
        y += 36
    }
    return false
}

for i in 0..<120 {
    usleep(5_000_000)
    let scanning = visibleText("正在扫描")
    if i % 6 == 0 { print("[\(i*5)s] scanning=\(scanning)") }
    if !scanning {
        usleep(3_000_000)
        let p = Process()
        p.launchPath = "/usr/sbin/screencapture"
        p.arguments = ["-o", "-l", "1438", "宣传片/素材/ui-raw/u07-bigfiles-done.png"]
        try? p.run(); p.waitUntilExit()
        print("DONE 已截 done 态 exit=\(p.terminationStatus)")
        exit(0)
    }
}
print("TIMEOUT 600s 仍在扫描")
exit(2)
