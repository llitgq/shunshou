import AppKit
import SwiftUI
import ApplicationServices

// 快捷启动（Keyboard Maestro 最常用子集）：
//   热键触发 → 运行中调前台（AX 置顶组合拳）/ 未运行启动（NSWorkspace）。
// 支持连按两下触发（350ms 窗口期：第一击静默等第二击，超时作废）。
//
// 同键多规则不报错——按 (keyCode, modifiers) 分组，一组一个 Carbon 注册
// （结构性无重复注册），触发时组内 1 条直接执行、多条弹冲突选择面板
// （KM conflict palette 手感：↑↓+回车 / 首字母直选 / 鼠标点击）。

@MainActor
final class LauncherManager {
    static let shared = LauncherManager()

    /// 规则组热键 ID 从 100 起（1~3 已被截图/提字/翻译占用）
    private static let baseID = 100
    /// 双击窗口期（秒）：KM 同款手感
    private static let doubleTapWindow: TimeInterval = 0.35

    private var groups: [Int: [LaunchRule]] = [:]   // 组ID → 该键下的规则
    private var pendingKey: Int? = nil              // 双击窗口期内第一击的键标识
    private var pendingTimer: Timer?
    private var conflictPanel: NSPanel?
    private var conflictCloseObserver: NSObjectProtocol?
    // 冲突面板状态：键盘走 AppKit local monitor（SwiftUI onKeyPress 需要 focused view，
    // 面板内容无焦点收不到——KeyRecorderButton 同款已验证机制），selection 挪进 VM 双向共享
    private var conflictVM: ConflictVM?
    private var conflictRules: [LaunchRule] = []
    private var conflictMonitor: Any?
    /// 注册失败的键（显示字符串，设置页提示"被其他应用占用"用）
    private(set) var failedKeys: [String] = []

    /// 配置变化/启动时调：全注销再按分组重注册。
    /// 全注销是刻意的——两组键互换（A 组键1↔B 组键2）时逐组换会撞占用，
    /// 清空重来永远干净，组数个位数的注册开销可忽略。
    func refresh() {
        for id in groups.keys {
            HotKeyCenter.shared.sync(id: id, enabled: false,
                                     want: HotKeyConfig(keyCode: 0, modifiers: 0)) {}
        }
        groups = [:]
        failedKeys = []
        guard ConfigStore.shared.launcherOn else { return }
        // 同键（keyCode+modifiers 完全一致）归一组；未选 app 的规则（bundleId 空）不注册
        var byKey: [Int: [LaunchRule]] = [:]
        for r in ConfigStore.shared.launchRules where !r.bundleId.isEmpty {
            byKey[groupKey(r.hotKey), default: []].append(r)
        }
        for (i, entry) in byKey.enumerated() {
            let id = Self.baseID + i
            groups[id] = entry.value
            let want = entry.value[0].hotKey
            HotKeyCenter.shared.sync(id: id, enabled: true, want: want) { [weak self] in
                self?.handleGroup(id)
            }
            if let err = HotKeyCenter.shared.lastError[id], !err.isEmpty {
                failedKeys.append(want.display)
                NSLog("[shunshou] 启动热键（\(want.display)）注册失败：\(err)")
            }
        }
        NSLog("[shunshou] 快捷启动：%d 条规则 / %d 个热键", ConfigStore.shared.launchRules.count, byKey.count)
    }

    /// 键标识：keyCode 高位放 modifiers，同键同组
    private func groupKey(_ hk: HotKeyConfig) -> Int { hk.keyCode &+ (hk.modifiers << 12) }

    private func handleGroup(_ id: Int) {
        guard let rules = groups[id] else { return }
        let key = groupKey(rules[0].hotKey)
        // 组模式：组内任一规则要求双击 → 整组走双击判定（同键混配单击/双击会乱，统一）
        let doubleTapMode = rules.contains { $0.doubleTap }
        if !doubleTapMode {
            resolve(rules); return
        }
        if pendingKey == key {   // 第二击：命中窗口期，触发
            pendingKey = nil
            pendingTimer?.invalidate(); pendingTimer = nil
            resolve(rules)
        } else {                 // 第一击：静默记下，起 350ms 倒计时
            pendingKey = key
            pendingTimer?.invalidate()
            pendingTimer = Timer.scheduledTimer(withTimeInterval: Self.doubleTapWindow,
                                                repeats: false) { [weak self] _ in
                Task { @MainActor in
                    self?.pendingKey = nil; self?.pendingTimer = nil
                }
            }
        }
    }

    private func resolve(_ rules: [LaunchRule]) {
        if rules.count == 1 {
            launch(rules[0].bundleId)
        } else {
            showConflictPanel(rules)
        }
    }

    // ── 启动 / 切前台 ──

