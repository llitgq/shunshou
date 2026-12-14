import AppKit
import SwiftUI

// 录音/识别状态浮窗（HUD）：⌥V 开始录音后屏幕底部中央弹小胶囊——
//   [🔴 脉动] 0:07  [任意键结束/已出 N 字] [说完了] [不识别]
// 「说完了」= 结束并识别（等效再按 ⌥V）；「不识别」= 丢弃这次录音（用户 2026-11-15 定）。
// 直打流式：每落一句字 injectedNote 更新「已出 N 字」顶替提示小字。
// 结束后胶囊变「识别中…」（转圈），最后一段出完整体关掉。
// 用 .nonactivatingPanel + orderFrontRegardless：点按钮不把顺手带前台、不抢键盘焦点
// （用户通常正对着别的 app 说话，前台不能切走）。

@MainActor
final class VoiceHUDController: ObservableObject {
    static let shared = VoiceHUDController()

    enum Mode { case recording, transcribing }

    @Published private(set) var mode: Mode = .recording
    @Published private(set) var timeText: String = "0:00"
    /// 直打流式进度：「已出 N 字」；空 = 还没出字（显示「任意键结束」提示）
    @Published private(set) var injectedNote: String = ""

    /// 按键结束：带 keyCode（回车=36/小键盘76）；「说完了」按钮等非键盘结束传 -1
    var onFinish: ((Int32) -> Void)?
    var onCancel: (() -> Void)?

    private var panel: NSPanel?
    private var timer: Timer?
    private var startedAt: Date?
    private var keyTap: KeySwallowTap?

    func showRecording(onFinish: @escaping (Int32) -> Void, onCancel: @escaping () -> Void) {
        close()
        self.onFinish = onFinish
        self.onCancel = onCancel
        injectedNote = ""
        present()
        startedAt = Date()
        timeText = "0:00"
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        // 按任意键结束（用户 2026-11-15 定）：CGEventTap 吞键版——
        // 旧 global monitor 只监听不吞有两个毛病：①事件走完系统分发，结束有 ~1s 延迟感；
        // ②回车漏给前台 app 会误发消息。tap 在 session 层拦截：吞掉+立即结束。
        keyTap = KeySwallowTap()
        keyTap?.start { [weak self] code in
            Task { @MainActor in self?.onFinish?(code) }
        }
    }

    /// 直打流式：更新「已出 N 字」
    func updateInjected(_ chars: Int) {
        guard chars > 0 else { return }
        injectedNote = "已出 \(chars) 字"
    }

    /// 录音态提示小字：出字后变绿字进度；回车自动发送开着则提示「回车=结束并发送」
    var endHint: String {
        if injectedNote.isEmpty {
            return ConfigStore.shared.voiceAutoSendRaw ? "回车=结束并发送" : "任意键结束"
        }
        return injectedNote
    }

    /// 录音结束转识别态（去按钮、显示转圈；吞键 tap 一并撤掉——绝不开着不放）
    func showTranscribing() {
        keyTap?.stop(); keyTap = nil
        timer?.invalidate(); timer = nil
        onFinish = nil
        onCancel = nil
        present()
    }

    func close() {
        keyTap?.stop(); keyTap = nil
        timer?.invalidate(); timer = nil
        onFinish = nil
        onCancel = nil
        let p = panel
        panel = nil
        p?.orderOut(nil)
    }

    private func tick() {
        guard let t0 = startedAt else { return }
        let s = Int(Date().timeIntervalSince(t0))
        timeText = String(format: "%d:%02d", s / 60, s % 60)
    }

    /// 面板复用：录音→识别态只换内容；首次创建走 nonactivating panel
    private func present() {
        if let p = panel {
            p.contentView = NSHostingView(rootView: VoiceHUDView(controller: self))
            return
        }
        // 跟鼠标所在屏（视线屏）：焦点屏在多屏下可能不是用户注视的屏（20261121 多屏排查统一）
        let m = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(m, $0.frame, false) }) ?? NSScreen.main else { return }
        let size = CGSize(width: 400, height: 54)
        let origin = CGPoint(x: screen.frame.midX - size.width / 2,
                             y: screen.frame.minY + 70)   // 底部中央上浮 70pt（Dock 之上）
        let p = NSPanel(contentRect: CGRect(origin: origin, size: size),
                        styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isMovable = false
        p.contentView = NSHostingView(rootView: VoiceHUDView(controller: self))
        panel = p
        p.orderFrontRegardless()   // 不 makeKey：不抢焦点，按钮点击照常响应
    }
}

