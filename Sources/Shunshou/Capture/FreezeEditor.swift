import AppKit
import SwiftUI
import Combine

// 定住编辑器（Snipaste 式手感）：框选完成后截图定住在原位，标注直接画在图上。
// 全程不弹独立窗口——一个全屏 screenSaver 层的 panel：
//   暗化背景 + 冻结位图贴在选区位置 + 标注画布 + 选区下方浮动工具条
// Enter = 复制到剪贴板并退出；Esc = 取消；另存为按钮 = 先收遮罩再弹存储面板
// 键盘走 NSEvent local monitor（borderless panel 里 SwiftUI keyboardShortcut 不可靠）

enum FreezeResult {
    case canceled
    case copied(NSImage)
    case save(NSImage)
    case pinned(NSImage)          // 贴图：整图钉屏，编辑会话结束
    case scrollShot               // 长截图：收编辑器，ScrollShotManager 从活屏重新开滚
}

// 文字草稿（独立 struct 便于 @Published 与 Equatable 变化检测）
struct TextDraft: Equatable {
    var point: CGPoint
    var value: String
}

// 编辑状态提到 class：键监听器（controller 层）与 SwiftUI 视图共享
@MainActor
final class FreezeSession: ObservableObject {
    @Published var tool: AnnoTool = .rect
    @Published var color = AnnoColor.all[0]
    @Published var width: CGFloat = 4
    @Published var annotations: [Annotation] = []
    @Published var drawing: Annotation?
    @Published var textDraft: TextDraft?
    @Published var ocrLines: [OcrLine]?      // OCR 结果卡片（nil=未开）
    @Published var ocrRunning = false

    let shot: NSImage
    var onResult: ((FreezeResult) -> Void)?

    init(shot: NSImage) {
        self.shot = shot
    }

    func enterPressed() {
        if ocrLines != nil { ocrLines = nil; return }   // 结果卡片开着：回车=关卡片
        if textDraft != nil {                       // 输入中回车 = 确认文字（不结束截图）
            commitText()
            return
        }
        onResult?(.copied(AnnotationRenderer.composite(base: shot, annotations: annotations)))
    }

    func escPressed() {
        if ocrLines != nil { ocrLines = nil; return }   // 结果卡片开着：先关卡片
        if ocrRunning { return }                        // 识别中不放行取消会话
        if textDraft != nil { textDraft = nil }     // 先撤文字草稿
        else { onResult?(.canceled) }
    }

    // 提字：识别底图（标注是覆盖层，进识别反而干扰文本）
    func startOcr() {
        guard !ocrRunning else { return }
        ocrRunning = true
        Task {
            let lines = await OcrService.recognize(image: shot)
            ocrRunning = false
            ocrLines = lines
        }
    }

    func commitText() {
        guard let t = textDraft, !t.value.isEmpty else { textDraft = nil; return }
        annotations.append(Annotation(tool: .text, color: color.ns, width: width,
                                      start: t.point, end: t.point, text: t.value))
        textDraft = nil
    }

    func composed() -> NSImage {
        AnnotationRenderer.composite(base: shot, annotations: annotations)
    }
}

@MainActor
final class FreezeEditor {
    static let shared = FreezeEditor()
    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var session: FreezeSession?
    private var currentAppKitRect: NSRect = .zero   // 贴图回原位要用（handle 阶段选区参数已不在）

    // 文字输入 = SwiftUI TextField（画布层内放置，位置与画布同一套数学）。
    // 当年 FocusState 失灵的总根因是窗口 canBecomeKey=false（已由 KeyablePanel 修复），
    // 窗口现在是 key window，SwiftUI 焦点可靠，不再需要 AppKit 原生输入框管道

    var isVisible: Bool { panel?.isVisible == true }

    // ── 调试日志：NSLog 在本机查不到，写文件是可靠观测通道 ──
    static let dbgPath = "/tmp/shunshou-debug.log"
    private func dbg(_ s: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        let line = "[\(df.string(from: Date()))] \(s)\n"
        if let fh = FileHandle(forWritingAtPath: Self.dbgPath) {
            defer { try? fh.close() }
            fh.seekToEndOfFile()
            fh.write(line.data(using: .utf8) ?? Data())
        } else {
            try? line.write(toFile: Self.dbgPath, atomically: true, encoding: .utf8)
        }
    }

