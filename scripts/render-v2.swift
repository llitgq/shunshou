// render-v2.swift — 顺手宣传片 v2 逐帧合成渲染器
// 用法: swift render-v2.swift --seg s0 --frame 40 --out /tmp/x.png   (单帧预览)
//       swift render-v2.swift --seg s0 --out-dir 宣传片/帧-v2/s0      (整段帧序列)
// 画布 2048x1152 @25fps。层序: 背景缓存 → 道具/UI素材 → 光标 → 字幕/信息栏
import AppKit
import CoreGraphics
import Foundation

let W: CGFloat = 2048, H: CGFloat = 1152
let FPS = 25

// ---------- 缓动 ----------
func clamp01(_ v: Double) -> Double { min(1, max(0, v)) }
func easeOutCubic(_ t: Double) -> Double { let x = clamp01(t); return 1 - pow(1 - x, 3) }
func easeInOutCubic(_ t: Double) -> Double { let x = clamp01(t); return x < 0.5 ? 4*x*x*x : 1 - pow(-2*x+2, 3)/2 }
func easeOutBack(_ t: Double) -> Double { let c1 = 1.70158, c3 = c1 + 1; let x = clamp01(t); return 1 + c3*pow(x-1, 3) + c1*pow(x-1, 2) }
func seg(_ t: Double, _ a: Double, _ b: Double) -> Double { clamp01((t - a) / (b - a)) }
func lerp(_ a: CGFloat, _ b: CGFloat, _ t: Double) -> CGFloat { a + (b - a) * CGFloat(t) }

// ---------- 颜色 ----------
func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor {
    NSColor(calibratedRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
}
let GOLD = rgb(0.83, 0.69, 0.28)
let GOLD_BRIGHT = rgb(0.95, 0.82, 0.42)

// ---------- 确定性伪随机（颗粒/散布用） ----------
func drand(_ seed: Int) -> Double {
    var x = (seed &* 2654435761) & 0x7fffffff
    x = (x ^ (x >> 13)) &* 1274126177
    return Double(x & 0x7fffffff) / Double(0x7fffffff)
}

// ---------- 背景缓存（黑金渐变 + 光斑 + 颗粒，烘焙一次） ----------
let BG_CACHE = ".build/promo-v2/bg-cache.png"
func makeBackground() -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let canvas = NSRect(x: 0, y: 0, width: W, height: H)
    let base = NSGradient(colors: [rgb(0.137, 0.157, 0.220), rgb(0.165, 0.129, 0.220)])!
    base.draw(in: canvas, angle: -70)
    func radial(_ c: NSPoint, _ r: CGFloat, _ col: (Double, Double, Double, Double)) {
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
            rgb(col.0, col.1, col.2, col.3).cgColor, rgb(col.0, col.1, col.2, 0).cgColor] as CFArray,
            locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: c, startRadius: 0, endCenter: c, endRadius: r, options: [])
    }
    radial(NSPoint(x: W*0.5, y: H*0.62), W*0.55, (0.83, 0.69, 0.28, 0.15))
    radial(NSPoint(x: W*0.08, y: H*0.06), W*0.42, (0.42, 0.31, 0.60, 0.09))
    radial(NSPoint(x: W*0.92, y: H*0.85), W*0.38, (0.28, 0.45, 0.55, 0.06))
    let dim = NSGradient(colorsAndLocations:
        (NSColor.black.withAlphaComponent(0), 0.0), (NSColor.black.withAlphaComponent(0), 0.55),
        (NSColor.black.withAlphaComponent(0.32), 1.0))!
    dim.draw(in: canvas, angle: 90)
    // 颗粒烘焙
    if let data = rep.bitmapData {
        let bpp = rep.bitsPerPixel / 8, bpr = rep.bytesPerRow
        for y in 0..<Int(H) {
            let row = data + y * bpr
            for x in 0..<Int(W) {
                let p = row + x * bpp
                let n = Int((drand(y * Int(W) + x) - 0.5) * 14)
                for c in 0..<3 { p[c] = UInt8(max(0, min(255, Int(p[c]) + n))) }
            }
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    let img = NSImage(size: NSSize(width: W, height: H))
    img.addRepresentation(rep)
    return img
}
func loadBackground() -> NSImage {
    if FileManager.default.fileExists(atPath: BG_CACHE),
       let img = NSImage(contentsOfFile: BG_CACHE) { return img }
    let img = makeBackground()
    try? FileManager.default.createDirectory(atPath: ".build/promo-v2", withIntermediateDirectories: true)
    let tiff = img.tiffRepresentation!
    let rep = NSBitmapImageRep(data: tiff)!
    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: BG_CACHE))
    return img
}

// ---------- 绘制原语 ----------
func drawImage(_ ctx: CGContext, _ img: NSImage, at rect: NSRect, opacity: Double = 1, radius: CGFloat = 0) {
    guard opacity > 0.001 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    if radius > 0 {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(path); ctx.clip()
    }
    img.draw(in: rect)
    ctx.restoreGState()
}

func drawText(_ ctx: CGContext, _ s: String, font: NSFont, color: NSColor, at p: NSPoint,
              opacity: Double = 1, align: NSTextAlignment = .left, shadow: Bool = false) {
    guard opacity > 0.001, !s.isEmpty else { return }
    let para = NSMutableParagraphStyle(); para.alignment = align
    var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: para]
    if shadow { attrs[.shadow] = { let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.55); sh.shadowBlurRadius = 12; sh.shadowOffset = NSSize(width: 0, height: -4); return sh }() }
    (s as NSString).draw(at: p, withAttributes: attrs)
}
func textWidth(_ s: String, _ font: NSFont) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }

func rounded(_ ctx: CGContext, _ r: NSRect, _ radius: CGFloat, fill: NSColor? = nil, stroke: NSColor? = nil, lineWidth: CGFloat = 2) {
    let p = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if let f = fill { ctx.setFillColor(f.cgColor); ctx.addPath(p); ctx.fillPath() }
    if let s = stroke { ctx.setStrokeColor(s.cgColor); ctx.setLineWidth(lineWidth); ctx.addPath(p); ctx.strokePath() }
}

// 快捷键徽章：金描边 pill + 键位文字
func drawKeyBadge(_ ctx: CGContext, _ combo: String, center: NSPoint, opacity: Double = 1, scale: CGFloat = 1) {
    guard opacity > 0.001 else { return }
    let font = NSFont.monospacedSystemFont(ofSize: 30 * scale, weight: .semibold)
    let tw = textWidth(combo, font)
    let pad: CGFloat = 26 * scale, hh: CGFloat = 58 * scale
    let r = NSRect(x: center.x - (tw + pad*2)/2, y: center.y - hh/2, width: tw + pad*2, height: hh)
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    rounded(ctx, r, hh/2, fill: rgb(0.10, 0.10, 0.13, 0.85))
    rounded(ctx, r, hh/2, stroke: GOLD, lineWidth: 2.5)
    drawText(ctx, combo, font: font, color: rgb(0.96, 0.93, 0.85), at: NSPoint(x: r.minX + pad, y: r.minY + (hh - font.capHeight)/2 + 4*scale))
    ctx.restoreGState()
}

// 底部动态字幕
func drawCaption(_ ctx: CGContext, _ s: String, opacity: Double, y: CGFloat = 86, slideUp: Double = 0) {
    guard opacity > 0.001 else { return }
    let font = NSFont.systemFont(ofSize: 36, weight: .medium)
    let tw = textWidth(s, font)
    let pw = tw + 72, ph: CGFloat = 74
    let cx = W/2, py = y - CGFloat(slideUp) * 14
    let r = NSRect(x: cx - pw/2, y: py, width: pw, height: ph)
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    rounded(ctx, r, ph/2, fill: rgb(0.06, 0.06, 0.09, 0.72))
    rounded(ctx, r, ph/2, stroke: rgb(1, 1, 1, 0.14), lineWidth: 1.5)
    drawText(ctx, s, font: font, color: rgb(0.94, 0.94, 0.96), at: NSPoint(x: r.minX + 36, y: r.minY + (ph - font.capHeight)/2 + 3))
    ctx.restoreGState()
}

// macOS 光标（经典箭头路径）+ 点击涟漪
func drawCursor(_ ctx: CGContext, _ p: NSPoint, opacity: Double = 1, ripple: Double = 0) {
    if ripple > 0.001 {
        let rr = 16 + CGFloat(ripple) * 30
        ctx.saveGState()
        ctx.setAlpha(CGFloat((1 - ripple) * 0.8))
        ctx.setStrokeColor(rgb(1, 1, 1, 0.9).cgColor); ctx.setLineWidth(3)
        ctx.strokeEllipse(in: NSRect(x: p.x - rr, y: p.y - rr, width: rr*2, height: rr*2))
        ctx.restoreGState()
    }
    guard opacity > 0.001 else { return }
    // 箭头以 p 为热点（尖端）
    let pts: [NSPoint] = [
        NSPoint(x: 0, y: 0), NSPoint(x: 0, y: -17.5), NSPoint(x: 4.6, y: -13.2),
        NSPoint(x: 7.4, y: -6.9), NSPoint(x: 9.9, y: -12.6), NSPoint(x: 12.4, y: -11.6),
        NSPoint(x: 9.9, y: -5.9), NSPoint(x: 16.4, y: -5.2), NSPoint(x: 0, y: 0)]
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    ctx.translateBy(x: p.x, y: p.y)
    ctx.scaleBy(x: 1.9, y: 1.9)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: pts[0].x, y: pts[0].y))
    for pt in pts.dropFirst() { path.addLine(to: CGPoint(x: pt.x, y: pt.y)) }
    path.closeSubpath()
    ctx.addPath(path)
    ctx.setFillColor(NSColor.black.withAlphaComponent(0.85).cgColor)
    ctx.setLineWidth(1.1); ctx.setStrokeColor(NSColor.black.cgColor)
    ctx.drawPath(using: .fillStroke)
    ctx.translateBy(x: -1.4, y: 1.4)
    ctx.addPath(path)
    ctx.setFillColor(NSColor.white.cgColor)
    ctx.fillPath()
    ctx.restoreGState()
}

