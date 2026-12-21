import Foundation
import Darwin

// ═══ EverySearch 搜索执行 ═══
// 性能定案（2026-12-21 bench）：term/通配 fast 走「AST 预编译 → blob memmem 全表命中集」，
// 主循环对每条 O(1) 查集合——72 万条 term 查询从逐条 contains 的 250-400ms 降到 10ms 级。
// 逐条路径仅剩：case-sensitive（原域匹配）、花哨通配（通用 fnmatch）。
// 路径词（含 /）同机制：目录段命中 + children BFS 传播后代。
struct ESResult: Identifiable {
    let id: Int32           // 条目下标（稳定，快照内有效）
    let name: String
    let isDir: Bool
    let size: UInt64
    let mtime: TimeInterval
    let dirPath: String     // 所在目录（不含文件名）
    let sfSymbol: String
}

struct ESQueryOutput {
    let hits: [ESResult]
    let total: Int
    let elapsedMs: Double
}

enum ESSearchEngine {
    static func search(store: ESIndexStore, text: String, limit: Int = 500) -> ESQueryOutput {
        let t0 = CFAbsoluteTimeGetCurrent()
        let parsed = ESQueryParser.parse(text)
        guard let root = parsed.root else {
            return ESQueryOutput(hits: [], total: 0, elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000)
        }
        let s = store.snapshot

        // 预编译：term / fast wildcard → blob 命中集合（.setHit 槽位）；其余节点保持
        var sets: [Set<Int32>] = []
        let compiledRaw = compile(root, s, parsed.caseSensitive, &sets)
        // pathMatch 的 slot 是 pathWords 下标（相对语义）；compile 已占槽，统一加上偏移
        let pathBase = sets.count
        let compiled = pathBase == 0 ? compiledRaw : rewritePathSlots(compiledRaw, pathBase)
        // 路径词：seeds=目录段命中（段=路径组件，只取目录条目），children BFS 传播后代。
        // seeds 复用 blob memmem（一次扫全表）替代 O(n) lowerNames.contains 逐条扫描
        if !parsed.pathWords.isEmpty {
            let ch = s.childrenByParent
            for w in parsed.pathWords {
                let seeds = blobContains(Array(w.utf8), s).filter { s.entries[Int($0)].isDir }
                var set = seeds
                var stack = Array(seeds)
                while let cur = stack.popLast() {
                    for c in ch[cur] ?? [] where !set.contains(c) {
                        set.insert(c)
                        stack.append(c)
                    }
                }
                sets.append(set)
            }
        }

        var hits: [ESResult] = []
        var total = 0
        let cs = parsed.caseSensitive
        for i in 0..<s.count {
            if s.entries[i].isDead { continue }   // M2 空洞法：dead 条目（blob 段仍在）不得命中
            if evaluate(compiled, i, s, sets, cs) {
                total += 1
                if hits.count < limit {
                    let e = s.entries[i]
                    hits.append(ESResult(id: Int32(i), name: e.name, isDir: e.isDir, size: e.size,
                                         mtime: e.mtime, dirPath: store.dirPath(i, in: s), sfSymbol: e.sfSymbol))
                }
            }
        }
        return ESQueryOutput(hits: hits, total: total, elapsedMs: (CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }

    // ── 预编译：可走 blob 的节点换成 setHit 槽位（集合按 slot 追加进 sets）──
    /// pathMatch 槽位偏移：compile 产物先占 sets 前段，路径词集合后 append，
    /// 故树内所有 pathMatch(slot) 需整体平移 pathBase 才对上真实槽位
    private static func rewritePathSlots(_ n: ESQueryNode, _ base: Int) -> ESQueryNode {
        switch n {
        case .pathMatch(let slot): return .pathMatch(slot: slot + base)
        case .and(let subs): return .and(subs.map { rewritePathSlots($0, base) })
        case .or(let subs): return .or(subs.map { rewritePathSlots($0, base) })
        case .not(let sub): return .not(rewritePathSlots(sub, base))
        default: return n
        }
    }

    private static func compile(_ node: ESQueryNode, _ s: ESIndexStore.Snapshot, _ cs: Bool,
                                _ sets: inout [Set<Int32>]) -> ESQueryNode {
        switch node {
        case .term(let lower, let original):
            if cs { return .term(lower: lower, original: original) }   // 原域逐条
            sets.append(blobContains(Array(lower.utf8), s))
            return .setHit(slot: sets.count - 1)
        case .wildcard(let w):
            if cs { return .wildcard(w) }
            switch w.fast {
            case .prefix(let p):
                sets.append(blobAnchored(Array(p.utf8), s, matchStart: true))
                return .setHit(slot: sets.count - 1)
            case .suffix(let x):
                sets.append(blobAnchored(Array(x.utf8), s, matchStart: false))
                return .setHit(slot: sets.count - 1)
            case .contains(let m):
                sets.append(blobContains(Array(m.utf8), s))
                return .setHit(slot: sets.count - 1)
            case nil:
                return .wildcard(w)   // 花哨 pattern：通用 fnmatch 逐条
            }
        case .not(let x):
            return .not(compile(x, s, cs, &sets))
        case .and(let ns):
            return .and(ns.map { compile($0, s, cs, &sets) })
        case .or(let ns):
            return .or(ns.map { compile($0, s, cs, &sets) })
        default:
            return node
        }
    }

    // ── blob 扫描（memmem 全表 + 二分定位条目）──

    /// pos → 条目下标（二分最大 i 使 offsets[i] <= pos）
    private static func entryAt(_ pos: Int, _ offsets: [Int32], _ n: Int) -> Int {
        var lo = 0, hi = n - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if Int(offsets[mid]) <= pos { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// 条目 i 的文件名字节尾（exclusive，不含 0x00 joiner）
    private static func entryTail(_ i: Int, _ offsets: [Int32], _ blobCount: Int) -> Int {
        i + 1 < offsets.count ? Int(offsets[i + 1]) - 1 : blobCount - 1
    }

    /// 全表 memmem：needle 命中于文件名内部任意位置 → 命中条目集合
    private static func blobContains(_ needle: [UInt8], _ s: ESIndexStore.Snapshot) -> Set<Int32> {
        var hits: Set<Int32> = []
        guard !needle.isEmpty, needle.count <= s.lowerBlob.count else { return hits }
        s.lowerBlob.withUnsafeBufferPointer { hb in
            needle.withUnsafeBufferPointer { nb in
                guard let hbase = hb.baseAddress, let nbase = nb.baseAddress else { return }
                var start = 0
                let n = s.count
                while start <= hb.count - nb.count {
                    guard let p = memmem(hbase + start, hb.count - start, nbase, nb.count) else { break }
                    // p 本身是绝对指针，差值即 blob 内绝对位置；再加 start 会双重计数
                    let pos = UnsafeRawPointer(p) - UnsafeRawPointer(hbase)
                    let entry = Int32(entryAt(pos, s.lowerOffsets, n))
                    if !s.entries[Int(entry)].isDead { hits.insert(entry) }
                    start = pos + 1
                }
            }
        }
        return hits
    }

    /// 锚定 memmem：matchStart=true 只认条目起始（prefix）；false 只认条目结尾（suffix）
    private static func blobAnchored(_ needle: [UInt8], _ s: ESIndexStore.Snapshot,
                                     matchStart: Bool) -> Set<Int32> {
        var hits: Set<Int32> = []
        guard !needle.isEmpty, needle.count <= s.lowerBlob.count else { return hits }
        let n = s.count
        s.lowerBlob.withUnsafeBufferPointer { hb in
            needle.withUnsafeBufferPointer { nb in
                guard let hbase = hb.baseAddress, let nbase = nb.baseAddress else { return }
                var start = 0
                while start <= hb.count - nb.count {
                    guard let p = memmem(hbase + start, hb.count - start, nbase, nb.count) else { break }
                    // 同 blobContains：差值即绝对位置
                    let pos = UnsafeRawPointer(p) - UnsafeRawPointer(hbase)
                    let i = entryAt(pos, s.lowerOffsets, n)
                    guard !s.entries[i].isDead else { start = pos + 1; continue }   // dead 段跳过
                    if matchStart {
                        if Int(s.lowerOffsets[i]) == pos { hits.insert(Int32(i)) }
                    } else {
                        if entryTail(i, s.lowerOffsets, hb.count) == pos + nb.count { hits.insert(Int32(i)) }
                    }
                    start = pos + 1
                }
            }
        }
        return hits
    }

    // ── 求值（预编译后：命中型节点全为 O(1) set 查表）──
    private static func evaluate(_ n: ESQueryNode, _ i: Int, _ s: ESIndexStore.Snapshot,
                                 _ sets: [Set<Int32>], _ cs: Bool) -> Bool {
        switch n {
        case .setHit(let slot):
            return slot < sets.count && sets[slot].contains(Int32(i))

        case .term(_, let original):
            // 仅 case-sensitive 到这（否则已被 compile 换成 setHit）
            return s.entries[i].name.contains(original)

        case .wildcard(let w):
            // 仅花哨 pattern 到这（fast 已被 compile 换成 setHit）
            let name = cs ? s.entries[i].name : s.lowerNames[i]
            return ESQueryParser.wildcardMatch(Array(cs ? w.original : w.patternLower), Array(name))

        case .exts(let set):
            guard let ext = s.entries[i].lowerExt else { return false }
            return set.contains(ext)

        case .size(let sz):
            let v = s.entries[i].size
            if let lo = sz.min, v < lo { return false }
            if let hi = sz.max, v > hi { return false }
            return true

        case .date(let d):
            let t = s.entries[i].mtime
            if let lo = d.min, t < lo { return false }
            if let hi = d.max, t >= hi { return false }   // max 不含（对齐 parser 端点口径）
            return true

        case .pathMatch(let slot):
            return slot < sets.count && sets[slot].contains(Int32(i))

        case .and(let ns):
            for x in ns where !evaluate(x, i, s, sets, cs) { return false }
            return true

        case .or(let ns):
            for x in ns where evaluate(x, i, s, sets, cs) { return true }
            return false

        case .not(let x):
            return !evaluate(x, i, s, sets, cs)
        }
    }
}
