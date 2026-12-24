// SplashTemplate.swift — macOS 启动页模板 · 顺手(Shunshou)集成版
// 正本:a0-standard/macOS软件开发通用素材/启动页/macos-start-anime/(2026-12-23 接入)
//
// 接入差异(相对模板正本,详见配置区与 SplashController 注释):
//   - 不自当 app delegate:宿主 main.swift 已有 AppDelegate,由它在 applicationDidFinishLaunching
//     里调用 SplashController.begin();尾部无 @main 入口。
//   - 不改 activationPolicy:顺手是菜单栏 accessory 常驻,启动页不能动它的形态。
//   - Esc = 跳过动画直接收场(常驻 app 不能被 terminate);R = 重播保留。
//   - 进度走完定格 0.6s 后 finish() 自动收场(onComplete 回调交还宿主;模板 demo
//     的"停在最终画面"是独立形态专属)。
//
// 交互:邮件 → 唤起 Mail.app 写信(带 mailto 参数,零权限弹窗)
//       GitHub / B站 → 默认浏览器直达
//       微信 → 弹二维码浮窗(再点一次或点「×」关闭,不阻塞主动画)
//       R = 重播   Esc = 跳过   窗口可拖动
//
// 渲染约定(模板红线,改布局时不得破坏):
//   - 所有文字走「双层白边」:底层白描边 + 顶层深色填充,任意桌面底色可读;
//     小字反向:白填充 + 黑描边。
//   - 分割线 / 头像呼吸环 / 进度条轨道均为黑白叠层,深浅底色都可见。
//   - 动画引擎:Timer 0.05s tick + 手动插值,不用 CALayer 隐式动画。

import AppKit

// ============================================================
// 接入配置区 —— 接入新 App 时只改这一块
// ============================================================

