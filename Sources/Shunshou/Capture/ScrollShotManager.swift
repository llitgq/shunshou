import AppKit
import SwiftUI
import ScreenCaptureKit

// 长截图（滚动截图）会话管理器。
// 入口：⌥A 框选 → 定住编辑工具条「滚动截图」按钮（FreezeResult.scrollShot）。
// 交接文档坑4定案：SCK 按 sourceRect 裁小区域时输出尺寸不可控（上轮帧帧 mismatched 的根源），
//   所以本类截【整个 display】→ 按实际输出宽/显示点宽反推 scale → 本地 CGImage.cropping 裁选区。
//   display 与 SCContentFilter 在 begin 时缓存一次（每帧枚举 SCShareableContent 又贵又多变）。
// 坑1定案：自动滚 = line 单位滚轮事件 post 到 .cgSessionEventTap（1 行≈40pt），注入前先 warp 光标；
//   listenOnly tap 收不到合成事件 → 自动滚不会误触发手动静止计时（特性不是 bug）。
// 交互：手动滚=用户滚滚轮静止 0.25s 截稳定帧；自动滚=匀速注入滚到底自动停；
//   回车=复制剪贴板，「另存为」按钮=存 PNG，Esc=取消。
// 观测：NSLog 通道在本机查不到（坑），每帧走 dbg 文件 /tmp/shunshou-debug.log。

@MainActor
final class ScrollShotManager: ObservableObject {
    static let shared = ScrollShotManager()
    private init() {}

    @Published private(set) var isActive = false
    @Published private(set) var autoRunning = false
    @Published private(set) var status = ""
    @Published private(set) var preview: NSImage?      // 累积长图缩略（点尺寸按面板宽缩放）
    @Published private(set) var frameCount = 0
    @Published private(set) var totalPx = 0

    private enum Mode { case manual, auto }
    private var mode: Mode = .manual

    private var stitcher = Stitcher()
    private var appKitRect: NSRect = .zero             // 选区（AppKit 全局，左下原点）
    private var selCG: CGRect = .zero                  // 选区（CG 全局，左上原点）

    // 坑4定案：begin 一次性缓存
    private var scDisplay: SCDisplay?
    private var scFilter: SCContentFilter?

    private var overlayPanel: NSPanel?
    private var thumbPanel: NSPanel?
    private var scrollTap: ScrollTap?
    private var monitors: [Any] = []
    private var pendingCapture: DispatchWorkItem?
    private var autoTask: Task<Void, Never>?
    private var savedCursor: CGPoint?
    private var consecutiveNoMatch = 0
    private var autoBottomHit = false
    private var autoLines = 7                         // 自动滚当前步长（行/步），没接上自动减半
    private var debugMode = false                      // --scrolltest 自测入口置位

