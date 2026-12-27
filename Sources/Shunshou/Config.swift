import Foundation
import AppKit

// 白名单配置：持久化到 ~/Library/Application Support/Shunshou/config.json
// 首次启动自动迁移 Hammerspoon 版的 ~/.hammerspoon/shunshou_config.json（无缝切换）

// 快捷键配置：keyCode = Carbon 虚拟键码（与 NSEvent.keyCode 同一套），modifiers = Carbon 修饰掩码
struct HotKeyConfig: Codable, Equatable {
    var keyCode: Int
    var modifiers: Int   // cmdKey 0x0100 / shiftKey 0x0200 / optionKey 0x0800 / controlKey 0x1000

    static let optA = HotKeyConfig(keyCode: 0x00, modifiers: 0x0800)   // ⌥A 截图标注
    static let optS = HotKeyConfig(keyCode: 0x01, modifiers: 0x0800)   // ⌥S OCR提字
    static let optT = HotKeyConfig(keyCode: 0x11, modifiers: 0x0800)   // ⌥T 截屏翻译
    static let cmdShiftV = HotKeyConfig(keyCode: 0x09, modifiers: 0x0300)   // ⌘⇧V 剪贴板历史
    static let optV = HotKeyConfig(keyCode: 0x09, modifiers: 0x0800)   // ⌥V 语音输入
    static let optD = HotKeyConfig(keyCode: 0x02, modifiers: 0x0800)   // ⌥D 划词翻译
    static let optF = HotKeyConfig(keyCode: 0x03, modifiers: 0x0800)   // ⌥F EverySearch 即时文件搜索

    var display: String { HotKeyDisplay.string(for: self) }
}

/// 快捷启动规则：热键（可连按两下）→ 目标 app。
/// 运行中→调前台；未运行→启动。同一热键绑多条规则合法（触发时弹选择面板）。
struct LaunchRule: Codable, Equatable, Identifiable {
    var id: Int                    // 稳定自增（删中间规则不影响其他规则的身份）
    var hotKey: HotKeyConfig
    var doubleTap: Bool = false    // 需 350ms 内连按两下才触发（KM "is tapped twice"）
    var bundleId: String
    var appName: String
}

/// 贴边收纳黑名单条目：bundleId 做稳定键（APP 改名/换语言不失效），appName 仅用于面板展示
struct DockBlacklistEntry: Codable, Equatable, Identifiable {
    var bundleId: String
    var appName: String
    var id: String { bundleId }
}

struct AppConfig: Codable {
    var enabled: Bool = true        // 顺手总开关（整个产品）
    var docking: Bool? = true       // 窗口吸附组件的独立开关（Optional：旧配置缺字段不炸）
    var screenshot: Bool? = true    // 截图标注组件的独立开关（同上）
    var ocr: Bool? = true           // 截图提字（OCR）组件的独立开关（同上）
    var translate: Bool? = true     // 截屏翻译组件的独立开关（框选→识别→自动翻译）
    var textTranslate: Bool? = true // 划词翻译组件的独立开关（选中文字→热键直接翻，不截屏）
    var clipboard: Bool? = true     // 剪贴板历史组件的独立开关（轮询记录+浮窗回贴）
    var launcher: Bool? = true      // 快捷启动组件的独立开关（热键开 app）
    var apps: [String: AppEntry] = [:]   // v2 白名单已退役，仅兼容旧 json
    var dockingBlacklist: [DockBlacklistEntry]? = nil   // 贴边收纳黑名单（nil=空）：命中 APP 即便贴边也不收纳

    var captureHotKey: HotKeyConfig? = .optA   // 截图标注快捷键（缺省 ⌥A）
    var ocrHotKey: HotKeyConfig? = .optS       // OCR提字快捷键（缺省 ⌥S）
    var translateHotKey: HotKeyConfig? = .optT // 截屏翻译快捷键（缺省 ⌥T）
    var textTranslateHotKey: HotKeyConfig? = .optD  // 划词翻译快捷键（缺省 ⌥D）
    var textTranslateNearMouse: Bool? = true        // 划词结果浮窗位置：true=鼠标附近 / false=状态栏 logo 下方
    var clipboardHotKey: HotKeyConfig? = .cmdShiftV   // 剪贴板历史快捷键（缺省 ⌘⇧V）
    var clipboardSensitiveFilter: Bool? = true        // 敏感内容不记入剪贴板历史（私钥/token/终端来源；默认开，设置页可关）

