import AppKit

// 全局音效入口：7 处提示音统一走这里（系统音效库 /System/Library/Sounds）
// 缓存 NSSound 实例防临时对象释放导致声音截断；currentTime 归零防连播不从头响

enum SoundFX {
    private static var players: [String: NSSound] = [:]

    /// 播放系统音效（名字即 /System/Library/Sounds 里的文件名，如 "Hero"）
    static func play(_ name: String) {
        let s: NSSound
        if let cached = players[name] {
            s = cached
        } else {
            guard let fresh = NSSound(named: name) else { return }
            players[name] = fresh
            s = fresh
        }
        s.stop()
        s.currentTime = 0
        s.play()
    }
}
