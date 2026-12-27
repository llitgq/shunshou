import Foundation
import AppKit

// 语音输入词表（v22）：识别后的文本层替换，零训练零模型。
// 设计对照 Cadenza Vocabulary.swift（MIT）实测经验，两条互补的匹配层：
//   ① 显式条目：term + aliases[]（"SQL→Skill" 这类"错写也是真词"的场景必须显式声明，
//      自动谐音会拦住它——Cadenza ACCURACY.md 与词表源码双重实锤）
//   ② 谐音兜底：拼音同音（前后鼻音合并）+ 英文混淆字母对（gbt→GPT 这种非词错写）
// 学习闭环：用户在识别卡片里手改文本 → VoiceEngine diff 出修正 → 自动写入 alias。
// 持久化：~/Library/Application Support/Shunshou/voice-vocab.json

struct VocabEntry: Codable, Equatable {
    var term: String            // 正确写法（"Skill"）
    var aliases: [String]       // 常见错写（["SQL", "skil"]，≤12 个）
}

struct VocabData: Codable {
    var schema = 1
    var entries: [VocabEntry] = []
}

final class VocabStore {
    static let shared = VocabStore()

    static let maxUserEntries = 2000
    static let maxAliases = 12

    private(set) var entries: [VocabEntry] = []
    private let url: URL