// 资源根:打包 .app 读 Contents/Resources;dev(debug)裸二进制按源文件位置反推
// 项目根 assets/(跟随源码,换机换目录自适配,零硬编码)。release 构建不携带任何
// 本机路径——Bundle 缺资源时各路径走既有占位绘制,不崩。
// 以 spock-splash.gif 为探针:Bundle 里有就用 Bundle 目录。
#if DEBUG
let ASSET_DIR = Bundle.main.url(forResource: "spock-splash", withExtension: "gif")?
    .deletingLastPathComponent().path
    ?? URL(fileURLWithPath: #filePath)               // .../Sources/Shunshou/SplashTemplate.swift
        .deletingLastPathComponent()                 // Sources/Shunshou
        .deletingLastPathComponent()                 // Sources
        .deletingLastPathComponent()                 // 项目根
        .appendingPathComponent("assets").path
#else
let ASSET_DIR = Bundle.main.url(forResource: "spock-splash", withExtension: "gif")?
    .deletingLastPathComponent().path ?? ""
#endif

/// 左侧动图(GIF):瓦肯礼 🖖;缺失时画占位圈不崩
let GIF_PATH = ASSET_DIR + "/spock-splash.gif"

/// 应用名主体(黑色,逐字母弹出)
let APP_MAIN = "顺手"
/// 应用名强调字母(红色、加大);不需要时留空串 ""
let APP_ACCENT = ""

/// 进度条上方的一句描述
let DESC_TEXT = "诸般小器,顺手而生 · 住在菜单栏里的 macOS 小工具组"

/// 进度条阶段文案(3 段,tick 按 35% / 80% 切换)
let PHASES = ["正在初始化…", "正在挂载菜单栏…", "就绪,欢迎回来"]

/// GitHub 抓取开关(素材库三件套联动):true 时启动页后台调 GitHubSweeper.sweepInBackground(),
/// 抓仓库/图标/金句给关于页用。顺手集成版已开;GitHubSweeper.swift 与本文件同 target 联编。
let SWEEP_GITHUB = true

// ---- 固定素材与个人信息(顺手)----
let AVATAR_PATH = ASSET_DIR + "/avatar.png"
let WECHAT_QR_PATH = ASSET_DIR + "/wechat-qr.jpg"
let LOGO_DIR = ASSET_DIR
let MAIL_TO = "llitq@foxmail.com"
let GITHUB_URL = "https://github.com/llitgq/shunshou"
let BILI_URL = "https://space.bilibili.com/43323541"

// ============================================================
// 以下全部为固定件
// ============================================================

let W: CGFloat = 800, H: CGFloat = 600

let C_TEXT  = NSColor(calibratedRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)   // #1D1D1F
let C_MUT   = NSColor(calibratedRed: 0.38, green: 0.38, blue: 0.42, alpha: 1)   // 弱化(仅头像占位底色)
let C_ACC   = NSColor(calibratedRed: 0.22, green: 0.44, blue: 0.90, alpha: 1)   // #3870E6
let C_GREEN = NSColor(calibratedRed: 0.20, green: 0.78, blue: 0.35, alpha: 1)   // #34C759
let C_HONG  = NSColor(calibratedRed: 0.90, green: 0.22, blue: 0.25, alpha: 1)   // 强调红 #E63740

// MARK: - 缓动与入场插值

func easeOutCubic(_ t: CGFloat) -> CGFloat {
    let t = min(max(t, 0), 1)
    return 1 - (1 - t) * (1 - t) * (1 - t)
}

/// 单元素入场:delay 后,在 duration 内从 (opacity 0, 位移 dy / 缩放 0.85) 插值到就位。
final class AnimSpec {
    let layer: CALayer
    let delay: Double, duration: Double
    let dy: CGFloat, pop: Bool
    var done = false

    init(layer: CALayer, delay: Double, duration: Double, dy: CGFloat = 12, pop: Bool = false) {
        self.layer = layer; self.delay = delay; self.duration = duration
        self.dy = dy; self.pop = pop
        reset()
    }

    func apply(_ e: Double) {
        guard !done else { return }
        let t = CGFloat((e - delay) / duration)
        if t <= 0 { layer.opacity = 0; return }
        if t >= 1 {
            layer.opacity = 1
            layer.transform = CATransform3DIdentity
            done = true
            return
        }
        let k = easeOutCubic(t)
        layer.opacity = Float(k)
        if pop {
            let s = 0.85 + 0.15 * k
            layer.transform = CATransform3DMakeScale(s, s, 1)
        } else {
            layer.transform = CATransform3DMakeTranslation(0, dy * (1 - k), 0)
        }
    }

    func reset() {
        done = false
        layer.opacity = 0
        layer.transform = pop
            ? CATransform3DMakeScale(0.85, 0.85, 1)
            : CATransform3DMakeTranslation(0, dy, 0)
    }
}

// MARK: - 文字构建(双层白边)

/// 带描边属性的单行 label。
private func plainLabel(_ text: String, font: NSFont, attrs: [NSAttributedString.Key: Any],
                        width: CGFloat, height: CGFloat, align: NSTextAlignment) -> NSTextField {
    let l = NSTextField(labelWithString: "")
    var a = attrs
    a[.font] = font
    l.attributedStringValue = NSAttributedString(string: text, attributes: a)
    l.alignment = align
    l.isBezeled = false; l.isEditable = false; l.drawsBackground = false
    l.frame = NSRect(x: 0, y: 0, width: width, height: height)
    l.autoresizingMask = []
    return l
}

/// 双层白边文字容器:底层白色描边(edgeW 外露 edgeW/2),顶层深色填充;文本在容器内垂直居中。
/// boldStroke > 0 时顶层叠加同色描边(笔画加粗)。
func edgeLabel(_ text: String, font: NSFont, fill: NSColor,
               edge: NSColor = .white, edgeW: CGFloat = 2.5,
               boldStroke: CGFloat = 0, align: NSTextAlignment = .center) -> NSView {
    let pad = edgeW + 2
    let size = NSAttributedString(string: text, attributes: [.font: font]).size()
    let w = ceil(size.width) + pad * 2
    let h = ceil(size.height) + pad * 2
    let host = NSView(frame: NSRect(x: 0, y: 0, width: w, height: h))
    host.wantsLayer = true

    let textH = ceil(size.height)
    let back = plainLabel(text, font: font,
                          attrs: [.foregroundColor: edge, .strokeColor: edge, .strokeWidth: edgeW],
                          width: w, height: textH, align: align)
    back.frame.origin.y = pad
    let frontAttrs: [NSAttributedString.Key: Any] = boldStroke > 0
        ? [.foregroundColor: fill, .strokeColor: fill, .strokeWidth: -boldStroke]
        : [.foregroundColor: fill]
    let front = plainLabel(text, font: font, attrs: frontAttrs,
                           width: w, height: textH, align: align)
    front.frame.origin.y = pad
    host.addSubview(back)
    host.addSubview(front)
    return host
}

// MARK: - 定位小工具

@discardableResult
func placeCenter(_ v: NSView, cx: CGFloat, cy: CGFloat) -> NSView {
    var f = v.frame
    f.origin.x = cx - f.width / 2
    f.origin.y = cy - f.height / 2
    v.frame = f
    return v
}

@discardableResult
func placeLeft(_ v: NSView, x: CGFloat, cy: CGFloat) -> NSView {
    var f = v.frame
    f.origin.x = x
    f.origin.y = cy - f.height / 2
    v.frame = f
    return v
}

@discardableResult
func placeRight(_ v: NSView, rightX: CGFloat, cy: CGFloat) -> NSView {
    var f = v.frame
    f.origin.x = rightX - f.width
    f.origin.y = cy - f.height / 2
    v.frame = f
    return v
}

// MARK: - 逐字母排布(按真实字宽排,白边容器重叠不影响间距;杜绝挤叠/截断)

func measureLetters(_ text: String, font: NSFont, spacing: CGFloat) -> CGFloat {
    var w: CGFloat = 0
    for ch in text {
        let s = NSAttributedString(string: String(ch), attributes: [.font: font]).size()
        w += ceil(s.width) + spacing
    }
    return text.isEmpty ? 0 : w - spacing
}

@discardableResult
func layoutLetters(_ text: String, font: NSFont, fill: NSColor, edgeW: CGFloat,
                   boldStroke: CGFloat = 0, spacing: CGFloat, into parent: NSView,
                   originX: CGFloat, centerY: CGFloat,
                   baseDelay: Double, step: Double, specs: inout [AnimSpec]) -> CGFloat {
    let pad = edgeW + 2
    var x = originX
    var i = 0
    for ch in text {
        let cw = ceil(NSAttributedString(string: String(ch), attributes: [.font: font]).size().width)
        let v = edgeLabel(String(ch), font: font, fill: fill, edgeW: edgeW, boldStroke: boldStroke)
        var f = v.frame
        f.origin.x = x - pad   // 容器以字形为中心,白边向外扩,间距只按字宽累计
        f.origin.y = centerY - f.height / 2
        v.frame = f
        parent.addSubview(v)
        specs.append(AnimSpec(layer: v.layer!, delay: baseDelay + Double(i) * step, duration: 0.5, dy: 10))
        x += cw + spacing
        i += 1
    }
    return x - originX - spacing
}

// MARK: - 图形小工具

func roundRect(_ r: NSRect, _ rad: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: rad, yRadius: rad)
}