    // ── 调试日志：统一走 dbg 文件（NSLog 通道盲区，交接文档坑）──
    private func dbg(_ s: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(df.string(from: Date()))] [scroll] \(s)\n"
        if let fh = FileHandle(forWritingAtPath: FreezeEditor.dbgPath) {
            defer { try? fh.close() }
            fh.seekToEndOfFile()
            fh.write(line.data(using: .utf8) ?? Data())
        } else {
            try? line.write(toFile: FreezeEditor.dbgPath, atomically: true, encoding: .utf8)
        }
    }

    // MARK: - 会话开始（定住编辑「滚动截图」按钮 / --scrolltest 自测）

    func start(appKitRect: NSRect) async {
        guard !isActive else { return }
        isActive = true
        mode = .manual
        stitcher = Stitcher()
        preview = nil
        frameCount = 0
        totalPx = 0
        consecutiveNoMatch = 0
        autoBottomHit = false
        self.appKitRect = appKitRect
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        selCG = CGRect(x: appKitRect.minX, y: primaryH - appKitRect.maxY,
                       width: appKitRect.width, height: appKitRect.height)
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(appKitRect) }) ?? NSScreen.main else {
            isActive = false
            return
        }

        // ① 选区框层：整体点击穿透（ignoresMouseEvents），滚轮/点击都落到下面的目标窗口。
        //    边框画在选区外扩 2px（自家窗口已从截屏 filter 排除，双保险内容零污染）
        let ov = KeyablePanel(contentRect: screen.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        ov.level = .screenSaver
        ov.isOpaque = false
        ov.backgroundColor = .clear
        ov.ignoresMouseEvents = true
        ov.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // 选区框层视图坐标：AppKit NSView 是左下原点 y 向上（初版错套 SwiftUI y 向下公式，
        // 边框画成上下镜像——用户实测"框的位置和最初选中的不一样"的根因）
        let selView = CGRect(x: appKitRect.minX - screen.frame.minX,
                             y: appKitRect.minY - screen.frame.minY,
                             width: appKitRect.width, height: appKitRect.height)
        ov.contentView = ScrollBorderView(selRect: selView)
        overlayPanel = ov
        ov.orderFront(nil)

        // ② 右侧实时缩略图面板（右侧放不下→左侧→选区下方；高度夹进屏）
        let panelW: CGFloat = 300
        let previewH = min(300, max(150, screen.frame.height * 0.32))
        let contentH = previewH + 176
        let panelH = min(contentH, screen.frame.height - 32)
        let scr = screen.frame
        var px = appKitRect.maxX + 16
        if px + panelW > scr.maxX - 8 {
            px = appKitRect.minX - 16 - panelW
            if px < scr.minX + 8 { px = min(max(appKitRect.midX - panelW / 2, scr.minX + 8), scr.maxX - panelW - 8) }
        }
        var py = min(max(appKitRect.midY - panelH / 2, scr.minY + 8), scr.maxY - panelH - 8)
        let tp = KeyablePanel(contentRect: CGRect(x: px, y: py, width: panelW, height: panelH),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        tp.level = .screenSaver
        tp.isOpaque = false
        tp.backgroundColor = .clear
        tp.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        tp.contentView = NSHostingView(rootView: ScrollShotPanelView(mgr: self, previewH: previewH))
        thumbPanel = tp
        NSApp.activate(ignoringOtherApps: true)
        tp.makeKeyAndOrderFront(nil)

        // ③ 键盘交付：回车=复制，Esc=取消（local 管 app 活跃时；global 管失焦时，
        //    global monitor 只收其他 app 的事件，与本 app 活跃时互斥，不会双发）
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isActive else { return e }
            switch e.keyCode {
            case 36: self.copyOut(); return nil
            case 53: self.cancelSession(); return nil
            default: return e
            }
        })
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.isActive else { return }
            switch e.keyCode {
            case 36: self.copyOut()
            case 53: self.cancelSession()
            default: break
            }
        })

        dbg("=== 会话开始 sel(appKit)=\(appKitRect) sel(CG)=\(selCG) 屏=\(screen.frame) ===")
        status = "准备中…"

        // ④ 坑4定案：缓存 display + filter（排除自家两个窗口），之后每帧不再枚举 SCShareableContent
        do {
            try? await Task.sleep(nanoseconds: 150_000_000)   // 等面板合成上屏，SC 才枚举得到
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.frame.intersects(selCG) })
                    ?? content.displays.first else {
                status = "找不到显示器"
                dbg("无可用 SCDisplay")
                endSession()
                return
            }
            let mine = Set([UInt32(ov.windowNumber), UInt32(tp.windowNumber)])
            let exclude = content.windows.filter { mine.contains($0.windowID) }
            scDisplay = display
            scFilter = SCContentFilter(display: display, excludingWindows: exclude)
            dbg("display=\(display.frame) 排除自家窗口=\(exclude.map { $0.windowID })")
        } catch {
            status = "SCShareableContent 失败"
            dbg("枚举失败：\(error)")
            endSession()
            return
        }

        // ⑤ 首帧：等定住编辑遮罩合成彻底消失再截（避免遮罩入镜污染首帧）
        try? await Task.sleep(nanoseconds: 250_000_000)
        await captureAndStitch(reason: "首帧")
        if !isActive { return }   // 上一步失败已收会话

        // ⑥ 手动滚监听
        let tap = ScrollTap(onScroll: { [weak self] in self?.onUserScroll() })
        tap.start()
        scrollTap = tap
        status = "滚滚轮开始拼接，或点「自动滚」"
    }

    // MARK: - 截帧（坑4定案：全屏截 → 实际输出反推 scale → 本地裁剪）

    private func captureFrame() async -> CGImage? {
        guard let display = scDisplay, let filter = scFilter else { return nil }
        let cfg = SCStreamConfiguration()
        cfg.sourceRect = CGRect(origin: .zero, size: display.frame.size)   // 整个 display
        cfg.width = Int(display.frame.width)
        cfg.height = Int(display.frame.height)
        cfg.showsCursor = false
        cfg.captureResolution = .best
        guard let full = try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                     configuration: cfg) else { return nil }
        let scale = Double(full.width) / display.frame.width
        guard scale > 0.01 else { return nil }
        let px = CGRect(x: (selCG.minX - display.frame.minX) * scale,
                        y: (selCG.minY - display.frame.minY) * scale,
                        width: selCG.width * scale,
                        height: selCG.height * scale).integral
        guard px.width >= 2, px.height >= 2,
              px.minX >= 0, px.minY >= 0,
              px.maxX <= CGFloat(full.width), px.maxY <= CGFloat(full.height) else {
            dbg("裁剪越界 px=\(px) 输出=\(full.width)×\(full.height)")
            return nil
        }
        return full.cropping(to: px)
    }

    private func captureAndStitch(reason: String) async {
        guard isActive, autoTask == nil || reason != "手动" else { return }
        guard let frame = await captureFrame() else {
            status = "截屏失败（权限/显示器异常）"
            dbg("捕获失败 reason=\(reason)")
            return
        }
        let t0 = Date()
        let outcome = stitcher.push(frame)
        let ms = Int(-t0.timeIntervalSinceNow * 1000)
        dbg("帧[\(reason)] \(frame.width)×\(frame.height) → \(outcome) 拼接耗时\(ms)ms")
        handleOutcome(outcome)
    }

    private func handleOutcome(_ o: Stitcher.Outcome) {
        switch o {
        case .firstFrame:
            frameCount = 1
            totalPx = stitcher.fullImage?.height ?? 0
            refreshPreview()
            status = "首帧就绪"
        case .appended(let added):
            frameCount += 1
            consecutiveNoMatch = 0
            totalPx = stitcher.fullImage?.height ?? 0
            refreshPreview()
            status = "已拼 \(frameCount) 帧 · 新增 \(added)px"
        case .noProgress:
            status = "滚动量太小，多滚一点"
        case .duplicate:
            if mode == .auto {
                autoBottomHit = true
                status = "已到底"
                if debugMode { finishDebug() }
            } else {
                status = "没检测到滚动（可能已在底部）"
            }
        case .noMatch(let why):
            if mode == .auto && autoLines > 1 {
                // 文件夹类视图对滚轮事件响应大（一步跳很远越过重叠上限）→ 步长减半自适应
                autoLines = max(1, autoLines / 2)
                consecutiveNoMatch = 0
                status = "步长太大没接上，自动减半到 \(autoLines) 行重试"
                dbg("自动滚步长减半 → \(autoLines) 行（\(why)）")
            } else {
                consecutiveNoMatch += 1
                status = "没接上（\(why)）：滚慢一点再试"
            }
        }
    }

    private func refreshPreview() {
        guard let full = stitcher.fullImage else { return }
        let w: CGFloat = 240
        let h = w * CGFloat(full.height) / CGFloat(full.width)
        preview = NSImage(cgImage: full, size: NSSize(width: w, height: h))
    }

    // MARK: - 手动滚：滚轮静止 0.25s 截稳定帧

    func switchManual() {
        if autoTask != nil {
            stopAuto(reason: "已停自动滚（可继续手动滚）")
        }
    }

    private func onUserScroll() {
        guard isActive, mode == .manual, autoTask == nil else { return }
        status = "滚动中…"
        pendingCapture?.cancel()
        let wi = DispatchWorkItem { [weak self] in
            Task { @MainActor in await self?.captureAndStitch(reason: "手动") }
        }
        pendingCapture = wi
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: wi)
    }

    // MARK: - 自动滚：line 单位注入匀速滚，到底自动停（坑1定案注入形态）

    func toggleAuto() {
        if autoTask != nil {
            stopAuto(reason: "已停自动滚（可继续手动滚）")
            return
        }
        guard isActive else { return }
        mode = .auto
        autoRunning = true
        autoBottomHit = false
        consecutiveNoMatch = 0
        savedCursor = CGEvent(source: nil)?.location
        autoLines = max(1, Int((selCG.height * 0.45 / 40).rounded()))   // 0.45 选区高/步，1 行≈40pt
        dbg("自动滚开始 lines/步=\(autoLines) 步长≈\(Int(selCG.height * 0.45))pt")
        autoTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.warpToSelection()
                self.injectScroll(lines: self.autoLines)
                try? await Task.sleep(nanoseconds: 300_000_000)
                if Task.isCancelled { break }
                await self.captureAndStitch(reason: "自动")
                if self.autoBottomHit {
                    self.stopAuto(reason: "已到底（回车复制 · 另存为存 PNG）")
                    break
                }
                if self.consecutiveNoMatch >= 2 {
                    self.stopAuto(reason: "连续没接上已停（页面跳变？可手动滚补）")
                    break
                }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
        }
    }

    private func stopAuto(reason: String) {
        autoTask?.cancel()
        autoTask = nil
        autoRunning = false
        mode = .manual
        if let c = savedCursor {
            CGWarpMouseCursorPosition(c)
            savedCursor = nil
        }
        status = reason
        dbg("自动滚停止：\(reason)")
    }

    private func warpToSelection() {
        CGWarpMouseCursorPosition(CGPoint(x: selCG.midX, y: selCG.midY))
    }

    private func injectScroll(lines: Int) {
        // 坑1定案有效形态：line 单位整数滚动，渲染逐像素稳定（pixel+continuous 已判死）
        let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                        wheel1: -Int32(lines), wheel2: 0, wheel3: 0)
        e?.post(tap: .cgSessionEventTap)
    }

    // MARK: - 交付：回车=复制；另存为=存 PNG；Esc=取消

    func copyOut() {
        guard isActive, let full = stitcher.fullImage else { return }
        let img = NSImage(cgImage: full, size: NSSize(width: appKitRect.width, height: CGFloat(full.height) / max(CGFloat(full.width) / appKitRect.width, 0.01)))
        endSession()
        let pb = NSPasteboard.general
        pb.clearContents()
        if let data = AnnotationRenderer.pngData(img) { pb.setData(data, forType: .png) }
        pb.writeObjects([img])
        SoundFX.play("Ping")   // 长截图复制成功
    }

    func cancelSession() {
        guard isActive else { return }
        endSession()
    }

    func saveAs() {
        guard isActive, let full = stitcher.fullImage else { return }
        let scale = max(CGFloat(full.width) / appKitRect.width, 0.01)
        let img = NSImage(cgImage: full, size: NSSize(width: appKitRect.width, height: CGFloat(full.height) / scale))
        endSession()
        NSApp.activate(ignoringOtherApps: true)
        let sp = NSSavePanel()
        sp.allowedContentTypes = [.png]
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        sp.nameFieldStringValue = "顺手长截图-\(df.string(from: Date())).png"
        sp.begin { resp in
            guard resp == .OK, let url = sp.url else { return }
            // 写盘失败有声反馈（阶段6）：try? 静默失败 = 用户以为存好了其实没有
            if let data = AnnotationRenderer.pngData(img),
               (try? data.write(to: url, options: .atomic)) != nil {
                SoundFX.play("Sosumi")   // 长截图另存完成
            } else {
                SoundFX.play("Basso")
                Log.e("长截图另存失败：\(url.path)（磁盘满/权限？）")
            }
        }
    }

    private func endSession() {
        guard isActive else { return }
        isActive = false
        autoRunning = false
        autoTask?.cancel()
        autoTask = nil
        if let c = savedCursor {
            CGWarpMouseCursorPosition(c)
            savedCursor = nil
        }
        scrollTap?.stop()
        scrollTap = nil
        pendingCapture?.cancel()
        pendingCapture = nil
        for m in monitors { NSEvent.removeMonitor(m) }
        monitors = []
        overlayPanel?.orderOut(nil)
        overlayPanel = nil
        thumbPanel?.orderOut(nil)
        thumbPanel = nil
        preview = nil
        dbg("会话结束")
    }

    // MARK: - 端到端自测入口（--scrolltest x y w h）
    // 自建一个可滚动文本窗口放在指定 rect，直接开会话并自动滚到底，
    // 结果长图写 /tmp/shunshou-scrolltest-result.png 后退出。不依赖用户框选（坑5：合成鼠标进不了 SwiftUI 手势）。

    static func handleDebugLaunchArgs() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--scrolltest"), args.count >= i + 5,
              let x = Double(args[i + 1]), let y = Double(args[i + 2]),
              let w = Double(args[i + 3]), let h = Double(args[i + 4]) else { return }
        let rect = NSRect(x: x, y: y, width: w, height: h)
        Task { @MainActor in
            ScrollTestWindow.make(rect: rect)
            try? await Task.sleep(nanoseconds: 400_000_000)
            ScrollShotManager.shared.debugMode = true
            await ScrollShotManager.shared.start(appKitRect: rect)
            ScrollShotManager.shared.toggleAuto()
        }
    }

    private func finishDebug() {
        guard let full = stitcher.fullImage else { dbg("自测失败：无长图"); exit(1) }
        let img = NSImage(cgImage: full, size: NSSize(width: appKitRect.width, height: CGFloat(full.height)))
        let ok = (try? AnnotationRenderer.pngData(img)?.write(to: URL(fileURLWithPath: "/tmp/shunshou-scrolltest-result.png"))) != nil
        dbg("自测结果 写图=\(ok) 总高=\(full.height)px 帧数=\(frameCount)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
    }
}

