import AppKit
import SwiftUI

// 标注数据模型 + 双端绘制：
//   预览端 = SwiftUI Canvas（GraphicsContext）
//   导出端 = NSGraphicsContext（合成到底图导 PNG/剪贴板）
// 两端逻辑同构，坐标统一用图像点数空间（标注存这个空间的坐标）

enum AnnoTool: String, CaseIterable {
    case rect = "矩形", ellipse = "椭圆", arrow = "箭头", pen = "画笔", text = "文字", mosaic = "马赛克"

    var icon: String {
        switch self {
        case .rect: return "rectangle"
        case .ellipse: return "circle"
        case .arrow: return "arrow.up.right"
        case .pen: return "pencil.tip"
        case .text: return "textformat"
        case .mosaic: return "square.grid.3x3"
        }
    }

    /// 工具图标视图：文字工具不用 textformat 字样，直接一个大写 A（用户拍板）
    @ViewBuilder
    static func iconView(_ t: AnnoTool) -> some View {
        if t == .text {
            Text("A").font(.system(size: 15, weight: .bold))
        } else {
            Image(systemName: t.icon).font(.system(size: 15))
        }
    }
}

struct AnnoColor: Identifiable, Equatable {
    let id = UUID()
    let name: String
    let ns: NSColor
    static let all: [AnnoColor] = [
        .init(name: "红", ns: NSColor(calibratedRed: 1.00, green: 0.23, blue: 0.19, alpha: 1)),
        .init(name: "黄", ns: NSColor(calibratedRed: 1.00, green: 0.80, blue: 0.00, alpha: 1)),
        .init(name: "绿", ns: NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)),
        .init(name: "蓝", ns: NSColor(calibratedRed: 0.00, green: 0.48, blue: 1.00, alpha: 1)),
        .init(name: "白", ns: NSColor.white),
    ]
}

struct Annotation: Identifiable {
    let id = UUID()
    var tool: AnnoTool
    var color: NSColor
    var width: CGFloat          // 线宽（点数空间）
    var start: CGPoint
    var end: CGPoint
    var points: [CGPoint] = []  // pen 专用
    var text: String = ""       // text 专用
}

enum AnnotationRenderer {
    /// 底图的像素化版本（马赛克笔刷的"颜料"）。编辑会话开始时由 pixelatedBase(base) 设置
    static var pixCache: NSImage?

    /// 整图缩小再无插值放大 = 硬边像素块（马赛克）
    @MainActor
    static func pixelatedBase(_ img: NSImage) -> NSImage {
        let block: CGFloat = 12
        let smallSize = NSSize(width: max(1, img.size.width / block),
                               height: max(1, img.size.height / block))
        let small = NSImage(size: smallSize)
        small.lockFocus()
        img.draw(in: NSRect(origin: .zero, size: smallSize))
        small.unlockFocus()
        let out = NSImage(size: img.size)
        out.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .none
        small.draw(in: NSRect(origin: .zero, size: img.size))
        out.unlockFocus()
        return out
    }

    static func bbox(_ a: Annotation) -> CGRect {
        CGRect(x: min(a.start.x, a.end.x), y: min(a.start.y, a.end.y),
               width: abs(a.end.x - a.start.x), height: abs(a.end.y - a.start.y))
    }

    // ── SwiftUI 端 ──
    @MainActor
    static func draw(_ a: Annotation, in ctx: GraphicsContext) {
        switch a.tool {
        case .mosaic:
            // clip 到笔刷矩形，内部画整幅像素化图（= 从底图取马赛克）
            if let pix = pixCache {
                var clipped = ctx
                clipped.clip(to: Path(bbox(a)))
                clipped.draw(Image(nsImage: pix).resizable().interpolation(.none),
                             in: CGRect(origin: .zero, size: pix.size))
            }
            return
        case .text:
            // 锚点 topLeading：文字左上角 = 落点（与输入框、导出端一致，所见即所得）
            ctx.draw(Text(a.text).font(.system(size: font(for: a.width), weight: .semibold))
                        .foregroundColor(Color(nsColor: a.color)),
                     at: a.start, anchor: .topLeading)
            return
        default: break
        }
        guard let path = swiftPath(a) else { return }
        ctx.stroke(path, with: .color(Color(nsColor: a.color)), style: StrokeStyle(
            lineWidth: a.width, lineCap: .round, lineJoin: .round))
    }

    @MainActor
    static func swiftPath(_ a: Annotation) -> Path? {
        switch a.tool {
        case .rect:
            return Path(CGRect(x: min(a.start.x, a.end.x), y: min(a.start.y, a.end.y),
                               width: abs(a.end.x - a.start.x), height: abs(a.end.y - a.start.y)))
        case .ellipse:
            let r = CGRect(x: min(a.start.x, a.end.x), y: min(a.start.y, a.end.y),
                           width: abs(a.end.x - a.start.x), height: abs(a.end.y - a.start.y))
            return Path(ellipseIn: r)
        case .arrow:
            var p = Path()
            p.move(to: a.start); p.addLine(to: a.end)
            let ang = atan2(a.end.y - a.start.y, a.end.x - a.start.x)
            let head = max(a.width * 3, 12)
            for da in [0.45, -0.45] {
                p.move(to: a.end)
                p.addLine(to: CGPoint(x: a.end.x - head * cos(ang + da),
                                      y: a.end.y - head * sin(ang + da)))
            }
            return p
        case .pen:
            var p = Path()
            guard let first = a.points.first else { return nil }
            p.move(to: first)
            for pt in a.points.dropFirst() { p.addLine(to: pt) }
            return p
        case .text, .mosaic:
            return nil
        }
    }

