import Foundation

// ═══ EverySearch 查询语法（Everything 子集，定案见 调研-EverySearch-20261221.md 3.3） ═══
// 空格=AND · | =OR（词内连写 a|b）· ! 前缀=排除 · 引号包空格短语
// 含 / 的词=路径段匹配（词按 / 分段，每段独立匹配「目录段名及其全部后代」）
// 通配 * ?（整名 fnmatch，常见形态走 fast 特例）· ext:a;b · size:>Nmb / N..M · case:（全局修饰）
// 运算优先级（Everything 同）：! > 隐含 AND > |
// ⚠️ indirect 必须保留：递归 enum 的普通布局会撞上本机 Swift 编译器 IRGen
// AllocStackHoisting 崩溃（EnumImplStrategy::get，2026-12-21 三次编译实锤），
// payload 包 struct 都绕不开，indirect（堆上 payload）绕开。
indirect enum ESQueryNode {
    case term(lower: String, original: String)
    case wildcard(WildcardNode)
    case exts(Set<String>)
    case size(SizeNode)
    case date(DateNode)
    case pathMatch(slot: Int)     // 指向 ESSearchEngine 预计算的后代集合
    case setHit(slot: Int)        // 指向 blob memmem 预命中集合（term/fast wildcard 编译产物）
    case and([ESQueryNode])
    case or([ESQueryNode])
    case not(ESQueryNode)
}

/// wildcard 三元关联值包 struct（绕 Swift 编译器 IRGen 崩溃：多关联值 enum 触发
/// AllocStackHoisting/convertEnumType 崩，2026-12-21 编译实锤）
struct WildcardNode {
    let patternLower: String
    let original: String
    let fast: FastMatch?
}

/// size 区间（min/max 含端点，nil=开放）
struct SizeNode {
    let min: UInt64?
    let max: UInt64?
}

/// dm: 日期区间（mtime 语义，秒级，nil=开放）
struct DateNode {
    let min: TimeInterval?
    let max: TimeInterval?
}

/// 通配 fast 特例：O(n) 原地 has* 操作，覆盖 *.ext / 词* / *词* 三大常见形态；
/// 其余形态回退通用 fnmatch（慢路径，可接受）
enum FastMatch {
    case prefix(String)
    case suffix(String)
    case contains(String)
}

struct ESParsedQuery {
    let root: ESQueryNode?          // nil=空查询
    let pathWords: [String]         // pathMatch(slot) 按下标引用
    let caseSensitive: Bool
}

enum ESQueryParser {
    static func parse(_ text: String) -> ESParsedQuery {
        var caseSensitive = false
        var pathWords: [String] = []
        var nodes: [ESQueryNode] = []
        for tok in tokenize(text) {
            if tok.lowercased() == "case:" { caseSensitive = true; continue }
            // 词内 | 拆 OR：每段各自解析（可各自带 ! 前缀，Everything 语义 (!a)|b）
            let parts = tok.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            var subs: [ESQueryNode] = []
            for p in parts where !p.isEmpty {
                if let n = parseSegment(p, &caseSensitive, &pathWords) { subs.append(n) }
            }
            guard !subs.isEmpty else { continue }
            nodes.append(subs.count == 1 ? subs[0] : .or(subs))
        }
        guard !nodes.isEmpty else {
            return ESParsedQuery(root: nil, pathWords: pathWords, caseSensitive: caseSensitive)
        }
        return ESParsedQuery(root: .and(nodes), pathWords: pathWords, caseSensitive: caseSensitive)
    }

    /// tokenize：空格切分，引号段成词（引号剥掉，段内空格保留）
    private static func tokenize(_ s: String) -> [String] {
        var toks: [String] = []
        var cur = ""
        var inQuote = false
        for ch in s {
            switch ch {
            case "\"":
                inQuote.toggle()
            case " " where !inQuote:
                if !cur.isEmpty { toks.append(cur); cur = "" }
            default:
                cur.append(ch)
            }
        }
        if !cur.isEmpty { toks.append(cur) }
        return toks
    }

