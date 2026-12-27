import Foundation
import CoreGraphics

// 拖拽检测：CGEvent tap 监听左键按下/抬起（回调线程 → 派发主线程）
// 策略与 Hammerspoon 验证版一致：按下快照、抬起 diff 结算

final class DragTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var healthTimer: Timer?
    private var axObserver: NSObjectProtocol?
    private var lastCreateFailed = false
    private let onDown: () -> Void
    private let onUp: () -> Void

    init(onDown: @escaping () -> Void, onUp: @escaping () -> Void) {
        self.onDown = onDown
        self.onUp = onUp
    }

    func start() {
        guard port == nil else { return }
        var mask = (1 << CGEventType.leftMouseDown.rawValue) | (1 << CGEventType.leftMouseUp.rawValue)
        mask |= (1 << CGEventType.tapDisabledByTimeout.rawValue)   // 超时禁用通知也要能收到
        let callback: CGEventTapCallBack = { _, type, event, info in
            // CGEventTapCallBack 的 info 指向 DragTap 实例
            let tap = Unmanaged<DragTap>.fromOpaque(info!).takeUnretainedValue()
            // 只读监听：回调返回值不生效，事件永远放行，不可能吞掉系统点击
            if type == .leftMouseDown { tap.onDown() } else if type == .leftMouseUp { tap.onUp() }
            // 主线程卡顿超时会让系统禁用 tap：收到禁用通知时自动重新启用
            if type == .tapDisabledByTimeout, let port = tap.port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .listenOnly,          // ← 只读！defaultTap+返回nil会吞掉全系统左键事件（事故根源）
                                        eventsOfInterest: CGEventMask(mask),
                                        callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            if !lastCreateFailed {
                lastCreateFailed = true
                Log.w("事件 tap 创建失败（辅助功能未授权？），已挂自愈，授权后自动补建")
            }
            armWatchdogs()
            return
        }
        if lastCreateFailed { Log.i("事件 tap 补建成功（辅助功能已授权）") }
        lastCreateFailed = false
        port = p
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, p, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: p, enable: true)
        armWatchdogs()
    }

    /// 自愈双保险：① tapDisabledByTimeout 通知只在事件派发时才可能到达，tap 被禁后
    /// 系统可能不再派发 → 通知自愈不可靠，必须 3s 外部轮询兜底；
    /// ② 用户在系统设置撤销/重授辅助功能 → 旧 port 静默失效，听授权表变化通知强制重建。
    private func armWatchdogs() {
        if healthTimer == nil {
            healthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                self?.healthCheck()
            }
        }
        if axObserver == nil {
            axObserver = DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.accessibility.api"), object: nil, queue: nil
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.rebuild() }
            }
        }
    }

    private func healthCheck() {
        guard let p = port else {
            start()   // 未授权期静默重试；授权翻转后自动补建
            return
        }
        if !CFMachPortIsValid(p) { rebuild(); return }
        if !CGEvent.tapIsEnabled(tap: p) {
            CGEvent.tapEnable(tap: p, enable: true)
            Log.i("事件 tap 被系统禁用，已重新启用")
        }
    }

    /// 权限转换点强制重建：旧 port 在授权翻转后不可信，拆干净再建（未授权则留空等下轮）
    private func rebuild() {
        teardownPort()
        start()
    }

    private func teardownPort() {
        if let p = port { CFMachPortInvalidate(p) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        port = nil; source = nil
    }

    func stop() {
        teardownPort()
        healthTimer?.invalidate(); healthTimer = nil
        if let o = axObserver { DistributedNotificationCenter.default().removeObserver(o); axObserver = nil }
    }
}

// 滚轮检测：长截图「手动滚」用（listenOnly 只读，仿 DragTap）。
// 坑1实测定案：listenOnly tap 收不到 CGEventPost 合成事件——
// 所以自动滚的注入不会误触发手动静止计时（特性不是 bug）。
final class ScrollTap {
    private var port: CFMachPort?
    private var source: CFRunLoopSource?
    private var healthTimer: Timer?
    private var axObserver: NSObjectProtocol?
    private var lastCreateFailed = false
    private let onScroll: () -> Void

    init(onScroll: @escaping () -> Void) {
        self.onScroll = onScroll
    }

    func start() {
        guard port == nil else { return }
        var mask = (1 << CGEventType.scrollWheel.rawValue)
        mask |= (1 << CGEventType.tapDisabledByTimeout.rawValue)
        let callback: CGEventTapCallBack = { _, type, event, info in
            let tap = Unmanaged<ScrollTap>.fromOpaque(info!).takeUnretainedValue()
            if type == .scrollWheel { tap.onScroll() }
            if type == .tapDisabledByTimeout, let port = tap.port {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let p = CGEvent.tapCreate(tap: .cgSessionEventTap,
                                        place: .headInsertEventTap,
                                        options: .listenOnly,
                                        eventsOfInterest: CGEventMask(mask),
                                        callback: callback,
                                        userInfo: Unmanaged.passUnretained(self).toOpaque()) else {
            if !lastCreateFailed {
                lastCreateFailed = true
                Log.w("滚轮 tap 创建失败（辅助功能未授权？），已挂自愈，授权后自动补建")
            }
            armWatchdogs()
            return
        }
        if lastCreateFailed { Log.i("滚轮 tap 补建成功（辅助功能已授权）") }
        lastCreateFailed = false
        port = p
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, p, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: p, enable: true)
        armWatchdogs()
    }

    /// 自愈双保险（DragTap 同款，注释见那边）
    private func armWatchdogs() {
        if healthTimer == nil {
            healthTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
                self?.healthCheck()
            }
        }
        if axObserver == nil {
            axObserver = DistributedNotificationCenter.default().addObserver(
                forName: .init("com.apple.accessibility.api"), object: nil, queue: nil
            ) { [weak self] _ in
                DispatchQueue.main.async { self?.rebuild() }
            }
        }
    }

    private func healthCheck() {
        guard let p = port else {
            start()
            return
        }
        if !CFMachPortIsValid(p) { rebuild(); return }
        if !CGEvent.tapIsEnabled(tap: p) {
            CGEvent.tapEnable(tap: p, enable: true)
            Log.i("滚轮 tap 被系统禁用，已重新启用")
        }
    }

    private func rebuild() {
        teardownPort()
        start()
    }

    private func teardownPort() {
        if let p = port { CFMachPortInvalidate(p) }
        if let s = source { CFRunLoopRemoveSource(CFRunLoopGetMain(), s, .commonModes) }
        port = nil; source = nil
    }

    func stop() {
        teardownPort()
        healthTimer?.invalidate(); healthTimer = nil
        if let o = axObserver { DistributedNotificationCenter.default().removeObserver(o); axObserver = nil }
    }
}
