// 渲染 WelcomeWindow 启动动画的 🖖 挥手 → 逐帧透明 PNG（对齐 Telegram 动图表情素质）
// 对齐参数（实测 001-红心❤️.gif）：512×512、50fps、每帧局部调色板、真透明、无限循环
// 动画节奏对齐源码：半摆 0.42s、两轮来回=4 半摆、总 1.68s → 50fps × 1.68s = 84 帧
// 角度公式 angle_k = -14°·sin²(2πk/84)：首尾 0° 无缝循环，半摆内 sin²≈easeInOut
// 修正：旧版 sin²(πk/N) 跨全循环只做一轮来回（半摆 0.83s，比源码慢一倍），此版已修正
// 渲染路径：CoreText/NSFont AppleColorEmoji，512pt 放大自 160px 原生 strike（实测边缘过渡带 8px/512，
// 与 AppKit 高层绘制逐像素零差异，指缝橙红阴影为 emoji 位图本有内容）
// 用法：swift render-wave-gif.swift <输出目录>
import AppKit
import CoreText

let args = CommandLine.arguments
let outDir = args.count > 1 ? args[1] : "/tmp/wave-gif"

let emoji = "🖖"
let canvas = 512          // 对齐 Telegram 512×512
let fps = 50              // 对齐 Telegram 50fps（delay 20ms）
let maxDeg: Double = 14   // 源码 waveAngle = -14
let anchorFrac: CGFloat = 0.82  // 源码 UnitPoint(x:0.5, y:0.82)
let nFrames = 84          // 50fps × 1.68s（源码 easeInOut 0.42s ×4）

let font = NSFont(name: "AppleColorEmoji", size: 100)!  // 先量字形比例
let probe = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: [.font: font]))
let pb = CTLineGetBoundsWithOptions(probe, [.useOpticalBounds])
let aspect = pb.height / pb.width  // 字形高宽比

// auto-fit：emoji 绕 pivot(0.5,0.82) 旋转 ±14° 后的内容整体占满画布，留 12px 边
// 内容 bbox 与 fontPt 线性，用 400pt 量一次再等比缩放
func unionAt(_ pt: CGFloat) -> (minX: Double, maxX: Double, minY: Double, maxY: Double, gw: Double, gh: Double) {
    let f = NSFont(name: "AppleColorEmoji", size: pt)!
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: [.font: f]))
    let b = CTLineGetBoundsWithOptions(line, [.useOpticalBounds])
    let gw = b.width, gh = ceil(b.height)
    let corners = [(-gw/2, gh*Double(anchorFrac)), (gw/2, gh*Double(anchorFrac)),
                   (-gw/2, -gh*Double(1-anchorFrac)), (gw/2, -gh*Double(1-anchorFrac))]
    var mnx = 0.0, mxx = 0.0, mny = 0.0, mxy = 0.0
    for k in 0...nFrames {
        let a = maxDeg * pow(sin(2 * .pi * Double(k) / Double(nFrames)), 2) * .pi / 180
        let cs = cos(a), sn = sin(a)
        for c in corners {
            let x = c.0*cs - c.1*sn, y = c.0*sn + c.1*cs
            mnx = min(mnx, x); mxx = max(mxx, x); mny = min(mny, y); mxy = max(mxy, y)
        }
    }
    return (mnx, mxx, mny, mxy, gw, gh)
}
let probePt: CGFloat = 400
let u = unionAt(probePt)
let fit = Double(canvas - 24) / max(u.maxX - u.minX, u.maxY - u.minY)
let fontPt = CGFloat(Double(probePt) * fit)
let box = unionAt(fontPt)

// pivot 定位：内容 bbox 中心对准画布中心
let pivotX = CGFloat(Double(canvas)/2 - (box.minX + box.maxX)/2)
let pivotY = CGFloat(Double(canvas)/2 - (box.minY + box.maxY)/2)

// 正式渲染：glyph 盒左下角相对 pivot = (-gw/2, -0.18gh)，基线 = 盒底 - b.minY
let f = NSFont(name: "AppleColorEmoji", size: fontPt)!
let line = CTLineCreateWithAttributedString(NSAttributedString(string: emoji, attributes: [.font: f]))
let b = CTLineGetBoundsWithOptions(line, [.useOpticalBounds])
let baseX = pivotX - CGFloat(box.gw)/2 - b.minX
let baseY = pivotY - CGFloat(box.gh*(1-anchorFrac)) - b.minY

for k in 0..<nFrames {
    let degCG = maxDeg * pow(sin(2 * .pi * Double(k) / Double(nFrames)), 2)  // SwiftUI 负角(逆时针)=CG 正角
    let a = degCG * .pi / 180
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: canvas, height: canvas)
    NSGraphicsContext.saveGraphicsState()
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.saveGState()
    cg.translateBy(x: pivotX, y: pivotY)
    cg.rotate(by: CGFloat(a))
    cg.translateBy(x: -pivotX, y: -pivotY)
    cg.textPosition = CGPoint(x: baseX, y: baseY)
    CTLineDraw(line, cg)
    cg.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    try! png.write(to: URL(fileURLWithPath: "\(outDir)/frame_\(String(format: "%03d", k)).png"))
}
print("canvas \(canvas)x\(canvas), \(nFrames) frames @\(fps)fps, emoji fontPt=\(Int(fontPt)) -> \(outDir)")
