import Vision
import AppKit
import SwiftUI
import Translation   // 系统翻译框架：产品分发零依赖（无 key 无网关），语言包系统自动下载

// OCR 模块：Vision 离线识别的系统封装 + 结果卡片/浮窗。
// 设计原则：纯识别、无业务——入口（⌥S 热键/面板行/编辑器提字按钮/贴图右键）与
// 出口（复制/翻译）都是调用方的事，本模块只返回结构化行、渲染统一卡片。
// 翻译插件（Vision+Magpie）将来在调用方把 lines 拼接送网关即可。

struct OcrLine: Identifiable {
    let id = UUID()
    let text: String
    let confidence: Float
    // 几何信息（整图归一化 0~1，Vision 坐标左下原点，minY 越大越靠上）——智能分段用
    var minX: CGFloat = 0
    var minY: CGFloat = 0
    var height: CGFloat = 0
}

enum OcrService {
    /// 同步识别封装成 async：Vision perform 放后台队列，避免卡主线程
    static func recognize(image: NSImage) async -> [OcrLine] {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return [] }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: recognizeSync(cgImage: cg))
            }
        }
    }

    /// 同步版（单次 perform + 读 results，无 completion 双 resume 风险）
    static func recognizeSync(cgImage: CGImage) -> [OcrLine] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = true
        do {
            try VNImageRequestHandler(cgImage: cgImage).perform([request])
        } catch {
            NSLog("[shunshou] OCR 识别失败: \(error)")
            return []
        }
        return ((request.results ?? []) as [VNRecognizedTextObservation]).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            let bb = obs.boundingBox
            return OcrLine(text: top.string, confidence: top.confidence,
                           minX: bb.minX, minY: bb.minY, height: bb.height)
        }
    }

    // ── 智能分段（参照 Bob 的思路：按行几何 + 标点线索还原段落）──
    // 输入乱序无碍：先按 y 降序（自上而下）排。逐行判"是否并进当前段"：
    //   并段 = 上行以连接性标点结尾（，、；：,; 等）
    //        或（行间隙小 gap<行高×0.6 且 下行不是缩进新段首）
    //   缩进新段首 = 下行 minX 比上行多出 >1.2 行高（中文段落首行缩进特征）
    // 中英混排连接：相邻两行任一侧含 CJK 就直接拼，否则空格连。
    static func segment(_ lines: [OcrLine]) -> [String] {
        guard !lines.isEmpty else { return [] }
        let sorted = lines.sorted { $0.minY > $1.minY }
        var out: [String] = []
        var cur: [OcrLine] = []
        for line in sorted {
            if let prev = cur.last {
                let gap = prev.minY - (line.minY + line.height)          // 上行视觉下缘到下行视觉上缘
                let gapSmall = gap < max(prev.height, line.height, 0.004) * 0.6
                let indented = line.minX > prev.minX + max(line.height, 0.004) * 1.2
                let prevJoiner = prev.text.last.map { "，、；：,;:—…-".contains($0) } ?? false
                if prevJoiner || (gapSmall && !indented) {
                    cur.append(line)
                    continue
                }
                out.append(joinLines(cur))
                cur = [line]
            } else {
                cur = [line]
            }
        }
        if !cur.isEmpty { out.append(joinLines(cur)) }
        return out
    }

    private static func joinLines(_ lines: [OcrLine]) -> String {
        var s = ""
        for l in lines {
            if s.isEmpty { s = l.text; continue }
            let cjkA = hasCJK(String(s.suffix(1)))
            let cjkB = hasCJK(String(l.text.prefix(1)))
            s += (cjkA || cjkB) ? l.text : " " + l.text
        }
        return s
    }

    static func hasCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains {
            ($0.value >= 0x4E00 && $0.value <= 0x9FFF) || ($0.value >= 0x3400 && $0.value <= 0x4DBF)
        }
    }
}

// 结果卡片（共享组件）：编辑器内嵌与独立浮窗同款外观。
// 展示按"段"组织（Bob 式智能分段）；翻译模式逐段原文/译文对照；头部带复制按钮。

/// 翻译线专用不透明深底（2026-11-21 用户拍板：透材质白字看不清，从此翻译窗实底）
let TranslateCardBackground = Color(red: 0.11, green: 0.11, blue: 0.13)

