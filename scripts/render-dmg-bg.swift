// render-dmg-bg.swift — dmg 安装背景图渲染：品牌底图 + 拖拽指引（标题/箭头/被拦提示）
// 坐标与 make-dmg.sh 共用同一套（调用方传参），保证箭头与 dmg 内真实图标位置对齐
// 用法: swift render-dmg-bg.swift --bg <底图> --out <输出.png> [--w --h --icon-size --left-cx --right-cx --icon-cy --title --hint1 --hint2]
import AppKit

@MainActor
func main() throws {
    let args = CommandLine.arguments
    func arg(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), args.count > i + 1 else { return nil }
        return args[i + 1]
    }
    func argD(_ name: String, _ def: Double) -> Double {
        guard let v = arg(name), let d = Double(v) else { return def }
        return d
    }
    guard let outPath = arg("--out") else {
        print("用法: swift render-dmg-bg.swift --out <输出.png> [--bg <底图，缺省=自绘黑金底>] [参数见文件头]")
        exit(1)
    }

    let w = argD("--w", 880), h = argD("--h", 467), scale = argD("--scale", 2)
    let iconSize = argD("--icon-size", 128)
    let leftCX = argD("--left-cx", 300), rightCX = argD("--right-cx", 580), iconCY = argD("--icon-cy", 245)
    let title = arg("--title") ?? "拖拽「顺手」安装到 Applications"
    let hint1 = arg("--hint1") ?? "首次打开如果提示「无法验证开发者」"
    let hint2 = arg("--hint2") ?? "系统设置 → 隐私与安全性 → 拉到最下 → 点「仍要打开」（只需一次）"

    let W = CGFloat(w), H = CGFloat(h), S = CGFloat(scale)

    let pw = Int(W * S), ph = Int(H * S)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    if let bgPath = arg("--bg") {
        // 生图底图：等比 cover 铺满
        let bg = NSImage(contentsOfFile: bgPath)!
        let bs = bg.size
        let cover = max(W / bs.width, H / bs.height)
        bg.draw(in: NSRect(x: (W - bs.width * cover) / 2, y: (H - bs.height * cover) / 2,
                           width: bs.width * cover, height: bs.height * cover))
    } else {
        // 自绘底图：与 render-icon.swift 同一套黑金视觉语言（#232838→#2a2138 对角渐变 + 金/紫光晕 + 颗粒）
        let canvas = NSRect(x: 0, y: 0, width: W, height: H)
        let base = NSGradient(colors: [
            NSColor(calibratedRed: 0.137, green: 0.157, blue: 0.220, alpha: 1),
            NSColor(calibratedRed: 0.165, green: 0.129, blue: 0.220, alpha: 1),
        ])!
        base.draw(in: canvas, angle: -70)

        let ctx = NSGraphicsContext.current!.cgContext
        func radial(_ c: NSPoint, _ r: CGFloat, _ col: (CGFloat, CGFloat, CGFloat, CGFloat)) {
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
                NSColor(calibratedRed: col.0, green: col.1, blue: col.2, alpha: col.3).cgColor,
                NSColor(calibratedRed: col.0, green: col.1, blue: col.2, alpha: 0).cgColor,
            ] as CFArray, locations: [0, 1])!
            ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
        }
        radial(NSPoint(x: W * 0.5, y: H * 0.76), W * 0.52, (0.83, 0.69, 0.28, 0.17))  // 上方金晕
        radial(NSPoint(x: W * 0.08, y: H * 0.06), W * 0.42, (0.42, 0.31, 0.60, 0.07)) // 左下紫晕（淡）

        // 底部压暗：全画布单一渐变（色标控制暗区上界），避免分层矩形边界出接缝
        let dim = NSGradient(colorsAndLocations:
            (NSColor.black.withAlphaComponent(0), 0.0),
            (NSColor.black.withAlphaComponent(0), 0.58),
            (NSColor.black.withAlphaComponent(0.30), 1.0))!
        dim.draw(in: canvas, angle: 90)
    }

    // 细颗粒噪点（直接改像素，±亮度微扰，颗粒感）
    if let data = rep.bitmapData {
        let bpp = rep.bitsPerPixel / 8, bpr = rep.bytesPerRow
        for y in 0..<ph {
            let row = data + y * bpr
            for x in 0..<pw {
                let p = row + x * bpp
                let n = Int(Double.random(in: -0.028...0.028) * 255)
                for c in 0..<3 {
                    let v = Int(p[c]) + n
                    p[c] = UInt8(max(0, min(255, v)))
                }
            }
        }
    }

    // 阴影（文字与箭头共用）
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
    shadow.shadowOffset = NSSize(width: 0, height: -1.5)
    shadow.shadowBlurRadius = 6

    // 主标题（中心点从顶部算的 y）
    let titleCY = H - 100
    let para = NSMutableParagraphStyle(); para.alignment = .center
    let titleAttr = NSAttributedString(string: title, attributes: [
        .font: NSFont.systemFont(ofSize: 30, weight: .semibold),
        .foregroundColor: NSColor.white.withAlphaComponent(0.96),
        .paragraphStyle: para, .shadow: shadow,
    ])
    let ts = titleAttr.size()
    titleAttr.draw(at: NSPoint(x: (W - ts.width) / 2, y: titleCY - ts.height / 2))

    // 箭头：圆头粗线 + 三角头，画在两图标之间的空隙
    let ay = H - iconCY
    let x1 = leftCX + iconSize / 2 + 26
    let x2 = rightCX - iconSize / 2 - 26
    let headLen: CGFloat = 17, headH: CGFloat = 27
    NSColor.white.withAlphaComponent(0.88).setFill()
    NSColor.white.withAlphaComponent(0.88).setStroke()
    let line = NSBezierPath()
    line.lineWidth = 8
    line.lineCapStyle = .round
    line.move(to: NSPoint(x: x1, y: ay))
    line.line(to: NSPoint(x: x2 - headLen + 2, y: ay))
    line.stroke()
    let head = NSBezierPath()
    head.move(to: NSPoint(x: x2, y: ay))
    head.line(to: NSPoint(x: x2 - headLen, y: ay + headH / 2))
    head.line(to: NSPoint(x: x2 - headLen, y: ay - headH / 2))
    head.close()
    head.fill()

    // 底部两行被拦指引小字
    let hintPara = NSMutableParagraphStyle(); hintPara.alignment = .center
    for (text, cyFromTop) in [(hint1, 388.0), (hint2, 414.0)] {
        let attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 15),
            .foregroundColor: NSColor.white.withAlphaComponent(0.72),
            .paragraphStyle: hintPara, .shadow: shadow,
        ])
        let s = attr.size()
        attr.draw(at: NSPoint(x: (W - s.width) / 2, y: H - CGFloat(cyFromTop) - s.height / 2))
    }

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render-dmg-bg", code: 1)
    }
    try png.write(to: URL(fileURLWithPath: outPath))
    print("dmg-bg done → \(outPath)")
}

Task { @MainActor in
    do { try main() } catch { print("渲染失败: \(error)"); exit(1) }
    exit(0)
}
RunLoop.main.run()
