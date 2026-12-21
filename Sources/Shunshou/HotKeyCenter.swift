import Foundation
import AppKit
import Carbon.HIToolbox

// 全局热键注册中心：全 app 只装一个 Carbon 事件 handler，按 hotKeyID 分发。
// 历史坑：多个 InstallEventHandler 挂同一 application target，任一热键事件所有 handler
// 全都收到——现在收敛为单 handler + ID 分发，从结构上根除。
// sync() 是唯一入口：开关拨动、改键、启动时都调，内部比对"当前生效键"自动增/删/换。
// 注册失败（被其他 app 占用）记进 lastError 供设置页展示。

@MainActor
final class HotKeyCenter {
    static let shared = HotKeyCenter()
    static let signature = OSType(0x53534854)   // 'SSHT'

    /// 热键编号（EventHotKeyID.id）：#1 截图标注、#2 OCR提字、#3 截屏翻译、#4 剪贴板历史、#5 语音输入、#6 划词翻译、#7 EverySearch
    enum ID {
        static let capture = 1
        static let ocr = 2
        static let translate = 3
        static let clipboard = 4
        static let voice = 5
        static let textTranslate = 6
        static let everySearch = 7
    }

    private var handlerRef: EventHandlerRef?
    private var refs: [Int: EventHotKeyRef] = [:]
    private var current: [Int: HotKeyConfig] = [:]
    private var fires: [Int: () -> Void] = [:]
    private(set) var lastError: [Int: String] = [:]
    /// 挂起暂存：录制新热键期间全部注销（否则按下已注册键会被系统热键通道劫走，
    /// 触发对应功能且录制器的 keyDown monitor 收不到事件——键录不进去的根因）
    private var suspendedSpecs: [Int: HotKeyConfig] = [:]

    /// 录制热键前调：全部注销（fires 回调保留，恢复时不用重设）
    func suspendAll() {
        guard suspendedSpecs.isEmpty else { return }   // 已挂起不重复
        suspendedSpecs = current
        for id in current.keys { unregister(id) }
        NSLog("[shunshou] 热键全部挂起（录制中，按键不会被劫）")
    }

    /// 录制结束/取消后调：按挂起前的键位全部重注册
    func resumeAll() {
        guard !suspendedSpecs.isEmpty else { return }
        let specs = suspendedSpecs
        suspendedSpecs = [:]
        for (id, spec) in specs { register(id, spec: spec) }
        NSLog("[shunshou] 热键恢复（%d 个）", current.count)
    }

    private func installHandlerOnce() {
        guard handlerRef == nil else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(),
                                         { _, event, _ -> OSStatus in
                                             // C 回调不能捕获上下文 → 读出 ID 回主线程分发
                                             var id = EventHotKeyID()
                                             if let e = event {
                                                 GetEventParameter(e, EventParamName(kEventParamDirectObject),
                                                                   EventParamType(typeEventHotKeyID),
                                                                   nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                                             }
                                             guard id.signature == HotKeyCenter.signature else { return noErr }
                                             let key = Int(id.id)
                                             Task { @MainActor in
                                                 HotKeyCenter.shared.dispatch(key)
                                             }
                                             return noErr
                                         }, 1, &eventType, nil, &handlerRef)
        if status != noErr {
            NSLog("[shunshou] 热键 handler 安装失败: \(status)")
        }
    }

    private func dispatch(_ id: Int) {
        fires[id]?()
    }

    /// 对齐到目标状态：enabled=false 注销；键位变化自动换键；fire 每次都刷新。
    func sync(id: Int, enabled: Bool, want: HotKeyConfig, fire: @escaping () -> Void) {
        installHandlerOnce()
        fires[id] = fire
        lastError[id] = nil
        if !enabled {
            if current[id] != nil { unregister(id) }
            return
        }
        if current[id] == want { return }
        if current[id] != nil { unregister(id) }
        register(id, spec: want)
    }

    private func register(_ id: Int, spec: HotKeyConfig) {
        var hkID = EventHotKeyID(signature: Self.signature, id: UInt32(id))
        var ref: EventHotKeyRef?
        let reg = RegisterEventHotKey(UInt32(spec.keyCode), UInt32(spec.modifiers),
                                      hkID, GetApplicationEventTarget(), 0, &ref)
        guard reg == noErr, let r = ref else {
            lastError[id] = "注册失败：该快捷键可能被其他应用占用"
            NSLog("[shunshou] 热键 #\(id) 注册失败: \(reg)")
            return
        }
        refs[id] = r
        current[id] = spec
        NSLog("[shunshou] 热键 #\(id)（\(spec.display)）已注册")
    }

    private func unregister(_ id: Int) {
        if let r = refs[id] { UnregisterEventHotKey(r) }
        refs[id] = nil
        current[id] = nil
    }
}

// keyCode → 键名（设置页/面板徽章显示用）。Carbon 键码表，覆盖常用键。
enum HotKeyDisplay {
    private static let names: [Int: String] = [
        0x00: "A", 0x01: "S", 0x02: "D", 0x03: "F", 0x04: "H", 0x05: "G",
        0x06: "Z", 0x07: "X", 0x08: "C", 0x09: "V", 0x0B: "B", 0x0C: "Q",
        0x0D: "W", 0x0E: "E", 0x0F: "R", 0x10: "Y", 0x11: "T",
        0x1F: "O", 0x20: "U", 0x22: "I", 0x23: "P", 0x25: "L",
        0x26: "J", 0x28: "K", 0x2D: "N", 0x2E: "M",
        0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5",
        0x16: "6", 0x1A: "7", 0x1C: "8", 0x19: "9", 0x1D: "0",
        0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x2A: "\\",
        0x2B: ",", 0x2F: ".", 0x2C: "/", 0x27: "'", 0x29: ";", 0x32: "`",
        0x24: "↩", 0x31: "空格", 0x30: "⇥", 0x33: "⌫", 0x39: "⇪",
        0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
        0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
    ]

    static func keyName(_ code: Int) -> String {
        names[code] ?? String(format: "键#%02X", code)
    }

    static func string(for hk: HotKeyConfig) -> String {
        var s = ""
        if hk.modifiers & 0x1000 != 0 { s += "⌃" }
        if hk.modifiers & 0x0200 != 0 { s += "⇧" }
        if hk.modifiers & 0x0800 != 0 { s += "⌥" }
        if hk.modifiers & 0x0100 != 0 { s += "⌘" }
        return s + keyName(hk.keyCode)
    }

    /// NSEvent.ModifierFlags → Carbon 掩码（CapsLock 忽略）
    static func carbonMods(_ flags: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if flags.contains(.command) { m |= 0x0100 }
        if flags.contains(.shift) { m |= 0x0200 }
        if flags.contains(.option) { m |= 0x0800 }
        if flags.contains(.control) { m |= 0x1000 }
        return m
    }
}