// ---------- 素材加载 ----------
func loadAsset(_ path: String) -> NSImage? {
    if let img = NSImage(contentsOfFile: path) { return img }
    print("⚠️ 素材缺失: \(path)")
    return nil
}

let UI = "宣传片/素材/ui-raw/"
// 素材缓存（整段渲染时避免反复解码）
var ASSET_CACHE: [String: NSImage] = [:]
func asset(_ path: String) -> NSImage? {
    if let c = ASSET_CACHE[path] { return c }
    guard let img = loadAsset(path) else { return nil }
    ASSET_CACHE[path] = img
    return img
}

// ---------- 通用组件 ----------
// 真实截图素材：阴影 + 圆角裁切 + 微描边（crop: 素材内子区域 (x,y,w,h)，y 从顶部起）
func drawScreenAsset(_ ctx: CGContext, _ path: String, at r: NSRect, opacity: Double = 1, radius: CGFloat = 14, shadow: Bool = true, crop: NSRect? = nil) {
    guard let img0 = asset(path), opacity > 0.001 else { return }
    let img: NSImage
    if let c = crop {
        guard let cg = img0.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
        let sub = cg.cropping(to: CGRect(x: c.minX, y: c.minY, width: c.width, height: c.height))!
        img = NSImage(cgImage: sub, size: NSSize(width: c.width, height: c.height))
    } else { img = img0 }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    if shadow {
        ctx.setShadow(offset: NSSize(width: 0, height: -30), blur: 70, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        rounded(ctx, r, radius, fill: rgb(0.1, 0.1, 0.12))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
    }
    let clip = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
    ctx.addPath(clip); ctx.clip()
    img.draw(in: r)
    ctx.restoreGState()
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    rounded(ctx, r.insetBy(dx: 0.5, dy: 0.5), radius, stroke: rgb(1, 1, 1, 0.10), lineWidth: 1)
    ctx.restoreGState()
}

// 左侧信息栏：功能名 + 卖点 + 快捷键徽章 + chips
func drawInfoPanel(_ ctx: CGContext, title: String, tagline: String, key: String,
                   chips: [String], opacity: Double, slide: Double = 0) {
    guard opacity > 0.001 else { return }
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    let x: CGFloat = 96 + CGFloat(slide) * 26
    let titleF = NSFont.systemFont(ofSize: 92, weight: .semibold)
    drawText(ctx, title, font: titleF, color: rgb(0.96, 0.96, 0.98),
             at: NSPoint(x: x, y: H * 0.70), shadow: true)
    let tagF = NSFont.systemFont(ofSize: 34, weight: .medium)
    drawText(ctx, tagline, font: tagF, color: rgb(0.78, 0.78, 0.82),
             at: NSPoint(x: x, y: H * 0.70 - 108))
    drawKeyBadge(ctx, key, center: NSPoint(x: x + textWidth(key, NSFont.monospacedSystemFont(ofSize: 30, weight: .semibold)) / 2 + 26, y: H * 0.70 - 208))
    // chips
    let chipF = NSFont.systemFont(ofSize: 26, weight: .medium)
    var cx = x
    let cy: CGFloat = H * 0.70 - 300
    for c in chips {
        let cw = textWidth(c, chipF) + 40
        let r = NSRect(x: cx, y: cy, width: cw, height: 48)
        rounded(ctx, r, 24, fill: rgb(0.83, 0.69, 0.28, 0.10))
        rounded(ctx, r, 24, stroke: rgb(0.83, 0.69, 0.28, 0.55), lineWidth: 1.5)
        drawText(ctx, c, font: chipF, color: rgb(0.92, 0.83, 0.60), at: NSPoint(x: cx + 20, y: cy + 11))
        cx += cw + 18
    }
    // 金色竖线装饰
    ctx.setFillColor(GOLD.cgColor)
    ctx.fill(NSRect(x: x - 34, y: H * 0.70 - 300, width: 4, height: 340))
    ctx.restoreGState()
}

// 相机变换（推近）
func camera(_ ctx: CGContext, zoom: CGFloat, center: NSPoint, body: () -> Void) {
    ctx.saveGState()
    ctx.translateBy(x: W / 2, y: H / 2)
    ctx.scaleBy(x: zoom, y: zoom)
    ctx.translateBy(x: -center.x, y: -center.y)
    body()
    ctx.restoreGState()
}

// toast（绿色对勾 + 文字）
func drawToast(_ ctx: CGContext, _ s: String, center: NSPoint, opacity: Double) {
    guard opacity > 0.001 else { return }
    let font = NSFont.systemFont(ofSize: 30, weight: .semibold)
    let tw = textWidth(s, font)
    let w = tw + 130, h: CGFloat = 68
    let r = NSRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    ctx.setShadow(offset: NSSize(width: 0, height: -14), blur: 40, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    rounded(ctx, r, h / 2, fill: rgb(0.12, 0.14, 0.13, 0.94))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    // 绿色对勾
    let cc = NSPoint(x: r.minX + 34, y: r.midY)
    ctx.setStrokeColor(rgb(0.30, 0.85, 0.45).cgColor); ctx.setLineWidth(4); ctx.setLineCap(.round)
    ctx.move(to: NSPoint(x: cc.x - 11, y: cc.y + 2)); ctx.addLine(to: NSPoint(x: cc.x - 3, y: cc.y - 7))
    ctx.addLine(to: NSPoint(x: cc.x + 10, y: cc.y + 8)); ctx.strokePath()
    drawText(ctx, s, font: font, color: rgb(0.94, 0.96, 0.94), at: NSPoint(x: r.minX + 60, y: r.minY + (h - font.capHeight) / 2 + 2))
    ctx.restoreGState()
}

// 波形条（合成装饰，语音段用）
func drawWave(_ ctx: CGContext, _ r: NSRect, frame: Int, opacity: Double) {
    guard opacity > 0.001 else { return }
    let n = 42
    let bw: CGFloat = 6, gap: CGFloat = 5
    ctx.saveGState()
    ctx.setAlpha(CGFloat(opacity))
    for i in 0..<n {
        let seed = i * 7 + frame * 13
        let base = 0.18 + 0.62 * abs(sin(Double(i) * 0.55 + Double(frame) * 0.31))
        let h = r.height * CGFloat(0.15 + base * (0.55 + 0.45 * drand(seed)))
        let x = r.minX + CGFloat(i) * (bw + gap)
        let y = r.midY - h / 2
        let g = NSGradient(colors: [GOLD_BRIGHT, GOLD])!
        g.draw(in: NSRect(x: x, y: y, width: bw, height: h), angle: -90)
    }
    ctx.restoreGState()
}

// 打字机揭示：先用素材自身纸面色盖住文字行，再按字符数 clip 逐字显示
func drawTypewriter(_ ctx: CGContext, _ path: String, at r: NSRect,
                    charW: CGFloat, chars: Int, textX: CGFloat, textY: CGFloat, textH: CGFloat,
                    progress: Double, cursor: Bool) {
    guard let img = asset(path) else { return }
    let iw = img.size.width, ih = img.size.height
    let sx = r.width / iw, sy = r.height / ih
    // 1) 采样纸面色（文字行上方空白处）
    var paper = rgb(1, 1, 1)
    if let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
        let px = max(0, min(Int(cg.width) - 1, Int(textX) + 5))
        let py = max(0, min(Int(cg.height) - 1, Int(cg.height) - Int(textY) + 8)) // y 翻转：图内 y 从顶部
        if let data = cg.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            let bpr = cg.bytesPerRow, bpp = cg.bitsPerPixel / 8
            let o = py * bpr + px * bpp
            if o + 2 < CFDataGetLength(data) {
                paper = rgb(Double(bytes[o]) / 255, Double(bytes[o+1]) / 255, Double(bytes[o+2]) / 255)
            }
        }
    }
    let fullR = NSRect(x: r.minX + (textX - 3) * sx, y: r.maxY - (textY + textH + 2) * sy,
                       width: (CGFloat(chars) * charW + 30) * sx, height: (textH + 6) * sy)
    ctx.saveGState()
    ctx.setFillColor(paper.cgColor)
    ctx.fill(fullR)
    ctx.restoreGState()
    // 2) 逐字揭示
    let shown = min(chars, Int(Double(chars) * clamp01(progress)))
    if shown > 0 {
        ctx.saveGState()
        let clipR = NSRect(x: r.minX + textX * sx, y: r.maxY - (textY + textH) * sy,
                           width: CGFloat(shown) * charW * sx, height: textH * sy)
        ctx.clip(to: clipR)
        img.draw(in: r)
        ctx.restoreGState()
    }
    if cursor {
        let blink = Int(progress * 40) % 10 < 6
        if blink {
            let cxp = r.minX + (textX + CGFloat(shown) * charW + 2) * sx
            ctx.saveGState()
            ctx.setFillColor(rgb(0.10, 0.45, 0.95).cgColor)
            ctx.fill(NSRect(x: cxp, y: r.maxY - (textY + textH + 2) * sy, width: 2.6 * sx, height: (textH + 4) * sy))
            ctx.restoreGState()
        }
    }
}

