import AppKit
import QuickLookUI   // QLPreviewPanel/QLPreviewItem 所在模块（新 SDK；import QuickLook 不含它们）
import SwiftUI

// ═══ 查找大文件：独立窗口（扫描目标 / 进度 / treemap + 排序列表 / 面包屑 / 删除） ═══
// 形态=图片压缩同款 Controller 单例 + NSWindow + NSHostingView。

// ─── 状态管理 ───
@MainActor
final class BigFilesManager: ObservableObject {
    static let shared = BigFilesManager()

    enum Phase: Equatable { case idle, scanning, done }
    enum ScanTarget: Hashable {
        case home          // 我的用户文件夹
        case wholeDisk     // 整个磁盘
        case custom(String)

        var title: String {
            switch self {
            case .home: return "我的用户文件夹"
            case .wholeDisk: return "整个磁盘"
            case .custom: return "自定义文件夹"
            }
        }
        var path: String {
            switch self {
            case .home: return NSHomeDirectory()
            case .wholeDisk: return "/"
            case .custom(let p): return p
            }
        }
    }

    @Published var phase: Phase = .idle
    @Published var target: ScanTarget = .home
    @Published var progressFiles = 0
    @Published var progressBytes: UInt64 = 0
    @Published var deniedCount = 0
    @Published var crossVolCount = 0
    @Published var elapsedText = ""
    @Published var root: BFNode?
    @Published var current: BFNode?
    @Published var selected: BFNode?
    @Published var needsFDA = false
    @Published var toast: String?

    private var engine: ScanEngine?
    private var startAt = 0.0
    private var timer: Timer?
    private var progressSeq = 0   // 拒绝乱序落地的旧进度快照（引擎侧 seq 单调递增）

    /// FDA 探测（保护区扫描需要全盘访问权；只扫普通文件夹不需要）
    func checkFDA() {
        needsFDA = !FDAProbe.hasAccess()
    }