    /// 单段（已拆 |）：剥 ! 前缀 → 按形态分类
    private static func parseSegment(_ seg: String, _ caseSensitive: inout Bool,
                                     _ pathWords: inout [String]) -> ESQueryNode? {
        var t = seg
        var negated = false
        if t.hasPrefix("!") { negated = true; t.removeFirst() }
        guard !t.isEmpty else { return nil }
        let lowerT = t.lowercased()

        let node: ESQueryNode?
        if lowerT.hasPrefix("ext:") {
            let set = Set(t.dropFirst(4).split(separator: ";").map { $0.lowercased() })
            node = set.isEmpty ? nil : .exts(set)
        } else if lowerT.hasPrefix("size:") {
            node = parseSize(String(t.dropFirst(5)))
        } else if lowerT.hasPrefix("dm:") {
            node = parseDate(String(t.dropFirst(3)))
        } else if t.contains("/") {
            // 路径词：分段（每段独立传播后代），or 组合
            let segs = t.split(separator: "/").map { $0.lowercased() }.filter { !$0.isEmpty }
            guard !segs.isEmpty else { return nil }
            var subs: [ESQueryNode] = []
            for w in segs {
                subs.append(.pathMatch(slot: pathWords.count))
                pathWords.append(w)
            }
            node = subs.count == 1 ? subs[0] : .or(subs)
        } else if t.contains("*") || t.contains("?") {
            node = .wildcard(WildcardNode(patternLower: lowerT, original: t, fast: fastMatch(lowerT)))
        } else {
            node = .term(lower: lowerT, original: t)
        }
        guard let n = node else { return nil }
        return negated ? .not(n) : n
    }

    /// fast 特例提取：单 * 在首=后缀、在尾=前缀；首尾各一（中间无 * ?）=包含
    private static func fastMatch(_ p: String) -> FastMatch? {
        guard p.contains("*") else { return nil }
        let stars = p.filter { $0 == "*" }.count
        if stars == 1 {
            if p.hasPrefix("*") { return .suffix(String(p.dropFirst())) }
            if p.hasSuffix("*") { return .prefix(String(p.dropLast())) }
        } else if stars == 2 && p.hasPrefix("*") && p.hasSuffix("*") {
            let mid = String(p.dropFirst().dropLast())
            if !mid.isEmpty && !mid.contains("*") && !mid.contains("?") { return .contains(mid) }
        }
        return nil
    }

    /// size:>100mb / >=1gb / <500kb / 100mb..1gb / 200.. / ..5mb / 精确值
    /// 单位：字节缺省；k/kb、m/mb、g/gb、t/tb（1024 进制，Everything 同）
    private static func parseSize(_ raw: String) -> ESQueryNode? {
        func value(_ str: String) -> UInt64? {
            var num = ""
            var unit = ""
            for ch in str.lowercased() {
                if ch.isNumber || ch == "." { num.append(ch) } else { unit.append(ch) }
            }
            guard let base = Double(num), base >= 0 else { return nil }
            switch unit {
            case "": return UInt64(base)
            case "k", "kb": return UInt64(base * 1024)
            case "m", "mb": return UInt64(base * 1024 * 1024)
            case "g", "gb": return UInt64(base * 1024 * 1024 * 1024)
            case "t", "tb": return UInt64(base * 1024 * 1024 * 1024 * 1024)
            default: return nil
            }
        }
        let s = raw.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        if s.contains("..") {
            let parts = s.split(separator: "..", omittingEmptySubsequences: false).map(String.init)
            if parts.count == 1 {
                guard let lo = value(parts[0]) else { return nil }
                return .size(SizeNode(min: lo, max: nil))                     // "N.." 开放上端
            }
            let lo = parts[0].isEmpty ? nil : value(parts[0])        // "..M" 开放下端
            let hi = parts[1].isEmpty ? nil : value(parts[1])
            if lo == nil && hi == nil { return nil }
            return .size(SizeNode(min: lo, max: hi))
        }
        if s.hasPrefix(">="), let v = value(String(s.dropFirst(2))) { return .size(SizeNode(min: v, max: nil)) }
        if s.hasPrefix(">"), let v = value(String(s.dropFirst(1))) { return .size(SizeNode(min: v + 1, max: nil)) }
        if s.hasPrefix("<="), let v = value(String(s.dropFirst(2))) { return .size(SizeNode(min: nil, max: v)) }
        if s.hasPrefix("<"), let v = value(String(s.dropFirst(1))) {
            return .size(SizeNode(min: nil, max: v > 0 ? v - 1 : 0))
        }
        guard let v = value(s) else { return nil }
        return .size(SizeNode(min: v, max: v))
    }