struct VoiceHUDView: View {
    @ObservedObject var controller: VoiceHUDController
    @State private var pulse = false

    var body: some View {
        Group {
            if controller.mode == .recording {
                HStack(spacing: 10) {
                    Circle().fill(Color.red).frame(width: 9, height: 9)
                        .scaleEffect(pulse ? 1.45 : 1.0)
                        .opacity(pulse ? 0.5 : 1.0)
                        .animation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true), value: pulse)
                    Text(controller.timeText)
                        .font(.system(size: 13.5, weight: .medium)).monospacedDigit()
                        .frame(width: 40, alignment: .leading)
                    Text(controller.endHint)
                        .font(.system(size: 11))
                        .foregroundStyle(controller.injectedNote.isEmpty ? Color.secondary : Color.green)
                    Button {
                        controller.onFinish?(-1)   // 鼠标点按钮：非键盘结束，不自动发送
                    } label: {
                        Text("说完了").font(.system(size: 12.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    Button {
                        controller.onCancel?()
                    } label: {
                        Text("不识别").font(.system(size: 12.5))
                    }
                    .buttonStyle(.bordered).controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("识别中…").font(.system(size: 13)).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 16).padding(.vertical, 13)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.12)))
        .shadow(color: .black.opacity(0.2), radius: 10, y: 3)
        .task {
            withAnimation(.easeInOut(duration: 0.7).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

// 录音期间吞键盘的 CGEventTap：任意 keyDown = 结束录音，且按键**不泄给前台 app**
// （修旧 monitor 两毛病：结束延迟 ~1s、回车误发消息）。与 DragTap 的 listenOnly 相反，
// 这里必须 defaultTap + 返回 nil 才能吞——所以生命周期严格限定：只在录音期间 start，
// 结束/取消/识别态/关 HUD 一律立即 stop，绝不开着不放（DragTap 事故注释同款红线）。
// 修饰键（flagsChanged）不在 mask 里：只按 ⌘/⌥ 不触发结束；⌥V 的 keyDown 会被
// 吞掉 → Carbon 热键多半收不到 → 由 tap 触发结束，即便热键也走了也有 phase 保护，不双触发。
final class KeySwallowTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var handler: ((Int32) -> Void)?
    fileprivate var loggedSwallow = false   // 首次吞键埋一次日志（排障）

    func start(handler: @escaping (Int32) -> Void) {
        stop()
        loggedSwallow = false
        self.handler = handler
        var mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        mask |= CGEventMask(1 << CGEventType.tapDisabledByTimeout.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let tap = Unmanaged<KeySwallowTap>.fromOpaque(info).takeUnretainedValue()
            if type == .keyDown {
                let code = event.getIntegerValueField(.keyboardEventKeycode)
                // 带修饰键的组合（⌘C/⌘V/⇧A 等）放行不结束录音——说话中途快捷键照常用
                // （2026-11-16 用户报「按 ⌘ 有时也会触发」）；单按修饰键是 flagsChanged 不进本 tap。
                // ⌥V 的 keyDown 因 ⌥ 被放行 → Carbon 热键正常收到 → 走热键结束（phase 保护不双触发）。
                if !event.flags.isEmpty { return Unmanaged.passUnretained(event) }
                tap.handler?(Int32(code))   // 带 keyCode：回车(36/小键盘76)结束后可自动发送
                if !tap.loggedSwallow {
                    tap.loggedSwallow = true
                    VoiceLog.log("吞键 tap 拦到按键 code=%d", Int(code))
                }
                return nil              // 吞掉：前台 app 收不到这次按键
            }
            if type == .tapDisabledByTimeout, let port = tap.port {
                CGEvent.tapEnable(tap: port, enable: true)   // 系统超时禁用后自愈（DragTap 同款）
            }
            return Unmanaged.passUnretained(event)
        }
        guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .defaultTap,
                                        eventsOfInterest: mask,
                                        callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            // 创建失败（辅助功能权限异常等）：不吞键，退化为"按键还有系统默认行为"
            NSLog("[shunshou] 键盘吞键 tap 创建失败——本次录音退回不吞键")
            VoiceLog.log("吞键 tap 创建失败！退回不吞键")
            self.handler = nil
            return
        }
        port = p
        let s = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, p, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), s, .commonModes)
        source = s
        CGEvent.tapEnable(tap: p, enable: true)
        VoiceLog.log("吞键 tap 已启用")
    }

    func stop() {
        if let p = port {
            CGEvent.tapEnable(tap: p, enable: false)
            CFMachPortInvalidate(p)
        }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        port = nil
        source = nil
        handler = nil
    }

    deinit { stop() }
}