    func startScan() {
        guard phase != .scanning else { return }
        checkFDA()
        phase = .scanning
        root = nil
        current = nil
        selected = nil
        topCache = []; topCacheRev = -1   // 旧树将释放，Top100/目录排行缓存一并作废
        dirCache = []; dirCacheRev = -1
        progressFiles = 0
        progressBytes = 0
        deniedCount = 0
        crossVolCount = 0
        elapsedText = ""
        let path = target.path
        var st = stat()
        stat(path, &st)
        let dev = UInt32(st.st_dev)
        let rootNode = BFNode(name: path, isDir: true, isSymlink: false, modDate: nil, dev: dev)
        let eng = ScanEngine(root: rootNode, rootDev: dev, rootPath: path)
        engine = eng
        startAt = CFAbsoluteTimeGetCurrent()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.phase == .scanning else { return }
                let t = CFAbsoluteTimeGetCurrent() - self.startAt
                self.elapsedText = String(format: "%.1f 秒", t)
            }
        }
        eng.run(onProgress: { [weak self] f, b, d, sq in
            guard let self, sq > self.progressSeq else { return }   // Task 并发派发不保序，旧快照丢弃
            self.progressSeq = sq
            self.progressFiles = f
            self.progressBytes = b
            self.deniedCount = d
        }, onDone: { [weak self] rootNode, denied, crossVol in
            guard let self else { return }
            self.timer?.invalidate()
            self.timer = nil
            let t = CFAbsoluteTimeGetCurrent() - self.startAt
            self.root = rootNode
            self.current = rootNode
            self.phase = .done
            self.deniedCount = denied
            self.crossVolCount = crossVol
            self.elapsedText = String(format: "%.1f 秒", t)
            self.lastScanDate = Date()
            // 顶栏终值以树聚合为准（进度快照受节拍+乱序影响，可能停在扫描中途）
            self.progressFiles = rootNode.fileCount
            self.progressBytes = rootNode.subtreeSize
        })
    }

    func cancelScan() {
        engine?.cancel()
    }

    func drill(_ node: BFNode) {
        current = node
        selected = nil
    }

    // ── 删除（2026-11-15 用户拍板加回：默认放废纸篓，设置里可切"直接删除"） ──
    enum DeleteMode { case trash, direct }

    /// 删除方式（Config.bigfilesDeleteMode；缺省=废纸篓）
    var deleteMode: DeleteMode {
        ConfigStore.shared.cfg.bigfilesDeleteMode == "direct" ? .direct : .trash
    }

    /// 系统目录红线：这些前缀下的条目不允许删（含 /Applications 与 /Library 系统 app；
    /// 用户 home 全域允许——废纸篓模式可恢复，直接删除模式另有确认弹窗）
    private static let forbiddenPrefixes = ["/System", "/usr", "/bin", "/sbin", "/private",
                                            "/etc", "/var", "/dev", "/Volumes", "/Library",
                                            "/opt", "/cores", "/home", "/net", "/Applications"]

    @Published var treeRev = 0   // 删除成功后 +1：触发 treemap/列表重算布局

    // ── MVP2：Top 100 排行 + 扫描时间戳（内存缓存，2026-11-15 用户拍板）──
    @Published var lastScanDate: Date?   // 本次数据来自何时（关窗不清内存，重开窗口显示旧数据+此提醒）

    private var topCache: [BFNode] = []
    private var topCacheRev = -1
    private var dirCache: [BFNode] = []
    private var dirCacheRev = -1

    /// 全扫描树文件大小排行前 N（treeRev 作缓存键：扫描/删除后自动失效）
    func topFiles(limit: Int = 100) -> [BFNode] {
        guard let root else { return [] }
        if topCacheRev != treeRev {
            var files: [BFNode] = []
            dfsFiles(root, into: &files)
            files.sort { $0.subtreeSize > $1.subtreeSize }
            topCache = files
            topCacheRev = treeRev
        }
        return Array(topCache.prefix(limit))
    }

    /// 目录聚合排行前 N（v21）："哪个文件夹最占空间"——子树大小降序，treeRev 缓存键同上
    func topDirs(limit: Int = 100) -> [BFNode] {
        guard let root else { return [] }
        if dirCacheRev != treeRev {
            var dirs: [BFNode] = []
            dfsDirs(root, into: &dirs)
            dirs.sort { $0.subtreeSize > $1.subtreeSize }
            dirCache = dirs
            dirCacheRev = treeRev
        }
        return Array(dirCache.prefix(limit))
    }

    private func dfsDirs(_ n: BFNode, into out: inout [BFNode]) {
        for c in n.children {
            if c.isDir { out.append(c) }
            dfsDirs(c, into: &out)
        }
    }

    /// 子树内指定类型（nil=全部）的文件，按大小降序（类型筛选的扁平视图；不截断，
    /// 2026-11-15 对账教训：截断会让 note 显示假计数——全盘视频近 9 万全被顶到 2000）
    func matches(_ kind: FileKind?, under node: BFNode) -> [BFNode] {
        var files: [BFNode] = []
        dfsFiles(node, into: &files)
        if let kind { files.removeAll { $0.kind != kind } }
        files.sort { $0.subtreeSize > $1.subtreeSize }
        return files
    }

    private func dfsFiles(_ n: BFNode, into out: inout [BFNode]) {
        if !n.isDir && !n.isSymlink { out.append(n) }
        for c in n.children { dfsFiles(c, into: &out) }
    }

    func isDeletable(_ node: BFNode) -> Bool {
        guard node.parent != nil else { return false }   // 扫描根不给删
        let p = node.fullPath()
        return !Self.forbiddenPrefixes.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    func delete(_ node: BFNode) {
        let mode = deleteMode
        let sizeText = ByteCountFormatter.string(fromByteCount: Int64(node.subtreeSize), countStyle: .file)
        let alert = NSAlert()
        alert.messageText = "删除「\(node.displayName)」？"
        if mode == .trash {
            alert.informativeText = "将移动到废纸篓（\(sizeText)），可随时从废纸篓恢复。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "移到废纸篓")
        } else {
            alert.informativeText = "将永久删除（\(sizeText)），不可恢复！"
            alert.alertStyle = .critical
            alert.addButton(withTitle: "永久删除")
        }
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let url = URL(fileURLWithPath: node.fullPath())
        do {
            if mode == .trash {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } else {
                try FileManager.default.removeItem(at: url)
            }
            node.detach()
            root?.aggregate()
            selected = nil
            treeRev += 1
            toast = mode == .trash ? "已移到废纸篓：\(node.displayName)" : "已删除：\(node.displayName)"
        } catch {
            toast = "删除失败：\(error.localizedDescription)"
        }
    }

    func goUp() {
        if let p = current?.parent { drill(p) }
    }

    /// SIP/系统目录红线已随「删除功能」移除（2026-11-14 用户拍板：只做可视化+Finder 引导，删除留给用户在 Finder 做）

    func reveal(_ node: BFNode) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: node.fullPath())])
    }

    func copyPath(_ node: BFNode) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(node.fullPath(), forType: .string)
    }
}

// ═══ 已知目录知识库：给用户一句"这是什么/能不能清"（2026-11-14 用户构想：删除留给用户，工具负责解释） ═══
struct KnownDirInfo {
    enum Level { case safe, careful, never }   // 可放心清 / 看情况 / 别动
    let title: String
    let detail: String
    let level: Level
    var levelText: String {
        switch level {
        case .safe: return "可放心清"
        case .careful: return "清前想想"
        case .never: return "别动它"
        }
    }
    var levelColor: Color {
        switch level {
        case .safe: return Color(hue: 0.35, saturation: 0.55, brightness: 0.75)
        case .careful: return Color(hue: 0.09, saturation: 0.62, brightness: 0.85)
        case .never: return Color(hue: 0.98, saturation: 0.55, brightness: 0.78)
        }
    }
}

