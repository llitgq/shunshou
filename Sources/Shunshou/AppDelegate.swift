import AppKit
import SwiftUI
import ApplicationServices

// 菜单栏宿主：🖖 状态栏图标 + 自管弹出面板。
// 历史：v11 前用 NSPopover，两个实测问题——①contentSize 与内容高度不一致时窗体
// 被内容撑爆向上长，面板顶到状态栏上；②accessory app 的 transient popover 在
// 新系统上点外部收不起来（resignActive 通知不可靠）。现换成与 OCR 浮窗同一套
// KeyablePanel 机制：锚定状态栏正下方 + resignKey/点外监听双保险关闭。

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static private(set) weak var instance: AppDelegate?
    private var statusItem: NSStatusItem?
    private var panel: NSPanel?
    private var splash: SplashController?   // 启动页(素材库模板):持有防释放,播完自动收场
    private var panelMonitors: [Any] = []
    private var resignObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // EverySearch 性能冒烟（--es-bench）：放单实例检查之前——宿主顺手 app 常驻在跑，
        // bench 裸二进制同名会被单实例保护误杀（2026-12-21 实锤 pid 撞车 exit(0)）。
        // bench 不挂任何 UI/热键，与常驻实例互不影响；输出 [es-bench] 后 exit(0)。
        if EverySearchManager.handleDebugLaunchArgs() { return }
        if EverySearchManager.handleWatchAcceptance() { return }

        // 单实例保护（阶段3#11 改造）：两道闸
        // ① 判据= bundleId 精确匹配（com.llitgq.shunshou，TCC 授权绑它）；localizedName
        //    集合只对「自己也不是正式包」的实例生效——防改名 app 撞名误杀
        // ② BSD lockf 内核锁（per-user 临时目录）：进程死锁自动释放、无陈锁问题，
        //    挡住改名副本双开 + 登录项/手动同秒启动竞态（文件锁 O_EXCL 做不到后两点）
        let me = ProcessInfo.processInfo.processIdentifier
        let names: Set<String> = ["Shunshou", "顺手"]
        let myBundle = Bundle.main.bundleIdentifier
        if let other = NSWorkspace.shared.runningApplications.first(where: {
            if $0.processIdentifier == me { return false }
            if $0.bundleIdentifier == "com.llitgq.shunshou" { return true }
            guard let n = $0.localizedName, names.contains(n), myBundle != "com.llitgq.shunshou" else { return false }
            return true
        }) {
            NSLog("[shunshou] 已有实例在跑 pid=%d（bundleId/名字匹配），本实例（pid=%d）退出", other.processIdentifier, me)
            exit(0)
        }
        let lockPath = NSTemporaryDirectory() + "shunshou-single-instance.lock"
        let lockFd = open(lockPath, O_CREAT | O_RDWR, 0o644)
        if lockFd >= 0 {
            if lockf(lockFd, F_TLOCK, 0) != 0 {
                var holder = "?"
                holder = (try? String(contentsOfFile: lockPath, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "?"
                NSLog("[shunshou] 单实例锁被占（持有者 pid=%@），本实例（pid=%d）退出", holder, me)
                exit(0)
            }
            try? "\(me)".write(toFile: lockPath, atomically: true, encoding: .utf8)   // 留 pid 便于排查
            // lockFd 故意不关：锁随进程生命周期，退出即释放
        } else {
            Log.w("单实例锁文件打不开（\(lockPath)），仅靠 bundleId/名字匹配运行")
        }

        Self.instance = self
        // 启动摘要（阶段 2 可观测性）：排查时先确认「哪份构建、权限状态」
        Log.i("启动 v\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") 辅助功能=\(Engine.shared.authorized ? "已授权" : "未授权(保持安静)")")
        ConfigStore.shared.migrateCredentialsToKeychain()   // 存量明文密钥→Keychain 一次性迁移（阶段3#14）
        installEditMenu()
        Engine.shared.refreshAuth()
        SupportNudge.startMonitor()   // 支持提醒路由：每 30 分钟查一次是否到弹出条件

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "🖖"
        item.button?.toolTip = "顺手 Handy · 贴边收纳"
        statusItem = item
        if let b = item.button {
            WaveAnimator.shared.bind(b)   // 换 image 模式：点开面板时挥手动画
        }

        item.button?.action = #selector(togglePopover(_:))
        item.button?.target = self

        // 权限就绪才启动引擎；面板里也能看状态
        if Engine.shared.authorized {
            Engine.shared.start()
        } else {
            // 2026-11-15 用户红线：启动不弹任何授权框——授权只住在引导窗/面板横幅里，
            // 用户点了「开启」才一个一个申请（PermissionAsker）
            NSLog("[shunshou] 无辅助功能权限：启动保持安静，等引导窗/横幅里用户主动开")
        }

        // 截图插件：按配置注册 ⌥A 热键（不需要辅助功能，只需屏幕录制）
        ScreenshotManager.shared.refresh()
        // 提字插件：按配置注册 ⌥S / ⌥T 热键
        OcrManager.shared.refresh()
        // 剪贴板历史：启动轮询 + 注册 ⌘⇧V 热键
        ClipboardManager.shared.start()
        // 快捷启动插件：按规则注册热键（组ID 100+）
        LauncherManager.shared.refresh()
        // 语音输入：注册 ⌥V 热键（模型懒加载，首次触发才读盘；不含权限依赖）
        VoiceEngine.shared.start()
        // EverySearch：注册 ⌥F 热键 + 启动后台从磁盘恢复索引快照（M2：重启免重扫；
        // 快照缺失保持懒加载语义，首唤才全量建；不含权限依赖）
        EverySearchManager.shared.refresh()
        EverySearchManager.shared.startup()
        // 内存水位看门狗（阶段6）：footprint 超 200MB → 空闲语音模型提前释放
        Self.startMemoryWatchdog()
        // 长截图自测入口（仅 --scrolltest 启动参数时生效）
        ScrollShotManager.handleDebugLaunchArgs()

        // 面板功能行点击 → 收起面板并触发对应功能（截图/提字/翻译/压缩/快捷启动）
        let actions: [(String, () -> Void)] = [
            ("shunshou.capture",   { ScreenshotManager.shared.hotKeyFired() }),
            ("shunshou.ocr",       { OcrManager.shared.hotKeyFired() }),
            ("shunshou.translate", { OcrManager.shared.translateHotKeyFired() }),
            ("shunshou.clipboard", { ClipboardManager.shared.showPanel() }),
            ("shunshou.voice",     { VoiceEngine.shared.hotKeyFired() }),
            ("shunshou.compress",  { CompressWindowController.shared.show() }),
            ("shunshou.bigfiles",  { BigFilesWindowController.shared.show() }),
            ("shunshou.everysearch", { guard ConfigStore.shared.everySearchOn else { return }; EverySearchWindowController.shared.toggle() }),
            ("shunshou.launcher",  { SettingsWindowController.shared.show() }),
        ]
        for (name, action) in actions {
            NotificationCenter.default.addObserver(forName: .init(name),
                                                   object: nil, queue: .main) { _ in
                Task { @MainActor in
                    Self.instance?.closePanel()
                    action()
                }
            }
        }

        // 启动页(素材库模板接入,替代旧 LaunchIntro 手绘演出):后台发起 GitHub 抓取
        // (SWEEP_GITHUB=true,即发即忘),动画 3s + 定格 0.6s 自动收场;Esc 可跳过。
        // 首启引导窗顺延到收场回调,避免与启动动画撞车(原 delay 1.2 是"等开场就稳")。
        splash = SplashController()
        splash?.onComplete = { WelcomeWindowController.shared.showIfFirst(delay: 0) }
        splash?.begin()
    }

    /// 退出前同步写盘：EverySearch 索引（带最新 FSEvents 位置）+ 配置防抖兜底（阶段5）
    func applicationWillTerminate(_ notification: Notification) {
        EverySearchManager.shared.flushOnQuit()
        ConfigStore.shared.flush()
    }

    // ── 内存水位看门狗（阶段6）──
    // 60s 一次 task_vm_info footprint；超 200MB 且语音模型常驻空闲 → 提前释放（最大可释放单项，
    // 精准档 740MB 曾把 16GB 机器推到 swap；正常空闲释放策略不变，水位只是提前触发的保险）。
    static func startMemoryWatchdog() {
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in
                guard let mb = Self.footprintMB(), mb > 200 else { return }
                if VoiceEngine.shared.phase == .loaded {
                    VoiceEngine.shared.releaseModel()
                    Log.w("内存水位 \(Int(mb))MB 超 200MB → 空闲语音模型已释放")
                }
            }
        }
    }

    /// 进程物理占用（phys_footprint，与「内存」活动监视器同口径）
    nonisolated private static func footprintMB() -> Double? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return nil }
        return Double(info.phys_footprint) / 1_000_000
    }

    /// 状态栏 logo 锚点（AppKit 全局坐标 + 所在屏）：提字浮窗靠它挂在 logo 正下方
    static func statusBarAnchor() -> (rect: NSRect, screen: NSScreen)? {
        guard let item = instance?.statusItem, let button = item.button,
              let win = button.window, let screen = win.screen else { return nil }
        return (win.convertToScreen(button.frame), screen)
    }

    @objc private func togglePopover(_ sender: NSStatusBarButton) {
        Engine.shared.refreshAuth()
        if Engine.shared.authorized, !Engine.shared.running {
            Engine.shared.start()
        }
        if panel?.isVisible == true {
            closePanel()
        } else {
            showPanel()
        }
    }

    // ── 自管面板：锚在状态栏 logo 正下方，点外/失焦/再点 logo 都关 ──
    private func showPanel() {
        closePanel()   // 防重入：monitor/observer 先清干净
        NSApp.activate(ignoringOtherApps: true)
        guard let button = statusItem?.button, let btnWin = button.window else { return }
        let anchor = btnWin.convertToScreen(button.frame)
        WaveAnimator.shared.wave()   // 菜单栏 🖖 挥两轮，与开场演出呼应
        presentPanel(anchor: anchor)
    }

    // 开场动画落幕后：面板出现在 logo 正下方
    private func presentPanel(anchor: NSRect) {
        NSApp.activate(ignoringOtherApps: true)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor) }) ?? NSScreen.main else { return }
        let size = CGSize(width: 300, height: 560)   // 与 PanelView.frame 一致（两处同步改）
        let gap: CGFloat = 6
        let scrFrame = screen.frame
        var origin = CGPoint(x: anchor.midX - size.width / 2,
                             y: anchor.minY - size.height - gap)
        origin.x = min(max(origin.x, scrFrame.minX + 12), scrFrame.maxX - size.width - 12)
        let p = KeyablePanel(contentRect: CGRect(origin: origin, size: size),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: PanelView())
        panel = p
        p.makeKeyAndOrderFront(nil)

        // 关闭三保险（实测定案：borderless panel 在 accessory app 里 makeKey 常失败
        // key=0，resignKey 永远不触发——所以主保险监听 app 失活而非窗口失焦）：
        // ① app 失活（点别的 app/桌面，Shunshou resignActive）② 点自己 app 其他窗口
        // ③ 点其他 app（global 真实点击兜底）
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            NSLog("[shunshou] 面板关闭：app resignActive")
            Task { @MainActor in self?.closePanel() }
        }
        NSLog("[shunshou] 面板已上屏 @%.0f,%.0f key=%d", origin.x, origin.y, p.isKeyWindow ? 1 : 0)
        panelMonitors.append(NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            guard let self, self.panel?.isVisible == true else { return e }
            if let win = e.window, win === self.panel { return e }   // 点面板自己：放行
            NSLog("[shunshou] 面板关闭：local monitor（点了自己 app 其他窗口）")
            self.closePanel()
            return e
        })
        panelMonitors.append(NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            NSLog("[shunshou] 面板关闭：global monitor（点了其他 app）")
            Task { @MainActor in self?.closePanel() }
        })
    }

    func closePanel() {
        if let o = resignObserver { NotificationCenter.default.removeObserver(o); resignObserver = nil }
        for m in panelMonitors { NSEvent.removeMonitor(m) }
        panelMonitors = []
        let p = panel
        panel = nil
        p?.orderOut(nil)
    }

    /// 最小主菜单：只挂「编辑」子菜单（剪切/拷贝/粘贴/全选）。
    /// 根因（2026-12-08 定案）：LSUIElement 无菜单栏 app 的编辑快捷键靠主菜单
    /// 菜单项的 keyEquivalent 驱动——mainMenu 为空时 ⌘X/⌘C/⌘V/⌘A 无处映射，
    /// 全部失效（打字/右键菜单/Carbon 热键不走这条链所以一直正常）。
    /// app 不显示菜单栏，mainMenu 纯当快捷键映射表用，无 UI 影响。
    private func installEditMenu() {
        let main = NSMenu()
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }
}