func ellipse(_ r: NSRect) -> NSBezierPath {
    NSBezierPath(ovalIn: r)
}

func strokeLayer(_ p: NSBezierPath, _ c: NSColor, _ w: CGFloat) -> CAShapeLayer {
    let l = CAShapeLayer()
    l.path = p.cgPath; l.fillColor = nil; l.strokeColor = c.cgColor
    l.lineWidth = w; l.lineCap = .round; l.lineJoin = .round
    return l
}

func fillLayer(_ p: NSBezierPath, _ c: NSColor) -> CAShapeLayer {
    let l = CAShapeLayer()
    l.path = p.cgPath; l.fillColor = c.cgColor; l.strokeColor = nil
    return l
}

/// 黑白叠层线/环:白层在上(深底可见),黑层在下(浅底可见)。
func duoLayer(frame: NSRect, make: (NSColor) -> CALayer) -> CALayer {
    let g = CALayer()
    g.frame = frame
    let white = make(NSColor.white.withAlphaComponent(0.65))
    let black = make(NSColor.black.withAlphaComponent(0.35))
    g.addSublayer(black)
    g.addSublayer(white)
    g.opacity = 0.6
    return g
}

// 真实品牌 logo:栅格化到方形位图(2x)放 CALayer,保 retina 清晰
func rasterizedCGImage(_ path: String, px: CGFloat) -> CGImage? {
    guard let img = NSImage(contentsOfFile: path) else { return nil }
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px),
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                     isPlanar: false, colorSpaceName: .deviceRGB,
                                     bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return rep.cgImage
}

/// 38px 按钮内居中的 logo 图层。
func logoLayer(_ path: String, side: CGFloat = 22) -> CALayer? {
    guard let cg = rasterizedCGImage(path, px: side * 2) else { return nil }
    let l = CALayer()
    l.contents = cg
    l.frame = NSRect(x: (38 - side) / 2, y: (38 - side) / 2, width: side, height: side)
    l.contentsGravity = .resizeAspect
    l.contentsScale = 2
    return l
}

// MARK: - 图标按钮

final class IconButton: NSView {
    let site: String
    var onClick: ((String) -> Void)?
    private var tracking: NSTrackingArea?