enum KnownDirs {
    /// 按节点名匹配（目录/文件名精确段），覆盖常见占空间大户
    static let byName: [String: KnownDirInfo] = [
        "Caches": .init(title: "应用缓存",
                        detail: "App 临时缓存，删内容会自动重建；Apple 自家的 com.apple.* 缓存别动",
                        level: .safe),
        "Logs": .init(title: "日志文件",
                      detail: "应用运行日志，排障才需要，一般可清",
                      level: .safe),
        "DerivedData": .init(title: "Xcode 编译缓存",
                             detail: "Xcode 中间产物（常占 10-50GB），删后下次编译重新生成",
                             level: .safe),
        "DeviceSupport": .init(title: "真机调试符号",
                               detail: "Xcode 对各 iOS 版本的符号缓存，旧系统版本的可删",
                               level: .safe),
        "CoreSimulator": .init(title: "iOS 模拟器",
                               detail: "模拟器实例与运行时（可达几十GB），不开发 iOS 可清理",
                               level: .safe),
        "Archives": .init(title: "Xcode 归档",
                          detail: "发布过的 App 包与符号（含 dSYM），崩溃解析要用，清前确认",
                          level: .careful),
        "CocoaPods": .init(title: "CocoaPods 缓存",
                           detail: "iOS 依赖包缓存，删后 pod install 重新下载",
                           level: .safe),
        "node_modules": .init(title: "Node 依赖包",
                              detail: "项目依赖，删后 npm install 重建；老项目的大头",
                              level: .safe),
        ".venv": .init(title: "Python 虚拟环境",
                       detail: "可随时重建（pip install -r requirements.txt）",
                       level: .safe),
        "venv": .init(title: "Python 虚拟环境",
                      detail: "可随时重建（pip install -r requirements.txt）",
                      level: .safe),
        ".Trash": .init(title: "废纸篓",
                        detail: "已删除待清空的文件，清空废纸篓即释放",
                        level: .safe),
        "Downloads": .init(title: "下载文件夹",
                           detail: "下载堆积地，30 天没动的基本可以忘了",
                           level: .careful),
        "Containers": .init(title: "App 沙盒数据",
                            detail: "各 App 的本体数据（含聊天记录等），清前确认内容",
                            level: .careful),
        "com.tencent.xinWechat": .init(title: "微信数据",
                                       detail: "聊天记录与收发文件缓存，删了丢聊天记录",
                                       level: .careful),
        "com.tencent.xinWeisoft": .init(title: "微信数据",
                                        detail: "聊天记录与收发文件缓存（旧版路径），删了丢聊天记录",
                                        level: .careful),
        "com.tencent.qq": .init(title: "QQ 数据",
                                detail: "聊天记录与接收文件，删了丢聊天记录",
                                level: .careful),
        "Group Containers": .init(title: "App 共享数据",
                                  detail: "同开发商 App 的共享数据，清前确认",
                                  level: .careful),
        "Application Support": .init(title: "应用数据",
                                     detail: "App 配置与数据（数据库/索引等），动了可能丢设置",
                                     level: .careful),
        "Mail": .init(title: "邮件本地副本",
                      detail: "邮件已同步在服务器，本地副本可重建",
                      level: .careful),
        "Docker.raw": .init(title: "Docker 磁盘镜像",
                            detail: "Docker 虚拟磁盘，删了容器全没；用 docker system prune 回收",
                            level: .careful),
        ".git": .init(title: "Git 版本历史",
                      detail: "项目的全部提交历史，删了无法恢复",
                      level: .never),
        "Mobile Documents": .init(title: "iCloud 云盘",
                                  detail: "iCloud 同步内容，本地删了云端也删",
                                  level: .never),
        "Photos Library.photoslibrary": .init(title: "照片图库",
                                              detail: "照片库本体，动了丢照片",
                                              level: .never),
    ]

    static func lookup(_ node: BFNode) -> KnownDirInfo? {
        byName[node.name]
    }
}

// ─── 窗口 ───
@MainActor
final class BigFilesWindowController {
    static let shared = BigFilesWindowController()
    private var window: NSWindow?
    private var spaceMonitor: Any?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // 子类化窗口：Quick Look 面板沿 responder chain 找 controller，
        // SwiftUI 视图链的尽头就是 NSWindow（accepts/begin/end 三件套在 BigFilesWindow）
        let w = BigFilesWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 640),
                               styleMask: [.titled, .closable, .resizable, .miniaturizable],
                               backing: .buffered, defer: false)
        w.title = "查找大文件"
        w.isReleasedWhenClosed = false
        w.minSize = NSSize(width: 720, height: 480)
        // 禁掉 NSHostingController 的自动改窗（默认按 SwiftUI 内容 fittingSize 收缩窗口，
        // 实测 940×640 被压到 minSize 720×480，topBar 顶进标题栏造成遮挡）
        let hosting = NSHostingController(rootView: BigFilesView())
        if #available(macOS 13.0, *) { hosting.sizingOptions = [] }
        w.contentViewController = hosting
        w.setContentSize(NSSize(width: 940, height: 640))   // 强制（hosting constraint 会把窗口塌到 minSize）
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        w.setContentSize(NSSize(width: 940, height: 640))   // makeKey 后再钉一次
        w.center()
        installSpaceMonitor()
    }

    /// 空格键 = Quick Look 预览选中项（Finder 手感，2026-11-15 用户拍板）。
    /// local monitor 是本项目 borderless/titled 窗键盘的成熟通道（v15 坑2 同款）；
    /// QL 面板自己是 key window 时事件交回它的 delegate handleEvent（空格/Esc 关闭）。
    private func installSpaceMonitor() {
        guard spaceMonitor == nil else { return }
        spaceMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { ev in
            guard ev.keyCode == 49,                      // 空格
                  !(NSApp.keyWindow is QLPreviewPanel),  // QL 面板 key 时让它自己处理
                  let w = BigFilesWindowController.shared.window,
                  w.isKeyWindow,
                  let sel = BigFilesManager.shared.selected else { return ev }
            BigFilesQLController.shared.show(sel)
            return nil                                    // 吃掉事件
        }
    }
}

