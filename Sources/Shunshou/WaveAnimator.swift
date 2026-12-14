import AppKit

// 菜单栏 🖖 挥手动画器（Telegram/Peekaboo 同款机制：Timer 驱动多帧位图轮换）
// macOS 菜单栏图标不支持矢量动画，唯一做法就是定时换帧；帧预渲染缓存，CPU 开销可忽略
// 交互设计：静态时显示角度 0 的帧（避免 title↔image 切换宽度跳变），点开面板挥两轮回正

@MainActor
final class WaveAnimator {
    static let shared = WaveAnimator()
    private init() {}

    private weak var button: NSStatusBarButton?
    private var frames: [NSImage] = []
    private var timer: Timer?
    private var tickCount = 0
    private var totalTicks = 0

    private let framesCount = 14          // 正弦一周期：左摆→右摆→回正
    private let frameDur: TimeInterval = 0.06

    /// 状态栏建立后调用一次：清掉 title 改走 image 模式
    func bind(_ b: NSStatusBarButton) {
        button = b
        frames = Self.renderFrames(count: framesCount)
        b.title = ""
        b.image = frames[0]
    }

    /// 挥一轮（times 挥几个来回）
    func wave(times: Int = 2) {
        guard timer == nil, !frames.isEmpty, let b = button else { return }
        totalTicks = framesCount * max(1, times)
        tickCount = 0
        let t = Timer(timeInterval: frameDur, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        _ = b   // 持有校验
    }

    private func tick() {
        tickCount += 1
        if tickCount >= totalTicks { stop(); return }
        button?.image = frames[tickCount % framesCount]
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        button?.image = frames.first   // 回正位
    }

    // MARK: - 帧渲染：把 🖖 按角度旋转画进 24×24pt 位图
    private static func renderFrames(count: Int) -> [NSImage] {
        (0..<count).map { i in
            let phase = sin(Double(i) / Double(count) * 2 * .pi)   // -1...1 平滑摆动
            return renderFrame(angle: CGFloat(phase) * 14)
        }
    }

    private static func renderFrame(angle: CGFloat) -> NSImage {
        let size = NSSize(width: 24, height: 24)
        let img = NSImage(size: size)
        img.lockFocus()
        let s = "🖖" as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 17)]
        let sz = s.size(withAttributes: attrs)
        let t = NSAffineTransform()
        t.translateX(by: size.width / 2, yBy: size.height / 2)
        t.rotate(byDegrees: angle)
        t.concat()
        s.draw(at: NSPoint(x: -sz.width / 2, y: -sz.height / 2), withAttributes: attrs)
        img.unlockFocus()
        img.isTemplate = false   // 彩色 emoji，不跟单色染色
        return img
    }
}