    private init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shunshou", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent("voice-vocab.json")
        if let data = try? Data(contentsOf: url) {
            if let d = try? JSONDecoder().decode(VocabData.self, from: data) {
                entries = d.entries
            } else {
                // 读自愈（阶段 2，与 Config 同款）：词表是用户训练数据，损坏先留档再回空表，
                // 绝不静默覆盖——下一次 save() 就会把原文件抹掉，留档是唯一的抢救机会。
                let f = DateFormatter()
                f.dateFormat = "yyyy-MM-dd-HHmmss"
                let archive = dir.appendingPathComponent("voice-vocab.json.corrupt-\(f.string(from: Date()))")
                if (try? FileManager.default.moveItem(at: url, to: archive)) != nil {
                    Log.e("voice-vocab.json 损坏（decode 失败），已留档 \(archive.lastPathComponent)，词表本次落空表")
                } else {
                    Log.e("voice-vocab.json 损坏（decode 失败）且留档失败，词表本次落空表")
                }
            }
        }
    }

    private func save() {
        let snapshot = VocabData(entries: entries)
        if let data = try? JSONEncoder().encode(snapshot) {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                VoiceLog.log("词表落盘失败：%@", error.localizedDescription)
            }
        } else {
            VoiceLog.log("词表编码失败")
        }
    }

    // MARK: 多处改动 diff（2026-11-15 v2：token 级对齐）
    // v1 字符级 LCS 实测碎裂：识别英文输出全大写、用户改成正常大小写，大小写敏感的
    // 字符锚点把整词撕成碎片（实锤存出 «laude»←«LOUD» 这种残词）。
    // v2 按 token 对齐（英文整词/汉字单字/数字串/标点串，大小写不敏感匹配），
    // 英文段落整体成对，不再撕碎。

    private struct VocabTok { let text: String; let lo: Int; let hi: Int }   // 字符数组下标区间

    /// 分词：CJK 汉字单字一 token；字母/数字连续归一；标点空白连续归一。
    private static func tokenize(_ chars: [Character]) -> [VocabTok] {
        enum Kind { case cjk, word, other }
        func kind(_ c: Character) -> Kind {
            if let s = c.unicodeScalars.first,
               (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
               || (0xF900...0xFAFF).contains(s.value) { return .cjk }
            if c.isLetter || c.isNumber { return .word }
            return .other
        }
        var out: [VocabTok] = []
        var i = 0
        while i < chars.count {
            let k = kind(chars[i])
            let lo = i
            i += 1
            while i < chars.count, k != .cjk, kind(chars[i]) == k { i += 1 }
            out.append(VocabTok(text: String(chars[lo..<i]), lo: lo, hi: i))
        }
        return out
    }

    /// old→new 的全部「旧段→新段」替换对（token 级 LCS 对齐）。
    /// 纯删/纯插一侧为空不产出；首尾标点空白剥掉；400 token 封顶。
    static func diffReplacements(_ old: String, _ new: String) -> [(oldSeg: String, newSeg: String)] {
        let oc = Array(old), nc = Array(new)
        let a = tokenize(oc), b = tokenize(nc)
        let n = a.count, m = b.count
        guard n > 0, m > 0, n <= 400, m <= 400 else { return [] }
        var lcs = Array(repeating: Array(repeating: 0, count: m + 1), count: n + 1)
        func same(_ x: VocabTok, _ y: VocabTok) -> Bool {
            x.text.caseInsensitiveCompare(y.text) == .orderedSame
        }
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i][j] = same(a[i], b[j]) ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
            }
        }
        // 收集连续改动段（token 下标区间）；段界=token 匹配处或一方耗尽
        var raw: [(del: Range<Int>, ins: Range<Int>)] = []
        var i = 0, j = 0
        while i < n, j < m {
            if same(a[i], b[j]) { i += 1; j += 1; continue }
            let d0 = i, i0 = j
            while i < n, j < m, !same(a[i], b[j]) {
                if lcs[i + 1][j] >= lcs[i][j + 1] { i += 1 } else { j += 1 }
            }
            raw.append((d0..<i, i0..<j))
        }
        // 段→替换对：一侧空（纯删/纯插）丢弃；切片保留原文，剥首尾标点空白
        let trim = CharacterSet.punctuationCharacters.union(.symbols).union(.whitespaces)
        var pairs: [(oldSeg: String, newSeg: String)] = []
        for r in raw where !r.del.isEmpty && !r.ins.isEmpty {
            let o = String(oc[a[r.del.lowerBound].lo..<a[r.del.upperBound - 1].hi])
                .trimmingCharacters(in: trim)
            let w = String(nc[b[r.ins.lowerBound].lo..<b[r.ins.upperBound - 1].hi])
                .trimmingCharacters(in: trim)
            if !o.isEmpty, !w.isEmpty, o.caseInsensitiveCompare(w) != .orderedSame {
                pairs.append((o, w))
            }
        }
        return pairs
    }

    // MARK: 词条管理（成功/拒绝都埋日志——2026-11-15 之前静默失败，用户点了「记住」查无实据）

    @discardableResult
    func addOrUpdate(term: String, alias: String) -> Bool {
        let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
        let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard VocabStore.valid(term), VocabStore.valid(alias), alias.caseInsensitiveCompare(term) != .orderedSame else {
            VoiceLog.log("词表拒绝：term=«%@» alias=«%@»（空/超长/含特殊字符/同词）", term, alias)
            return false
        }
        if let i = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) {
            if !entries[i].aliases.contains(where: { $0.caseInsensitiveCompare(alias) == .orderedSame }) {
                guard entries[i].aliases.count < VocabStore.maxAliases else {
                    VoiceLog.log("词表拒绝：«%@» 错写已满 %d 个", term, VocabStore.maxAliases)
                    return false
                }
                entries[i].aliases.append(alias)
                VoiceLog.log("词表追加：«%@» += «%@»（错写共 %d 个）", term, alias, entries[i].aliases.count)
            } else {
                VoiceLog.log("词表跳过：«%@» 已有错写 «%@»", term, alias)
                return true
            }
        } else {
            guard entries.count < VocabStore.maxUserEntries else {
                VoiceLog.log("词表拒绝：词条已满 %d 条", VocabStore.maxUserEntries)
                return false
            }
            entries.append(VocabEntry(term: term, aliases: [alias]))
            VoiceLog.log("词表新增：«%@» ← «%@»（词条共 %d 条）", term, alias, entries.count)
        }
        save()
        return true
    }

    func remove(term: String) {
        entries.removeAll { $0.term.caseInsensitiveCompare(term) == .orderedSame }
        save()
    }

    /// 删单个错写；删到零个连词条一起移除（设置页词表面板用）
    func removeAlias(term: String, alias: String) {
        guard let i = entries.firstIndex(where: { $0.term.caseInsensitiveCompare(term) == .orderedSame }) else { return }
        entries[i].aliases.removeAll { $0.caseInsensitiveCompare(alias) == .orderedSame }
        VoiceLog.log("词表删错写：«%@» -= «%@»", term, alias)
        if entries[i].aliases.isEmpty {
            VoiceLog.log("词表删词条：«%@»（错写已清空）", term)
            entries.remove(at: i)
        }
        save()
    }

    static func valid(_ s: String) -> Bool {
        !s.isEmpty && s.count <= 60 && s == s.trimmingCharacters(in: .whitespacesAndNewlines)
            && !s.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || $0 == "`" }
    }

    // MARK: 替换主入口

    /// 识别结果 → 词表修正后的文本。显式 alias 精确替换（大小写不敏感），
    /// 再跑谐音兜底（只动"非英文真词"的短 token，防误伤）。
    func apply(_ text: String) -> String {
        guard !entries.isEmpty else { return homophonePass(text) }
        var out = text
        for e in entries {
            for alias in e.aliases {
                out = replaceCaseInsensitive(out, target: alias, with: e.term)
            }
        }
        return homophonePass(out)
    }

    private func replaceCaseInsensitive(_ s: String, target: String, with replacement: String) -> String {
        guard !target.isEmpty else { return s }
        var result = ""
        var rest = Substring(s)
        let tLower = target.lowercased()
        while !rest.isEmpty {
            let r = rest.range(of: target, options: .caseInsensitive)
            guard let range = r else { result += rest; break }
            result += rest[..<range.lowerBound] + replacement
            rest = rest[range.upperBound...]
        }
        _ = tLower
        return result
    }

    // MARK: 谐音兜底（英文非词错写，如 gbt→GPT）

    /// 混淆字母对（清浊辅音+形近音近），来自 Cadenza 实战表
    private static let confusable: Set<String> = ["bp", "dt", "gk", "fv", "sz", "uv", "vw", "ck", "cs", "mn", "lr", "iy"]

    private static func confusable(_ a: Character, _ b: Character) -> Bool {
        confusable.contains(String([a, b])) || confusable.contains(String([b, a]))
    }

    /// token 是否是 key 的可信错写：长度≥3、首字母同、差一处且属于混淆对（或相邻交换）
    private static func soundsLike(_ token: String, _ key: String) -> Bool {
        let a = Array(token.lowercased()), b = Array(key.lowercased())
        guard a.count >= 3, b.count >= 3, a.first == b.first, a != b else { return false }
        if b.count == 3 {
            // 缩写：一个混淆辅音差异且 token 不含元音（"gbt"→GPT）
            guard a.count == 3, !a.contains(where: { "aeiou".contains($0) }) else { return false }
            let diff = (0..<3).filter { a[$0] != b[$0] }
            return diff.count == 1 && confusable(a[diff[0]], b[diff[0]])
        }
        // Damerau-Levenshtein 距离=1（错插/漏/换/相邻交换）
        return slipDistance(a, b) == 1
    }

    /// Damerau-Levenshtein（相邻交换算一次）
    static func slipDistance(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var d = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0...a.count { d[i][0] = i }
        for j in 0...b.count { d[0][j] = j }
        for i in 1...a.count {
            for j in 1...b.count {
                let cost = a[i-1] == b[j-1] ? 0 : 1
                d[i][j] = min(d[i-1][j] + 1, d[i][j-1] + 1, d[i-1][j-1] + cost)
                if i > 1, j > 1, a[i-1] == b[j-2], a[i-2] == b[j-1] {
                    d[i][j] = min(d[i][j], d[i-2][j-2] + 1)
                }
            }
        }
        return d[a.count][b.count]
    }

    /// NSSpellChecker 判"已知英文词"——真词不触发谐音（防误伤）。主线程限定（AppKit 要求）。
    private static func isKnownEnglishWord(_ token: String) -> Bool {
        guard Thread.isMainThread else { return true }
        let range = NSSpellChecker.shared.checkSpelling(of: token, startingAt: 0, language: "en",
                                                        wrap: false, inSpellDocumentWithTag: 0, wordCount: nil)
        return range.location == NSNotFound
    }

    /// 谐音层：逐 token 检查，只替换"非真词且与某 term soundsLike"的 token。
    /// 每轮只替换一次命中的首个 term（多命中时选 slipDistance 最小者）。
    private func homophonePass(_ text: String) -> String {
        guard !entries.isEmpty else { return text }
        let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard words.count > 0 else { return text }
        var out: [String] = []
        for w in words {
            let bare = w.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
            let prefix = w.prefix(w.count - (w.hasSuffix(bare) && !bare.isEmpty ? bare.count : 0))
            if bare.count >= 3, !VocabStore.isKnownEnglishWord(bare) {
                var best: (term: String, dist: Int)?
                for e in entries where VocabStore.soundsLike(bare, e.term) {
                    let dist = VocabStore.slipDistance(Array(bare.lowercased()), Array(e.term.lowercased()))
                    if best == nil || dist < best!.dist { best = (e.term, dist) }
                }
                if let best { out.append(String(prefix) + best.term); continue }
            }
            out.append(w)
        }
        return out.joined(separator: " ")
    }
}
