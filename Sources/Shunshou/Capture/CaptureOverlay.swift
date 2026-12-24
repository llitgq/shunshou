import AppKit

// 框选遮罩：全屏暗化 NSPanel + 自绘 NSView（选区挖洞/白框/尺寸标签/十字线）
// 遮罩必须先藏再截屏，否则自己入镜；确认后回调 AppKit 全局坐标的选区 rect

@MainActor
final class CaptureOverlay {
    static let shared = CaptureOverlay()

    private var panel: NSPanel?
    private var completion: ((NSRect?) -> Void)?
    var isVisible: Bool { panel?.isVisible == true }

    /// 显示遮罩开始框选。鼠标所在屏整屏覆盖。结束后回调（已在屏后隐藏）：
    /// rect = AppKit 全局坐标选区；用户取消 = nil
    func begin(onFinish: @escaping (NSRect?) -> Void) {
        completion = onFinish
        let mouse = CGEvent(source: nil)?.location ?? NSEvent.mouseLocation  // 统一 CG 坐标系坑
        // CGEvent.location 是 CG 坐标（左上原点），NSScreen.frame 是 AppKit 坐标（左下原点）
        // x 两系一致；用 CG y 直接跟 CG 屏幕框比，先转成 AppKit 判定所在屏
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let appKitMouse = NSPoint(x: mouse.x, y: primaryH - mouse.y)
        let screen = NSScreen.screens.first { $0.frame.contains(appKitMouse) } ?? NSScreen.main

        let p = KeyablePanel(contentRect: screen?.frame ?? .zero,
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = false
        p.acceptsMouseMovedEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let view = OverlayView(frame: NSRect(origin: .zero, size: screen?.frame.size ?? .zero))
        // selection 是遮罩窗口本地坐标（原点=所在屏左下角），回调方按 AppKit 全局坐标用：
        // 必须平移回所在屏原点。主屏原点恰为 (0,0) 一直碰巧没事；副屏不平移则截屏错位到
        // 主屏区域 → 提字/标注全空（20261121 用户副屏微信框选"没识别到文字"实锤）
        let overlayOrigin = screen?.frame.origin ?? .zero
        view.onConfirm = { [weak self] rect in
            self?.finish(rect.offsetBy(dx: overlayOrigin.x, dy: overlayOrigin.y))
        }
        view.onCancel = { [weak self] in self?.finish(nil) }
        p.contentView = view
        panel = p

        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        view.startTracking()
    }

    private func finish(_ rect: NSRect?) {
        guard let p = panel else { completion?(rect); return }
        let done = completion
        completion = nil
        p.orderOut(nil)                       // 先藏遮罩再截屏（等 0.18s 合成刷新）
        panel = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            done?(rect)
        }
    }
}

// ── 自绘框选视图 ──

private final class OverlayView: NSView {
    var onConfirm: ((NSRect) -> Void)?
    var onCancel: (() -> Void)?

    private var dragStart: NSPoint?
    private var selection: NSRect = .zero
    private var cursor: NSPoint?
    private var trackingStarted = false

    func startTracking() { trackingStarted = true; window?.makeFirstResponder(self) }

    // ── 绘制 ──
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        NSColor.black.withAlphaComponent(0.30).setFill()
        ctx.fill(bounds)

        if let cur = cursor {
            // 十字线（跟随鼠标）
            NSColor.white.withAlphaComponent(0.45).setStroke()
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: cur.y)); path.line(to: NSPoint(x: bounds.maxX, y: cur.y))
            path.move(to: NSPoint(x: cur.x, y: 0)); path.line(to: NSPoint(x: cur.x, y: bounds.maxY))
            path.lineWidth = 0.5
            path.stroke()
        }

        guard selection.width > 0, selection.height > 0 else { return }
        // 选区挖洞（clear 混合把暗色擦穿）
        ctx.setBlendMode(.clear)
        ctx.fill(selection)
        ctx.setBlendMode(.normal)

        // 白色 1.5px 边框
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection.insetBy(dx: 0.75, dy: 0.75))
        border.lineWidth = 1.5
        border.stroke()

        // 尺寸标签：选区下方居中，贴底则放上方
        let text = "\(Int(selection.width)) × \(Int(selection.height))"
        let para = NSMutableParagraphStyle(); para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white, .paragraphStyle: para,
        ]
        let sz = (text as NSString).size(withAttributes: attrs)
        var labelY = selection.minY - sz.height - 10
        if labelY < 4 { labelY = selection.maxY + 10 }
        let labelRect = NSRect(x: selection.midX - sz.width / 2 - 8, y: labelY,
                               width: sz.width + 16, height: sz.height + 6)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: labelRect, xRadius: 4, yRadius: 4).fill()
        (text as NSString).draw(at: NSPoint(x: labelRect.midX - sz.width / 2,
                                            y: labelRect.minY + 3), withAttributes: attrs)
    }

    // ── 鼠标 / 键盘 ──
    override func mouseDown(with event: NSEvent) {
        dragStart = convert(event.locationInWindow, from: nil)
        selection = NSRect(origin: dragStart!, size: .zero)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        cursor = p
        selection = NSRect(x: min(s.x, p.x), y: min(s.y, p.y),
                           width: abs(p.x - s.x), height: abs(p.y - s.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        selection = NSRect(x: min(s.x, p.x), y: min(s.y, p.y),
                           width: abs(p.x - s.x), height: abs(p.y - s.y))
        // 面积过小 = 误点，取消而不是截一个 3px 的图
        guard selection.width > 10, selection.height > 10 else { onCancel?(); return }
        onConfirm?(selection)
    }

    override func mouseMoved(with event: NSEvent) {
        cursor = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel?() }                 // Esc
        else if event.keyCode == 36 {                          // Return = 全屏整屏
            selection = NSRect(origin: .zero, size: bounds.size)
            onConfirm?(selection)
        }
    }

    override var acceptsFirstResponder: Bool { true }
}