    var translateEngine: String? = nil   // 旧单选字段，兼容旧 json；新逻辑看 translateServices
    var translateServices: [String: Bool]? = nil   // 服务启用表（nil=全默认：系统翻译启用）
    var baiduAppID: String? = nil
    var baiduKey: String? = nil
    var tencentSecretId: String? = nil  // 腾讯云 TMT：API 密钥管理里的 SecretId
    var tencentSecretKey: String? = nil
    var volcAccessKey: String? = nil    // 火山引擎翻译：IAM 的 AccessKey ID
    var volcSecretKey: String? = nil    // Secret AccessKey
    var zhipuApiKey: String? = nil      // 智谱开放平台 API Key（glm-4-flash 免费）
    var translateTargetLang: String? = nil   // OCR 翻译目标语言（TranslateLanguage.id，默认 "en"）
    var translateAutoCopy: Bool? = nil   // 翻译完自动复制译文（默认关，Bob 式静默出口）
    var ocrAutoCopy: Bool? = nil         // OCR 识别完自动复制原文（默认关）
    var compressMode: String? = nil      // 图片压缩落盘模式："replace"（默认）/ "saveAs"
    var launchRules: [LaunchRule]? = nil // 快捷启动规则（nil=空）
    var bigfilesDeleteMode: String? = nil // 查找大文件删除方式："trash"（默认，放废纸篓）/ "direct"（直接删除）

    // ── EverySearch（即时文件搜索，2026-12-21，详见 调研-EverySearch-20261221.md）──
    var everySearch: Bool? = true                 // 组件开关
    var everySearchHotKey: HotKeyConfig? = .optF  // 快捷键（缺省 ⌥F；⌥A/S/T/D/V、⌘⇧V 已占）
    var everySearchScope: String? = nil           // 索引范围："home"（默认，用户文件夹）/ "disk"（整个磁盘）

    // ── 语音输入（v22 MVP：本地 SenseVoice + 标点 + 词表替换，详见 工具/语音输入调研-20261115.md）──
    var voice: Bool? = true                       // 语音输入组件开关
    var voiceInputMode: String? = "card"          // 输入方式："direct"=识别完直接打进光标处 / "card"=出卡片确认（训练模式养词表）
    var voiceAutoSend: Bool? = true               // 直打模式：按回车结束录音后自动补发回车（识别文本直接发出去，聊天场景）；关=只结束不发
    var voiceHotKey: HotKeyConfig? = .optV        // 语音输入快捷键（缺省 ⌥V，toggle 模式：按一下录音/再按结束）
    // 默认 10 分钟（2026-11-16 改）：精准模型 740MB 常驻曾把 16GB 机器推到 swap 卡死；
    // 0=永不释放（旧默认，仅对极速档合理）。重载已后台化，释放再用的代价只是第一句稍等。
    var voiceReleaseMinutes: Int? = 10
    var voiceReleaseMigrated: Bool? = nil         // 一次性迁移标记：老配置固化的 0 抬到 10（见 init）
    var voiceModelDir: String? = nil              // 模型目录，nil=默认 ~/Library/Application Support/Shunshou/models（本机可指 A4 模型库）
    var voiceRecognizerKind: String? = nil        // 识别模型："sensevoice"=极速（默认）/ "firered"=精准 FireRedASR2 CTC（2026-11-16 双模型，CER 约减半慢几倍）
    var voiceMicUID: String? = nil                // 麦克风设备 UID；nil=跟随系统默认输入（2026-11-16 语音选麦克风）

    struct AppEntry: Codable {
        var on: Bool
    }
}

final class ConfigStore {
    static let shared = ConfigStore()

    private(set) var cfg: AppConfig
    private let url: URL
    private let queue = DispatchQueue(label: "shunshou.config")

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shunshou", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("config.json")