// 笔迹路径（红色箭头标注演示，S1 用）：沿折线逐渐画出
func drawStroke(_ ctx: CGContext, _ pts: [NSPoint], progress: Double, color: NSColor, width: CGFloat, arrow: Bool) {
    guard progress > 0.001, pts.count >= 2 else { return }
    // 累计长度
    var lens: [CGFloat] = [0]
    for i in 1..<pts.count { lens.append(lens[i-1] + hypot(pts[i].x - pts[i-1].x, pts[i].y - pts[i-1].y)) }
    let total = lens[pts.count - 1]
    let target = CGFloat(clamp01(progress)) * total
    ctx.saveGState()
    ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setShadow(offset: NSSize(width: 0, height: -3), blur: 6, color: color.withAlphaComponent(0.4).cgColor)
    var p = pts[0]
    ctx.move(to: p)
    for i in 1..<pts.count {
        if lens[i] <= target {
            ctx.addLine(to: pts[i]); p = pts[i]
        } else {
            let k = (target - lens[i-1]) / (lens[i] - lens[i-1])
            p = NSPoint(x: pts[i-1].x + (pts[i].x - pts[i-1].x) * k, y: pts[i-1].y + (pts[i].y - pts[i-1].y) * k)
            ctx.addLine(to: p)
            break
        }
    }
    ctx.strokePath()
    if arrow, progress > 0.98 {
        // 末段方向画箭头头
        let a = pts[pts.count - 2], b = pts[pts.count - 1]
        let ang = atan2(b.y - a.y, b.x - a.x)
        for da in [2.5, -2.5] {
            ctx.move(to: b)
            ctx.addLine(to: NSPoint(x: b.x + cos(ang + da) * 26, y: b.y + sin(ang + da) * 26))
        }
        ctx.strokePath()
    }
    ctx.restoreGState()
}

// 矩形框逐边画出（黄框，S1 用）
func drawBoxStroke(_ ctx: CGContext, _ r: NSRect, progress: Double, color: NSColor, width: CGFloat) {
    guard progress > 0.001 else { return }
    let per = CGFloat(clamp01(progress)) * 2 * (r.width + r.height)
    ctx.saveGState()
    ctx.setStrokeColor(color.cgColor); ctx.setLineWidth(width); ctx.setLineCap(.round)
    var remain = per
    func walk(_ from: NSPoint, _ to: NSPoint) {
        guard remain > 0 else { return }
        let segLen = hypot(to.x - from.x, to.y - from.y)
        if remain >= segLen { ctx.move(to: from); ctx.addLine(to: to); remain -= segLen }
        else {
            let k = remain / segLen
            ctx.move(to: from)
            ctx.addLine(to: NSPoint(x: from.x + (to.x - from.x) * k, y: from.y + (to.y - from.y) * k))
            remain = 0
        }
    }
    walk(NSPoint(x: r.minX, y: r.maxY), NSPoint(x: r.maxX, y: r.maxY))
    walk(NSPoint(x: r.maxX, y: r.maxY), NSPoint(x: r.maxX, y: r.minY))
    walk(NSPoint(x: r.maxX, y: r.minY), NSPoint(x: r.minX, y: r.minY))
    walk(NSPoint(x: r.minX, y: r.minY), NSPoint(x: r.minX, y: r.maxY))
    ctx.strokePath()
    ctx.restoreGState()
}

