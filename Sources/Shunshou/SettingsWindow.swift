import AppKit
import SwiftUI
import Translation
import Carbon.HIToolbox
import UniformTypeIdentifiers

// 设置窗口：快捷键自定义（点击录制）+ 翻译渠道管理（系统翻译/百度翻译 + key 凭据）。
// 系统语言包下载也收在这里：主动安装，不用等 OCR 浮窗翻译时才弹系统窗。
// 改动即时生效即时落盘；热键变更走 HotKeyCenter.sync 自动换注册，并广播
// shunshou.hotkeysChanged 让面板徽章跟着刷。

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 660),
                         styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: false)
        w.title = "设置"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 560, height: 640)   // 保底大窗（macOS 26 实测 hosting 协商会把窗压到 min，别给小值）
        let vc = NSHostingController(rootView: SettingsView())
        vc.sizingOptions = []   // 窗口尺寸手动/初始值定，不随 SwiftUI 理想高度缩放（防塌缩+可拉伸）
        // 内容长了窗口内滚动（ScrollView 兜底），不再让窗口无限长顶出屏幕
        w.contentViewController = vc
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// 设置分页（2026-11-19 用户拍板拆卡：四页）
enum SettingsTab: String, CaseIterable, Identifiable {
    case hotkeys = "快捷键"
    case translate = "翻译"
    case voice = "语音"
    case tools = "工具"
    var id: String { rawValue }
}

struct SettingsView: View {
    @State private var captureKey = ConfigStore.shared.captureHotKey
    @State private var ocrKey = ConfigStore.shared.ocrHotKey
    @State private var translateKey = ConfigStore.shared.translateHotKey
    @State private var clipboardKey = ConfigStore.shared.clipboardHotKey
    @State private var textKey = ConfigStore.shared.textTranslateHotKey
    @State private var textTranslateOn = ConfigStore.shared.textTranslateOn
    @State private var nearMouseMode = ConfigStore.shared.textTranslateNearMouse
    @State private var loginItemOn = LoginItem.isEnabled          // 登录自启动（阶段3#9）
    @State private var loginItemError: String?
    @State private var sensitiveFilterOn = ConfigStore.shared.clipboardSensitiveFilterOn  // 剪贴板敏感过滤（阶段3#13）
    @State private var svcEnabled: [String: Bool] = Dictionary(
        uniqueKeysWithValues: TranslateEngine.allCases.map {
            ($0.rawValue, ConfigStore.shared.isTranslateEnabled($0))
        })
    @State private var baiduAppID = ConfigStore.shared.baiduAppID
    @State private var baiduKey = ConfigStore.shared.baiduKey
    @State private var tencentSecretId = ConfigStore.shared.tencentSecretId
    @State private var tencentSecretKey = ConfigStore.shared.tencentSecretKey
    @State private var volcAccessKey = ConfigStore.shared.volcAccessKey
    @State private var volcSecretKey = ConfigStore.shared.volcSecretKey
    @State private var zhipuApiKey = ConfigStore.shared.zhipuApiKey
    @State private var tutorialEngine: TranslateEngine?   // 非 nil=弹该渠道的分步教程 sheet
    @State private var autoCopyOn = ConfigStore.shared.translateAutoCopy
    @State private var ocrAutoCopyOn = ConfigStore.shared.ocrAutoCopy
    @State private var captureError: String?
    @State private var ocrError: String?
    @State private var translateError: String?
    @State private var clipboardError: String?
    @State private var textError: String?
    // 系统翻译语言包：每个目标语言独立状态；packConfig 指到哪个语言对就下载哪个
    @State private var packStatuses: [String: LanguageAvailability.Status] = [:]
    @State private var packConfig: TranslationSession.Configuration?
    // 快捷启动规则（热键开 app）
    @State private var rules: [LaunchRule] = ConfigStore.shared.launchRules
    @State private var launcherOn: Bool = ConfigStore.shared.launcherOn
    @State private var launcherFailed: [String] = LauncherManager.shared.failedKeys
    // 语音输入（v22）：热键/总开关/常驻策略/模型下载状态/存储位置
    @ObservedObject private var downloader = ModelDownloader.shared
    @State private var voiceKey = ConfigStore.shared.voiceHotKey
    @State private var voiceError: String?
    @State private var voiceMicUID = ConfigStore.shared.voiceMicUID ?? ""
    @State private var micDevices: [MicDeviceInfo] = []
    @State private var micListener: (() -> Void)? = nil
    @State private var voiceOn = ConfigStore.shared.voiceOn
    @State private var releaseMinutes = ConfigStore.shared.voiceReleaseMinutes
    @State private var voiceModelDir = ConfigStore.shared.voiceModelDirPath
    // Picker 必须绑本地 @State（ConfigStore 非 Observable，直绑它的读写 UI 不重绘，
    // 表现为"点不动"——2026-11-15 实翻车）
    @State private var voiceInputMode = ConfigStore.shared.voiceInputModeRaw
    @State private var voiceAutoSend = ConfigStore.shared.voiceAutoSendRaw
    @State private var voiceKind = ConfigStore.shared.voiceRecognizerKindRaw   // 极速/精准双模型（2026-11-16）
    // EverySearch（即时文件搜索，2026-12-21）
    @State private var everySearchKey = ConfigStore.shared.everySearchHotKey
    @State private var everySearchError: String?
    @State private var everySearchOn = ConfigStore.shared.everySearchOn
    @State private var everySearchScope = ConfigStore.shared.everySearchScopeRaw
    @State private var vocabSheet = false
    @State private var vocabCount = VocabStore.shared.entries.count

