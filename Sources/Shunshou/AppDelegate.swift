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

        // 单实例保护：已有自己在跑的实例直接退出（否则双开=状态栏双 logo，
        // 点击命中哪个全看系统心情——2026-11-15 用户实测两 logo 根因）
        let me = ProcessInfo.processInfo.processIdentifier
        let names: Set<String> = ["Shunshou", "顺手"]
        if let other = NSWorkspace.shared.runningApplications.first(where: {
            guard let n = $0.localizedName, names.contains(n) else { return false }
            return $0.processIdentifier != me
        }) {
            NSLog("[shunshou] 已有实例在跑 pid=%d，本实例（pid=%d）退出", other.processIdentifier, me)
            exit(0)
        }

        Self.instance = self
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

    /// 退出前同步写盘 EverySearch 索引（带最新 FSEvents 位置；~0.6s 在退出预算内）
    func applicationWillTerminate(_ notification: Notification) {
        EverySearchManager.shared.flushOnQuit()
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
