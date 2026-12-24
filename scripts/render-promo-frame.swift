// render-promo-frame.swift — 宣传片定版帧渲染：黑金底 + 开场/价值/收尾三种版式
// 用法: swift render-promo-frame.swift --mode open|value|end --out <.png>
//   open: 🖐 + 字标 + slogan；value: --t1 主文案 --t2 辅助；end: logo.png + 标题 + 链接
// 画布 2048x1152（16:9），与本机录屏分辨率一致，素材零缩放
import AppKit

@MainActor
func main() throws {
    let args = CommandLine.arguments
    func arg(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), args.count > i + 1 else { return nil }
        return args[i + 1]
    }
    guard let mode = arg("--mode"), let outPath = arg("--out") else {
        print("用法: swift render-promo-frame.swift --mode open|value|end --out <.png> [--t1 --t2]")
        exit(1)
    }

    let W: CGFloat = 2048, H: CGFloat = 1152, S: CGFloat = 1
    let pw = Int(W * S), ph = Int(H * S)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    // 黑金底（与 render-dmg-bg 同语言）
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
    radial(NSPoint(x: W * 0.5, y: H * 0.62), W * 0.55, (0.83, 0.69, 0.28, 0.16))
    radial(NSPoint(x: W * 0.08, y: H * 0.06), W * 0.42, (0.42, 0.31, 0.60, 0.08))
    let dim = NSGradient(colorsAndLocations:
        (NSColor.black.withAlphaComponent(0), 0.0),
        (NSColor.black.withAlphaComponent(0), 0.58),
        (NSColor.black.withAlphaComponent(0.30), 1.0))!
    dim.draw(in: canvas, angle: 90)

    // 颗粒噪点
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

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
    shadow.shadowOffset = NSSize(width: 0, height: -2)
    shadow.shadowBlurRadius = 8

    func drawCentered(_ text: String, size: CGFloat, weight: NSFont.Weight,
                      alpha: CGFloat, cyFromTop: CGFloat, color: NSColor? = nil) {
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let attr = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: color ?? NSColor.white.withAlphaComponent(alpha),
            .paragraphStyle: para, .shadow: shadow,
        ])
        let s = attr.size()
        attr.draw(at: NSPoint(x: (W - s.width) / 2, y: H - cyFromTop - s.height / 2))
    }

    switch mode {
    case "open":
        // 官方 logo 居中（与收尾帧头尾呼应，品牌统一）
        if let logoPath = arg("--logo"), let logo = NSImage(contentsOfFile: logoPath) {
            let d: CGFloat = 260
            logo.draw(in: NSRect(x: (W - d) / 2, y: H - 480 - d / 2, width: d, height: d))
        } else {
            let hand = NSAttributedString(string: "🖖", attributes: [
                .font: NSFont.systemFont(ofSize: 220),
            ])
            let hs = hand.size()
            hand.draw(at: NSPoint(x: (W - hs.width) / 2, y: H - 480 - hs.height / 2))
        }
        drawCentered("顺手", size: 150, weight: .semibold, alpha: 0.97, cyFromTop: 665)
        drawCentered("汇能于一 · 应手而生", size: 44, weight: .regular, alpha: 0.72, cyFromTop: 775)
    case "value":
        let t1 = arg("--t1") ?? "数据不出本机"
        let t2 = arg("--t2") ?? ""
        drawCentered(t1, size: 120, weight: .bold, alpha: 0.97, cyFromTop: 520)
        if !t2.isEmpty {
            drawCentered(t2, size: 44, weight: .regular, alpha: 0.62, cyFromTop: 640)
        }
    case "end":
        // 官方 logo.png 居中
        if let logoPath = arg("--logo"), let logo = NSImage(contentsOfFile: logoPath) {
            let d: CGFloat = 230
            logo.draw(in: NSRect(x: (W - d) / 2, y: H - 400 - d / 2, width: d, height: d))
        }
        drawCentered("顺手 · 菜单栏小工具箱", size: 88, weight: .semibold, alpha: 0.97, cyFromTop: 640)
        drawCentered("免费 · 开源 · 本地优先", size: 40, weight: .regular, alpha: 0.62, cyFromTop: 730)
        drawCentered("llit.cn/shunshou   ·   github.com/llitgq/shunshou", size: 30, weight: .regular,
                     alpha: 0.5, cyFromTop: 810, color: NSColor(calibratedRed: 0.83, green: 0.69, blue: 0.28, alpha: 0.55))
    default:
        print("未知 mode: \(mode)"); exit(1)
    }

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render-promo-frame", code: 1)
    }
    try png.write(to: URL(fileURLWithPath: outPath))
    print("frame done → \(outPath)")
}

Task { @MainActor in
    do { try main() } catch { print("渲染失败: \(error)"); exit(1) }
    exit(0)
}
RunLoop.main.run()