    init(site: String, frame: NSRect) {
        self.site = site
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 19
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.88).cgColor   // 实白底,深浅桌面都清晰
        layer?.borderColor = NSColor.black.withAlphaComponent(0.15).cgColor
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError("不支持") }

    override func layout() {
        super.layout()
        let ta = NSTrackingArea(rect: bounds,
                                options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                owner: self)
        if let old = tracking { removeTrackingArea(old) }
        addTrackingArea(ta); tracking = ta
    }

    override func mouseDown(with event: NSEvent) { onClick?(site) }
    override func mouseEntered(with event: NSEvent) { setHover(true) }
    override func mouseExited(with event: NSEvent) { setHover(false) }

    private func setHover(_ h: Bool) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        layer?.backgroundColor = NSColor.white.withAlphaComponent(h ? 0.97 : 0.88).cgColor
        layer?.borderColor = (h ? C_ACC : NSColor.black.withAlphaComponent(0.15)).cgColor
        layer?.borderWidth = h ? 1.6 : 1
        CATransaction.commit()
    }

    func setIcon(_ layers: [CALayer]) {
        for l in layers { layer?.addSublayer(l) }
    }
}

// 四个图标兜底手绘(logo 文件缺失时退回矢量,不至于空白)

func iconMail(_ c: NSColor) -> [CALayer] {
    let body = strokeLayer(roundRect(NSRect(x: 9, y: 12, width: 20, height: 16), 3), c, 1.6)
    let flap = strokeLayer({ let p = NSBezierPath(); p.move(to: NSPoint(x: 9.5, y: 27)); p.line(to: NSPoint(x: 19, y: 20.2)); p.line(to: NSPoint(x: 28.5, y: 27)); return p }(), c, 1.6)
    return [body, flap]
}

func iconGitHub(_ c: NSColor) -> [CALayer] {
    let head = fillLayer(ellipse(NSRect(x: 11, y: 11, width: 16, height: 16)), c)
    let earL = fillLayer({ let p = NSBezierPath(); p.move(to: NSPoint(x: 11.5, y: 24.5)); p.line(to: NSPoint(x: 10.5, y: 30)); p.line(to: NSPoint(x: 15.5, y: 26.5)); p.close(); return p }(), c)
    let earR = fillLayer({ let p = NSBezierPath(); p.move(to: NSPoint(x: 26.5, y: 24.5)); p.line(to: NSPoint(x: 27.5, y: 30)); p.line(to: NSPoint(x: 22.5, y: 26.5)); p.close(); return p }(), c)
    return [head, earL, earR]
}

func iconWeChat(_ c: NSColor, _ bg: NSColor) -> [CALayer] {
    let big = fillLayer(ellipse(NSRect(x: 9, y: 11.5, width: 15, height: 15)), c)
    let small = fillLayer(ellipse(NSRect(x: 18, y: 8.5, width: 11, height: 11)), c)
    let eye1 = fillLayer(ellipse(NSRect(x: 12.6, y: 19.2, width: 2.6, height: 2.6)), bg)
    let eye2 = fillLayer(ellipse(NSRect(x: 18, y: 19.2, width: 2.6, height: 2.6)), bg)
    let eye3 = fillLayer(ellipse(NSRect(x: 20.8, y: 13.6, width: 2.2, height: 2.2)), bg)
    let eye4 = fillLayer(ellipse(NSRect(x: 24.2, y: 13.6, width: 2.2, height: 2.2)), bg)
    return [big, small, eye1, eye2, eye3, eye4]
}

func iconBili(_ c: NSColor) -> [CALayer] {
    let tv = strokeLayer(roundRect(NSRect(x: 8, y: 13, width: 22, height: 15), 4), c, 1.8)
    let antenna = NSBezierPath()
    antenna.move(to: NSPoint(x: 13, y: 28)); antenna.line(to: NSPoint(x: 10, y: 32))
    antenna.move(to: NSPoint(x: 25, y: 28)); antenna.line(to: NSPoint(x: 28, y: 32))
    let ant = strokeLayer(antenna, c, 1.8)
    let eyes = NSBezierPath()
    eyes.move(to: NSPoint(x: 15, y: 17.5)); eyes.line(to: NSPoint(x: 15, y: 22.5))
    eyes.move(to: NSPoint(x: 23, y: 17.5)); eyes.line(to: NSPoint(x: 23, y: 22.5))
    let eye = strokeLayer(eyes, c, 2)
    return [tv, ant, eye]
}

// MARK: - 窗口(接收 R / Esc)

final class SplashWindow: NSWindow {
    var onReplay: (() -> Void)?
    var onSkip: (() -> Void)?   // Esc 跳过(集成版:不再 terminate 常驻 app)
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onSkip?() }                                  // Esc = 跳过动画直接收场
        else if let ch = event.characters?.lowercased(), ch == "r" { onReplay?() }
        else { super.keyDown(with: event) }
    }
}

// MARK: - 主控制器

