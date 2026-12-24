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

    /// 从持久化快照恢复安装：blob/offsets 直接用磁盘版（跳过 72 万次 lowercased + 拼接，
    /// 这是「重启 ≤1s 就绪」的关键路径；格式见 ESIndexPersistence）
    func installRestored(entries: [ESIndexEntry], lowerNames: [String], lowerBlob: [UInt8],
                         lowerOffsets: [Int32], childrenByParent: [Int32: [Int32]], rootPath: String) {
        lock.lock()
        self.entries = entries
        self.lowerNames = lowerNames
        self.lowerBlob = lowerBlob
        self.lowerOffsets = lowerOffsets
        self.childrenByParent = childrenByParent
        self.rootPath = rootPath
        builtAt = Date()
        lock.unlock()
    }

    // ── M2 增量更新（空洞法）：数组永不移动，删除=dead 标记，新增=append ──
    /// 防抖批合并后一次锁内原子应用。deadIds=待删子树全体下标（watcher 先收集）；
    /// appended=新条目（parent 指向现有条目）；updates=同名文件的 size/mtime/flags 原地改。
    /// dead 比例阈值（膨胀控制）由 watcher 侧判断，超限时走全量重建压实。
    func applyIncremental(deadIds: Set<Int32>, appended: [ESIndexEntry],
                          updates: [(id: Int32, size: UInt64, mtime: TimeInterval, flags: UInt8)]) {
        lock.lock(); defer { lock.unlock() }

        // ① 原地改（同名文件元数据变化 / dead 打标记）——首次写入触发 CoW 拷贝，整批只一次
        for u in updates {
            if Int(u.id) < entries.count {
                entries[Int(u.id)].size = u.size
                entries[Int(u.id)].mtime = u.mtime
                entries[Int(u.id)].flags = u.flags
            }
        }
        for id in deadIds {
            if Int(id) < entries.count { entries[Int(id)].flags |= 4 }
        }

        // ② dead 从父 children 链摘除（子孙各自摘各自的父）
        for id in deadIds {
            let pa = entries[Int(id)].parent
            if pa >= 0, var sib = childrenByParent[pa] {
                sib.removeAll { $0 == id }
                childrenByParent[pa] = sib
            }
            childrenByParent[id] = nil
        }

        // ③ appended：blob 尾部追加 + 数组 append + children 挂接
        for e in appended {
            let lower = e.name.lowercased()
            lowerOffsets.append(Int32(lowerBlob.count))
            lowerBlob.append(contentsOf: lower.utf8)
            lowerBlob.append(0)
            lowerNames.append(lower)
            let id = Int32(entries.count)
            entries.append(e)
            let pa = e.parent
            if pa >= 0 { childrenByParent[pa, default: []].append(id) }
        }
    }

    /// 绝对路径 → 条目 id（root=0）。段匹配用原始名精确比对（FSEvents 给的是真实大小写）；
    /// 路径不在索引范围内 / 不存在 → nil。O(深度)，每层在 children 里线性查，防抖批外调用无锁争用压力。
    func entryID(atPath abs: String) -> Int32? {
        lock.lock(); defer { lock.unlock() }
        let root = rootPath.isEmpty ? NSHomeDirectory() : rootPath
        guard abs == root || abs.hasPrefix(root + "/") else { return nil }
        var cur: Int32 = 0
        let rel = abs == root ? "" : String(abs.dropFirst(root.count + 1))
        guard !rel.isEmpty else { return 0 }
        for seg in rel.split(separator: "/") {
            guard let kids = childrenByParent[cur] else { return nil }
            var next: Int32?
            for c in kids where entries[Int(c)].name == seg { next = c; break }
            guard let n = next else { return nil }
            cur = n
        }
        return cur
    }

    /// 子树全体下标（含自身）——dead 子树收集用。锁内快照式遍历。
    func descendants(of id: Int32) -> Set<Int32> {
        lock.lock(); defer { lock.unlock() }
        var result: Set<Int32> = [id]
        var stack = [id]
        while let cur = stack.popLast() {
            for c in childrenByParent[cur] ?? [] where !result.contains(c) {
                result.insert(c)
                stack.append(c)
            }
        }
        return result
    }

    /// dead 统计（膨胀控制阈值判断用）
    var deadCount: Int {
        lock.lock(); defer { lock.unlock() }
        var n = 0
        for e in entries where e.isDead { n += 1 }
        return n
    }

    // ── M2 watcher 读接口（diff 用；逐条取锁，批外调用无争用压力）──
    func childrenIDs(of id: Int32) -> [Int32] {
        lock.lock(); defer { lock.unlock() }
        return childrenByParent[id] ?? []
    }

    func isDead(_ id: Int32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return Int(id) < entries.count && entries[Int(id)].isDead
    }

    func entryName(_ id: Int32) -> String {
        lock.lock(); defer { lock.unlock() }
        return Int(id) < entries.count ? entries[Int(id)].name : ""
    }

    struct EntryInfo { let name: String; let size: UInt64; let mtime: TimeInterval; let flags: UInt8 }

    func entryInfo(_ id: Int32) -> EntryInfo? {
        lock.lock(); defer { lock.unlock() }
        guard Int(id) < entries.count else { return nil }
        let e = entries[Int(id)]
        return EntryInfo(name: e.name, size: e.size, mtime: e.mtime, flags: e.flags)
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
