// render-icon.swift — 应用图标渲染器：手势 emoji + 渐变底 → iconset → .icns
// 用法: swift render-icon.swift <输出目录> [--extra none|dot|brand] [--bg1 #232838 --bg2 #2a2138 --bg3 #171a24]
// 渲染与系统 emoji 字体一致（Apple Color Emoji），产出的 icns 与状态栏/开场动画同一只手
import AppKit

@MainActor
func render(size: Int, bg: (CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat), extra: String, outDir: String) throws {
    let s = CGFloat(size)
    let img = NSImage(size: NSSize(width: s, height: s))
    img.lockFocus()

    // 渐变底铺满（squircle 圆角由 icns 系统裁切？——不，macOS 图标需自带圆角）
    // macOS Big Sur+ 图标规范：1024 画布上图标主体约 824×824 居中、圆角 ~185，
    // 系统会在部分场景自动加 mask，但 icns 本体要带透明边距+圆角。
    let canvas = s
    let iconSize = canvas * 0.824
    let iconOrigin = (canvas - iconSize) / 2
    let radius = iconSize * 0.2237

    let iconRect = NSRect(x: iconOrigin, y: iconOrigin, width: iconSize, height: iconSize)

    // 透明底
    NSColor.clear.setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: canvas, height: canvas)).fill()

    // squircle 路径裁切
    let path = NSBezierPath(roundedRect: iconRect, xRadius: radius, yRadius: radius)
    path.addClip()

    // 渐变底
    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: bg.0, green: bg.1, blue: bg.2, alpha: 1),
        NSColor(calibratedRed: bg.3, green: bg.4, blue: bg.5, alpha: 1),
    ])!
    gradient.draw(in: iconRect, angle: -70)

    // 手势 emoji 居中（占图标 ~52%）
    let hand = NSAttributedString(string: "🖖", attributes: [
        .font: NSFont.systemFont(ofSize: iconSize * 0.52),
    ])
    let handSize = hand.size()
    hand.draw(at: NSPoint(x: iconRect.midX - handSize.width / 2,
                          y: iconRect.midY - handSize.height / 2 + iconSize * 0.02))

    // 附加元素
    if extra == "dot" {
        let dotR = iconSize * 0.052
        let dotRect = NSRect(x: iconRect.maxX - iconSize * 0.16 - dotR,
                             y: iconRect.maxY - iconSize * 0.16 - dotR,
                             width: dotR * 2, height: dotR * 2)
        NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1).setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }
    if extra == "brand" {
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let brand = NSAttributedString(string: "顺手", attributes: [
            .font: NSFont.systemFont(ofSize: iconSize * 0.115, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.94, alpha: 1),
            .kern: iconSize * 0.03,
            .paragraphStyle: para,
        ])
        let bs = brand.size()
        brand.draw(in: NSRect(x: iconRect.minX, y: iconRect.minY + iconSize * 0.085,
                              width: iconRect.width, height: bs.height))
    }

    img.unlockFocus()

    guard let tiff = img.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "render", code: 1)
    }
    try png.write(to: URL(fileURLWithPath: outDir).appendingPathComponent("icon_\(size)x\(size).png"))
}

@MainActor
func main() async throws {
    let args = CommandLine.arguments
    guard args.count >= 2 else { print("用法: swift render-icon.swift <输出目录> [--extra none|dot|brand]"); exit(1) }
    let outDir = args[1]
    var extra = "none"
    if let i = args.firstIndex(of: "--extra"), args.count > i + 1 { extra = args[i + 1] }

    try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
    // iconset 规格全部尺寸（@2x 用大尺寸文件名表达）
    let sizes = [16, 32, 64, 128, 256, 512, 1024]
    for size in sizes {
        try render(size: size, bg: (0.137, 0.157, 0.220, 0.165, 0.129, 0.220), extra: extra, outDir: outDir)
    }
    // 渲染完再补 @2x（大一号尺寸直接复制，渲染结果相同）
    for size in sizes where size <= 512 {
        let src = URL(fileURLWithPath: outDir).appendingPathComponent("icon_\(size * 2)x\(size * 2).png")
        let dst = URL(fileURLWithPath: outDir).appendingPathComponent("icon_\(size)x\(size)@2x.png")
        if FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.removeItem(at: dst)
        }
        try FileManager.default.copyItem(at: src, to: dst)
    }
    print("iconset done → \(outDir)")
}

Task { @MainActor in
    do { try await main() } catch { print("渲染失败: \(error)"); exit(1) }
    exit(0)
}

// 让主循环跑起来
RunLoop.main.run()