/// 启动页控制器(集成版):不自当 app delegate(顺手 main.swift 已有 AppDelegate),
/// 由宿主 AppDelegate 持有并在 applicationDidFinishLaunching 里调用 begin()。
final class SplashController: NSObject, NSWindowDelegate {
    var window: SplashWindow!
    var specs: [AnimSpec] = []
    var start = Date()
    var phaseIdx = -1
    var phaseSwitchAt: Double = 0
    var noteAt: Double = -99

    var fillLayer: CAGradientLayer!
    var phaseHost: NSView!
    var noteHost: NSView!
    var dividerLayer: CALayer!
    var ringLayer: CALayer!
    var pulseLayer: CAShapeLayer!
    var qrWindow: NSWindow?

    /// 播完收场回调(集成版):自然播完或 Esc 跳过都会触发;触发前启动窗已收掉
    var onComplete: (() -> Void)?
    private var tickTimer: Timer?
    private var finished = false

    let DUR = 3.0

    /// 宿主集成入口:替代模板 demo 的 applicationDidFinishLaunching。
    /// 不做 setActivationPolicy —— 顺手是菜单栏 accessory 常驻,启动页不能动它的形态。
    func begin() {
        // GitHub 抓取扳机:开关开着就在后台发起(即发即忘,utility 线程,不阻塞动画)
        if SWEEP_GITHUB { GitHubSweeper.shared.sweepInBackground() }
        buildUI()
        restart()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// 收场:停 tick、关启动窗、触发回调(自然播完与 Esc 跳过共用,防重入)
    func finish() {
        guard !finished else { return }
        finished = true
        tickTimer?.invalidate(); tickTimer = nil
        window?.orderOut(nil)
        onComplete?()
    }

    // MARK: 布局

    private func buildUI() {
        let win = SplashWindow(contentRect: NSRect(x: 0, y: 0, width: W, height: H),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.level = .floating
        win.isMovableByWindowBackground = true
        win.center()
        window = win
        window.onReplay = { [weak self] in self?.restart() }
        window.onSkip = { [weak self] in self?.finish() }

        let root = NSView(frame: NSRect(x: 0, y: 0, width: W, height: H))
        root.wantsLayer = true
        win.contentView = root

        // ---- 分割线(黑白叠层,呼吸)----
        let div = duoLayer(frame: NSRect(x: 399.5, y: 130, width: 1, height: 360)) { c in
            let l = CALayer()
            l.frame = NSRect(x: 0, y: 0, width: 1, height: 360)
            l.backgroundColor = c.cgColor
            return l
        }
        root.layer?.addSublayer(div)
        dividerLayer = div

        // ---- 左组:GIF + 应用名(GIF 右缘距分割线 40px,x 60..360)----
        let gifView = NSImageView(frame: NSRect(x: 60, y: 202, width: 300, height: 300))
        gifView.imageScaling = .scaleProportionallyUpOrDown
        gifView.wantsLayer = true
        if let img = NSImage(contentsOfFile: GIF_PATH) {
            gifView.image = img
            gifView.animates = true
        } else {
            let ph = CAShapeLayer()
            ph.path = NSBezierPath(ovalIn: NSRect(x: 30, y: 232, width: 240, height: 240)).cgPath
            ph.fillColor = NSColor.black.withAlphaComponent(0.04).cgColor
            ph.strokeColor = NSColor.white.withAlphaComponent(0.5).cgColor
            ph.lineWidth = 2
            ph.lineDashPattern = [6, 6]
            gifView.layer?.addSublayer(ph)
        }
        root.addSubview(gifView)

        // 应用名:Avenir Next Heavy;主体黑字白边 36px,强调字母红 46px 放大。
        let nameFont = NSFont(name: "AvenirNext-Heavy", size: 36) ?? NSFont.systemFont(ofSize: 36, weight: .heavy)
        let xFont = NSFont(name: nameFont.fontName, size: 46) ?? nameFont
        let nameSpacing: CGFloat = 5
        let wMain = measureLetters(APP_MAIN, font: nameFont, spacing: nameSpacing)
        let wAcc = APP_ACCENT.isEmpty ? 0 : measureLetters(APP_ACCENT, font: xFont, spacing: nameSpacing)
        var nameCursor = 60 + (300 - wMain - wAcc - nameSpacing) / 2
        nameCursor += layoutLetters(APP_MAIN, font: nameFont, fill: C_TEXT, edgeW: 5, spacing: nameSpacing,
                                    into: root, originX: nameCursor, centerY: 166,
                                    baseDelay: 0.55, step: 0.08, specs: &specs)
        if !APP_ACCENT.isEmpty {
            layoutLetters(APP_ACCENT, font: xFont, fill: C_HONG, edgeW: 5, spacing: nameSpacing,
                          into: root, originX: nameCursor + nameSpacing, centerY: 166,
                          baseDelay: 0.55 + Double(APP_MAIN.count) * 0.08, step: 0.08, specs: &specs)
        }

        // ---- 右组(x=440 起)----
        // 头像 + 呼吸环(黑白叠层;整体 pop 入场,缩放绕中心)
        let avWrap = NSView(frame: NSRect(x: 434, y: 341, width: 76, height: 76))
        avWrap.wantsLayer = true
        avWrap.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        avWrap.layer?.position = CGPoint(x: 472, y: 379)
        avWrap.layer?.bounds = NSRect(x: 0, y: 0, width: 76, height: 76)
        root.addSubview(avWrap)

        let ring = duoLayer(frame: NSRect(x: 0, y: 0, width: 76, height: 76)) { c in
            let r = CAShapeLayer()
            r.path = NSBezierPath(ovalIn: NSRect(x: 1, y: 1, width: 74, height: 74)).cgPath
            r.fillColor = nil
            r.strokeColor = c.cgColor
            r.lineWidth = 2
            return r
        }
        avWrap.layer?.addSublayer(ring)
        ringLayer = ring

        let av = NSImageView(frame: NSRect(x: 6, y: 6, width: 64, height: 64))
        av.imageScaling = .scaleProportionallyUpOrDown
        av.wantsLayer = true
        av.layer?.cornerRadius = 32
        av.layer?.masksToBounds = true
        av.layer?.backgroundColor = C_MUT.withAlphaComponent(0.4).cgColor
        av.image = NSImage(contentsOfFile: AVATAR_PATH)
        avWrap.addSubview(av)
        specs.append(AnimSpec(layer: avWrap.layer!, delay: 0.1, duration: 0.5, pop: true))

        // LLITGQ(Avenir Next Heavy,逐字母,真实测宽)
        let enFont = NSFont(name: "AvenirNext-Heavy", size: 36) ?? NSFont.systemFont(ofSize: 36, weight: .heavy)
        layoutLetters("LLITGQ", font: enFont, fill: C_TEXT, edgeW: 5, boldStroke: 1.5,
                      spacing: 5, into: root,
                      originX: 518, centerY: 393,
                      baseDelay: 0.35, step: 0.07, specs: &specs)

        let title = placeLeft(edgeLabel("👨🏻‍💻 Java / Python / ETL / AI Engineer",
                                        font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                                        fill: NSColor.white, edge: NSColor.black, edgeW: 3.5, align: .left),
                              x: 518, cy: 355)
        root.addSubview(title)
        specs.append(AnimSpec(layer: title.layer!, delay: 0.7, duration: 0.5))

        // 图标行(4 个:邮件 / GitHub / 微信 / B站;单击直达或弹浮窗)
        let sites = ["邮件", "GitHub", "微信", "哔哩哔哩"]
        let iconC = C_TEXT
        let iconBG = NSColor.white.withAlphaComponent(0.92)
        let logoPaths: [String: String] = [
            "GitHub": LOGO_DIR + "/github.png",
            "微信": LOGO_DIR + "/wechat.png",
            "哔哩哔哩": LOGO_DIR + "/bilibili.ico",
        ]
        for (i, site) in sites.enumerated() {
            let b = IconButton(site: site, frame: NSRect(x: 440 + CGFloat(i) * 50, y: 283, width: 38, height: 38))
            if let p = logoPaths[site], let lg = logoLayer(p) {
                b.setIcon([lg])
            } else {
                switch site {
                case "邮件": b.setIcon(iconMail(iconC))
                case "微信": b.setIcon(iconWeChat(iconC, iconBG))
                case "哔哩哔哩": b.setIcon(iconBili(iconC))
                default: b.setIcon(iconGitHub(iconC))
                }
            }
            b.onClick = { [weak self] s in self?.handleIcon(s) }
            root.addSubview(b)
            specs.append(AnimSpec(layer: b.layer!, delay: 0.9 + Double(i) * 0.08, duration: 0.45, dy: 10))
        }

        // 求职中(绿点脉冲 + 文字)
        let seekWrap = NSView(frame: NSRect(x: 440, y: 241, width: 200, height: 20))
        seekWrap.wantsLayer = true
        root.addSubview(seekWrap)

        let pulse = CAShapeLayer()
        pulse.path = NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: 10, height: 10)).cgPath
        pulse.fillColor = nil
        pulse.strokeColor = C_GREEN.cgColor
        pulse.lineWidth = 1.5
        pulse.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        pulse.position = CGPoint(x: 5, y: 10)
        pulse.bounds = NSRect(x: 0, y: 0, width: 10, height: 10)
        seekWrap.layer?.addSublayer(pulse)
        pulseLayer = pulse

        let dot = CALayer()
        dot.frame = NSRect(x: 0, y: 5, width: 10, height: 10)
        dot.cornerRadius = 5
        dot.backgroundColor = C_GREEN.cgColor
        seekWrap.layer?.addSublayer(dot)

        let seek = placeLeft(edgeLabel("求职中", font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                       fill: NSColor.white, edge: NSColor.black, edgeW: 3.5, align: .left),
                             x: 16, cy: 10)
        seekWrap.addSubview(seek)
        specs.append(AnimSpec(layer: seekWrap.layer!, delay: 1.4, duration: 0.5, dy: 8))

        let roles = placeLeft(edgeLabel("FDE / LLM Tuning / Algorithm Engineer",
                                        font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                                        fill: NSColor.white, edge: NSColor.black, edgeW: 3.5, align: .left),
                              x: 440, cy: 219)
        root.addSubview(roles)
        specs.append(AnimSpec(layer: roles.layer!, delay: 1.55, duration: 0.5, dy: 8))

        let note = placeLeft(edgeLabel(" ", font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                       fill: NSColor.white, edge: NSColor.black, edgeW: 3.5, align: .left),
                             x: 440, cy: 190)
        note.layer?.opacity = 0
        root.addSubview(note)
        noteHost = note

        // ---- 底部:描述 + 进度条 + 阶段 ----
        let desc = placeCenter(edgeLabel(DESC_TEXT,
                                         font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                                         fill: NSColor.white, edge: NSColor.black, edgeW: 3.5),
                               cx: 400, cy: 76)
        root.addSubview(desc)
        specs.append(AnimSpec(layer: desc.layer!, delay: 0.3, duration: 0.5))

        let track = CALayer()
        track.frame = NSRect(x: 260, y: 42, width: 280, height: 7)
        track.cornerRadius = 3.5
        track.backgroundColor = NSColor.white.withAlphaComponent(0.30).cgColor
        track.borderColor = NSColor.black.withAlphaComponent(0.15).cgColor
        track.borderWidth = 1
        root.layer?.addSublayer(track)

        let fill = CAGradientLayer()
        fill.frame = NSRect(x: 260, y: 42, width: 0, height: 7)
        fill.cornerRadius = 3.5
        fill.colors = [NSColor(calibratedRed: 0.36, green: 0.58, blue: 0.98, alpha: 1).cgColor,
                       NSColor(calibratedRed: 0.28, green: 0.50, blue: 0.95, alpha: 1).cgColor]
        root.layer?.addSublayer(fill)
        fillLayer = fill

        let phase = placeCenter(edgeLabel(PHASES[0], font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                                          fill: NSColor.white, edge: NSColor.black, edgeW: 3.5),
                                cx: 400, cy: 23)
        root.addSubview(phase)
        phaseHost = phase

        let hint = placeRight(edgeLabel("R 重播 · Esc 退出 · 可拖动", font: NSFont.systemFont(ofSize: 11),
                                        fill: NSColor.white.withAlphaComponent(0.85),
                                        edge: NSColor.black, edgeW: 2.5),
                              rightX: 790, cy: 22)
        root.addSubview(hint)

        win.makeKeyAndOrderFront(nil)
    }