    /// dm: 日期函数（mtime 语义；区间 min 含 max 不含）
    /// today/yesterday/thisweek/thismonth/thisyear · Ndays（含今天共 N 天）
    /// · yyyy-MM-dd（当天）· >d / <d · d1..d2（缺边=开放）
    private static func parseDate(_ raw: String) -> ESQueryNode? {
        func dayStart(_ str: String) -> Date? {
            let p = str.split(separator: "-").map(String.init)
            guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]),
                  (1...9999).contains(y), (1...12).contains(m), (1...31).contains(d) else { return nil }
            var c = DateComponents(); c.year = y; c.month = m; c.day = d
            return Calendar.current.date(from: c)
        }
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return nil }
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func interval(_ d: Date, _ comp: Calendar.Component) -> Date? {
            cal.dateInterval(of: comp, for: d)?.start
        }

        if s.contains("..") {
            let parts = s.split(separator: "..", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 2 else { return nil }
            let lo = parts[0].isEmpty ? nil : dayStart(parts[0])
            let hi = parts[1].isEmpty ? nil : dayStart(parts[1])
            if lo == nil && hi == nil { return nil }
            return .date(DateNode(min: lo?.timeIntervalSince1970,
                                  max: hi.flatMap { cal.date(byAdding: .day, value: 1, to: $0) }?.timeIntervalSince1970))
        }
        if s.hasPrefix(">"), let d = dayStart(String(s.dropFirst(1))) {
            return .date(DateNode(min: d.timeIntervalSince1970, max: nil))
        }
        if s.hasPrefix("<"), let d = dayStart(String(s.dropFirst(1))) {
            return .date(DateNode(min: nil, max: d.timeIntervalSince1970))
        }
        switch s {
        case "today":
            return .date(DateNode(min: today.timeIntervalSince1970, max: nil))
        case "yesterday":
            let y = cal.date(byAdding: .day, value: -1, to: today)
            return .date(DateNode(min: y?.timeIntervalSince1970, max: today.timeIntervalSince1970))
        case "thisweek":
            return .date(DateNode(min: interval(today, .weekOfYear)?.timeIntervalSince1970, max: nil))
        case "thismonth":
            return .date(DateNode(min: interval(today, .month)?.timeIntervalSince1970, max: nil))
        case "thisyear":
            return .date(DateNode(min: interval(today, .year)?.timeIntervalSince1970, max: nil))
        default: break
        }
        if s.hasSuffix("days"), let n = Int(s.dropLast(4)), n >= 1 {
            let start = cal.date(byAdding: .day, value: -(n - 1), to: today)
            return .date(DateNode(min: start?.timeIntervalSince1970, max: nil))
        }
        if let d = dayStart(s) {
            let next = cal.date(byAdding: .day, value: 1, to: d)
            return .date(DateNode(min: d.timeIntervalSince1970, max: next?.timeIntervalSince1970))
        }
        return nil
    }

    /// 通用整名通配（双指针回溯，经典算法）。调用方保证 p/s 同域（全 lower 或全原文）。
    static func wildcardMatch(_ p: [Character], _ s: [Character]) -> Bool {
        var pi = 0, si = 0
        var starP = -1, starS = 0
        while si < s.count {
            if pi < p.count && (p[pi] == s[si] || p[pi] == "?") {
                pi += 1; si += 1
            } else if pi < p.count && p[pi] == "*" {
                starP = pi; starS = si; pi += 1
            } else if starP >= 0 {
                pi = starP + 1; si = starS + 1; starS += 1
            } else {
                return false
            }
        }
        while pi < p.count && p[pi] == "*" { pi += 1 }
        return pi == p.count
    }
}