// ─── Quick Look 空格预览（系统 QLPreviewPanel = Finder 空格预览本尊，全类型通吃） ───
// ⚠️ dataSource 无状态化：每次面板询问时现取 mgr.selected（存 item 会粘滞旧选中——
// 实测面板显示上一次内容，因为 QLPreviewPanel 全局单例会保留上次会话的条目）
@MainActor
final class BigFilesQLController: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = BigFilesQLController()

    func show(_ node: BFNode) {
        NSApp.activate(ignoringOtherApps: true)
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.makeKeyAndOrderFront(nil)   // 触发 responder chain → BigFilesWindow.begin 挂 datasource
        DispatchQueue.main.async { panel.reloadData() }
    }

    private var currentNode: BFNode? { BigFilesManager.shared.selected }

    // QLPreviewPanelDataSource/Delegate：协议要求 nonisolated；面板回调系统保证主线程调，
    // 方法体 assumeIsolated 回 MainActor 域（阶段5 Swift 6 化）
    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { currentNode == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        MainActor.assumeIsolated {
            guard let n = currentNode else { return nil }
            return NSURL(fileURLWithPath: n.fullPath()) as QLPreviewItem   // NSURL 天然 conforms
        }
    }

    // 面板为 key 时空格(49)/Esc(53) 关闭回窗口
    nonisolated func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        MainActor.assumeIsolated {
            if event.type == .keyDown && (event.keyCode == 49 || event.keyCode == 53) {
                panel.orderOut(nil)
                return true
            }
            return false
        }
    }
}