// ---------- 道具绘制（演示内容物，允许合成绘制） ----------
// p01 季度报告文档卡
func drawPropReport(_ ctx: CGContext, _ r: NSRect, opacity: Double = 1) {
    ctx.saveGState(); ctx.setAlpha(CGFloat(opacity))
    // 窗体阴影
    ctx.setShadow(offset: NSSize(width: 0, height: -26), blur: 60, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    rounded(ctx, r, 18, fill: rgb(0.985, 0.985, 0.99))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    // 标题栏
    let tb = NSRect(x: r.minX, y: r.maxY - 44, width: r.width, height: 44)
    rounded(ctx, tb, 18, fill: rgb(0.93, 0.93, 0.95))
    for (i, c) in [rgb(0.95,0.29,0.26), rgb(0.98,0.74,0.18), rgb(0.21,0.81,0.34)].enumerated() {
        ctx.setFillColor(c.cgColor)
        ctx.fillEllipse(in: NSRect(x: r.minX + 18 + CGFloat(i)*24, y: tb.midY - 6, width: 12, height: 12))
    }
    drawText(ctx, "季度数据报告 · 机密", font: NSFont.systemFont(ofSize: 17, weight: .medium), color: rgb(0.42, 0.42, 0.46),
             at: NSPoint(x: r.midX - 90, y: tb.minY + 13))
    // 内容
    let pad: CGFloat = 44
    let titleF = NSFont.systemFont(ofSize: 34, weight: .bold)
    drawText(ctx, "2026 Q4 季度经营数据", font: titleF, color: rgb(0.12, 0.12, 0.14), at: NSPoint(x: r.minX + pad, y: r.maxY - 108))
    let bodyF = NSFont.systemFont(ofSize: 24, weight: .regular)
    let lines = ["本季度营收 1,284 万元，环比增长 23%。", "毛利率 41.6%，符合年初预期。",
                 "华东区贡献最大，占比 38%。", "新客获取成本下降 12%，留存率上升。",
                 "四季度重点：渠道下沉与老客复购。"]
    for (i, l) in lines.enumerated() {
        drawText(ctx, l, font: bodyF, color: rgb(0.28, 0.28, 0.32),
                 at: NSPoint(x: r.minX + pad, y: r.maxY - 170 - CGFloat(i) * 52))
    }
    // 数字高亮条
    let hl = NSRect(x: r.minX + pad - 12, y: r.maxY - 176, width: textWidth("本季度营收 1,284 万元，环比增长 23%。", bodyF) + 24, height: 40)
    rounded(ctx, hl, 8, fill: rgb(0.95, 0.55, 0.12, 0.16))
    ctx.restoreGState()
}

// p02 备忘录（带光标行）
func drawPropNotes(_ ctx: CGContext, _ r: NSRect, typed: String, opacity: Double = 1, cursorBlink: Bool = true) {
    ctx.saveGState(); ctx.setAlpha(CGFloat(opacity))
    ctx.setShadow(offset: NSSize(width: 0, height: -26), blur: 60, color: NSColor.black.withAlphaComponent(0.5).cgColor)
    rounded(ctx, r, 18, fill: rgb(0.99, 0.97, 0.92))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let tb = NSRect(x: r.minX, y: r.maxY - 44, width: r.width, height: 44)
    for (i, c) in [rgb(0.95,0.29,0.26), rgb(0.98,0.74,0.18), rgb(0.21,0.81,0.34)].enumerated() {
        ctx.setFillColor(c.cgColor)
        ctx.fillEllipse(in: NSRect(x: r.minX + 18 + CGFloat(i)*24, y: tb.minY + 16, width: 12, height: 12))
    }
    drawText(ctx, "备忘录", font: NSFont.systemFont(ofSize: 17, weight: .medium), color: rgb(0.55, 0.52, 0.45), at: NSPoint(x: r.midX - 32, y: tb.minY + 13))
    let bodyF = NSFont.systemFont(ofSize: 26, weight: .regular)
    drawText(ctx, "12月20日", font: NSFont.boldSystemFont(ofSize: 30), color: rgb(0.25, 0.23, 0.18), at: NSPoint(x: r.minX + 40, y: r.maxY - 96))
    drawText(ctx, "今天要发的视频脚本：", font: bodyF, color: rgb(0.30, 0.28, 0.24), at: NSPoint(x: r.minX + 40, y: r.maxY - 160))
    // 光标行（语音正在打入）
    let cy = r.maxY - 214
    drawText(ctx, typed, font: bodyF, color: rgb(0.16, 0.16, 0.18), at: NSPoint(x: r.minX + 40, y: cy))
    let tw = textWidth(typed, bodyF)
    if cursorBlink {
        ctx.setFillColor(rgb(0.10, 0.45, 0.95).cgColor)
        ctx.fill(NSRect(x: r.minX + 40 + tw + 3, y: cy - 4, width: 3, height: 34))
    }
    ctx.restoreGState()
}

// p03 编辑器（深色）
func drawPropEditor(_ ctx: CGContext, _ r: NSRect, opacity: Double = 1) {
    ctx.saveGState(); ctx.setAlpha(CGFloat(opacity))
    ctx.setShadow(offset: NSSize(width: 0, height: -26), blur: 60, color: NSColor.black.withAlphaComponent(0.55).cgColor)
    rounded(ctx, r, 18, fill: rgb(0.14, 0.14, 0.17))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let tb = NSRect(x: r.minX, y: r.maxY - 44, width: r.width, height: 44)
    rounded(ctx, tb, 18, fill: rgb(0.19, 0.19, 0.23))
    for (i, c) in [rgb(0.95,0.29,0.26), rgb(0.98,0.74,0.18), rgb(0.21,0.81,0.34)].enumerated() {
        ctx.setFillColor(c.cgColor)
        ctx.fillEllipse(in: NSRect(x: r.minX + 18 + CGFloat(i)*24, y: tb.minY + 16, width: 12, height: 12))
    }
    drawText(ctx, "notes.md", font: NSFont.monospacedSystemFont(ofSize: 16, weight: .regular), color: rgb(0.60, 0.60, 0.66), at: NSPoint(x: r.midX - 42, y: tb.minY + 13))
    let mono = NSFont.monospacedSystemFont(ofSize: 22, weight: .regular)
    let code: [(String, NSColor)] = [
        ("# 会议纪要", rgb(0.55, 0.85, 0.55)),
        ("", rgb(0.8, 0.8, 0.8)),
        ("- 周四发版 0.8.1", rgb(0.86, 0.86, 0.90)),
        ("- 更新官网截图", rgb(0.86, 0.86, 0.90)),
        ("- 色值 #D4AF37 → 主视觉", rgb(0.86, 0.86, 0.90)),
        ("- 剪贴板里那段话贴过来", rgb(0.86, 0.86, 0.90)),
    ]
    for (i, (l, c)) in code.enumerated() {
        drawText(ctx, l, font: mono, color: c, at: NSPoint(x: r.minX + 40, y: r.maxY - 108 - CGFloat(i) * 44))
    }
    ctx.restoreGState()
}

// p04 英文段落卡（翻译用）
func drawPropEnglish(_ ctx: CGContext, _ r: NSRect, opacity: Double = 1) {
    ctx.saveGState(); ctx.setAlpha(CGFloat(opacity))
    ctx.setShadow(offset: NSSize(width: 0, height: -20), blur: 44, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    rounded(ctx, r, 16, fill: rgb(0.99, 0.99, 1.0))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    let bodyF = NSFont(name: "Georgia", size: 24) ?? NSFont.systemFont(ofSize: 24)
    let titleF = NSFont(name: "Georgia-Bold", size: 30) ?? NSFont.boldSystemFont(ofSize: 30)
    drawText(ctx, "Release Notes v0.8.0", font: titleF, color: rgb(0.10, 0.10, 0.12), at: NSPoint(x: r.minX + 36, y: r.maxY - 76))
    let lines = ["This release introduces nine handy tools",
                 "living quietly in your menu bar: capture",
                 "and annotate, offline speech-to-text,",
                 "screen translation, window tucking,",
                 "clipboard history and more. Everything",
                 "stays on your Mac. Free and open source."]
    for (i, l) in lines.enumerated() {
        drawText(ctx, l, font: bodyF, color: rgb(0.25, 0.25, 0.30), at: NSPoint(x: r.minX + 36, y: r.maxY - 128 - CGFloat(i) * 42))
    }
    ctx.restoreGState()
}

// p05 图片道具（风景示意卡）
func drawPropPhoto(_ ctx: CGContext, _ r: NSRect, opacity: Double = 1) {
    ctx.saveGState(); ctx.setAlpha(CGFloat(opacity))
    ctx.setShadow(offset: NSSize(width: 0, height: -20), blur: 44, color: NSColor.black.withAlphaComponent(0.45).cgColor)
    rounded(ctx, r, 14, fill: rgb(0.9, 0.9, 0.9))
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.saveGState()
    let clip = CGPath(roundedRect: r.insetBy(dx: 6, dy: 6), cornerWidth: 10, cornerHeight: 10, transform: nil)
    ctx.addPath(clip); ctx.clip()
    let sky = NSGradient(colors: [rgb(0.98, 0.75, 0.45), rgb(0.92, 0.45, 0.35), rgb(0.35, 0.20, 0.38)])!
    sky.draw(in: r.insetBy(dx: 6, dy: 6), angle: 90)
    // 山
    ctx.setFillColor(rgb(0.30, 0.22, 0.36).cgColor)
    ctx.move(to: NSPoint(x: r.minX + 6, y: r.minY + 6)); ctx.addLine(to: NSPoint(x: r.width*0.42, y: r.height*0.55))
    ctx.addLine(to: NSPoint(x: r.width*0.72, y: r.minY + 6)); ctx.closePath(); ctx.fillPath()
    ctx.setFillColor(rgb(0.22, 0.16, 0.30).cgColor)
    ctx.move(to: NSPoint(x: r.width*0.45, y: r.minY + 6)); ctx.addLine(to: NSPoint(x: r.width*0.78, y: r.height*0.62))
    ctx.addLine(to: NSPoint(x: r.maxX - 6, y: r.minY + 6)); ctx.closePath(); ctx.fillPath()
    // 太阳
    ctx.setFillColor(rgb(1.0, 0.88, 0.60).cgColor)
    ctx.fillEllipse(in: NSRect(x: r.width*0.68, y: r.height*0.66, width: 46, height: 46))
    ctx.restoreGState()
    ctx.restoreGState()
}

// 顺手图标（logo.png 素材，兜底画黄手）
func drawAppIcon(_ ctx: CGContext, _ r: NSRect, opacity: Double = 1) {
    guard opacity > 0.001 else { return }
    ctx.saveGState(); ctx.setAlpha(CGFloat(opacity))
    if let logo = loadAsset("assets/logo.png") {
        logo.draw(in: r)
    } else {
        rounded(ctx, r, r.width * 0.24, fill: rgb(0.16, 0.14, 0.24))
        drawText(ctx, "🖐", font: NSFont.systemFont(ofSize: r.width * 0.55), color: .white,
                 at: NSPoint(x: r.midX - r.width*0.28, y: r.midY - r.width*0.30))
    }
    ctx.restoreGState()
}

// ---------- 场景渲染入口 ----------
let bgCache = loadBackground()

@MainActor
func renderFrame(seg: String, frame: Int, out: String?) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W), pixelsHigh: Int(H),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let t = Double(frame) / Double(FPS)
    bgCache.draw(in: NSRect(x: 0, y: 0, width: W, height: H))

    switch seg {
    case "s0": sceneS0(ctx, t)
    case "s1": sceneS1(ctx, t)
    case "s2": sceneS2(ctx, t)
    case "s3": sceneS3(ctx, t)
    case "s4": sceneS4(ctx, t)
    case "s5": sceneS5(ctx, t)
    case "s6": sceneS6(ctx, t)
    case "s7": sceneS7(ctx, t)
    default: fatalError("未知段: \(seg)")
    }

    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    if let out = out {
        try png.write(to: URL(fileURLWithPath: out))
    }
}

// ---------- S0 开场钩子 0-4.0s ----------
@MainActor
func sceneS0(_ ctx: CGContext, _ t: Double) {
    // 三个道具窗口：从散乱位置吸入中心 pill
    let pillTarget = NSRect(x: W/2 - 180, y: H*0.52, width: 360, height: 92) // 菜单栏 pill 落点
    // 道具初始位
    let props: [(NSRect, NSPoint, Double, Double)] = [
        (NSRect(x: 120, y: 620, width: 560, height: 380), NSPoint(x: 240, y: 700), 0.0, 0.7),
        (NSRect(x: 1180, y: 300, width: 620, height: 400), NSPoint(x: 1400, y: 380), 0.25, 0.75),
        (NSRect(x: 560, y: 160, width: 420, height: 300), NSPoint(x: 700, y: 240), 0.5, 0.8),
    ]
    for (i, (r, jitter, delay, dur)) in props.enumerated() {
        let k = easeInOutCubic(seg(t, 0.9 + delay, 0.9 + delay + dur))
        if k >= 1 { continue }
        // 出现
        let appear = seg(t, 0.05 + delay*0.3, 0.3 + delay*0.3)
        let kr = r
        let tx = lerp(0, pillTarget.midX - r.midX, k) + CGFloat(jitter.x * 0.1)
        let ty = lerp(0, pillTarget.midY - r.midY, k) + CGFloat(jitter.y * 0.1)
        let sc = lerp(1.0, 0.12, k)
        let nr = NSRect(x: r.midX + tx - r.width*sc/2, y: r.midY + ty - r.height*sc/2, width: r.width*sc, height: r.height*sc)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(appear * (1 - k*k)))
        if i == 0 { drawPropReport(ctx, kr.insetBy(dx: -20, dy: -20), opacity: 1) }
        else if i == 1 { drawPropEnglish(ctx, kr, opacity: 1) }
        else { drawPropPhoto(ctx, kr, opacity: 1) }
        ctx.restoreGState()
        _ = nr
    }
    // 中心 pill（吸入完成后出现）
    let pillK = easeOutBack(seg(t, 2.6, 3.2))
    if pillK > 0.01 {
        let pr = NSRect(x: W/2 - 150, y: H*0.50, width: 300, height: 84)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(pillK))
        ctx.setShadow(offset: NSSize(width: 0, height: -18), blur: 44, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        rounded(ctx, pr, 42, fill: rgb(0.13, 0.13, 0.17, 0.95))
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        rounded(ctx, pr.insetBy(dx: 3, dy: 3), 39, stroke: rgb(1, 1, 1, 0.10), lineWidth: 1.5)
        drawAppIcon(ctx, NSRect(x: pr.minX + 14, y: pr.minY + 12, width: 60, height: 60))
        drawText(ctx, "顺手", font: NSFont.systemFont(ofSize: 34, weight: .semibold), color: rgb(0.95, 0.95, 0.97),
                 at: NSPoint(x: pr.minX + 92, y: pr.minY + 24))
        drawText(ctx, "9", font: NSFont.systemFont(ofSize: 20, weight: .regular), color: rgb(0.65, 0.65, 0.70),
                 at: NSPoint(x: pr.maxX - 46, y: pr.minY + 30))
        ctx.restoreGState()
    }
    // 字幕
    if t < 2.2 {
        drawCaption(ctx, "桌面乱、工具散？", opacity: easeOutCubic(seg(t, 0.3, 0.8)) * (1 - easeOutCubic(seg(t, 1.9, 2.2))))
    } else {
        drawCaption(ctx, "九件小工具，一个入口", opacity: easeOutCubic(seg(t, 2.5, 3.0)) * (1 - easeOutCubic(seg(t, 3.7, 4.0))))
    }
}

