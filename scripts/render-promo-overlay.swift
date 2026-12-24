// render-promo-overlay.swift — 宣传片字幕层：透明底 2048x1152，左上黑金胶囊快捷键 + 底部功能名
// 用法: swift render-promo-overlay.swift --label "截图标注" --hotkey "⌥A" --out <.png>
import AppKit

@MainActor
func main() throws {
    let args = CommandLine.arguments
    func arg(_ name: String) -> String? {
        guard let i = args.firstIndex(of: name), args.count > i + 1 else { return nil }
        return args[i + 1]
    }
    guard let label = arg("--label"), let outPath = arg("--out") else {
        print("用法: swift render-promo-overlay.swift --label <功能名> [--hotkey <⌥A>] --out <.png>")
        exit(1)
    }
    let hotkey = arg("--hotkey") ?? ""

    let W: CGFloat = 2048, H: CGFloat = 1152
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    defer { NSGraphicsContext.restoreGraphicsState() }

    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.55)
    shadow.shadowOffset = NSSize(width: 0, height: -2)
    shadow.shadowBlurRadius = 7

    // ── 左下角压角排版（Linear/Arc 风大字）：快捷键胶囊在上，功能名大字在下 ──
    if !hotkey.isEmpty {
        let hkAttr = NSAttributedString(string: hotkey, attributes: [
            .font: NSFont.systemFont(ofSize: 50, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
        ])
        let hkSize = hkAttr.size()
        let padX: CGFloat = 34, padY: CGFloat = 15
        let capW = hkSize.width + padX * 2
        let capH = hkSize.height + padY * 2
        let capRect = NSRect(x: 90, y: H - 200 - capH, width: capW, height: capH)
        let capPath = NSBezierPath(roundedRect: capRect, xRadius: capH / 2, yRadius: capH / 2)
        NSColor.black.withAlphaComponent(0.52).setFill()
        capPath.fill()
        NSColor(calibratedRed: 0.83, green: 0.69, blue: 0.28, alpha: 0.75).setStroke()
        capPath.lineWidth = 2.5
        capPath.stroke()
        hkAttr.draw(at: NSPoint(x: capRect.minX + padX, y: capRect.minY + padY - 2))
    }

    let labelAttr = NSAttributedString(string: label, attributes: [
        .font: NSFont.systemFont(ofSize: 96, weight: .bold),
        .foregroundColor: NSColor.white.withAlphaComponent(0.97),
        .shadow: shadow,
    ])
    let ls = labelAttr.size()
    labelAttr.draw(at: NSPoint(x: 86, y: H - ls.height - 86))
    // 功能名下方金色短线装饰
    let lineW: CGFloat = min(240, ls.width * 0.42)
    let lineRect = NSRect(x: 90, y: H - ls.height - 104, width: lineW, height: 4)
    let gold = NSGradient(colors: [
        NSColor(calibratedRed: 0.83, green: 0.69, blue: 0.28, alpha: 0.0),
        NSColor(calibratedRed: 0.83, green: 0.69, blue: 0.28, alpha: 0.9),
        NSColor(calibratedRed: 0.83, green: 0.69, blue: 0.28, alpha: 0.0),
    ])!
    gold.draw(in: lineRect, angle: 0)

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render-promo-overlay", code: 1)
    }
    try png.write(to: URL(fileURLWithPath: outPath))
    print("overlay done → \(outPath)")
}

Task { @MainActor in
    do { try main() } catch { print("渲染失败: \(error)"); exit(1) }
    exit(0)
}
RunLoop.main.run()