    func launch(_ bundleId: String) {
        SupportNudge.track()   // 支持提醒活跃度打点（真实快捷启动一个 app）
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .filter { !$0.isTerminated }
        if let app = running.first {
            bringAppToFront(app)
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, _ in }
            NSLog("[shunshou] 启动 app：%@", bundleId)
        } else {
            NSLog("[shunshou] 找不到 app：%@", bundleId)
        }
    }

    /// Engine.bringToFront 的 app 级变体（那版要具体 AX 窗口，这里目标是整个 app）：
    /// ① kAXFrontmost（app 元素）= app 组整体置顶——AX 通道不受"后台进程求激活"静默拒绝
    /// ② 第一个非最小化窗口设 kAXMain（组内排头，解决多窗 app 被兄弟窗口挡）
    /// ③ NSRunningApplication.activate 三保险（部分 app 只认这条）
    private func bringAppToFront(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.25)   // 防无响应 app 拖卡主线程
        AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        var winsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &winsRef) == .success,
           let wins = winsRef as? [AXUIElement] {
            for w in wins {
                var minimized: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXMinimizedAttribute as CFString, &minimized)
                if let m = minimized as? Bool, m { continue }
                AXUIElementSetAttributeValue(w, kAXMainAttribute as CFString, kCFBooleanTrue)
                break
            }
        }
        app.activate(options: [])
    }

    // ── 冲突选择面板（同键多规则，KM conflict palette 手感）──

    private func showConflictPanel(_ rules: [LaunchRule]) {
        closeConflictPanel()
        // 跟鼠标所在屏（视线屏）：热键触发时焦点屏未必是注视屏（20261121 多屏排查统一）
        let m = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else { return }
        let vm = ConflictVM()
        conflictVM = vm
        conflictRules = rules
        let size = CGSize(width: 300, height: 40 + CGFloat(rules.count) * 40 + 10)
        let vf = screen.visibleFrame
        // 主屏中央偏上（KM palette 同位置），不挡正中间的工作区
        let origin = CGPoint(x: vf.midX - size.width / 2,
                             y: vf.midY + vf.height * 0.18 - size.height / 2)
        let p = KeyablePanel(contentRect: CGRect(origin: origin, size: size),
                             styleMask: [.borderless], backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: ConflictView(vm: vm, rules: rules) { [weak self] rule in
            self?.pick(rule)
        } onClose: { [weak self] in
            self?.closeConflictPanel()
        })
        conflictPanel = p
        // 键盘分发：AppKit local monitor（↑↓ 高亮 / 回车执行 / 首字母直选 / Esc 关）
        conflictMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return self.handleConflictKey(e)
        }
        // 弹出必须 activate：不激活 makeKey 收不到键盘（KeyablePanel 副产品坑）
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
        // 点外关闭：面板弹出后本 app 处于激活态，点任何其他 app 必触发 resignActive
        conflictCloseObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.closeConflictPanel() }
        }
    }

    /// 键盘分发（面板在屏时拦下处理，其余事件放行）
    @discardableResult
    private func handleConflictKey(_ e: NSEvent) -> NSEvent? {
        guard let vm = conflictVM, let panel = conflictPanel, panel.isVisible,
              !conflictRules.isEmpty else { return e }
        switch Int(e.keyCode) {
        case 53:   // Esc
            closeConflictPanel(); return nil
        case 125:  // ↓
            vm.selection = min(vm.selection + 1, conflictRules.count - 1); return nil
        case 126:  // ↑
            vm.selection = max(vm.selection - 1, 0); return nil
        case 36, 76:   // ↩（主键盘/小键盘）
            pick(conflictRules[vm.selection]); return nil
        default:
            // 首字母直选（KM palette 同款）：A/B/C… 无修饰键按下即执行对应行
            if e.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty,
               let c = e.charactersIgnoringModifiers?.lowercased().first,
               c.isASCII, c.isLetter,
               let ascii = c.asciiValue, ascii >= 97, Int(ascii) - 97 < conflictRules.count {
                pick(conflictRules[Int(ascii) - 97]); return nil
            }
            return e
        }
    }

    private func pick(_ rule: LaunchRule) {
        closeConflictPanel()
        launch(rule.bundleId)
    }

    func closeConflictPanel() {
        if let o = conflictCloseObserver {
            NotificationCenter.default.removeObserver(o); conflictCloseObserver = nil
        }
        if let m = conflictMonitor { NSEvent.removeMonitor(m); conflictMonitor = nil }
        conflictVM = nil
        conflictRules = []
        let p = conflictPanel
        conflictPanel = nil
        p?.orderOut(nil)
    }
}

/// 冲突面板共享状态（AppKit monitor 与 SwiftUI 视图双向联动的高亮下标）
@MainActor final class ConflictVM: ObservableObject {
    @Published var selection = 0
}

// ── 冲突面板内容：↑↓ 高亮 + 回车执行 + 首字母直选 + 鼠标点击 + Esc 关 ──

struct ConflictView: View {
    @ObservedObject var vm: ConflictVM
    let rules: [LaunchRule]
    let onPick: (LaunchRule) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("选择应用").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Text(rules.first?.hotKey.display ?? "")
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 6).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
            }
            .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 6)

            ForEach(Array(rules.enumerated()), id: \.element.id) { i, rule in
                row(i, rule)
            }
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(RoundedRectangle(cornerRadius: 12).fill(.ultraThinMaterial))
    }

    private func row(_ i: Int, _ rule: LaunchRule) -> some View {
        HStack(spacing: 10) {
            Text(letter(i))
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .foregroundStyle(i == vm.selection ? Color.white : Color.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(i == vm.selection ? Color.accentColor : Color.primary.opacity(0.08)))
            Image(nsImage: appIcon(rule.bundleId))
                .resizable().frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(rule.appName).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Text(rule.doubleTap ? "连按两下触发" : "单击触发")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if isRunning(rule.bundleId) {
                Circle().fill(.green).frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 5)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(i == vm.selection ? Color.accentColor.opacity(0.14) : .clear))
        .onTapGesture { onPick(rule) }
        .onHover { h in if h { vm.selection = i } }
    }

    private func letter(_ i: Int) -> String {
        guard let scalar = UnicodeScalar(65 + i) else { return "?" }
        return String(Character(scalar))
    }

    private func appIcon(_ bundleId: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    private func isRunning(_ bundleId: String) -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
            .contains { !$0.isTerminated }
    }
}