// ---------- S1 王牌①截图标注 ⌥A 0-8.0s（200 帧） ----------
@MainActor
func sceneS1(_ ctx: CGContext, _ t: Double) {
    let stage = NSRect(x: 700, y: 150, width: 1270, height: 830)
    // overlay 裁掉顶部菜单栏 30px 与左缘 Dock 80px → 子区 (80,30,1840,1050)
    let crop = NSRect(x: 80, y: 30, width: 1840, height: 1050)
    // 素材内选区 (200,220)-(1620,800)（y 从顶部）→ 舞台映射
    func mapPt(_ ix: Double, _ iy: Double) -> NSPoint {
        let sx = stage.width / crop.width, sy = stage.height / crop.height
        return NSPoint(x: stage.minX + CGFloat(ix - crop.minX) * sx, y: stage.maxY - CGFloat(iy - crop.minY) * sy)
    }
    let selTL = mapPt(200, 220), selBR = mapPt(1620, 800)
    let selRect = NSRect(x: selTL.x, y: selBR.y, width: selBR.x - selTL.x, height: selTL.y - selBR.y)

    camera(ctx, zoom: CGFloat(1 + 0.16 * easeInOutCubic(seg(t, 6.2, 8.0))), center: NSPoint(x: 1280, y: 560)) {
        // 0-0.8 报告道具滑入（背景层）
        let k0 = easeOutCubic(seg(t, 0.0, 0.8))
        let propR = stage.insetBy(dx: 24, dy: 24)
        drawPropReport(ctx, NSRect(x: propR.minX + CGFloat(1 - k0) * 160, y: propR.minY, width: propR.width, height: propR.height), opacity: k0)
        // 1.2-2.6 真实 overlay 淡入（报告+选框+工具条）
        let k1 = easeOutCubic(seg(t, 1.2, 2.6))
        drawScreenAsset(ctx, UI + "u01-overlay.png", at: stage, opacity: k1, radius: 18, crop: crop)
        // 2.6-4.6 红箭头笔迹（选区内）
        let arrowPts = [
            mapPt(420, 480), mapPt(760, 600), mapPt(980, 540), mapPt(1400, 660),
        ]
        let ka = seg(t, 2.6, 4.6)
        drawStroke(ctx, arrowPts, progress: easeInOutCubic(ka), color: rgb(0.90, 0.18, 0.16), width: 7, arrow: true)
        // 4.4-5.4 黄框逐边（框住营收高亮行）
        let kb = seg(t, 4.4, 5.4)
        let h1 = mapPt(300, 350), h2 = mapPt(950, 420)
        let hl = NSRect(x: h1.x, y: h2.y, width: h2.x - h1.x, height: h1.y - h2.y)
        drawBoxStroke(ctx, hl, progress: easeInOutCubic(kb), color: rgb(0.98, 0.80, 0.15), width: 6)
        // 光标跟随笔迹
        if t >= 2.55 {
            let idx = min(arrowPts.count - 1, max(1, Int(ka * Double(arrowPts.count - 1)) + 1))
            let cur = ka >= 1 ? arrowPts[arrowPts.count - 1] : arrowPts[idx]
            drawCursor(ctx, cur, ripple: ka > 0 && ka < 0.06 ? 0.5 : 0)
        }
        // 5.5-6.3 已复制 toast
        let kt = easeOutBack(seg(t, 5.5, 5.9))
        drawToast(ctx, "已复制 ✓", center: NSPoint(x: stage.midX, y: stage.maxY - 50), opacity: kt * (1 - easeOutCubic(seg(t, 7.4, 7.9))))
    }
    // 信息栏
    let ip = easeOutCubic(seg(t, 0.3, 1.1))
    drawInfoPanel(ctx, title: "截图标注", tagline: "框选即截，随手标注", key: "⌥A",
                  chips: ["矩形", "箭头", "马赛克"], opacity: ip, slide: 1 - ip)
    let badgeK = easeOutBack(seg(t, 1.0, 1.45))
    if badgeK > 0.01 {
        drawKeyBadge(ctx, "⌥A", center: NSPoint(x: 480, y: H * 0.36), opacity: badgeK * (1 - seg(t, 6.8, 7.4)), scale: 1.15)
    }
    if t < 3.9 {
        drawCaption(ctx, "想圈个重点，还要开编辑器？", opacity: easeOutCubic(seg(t, 0.6, 1.1)) * (1 - easeOutCubic(seg(t, 3.5, 3.9))))
    } else {
        drawCaption(ctx, "⌥A 一框，标完即走", opacity: easeOutCubic(seg(t, 4.1, 4.6)))
    }
}