    func show(shot: NSImage, appKitRect: NSRect) {
        // 每次会话日志从头记（截断旧内容，避免混淆）
        try? "=== 截图编辑会话 ===\n".write(toFile: Self.dbgPath, atomically: true, encoding: .utf8)
        // 编辑器面板跟随截图所在屏（不是键盘焦点屏）：副屏截图弹主屏+高亮错位是
        // 多屏排查实锤（20261121）。选区换算成"所在屏本地、左上原点"坐标。
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(appKitRect) }) ?? NSScreen.main else { return }
        currentAppKitRect = appKitRect
        let sel = CGRect(x: appKitRect.minX - screen.frame.minX,
                         y: screen.frame.maxY - appKitRect.maxY,
                         width: appKitRect.width, height: appKitRect.height)

        // 马赛克"颜料"：底图像素化缓存
        AnnotationRenderer.pixCache = AnnotationRenderer.pixelatedBase(shot)

        let sess = FreezeSession(shot: shot)
        sess.onResult = { [weak self] r in self?.handle(r) }
        session = sess

        let p = KeyablePanel(contentRect: screen.frame,
                             styleMask: [.borderless],          // 不用 nonactivating：它断掉键盘焦点循环
                             backing: .buffered, defer: false)
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let hosting = NSHostingView(rootView: FreezeEditView(
            session: sess, sel: sel,
            screenW: screen.frame.width, screenH: screen.frame.height))
        p.contentView = hosting
        p.initialFirstResponder = hosting                   // 键盘焦点从 hosting view 起步
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        dbg("会话开始 sel=\(sel) keyWindow是否本面板=\(NSApp.keyWindow === p) firstResponder=\(String(describing: p.firstResponder))")

        // 键盘：Enter 复制 / Esc 取消（panel 在屏时拦下，其余放行）
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.panel?.isVisible == true else { return e }
            // 文字编辑中（field editor 是 first responder）：
            //   回车放行 → SwiftUI onSubmit 提交；IME 组合中的回车由 field editor 先上屏注音
            //   Esc：组合中放行（撤注音），否则吃掉（撤草稿）
            if self.session?.textDraft != nil, let fe = self.panel?.firstResponder as? NSTextView {
                if e.keyCode == 36 { return e }
                if e.keyCode == 53, fe.hasMarkedText() { return e }
            }
            switch e.keyCode {
            case 36: self.session?.enterPressed(); return nil   // Return
            case 53: self.session?.escPressed(); return nil     // Esc
            default: return e
            }
        }
    }

    private func handle(_ r: FreezeResult) {
        let p = panel
        panel = nil
        p?.orderOut(nil)          // 另存为之前必须先收遮罩（screenSaver 层会盖住存储面板）
        if let m = keyMonitor { NSEvent.removeMonitor(m); keyMonitor = nil }
        session = nil
        AnnotationRenderer.pixCache = nil
        switch r {
        case .canceled:
            break
        case .copied(let img):
            let pb = NSPasteboard.general
            pb.clearContents()
            if let data = AnnotationRenderer.pngData(img) { pb.setData(data, forType: .png) }
            pb.writeObjects([img])
            SoundFX.play("Hero")   // 截图复制成功
        case .pinned(let img):
            PinManager.shared.pin(image: img, at: currentAppKitRect)
        case .scrollShot:
            Task { await ScrollShotManager.shared.start(appKitRect: currentAppKitRect) }
        case .save(let img):
            NSApp.activate(ignoringOtherApps: true)
            let sp = NSSavePanel()
            sp.allowedContentTypes = [.png]
            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd-HHmmss"
            sp.nameFieldStringValue = "顺手截图-\(df.string(from: Date())).png"
            sp.begin { resp in
                guard resp == .OK, let url = sp.url else { return }
                // 写盘失败有声反馈（阶段6）：try? 静默失败 = 用户以为存好了其实没有
                if let data = AnnotationRenderer.pngData(img),
                   (try? data.write(to: url, options: .atomic)) != nil {
                    SoundFX.play("Glass")   // 截图另存完成
                } else {
                    SoundFX.play("Basso")
                    Log.e("截图另存失败：\(url.path)（磁盘满/权限？）")
                }
            }
        }
    }
}

// MARK: - 全屏编辑视图

struct FreezeEditView: View {
    @ObservedObject var session: FreezeSession
    let sel: CGRect                 // 选区（view 坐标，= 图像点数空间，1:1）
    let screenW: CGFloat
    let screenH: CGFloat

    @FocusState private var textFocused: Bool