    static func font(for width: CGFloat) -> CGFloat { width * 3 + 12 }

    /// 文字标注的绘制尺寸（预览/导出/拖动命中框三端共享，保证所见即所得）
    static func textSize(_ a: Annotation) -> CGSize {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: font(for: a.width), weight: .semibold)]
        return (a.text as NSString).size(withAttributes: attrs)
    }

    /// 文字标注的命中框（外扩容差，方便点中拖动）
    static func textBBox(_ a: Annotation) -> CGRect {
        CGRect(origin: a.start, size: textSize(a)).insetBy(dx: -8, dy: -4)
    }

    // ── 导出端（NSGraphicsContext，画在已 lockFocus 的 NSImage 上）──
    // 标注坐标 = 图像空间（y 向下，原点左上），与预览端 Canvas 同语义；
    // AppKit 上下文 y 向上 → composite 里先做翻转变换，形状按语义坐标直接画。
    // 文字不进翻转 CTM（字形会上下镜像），由 drawText 单独换算边界框

    static func draw(_ a: Annotation, nsCtx ctx: NSGraphicsContext) {
        switch a.tool {
        case .mosaic:
            if let pix = pixCache {
                ctx.saveGraphicsState()
                NSBezierPath(rect: bbox(a)).addClip()
                // 翻转上下文里 rect(0,0,W,H) 恰好语义整幅（pix 与底图同尺寸）
                pix.draw(in: NSRect(origin: .zero, size: pix.size),
                         from: NSRect(origin: .zero, size: pix.size),
                         operation: .copy, fraction: 1)
                ctx.restoreGraphicsState()
            }
            return
        default: break
        }
        guard let path = nsPath(a) else { return }
        path.lineWidth = a.width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        a.color.setStroke()
        path.stroke()
    }

    /// 文字导出（非翻转上下文）：语义 rect [start.y, +h] 换算成 AppKit 边界框。
    /// NSString.draw(with:) 把文字排满给定 rect（几何顶部 = rect.maxY）
    static func drawText(_ a: Annotation, canvasH: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: font(for: a.width), weight: .semibold),
            .foregroundColor: a.color,
        ]
        let size = textSize(a)
        let r = NSRect(x: a.start.x,
                       y: canvasH - a.start.y - size.height,
                       width: size.width, height: size.height)
        (a.text as NSString).draw(with: r, options: [.usesLineFragmentOrigin], attributes: attrs)
    }

    static func nsPath(_ a: Annotation) -> NSBezierPath? {
        switch a.tool {
        case .rect:
            return NSBezierPath(rect: NSRect(x: min(a.start.x, a.end.x), y: min(a.start.y, a.end.y),
                                             width: abs(a.end.x - a.start.x), height: abs(a.end.y - a.start.y)))
        case .ellipse:
            return NSBezierPath(ovalIn: NSRect(x: min(a.start.x, a.end.x), y: min(a.start.y, a.end.y),
                                               width: abs(a.end.x - a.start.x), height: abs(a.end.y - a.start.y)))
        case .arrow:
            let p = NSBezierPath()
            p.move(to: a.start); p.line(to: a.end)
            let ang = atan2(a.end.y - a.start.y, a.end.x - a.start.x)
            let head = max(a.width * 3, 12)
            for da in [0.45, -0.45] {
                p.move(to: a.end)
                p.line(to: CGPoint(x: a.end.x - head * cos(ang + da),
                                   y: a.end.y - head * sin(ang + da)))
            }
            return p
        case .pen:
            let p = NSBezierPath()
            guard let first = a.points.first else { return nil }
            p.move(to: first)
            for pt in a.points.dropFirst() { p.line(to: pt) }
            return p
        case .text, .mosaic:
            return nil
        }
    }

    /// 底图 + 标注 → 合成 NSImage（点数空间）
    static func composite(base: NSImage, annotations: [Annotation]) -> NSImage {
        let out = NSImage(size: base.size)
        out.lockFocus()
        base.draw(in: NSRect(origin: .zero, size: base.size))
        if let ctx = NSGraphicsContext.current {
            ctx.saveGraphicsState()
            // 图像空间（y 向下）→ AppKit（y 向上）翻转：形状/马赛克按语义坐标直画
            let t = NSAffineTransform()
            t.translateX(by: 0, yBy: base.size.height)
            t.scaleX(by: 1, yBy: -1)
            t.concat()
            for a in annotations where a.tool != .text { draw(a, nsCtx: ctx) }
            ctx.restoreGraphicsState()
            // 文字在翻转外单独画（避免字形镜像）
            for a in annotations where a.tool == .text { drawText(a, canvasH: base.size.height) }
        }
        out.unlockFocus()
        return out
    }

    static func pngData(_ image: NSImage) -> Data? {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