// ---------- S2 王牌②语音输入 ⌥V 0-8.0s（200 帧） ----------
@MainActor
func sceneS2(_ ctx: CGContext, _ t: Double) {
    // 真实 TextEdit 窗口（含识别文字上屏）
    let winR = NSRect(x: 780, y: 230, width: 1060, height: 690)
    let hudR = NSRect(x: winR.midX - 230, y: 130, width: 460, height: 68)
    let textRowY: CGFloat = 560 // 舞台上文字行中心（推近用）

    camera(ctx, zoom: CGFloat(1 + 0.22 * easeInOutCubic(seg(t, 6.3, 8.0))), center: NSPoint(x: winR.midX, y: textRowY)) {
        // 0-0.8 窗口滑入
        let k0 = easeOutCubic(seg(t, 0.0, 0.8))
        let wr = NSRect(x: winR.minX + CGFloat(1 - k0) * 180, y: winR.minY, width: winR.width, height: winR.height)
        drawScreenAsset(ctx, UI + "u04-voice-textedit.png", at: wr, opacity: k0, radius: 16)
        // HUD 滑入（1.0-1.5）/滑出（3.8-4.3）
        let inK = easeOutCubic(seg(t, 1.0, 1.5))
        let outK = 1 - easeOutCubic(seg(t, 3.8, 4.3))
        let hudOp = inK * outK
        if hudOp > 0.001 {
            let hr = NSRect(x: hudR.minX, y: hudR.minY - CGFloat(1 - inK) * 60, width: hudR.width, height: hudR.height)
            let pulse = 0.82 + 0.18 * abs(sin(t * 6.0))   // 录音呼吸
            drawScreenAsset(ctx, UI + "u04-voice-hud.png", at: hr, opacity: hudOp * pulse, radius: 12)
            // 波形（HUD 上方）
            drawWave(ctx, NSRect(x: hr.minX + 30, y: hr.maxY + 22, width: hr.width - 60, height: 64), frame: Int(t * 25), opacity: hudOp)
        }
        // 4.3-6.3 打字机：文字逐字上屏（图内实测 textX=30 textY=88 charW=9.8 chars=15）
        let kt = seg(t, 4.3, 6.3)
        if kt > 0 {
            drawTypewriter(ctx, UI + "u04-voice-textedit.png", at: wr,
                           charW: 9.8, chars: 15, textX: 30, textY: 88, textH: 26,
                           progress: kt, cursor: t < 7.2)
        }
    }
    // 信息栏
    let ip = easeOutCubic(seg(t, 0.3, 1.1))
    drawInfoPanel(ctx, title: "语音输入", tagline: "说完，字已经上屏了", key: "⌥V",
                  chips: ["全程离线", "双模型"], opacity: ip, slide: 1 - ip)
    let badgeK = easeOutBack(seg(t, 1.0, 1.45))
    if badgeK > 0.01 {
        drawKeyBadge(ctx, "⌥V", center: NSPoint(x: 480, y: H * 0.36), opacity: badgeK * (1 - seg(t, 6.8, 7.4)), scale: 1.15)
    }
    // 字幕
    if t < 3.7 {
        drawCaption(ctx, "打字太慢？", opacity: easeOutCubic(seg(t, 0.6, 1.1)) * (1 - easeOutCubic(seg(t, 3.3, 3.7))))
    } else {
        drawCaption(ctx, "说完，字已经上屏了", opacity: easeOutCubic(seg(t, 4.2, 4.7)))
    }
}
// ---------- S3 王牌③贴边收纳 0-7.0s（175 帧） ----------
@MainActor
func sceneS3(_ ctx: CGContext, _ t: Double) {
    // 窗A = 真实弹出态窗口（u06-dock-popped 900x520）
    let homeA = NSRect(x: 1080, y: 420, width: 990, height: 572)
    // 窗B = 编辑器道具
    let homeB = NSRect(x: 720, y: 170, width: 560, height: 420)
    let edgeX: CGFloat = 2048 - 26   // 贴边位
    let handleW: CGFloat = 30

    func dockAnim(_ t: Double, home: NSRect, drag: (Double, Double), out: (Double, Double),
                  back: (Double, Double)) -> (rect: NSRect, visible: Double, handle: Double, handleY: CGFloat) {
        let kd = easeInOutCubic(seg(t, drag.0, drag.1))
        let dx = (edgeX - 20 - home.maxX) * CGFloat(kd)
        let ko = easeOutCubic(seg(t, out.0, out.1))
        let kb = easeOutCubic(seg(t, back.0, back.1))
        let xoff = dx + CGFloat(ko - kb) * 240
        let op = 1 - ko * (1 - kb)
        let r = NSRect(x: home.minX + xoff, y: home.minY, width: home.width, height: home.height)
        let hOp = ko * (1 - kb)
        let hy = home.minY + home.height * 0.18
        return (r, Double(op), Double(hOp), hy)
    }

    let a = dockAnim(t, home: homeA, drag: (1.0, 2.4), out: (2.4, 2.9), back: (3.5, 4.5))
    let b = dockAnim(t, home: homeB, drag: (4.7, 5.7), out: (5.7, 6.0), back: (99, 100))

    let kb0 = easeOutCubic(seg(t, 0.1, 0.8))
    if b.1 > 0.001 {
        drawPropEditor(ctx, b.0, opacity: Double(b.1) * kb0)
    }
    if a.1 > 0.001 {
        drawScreenAsset(ctx, UI + "u06-dock-popped.png", at: a.0, opacity: a.1 * kb0, radius: 14)
    }
    // 把手（真实素材 24x420）
    if a.2 > 0.001 {
        let hr = NSRect(x: edgeX - handleW, y: a.handleY, width: handleW, height: 320)
        drawScreenAsset(ctx, UI + "u06-dock-handle.png", at: hr, opacity: a.2, radius: 6, shadow: false)
    }
    if b.2 > 0.001 {
        let hr = NSRect(x: edgeX - handleW, y: b.handleY, width: handleW, height: 220)
        drawScreenAsset(ctx, UI + "u06-dock-handle.png", at: hr, opacity: b.2, radius: 6, shadow: false)
    }
    // 光标拖拽轨迹
    if t > 0.9 {
        var cur: NSPoint
        var rip: Double = 0
        if t < 2.4 {
            let k = easeInOutCubic(seg(t, 1.0, 2.4))
            cur = NSPoint(x: homeA.midX + (edgeX - 20 - homeA.midX) * CGFloat(k), y: homeA.maxY - 20)
            rip = k > 0 && k < 0.08 ? 0.4 : 0
        } else if t < 3.5 {
            cur = NSPoint(x: edgeX - 12, y: a.handleY + 160)
        } else if t < 4.5 {
            cur = NSPoint(x: edgeX - 12, y: a.handleY + 160)
            rip = t < 3.7 ? 0.5 : 0
        } else if t < 5.7 {
            let k = easeInOutCubic(seg(t, 4.7, 5.7))
            cur = NSPoint(x: homeB.midX + (edgeX - 20 - homeB.midX) * CGFloat(k), y: homeB.maxY - 20)
            rip = k > 0 && k < 0.08 ? 0.4 : 0
        } else {
            cur = NSPoint(x: edgeX - 12, y: b.handleY + 110)
        }
        drawCursor(ctx, cur, ripple: rip)
    }
    let ip = easeOutCubic(seg(t, 0.3, 1.1))
    drawInfoPanel(ctx, title: "贴边收纳", tagline: "窗口一拖，桌面清净", key: "🖱 拖到屏缘",
                  chips: ["悬停弹出", "拖出还原"], opacity: ip, slide: 1 - ip)
    if t < 3.3 {
        drawCaption(ctx, "窗口太多？", opacity: easeOutCubic(seg(t, 0.6, 1.1)) * (1 - easeOutCubic(seg(t, 2.9, 3.3))))
    } else {
        drawCaption(ctx, "拖到边上，收起就走", opacity: easeOutCubic(seg(t, 3.6, 4.1)))
    }
}

// ---------- S4 王牌④剪贴板历史 ⇧⌘V 0-7.0s（175 帧） ----------
@MainActor
func sceneS4(_ ctx: CGContext, _ t: Double) {
    let edR = NSRect(x: 700, y: 400, width: 700, height: 500)
    let panR = NSRect(x: 1480, y: 300, width: 500, height: 578)
    let panRin = panR.offsetBy(dx: 320, dy: 0)

    let k0 = easeOutCubic(seg(t, 0.0, 0.7))
    drawPropEditor(ctx, edR, opacity: k0)
    // 粘贴结果行（4.6 后金色浮现）
    let kp = easeOutCubic(seg(t, 4.6, 5.2))
    if kp > 0.001 {
        ctx.saveGState()
        ctx.setAlpha(CGFloat(kp))
        let lineR = NSRect(x: edR.minX + 34, y: edR.maxY - 108 - 7 * 44 - 14, width: 440, height: 40)
        rounded(ctx, lineR, 8, fill: rgb(0.83, 0.69, 0.28, 0.14))
        drawText(ctx, "→ 黑金渐变主视觉已粘贴", font: NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold),
                 color: rgb(0.92, 0.80, 0.45), at: NSPoint(x: edR.minX + 44, y: lineR.minY + 8))
        ctx.restoreGState()
    }
    // 面板滑入 + 双态
    let kin = easeOutCubic(seg(t, 0.7, 1.5))
    let px = lerp(panRin.minX, panR.minX, kin)
    let curPan = NSRect(x: px, y: panR.minY, width: panR.width, height: panR.height)
    let kA = 1 - easeInOutCubic(seg(t, 3.4, 3.8))
    if kA > 0.001 {
        drawScreenAsset(ctx, UI + "u05-panel-A.png", at: curPan, opacity: Double(kA), radius: 14)
    }
    let kB = easeInOutCubic(seg(t, 3.4, 3.8))
    if kB > 0.001 {
        drawScreenAsset(ctx, UI + "u05-panel-B-filter.png", at: curPan, opacity: Double(kB), radius: 14)
    }
    // 搜索框输入（2.3-3.0）：与 B 态截图过滤词一致
    let kq = seg(t, 2.3, 2.9)
    if kq > 0, kA > 0.5 {
        let sx = curPan.width / 440, sy = curPan.height / 508
        let box = NSRect(x: curPan.minX + 28 * sx, y: curPan.maxY - (22 + 46) * sy, width: 384 * sx, height: 46 * sy)
        let show = easeOutCubic(kq)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(show))
        let qf = NSFont.systemFont(ofSize: 20 * sx, weight: .regular)
        let qs = "季度数据报告.md"
        drawText(ctx, qs, font: qf, color: rgb(0.92, 0.92, 0.95),
                 at: NSPoint(x: box.minX + 30 * sx, y: box.minY + 12 * sy))
        if Int(t * 25) % 10 < 6 {
            ctx.setFillColor(rgb(0.10, 0.45, 0.95).cgColor)
            ctx.fill(NSRect(x: box.minX + 30 * sx + textWidth(qs, qf) + 4, y: box.minY + 10 * sy, width: 2.4, height: 28 * sy))
        }
        ctx.restoreGState()
    }
    // 光标
    if t > 0.9 {
        var cur: NSPoint
        var rip: Double = 0
        if t < 2.2 {
            let k = easeInOutCubic(seg(t, 0.9, 2.0))
            cur = NSPoint(x: lerp(edR.maxX - 80, curPan.minX + curPan.width * 0.3, k),
                          y: lerp(edR.midY, curPan.maxY - 45 * curPan.height / 508, k))
        } else if t < 3.4 {
            cur = NSPoint(x: curPan.minX + curPan.width * 0.3, y: curPan.maxY - 45 * curPan.height / 508)
            rip = t < 2.5 ? 0.4 : 0
        } else if t < 4.6 {
            let k = easeInOutCubic(seg(t, 4.1, 4.5))
            cur = NSPoint(x: curPan.minX + curPan.width * 0.35, y: curPan.maxY - CGFloat(k) * (140 * curPan.height / 508 - 45))
            rip = k > 0.9 ? 0.5 : 0
        } else {
            cur = NSPoint(x: curPan.minX + curPan.width * 0.35, y: curPan.maxY - 140 * curPan.height / 508)
        }
        drawCursor(ctx, cur, ripple: rip)
    }
    // 信息栏
    let ip = easeOutCubic(seg(t, 0.3, 1.1))
    drawInfoPanel(ctx, title: "剪贴板历史", tagline: "复制过的，都在这", key: "⇧⌘V",
                  chips: ["搜索", "置顶"], opacity: ip, slide: 1 - ip)
    let badgeK = easeOutBack(seg(t, 0.9, 1.35))
    if badgeK > 0.01 {
        drawKeyBadge(ctx, "⇧⌘V", center: NSPoint(x: 480, y: H * 0.36), opacity: badgeK * (1 - seg(t, 6.6, 7.0)), scale: 1.1)
    }
    if t < 3.3 {
        drawCaption(ctx, "刚复制的东西，找不到了？", opacity: easeOutCubic(seg(t, 0.6, 1.1)) * (1 - easeOutCubic(seg(t, 2.9, 3.3))))
    } else {
        drawCaption(ctx, "⇧⌘V 一键全见过往", opacity: easeOutCubic(seg(t, 3.6, 4.1)))
    }
}