    private func handleIcon(_ site: String) {
        let now = -start.timeIntervalSinceNow
        switch site {
        case "邮件":
            openMailCompose()
            setHostText(noteHost, "已唤起「邮件」新建 → \(MAIL_TO)")
        case "GitHub":
            NSWorkspace.shared.open(URL(string: GITHUB_URL)!)
            setHostText(noteHost, "已在默认浏览器打开 → \(GITHUB_URL)")
        case "哔哩哔哩":
            NSWorkspace.shared.open(URL(string: BILI_URL)!)
            setHostText(noteHost, "已在默认浏览器打开 → \(BILI_URL)")
        default: // 微信
            toggleQRWindow()
            setHostText(noteHost, "已弹出微信二维码浮窗(再点一次关闭)")
        }
        noteAt = now
    }

    /// 显式让「邮件」App 打开 mailto 参数:
    /// 不走系统默认 handler(本机默认是 Edge,会弹浏览器),也不用 AppleScript(会触发
    /// 「想控制其他 App」授权弹窗)——只是带参数启动邮件 App,零权限弹窗。
    private func openMailCompose() {
        guard let mailto = URL(string: "mailto:\(MAIL_TO)") else { return }
        let conf = NSWorkspace.OpenConfiguration()
        conf.activates = true
        NSWorkspace.shared.open([mailto],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Mail.app"),
                                configuration: conf,
                                completionHandler: nil)
    }