// ─── BigFiles 专用窗口：Quick Look 面板 controller 三件套 ───
// 面板自己沿 responder chain 找第一个 acceptsPreviewPanelControl=true 的对象；
// SwiftUI 内容视图不在链上，但链的尽头是 NSWindow——子类化窗口即可接管（勿手动调 begin/end）。
final class BigFilesWindow: NSWindow {
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = BigFilesQLController.shared
        panel.delegate = BigFilesQLController.shared
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

// ─── 主视图 ───
struct BigFilesView: View {
    @ObservedObject private var mgr = BigFilesManager.shared

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.5)
            if mgr.needsFDA { fdaBanner }
            switch mgr.phase {
            case .idle:
                emptyState
            case .scanning:
                scanningState
            case .done:
                if let cur = mgr.current {
                    content(cur)
                } else {
                    emptyState
                }
            }
            Divider().opacity(0.5)
            bottomBar
        }
        .frame(minWidth: 720, minHeight: 480)
        .overlay(alignment: .bottom) {
            if let t = mgr.toast {
                Text(t)
                    .font(.system(size: 12))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
                    .padding(.bottom, 46)
                    .onAppear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
                            withAnimation { mgr.toast = nil }
                        }
                    }
                    .transition(.opacity)
            }
        }
        .onAppear { mgr.checkFDA() }
    }

    // 顶栏：目标选择 + 扫描/取消 + 状态摘要
    private var topBar: some View {
        HStack(spacing: 10) {
            Text("扫描").font(.system(size: 12)).foregroundStyle(.secondary)
            Picker("", selection: $mgr.target) {
                Text(BigFilesManager.ScanTarget.home.title).tag(BigFilesManager.ScanTarget.home)
                Text(BigFilesManager.ScanTarget.wholeDisk.title).tag(BigFilesManager.ScanTarget.wholeDisk)
            }
            .pickerStyle(.segmented).frame(width: 240)
            .onChange(of: mgr.target) { _ in mgr.checkFDA() }

            Button("选择文件夹…") {
                let p = NSOpenPanel()
                p.canChooseDirectories = true
                p.canChooseFiles = false
                p.allowsMultipleSelection = false
                if p.runModal() == .OK, let url = p.url {
                    mgr.target = .custom(url.path)
                    mgr.startScan()
                }
            }
            .controlSize(.small)

            if mgr.phase == .scanning {
                Button("取消") { mgr.cancelScan() }
                    .controlSize(.small)
                Spacer()
                Text("已扫 \(mgr.progressFiles) 项 · \(ByteCountFormatter.string(fromByteCount: Int64(mgr.progressBytes), countStyle: .file)) · \(mgr.elapsedText)")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .monospacedDigit()
                ProgressView().controlSize(.small)
            } else {
                Button(mgr.phase == .done ? "重新扫描" : "开始扫描") { mgr.startScan() }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                Spacer()
                if mgr.phase == .done {
                    Text("扫了 \(mgr.elapsedText) · \(mgr.progressFiles) 项 · \(ByteCountFormatter.string(fromByteCount: Int64(mgr.progressBytes), countStyle: .file))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .monospacedDigit()
                    // 内存缓存提醒：关窗不清数据，重开显示上回结果（可能已有新文件）
                    if let d = mgr.lastScanDate {
                        Text("数据来自\(Self.relFmt.localizedString(for: d, relativeTo: Date()))，点「重新扫描」更新")
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private var fdaBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("扫描「我的用户文件夹/整个磁盘」的部分隐藏区域（Library 等）需要全盘访问权限，未授权时这部分会被跳过")
                .font(.system(size: 11))
            Spacer()
            Button("去授权") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
                    NSWorkspace.shared.open(url)
                }
            }.buttonStyle(.link).font(.system(size: 11))
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .background(Color.orange.opacity(0.09))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "magnifyingglass.chart.bar")
                .font(.system(size: 44)).foregroundStyle(.secondary.opacity(0.6))
            Text("看看磁盘空间都被什么占了").font(.system(size: 14, weight: .medium))
            Text("选扫描范围点「开始扫描」· 方块越大占得越多 · 点行选中看说明，点 ▸ 展开看里面 · 双击进入文件夹 · 选中按空格预览")
                .font(.system(size: 11.5)).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("扫描我的用户文件夹") {
                    mgr.target = .home
                    mgr.startScan()
                }
                Button("扫描整个磁盘") {
                    mgr.target = .wholeDisk
                    mgr.startScan()
                }
            }
            .controlSize(.small)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var scanningState: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "externaldrive.badge.timemachine")
                .font(.system(size: 36)).foregroundStyle(.secondary.opacity(0.6))
            Text("正在扫描「\(mgr.target.title)」…")
                .font(.system(size: 13, weight: .medium))
            Text("已扫 \(mgr.progressFiles) 项 · \(ByteCountFormatter.string(fromByteCount: Int64(mgr.progressBytes), countStyle: .file)) · \(mgr.elapsedText)")
                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
            Text("全盘扫描视文件数量约需十几秒到一分钟，期间可随时取消")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // 主区：左 treemap + 右排序列表，顶部面包屑
    private func content(_ cur: BFNode) -> some View {
        VStack(spacing: 0) {
            breadcrumb(cur)
            HSplitView {
                TreemapView(node: cur, selected: mgr.selected,
                            onTap: { n in
                                // 单击选中；已选中再单击同一文件夹=进入（两下进入，符合直觉）
                                if n.isDir {
                                    if mgr.selected === n { mgr.drill(n) } else { mgr.selected = n }
                                } else { mgr.selected = n }
                            },
                            onDoubleTap: { n in
                                if n.isDir { mgr.drill(n) } else { mgr.reveal(n) }
                            })
                    .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
                BFFileList(node: cur)
                    .frame(minWidth: 340, idealWidth: 380, maxWidth: 520, maxHeight: .infinity)
            }
            .padding(.horizontal, 10).padding(.bottom, 6)
        }
    }

    /// 相对时间（"10分钟前"）——缓存数据提醒用
    static let relFmt: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private func breadcrumb(_ cur: BFNode) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                let chain = cur.breadcrumb()
                ForEach(Array(chain.enumerated()), id: \.offset) { i, crumb in
                    if i > 0 {
                        Text("›").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    Button {
                        mgr.drill(crumb)
                    } label: {
                        Text(crumb.displayName)
                            .font(.system(size: 11, weight: i == chain.count - 1 ? .semibold : .regular))
                            .foregroundStyle(i == chain.count - 1 ? Color.primary : Color.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                }
                if cur.deniedInside {
                    Text("（部分目录无权限已跳过）").font(.system(size: 10)).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 6)
    }

    // 底栏：选中信息 + 删除/Finder 引导 + 已知目录说明
    private var bottomBar: some View {
        HStack(spacing: 10) {
            if let sel = mgr.selected {
                Image(systemName: kindIcon(sel)).font(.system(size: 12)).foregroundStyle(sel.kind.colorForDisplay)
                Text(sel.displayName).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Text(ByteCountFormatter.string(fromByteCount: Int64(sel.subtreeSize), countStyle: .file))
                    .font(.system(size: 12)).foregroundStyle(.secondary).monospacedDigit()
                if let info = KnownDirs.lookup(sel) {
                    Text(info.levelText)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(info.levelColor.opacity(0.16)))
                        .foregroundStyle(info.levelColor)
                    Text(info.title + " · " + info.detail)
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Text("空格预览").font(.system(size: 10)).foregroundStyle(.tertiary)
                Button("Finder 显示") { mgr.reveal(sel) }.controlSize(.small)
                if mgr.isDeletable(sel) {
                    Button(role: .destructive) { mgr.delete(sel) } label: {
                        Label("删除", systemImage: "trash")
                    }.controlSize(.small)
                }
            } else {
                if let cur = mgr.current {
                    Text("\(cur.displayName)：\(cur.fileCount) 个文件 · \(cur.dirCount) 个文件夹 · \(ByteCountFormatter.string(fromByteCount: Int64(cur.subtreeSize), countStyle: .file))")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    private func kindIcon(_ n: BFNode) -> String {
        switch n.kind {
        case .folder: return "folder.fill"
        case .app: return "app.fill"
        case .video: return "film.fill"
        case .audio: return "music.note"
        case .image: return "photo.fill"
        case .archive: return "doc.zipper"
        case .doc: return "doc.text.fill"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .other: return "doc.fill"
        }
    }
}

// ─── 排序列表（文件夹/文件混合按大小降序；文件夹大小=子树聚合） ───
struct BFFileList: View {
    let node: BFNode
    @ObservedObject private var mgr = BigFilesManager.shared

    enum SortKey: String, CaseIterable, Identifiable {
        case name = "名称", size = "大小", date = "修改时间"
        var id: String { rawValue }
    }
    struct Row {
        let node: BFNode
        let depth: Int          // 0=当前层，>0=展开出来的子层（缩进）
    }
    @State private var sortKey: SortKey = .size
    @State private var ascending = false
    @State private var expandedIDs: Set<ObjectIdentifier> = []   // 已展开目录（树形展开，2026-11-14 用户点名）

    // MVP2（2026-11-15 用户拍板）：视图模式 + 类型筛选；v21 加目录聚合（哪个文件夹最占空间）
    enum ListMode: String, CaseIterable { case tree = "层级", dirs = "目录", top = "Top 100" }
    @State private var listMode: ListMode = .tree
    @State private var kindFilter: FileKind? = nil   // nil=全部类型
    private static let filterKinds: [FileKind] = [.video, .image, .audio, .archive, .doc, .app, .code, .other]

    /// 四态显示：树形（层级+无筛选）/ 类型筛选（当前子树扁平）/ 目录聚合 / Top100（全树排行，可叠筛选）
    private enum DisplayMode { case treeFlat, flatFilter, dirs, top }
    private var displayMode: DisplayMode {
        switch listMode {
        case .top: return .top
        case .dirs: return .dirs
        case .tree: return kindFilter == nil ? .treeFlat : .flatFilter
        }
    }

    private func sortKids(_ c: [BFNode]) -> [BFNode] {
        let r: [BFNode]
        switch sortKey {
        case .name: r = c.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: r = c.sorted { $0.subtreeSize > $1.subtreeSize }
        case .date: r = c.sorted { ($0.modDate ?? .distantPast) > ($1.modDate ?? .distantPast) }
        }
        return ascending ? r.reversed() : r
    }

    /// 展开树扁平化：当前层 + 已展开目录的子层递归（每层内部各自按 sortKey 排）
    private var rows: [Row] {
        var out: [Row] = []
        flatten(node, depth: 0, into: &out)
        return out
    }

    private func flatten(_ parent: BFNode, depth: Int, into out: inout [Row]) {
        for k in sortKids(parent.children) {
            out.append(Row(node: k, depth: depth))
            if k.isDir && !k.children.isEmpty && expandedIDs.contains(k.objectIdentifier) {
                flatten(k, depth: depth + 1, into: &out)
            }
        }
    }

    private func toggleExpand(_ n: BFNode) {
        let id = n.objectIdentifier
        if expandedIDs.contains(id) {
            expandedIDs.remove(id)
        } else {
            expandedIDs.insert(id)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            modeBar
            Divider().opacity(0.5)
            switch displayMode {
            case .treeFlat:
                treeContent
            case .flatFilter:
                let note = "「\(kindFilter!.label)」在「\(node.displayName)」内"
                flatList(mgr.matches(kindFilter, under: node), note: note, withRank: false)
            case .dirs:
                dirList
            case .top:
                let files = mgr.topFiles().filter { kindFilter == nil || $0.kind == kindFilter }
                flatList(files, note: "整个扫描范围最大的文件", withRank: true)
            }
        }
        .background(Color.primary.opacity(0.02))
    }

    /// 模式切换（层级/目录/Top 100）+ 类型筛选 chips（目录聚合与类型无关，不显示）
    /// 2026-11-15 用户报"分类后面显示不全"——chips 原在横向 ScrollView 里被藏进滚动区，
    /// 改独立一行自然排布（9 个 chip ≈400px，窗最小 720 放得下），不再截断
    private var modeBar: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("", selection: $listMode) {
                ForEach(ListMode.allCases, id: \.self) { m in Text(m.rawValue).tag(m) }
            }
            .pickerStyle(.segmented).controlSize(.small)
            .labelsHidden()
            .frame(width: 172)
            if listMode != .dirs {
                HStack(spacing: 5) {
                    chip(nil, "全部")
                    ForEach(Self.filterKinds, id: \.self) { k in chip(k, k.label) }
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func chip(_ k: FileKind?, _ label: String) -> some View {
        let on = kindFilter == k
        return Button {
            kindFilter = k
        } label: {
            Text(label)
                .font(.system(size: 10.5, weight: on ? .semibold : .regular))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Capsule().fill(on ? AnyShapeStyle(Color.accentColor.opacity(0.85)) : AnyShapeStyle(Color.primary.opacity(0.05))))
                .foregroundStyle(on ? Color.white : Color.secondary)
                .lineLimit(1)
        }
        .buttonStyle(.plain)
    }

    /// 树形视图（层级+无筛选=原样）
    private var treeContent: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            if node.children.isEmpty {
                VStack {
                    Spacer()
                    Text("此层级没有内容").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let total = max(1, node.subtreeSize)
                            ForEach(rows, id: \.node.objectIdentifier) { r in
                                row(r.node, depth: r.depth, total: total)
                                Divider().opacity(0.15)
                            }
                        }
                    }
                    .onChange(of: sortKey) { _ in } // 占位：滚动复位可后续
                    .onAppear { _ = proxy }
                }
            }
        }
    }

    /// 扁平文件列表：类型筛选（当前子树）与 Top 100（全树排行）共用
    private func flatList(_ files: [BFNode], note: String, withRank: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(note).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("\(files.count) 项 · 按大小").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            Divider().opacity(0.5)
            if files.isEmpty {
                VStack {
                    Spacer()
                    Text("没有此类型的文件").font(.system(size: 11.5)).foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let top = files.first?.subtreeSize ?? 1   // 占比条基准=第一名
                        ForEach(Array(files.enumerated()), id: \.element.objectIdentifier) { i, n in
                            flatRow(n, rank: withRank ? i + 1 : nil, top: top)
                            Divider().opacity(0.15)
                        }
                    }
                }
            }
        }
    }

    private func flatRow(_ n: BFNode, rank: Int?, top: UInt64) -> some View {
        let pct = Double(n.subtreeSize) / Double(max(1, top))
        return HStack(spacing: 8) {
            if let rank {
                Text("\(rank)").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                    .monospacedDigit().frame(width: 20, alignment: .trailing)
            }
            Image(systemName: "circle.fill")
                .font(.system(size: 7)).foregroundStyle(n.kind.colorForDisplay)
            VStack(alignment: .leading, spacing: 1) {
                Text(n.displayName).font(.system(size: 11.5)).lineLimit(1)
                Text(n.parent.map { $0.fullPath() } ?? "")
                    .font(.system(size: 9.5)).foregroundStyle(.tertiary)
                    .lineLimit(1).truncationMode(.head)   // 路径长时保尾部（离文件近的部分）
            }
            .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
            Text(ByteCountFormatter.string(fromByteCount: Int64(n.subtreeSize), countStyle: .file))
                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 62, alignment: .trailing)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.05))
                    Capsule().fill(n.kind.colorForDisplay.opacity(0.75))
                        .frame(width: max(2, geo.size.width * pct))
                }
            }
            .frame(width: 70, height: 5)
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(mgr.selected === n ? Color.accentColor.opacity(0.13) : Color.clear)
        .onTapGesture(count: 2) { mgr.reveal(n) }
        .onTapGesture { mgr.selected = n }
        .contextMenu {
            Button("在 Finder 中显示") { mgr.reveal(n) }
            Button("复制路径") { mgr.copyPath(n) }
            if mgr.isDeletable(n) {
                Divider()
                Button(role: .destructive) { mgr.delete(n) } label: {
                    Label(mgr.deleteMode == .direct ? "直接删除…" : "移到废纸篓…", systemImage: "trash")
                }
            }
        }
    }

    /// 目录聚合视图（v21）：整个扫描范围子树大小 Top 100 目录——清理时先看"谁最占地方"
    private var dirList: some View {
        let dirs = mgr.topDirs()
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("整个扫描范围最大的目录").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text("\(dirs.count) 目录 · 按子树大小").font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            Divider().opacity(0.5)
            ScrollView {
                LazyVStack(spacing: 0) {
                    let top = dirs.first?.subtreeSize ?? 1
                    ForEach(Array(dirs.enumerated()), id: \.element.objectIdentifier) { i, n in
                        dirRow(n, rank: i + 1, top: top)
                        Divider().opacity(0.15)
                    }
                }
            }
        }
    }

    private func dirRow(_ n: BFNode, rank: Int, top: UInt64) -> some View {
        let pct = Double(n.subtreeSize) / Double(max(1, top))
        return HStack(spacing: 8) {
            Text("\(rank)").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                .monospacedDigit().frame(width: 20, alignment: .trailing)
            Image(systemName: "circle.fill")
                .font(.system(size: 7)).foregroundStyle(FileKind.folder.colorForDisplay)
            VStack(alignment: .leading, spacing: 1) {
                Text(relPath(n)).font(.system(size: 11.5)).lineLimit(1)
                    .truncationMode(.head)   // 路径长时保尾部（离叶子近的部分）
                Text("\(n.fileCount) 个文件").font(.system(size: 9.5)).foregroundStyle(.tertiary)
            }
            .frame(minWidth: 80, maxWidth: .infinity, alignment: .leading)
            Text(ByteCountFormatter.string(fromByteCount: Int64(n.subtreeSize), countStyle: .file))
                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 62, alignment: .trailing)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.05))
                    Capsule().fill(FileKind.folder.colorForDisplay.opacity(0.75))
                        .frame(width: max(2, geo.size.width * pct))
                }
            }
            .frame(width: 70, height: 5)
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(mgr.selected === n ? Color.accentColor.opacity(0.13) : Color.clear)
        .onTapGesture(count: 2) { mgr.reveal(n) }
        .onTapGesture { mgr.selected = n }
        .contextMenu {
            Button("在 Finder 中显示") { mgr.reveal(n) }
            Button("复制路径") { mgr.copyPath(n) }
            if mgr.isDeletable(n) {
                Divider()
                Button(role: .destructive) { mgr.delete(n) } label: {
                    Label(mgr.deleteMode == .direct ? "直接删除…" : "移到废纸篓…", systemImage: "trash")
                }
            }
        }
    }

    /// 相对扫描根的路径（显示清爽；根本身显示 "/"）
    private func relPath(_ n: BFNode) -> String {
        let full = n.fullPath()
        guard let rootPath = mgr.root?.name, full.hasPrefix(rootPath) else { return full }
        let rel = String(full.dropFirst(rootPath.count))
        return rel.isEmpty ? "/" : rel
    }

    private var header: some View {
        HStack(spacing: 8) {
            ForEach([SortKey.name, .size, .date]) { key in
                Button {
                    if sortKey == key {
                        ascending.toggle()
                    } else {
                        sortKey = key
                        ascending = key == .name
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text(key.rawValue).font(.system(size: 11, weight: sortKey == key ? .semibold : .regular))
                        if sortKey == key {
                            Image(systemName: ascending ? "chevron.up" : "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                    }
                    .foregroundStyle(sortKey == key ? Color.primary : Color.secondary)
                }
                .buttonStyle(.plain)
            }
            Spacer()
            Text("占比").font(.system(size: 11)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func row(_ n: BFNode, depth: Int, total: UInt64) -> some View {
        let pct = Double(n.subtreeSize) / Double(max(1, total))
        let expandable = n.isDir && !n.children.isEmpty
        let isOpen = expandedIDs.contains(n.objectIdentifier)
        return HStack(spacing: 8) {
            // 展开三角：可展开目录=点击切换；文件/空目录=占位对齐（2026-11-14 用户点名"要看到里面的文件"）
            Group {
                if expandable {
                    Button {
                        toggleExpand(n)
                    } label: {
                        Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(isOpen ? Color.accentColor : Color.secondary)
                            .frame(width: 11, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(isOpen ? "收起" : "展开（\(n.children.count) 项）")
                } else {
                    Color.clear.frame(width: 11)
                }
            }
            Image(systemName: "circle.fill")
                .font(.system(size: 7)).foregroundStyle(n.kind.colorForDisplay)
            Image(systemName: n.isDir ? "folder.fill" : "doc.fill")
                .font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(width: 14)
            Text(n.displayName).font(.system(size: 11.5)).lineLimit(1)
                .frame(minWidth: 90, maxWidth: 170, alignment: .leading)
            Text(ByteCountFormatter.string(fromByteCount: Int64(n.subtreeSize), countStyle: .file))
                .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                .frame(width: 62, alignment: .trailing)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.05))
                    Capsule().fill(n.kind.colorForDisplay.opacity(0.75))
                        .frame(width: max(2, geo.size.width * pct))
                }
            }
            .frame(height: 5)
            Text(n.modDate.map { Self.dateFmt.string(from: $0) } ?? "—")
                .font(.system(size: 10)).foregroundStyle(.tertiary).monospacedDigit()
                .frame(width: 66, alignment: .leading)
            if let info = KnownDirs.lookup(n) {
                Text(info.levelText)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(info.levelColor)
                    .frame(width: 46, alignment: .leading)
                    .help(info.title + "：" + info.detail)
            }
        }
        .padding(.leading, 12 + CGFloat(depth) * 16).padding(.trailing, 12).padding(.vertical, 4)
        .contentShape(Rectangle())
        .background(mgr.selected === n ? Color.accentColor.opacity(0.13) : Color.clear)
        .onTapGesture(count: 2) {
            if n.isDir { mgr.drill(n) } else { mgr.reveal(n) }
        }
        .onTapGesture {
            // 单击选中；已选中再单击同一文件夹=进入（与 treemap 一致的两下进入）
            if n.isDir {
                if mgr.selected === n { mgr.drill(n) } else { mgr.selected = n }
            } else { mgr.selected = n }
        }
        .contextMenu {
            if expandable { Button(isOpen ? "收起" : "展开") { toggleExpand(n) } }
            Button("在 Finder 中显示") { mgr.reveal(n) }
            Button("复制路径") { mgr.copyPath(n) }
            if n.isDir { Button("进入此文件夹") { mgr.drill(n) } }
            if mgr.isDeletable(n) {
                Divider()
                Button(role: .destructive) { mgr.delete(n) } label: {
                    Label(mgr.deleteMode == .direct ? "直接删除…" : "移到废纸篓…", systemImage: "trash")
                }
            }
            if let info = KnownDirs.lookup(n) {
                Divider()
                Text("\(info.title)（\(info.levelText)）").font(.system(size: 11))
                Text(info.detail).font(.system(size: 10)).foregroundStyle(.secondary)
            }
        }
    }

    static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}

extension BFNode {
    var objectIdentifier: ObjectIdentifier { ObjectIdentifier(self) }
}