struct OcrCardView: View {
    let lines: [OcrLine]?
    let running: Bool
    let onClose: () -> Void
    /// 独立浮窗用：顶部小箭头相对卡片中线的偏移，指向状态栏 logo；编辑器内嵌不画
    var arrowOffsetX: CGFloat? = nil
    /// 截屏翻译入口：卡片出现即自动开翻（⌥T 一次到位，不用再点翻译）
    var autoTranslate = false

    /// 智能分段结果（卡片入口即分好，翻译/复制/显示全按段走）
    private let segments: [String]

    init(lines: [OcrLine]?, running: Bool, onClose: @escaping () -> Void,
         arrowOffsetX: CGFloat? = nil, autoTranslate: Bool = false) {
        self.lines = lines
        self.running = running
        self.onClose = onClose
        self.arrowOffsetX = arrowOffsetX
        self.autoTranslate = autoTranslate
        self.segments = OcrService.segment(lines ?? [])
    }

    // ── 翻译（v23：目标语言可选，默认英文；方向=中⇄目标，可手动互换）──
    // 2026-12-08 用户拍板：多渠道并列——每个「已启用且凭据已配置」的渠道并行翻，
    // 每段译文下并列各渠道结果行（改掉 v23「按顺序第一个启用者生效」的单选语义）
    enum Mode { case original, translated }
    struct ChannelTranslation: Identifiable {
        let engine: TranslateEngine
        var texts: [String?]           // 与 segments 下标对齐；nil=该段未完成/失败
        var done = false               // 该渠道本轮是否收尾（多渠道完成度跟踪）
        var passthrough = false        // 源=目标原样显示（不画渠道徽章）
        var id: String { engine.rawValue }
    }
    @State private var mode: Mode = .original
    @State private var translating = false
    @State private var channelResults: [ChannelTranslation] = []   // 顺序=设置页渠道顺序
    @State private var copied = false
    @State private var translationConfig: TranslationSession.Configuration?
    @State private var dirOverride: Bool? = nil        // nil=自动检测源语言；true=源中文；false=源目标语言（⇄ 按钮）
    @State private var showOriginal = true             // 翻译模式的原文对照显隐（eye 开关/收起只读译文）
    @State private var translateGen = 0                // 翻译代际号：每轮 startTranslate +1，旧请求结果过代即弃（阶段3#7）
    @State private var targetLangID: String = ConfigStore.shared.translateTargetLangID   // 目标语言偏好跨次记忆

    private var targetLang: TranslateLanguage {
        let pref = TranslateLanguage.byID(targetLangID) ?? .en
        guard dirOverride == nil else { return pref }
        // 自动互译（2026-11-19 用户拍板）：检测源撞上偏好目标时自动反向——
        // 选中文译偏好（默认英）；选英文等非中文就译中（英→英=原样显示的病根）。
        // 其余情况尊重偏好：下拉明确选过日语就照翻日语。
        let src = segments.first.map { TranslateLanguage.detect($0) } ?? .zh
        if src.id == pref.id { return src.id == "zh" ? .en : .zh }
        return pref
    }
    /// 源语言：手动指定（⇄ 后）→ 中/目标二选一；否则按首段字符检测
    private var sourceLang: TranslateLanguage {
        if dirOverride == true { return .zh }
        if dirOverride == false { return targetLang }
        return segments.first.map { TranslateLanguage.detect($0) } ?? .zh
    }