    var body: some View {
        ZStack {
            Rectangle().fill(Color.black.opacity(0.30))
                .frame(width: screenW, height: screenH)
                .position(x: screenW / 2, y: screenH / 2)

            // 冻结位图定住在选区位置
            Image(nsImage: session.shot).resizable().interpolation(.high)
                .frame(width: sel.width, height: sel.height)
                .position(x: sel.midX, y: sel.midY)
                .shadow(color: .black.opacity(0.35), radius: 6)

            // 标注画布（叠在图上，坐标 = 图像点数空间）
            // 注意：textDraft 编辑中的字由透明输入框自己显示，这里不重复画（防双影）
            Canvas { ctx, _ in
                for a in session.annotations { AnnotationRenderer.draw(a, in: ctx) }
                if let d = session.drawing { AnnotationRenderer.draw(d, in: ctx) }
            }
            .frame(width: sel.width, height: sel.height)
            .position(x: sel.midX, y: sel.midY)
            .contentShape(Rectangle())
            .gesture(dragGesture)

            // 文字输入框：透明无框，与画布同一套放置数学（文字左上 = 落点）。
            // 字号颜色跟随当前档位，所见即所得；窗口已是 key window，FocusState 可靠
            if let t = session.textDraft {
                TextField("输入文字，回车确认", text: Binding(
                    get: { session.textDraft?.value ?? "" },
                    set: { session.textDraft?.value = $0 }))
                    .textFieldStyle(.plain)
                    .font(.system(size: AnnotationRenderer.font(for: session.width), weight: .semibold))
                    .foregroundColor(Color(nsColor: session.color.ns))
                    .frame(width: 320, height: AnnotationRenderer.font(for: session.width) + 10)
                    .position(x: sel.minX + t.point.x + 160,
                              y: sel.minY + t.point.y + (AnnotationRenderer.font(for: session.width) + 10) / 2 + 1)
                    .focused($textFocused)
                    .onSubmit { session.commitText() }
            }

            toolbar
                .position(x: toolbarX, y: toolbarY)

            // 选区右上角图钉：一键贴图（钉屏）
            pinButton
                .position(x: sel.maxX, y: sel.minY)

            // OCR 结果卡片（屏幕居中，共享组件：⌥S 独立提字浮窗同款）；识别完自动原文+译文对照
            if session.ocrRunning || session.ocrLines != nil {
                OcrCardView(lines: session.ocrLines, running: session.ocrRunning,
                            onClose: { session.ocrLines = nil },
                            autoTranslate: true)
                    .position(x: screenW / 2, y: screenH / 2)
            }
        }
        .frame(width: screenW, height: screenH)
        // 聚焦双保险：草稿出现（nil → 非 nil 的变化外层能看见）后下一帧聚焦
        .onChange(of: session.textDraft) { d in
            if d != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { textFocused = true }
            } else {
                textFocused = false
            }
        }
    }

    // ── 手势 ──
    // 关键坑：.position() 把手势容器撑成全屏，g.location 是全屏坐标（y 向下），
    // 必须减去画布在容器中的原点才是图像坐标——不然画笔落点 = 光标 + 选区原点（漂移）
    private func canvasPoint(_ loc: CGPoint) -> CGPoint {
        CGPoint(x: loc.x - sel.minX, y: loc.y - sel.minY)
    }

    // 文字拖动挪位：text 工具下点中已有文字（命中框含容差）= 平移它；点空白 = 新建草稿
    @State private var movingTextIndex: Int?
    @State private var movingOrigin: CGPoint = .zero

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { g in
                let p = canvasPoint(g.location)               // 图像点数空间
                if session.tool == .text {
                    if let idx = movingTextIndex {
                        // 拖动中：平移该文字（start/end 同步，渲染只用 start）
                        if session.annotations.indices.contains(idx) {
                            let dx = p.x - movingOrigin.x, dy = p.y - movingOrigin.y
                            session.annotations[idx].start.x += dx
                            session.annotations[idx].start.y += dy
                            session.annotations[idx].end = session.annotations[idx].start
                        }
                        movingOrigin = p
                    } else if session.textDraft == nil {
                        if let idx = session.annotations.lastIndex(where: {
                            $0.tool == .text && AnnotationRenderer.textBBox($0).contains(p)
                        }) {
                            movingTextIndex = idx
                            movingOrigin = p
                        } else {
                            session.textDraft = TextDraft(point: p, value: "")
                        }
                    }
                    return
                }
                if session.drawing == nil {
                    session.drawing = Annotation(tool: session.tool, color: session.color.ns,
                                                 width: session.width, start: p, end: p, points: [p])
                } else {
                    session.drawing?.end = p
                    session.drawing?.points.append(p)
                }
            }
            .onEnded { g in
                if movingTextIndex != nil {
                    movingTextIndex = nil
                    return
                }
                let p = canvasPoint(g.location)
                guard var d = session.drawing else { return }
                d.end = p
                d.points.append(p)
                let zero = abs(p.x - d.start.x) < 2 && abs(p.y - d.start.y) < 2
                session.drawing = nil
                if !zero { session.annotations.append(d) }
            }
    }

    // ── 工具条定位：选区下方 96px，贴底放上方，横向夹进屏 ──
    private var toolbarY: CGFloat {
        let below = sel.maxY + 96
        if below + 60 > screenH { return max(60, sel.minY - 96) }
        return below
    }
    private var toolbarX: CGFloat {
        min(max(sel.midX, 260), screenW - 260)
    }

    // ── 右上角图钉：整图（含标注）钉屏，编辑会话结束 ──
    @State private var pinHover = false
    private var pinButton: some View {
        Button {
            session.onResult?(.pinned(session.composed()))
        } label: {
            Image(systemName: "pin.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(pinHover ? 1 : 0.85))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.black.opacity(pinHover ? 0.8 : 0.55)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .onHover { h in
            pinHover = h
            if h { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
    }

    // ── 工具条（加大版：按钮 32×30、色点 18、间距 12）──
    private var toolbar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 14) {
                HStack(spacing: 3) {
                    ForEach(AnnoTool.allCases, id: \.rawValue) { t in
                        Button {
                            session.tool = t; session.textDraft = nil
                        } label: {
                            AnnoTool.iconView(t)
                                .frame(width: 32, height: 30)
                                .background(RoundedRectangle(cornerRadius: 6)
                                    .fill(session.tool == t ? Color.accentColor.opacity(0.28) : .clear))
                                .foregroundStyle(session.tool == t ? Color.accentColor : .white.opacity(0.85))
                        }.buttonStyle(.plain)
                    }
                }
                Divider().frame(height: 22).opacity(0.4)
                HStack(spacing: 8) {
                    ForEach(AnnoColor.all) { c in
                        Circle().fill(Color(nsColor: c.ns))
                            .frame(width: 18, height: 18)
                            .overlay(Circle().strokeBorder(
                                session.color.id == c.id ? Color.white : Color.clear, lineWidth: 2))
                            .onTapGesture { session.color = c }
                            .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
                    }
                }
                Divider().frame(height: 22).opacity(0.4)
                HStack(spacing: 6) {
                    ForEach([3.0, 4.0, 7.0], id: \.self) { w in
                        Button {
                            session.width = w; session.textDraft = nil
                        } label: {
                            Circle().fill(Color.white.opacity(0.85))
                                .frame(width: w + 4, height: w + 4)
                                .frame(width: 26, height: 26)
                                .background(RoundedRectangle(cornerRadius: 5)
                                    .fill(session.width == w ? Color.white.opacity(0.2) : .clear))
                        }.buttonStyle(.plain)
                    }
                }
            }
            HStack(spacing: 12) {
                Button {
                    if !session.annotations.isEmpty { session.annotations.removeLast() }
                } label: {
                    Label("撤销", systemImage: "arrow.uturn.backward").font(.system(size: 12))
                }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                    .disabled(session.annotations.isEmpty)
                Text("\(session.annotations.count) 条").font(.system(size: 11)).foregroundStyle(.white.opacity(0.45))
                Divider().frame(height: 16).opacity(0.4)
                Button {
                    session.startOcr()
                } label: {
                    Label(session.ocrRunning ? "识别中…" : "提字", systemImage: "doc.text.viewfinder")
                        .font(.system(size: 12))
                }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                    .disabled(session.ocrRunning)
                Button {
                    session.onResult?(.scrollShot)
                } label: {
                    Label("滚动截图", systemImage: "arrow.down.square").font(.system(size: 12))
                }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                Spacer()
                Button("关闭") { session.escPressed() }.buttonStyle(.plain)
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.85))
                Button {
                    session.onResult?(.copied(session.composed()))
                } label: {
                    Label("复制 ⏎", systemImage: "doc.on.doc").font(.system(size: 12, weight: .medium))
                }.buttonStyle(.bordered).controlSize(.regular)
                Button {
                    session.onResult?(.save(session.composed()))
                } label: {
                    Label("另存为", systemImage: "square.and.arrow.down").font(.system(size: 12, weight: .medium))
                }.buttonStyle(.borderedProminent).controlSize(.regular)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(width: 520)
        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 2)
        .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}
