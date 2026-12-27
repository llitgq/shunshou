import AppKit

// 贴图（Snipaste 式"钉在屏幕上"）：定住编辑里点选区右上角图钉，整图原地变贴图。
// 贴图窗 = 无边框 nonactivating 面板：不抢焦点（钉住参考资料不打断当前工作），
// 拖背景移动、滚轮缩放（以光标为锚）、右键菜单关闭/复制/另存为。
// 层级 .floating：悬在普通窗口上、低于截图遮罩（screenSaver），不进全屏 Space。

@MainActor
final class PinController: NSObject, NSWindowDelegate {
    let image: NSImage
    private let baseSize: CGSize          // 图像点数尺寸 = 初始窗口尺寸
    private var scale: CGFloat = 1
    private let minScale: CGFloat = 0.15
    private let maxScale: CGFloat = 8
    private let panel: NSPanel

    init(image: NSImage, at appKitRect: NSRect) {
        self.image = image
        self.baseSize = image.size
        // appKitRect 本就是 AppKit 全局坐标（左下原点），NSPanel 直接吃
        let p = NSPanel(contentRect: appKitRect,
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.collectionBehavior = [.fullScreenAuxiliary]
        panel = p
        super.init()
        p.delegate = self
        let v = PinContentView(image: image)
        v.controller = self
        v.closeBadge.onClose = { [weak self] in self?.close() }
        panel.contentView = v
    }

    func show() {
        panel.orderFront(nil)             // nonactivating：不抢当前 app 焦点
    }

    func close() {
        panel.close()
    }

    func bringFront() {
        panel.orderFront(nil)
    }

    // ── 滚轮缩放：光标为锚（锚点在窗口内的相对比例保持不动）──
    func zoom(by factor: CGFloat, atCursor locInWindow: CGPoint) {
        let newScale = min(max(scale * factor, minScale), maxScale)
        guard abs(newScale - scale) > 0.0005 else { return }
        let frame = panel.frame
        let fx = frame.width > 0 ? locInWindow.x / frame.width : 0.5
        let fy = frame.height > 0 ? locInWindow.y / frame.height : 0.5
        let newW = round(baseSize.width * newScale)
        let newH = round(baseSize.height * newScale)
        var o = frame.origin
        o.x += frame.width * fx - newW * fx
        o.y += frame.height * fy - newH * fy
        scale = newScale
        panel.setFrame(NSRect(origin: o, size: CGSize(width: newW, height: newH)), display: true)
    }

    // ── 右键菜单 ──
    func buildMenu() -> NSMenu {
        let m = NSMenu()
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            return it
        }
        m.addItem(item("关闭贴图", #selector(closePin)))
        m.addItem(.separator())
        m.addItem(item("复制图像", #selector(copyImage)))
        m.addItem(item("另存为…", #selector(saveAs)))
        return m
    }

    @objc private func closePin() { close() }

    @objc private func copyImage() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = AnnotationRenderer.pngData(image) { pb.setData(data, forType: .png) }
        pb.writeObjects([image])
        SoundFX.play("Pop")   // 贴图复制成功
    }

    @objc private func saveAs() {
        NSApp.activate(ignoringOtherApps: true)
        let sp = NSSavePanel()
        sp.allowedContentTypes = [.png]
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        sp.nameFieldStringValue = "顺手贴图-\(df.string(from: Date())).png"
        sp.begin { resp in
            guard resp == .OK, let url = sp.url else { return }
            // 写盘失败有声反馈（阶段6）：try? 静默失败 = 用户以为存好了其实没有
            if let data = AnnotationRenderer.pngData(self.image),
               (try? data.write(to: url, options: .atomic)) != nil {
                SoundFX.play("Bottle")   // 贴图另存完成
            } else {
                SoundFX.play("Basso")
                Log.e("贴图另存失败：\(url.path)（磁盘满/权限？）")
            }
        }
    }

    // 关闭后从管理表摘除（面板列表将来可扩展"贴图计数"）
    func windowWillClose(_ notification: Notification) {
        PinManager.shared.remove(self)
    }
}

// 内容视图：鼠标交互全在这层显式接管
final class PinContentView: NSImageView {
    weak var controller: PinController?
    let closeBadge = CloseBadgeView()

    init(image: NSImage) {
        super.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyUpOrDown
        allowsCutCopyPaste = false
        closeBadge.isHidden = true          // hover 贴图才现身
        addSubview(closeBadge)
    }

    required init?(coder: NSCoder) { fatalError("不用 IB") }

    override func layout() {
        super.layout()
        // 左上角 X 钮（view 坐标左下原点 → y 取上缘内收）
        closeBadge.frame = NSRect(x: 8, y: bounds.height - 26, width: 18, height: 18)
    }

    // 非激活窗口首击直达 view（nonactivating 面板保险）
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // 关键坑：NSImageView 有图片内容时 mouseDownCanMoveWindow 默认 false，
    // isMovableByWindowBackground 的整条判断链因此失效（拖不动的根因），必须显式翻开
    override var mouseDownCanMoveWindow: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for t in trackingAreas where t.owner === self { removeTrackingArea(t) }
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    override func mouseEntered(with event: NSEvent) { closeBadge.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeBadge.isHidden = true }

    override func scrollWheel(with event: NSEvent) {
        let dy = event.scrollingDeltaY + event.deltaY      // 精确触控板 + 传统滚轮
        if dy != 0 {
            controller?.zoom(by: pow(1.12, dy), atCursor: event.locationInWindow)
        }
    }

    override func mouseDown(with event: NSEvent) {
        controller?.bringFront()          // 多张贴图间点哪张哪张到最前
        window?.performDrag(with: event)  // 显式启动拖动（阻塞至松手），不依赖背景拖动判断链
    }

    // 默认 menu(for:) 链在 nonactivating 无边框面板上不可靠，右键显式弹菜单
    override func rightMouseDown(with event: NSEvent) {
        guard let menu = controller?.buildMenu() else { return }
        menu.popUp(positioning: nil,
                   at: convert(event.locationInWindow, from: nil),
                   in: self)
    }
}

// 左上角 X 关闭钮：半透明圆底 + 白 X，自绘（NSButton 样式不可控）
final class CloseBadgeView: NSView {
    var onClose: (() -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        (hovering ? NSColor.black.withAlphaComponent(0.8) : NSColor.black.withAlphaComponent(0.55)).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let p = NSBezierPath()
        p.lineWidth = 1.6
        p.lineCapStyle = .round
        let m = bounds.width * 0.32
        p.move(to: NSPoint(x: m, y: m)); p.line(to: NSPoint(x: bounds.width - m, y: bounds.height - m))
        p.move(to: NSPoint(x: bounds.width - m, y: m)); p.line(to: NSPoint(x: m, y: bounds.height - m))
        NSColor.white.setStroke()
        p.stroke()
    }

    override var mouseDownCanMoveWindow: Bool { false }   // X 自己吃点击，不许拖穿

    override func mouseDown(with event: NSEvent) {
        onClose?()                                        // 不透传：不给贴图触发拖动/提层
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
}

// 贴图登记表：多张共存
@MainActor
final class PinManager {
    static let shared = PinManager()
    private(set) var pins: [PinController] = []
    var count: Int { pins.count }

    func pin(image: NSImage, at appKitRect: NSRect) {
        let c = PinController(image: image, at: appKitRect)
        pins.append(c)
        c.show()
    }

    func remove(_ c: PinController) {
        pins.removeAll { $0 === c }
    }

    func closeAll() {
        pins.forEach { $0.close() }
    }
}