// ---------- S5 快闪连击 0-8.0s（200 帧 = 5×40） ----------
@MainActor
func flashCard(_ ctx: CGContext, _ lt: Double, _ body: (Double) -> Void) {
    // snap 弹入 + 段尾轻缩
    let k = easeOutCubic(seg(lt, 0.0, 0.22))
    let sc = lerp(1.06, 1.0, k)
    ctx.saveGState()
    ctx.translateBy(x: W / 2, y: H / 2)
    ctx.scaleBy(x: sc, y: sc)
    ctx.translateBy(x: -W / 2, y: -H / 2)
    body(k)
    ctx.restoreGState()
}

@MainActor
func sceneS5(_ ctx: CGContext, _ t: Double) {
    let idx = min(4, Int(t / 1.6))
    let lt = t - Double(idx) * 1.6
    // 顶部信息条（随段切换）
    let info: [(String, String, String)] = [
        ("OCR 提字", "一选即得", "⌥S"),
        ("截屏翻译", "双语对照", "⌥T"),
        ("查找大文件", "空间一目了然", "点一下"),
        ("图片工具", "拖进来就小", "拖放"),
        ("快捷启动", "一键直达应用", "⌥G"),
    ]
    let segK = easeOutCubic(seg(lt, 0.0, 0.25))
    let (nm, tl, ky) = info[idx]
    ctx.saveGState()
    ctx.setAlpha(CGFloat(segK))
    let f = NSFont.systemFont(ofSize: 56, weight: .semibold)
    drawText(ctx, nm, font: f, color: rgb(0.96, 0.96, 0.98), at: NSPoint(x: 96, y: H - 150), shadow: true)
    drawText(ctx, tl, font: NSFont.systemFont(ofSize: 30, weight: .medium), color: rgb(0.78, 0.78, 0.82),
             at: NSPoint(x: 96 + textWidth(nm, f) + 28, y: H - 138))
    ctx.restoreGState()
    drawKeyBadge(ctx, ky, center: NSPoint(x: 96 + 60, y: H - 230), opacity: segK, scale: 0.9)

    switch idx {
    case 0:
        flashCard(ctx, lt) { k in
            drawPropPhoto(ctx, NSRect(x: 760, y: 330, width: 700, height: 470), opacity: Double(k))
            let k2 = easeOutBack(seg(lt, 0.18, 0.55))
            if k2 > 0.01 {
                let r = NSRect(x: 980 - 320 * CGFloat(k2), y: 520 - 330 * CGFloat(k2), width: 640 * CGFloat(k2), height: 674 * CGFloat(k2))
                drawScreenAsset(ctx, UI + "u02-ocr-card.png", at: r, opacity: Double(k2), radius: 16)
                // 金框脉冲
                let pulse = 0.5 + 0.5 * abs(sin(lt * 5))
                rounded(ctx, r.insetBy(dx: -4, dy: -4), 20, stroke: rgb(0.95, 0.82, 0.42, 0.5 * pulse), lineWidth: 3)
            }
        }
    case 1:
        flashCard(ctx, lt) { k in
            drawPropEnglish(ctx, NSRect(x: 880, y: 420, width: 620, height: 420), opacity: Double(k))
            let k2 = easeOutCubic(seg(lt, 0.25, 0.7))
            if k2 > 0.01 {
                let r = NSRect(x: 1180 - 260, y: 470 - 200 * CGFloat(1 - k2) - 170, width: 520 * 1.0, height: 408)
                drawScreenAsset(ctx, UI + "u03-translate-card.png", at: NSRect(x: r.minX + (1 - CGFloat(k2)) * 120, y: r.minY + (1 - CGFloat(k2)) * 90, width: r.width, height: r.height), opacity: Double(k2), radius: 14)
            }
        }
    case 2:
        flashCard(ctx, lt) { k in
            let r = NSRect(x: 1024 - 510, y: 576 - 365, width: 1020, height: 730)
            // 真实窗口壳（idle 态：工具栏+banner），中央区域换成合成 treemap
            drawScreenAsset(ctx, UI + "u07-bigfiles-idle.png", at: r, opacity: Double(k), radius: 14)
            // 盖住中央引导文案区（图内 y≈95 以下，x 12..928）
            let iw: CGFloat = 940, ih: CGFloat = 672
            let sx = r.width / iw, sy = r.height / ih
            let contentR = NSRect(x: r.minX + 12 * sx, y: r.minY + 8, width: (iw - 24) * sx, height: (ih - 98) * sy)
            ctx.saveGState()
            let cr = CGPath(roundedRect: contentR, cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.addPath(cr); ctx.clip()
            ctx.setFillColor(rgb(0.145, 0.145, 0.168).cgColor)
            ctx.fill(contentR)
            // 合成 treemap：逐块生长
            let blocks: [(Double, Double, Double, Double, NSColor, String, String)] = [
                (0.00, 0.00, 0.46, 0.58, rgb(0.28, 0.34, 0.52), "视频", "16.8 GB"),
                (0.48, 0.00, 0.52, 0.34, rgb(0.24, 0.30, 0.46), "图片", "11.2 GB"),
                (0.48, 0.36, 0.52, 0.26, rgb(0.42, 0.36, 0.24), "文档", "7.4 GB"),
                (0.00, 0.60, 0.30, 0.40, rgb(0.22, 0.28, 0.42), "缓存", "4.9 GB"),
                (0.32, 0.60, 0.28, 0.40, rgb(0.30, 0.26, 0.40), "音乐", "3.2 GB"),
                (0.62, 0.64, 0.38, 0.36, rgb(0.20, 0.24, 0.34), "其他", "2.7 GB"),
            ]
            for (i, b) in blocks.enumerated() {
                let kb = easeOutBack(seg(lt, 0.2 + Double(i) * 0.12, 0.55 + Double(i) * 0.12))
                if kb <= 0.01 { continue }
                let ty = 1 - b.1 - b.3   // y 翻转：AppKit 原点在左下，块坐标按顶部起设计
                let br = NSRect(x: contentR.minX + CGFloat(b.0) * contentR.width + 3,
                                y: contentR.minY + CGFloat(ty) * contentR.height + 3,
                                width: (CGFloat(b.2) * contentR.width - 6) * CGFloat(kb),
                                height: (CGFloat(b.3) * contentR.height - 6) * CGFloat(kb))
                ctx.setFillColor(b.4.withAlphaComponent(0.85).cgColor)
                let bp = CGPath(roundedRect: br, cornerWidth: 8, cornerHeight: 8, transform: nil)
                ctx.addPath(bp); ctx.fillPath()
                if kb > 0.75 {
                    let nf = NSFont.systemFont(ofSize: max(10, min(30, br.width * 0.14)), weight: .semibold)
                    drawText(ctx, b.5, font: nf, color: rgb(0.88, 0.90, 0.95),
                             at: NSPoint(x: br.minX + 10, y: br.maxY - nf.capHeight - 10))
                    drawText(ctx, b.6, font: NSFont.monospacedSystemFont(ofSize: max(9, min(20, br.width * 0.085)), weight: .regular),
                             color: rgb(0.60, 0.63, 0.72),
                             at: NSPoint(x: br.minX + 10, y: br.maxY - nf.capHeight - 10 - max(16, br.height * 0.16) - 20))
                }
            }
            ctx.restoreGState()
            // 总量角标
            let kf = easeOutCubic(seg(lt, 0.5, 0.9))
            if kf > 0.01 {
                let ff = NSFont.monospacedSystemFont(ofSize: 44, weight: .bold)
                let s = "46.2 GB"
                let bw = textWidth(s, ff) + 56
                let br = NSRect(x: 1024 - bw / 2, y: 210, width: bw, height: 74)
                ctx.saveGState()
                ctx.setAlpha(CGFloat(kf))
                rounded(ctx, br, 16, fill: rgb(0.10, 0.10, 0.13, 0.9))
                rounded(ctx, br, 16, stroke: GOLD, lineWidth: 2)
                drawText(ctx, s, font: ff, color: GOLD_BRIGHT, at: NSPoint(x: br.minX + 28, y: br.minY + 13))
                ctx.restoreGState()
            }
        }
    case 3:
        flashCard(ctx, lt) { k in
            drawScreenAsset(ctx, UI + "u08-compress-done.png", at: NSRect(x: 1024 - 310, y: 576 - 295, width: 620, height: 588), opacity: Double(k), radius: 14)
            // 数字滚动 5.7 → 1.1
            let kn = easeOutCubic(seg(lt, 0.3, 1.0))
            if kn > 0.01 {
                let v = 5.7 - 4.6 * kn
                let s = String(format: "%.1fMB", v) + "  →  1.1MB"
                let ff = NSFont.monospacedSystemFont(ofSize: 46, weight: .bold)
                let bw = textWidth(s, ff) + 56
                let br = NSRect(x: 1024 - bw / 2, y: 190, width: bw, height: 80)
                ctx.saveGState()
                ctx.setAlpha(CGFloat(kn))
                rounded(ctx, br, 16, fill: rgb(0.10, 0.10, 0.13, 0.9))
                rounded(ctx, br, 16, stroke: GOLD, lineWidth: 2)
                drawText(ctx, s, font: ff, color: GOLD_BRIGHT, at: NSPoint(x: br.minX + 28, y: br.minY + 15))
                if kn > 0.97 {
                    drawText(ctx, "省 80%", font: NSFont.systemFont(ofSize: 30, weight: .semibold),
                             color: rgb(0.35, 0.85, 0.5), at: NSPoint(x: br.maxX + 24, y: br.minY + 22))
                }
                ctx.restoreGState()
            }
        }
    default:
        flashCard(ctx, lt) { k in
            // 设置窗快捷启动区特写淡入
            let k2 = easeOutCubic(seg(lt, 0.1, 0.5))
            if k2 > 0.01 {
                // u10-settings 560x640，特写裁快捷启动区（约图内 y 300-560）
                drawScreenAsset(ctx, UI + "u10-settings.png", at: NSRect(x: 1024 - 420, y: 200, width: 840, height: 700), opacity: Double(k2) * 0.55, radius: 16)
            }
            // ⌥G 徽章在左上信息条已有；此处只做图标弹射
            let kl = easeOutBack(seg(lt, 0.4, 0.95))
            if kl > 0.01, let icon = loadAsset("/tmp/notes-icon.png") {
                let ir = NSRect(x: 1024 - 90 * CGFloat(kl), y: 420 - 90 * CGFloat(kl) + CGFloat(1 - kl) * 300, width: 180 * CGFloat(kl), height: 180 * CGFloat(kl))
                ctx.saveGState()
                ctx.setShadow(offset: NSSize(width: 0, height: -24), blur: 50, color: NSColor.black.withAlphaComponent(0.55).cgColor)
                icon.draw(in: ir)
                ctx.restoreGState()
            }
        }
    }
    // 底部字幕（每段一句）
    let caps = ["OCR 提字 · 一选即得", "截屏翻译 · 双语对照", "查找大文件 · 一眼看到谁占地", "图片压缩 · 5.7MB → 1.1MB", "快捷启动 · 热键直达应用"]
    drawCaption(ctx, caps[idx], opacity: segK)
}

// ---------- S6 价值宣言 0-5.0s（125 帧） ----------
@MainActor
func sceneS6(_ ctx: CGContext, _ t: Double) {
    // dolly
    ctx.saveGState()
    let z = 1 + 0.06 * easeInOutCubic(seg(t, 0, 5.0))
    ctx.translateBy(x: W / 2, y: H / 2); ctx.scaleBy(x: z, y: z); ctx.translateBy(x: -W / 2, y: -H / 2)
    let lines: [(String, Bool)] = [("全程离线", false), ("免费开源", true), ("本地优先", false)]
    let f = NSFont.systemFont(ofSize: 150, weight: .bold)
    for (i, (s, gold)) in lines.enumerated() {
        let k = easeOutBack(seg(t, 0.35 + Double(i) * 0.85, 0.85 + Double(i) * 0.85))
        if k <= 0.01 { continue }
        let tw = textWidth(s, f)
        let p = NSPoint(x: W / 2 - tw / 2, y: 700 - CGFloat(i) * 220 + CGFloat(1 - k) * 90)
        ctx.saveGState()
        ctx.setAlpha(CGFloat(k))
        drawText(ctx, s, font: f, color: gold ? GOLD_BRIGHT : rgb(0.95, 0.95, 0.97), at: p, shadow: true)
        ctx.restoreGState()
    }
    // 光斑随行
    let li = min(2, Int(max(0, t - 0.35) / 0.85))
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [
        rgb(0.83, 0.69, 0.28, 0.16).cgColor, rgb(0.83, 0.69, 0.28, 0).cgColor] as CFArray, locations: [0, 1])!
    ctx.drawRadialGradient(g, startCenter: NSPoint(x: W * (0.3 + 0.2 * Double(li)), y: 680 - CGFloat(li) * 220),
                           startRadius: 0, endCenter: NSPoint(x: W * (0.3 + 0.2 * Double(li)), y: 680 - CGFloat(li) * 220),
                           endRadius: 480, options: [])
    ctx.restoreGState()
    // 顶部小字
    let kt = easeOutCubic(seg(t, 1.2, 1.8))
    if kt > 0.01 {
        let sf = NSFont.systemFont(ofSize: 30, weight: .medium)
        let s = "数据不出本机 · 不弹广告"
        drawText(ctx, s, font: sf, color: rgb(0.72, 0.72, 0.78),
                 at: NSPoint(x: W / 2 - textWidth(s, sf) / 2, y: 950), opacity: Double(kt))
    }
}