    /// 微信二维码浮窗:独立窗口,不阻塞主窗口动画(该运行运行);点击微信按钮切换显示/关闭
    private func toggleQRWindow() {
        if let w = qrWindow, w.isVisible {
            w.orderOut(nil)
            return
        }
        if qrWindow == nil {
            guard let img = NSImage(contentsOfFile: WECHAT_QR_PATH) else {
                setHostText(noteHost, "二维码图片缺失: \(WECHAT_QR_PATH)")
                return
            }
            let w = 300.0
            let h = w * img.size.height / img.size.width
            let qr = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
            qr.title = "微信扫码加好友"
            qr.level = .floating
            qr.isMovableByWindowBackground = true
            // 关键修复:默认 isReleasedWhenClosed=true 时,点浮窗关闭按钮会让 AppKit
            // 绕过 Swift ARC 多 release 一次 → qrWindow 字段变悬垂指针 → 下次点击 retain 崩溃(SIGSEGV)。
            qr.isReleasedWhenClosed = false
            qr.delegate = self
            let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            iv.image = img
            iv.imageScaling = .scaleProportionallyUpOrDown
            qr.contentView = iv
            qrWindow = qr
        }
        if let main = window {
            let mf = main.frame
            qrWindow?.setFrameOrigin(NSPoint(x: mf.maxX + 24, y: mf.midY - 180))
        }
        qrWindow?.orderFront(nil)
    }

