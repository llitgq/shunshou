import Foundation
import zlib

// ═══ EverySearch 索引持久化（M2 定案，方案见 调研-EverySearch-20261221.md）═══
// 磁盘三段与内存对齐：header(48B) + entries(29B/条 紧凑) + namesBlob(原始名) + lowerBlob(小写名)。
// childrenByParent / lowerOffsets 不存：加载时从 parent 链 / 扫 0 重建（省 6MB + 序列化代码）。
// 失败零迁移：magic/版本/CRC/scope/段长 任一不符 → nil → 上层全量重建，永远可重建解决。
// 实测目标：45MB 加载 ≤1s、写盘 ~0.6s（均后台队列，NSLog 计时证据）。
enum ESIndexPersistence {

    static let magic = "ESIX"
    static let version: UInt32 = 1
    static let headerSize = 48
    static let entryBytes = 29   // nameOff4 + nameLen4 + parent4 + size8 + mtime8 + flags1

    struct LoadedIndex {
        let entries: [ESIndexEntry]
        let lowerNames: [String]
        let lowerBlob: [UInt8]
        let lowerOffsets: [Int32]
        let childrenByParent: [Int32: [Int32]]
        let rootPath: String
        let lastEventId: UInt64
    }

    static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shunshou", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("es-index.bin")
    }

    // ── 字节序：全程 little-endian 字节组装（读写对称，不做二次 swap）──
    private static func le32(_ b: UnsafePointer<UInt8>) -> UInt32 {
        UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }
    private static func le64(_ b: UnsafePointer<UInt8>) -> UInt64 {
        UInt64(le32(b)) | UInt64(le32(b + 4)) << 32
    }
    private static func storeLE32(_ v: UInt32, at p: UnsafeMutablePointer<UInt8>) {
        p[0] = UInt8(v & 0xFF); p[1] = UInt8((v >> 8) & 0xFF); p[2] = UInt8((v >> 16) & 0xFF); p[3] = UInt8((v >> 24) & 0xFF)
    }
    private static func storeLE64(_ v: UInt64, at p: UnsafeMutablePointer<UInt8>) {
        storeLE32(UInt32(v & 0xFFFFFFFF), at: p)
        storeLE32(UInt32(v >> 32), at: p + 4)
    }

    // ── 写盘：整块 Data 一次分配，各段顺序编码，CRC32 回填，原子写 ──
    static func save(entries: [ESIndexEntry], lowerBlob: [UInt8], rootPath: String,
                     scope: String, lastEventId: UInt64) throws {
        let t0 = CFAbsoluteTimeGetCurrent()
        let n = entries.count

        // ① rawBlob：原始名 \0 join（与 lowerBlob 同构；顺带记下每条偏移/长度）
        var rawBlob: [UInt8] = []
        rawBlob.reserveCapacity(max(lowerBlob.count, 16))
        var nameOffsets = [UInt32](repeating: 0, count: n)
        var nameLengths = [UInt32](repeating: 0, count: n)
        for (i, e) in entries.enumerated() {
            nameOffsets[i] = UInt32(rawBlob.count)
            let utf8 = Array(e.name.utf8)
            nameLengths[i] = UInt32(utf8.count)
            rawBlob.append(contentsOf: utf8)
            rawBlob.append(0)
        }

        // ② 整块编码
        let total = headerSize + n * entryBytes + rawBlob.count + lowerBlob.count
        let rootUTF8 = Array(rootPath.utf8)
        var data = Data(count: total + rootUTF8.count)
        data.withUnsafeMutableBytes { raw in
            let base = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
            var p = 0
            // header：magic(4) version(4) scope(1) reserved(3) n(4) rootLen(4) rawLen(8) lowerLen(8) lastEventId(8) crc(4) = 48
            for b in Array(magic.utf8) { base[p] = b; p += 1 }
            storeLE32(version, at: base + p); p += 4
            base[p] = scope == "disk" ? 1 : 0; p += 1
            p += 3
            storeLE32(UInt32(truncatingIfNeeded: n), at: base + p); p += 4
            storeLE32(UInt32(rootUTF8.count), at: base + p); p += 4
            storeLE64(UInt64(rawBlob.count), at: base + p); p += 8
            storeLE64(UInt64(lowerBlob.count), at: base + p); p += 8
            storeLE64(lastEventId, at: base + p); p += 8
            storeLE32(0, at: base + p); p += 4               // crc 占位
            // rootPath 段（紧跟 header）
            for b in rootUTF8 { base[p] = b; p += 1 }
            // entries 段
            for i in 0..<n {
                let e = entries[i]
                storeLE32(nameOffsets[i], at: base + p); p += 4
                storeLE32(nameLengths[i], at: base + p); p += 4
                storeLE32(UInt32(bitPattern: e.parent), at: base + p); p += 4
                storeLE64(e.size, at: base + p); p += 8
                storeLE64(e.mtime.bitPattern, at: base + p); p += 8
                base[p] = e.flags; p += 1
            }
            // 两段 blob
            rawBlob.withUnsafeBufferPointer { memcpy(base + p, $0.baseAddress!, rawBlob.count) }
            p += rawBlob.count
            lowerBlob.withUnsafeBufferPointer { memcpy(base + p, $0.baseAddress!, lowerBlob.count) }
            p += lowerBlob.count
            // ③ CRC32 覆盖整块（crc 字段此刻为 0，加载时同口径清零复算）
            let crc = UInt32(crc32(0, base, uInt(p)))
            storeLE32(crc, at: base + headerSize - 4)
        }

        try data.write(to: fileURL, options: .atomic)
        NSLog("[everysearch-persist] 写盘 %.0f ms（%d 条，%.1f MB）",
              (CFAbsoluteTimeGetCurrent() - t0) * 1000, n, Double(data.count) / 1_048_576)
    }

    // ── 加载：CRC → header → 段长一致性 → 解 entries → 重建 children/offsets/lowerNames ──
    static func load(scope: String) -> LoadedIndex? {
        let t0 = CFAbsoluteTimeGetCurrent()
        guard let data = try? Data(contentsOf: fileURL), data.count > headerSize else { return nil }

        // CRC 先行（crc 字段清零副本复算；45MB ~100ms，损坏早退）
        let stored: UInt32 = data.withUnsafeBytes { buf in
            le32(buf.baseAddress!.assumingMemoryBound(to: UInt8.self).advanced(by: headerSize - 4))
        }
        var verify = data
        verify.withUnsafeMutableBytes { buf in
            buf.baseAddress!.advanced(by: headerSize - 4).storeBytes(of: UInt32(0), as: UInt32.self)
        }
        let computed: UInt32 = verify.withUnsafeBytes { buf in
            UInt32(crc32(0, buf.baseAddress!.assumingMemoryBound(to: UInt8.self), uInt(buf.count)))
        }
        guard stored == computed else {
            NSLog("[everysearch-persist] CRC 不符（存 %08x ≠ 算 %08x）→ 丢弃", stored, computed)
            return nil
        }

        return data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) -> LoadedIndex? in
            let base = buf.baseAddress!.assumingMemoryBound(to: UInt8.self)

            // header
            let magicArr = Array(magic.utf8)
            for (i, b) in magicArr.enumerated() where base[i] != b { return nil }
            guard le32(base + 4) == version else { return nil }
            let diskScope = base[8] == 1 ? "disk" : "home"
            guard diskScope == scope else { return nil }
            let n = Int(Int32(bitPattern: le32(base + 12)))
            let rootLen = Int(le32(base + 16))
            let rawLen = Int(le64(base + 20))
            let lowerLen = Int(le64(base + 28))
            let lastEventId = le64(base + 36)
            guard n >= 0, rootLen > 0,
                  headerSize + rootLen + n * entryBytes + rawLen + lowerLen == data.count else { return nil }
            let rootPath = String(decoding: UnsafeBufferPointer(start: base.advanced(by: headerSize), count: rootLen), as: UTF8.self)
            let entriesStart = headerSize + rootLen

            // entries：29B/条解出，name 从 rawBlob 切
            let rawStart = entriesStart + n * entryBytes
            let rawBase = base.advanced(by: rawStart)
            var entries = [ESIndexEntry]()
            entries.reserveCapacity(n)
            var p = entriesStart
            for _ in 0..<n {
                let off = Int(le32(base + p)); p += 4
                let len = Int(le32(base + p)); p += 4
                let parent = Int32(bitPattern: le32(base + p)); p += 4
                let size = le64(base + p); p += 8
                let mtimeBits = le64(base + p); p += 8
                let flags = base[p]; p += 1
                entries.append(ESIndexEntry(
                    name: String(decoding: UnsafeBufferPointer(start: rawBase + off, count: len), as: UTF8.self),
                    parent: parent, size: size,
                    mtime: TimeInterval(bitPattern: mtimeBits), flags: flags))
            }

            // lowerBlob 段 + 扫 0 重建 offsets / 切 lowerNames
            let lowerBlob = Array(UnsafeBufferPointer(start: base.advanced(by: rawStart + rawLen), count: lowerLen))
            var offsets = [Int32](repeating: 0, count: n)
            var lowerNames = [String](repeating: "", count: n)
            var oi = 0, segStart = 0
            while oi < n {
                guard let z = lowerBlob[segStart...].firstIndex(of: 0) else { return nil }   // 段长与条目数不齐=损坏
                offsets[oi] = Int32(segStart)
                lowerNames[oi] = String(decoding: lowerBlob[segStart..<z], as: UTF8.self)
                oi += 1
                segStart = z + 1
            }

            // childrenByParent：parent 链一遍重建
            var children: [Int32: [Int32]] = [:]
            children.reserveCapacity(n / 4)
            for i in 0..<n {
                let pa = entries[i].parent
                if pa >= 0 { children[pa, default: []].append(Int32(i)) }
            }

            NSLog("[everysearch-persist] 加载 %.0f ms（%d 条，%.1f MB，lastEventId %llu）",
                  (CFAbsoluteTimeGetCurrent() - t0) * 1000, n, Double(data.count) / 1_048_576, lastEventId)
            return LoadedIndex(entries: entries, lowerNames: lowerNames, lowerBlob: lowerBlob,
                               lowerOffsets: offsets, childrenByParent: children,
                               rootPath: rootPath, lastEventId: lastEventId)
        }
    }
}