        if let data = try? Data(contentsOf: url) {
            if let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) {
                cfg = decoded
                migrateVoiceRelease()
            } else {
                // 读自愈（阶段 2）：文件存在但 decode 失败（外部工具改坏/磁盘问题）——
                // 先留档再回默认值，绝不静默覆盖用户配置，事后可抢救对比。
                let stamp = Self.stamp()
                let archive = dir.appendingPathComponent("config.json.corrupt-\(stamp)")
                if (try? FileManager.default.moveItem(at: url, to: archive)) != nil {
                    Log.e("config.json 损坏（decode 失败），已留档 \(archive.lastPathComponent)，本次启动落默认配置")
                } else {
                    Log.e("config.json 损坏（decode 失败）且留档失败，本次启动落默认配置")
                }
                cfg = AppConfig()
            }
        } else if let migrated = ConfigStore.migrateHammerspoon() {
            cfg = migrated
            migrateVoiceRelease()
            save()
            Log.i("已迁移 Hammerspoon 版白名单：\(migrated.apps.count) 个应用")
        } else {
            cfg = AppConfig()   // 首次启动，无配置文件
        }
    }

    /// 留档时间戳：config.json.corrupt-2026-12-24-093000
    private static func stamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f.string(from: Date())
    }

    /// 一次性迁移（2026-11-16）：老配置里固化的是旧默认 0（永不释放）——精准模型 740MB
    /// 常驻曾把 16GB 机器推到 swap 卡死，抬到 10 分钟。只跑一次；之后用户显式选 0 不再动。
    private func migrateVoiceRelease() {
        guard cfg.voiceReleaseMigrated != true else { return }
        if cfg.voiceReleaseMinutes ?? 10 == 0 { cfg.voiceReleaseMinutes = 10 }
        cfg.voiceReleaseMigrated = true
        save()
    }

    private static func migrateHammerspoon() -> AppConfig? {
        let hs = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".hammerspoon/shunshou_config.json")
        guard let data = try? Data(contentsOf: hs),
              let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else { return nil }
        return decoded
    }

    /// 写盘失败脏标记：true = 上次落盘失败，本次落盘同时是补写。
    /// 只在写盘 queue 线程读写（阶段5 收敛：此前调用线程读+queue 写，跨线程）。
    private var dirty = false
    /// 防抖标记：主线程独占（save/flush 都在主线程调）
    private var savePending = false

    /// 落盘防抖（阶段5）：设置页连点开关/拖滑块时每次 save 全量写盘 → 0.5s 窗口内合并成一次。
    /// 快照在落盘时刻才取（全量、必是最新），窗口内任何后续变更天然并入同一次写入。
    func save() {
        guard !savePending else { return }   // 已排程：后续变更由那次写入一并落盘
        savePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.savePending = false
            self.writeToDisk()
        }
    }

    /// 同步落盘兜底（applicationWillTerminate 调）：防抖窗口内退出不丢最后一笔变更。
    /// 写盘 queue 是异步的，terminate 后可能来不及跑 → 这里同步写。重复写无害（全量幂等）。
    func flush() {
        savePending = false
        writeToDisk()
    }

    /// 快照在主线程取（cfg 契约：主线程写），写盘在串行 queue；调用线程任意。
    private func writeToDisk() {
        let snapshot = cfg
        let target = url
        queue.async {
            // 写自愈（阶段 2）：写失败留痕 + 重试一次；仍失败置脏，下次落盘全量补写
            // （每次都是全量快照，天然幂等，补写无一致性风险）
            guard let data = try? JSONEncoder().encode(snapshot) else {
                Log.e("config encode 失败（异常：数据不可序列化），本次变更未落盘")
                return   // 数据本身坏，重写无意义，不置脏
            }
            let wasDirty = self.dirty   // dirty 只在 queue 线程读写
            do {
                try data.write(to: target, options: .atomic)
                // 600 权限（阶段3#14）：配置文件只归当前用户（含热键/黑名单等偏好，不给同组/他人读）
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
                if wasDirty {
                    Log.w("config 已补写成功（此前一次落盘失败）")
                    self.dirty = false
                }
            } catch {
                Log.e("config 写盘失败：\(error.localizedDescription)，重试一次")
                do {
                    try data.write(to: target, options: .atomic)
                    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
                    if wasDirty { self.dirty = false }
                    Log.w("config 重试落盘成功")
                } catch {
                    self.dirty = true
                    Log.e("config 重试仍失败：\(error.localizedDescription)（磁盘满/权限？），已置脏标记，待下次保存补写——重启前配置只存在于内存")
                }
            }
        }
    }

    var isDockable: (String) -> Bool {
        return { [weak self] app in
            guard let self, self.cfg.enabled else { return false }
            return self.cfg.apps[app]?.on == true
        }
    }

    func setApp(_ name: String, on: Bool) {
        cfg.apps[name] = .init(on: on); save()
    }
    func removeApp(_ name: String) {
        cfg.apps.removeValue(forKey: name); save()
    }
    func toggleApp(_ name: String) {
        guard var e = cfg.apps[name] else { return }
        e.on.toggle(); cfg.apps[name] = e; save()
    }
    func toggleMaster() {
        cfg.enabled.toggle(); save()
    }
    var dockingOn: Bool { cfg.enabled && (cfg.docking ?? true) }
    func toggleDocking() {
        cfg.docking = !(cfg.docking ?? true); save()
    }

    // ── 贴边收纳黑名单（2026-12-02）：命中 APP 即便贴边也不收纳；面板「拉黑/恢复」维护 ──
    var dockingBlacklist: [DockBlacklistEntry] { cfg.dockingBlacklist ?? [] }
    func isDockBlacklisted(_ key: String) -> Bool {
        dockingBlacklist.contains { $0.bundleId == key }
    }
    func blackDockApp(bundleId key: String, appName: String) {
        var list = dockingBlacklist
        guard !list.contains(where: { $0.bundleId == key }) else { return }
        list.append(DockBlacklistEntry(bundleId: key, appName: appName))
        cfg.dockingBlacklist = list; save()
    }
    func restoreDockApp(_ key: String) {
        let rest = dockingBlacklist.filter { $0.bundleId != key }
        cfg.dockingBlacklist = rest.isEmpty ? nil : rest
        save()
    }
    var screenshotOn: Bool { cfg.enabled && (cfg.screenshot ?? true) }
    func toggleScreenshot() {
        cfg.screenshot = !(cfg.screenshot ?? true); save()
    }
    var ocrOn: Bool { cfg.enabled && (cfg.ocr ?? true) }
    func toggleOcr() {
        cfg.ocr = !(cfg.ocr ?? true); save()
    }
    var translateOn: Bool { cfg.enabled && (cfg.translate ?? true) }
    func toggleTranslateLine() {   // 组件开关（与服务启停 toggleTranslate(_:) 区分）
        cfg.translate = !(cfg.translate ?? true); save()
    }

    // ── 快捷键 ──
    var captureHotKey: HotKeyConfig { cfg.captureHotKey ?? .optA }
    func setCaptureHotKey(_ hk: HotKeyConfig) {
        cfg.captureHotKey = hk; save()
    }
    var ocrHotKey: HotKeyConfig { cfg.ocrHotKey ?? .optS }
    func setOcrHotKey(_ hk: HotKeyConfig) {
        cfg.ocrHotKey = hk; save()
    }
    var translateHotKey: HotKeyConfig { cfg.translateHotKey ?? .optT }
    func setTranslateHotKey(_ hk: HotKeyConfig) {
        cfg.translateHotKey = hk; save()
    }

    // ── 划词翻译（⌥D 选中文本直接翻，2026-11-19）──
    var textTranslateOn: Bool { cfg.enabled && (cfg.textTranslate ?? true) }
    func toggleTextTranslate() {
        cfg.textTranslate = !(cfg.textTranslate ?? true); save()
    }
    var textTranslateHotKey: HotKeyConfig { cfg.textTranslateHotKey ?? .optD }
    func setTextTranslateHotKey(_ hk: HotKeyConfig) {
        cfg.textTranslateHotKey = hk; save()
    }
    var textTranslateNearMouse: Bool { cfg.textTranslateNearMouse ?? true }
    func setTextTranslateNearMouse(_ b: Bool) {
        cfg.textTranslateNearMouse = b; save()
    }

    // ── 剪贴板历史 ──
    var clipboardOn: Bool { cfg.enabled && (cfg.clipboard ?? true) }
    func toggleClipboardLine() {
        cfg.clipboard = !(cfg.clipboard ?? true); save()
    }
    var clipboardHotKey: HotKeyConfig { cfg.clipboardHotKey ?? .cmdShiftV }
    func setClipboardHotKey(_ hk: HotKeyConfig) {
        cfg.clipboardHotKey = hk; save()
    }
    var clipboardSensitiveFilterOn: Bool { cfg.clipboardSensitiveFilter ?? true }
    func setClipboardSensitiveFilter(_ on: Bool) {
        cfg.clipboardSensitiveFilter = on; save()
    }

    // ── 翻译服务列表（Bob 式：多服务启停，生效=顺序第一个启用者）──
    var translateEngine: TranslateEngine { activeTranslateEngine }
    func isTranslateEnabled(_ e: TranslateEngine) -> Bool {
        (cfg.translateServices?[e.rawValue]) ?? (e == .system)   // 默认只启用系统翻译
    }
    func toggleTranslate(_ e: TranslateEngine) {
        var m = cfg.translateServices ?? [:]
        m[e.rawValue] = !isTranslateEnabled(e)
        cfg.translateServices = m
        save()
    }
    /// 生效引擎：按服务顺序取第一个启用的；全关则回退系统翻译
    var activeTranslateEngine: TranslateEngine {
        for e in TranslateEngine.allCases where isTranslateEnabled(e) { return e }
        return .system
    }

    // ── 翻译完自动复制译文（默认关；设置页开关）──
    var translateAutoCopy: Bool { cfg.translateAutoCopy ?? false }
    func setTranslateAutoCopy(_ b: Bool) {
        cfg.translateAutoCopy = b; save()
    }

    // ── OCR 识别完自动复制原文（默认关；设置页开关）──
    var ocrAutoCopy: Bool { cfg.ocrAutoCopy ?? false }
    func setOcrAutoCopy(_ b: Bool) {
        cfg.ocrAutoCopy = b; save()
    }
    var compressModeRaw: String { cfg.compressMode ?? "replace" }
    func setCompressMode(_ raw: String) {
        cfg.compressMode = raw; save()
    }

    // ── 查找大文件 ──
    var bigfilesDeleteModeRaw: String { cfg.bigfilesDeleteMode ?? "trash" }
    func setBigfilesDeleteMode(_ raw: String) {
        cfg.bigfilesDeleteMode = raw; save()
    }

    // ── EverySearch ──
    var everySearchOn: Bool { cfg.enabled && (cfg.everySearch ?? true) }
    func toggleEverySearch() {
        cfg.everySearch = !(cfg.everySearch ?? true); save()
    }
    var everySearchHotKey: HotKeyConfig { cfg.everySearchHotKey ?? .optF }
    func setEverySearchHotKey(_ hk: HotKeyConfig) {
        cfg.everySearchHotKey = hk; save()
    }
    var everySearchScopeRaw: String { cfg.everySearchScope ?? "home" }
    func setEverySearchScope(_ raw: String) {
        cfg.everySearchScope = raw; save()
    }

    // ── 语音输入 ──
    var voiceOn: Bool { cfg.enabled && (cfg.voice ?? true) }
    func toggleVoiceLine() {
        cfg.voice = !(cfg.voice ?? true); save()
    }
    var voiceHotKey: HotKeyConfig { cfg.voiceHotKey ?? .optV }
    func setVoiceHotKey(_ hk: HotKeyConfig) {
        cfg.voiceHotKey = hk; save()
    }
    /// 输入方式："direct"=直打光标处 / "card"=卡片确认（训练模式）
    var voiceInputModeRaw: String { cfg.voiceInputMode ?? "card" }
    func setVoiceInputMode(_ raw: String) {
        cfg.voiceInputMode = raw; save()
    }
    /// 直打模式回车结束是否自动发送（用户 2026-11-15 拍板做成设置项，默认开）
    var voiceAutoSendRaw: Bool { cfg.voiceAutoSend ?? true }
    func setVoiceAutoSend(_ on: Bool) {
        cfg.voiceAutoSend = on; save()
    }
    /// 模型空闲释放分钟数（0=永不释放；新配置默认 10，见 AppConfig 注释）
    var voiceReleaseMinutes: Int { cfg.voiceReleaseMinutes ?? 10 }
    func setVoiceReleaseMinutes(_ m: Int) {
        cfg.voiceReleaseMinutes = m; save()
        // MainActor 联动（重置空闲计时器）由调用方（SettingsWindow）调
        // VoiceEngine.shared.applyReleasePolicy()——本类无隔离，碰不得 MainActor
    }
    var voiceModelDirPath: String {
        if let p = cfg.voiceModelDir, !p.isEmpty { return p }
        return (FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shunshou/models", isDirectory: true)).path
    }
    func setVoiceModelDir(_ p: String?) {
        cfg.voiceModelDir = p; save()
    }
    /// 识别模型选择："sensevoice"=极速（默认）/ "firered"=精准（2026-11-16 双模型线）
    var voiceRecognizerKindRaw: String { cfg.voiceRecognizerKind ?? "sensevoice" }
    func setVoiceRecognizerKind(_ raw: String) {
        cfg.voiceRecognizerKind = raw; save()
    }
    /// 麦克风设备 UID；nil=跟随系统默认输入（2026-11-16 语音选麦克风线）
    var voiceMicUID: String? { cfg.voiceMicUID }
    func setVoiceMicUID(_ uid: String?) {
        cfg.voiceMicUID = uid; save()
    }

    // ── 快捷启动 ──
    var launcherOn: Bool { cfg.enabled && (cfg.launcher ?? true) }
    func toggleLauncher() {
        cfg.launcher = !(cfg.launcher ?? true); save()
    }
    var launchRules: [LaunchRule] { cfg.launchRules ?? [] }
    /// 规则变更入口：落盘 + 广播（面板徽章/设置页联动刷）。
    /// 热键重注册由调用方（MainActor）做：LauncherManager.shared.refresh()
    func setLaunchRules(_ rules: [LaunchRule]) {
        cfg.launchRules = rules; save()
        NotificationCenter.default.post(name: .init("shunshou.rulesChanged"), object: nil)
    }
    /// 新规则 id：现有最大 id + 1（删中间规则不挪别人的 id）
    var nextRuleID: Int { (cfg.launchRules?.map(\.id).max() ?? 0) + 1 }
    // ── 翻译凭据（阶段3#14 迁 Keychain）──
    // getter 先 Keychain、miss 再读旧 cfg 字段（迁移没跑/失败时兼容旧配置）；
    // setter 写 Keychain + 清 cfg 字段（config.json 从此不再新增密钥）。
    // AppConfig 里 7 个密钥字段保留仅作迁移源，不再写入。
    private static let credentialAccounts = [
        "baiduAppID", "baiduKey", "tencentSecretId", "tencentSecretKey",
        "volcAccessKey", "volcSecretKey", "zhipuApiKey",
    ]

    private func credential(_ account: String) -> String? {
        if let v = KeychainStore.get(account), !v.isEmpty { return v }
        return legacyCredential(account)
    }

    private func legacyCredential(_ account: String) -> String? {
        switch account {
        case "baiduAppID": return cfg.baiduAppID
        case "baiduKey": return cfg.baiduKey
        case "tencentSecretId": return cfg.tencentSecretId
        case "tencentSecretKey": return cfg.tencentSecretKey
        case "volcAccessKey": return cfg.volcAccessKey
        case "volcSecretKey": return cfg.volcSecretKey
        case "zhipuApiKey": return cfg.zhipuApiKey
        default: return nil
        }
    }

    private func clearLegacyCredential(_ account: String) {
        switch account {
        case "baiduAppID": cfg.baiduAppID = nil
        case "baiduKey": cfg.baiduKey = nil
        case "tencentSecretId": cfg.tencentSecretId = nil
        case "tencentSecretKey": cfg.tencentSecretKey = nil
        case "volcAccessKey": cfg.volcAccessKey = nil
        case "volcSecretKey": cfg.volcSecretKey = nil
        case "zhipuApiKey": cfg.zhipuApiKey = nil
        default: break
        }
    }

    /// 存量明文密钥 → Keychain 一次性迁移（AppDelegate 启动时调）。
    /// Keychain 写失败则保留原字段不动（下次启动再迁），不丢数据。
    func migrateCredentialsToKeychain() {
        var moved = 0, cleaned = 0
        for account in Self.credentialAccounts {
            let inChain = !(KeychainStore.get(account) ?? "").isEmpty
            let legacy = legacyCredential(account) ?? ""
            if inChain {
                if !legacy.isEmpty { clearLegacyCredential(account); cleaned += 1 }   // Keychain 是源，清残留
            } else if !legacy.isEmpty {
                guard KeychainStore.set(account, value: legacy) else {
                    Log.e("凭据 \(account) 迁移 Keychain 失败，暂留 config.json（下次启动重试）")
                    continue
                }
                clearLegacyCredential(account)
                moved += 1
            }
        }
        if moved > 0 {
            save()
            Log.i("翻译凭据已迁 Keychain（\(moved) 项），config.json 不再存密钥")
        } else if cleaned > 0 {
            save()
        }
    }

    var baiduAppID: String { credential("baiduAppID") ?? "" }
    var baiduKey: String { credential("baiduKey") ?? "" }
    func setBaidu(appID: String? = nil, key: String? = nil) {
        if let appID { writeCredential("baiduAppID", value: appID) }
        if let key { writeCredential("baiduKey", value: key) }
    }
    var tencentSecretId: String { credential("tencentSecretId") ?? "" }
    var tencentSecretKey: String { credential("tencentSecretKey") ?? "" }
    func setTencent(secretId: String? = nil, secretKey: String? = nil) {
        if let secretId { writeCredential("tencentSecretId", value: secretId) }
        if let secretKey { writeCredential("tencentSecretKey", value: secretKey) }
    }
    var volcAccessKey: String { credential("volcAccessKey") ?? "" }
    var volcSecretKey: String { credential("volcSecretKey") ?? "" }
    func setVolc(accessKey: String? = nil, secretKey: String? = nil) {
        if let accessKey { writeCredential("volcAccessKey", value: accessKey) }
        if let secretKey { writeCredential("volcSecretKey", value: secretKey) }
    }
    var zhipuApiKey: String { credential("zhipuApiKey") ?? "" }
    func setZhipu(key: String) {
        writeCredential("zhipuApiKey", value: key)
    }

    /// 凭据写入：非空写 Keychain、空删 Keychain；都清 cfg 旧字段（不再回落明文）。
    /// Keychain 写失败 → 保留 legacy 字段兜底（宁明文勿丢失），下次保存重试。
    private func writeCredential(_ account: String, value: String) {
        if value.isEmpty {
            KeychainStore.delete(account)
        } else if !KeychainStore.set(account, value: value) {
            Log.e("凭据 \(account) 写 Keychain 失败，暂留 config.json 兜底")
            switch account {   // 写失败才落回 legacy 字段
            case "baiduAppID": cfg.baiduAppID = value
            case "baiduKey": cfg.baiduKey = value
            case "tencentSecretId": cfg.tencentSecretId = value
            case "tencentSecretKey": cfg.tencentSecretKey = value
            case "volcAccessKey": cfg.volcAccessKey = value
            case "volcSecretKey": cfg.volcSecretKey = value
            case "zhipuApiKey": cfg.zhipuApiKey = value
            default: break
            }
            save()
            return
        }
        clearLegacyCredential(account)
        save()
    }
    /// OCR 翻译目标语言偏好（跨次记忆）
    var translateTargetLangID: String {
        get { cfg.translateTargetLang ?? "en" }
        set { cfg.translateTargetLang = newValue; save() }
    }
}