    var body: some View {
        Group {
            if running {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.regular)
                    Text("识别中…").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7))
                }
                .padding(22)
            } else {
                content
                    .frame(width: 430, height: 330)
            }
        }
        // 2026-11-21 用户拍板：ultraThinMaterial 透底太狠，亮背景下白字看不清——换不透明深底
        .background(RoundedRectangle(cornerRadius: 12).fill(TranslateCardBackground))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 16, y: 4)
        .overlay(alignment: .top) {
            if let dx = arrowOffsetX {
                ArrowTip()
                    .fill(TranslateCardBackground)
                    .overlay(ArrowTip().stroke(Color.white.opacity(0.15), lineWidth: 1))
                    .frame(width: 16, height: 8)
                    .offset(x: dx, y: -7)          // 骑在卡片顶边上，尖朝上指向 logo
            }
        }
        // 关键：箭头探出卡片顶边 7px，窗口外必被裁——顶部留 8px 透明区把箭头装进窗口
        .padding(.top, arrowOffsetX != nil ? 8 : 0)
        // 系统翻译会话：config 赋值时触发；首次某语言对会弹系统语言包下载/授权
        .translationTask(translationConfig) { session in
            await runTranslation(session)
        }
        // 截屏翻译入口：识别完成重建卡片时自动开翻（running 小卡阶段 segments 空，guard 挡住）
        .onAppear {
            // 设置页「OCR 后自动复制原文」：识别结果一出现原文就进剪贴板（框选即得）
            if ConfigStore.shared.ocrAutoCopy, !segments.isEmpty {
                copyOriginal()
            }
            if autoTranslate, !segments.isEmpty, !translating, mode == .original {
                startTranslate()
            }
        }
        // ⌘R 重试翻译 / ⌘D 换向：隐藏按钮承接系统快捷键（浮窗 KeyablePanel 可 key，编辑器窗口同样有效）
        .background(
            VStack {
                Button("重试翻译") { retryTranslate() }
                    .keyboardShortcut("r", modifiers: .command)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
                Button("切换方向") { swapDirection() }
                    .keyboardShortcut("d", modifiers: .command)
                    .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            }
        )
    }

    private func startTranslate() {
        guard !segments.isEmpty, !translating else { return }
        let src = sourceLang       // 整卡一个方向：检测或 ⇄ 手动指定
        let tgt = targetLang
        // 源=目标（如截到中文又选了目标中文）：译文原样显示，不空跑渠道
        guard src.id != tgt.id else {
            mode = .translated
            channelResults = [ChannelTranslation(engine: .system,
                                                 texts: segments.map { Optional($0) },
                                                 done: true, passthrough: true)]
            translating = false
            return
        }
        let cfg = ConfigStore.shared
        // 参与并列的渠道：已启用且凭据已配置（没配置的跳过+顶部橙条提示，不空跑）
        let engines = TranslateEngine.allCases.filter { cfg.isTranslateEnabled($0) && $0.credentialsConfigured }
        let active = engines.isEmpty ? [cfg.translateEngine] : engines
        mode = .translated
        channelResults = active.map { ChannelTranslation(engine: $0, texts: Array(repeating: nil, count: segments.count)) }
        translating = true
        translateGen += 1
        let gen = translateGen
        // Apple 系统翻译：config 赋值触发 translationTask（与其他渠道并行）；首次语言对弹语言包下载
        if let si = active.firstIndex(of: .system) {
            translationConfig = TranslationSession.Configuration(
                source: Locale.Language(identifier: src.apple),
                target: Locale.Language(identifier: tgt.apple))
            if active.count == 1 { translating = false }   // 只有系统翻译：无 HTTP 轮询，段级渐进出结果
        } else {
            translationConfig = nil   // 本轮不用系统翻译：清掉旧 config 防复触发
        }
        // HTTP 渠道并行：每渠道独立 Task 各写各的槽（百度/腾讯/火山各段 \n 合并一次请求，按段拆回）
        for e in active where e != .system {
            Task { @MainActor in
                let result = await TranslateService.translate(lines: segments, from: src, to: tgt, engine: e)
                guard gen == translateGen else { return }   // 过代结果丢弃：换向/换语言后旧请求不覆盖新槽
                if let idx = channelResults.firstIndex(where: { $0.engine == e }) {
                    channelResults[idx].texts = result
                    channelResults[idx].done = true
                }
                channelFinishedIfAll()
            }
        }
    }

    /// 全部渠道收尾 → 关 translating + 按需自动复制（每个渠道完成点都会查一次）
    private func channelFinishedIfAll() {
        guard !channelResults.isEmpty, channelResults.allSatisfy(\.done) else { return }
        translating = false
        autoCopyIfEnabled()
    }

    /// ⇄ 互换方向（源=中⇄目标）：已有结果就按新方向重译，还没翻过就只改方向等用户点翻译。
    /// 目标=中文时无方向可换（中→中），不动。
    private func swapDirection() {
        guard targetLang.id != "zh" else { return }
        dirOverride = sourceLang == .zh ? false : true
        if mode == .translated, hasAnyTranslation {
            startTranslate()
        }
    }

    /// 目标语言下拉选择：存偏好；已翻译过就按新语言重译
    private func changeTargetLang(_ lang: TranslateLanguage) {
        targetLangID = lang.id
        ConfigStore.shared.translateTargetLangID = lang.id
        dirOverride = nil
        if mode == .translated, hasAnyTranslation {
            startTranslate()
        }
    }

    /// ⌘R：清掉现有结果按当前方向重译（渠道/网络抽风时的重试口）
    private func retryTranslate() {
        guard !segments.isEmpty, !translating else { return }
        startTranslate()
    }

    private func runTranslation(_ session: TranslationSession) async {
        guard !segments.isEmpty, let idx = channelResults.firstIndex(where: { $0.engine == .system }) else { return }
        let gen = translateGen
        for i in segments.indices {
            if gen != translateGen { return }   // 过代即弃：换向/换语言开新一轮后，旧会话不再写入
            if let t = try? await session.translate(segments[i]) {
                channelResults[idx].texts[i] = t.targetText
            }
        }
        guard gen == translateGen else { return }
        channelResults[idx].done = true
        channelFinishedIfAll()
    }

    /// 任一渠道有非空译文（换向/换语言时判断要不要重译）
    private var hasAnyTranslation: Bool {
        channelResults.contains { $0.texts.contains(where: { $0 != nil }) }
    }

    /// 设置页「翻译完自动复制译文」开着就把译文放进剪贴板（Bob 式静默出口）
    private func autoCopyIfEnabled() {
        if ConfigStore.shared.translateAutoCopy { copyTranslated() }
    }

    private func copyTranslated() {
        // 主渠道=第一个参与渠道（设置页顺序最前的启用者）；主渠道全空则取其他渠道首个非空
        var done = channelResults.first?.texts.compactMap { $0 } ?? []
        if done.isEmpty, let alt = channelResults.dropFirst().first(where: { !$0.texts.compactMap({ $0 }).isEmpty }) {
            done = alt.texts.compactMap { $0 }
        }
        // 一段都没成（翻译失败）时兜底复制原文，用户不空手
        copyText(done.isEmpty ? segments.joined(separator: "\n") : done.joined(separator: "\n"))
    }

    private func copyOriginal() {
        copyText(segments.joined(separator: "\n"))
    }

    private func copyText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { copied = false }
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Label(mode == .translated ? "翻译结果" : "识别结果", systemImage: mode == .translated ? "globe" : "doc.text.viewfinder")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("\(segments.count) 段").font(.system(size: 12)).foregroundStyle(.white.opacity(0.4))
                Spacer()
                // 复制：单击=复制译文（原文模式=复制原文），按住=菜单选译文/原文
                Menu {
                    Button("复制译文") { copyTranslated() }
                    Button("复制原文") { copyOriginal() }
                } label: {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(copied ? .green : .white.opacity(0.7))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                        .contentShape(Circle())
                } primaryAction: {
                    if mode == .translated { copyTranslated() } else { copyOriginal() }
                }
                Button {
                    if mode == .translated {
                        mode = .original
                    } else if !hasAnyTranslation {
                        startTranslate()
                    } else {
                        mode = .translated
                    }
                } label: {
                    Label(translating ? "翻译中…" : (mode == .translated ? "原文" : "翻译"),
                          systemImage: mode == .translated ? "doc.text" : "globe")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.85))
                .disabled(translating)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 26, height: 26)
                        .background(Circle().fill(Color.white.opacity(0.12)))
                }.buttonStyle(.plain)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            // Bob 式语言方向栏：源 ⇄ 目标(下拉选)。源侧胶囊标明「自动 · 语种」（自动检测）
            // 或固定语种（⇄ 手动指定）；目标含中文（英译中反向）。
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    if dirOverride == nil {
                        Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold))
                        Text("自动 · \(sourceLang.label)")
                    } else {
                        Text(sourceLang.label)
                    }
                }
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(.white.opacity(dirOverride == nil ? 0.85 : 0.6))
                .padding(.horizontal, 8).padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                .help(dirOverride == nil ? "按首段字符自动识别语种（⇄ 可固定方向）" : "手动指定方向（再按 ⇄ 切回自动）")
                if targetLang.id != "zh" {
                    Button {
                        swapDirection()
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white.opacity(0.65))
                            .frame(width: 30, height: 22)
                            .background(Capsule().fill(Color.white.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .help("切换翻译方向 ⌘D")
                }
                Menu {
                    ForEach(TranslateLanguage.ocrTargets) { lang in
                        Button(lang.label) { changeTargetLang(lang) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(targetLang.label)
                        Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    }
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("选择翻译目标语言")
                Spacer()
                if mode == .translated {
                    // 重试（⌘R）与原文显隐：翻译模式专属，鼠标入口对着热键各配一个
                    Button {
                        retryTranslate()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 26, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled(translating)
                    .help("重试翻译 ⌘R")
                    Button {
                        showOriginal.toggle()
                    } label: {
                        Image(systemName: showOriginal ? "eye" : "eye.slash")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 26, height: 22)
                    }
                    .buttonStyle(.plain)
                    .help(showOriginal ? "收起原文，只看译文" : "显示原文对照")
                }
                if translating {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("翻译中…").font(.system(size: 12)).foregroundStyle(.white.opacity(0.5))
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            Divider().opacity(0.25)
            if activeEnginesNotConfigured {
                Text("\(enabledNotConfiguredNames)已启用但还没填密钥 · 点状态栏 🖐 → 设置")
                    .font(.system(size: 12)).foregroundStyle(.orange)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            if segments.isEmpty {
                Text("没识别到文字")
                    .font(.system(size: 14)).foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    // Bob 式逐段对照：翻译模式每段 = 原文小灰字 + 各渠道译文并列行（2026-12-08 用户拍板段内并列）
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(segments.indices, id: \.self) { i in
                            VStack(alignment: .leading, spacing: 5) {
                                if mode == .translated {
                                    if showOriginal {
                                        Text(segments[i])
                                            .font(.system(size: 13.5))
                                            .foregroundStyle(.white.opacity(0.55))
                                            .textSelection(.enabled)
                                        // 原文/译文分界线：对照阅读的视觉锚点
                                        Rectangle()
                                            .fill(Color.white.opacity(0.18))
                                            .frame(height: 1)
                                            .padding(.vertical, 1)
                                    }
                                    if channelResults.count == 1, channelResults[0].passthrough {
                                        // 源=目标原样显示：单行无徽章（跟旧版单渠道视觉一致）
                                        Text(segments[i])
                                            .font(.system(size: 14.5))
                                            .foregroundStyle(.white.opacity(0.9))
                                            .textSelection(.enabled)
                                    } else {
                                        ForEach(channelResults) { ch in
                                            HStack(alignment: .top, spacing: 6) {
                                                Text(ch.engine.badge)
                                                    .font(.system(size: 10.5, weight: .semibold))
                                                    .foregroundStyle(ch.engine.badgeColor)
                                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                                    .background(Capsule().fill(ch.engine.badgeColor.opacity(0.16)))
                                                    .frame(minWidth: 34)
                                                    .offset(y: 1.5)
                                                Text(channelText(ch, at: i))
                                                    .font(.system(size: 13.5))
                                                    .foregroundStyle(
                                                        ch.texts[i] == nil && ch.done
                                                            ? .white.opacity(0.35) : .white.opacity(0.9))
                                                    .textSelection(.enabled)
                                            }
                                        }
                                    }
                                } else {
                                    Text(segments[i])
                                        .font(.system(size: 14.5))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    /// 渠道该段译文：nil 未完成=…，完成仍 nil=翻译失败
    private func channelText(_ ch: ChannelTranslation, at i: Int) -> String {
        if let t = ch.texts[i] { return t }
        return ch.done ? "（翻译失败）" : "…"
    }

    /// 启用了但没填凭据的渠道（并列翻译时跳过，顶部橙条提示）
    private var enabledNotConfiguredNames: String {
        let cfg = ConfigStore.shared
        let names = TranslateEngine.allCases
            .filter { cfg.isTranslateEnabled($0) && !$0.credentialsConfigured }
            .map { "\($0.label)" }
        return names.isEmpty ? "" : names.joined(separator: "、") + " "
    }
    private var activeEnginesNotConfigured: Bool {
        !enabledNotConfiguredNames.isEmpty && mode == .translated
    }
}

// 顶部小箭头（指向状态栏 logo）
struct ArrowTip: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

// 独立结果浮窗（⌥S 直提字时用）：锚在状态栏 logo 正下方（带箭头），
// Esc/回车/X 关闭，点浮窗外任意处自动关闭（transient 手感）
@MainActor
final class OcrResultPanel {
    static let shared = OcrResultPanel()
    private var panel: KeyablePanel?
    private var localMonitor: Any?
    private var globalMonitor: Any?

    var isVisible: Bool { panel?.isVisible == true }

    /// running=true 先弹"识别中"小卡，识别完 show(lines:) 重建浮窗
    /// autoTranslate=true 识别完成后自动开翻（截屏翻译 ⌥T 入口）
    /// nearMouse=true 弹在鼠标附近（划词翻译 ⌥D 入口，无箭头）；默认锚状态栏 logo 正下方
    func show(lines: [OcrLine]?, running: Bool = false, autoTranslate: Bool = false,
              nearMouse: Bool = false) {
        close()
        let anchor = nearMouse ? nil : AppDelegate.statusBarAnchor()
        let arrowPad: CGFloat = anchor != nil ? 8 : 0    // 顶部透明区装箭头（窗口外必被裁）
        let size = running ? CGSize(width: 200, height: 100 + arrowPad)
                           : CGSize(width: 430, height: 380 + arrowPad)
        let gap: CGFloat = 6                 // 浮窗顶与 logo 底边的空隙（由箭头填补）
        var origin: CGPoint
        var arrowDx: CGFloat? = nil
        if let anchor {
            let scrFrame = anchor.screen.frame
            origin = CGPoint(x: anchor.rect.midX - size.width / 2,
                             y: anchor.rect.minY - size.height - gap)
            origin.x = min(max(origin.x, scrFrame.minX + 12), scrFrame.maxX - size.width - 12)
            arrowDx = anchor.rect.midX - (origin.x + size.width / 2)   // 浮窗被夹屏时箭头仍对准 logo
        } else if nearMouse {
            // 划词翻译：贴着鼠标弹（NSEvent.mouseLocation 是 AppKit 全局坐标，左下原点）
            let m = NSEvent.mouseLocation
            guard let scr = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else {
                return
            }
            origin = CGPoint(x: m.x + 18, y: m.y - size.height - 18)
            origin.x = min(max(origin.x, scr.frame.minX + 12), scr.frame.maxX - size.width - 12)
            if origin.y < scr.frame.minY + 12 { origin.y = m.y + 24 }   // 靠屏幕底放不下→弹鼠标上方
        } else {
            // 兜底：贴鼠标所在屏。原焦点屏分支多屏下会弹到非注视屏（20261121 排查统一）
            let m = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else { return }
            origin = CGPoint(x: screen.frame.midX - size.width / 2,
                             y: screen.frame.midY - size.height / 2)
        }
        let rect = CGRect(origin: origin, size: size)
        let p = KeyablePanel(contentRect: rect, styleMask: [.borderless],
                             backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: OcrCardView(
            lines: lines, running: running,
            onClose: { [weak self] in self?.close() },
            arrowOffsetX: arrowDx,
            autoTranslate: autoTranslate))
        panel = p
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)

        // 键盘：回车/Esc 关浮窗；鼠标：点浮窗外（自己 app 的其他窗口或别的 app）自动关闭
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.panel?.isVisible == true else { return e }
            if e.type == .keyDown {
                if e.keyCode == 36 || e.keyCode == 53 {
                    self.close()
                    return nil
                }
                return e
            }
            if let win = e.window, win === self.panel { return e }   // 点浮窗自己：放行
            self.close()
            return e
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // 点了别的 app：直接关（global 回调线程不定，回主线程收窗）
            Task { @MainActor in self?.close() }
        }
    }

    func close() {
        if let m = localMonitor { NSEvent.removeMonitor(m); localMonitor = nil }
        if let m = globalMonitor { NSEvent.removeMonitor(m); globalMonitor = nil }
        let p = panel
        panel = nil
        p?.orderOut(nil)
    }
}