    private let zh = Locale.Language(identifier: "zh-Hans")   // 语言包列表的固定源语言
    // ── 分页卡（2026-11-19：设置太长拆四页）──
    @State private var tab: SettingsTab = .hotkeys

    var body: some View {
        VStack(spacing: 0) {
            // ── 分页卡（2026-11-19 用户拍板：设置太长，拆四页）──
            Picker("", selection: $tab) {
                ForEach(SettingsTab.allCases) { t in
                    Text(t.rawValue).tag(t)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 2)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch tab {
                    case .hotkeys: hotkeysTab
                    case .translate: translateTab
                    case .voice: voiceTab
                    case .tools: toolsTab
                    }
                }
                .frame(maxWidth: .infinity)
            }
            Text("快捷键与凭据即时生效，仅保存在本机")
                .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 6).padding(.bottom, 12)
        }
        .frame(minHeight: 420, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        // 麦克风列表：开页枚举 + 插拔自动刷新；存的设备已不在（拔出）时 UI 回跟随系统
        .onAppear {
            micDevices = MicDeviceManager.listInputDevices()
            if let uid = ConfigStore.shared.voiceMicUID,
               !micDevices.contains(where: { $0.id == uid }) {
                voiceMicUID = ""   // onChange 会顺带清掉失效 UID
            }
            if micListener == nil {
                micListener = MicDeviceManager.onDevicesChanged {
                    micDevices = MicDeviceManager.listInputDevices()
                }
            }
        }
        // 语言包下载：config 赋值触发，session 初始化阶段系统自动弹安装/下载窗（已装则静默）
        .translationTask(packConfig) { session in
            _ = try? await session.translate("")
            await refreshPackStatuses()
        }
        // 打开设置页或拨动系统翻译开关时刷新语言包状态（多渠道并列后语言包只跟 system 启用态走）
        .task(id: systemEnabled) {
            guard systemEnabled else { return }
            await refreshPackStatuses()
        }
        // 面板里拨了快捷启动开关 → 这里跟着刷（窗口缓存，@State 不会自动重建）
        .onReceive(NotificationCenter.default.publisher(for: .init("shunshou.rulesChanged"))) { _ in
            launcherOn = ConfigStore.shared.launcherOn
        }
        // 渠道密钥申请教程（应用内分步引导，替代裸网页链接）
        .sheet(item: $tutorialEngine) { e in
            TranslateTutorialView(engine: e)
        }
        // 语音词表管理（关掉时刷条数）
        .sheet(isPresented: $vocabSheet, onDismiss: {
            vocabCount = VocabStore.shared.entries.count
        }) {
            VocabManagerView()
        }
    }

    // ═══ 分页内容（原单页区块按域拆入，2026-11-19）═══

    // 快捷键页：全部功能热键网格 + 快捷启动规则
    private var hotkeysTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 快捷键 ──
            HStack {
                sectionTitle("快捷键")
                Spacer()
                Button("恢复默认") {
                    captureKey = .optA; ocrKey = .optS; translateKey = .optT; clipboardKey = .cmdShiftV
                    textKey = .optD
                    ConfigStore.shared.setCaptureHotKey(.optA)
                    ConfigStore.shared.setOcrHotKey(.optS)
                    ConfigStore.shared.setTranslateHotKey(.optT)
                    ConfigStore.shared.setClipboardHotKey(.cmdShiftV)
                    ConfigStore.shared.setTextTranslateHotKey(.optD)
                    ScreenshotManager.shared.refresh()
                    OcrManager.shared.refresh()
                    ClipboardManager.shared.refresh()
                    voiceKey = .optV
                    ConfigStore.shared.setVoiceHotKey(.optV)
                    VoiceEngine.shared.refresh()
                    captureError = nil; ocrError = nil; translateError = nil; clipboardError = nil; textError = nil; voiceError = nil
                    notifyChanged()
                }
                .buttonStyle(.link).font(.system(size: 12.5))
            }
            .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 4)

            // 四个功能热键压成两列网格（快捷键区以前占满四行，太长——2026-11-15 用户反馈）
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 2) {
                hotKeyCell(label: "截图标注", binding: $captureKey, error: captureError) { hk in
                    captureKey = hk
                    ConfigStore.shared.setCaptureHotKey(hk)
                    ScreenshotManager.shared.refresh()
                    captureError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.capture]
                    notifyChanged()
                }
                hotKeyCell(label: "OCR提字", binding: $ocrKey, error: ocrError) { hk in
                    ocrKey = hk
                    ConfigStore.shared.setOcrHotKey(hk)
                    OcrManager.shared.refresh()
                    ocrError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.ocr]
                    notifyChanged()
                }
                hotKeyCell(label: "截屏翻译", binding: $translateKey, error: translateError) { hk in
                    translateKey = hk
                    ConfigStore.shared.setTranslateHotKey(hk)
                    OcrManager.shared.refresh()
                    translateError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.translate]
                    notifyChanged()
                }
                hotKeyCell(label: "剪贴板历史", binding: $clipboardKey, error: clipboardError) { hk in
                    clipboardKey = hk
                    ConfigStore.shared.setClipboardHotKey(hk)
                    ClipboardManager.shared.refresh()
                    clipboardError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.clipboard]
                    notifyChanged()
                }
                hotKeyCell(label: "划词翻译", binding: $textKey, error: textError) { hk in
                    textKey = hk
                    ConfigStore.shared.setTextTranslateHotKey(hk)
                    OcrManager.shared.refresh()
                    textError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.textTranslate]
                    notifyChanged()
                }
                hotKeyCell(label: "文件搜索", binding: $everySearchKey, error: everySearchError) { hk in
                    everySearchKey = hk
                    ConfigStore.shared.setEverySearchHotKey(hk)
                    EverySearchManager.shared.refresh()
                    everySearchError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.everySearch]
                    notifyChanged()
                }
            }
            .padding(.horizontal, 10)

            // ── 剪贴板敏感内容过滤（阶段3#13）──
            HStack(spacing: 8) {
                Text("复制到私钥/密钥类内容、或从终端复制时，不记入剪贴板历史")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer()
                HandyToggle(isOn: sensitiveFilterOn) {
                    sensitiveFilterOn.toggle()
                    ConfigStore.shared.setClipboardSensitiveFilter(sensitiveFilterOn)
                }
            }
            .padding(.horizontal, 10).padding(.top, 10)

            Divider().opacity(0.5).padding(.horizontal, 18).padding(.vertical, 12)

            // ── 快捷启动（热键开 app：运行中→前台 / 未运行→启动）──
            HStack {
                sectionTitle("快捷启动")
                Spacer()
                if launcherOn {
                    Button("添加规则") { addRule() }
                        .buttonStyle(.link).font(.system(size: 12.5))
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 4)
            HStack(spacing: 8) {
                Text("热键触发打开应用：已运行→调到前台，未运行→启动")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
                HandyToggle(isOn: launcherOn) {
                    launcherOn.toggle()
                    ConfigStore.shared.toggleLauncher()
                    LauncherManager.shared.refresh()
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 6)

            VStack(alignment: .leading, spacing: 0) {
                if rules.isEmpty {
                    Text("还没有规则 · 点右上「添加规则」，录制快捷键并选择应用")
                        .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 12).padding(.vertical, 10)
                } else {
                    ForEach($rules) { $rule in
                        launchRuleRow($rule)
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
            .padding(.horizontal, 22)

            if !launcherFailed.isEmpty {
                Text("注册失败（可能被其他应用占用）：\(launcherFailed.joined(separator: "、"))")
                    .font(.system(size: 12.5)).foregroundStyle(.orange)
                    .padding(.horizontal, 22).padding(.top, 6)
            }
            Text("同一快捷键绑多个应用：触发时弹选择面板（↑↓ 回车 · 首字母 · 点击）· 开「连按两下」需 350ms 内按两次")
                .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                .padding(.horizontal, 22).padding(.top, 6)
        }
    }

    /// 登录自启动开关：失败回滚到系统真实状态并在行内报错（开发形态裸二进制必失败）
    private func toggleLoginItem() {
        do {
            try LoginItem.setEnabled(loginItemOn)
            loginItemError = nil
        } catch {
            loginItemOn = LoginItem.isEnabled
            loginItemError = error.localizedDescription
        }
    }

    // 工具页：通用（登录自启动）+ 查找大文件删除方式 + EverySearch（即时文件搜索）
    private var toolsTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 通用：登录自启动（阶段3#9）──
            sectionTitle("通用")
                .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 8)
            HStack(spacing: 8) {
                Text("开机登录后自动运行顺手")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
                HandyToggle(isOn: loginItemOn) {
                    loginItemOn.toggle()
                    toggleLoginItem()
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 4)
            if let err = loginItemError {
                Text("设置失败：\(err)（开发形态裸二进制不支持注册登录项，打包 .app 后可用）")
                    .font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(.horizontal, 22).padding(.bottom, 8)
            }

            sectionTitle("查找大文件")
                .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 8) {
                Picker("删除方式", selection: Binding(
                    get: { ConfigStore.shared.bigfilesDeleteModeRaw },
                    set: { ConfigStore.shared.setBigfilesDeleteMode($0) }
                )) {
                    Text("移到废纸篓（可恢复）").tag("trash")
                    Text("直接删除（不可恢复）").tag("direct")
                }
                .pickerStyle(.radioGroup)
                .font(.system(size: 13.5))
                Text("在「查找大文件」窗口选中条目后点「删除」或右键删除时生效。系统目录受保护不可删。")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 22)

            // ── EverySearch（⌥F 即时文件搜索）──
            sectionTitle("即时文件搜索")
                .padding(.horizontal, 22).padding(.top, 16).padding(.bottom, 8)
            HStack(spacing: 8) {
                Text("Spotlight 式浮窗，输入即搜文件名（Everything 风格语法）")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
                HandyToggle(isOn: everySearchOn) {
                    everySearchOn.toggle()
                    ConfigStore.shared.toggleEverySearch()
                    EverySearchManager.shared.refresh()
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 8) {
                Picker("索引范围", selection: $everySearchScope) {
                    Text("我的用户文件夹（快，推荐）").tag("home")
                    Text("整个磁盘（更全，占内存更多）").tag("disk")
                }
                .pickerStyle(.radioGroup)
                .font(.system(size: 13.5))
                .onChange(of: everySearchScope) { raw in
                    ConfigStore.shared.setEverySearchScope(raw)
                    EverySearchManager.shared.setScope(disk: raw == "disk")
                }
                Text("首次唤出（\(ConfigStore.shared.everySearchHotKey.display) 或面板点行）才建索引，索引常驻内存；切换范围会重建。")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 22)
            Spacer(minLength: 0)
        }
    }

    // 语音页：语音输入全部设置（热键/输入方式/模型/麦克风/词表/常驻/下载/存储）
    private var voiceTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── 语音输入（本机 SenseVoice：热键 / 常驻策略 / 模型下载 / 存储位置）──
            sectionTitle("语音输入")
                .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 4)
            HStack(spacing: 8) {
                Text("按热键说话，本机识别出可编辑卡片（全程离线）")
                    .font(.system(size: 12.5)).foregroundStyle(.secondary)
                Spacer()
                HandyToggle(isOn: voiceOn) {
                    voiceOn.toggle()
                    Engine.shared.toggleVoiceLine()
                }
            }
            .padding(.horizontal, 22).padding(.bottom, 2)
            hotKeyRow(label: "语音输入", binding: $voiceKey, error: voiceError) { hk in
                voiceKey = hk
                ConfigStore.shared.setVoiceHotKey(hk)
                VoiceEngine.shared.refresh()
                voiceError = HotKeyCenter.shared.lastError[HotKeyCenter.ID.voice]
                notifyChanged()
            }
            // 输入方式二选一：直打（日常）/ 训练卡片（养词表）
            VStack(alignment: .leading, spacing: 4) {
                Picker("输入方式", selection: $voiceInputMode) {
                    Text("直接打进输入框（日常用）").tag("direct")
                    Text("出卡片确认（训练模式）").tag("card")
                }
                .pickerStyle(.radioGroup)
                .font(.system(size: 13.5))
                .onChange(of: voiceInputMode) { v in
                    ConfigStore.shared.setVoiceInputMode(v)
                }
                Toggle("说完按回车：结束并自动发送（识别完直接发出去，聊天场景）", isOn: $voiceAutoSend)
                    .font(.system(size: 13))
                    .onChange(of: voiceAutoSend) { on in
                        ConfigStore.shared.setVoiceAutoSend(on)
                    }
                Text("直打：识别完自动打到光标处，无卡片不打扰。训练：出可编辑卡片，改词点「记住修正」入词表；词表养熟后切回直打。词表两种模式都生效。")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 6)
            // 识别模型二选一（2026-11-16 双模型线）：极速 SenseVoice / 精准 FireRedASR2
            VStack(alignment: .leading, spacing: 4) {
                Picker("识别模型", selection: $voiceKind) {
                    Text("极速识别 · SenseVoice（默认，快）").tag("sensevoice")
                    Text("精准识别 · FireRedASR2（更准，稍慢）").tag("firered")
                }
                .pickerStyle(.radioGroup)
                .font(.system(size: 13.5))
                .onChange(of: voiceKind) { v in
                    ConfigStore.shared.setVoiceRecognizerKind(v)
                    VoiceEngine.shared.releaseModel()   // 已加载的旧模型放掉，下次说话按新模型加载
                }
                Text("精准模型对长句、专有名词更准（错误约减半），推理慢几倍；先在下方下载「精准识别模型」再切换，速度不满意随时切回来。")
                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 6)
            // 麦克风选择（2026-11-16）：下拉框——跟随系统 / 各输入设备（多麦克风全列出）
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("麦克风").font(.system(size: 14.5))
                    Text("跟随系统＝系统设置里选哪个就用哪个；指定后固定用它，设备拔出自动回退跟随系统")
                        .font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer()
                Picker("", selection: $voiceMicUID) {
                    Text("跟随系统").tag("")
                    ForEach(micDevices) { d in
                        Text(d.name).tag(d.id)
                    }
                }
                .frame(width: 200)
                .onChange(of: voiceMicUID) { v in
                    ConfigStore.shared.setVoiceMicUID(v.isEmpty ? nil : v)
                }
            }
            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 6)
            // 语音词表：查看/手动增删配对替换
            HStack(spacing: 8) {
                Text("语音词表").font(.system(size: 14.5))
                Text(vocabCount == 0 ? "还没有词条 · 改词自动养，也可手动加"
                                     : "\(vocabCount) 条替换配对 · 改词自动养")
                    .font(.system(size: 12)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer()
                Button("管理…") { vocabSheet = true }
                    .buttonStyle(.bordered).controlSize(.small)
            }
            .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 6)
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("模型常驻策略").font(.system(size: 14.5))
                    Text("空闲后自动释放内存；下次用时自动在后台重载（极速约 1 秒、精准约 3 秒，只第一句稍慢）")
                        .font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer()
                Picker("", selection: $releaseMinutes) {
                    Text("常驻内存").tag(0)
                    Text("5 分钟后释放").tag(5)
                    Text("10 分钟后释放").tag(10)
                    Text("30 分钟后释放").tag(30)
                    Text("60 分钟后释放").tag(60)
                }
                .frame(width: 170)
                .onChange(of: releaseMinutes) { v in
                    ConfigStore.shared.setVoiceReleaseMinutes(v)
                    VoiceEngine.shared.applyReleasePolicy()   // 重置空闲计时器，新策略立即生效
                }
            }
            .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 8)

            VStack(alignment: .leading, spacing: 0) {
                modelRow(.asr)
                Divider().opacity(0.15).padding(.horizontal, 12)
                modelRow(.firered)
                Divider().opacity(0.15).padding(.horizontal, 12)
                modelRow(.punct)
                Divider().opacity(0.15).padding(.horizontal, 12)
                storageRow
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
            .padding(.horizontal, 22)
            Text("识别错词直接在卡片上改，点「记住修正」下次自动替换（词表存本机）")
                .font(.system(size: 12)).foregroundStyle(.tertiary)
                .padding(.horizontal, 22).padding(.top, 6)
        }
    }

    // 翻译页：渠道服务 + 划词翻译 + 自动复制 + 语言包
    private var translateTab: some View {
        VStack(alignment: .leading, spacing: 0) {
            sectionTitle("翻译渠道")
                .padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(TranslateEngine.allCases) { e in
                    serviceRow(e)
                }
            }
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
            .padding(.horizontal, 22)
            Text(activeEngineText)
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
                .padding(.horizontal, 22).padding(.top, 6)

            // 划词翻译（⌥D）：选中文字直接翻，不截屏；组件关=热键不注册（截屏翻译不受影响）
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("划词翻译").font(.system(size: 14.5))
                    Text("选中文字按快捷键直接翻译，不用截屏。").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer()
                HandyToggle(isOn: textTranslateOn) {
                    textTranslateOn.toggle()
                    ConfigStore.shared.toggleTextTranslate()
                    OcrManager.shared.refresh()
                }
            }
            .padding(.horizontal, 22).padding(.top, 10)

            // 划词浮窗位置（开关关闭也常显：位置偏好独立于启停）
            HStack(spacing: 8) {
                Text("划词浮窗位置").font(.system(size: 14.5))
                Spacer()
                Picker("", selection: $nearMouseMode) {
                    Text("鼠标附近").tag(true)
                    Text("状态栏下方").tag(false)
                }
                .pickerStyle(.menu)
                .frame(width: 132)
                .onChange(of: nearMouseMode) { v in ConfigStore.shared.setTextTranslateNearMouse(v) }
            }
            .padding(.horizontal, 22).padding(.top, 10)

            // OCR 后自动复制原文 + 翻译完自动复制译文（Bob 式静默出口，默认关）
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("OCR 后自动复制原文").font(.system(size: 14.5))
                    Text("提字识别完成就把原文放进剪贴板，直接去粘贴。").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer()
                HandyToggle(isOn: ocrAutoCopyOn) {
                    ocrAutoCopyOn.toggle()
                    ConfigStore.shared.setOcrAutoCopy(ocrAutoCopyOn)
                }
            }
            .padding(.horizontal, 22).padding(.top, 10)

            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("翻译完自动复制译文").font(.system(size: 14.5))
                    Text("提字翻译完成后自动把译文放进剪贴板，直接去粘贴。").font(.system(size: 12)).foregroundStyle(.tertiary)
                }
                Spacer()
                HandyToggle(isOn: autoCopyOn) {
                    autoCopyOn.toggle()
                    ConfigStore.shared.setTranslateAutoCopy(autoCopyOn)
                }
            }
            .padding(.horizontal, 22).padding(.top, 10)

            // 系统语言包：多语言列表 + 主动下载（收进设置页，不等 OCR 浮窗首次翻译才弹系统窗）
            if systemEnabled {
                languagePackList
                    .padding(.horizontal, 22).padding(.top, 8)
            }

            Spacer(minLength: 0)
        }
    }

    /// 系统翻译是否启用（语言包列表/状态刷新的开关条件）
    private var systemEnabled: Bool {
        svcEnabled[TranslateEngine.system.rawValue] ?? false
    }

    private var activeEngineText: String {
        let enabled = TranslateEngine.allCases.filter { svcEnabled[$0.rawValue] ?? false }
        if enabled.isEmpty { return "全部停用中 · 提字翻译将回退系统翻译" }
        if enabled.count == 1 {
            let missing = enabled.contains { !($0.credentialsConfigured) }
            return "单渠道翻译\(missing ? " · 填好密钥即生效" : " · 可再开启其他渠道并列对比")"
        }
        return "已启用 \(enabled.count) 家并列对比 · 未填密钥的启用渠道不参与"
    }

    // ── 快捷启动：规则行（录键 / 连按两下 / 选应用 / 删除）──
    private func launchRuleRow(_ rule: Binding<LaunchRule>) -> some View {
        HStack(spacing: 10) {
            KeyRecorder(value: rule.hotKey, onChange: { _ in commitRules() },
                        axLabel: "启动\(rule.wrappedValue.appName)快捷键")
            VStack(spacing: 2) {
                Text("连按两下").font(.system(size: 10)).foregroundStyle(.secondary)
                HandyToggle(isOn: rule.doubleTap.wrappedValue) {
                    rule.doubleTap.wrappedValue.toggle()
                    commitRules()
                }
            }
            Button {
                if let picked = pickApp() {
                    rule.bundleId.wrappedValue = picked.0
                    rule.appName.wrappedValue = picked.1
                    commitRules()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(nsImage: appIcon(rule.bundleId.wrappedValue))
                        .resizable().frame(width: 20, height: 20)
                    Text(rule.wrappedValue.bundleId.isEmpty ? "选择应用…" : rule.wrappedValue.appName)
                        .font(.system(size: 13))
                        .foregroundStyle(rule.wrappedValue.bundleId.isEmpty ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.05)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button {
                rules.removeAll { $0.id == rule.wrappedValue.id }
                commitRules()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
    }

    /// 规则任何改动统一走这里：落盘 + 重注册 + 刷失败提示
    private func commitRules() {
        ConfigStore.shared.setLaunchRules(rules)
        LauncherManager.shared.refresh()
        launcherFailed = LauncherManager.shared.failedKeys
    }

    private func addRule() {
        // 默认 ⌘⌥A（冷门起点，录制即换）；未选应用前不注册生效
        rules.append(LaunchRule(id: ConfigStore.shared.nextRuleID,
                                hotKey: HotKeyConfig(keyCode: 0x00, modifiers: 0x0900),
                                bundleId: "", appName: ""))
        commitRules()
    }

    /// 选应用：NSOpenPanel 限定 /Applications 起步，取 bundleId + 显示名
    private func pickApp() -> (String, String)? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择要用快捷键打开的应用"
        guard panel.runModal() == .OK, let url = panel.url,
              let bundle = Bundle(url: url), let bid = bundle.bundleIdentifier else { return nil }
        let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? url.deletingPathExtension().lastPathComponent
        return (bid, name)
    }

    private func appIcon(_ bundleId: String) -> NSImage {
        guard !bundleId.isEmpty,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return NSWorkspace.shared.icon(for: .applicationBundle)
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    @ViewBuilder private func serviceRow(_ e: TranslateEngine) -> some View {
        let enabled = svcEnabled[e.rawValue] ?? false
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(e.label).font(.system(size: 15))
                Text(e.quotaNote).font(.system(size: 12.5)).foregroundStyle(.tertiary).lineLimit(1)
                Spacer(minLength: 8)
                if e.isAvailable {
                    HandyToggle(isOn: enabled) {
                        svcEnabled[e.rawValue] = !enabled
                        ConfigStore.shared.toggleTranslate(e)
                    }
                } else {
                    Text("开发中").font(.system(size: 12.5)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .contentShape(Rectangle())

            if enabled, e != .system {
                VStack(alignment: .leading, spacing: 8) {
                    switch e {
                    case .baidu:
                        fieldRow("AppID", binding: $baiduAppID) {
                            ConfigStore.shared.setBaidu(appID: baiduAppID)
                        }
                        fieldRow("密钥", binding: $baiduKey, secure: true) {
                            ConfigStore.shared.setBaidu(key: baiduKey)
                        }
                    case .tencent:
                        fieldRow("SecretId", binding: $tencentSecretId, labelWidth: 82) {
                            ConfigStore.shared.setTencent(secretId: tencentSecretId)
                        }
                        fieldRow("SecretKey", binding: $tencentSecretKey, labelWidth: 82, secure: true) {
                            ConfigStore.shared.setTencent(secretKey: tencentSecretKey)
                        }
                    case .volc:
                        fieldRow("AccessKey", binding: $volcAccessKey, labelWidth: 82) {
                            ConfigStore.shared.setVolc(accessKey: volcAccessKey)
                        }
                        fieldRow("SecretKey", binding: $volcSecretKey, labelWidth: 82, secure: true) {
                            ConfigStore.shared.setVolc(secretKey: volcSecretKey)
                        }
                    case .zhipu:
                        fieldRow("API Key", binding: $zhipuApiKey, labelWidth: 82, secure: true) {
                            ConfigStore.shared.setZhipu(key: zhipuApiKey)
                        }
                    case .system:
                        EmptyView()
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }

            if e != .system {
                HStack(spacing: 6) {
                    Button("申请密钥教程…") { tutorialEngine = e }
                        .buttonStyle(.link).font(.system(size: 12.5))
                    if e.credentialsConfigured {
                        Text("已配置 ✓").font(.system(size: 12)).foregroundStyle(.green)
                    } else {
                        Text("未填密钥 · 按教程申请后填上方输入框").font(.system(size: 12)).foregroundStyle(.orange).lineLimit(1)
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, enabled ? 8 : 6)
            }
            if e != TranslateEngine.allCases.last {
                Divider().opacity(0.15).padding(.horizontal, 12)
            }
        }
        .opacity(e.isAvailable ? 1 : 0.6)
    }

    /// 系统翻译语言包列表：中 ↔ 每个可选目标语言一行，状态独立、点下载各自触发
    private var languagePackList: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("翻译语言包 · 中文 ↔ 目标语言").font(.system(size: 12.5)).foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(TranslateLanguage.targets) { lang in
                packRow(lang)
            }
        }
    }

    @ViewBuilder private func packRow(_ lang: TranslateLanguage) -> some View {
        let st = packStatuses[lang.id]
        HStack(spacing: 8) {
            Text("中 ↔ \(lang.label)").font(.system(size: 14.5))
            switch st {
            case .installed:
                Text("已安装").font(.system(size: 12.5)).foregroundStyle(.green)
            case .supported:
                Text("待下载").font(.system(size: 12.5)).foregroundStyle(.orange)
            case .unsupported:
                Text("此系统不支持").font(.system(size: 12.5)).foregroundStyle(.secondary)
            case nil:
                Text("检查中…").font(.system(size: 12.5)).foregroundStyle(.secondary)
            @unknown default:
                Text("未知").font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
            Spacer()
            if st == .supported {
                Button("下载") {
                    packConfig = TranslationSession.Configuration(
                        source: zh, target: Locale.Language(identifier: lang.apple))
                }
                .buttonStyle(.bordered).controlSize(.small).font(.system(size: 13))
            }
        }
        .padding(.vertical, 4)
    }

    /// 逐语言查包状态（installed=已装 / supported=可下载 / unsupported=系统不支持）
    @MainActor private func refreshPackStatuses() async {
        let av = LanguageAvailability()
        for lang in TranslateLanguage.targets {
            packStatuses[lang.id] = await av.status(from: zh, to: Locale.Language(identifier: lang.apple))
        }
    }

    // ── 语音输入：模型下载行 / 存储位置行 ──

    @ViewBuilder
    private func modelRow(_ a: ModelDownloader.Asset) -> some View {
        let phase = downloader.phases[a.id] ?? .missing
        HStack(spacing: 10) {
            Circle().fill(statusColor(phase)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.displayName).font(.system(size: 13.5))
                phaseLabel(phase, a)
            }
            Spacer(minLength: 8)
            phaseActions(phase, a)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func statusColor(_ phase: ModelDownloader.Phase) -> Color {
        switch phase {
        case .ready: return .green
        case .downloading: return .blue
        case .failed: return .orange
        case .missing: return .gray
        }
    }

    private func phaseLabel(_ phase: ModelDownloader.Phase, _ a: ModelDownloader.Asset) -> some View {
        switch phase {
        case .missing:
            return AnyView(Text("未下载 · \(a.sizeLabel)").font(.system(size: 11.5)).foregroundStyle(.secondary))
        case .downloading(let f):
            return AnyView(Text("下载中 \(Int(f * 100))% · \(a.sizeLabel)").font(.system(size: 11.5)).foregroundStyle(.secondary))
        case .ready:
            return AnyView(Text("已就绪").font(.system(size: 11.5)).foregroundStyle(.green))
        case .failed(let msg):
            return AnyView(Text(msg).font(.system(size: 11.5)).foregroundStyle(.orange))
        }
    }

    @ViewBuilder
    private func phaseActions(_ phase: ModelDownloader.Phase, _ a: ModelDownloader.Asset) -> some View {
        switch phase {
        case .downloading(let f):
            ProgressView(value: f).frame(width: 84).controlSize(.small)
            Button("取消") { downloader.cancel(a) }
                .buttonStyle(.bordered).controlSize(.small).font(.system(size: 12))
        case .ready:
            Button("删除") { downloader.delete(a) }
                .buttonStyle(.bordered).controlSize(.small).font(.system(size: 12))
        case .failed:
            Button("重试") { downloader.download(a) }
                .buttonStyle(.bordered).controlSize(.small).font(.system(size: 12))
        case .missing:
            Button("下载") { downloader.download(a) }
                .buttonStyle(.bordered).controlSize(.small).font(.system(size: 12))
        }
    }

    private var storageRow: some View {
        HStack(spacing: 8) {
            Text("存储位置").font(.system(size: 13.5))
            Text(voiceModelDir)
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            Button("更改") {
                let p = NSOpenPanel()
                p.canChooseFiles = false
                p.canChooseDirectories = true
                p.canCreateDirectories = true
                p.message = "选择语音模型存放目录"
                if p.runModal() == .OK, let url = p.url {
                    ConfigStore.shared.setVoiceModelDir(url.path)
                    voiceModelDir = ConfigStore.shared.voiceModelDirPath
                    downloader.refreshAvailability()
                }
            }
            .buttonStyle(.link).font(.system(size: 12))
            Button("Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: voiceModelDir)])
            }
            .buttonStyle(.link).font(.system(size: 12))
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t).font(.system(size: 15, weight: .bold))
    }

    private func hotKeyRow(label: String, binding: Binding<HotKeyConfig>,
                           error: String?, onChange: @escaping (HotKeyConfig) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.system(size: 15))
                Spacer()
                KeyRecorder(value: binding, onChange: onChange, axLabel: "\(label)快捷键")
            }
            if let error {
                Text(error).font(.system(size: 12.5)).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 6)
    }

    /// 两列紧凑版（快捷键网格用）：13 号字、小间距
    private func hotKeyCell(label: String, binding: Binding<HotKeyConfig>,
                            error: String?, onChange: @escaping (HotKeyConfig) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(label).font(.system(size: 13)).lineLimit(1)
                Spacer(minLength: 4)
                KeyRecorder(value: binding, onChange: onChange, axLabel: "\(label)快捷键")
            }
            if let error {
                Text(error).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func fieldRow(_ label: String, binding: Binding<String>, labelWidth: CGFloat = 60,
                          secure: Bool = false, commit: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Text(label).font(.system(size: 14.5)).frame(width: labelWidth, alignment: .leading)
            if secure {
                // 密钥行用 SecureField（阶段3#14：内容打码，防旁人瞥屏；输入逻辑与 TextField 全同）
                SecureField("", text: binding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14.5))
                    .onChange(of: binding.wrappedValue) { _ in commit() }
            } else {
                TextField("", text: binding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 14.5))
                    .onChange(of: binding.wrappedValue) { _ in commit() }
            }
        }
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .init("shunshou.hotkeysChanged"), object: nil)
    }
}

// ── 快捷键录制控件 ──

/// NSViewRepresentable 包装：点击进入录制态，按下组合键即提交（Esc 取消）。
struct KeyRecorder: NSViewRepresentable {
    @Binding var value: HotKeyConfig
    var onChange: (HotKeyConfig) -> Void
    var axLabel = "快捷键"

    func makeNSView(context: Context) -> KeyRecorderButton {
        let v = KeyRecorderButton(value: value)
        v.axLabel = axLabel
        v.onChange = { hk in
            value = hk
            onChange(hk)
        }
        return v
    }

    func updateNSView(_ v: KeyRecorderButton, context: Context) {
        v.axLabel = axLabel
        if !v.recording, v.value != value {
            v.value = value
            v.needsDisplay = true
        }
    }

    static func dismantleNSView(_ v: KeyRecorderButton, coordinator: ()) {
        v.stopRecording(cancelOnly: true)
    }
}

final class KeyRecorderButton: NSView {
    var value: HotKeyConfig {
        didSet { needsDisplay = true }
    }
    var onChange: ((HotKeyConfig) -> Void)?
    var axLabel = "快捷键"          // AX 标签（representable 按 row 设置）
    private(set) var recording = false
    private var monitor: Any?
    private var closeObserver: NSObjectProtocol?

    init(value: HotKeyConfig) {
        self.value = value
        super.init(frame: NSRect(x: 0, y: 0, width: 136, height: 34))
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: 136, height: 34) }
    override var acceptsFirstResponder: Bool { true }

    // ── Accessibility（自绘视图默认不进 AX 树，必须显式声明）──
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? {
        recording ? "正在录制，按新组合键" : "\(axLabel) \(value.display)"
    }
    override func accessibilityPerformPress() -> Bool {
        if recording { stopRecording(cancelOnly: true) } else { startRecording() }
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        if recording {
            NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        } else {
            NSColor.quaternaryLabelColor.setFill()
        }
        path.fill()
        if recording {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 1.5
        } else {
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
        }
        path.stroke()

        let text = recording ? "按下新组合键…" : value.display
        let color = recording ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: color,
            .paragraphStyle: para,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        (text as NSString).draw(at: CGPoint(x: (bounds.width - size.width) / 2,
                                            y: (bounds.height - size.height) / 2),
                                withAttributes: attrs)
    }

    override func mouseDown(with event: NSEvent) {
        if recording {
            stopRecording(cancelOnly: true)
        } else {
            startRecording()
        }
    }

    func startRecording() {
        guard !recording else { return }
        recording = true
        needsDisplay = true
        // 先挂起全部热键：录制中按到任何已注册键都不许触发/劫走（否则第一条规则
        // 弹出来、设置窗失焦、keyDown 进不了本窗 monitor——键录不进去的根因）
        HotKeyCenter.shared.suspendAll()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self, self.recording else { return e }
            self.handleKey(e)
            return nil   // 录制期间吃掉本窗所有键盘事件
        }
        // 悬挂兜底：设置窗 isReleasedWhenClosed=false，点红色关闭只 close 不拆
        // SwiftUI 树 → dismantleNSView 不触发。录制中被关窗 = monitor 继续吃
        // 全 app 的 keyDown、热键永久挂起。听 willClose 强制收尾；
        // stopRecording 幂等，与 dismantle 两道兜底叠加无副作用。
        if let w = window {
            closeObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: w, queue: .main
            ) { [weak self] _ in
                self?.stopRecording(cancelOnly: true)
            }
        }
    }

    private func handleKey(_ e: NSEvent) {
        if e.keyCode == UInt16(kVK_Escape) {
            stopRecording(cancelOnly: true)
            return
        }
        let mods = HotKeyDisplay.carbonMods(e.modifierFlags)
        guard mods != 0 else {
            SoundFX.play("Basso")   // 裸键做全局热键等于劫走每个该键，必须带修饰键
            return
        }
        value = HotKeyConfig(keyCode: Int(e.keyCode), modifiers: mods)
        stopRecording(cancelOnly: false)
        onChange?(value)
    }

    func stopRecording(cancelOnly: Bool) {
        recording = false
        needsDisplay = true
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        if let o = closeObserver { NotificationCenter.default.removeObserver(o); closeObserver = nil }
        HotKeyCenter.shared.resumeAll()
        _ = cancelOnly
    }
}
