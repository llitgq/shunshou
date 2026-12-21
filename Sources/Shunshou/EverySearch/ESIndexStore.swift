import Foundation

// ═══ EverySearch 常驻内存索引容器 ═══
// 构建期间查询走旧快照：builder 写私有数组，完成后一次性 install（swap 引用，O(1)）。
// 避免「渐进 append + 活快照」把数组 CoW 放大成每次 append O(n)。
// 快照零拷贝：Swift 数组赋值是引用共享（CoW），只读遍历不触发拷贝；
// install 后旧 buffer 由快照持有，内容不可变——锁外遍历安全。
final class ESIndexStore: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ESIndexEntry] = []
    private var lowerNames: [String] = []     // 与 entries 一一配对（逐条兜底路径用）
    private var childrenByParent: [Int32: [Int32]] = [:]
    // 全表 UTF8 blob（lowerNames 以 0x00 join——文件系统保证文件名不含 0x00）：
    // term/通配 fast 走 memmem 一次扫全表（72 万条 ~15MB，几 ms），比逐条 String.contains
    // 快一个量级（bench 实测 72 万条 term 查询 250-400ms → 目标 10ms 级，2026-12-21）
    private var lowerBlob: [UInt8] = []
    private var lowerOffsets: [Int32] = []    // 每条起始偏移；条目尾 = 下一条偏移-1

    struct Snapshot {
        public let entries: [ESIndexEntry]
        public let lowerNames: [String]
        public let lowerBlob: [UInt8]
        public let lowerOffsets: [Int32]
        public let childrenByParent: [Int32: [Int32]]
        public var count: Int { entries.count }
    }

    private(set) var builtAt: Date?
    private(set) var rootPath: String = ""

    var snapshot: Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(entries: entries, lowerNames: lowerNames, lowerBlob: lowerBlob,
                        lowerOffsets: lowerOffsets, childrenByParent: childrenByParent)
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return entries.count
    }

    func install(entries: [ESIndexEntry], childrenByParent: [Int32: [Int32]], rootPath: String) {
        let lower = entries.map { $0.name.lowercased() }
        var blob: [UInt8] = []
        var offsets: [Int32] = []
        blob.reserveCapacity(24 * lower.count)
        offsets.reserveCapacity(lower.count)
        for n in lower {
            offsets.append(Int32(blob.count))
            blob.append(contentsOf: n.utf8)
            blob.append(0)   // joiner
        }
        lock.lock()
        self.entries = entries
        self.lowerNames = lower
        self.lowerBlob = blob
        self.lowerOffsets = offsets
        self.childrenByParent = childrenByParent
        self.rootPath = rootPath
        builtAt = Date()
        lock.unlock()
    }

    /// 目录部分路径（结果显示用：沿 parent 链向上，不含文件名自身）。
    /// 只对 ≤500 条结果调用，逐条爬链无性能压力。
    func dirPath(_ i: Int, in s: Snapshot) -> String {
        var parts: [String] = []
        var cur = Int(s.entries[i].parent)
        while cur >= 0 {
            let e = s.entries[cur]
            parts.insert(e.name, at: 0)
            if e.parent < 0 { break }   // 根 name=完整扫描路径
            cur = Int(e.parent)
        }
        return parts.joined(separator: "/")
    }
}
