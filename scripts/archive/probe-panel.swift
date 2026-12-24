// AX 遍历 Shunshou 面板树：找「查找大文件/图片工具/快捷启动」功能行坐标
// 面板若未开，先点 logo (1105,15) 打开
import AppKit
import ApplicationServices
import CoreGraphics

func click(_ p: CGPoint) {
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left)!
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)!
    down.post(tap: .cghidEventTap); usleep(60000); up.post(tap: .cghidEventTap)
}

let argvPid = pid_t(CommandLine.arguments[1])!

func axVal(_ el: AXUIElement, _ attr: String) -> CFTypeRef? {
    var v: CFTypeRef? = nil
    AXUIElementCopyAttributeValue(el, attr as CFString, &v)
    return v
}

var found: [(String, String, CGPoint, CGSize)] = []
var nodeCount = 0
let maxNodes = 4000

func frame(_ el: AXUIElement) -> (CGPoint, CGSize)? {
    guard let pv = axVal(el, kAXPositionAttribute as String),
          CFGetTypeID(pv) == AXValueGetTypeID(),
          let sv = axVal(el, kAXSizeAttribute as String),
          CFGetTypeID(sv) == AXValueGetTypeID() else { return nil }
    var pt = CGPoint.zero, sz = CGSize.zero
    AXValueGetValue(pv as! AXValue, .cgPoint, &pt)
    AXValueGetValue(sv as! AXValue, .cgSize, &sz)
    return (pt, sz)
}

func walk(_ el: AXUIElement, _ depth: Int) {
    if depth > 18 || nodeCount > maxNodes { return }
    nodeCount += 1
    let role = axVal(el, kAXRoleAttribute as String) as? String ?? ""
    let title = (axVal(el, kAXTitleAttribute as String) as? String) ?? ""
    let val = (axVal(el, kAXValueAttribute as String) as? String) ?? ""
    let desc = (axVal(el, kAXDescriptionAttribute as String) as? String) ?? ""
    let label = title.isEmpty ? (val.isEmpty ? desc : val) : title
    if !label.isEmpty {
        if let (p, s) = frame(el) {
            found.append((role, label, p, s))
        }
    }
    if let kids = axVal(el, kAXChildrenAttribute as String) as? [AXUIElement] {
        for k in kids { walk(k, depth + 1) }
    }
}

func dumpPanel(tag: String) {
    let app = AXUIElementCreateApplication(argvPid)
    guard let wins = axVal(app, kAXWindowsAttribute as String) as? [AXUIElement] else {
        print("[\(tag)] 无窗口"); return
    }
    print("[\(tag)] app 窗口数 \(wins.count)")
    for (i, w) in wins.enumerated() {
        let sub = axVal(w, kAXSubroleAttribute as String) as? String ?? ""
        let ti = axVal(w, kAXTitleAttribute as String) as? String ?? ""
        print("  win[\(i)] title=\(ti) subrole=\(sub)")
    }
    found = []; nodeCount = 0
    for w in wins { walk(w, 0) }
    print("[\(tag)] 节点 \(nodeCount) 标注元素 \(found.count)")
    for (role, label, p, s) in found {
        let hit = label.contains("大文件") || label.contains("图片") || label.contains("快捷")
            || label.contains("退出") || label.contains("压缩") || label.contains("启动")
        let mark = hit ? "  <<< 命中" : ""
        print("  \(role) | \(label.prefix(30)) | \(p.x),\(p.y) \(s.width)x\(s.height)\(mark)")
    }
}

dumpPanel(tag: "第一遍")
print("DONE")