// MARK: - 选区框层视图（边框画在选区外，永不压内容像素）

private final class ScrollBorderView: NSView {
    let selRect: CGRect   // view 坐标（y 向下，原点=屏左上）
    init(selRect: CGRect) {
        self.selRect = selRect
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let outer = selRect.insetBy(dx: -2, dy: -2)
        ctx.setShadow(offset: .zero, blur: 7)
        NSColor.white.setStroke()
        let p = NSBezierPath(roundedRect: outer, xRadius: 5, yRadius: 5)
        p.lineWidth = 2
        p.stroke()
    }
}

// MARK: - 缩略图面板

struct ScrollShotPanelView: View {
    @ObservedObject var mgr: ScrollShotManager
    let previewH: CGFloat

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("滚动截图").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Text("\(mgr.frameCount) 帧 · 高 \(mgr.totalPx)px")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.55))
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if let img = mgr.preview {
                            Image(nsImage: img).resizable().interpolation(.high)
                        } else {
                            Text("…").foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .id("pv")
                }
                .frame(height: previewH)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.25)))
                .onChange(of: mgr.preview) { _ in
                    proxy.scrollTo("pv", anchor: .bottom)
                }
            }
            Text(mgr.status)
                .font(.system(size: 11))
                .foregroundStyle(.yellow.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(2)
            // 模式行：独占一行并均分，避免与交付按钮挤在一行被压缩截断
            HStack(spacing: 8) {
                modeBtn("手动滚", on: !mgr.autoRunning) { mgr.switchManual() }
                    .frame(maxWidth: .infinity)
                modeBtn(mgr.autoRunning ? "自动滚…" : "自动滚", on: mgr.autoRunning) { mgr.toggleAuto() }
                    .frame(maxWidth: .infinity)
            }
            HStack(spacing: 8) {
                Button("取消 Esc") { mgr.cancelSession() }.buttonStyle(.plain)
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity)
                Button("另存为") { mgr.saveAs() }.buttonStyle(.bordered).controlSize(.small)
                    .frame(maxWidth: .infinity)
                Button("复制 ⏎") { mgr.copyOut() }.buttonStyle(.borderedProminent).controlSize(.small)
                    .frame(maxWidth: .infinity)
            }
            Text("滚滚轮拼接 · 回车复制 · Esc 取消")
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.4))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 2)
        .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }

    private func modeBtn(_ t: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button {
            action()
        } label: {
            Text(t).font(.system(size: 12))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6)
                    .fill(on ? Color.accentColor.opacity(0.3) : Color.white.opacity(0.08)))
                .foregroundStyle(on ? Color.accentColor : .white.opacity(0.75))
        }.buttonStyle(.plain)
    }
}

