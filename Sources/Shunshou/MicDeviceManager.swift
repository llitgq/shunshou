import Foundation
import CoreAudio
import AVFoundation

// 麦克风设备管理（CoreAudio 底层，2026-11-16 语音选麦克风线）
// AVAudioEngine 的 inputNode 天然跟随系统默认输入；但一旦通过 kAudioOutputUnitProperty_CurrentDevice
// 显式指定过设备，HAL unit 就不再自动跟随默认变化——所以「跟随系统」也走显式设当前默认的路，
// 每次录音前统一重设，两种模式行为一致：系统里换默认输入，下一句话即跟上。
struct MicDeviceInfo: Identifiable, Equatable {
    let id: String      // 设备 UID（持久化键；设备名会重名）
    let name: String
}

enum MicDeviceManager {

    /// 枚举当前有输入流的设备
    static func listInputDevices() -> [MicDeviceInfo] {
        guard let ids = allDeviceIDs() else { return [] }
        var out: [MicDeviceInfo] = []
        for id in ids where hasInputStream(id) {
            if let uid = deviceString(id, kAudioDevicePropertyDeviceUID),
               let name = deviceName(id) {
                out.append(MicDeviceInfo(id: uid, name: name))
            }
        }
        return out
    }

    /// 把录音设备设到 engine 的 inputNode（必须在取 outputFormat / installTap 之前——设备不同格式不同）。
    /// preferredUID=nil 或指定设备已拔出 = 显式设系统默认输入。返回实际生效的设备名（写日志用）。
    @discardableResult
    static func apply(to inputNode: AVAudioInputNode, preferredUID: String?) -> String {
        guard let au = inputNode.audioUnit else { return "默认输入" }
        var target: AudioDeviceID = 0
        if let uid = preferredUID, !uid.isEmpty {
            target = deviceID(forUID: uid) ?? defaultDeviceID() ?? 0
        } else {
            target = defaultDeviceID() ?? 0
        }
        guard target != 0 else { return "默认输入" }
        var dev = target
        let st = AudioUnitSetProperty(au,
                                      kAudioOutputUnitProperty_CurrentDevice,
                                      kAudioUnitScope_Global, 0,
                                      &dev, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard st == noErr, let name = deviceName(target) else { return "默认输入" }
        return name
    }

    /// 设备插拔监听（设置页开着时自动刷新列表）；返回移除监听的闭包
    static func onDevicesChanged(_ block: @escaping () -> Void) -> () -> Void {
        let obj = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let cb: AudioObjectPropertyListenerBlock = { _, _ in block() }
        AudioObjectAddPropertyListenerBlock(obj, &addr, .main, cb)
        return {
            var a = addr
            AudioObjectRemovePropertyListenerBlock(obj, &a, .main, cb)
        }
    }

    // MARK: 私有

    private static func allDeviceIDs() -> [AudioDeviceID]? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(sys, &addr, 0, nil, &size) == noErr, size > 0 else { return nil }
        let n = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: n)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &ids) == noErr else { return nil }
        return ids
    }

    private static func defaultDeviceID() -> AudioDeviceID? {
        let sys = AudioObjectID(kAudioObjectSystemObject)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var dev = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &addr, 0, nil, &size, &dev) == noErr, dev != 0 else { return nil }
        return dev
    }

    private static func deviceID(forUID uid: String) -> AudioDeviceID? {
        guard let ids = allDeviceIDs() else { return nil }
        for id in ids {
            if let u = deviceString(id, kAudioDevicePropertyDeviceUID), u == uid { return id }
        }
        return nil
    }

    private static func hasInputStream(_ id: AudioDeviceID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &size) == noErr && size > 0
    }

    private static func deviceString(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var cf: CFString? = nil
        var size = UInt32(MemoryLayout<CFString?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &cf) == noErr, let s = cf else { return nil }
        return s as String
    }

    private static func deviceName(_ id: AudioDeviceID) -> String? {
        deviceString(id, kAudioDevicePropertyDeviceNameCFString)
    }
}