    /// 点浮窗标题栏「×」关闭 → 同步把 Swift 引用置 nil,下次点微信按钮重建浮窗。
    func windowWillClose(_ notification: Notification) {
        if (notification.object as? NSWindow) === qrWindow { qrWindow = nil }
    }

    /// 替换双层 label 容器内所有 NSTextField 的文字,保留原属性(白边/颜色不变)。
    private func setHostText(_ host: NSView, _ text: String) {
        for case let l as NSTextField in host.subviews {
            let ms = NSMutableAttributedString(attributedString: l.attributedStringValue)
            ms.mutableString.setString(text)
            l.attributedStringValue = ms
        }
    }

    // MARK: 重播

    func restart() {
        start = Date()
        phaseIdx = -1
        phaseSwitchAt = 0
        noteAt = -99
        for s in specs { s.reset() }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        fillLayer.frame = NSRect(x: 260, y: 42, width: 0, height: 7)
        CATransaction.commit()
        setHostText(phaseHost, PHASES[0])
        phaseHost.layer?.opacity = 1
        setHostText(noteHost, " ")
        noteHost.layer?.opacity = 0
    }

    // MARK: 每帧驱动(0.05s tick,纯时间插值)

    func tick() {
        let e = -start.timeIntervalSinceNow
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for s in specs { s.apply(e) }

        // 呼吸:分割线 / 头像环(2.6s 循环)
        let b = 0.5 + 0.5 * cos(2 * Double.pi * e / 2.6)
        dividerLayer.opacity = Float(0.5 + 0.5 * b)
        ringLayer.opacity = Float(0.5 + 0.5 * b)

        // 绿点脉冲:外圈扩散(1.8s 循环)
        let ph = e.truncatingRemainder(dividingBy: 1.8) / 1.8
        pulseLayer.opacity = Float(0.45 * (1 - ph))
        let sc = 1 + 1.3 * CGFloat(ph)
        pulseLayer.transform = CATransform3DMakeScale(sc, sc, 1)

        // 进度条(走完停住,不淡出)
        let p = min(1, e / DUR)
        fillLayer.frame = NSRect(x: 260, y: 42, width: 280 * CGFloat(p), height: 7)

        // 集成版收场:走完定格 0.6s 自动关窗交给宿主(demo 的"停在最终画面"是独立形态专属)
        if e >= DUR + 0.6 { finish() }

        // 阶段文字切换
        let idx = p < 0.35 ? 0 : (p < 0.8 ? 1 : 2)
        if idx != phaseIdx {
            phaseIdx = idx
            setHostText(phaseHost, PHASES[idx])
            phaseSwitchAt = e
        }
        phaseHost.layer?.opacity = Float(min(1, (e - phaseSwitchAt) / 0.2))

        // 点击提示淡入淡出
        let dt = e - noteAt
        if dt >= 0 {
            let o: Double = dt < 0.25 ? dt / 0.25 : (dt < 2.4 ? 1 : max(0, 1 - (dt - 2.4) / 0.25))
            noteHost.layer?.opacity = Float(o)
        }

        CATransaction.commit()
    }
}