// ---------- S7 收尾 CTA 0-5.0s（125 帧） ----------
@MainActor
func sceneS7(_ ctx: CGContext, _ t: Double) {
    let fadeOut = 1 - easeInOutCubic(seg(t, 4.3, 5.0))
    ctx.saveGState()
    ctx.setAlpha(CGFloat(fadeOut))
    // 图标
    let k0 = easeOutBack(seg(t, 0.1, 0.6))
    if k0 > 0.01 {
        let ir = NSRect(x: W / 2 - 90, y: 700 + CGFloat(1 - k0) * 60, width: 180, height: 180)
        drawAppIcon(ctx, ir, opacity: k0)
    }
    // 标题
    let k1 = easeOutCubic(seg(t, 0.4, 0.9))
    if k1 > 0.01 {
        let f = NSFont.systemFont(ofSize: 96, weight: .bold)
        let s = "顺手 Shunshou"
        drawText(ctx, s, font: f, color: rgb(0.96, 0.96, 0.98),
                 at: NSPoint(x: W / 2 - textWidth(s, f) / 2, y: 560), opacity: Double(k1), shadow: true)
        let f2 = NSFont.systemFont(ofSize: 38, weight: .medium)
        let s2 = "菜单栏小工具箱 · 九件顺手小工具"
        drawText(ctx, s2, font: f2, color: rgb(0.75, 0.75, 0.80),
                 at: NSPoint(x: W / 2 - textWidth(s2, f2) / 2, y: 470), opacity: Double(k1))
    }
    // 下载 chip + 网址
    let k2 = easeOutBack(seg(t, 0.9, 1.3))
    if k2 > 0.01 {
        let f = NSFont.systemFont(ofSize: 40, weight: .bold)
        let s = "免费下载"
        let bw = textWidth(s, f) + 96
        let br = NSRect(x: W / 2 - bw / 2, y: 300 + CGFloat(1 - k2) * 40, width: bw, height: 86)
        ctx.setAlpha(CGFloat(k2 * fadeOut))
        rounded(ctx, br, 43, fill: GOLD_BRIGHT)
        drawText(ctx, s, font: f, color: rgb(0.12, 0.09, 0.03),
                 at: NSPoint(x: br.minX + 48, y: br.minY + 20), opacity: Double(k2))
        let f2 = NSFont.monospacedSystemFont(ofSize: 26, weight: .regular)
        let s2 = "llit.cn/shunshou · github.com/llitgq/shunshou"
        drawText(ctx, s2, font: f2, color: rgb(0.62, 0.62, 0.70),
                 at: NSPoint(x: W / 2 - textWidth(s2, f2) / 2, y: 190), opacity: Double(k2))
    }
    ctx.restoreGState()
}

@MainActor
func main() throws {
    var seg = "", out: String? = nil, outDir: String? = nil, frame = -1
    let a = CommandLine.arguments
    var i = 1
    while i < a.count {
        switch a[i] {
        case "--seg": seg = a[i+1]; i += 2
        case "--frame": frame = Int(a[i+1])!; i += 2
        case "--out": out = a[i+1]; i += 2
        case "--out-dir": outDir = a[i+1]; i += 2
        default: i += 1
        }
    }
    if seg.isEmpty || (out == nil && outDir == nil) {
        print("用法: render-v2.swift --seg s0 [--frame N --out f.png | --out-dir dir]")
        exit(1)
    }
    if let f = out, frame >= 0 {
        try renderFrame(seg: seg, frame: frame, out: f)
        print("✅ 单帧 → \(f)")
    } else if let d = outDir {
        // 帧数由段定义决定
        let total: Int
        switch seg {
        case "s0": total = 100
        case "s1", "s2", "s5": total = 200
        case "s3", "s4": total = 175
        case "s6", "s7": total = 125
        default: fatalError("未知段: \(seg)")
        }
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        let t0 = Date()
        for f in 0..<total {
            try renderFrame(seg: seg, frame: f, out: "\(d)/f\(String(format: "%04d", f)).png")
            if f % 25 == 0 { print("  [\(seg)] \(f)/\(total) \(String(format: "%.1f", Date().timeIntervalSince(t0)))s", terminator: "\n") }
        }
        print("✅ \(seg) 完成 \(total) 帧，用时 \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
    }
}

Task { @MainActor in
    do { try main() } catch { print("渲染失败: \(error)"); exit(1) }
    exit(0)
}
RunLoop.main.run()