// MARK: - 自测文本窗口（--scrolltest 专用）

@MainActor
private enum ScrollTestWindow {
    static func make(rect: NSRect) {
        let win = NSWindow(contentRect: rect, styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = "长截图自测"
        let sv = NSScrollView(frame: NSRect(origin: .zero, size: rect.size))
        sv.hasVerticalScroller = true
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: rect.width, height: 100))
        tv.isEditable = false
        tv.textContainer?.widthTracksTextView = true
        var s = ""
        let fillers = [
            "快速棕色狐狸跳过懒惰的狗", "暮色四合远山如黛近水含烟", "The quick brown fox jumps over the lazy dog",
            "轻舟已过万重山两岸猿声啼不住", "Pack my box with five dozen liquor jugs",
            "知人者智自知者明胜人者有力自胜者强", "How vexingly quick daft zebras jump",
        ]
        var i = 0
        while i < 120 {
            // 强差异化：段号前后夹不同 filler，长度随 i 变化，避免周期性内容坑（坑2）
            let a = fillers[i % fillers.count]
            let b = fillers[(i * 3 + 1) % fillers.count]
            let c = fillers[(i * 7 + 2) % fillers.count]
            s += "【第\(i)章】\(a)，坐标 \(i * 13 + 7)。\(b) —— 计数 \(i * i % 9973)。"
            if i % 2 == 0 { s += "\(c)，附注 \(1000 + i * 17)。" }
            if i % 5 == 0 { s += "小节 \(i)：\(b)。" }
            s += "\n\n"
            i += 1
        }
        tv.string = s
        sv.documentView = tv
        win.contentView = sv
        win.level = .floating
        win.makeKeyAndOrderFront(nil)
    }
}
