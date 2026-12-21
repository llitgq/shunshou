import Foundation

// ═══ EverySearch 索引条目（平铺数组 + parent 下标链，Everything 同思路不存全路径字符串） ═══
// 内存定案见 调研-EverySearch-20261221.md 3.2：百万文件 ≈100-150MB；
// lowercase 副本数组（ESIndexStore）+~30% 换查询速度。
struct ESIndexEntry {
    var name: String          // 文件名（不含路径）；0 号位=扫描根，name=完整扫描路径
    var parent: Int32         // 父条目下标；-1=根
    var size: UInt64          // 文件自身大小；目录恒 0（不做 du 聚合）
    var mtime: TimeInterval
    var flags: UInt8          // bit0 isDir / bit1 isSymlink / bit2 dead（M2 空洞法删除标记，数组永不移动）

    var isDir: Bool { flags & 1 != 0 }
    var isSymlink: Bool { flags & 2 != 0 }
    var isDead: Bool { flags & 4 != 0 }
    var kind: FileKind { FileKind.of(name: name, isDir: isDir, isSymlink: isSymlink, fileSize: size) }

    /// 小写扩展名（热路径：NSString.pathExtension 每条分配太贵，手找最后一个 '.'）
    var lowerExt: String? {
        guard !isDir, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return nil }
        return String(name[name.index(after: dot)...]).lowercased()
    }

    /// 结果列表图标（FileKind → SF Symbol）
    var sfSymbol: String {
        if isSymlink { return "link" }
        switch kind {
        case .folder:  return "folder"
        case .app:     return "app"
        case .video:   return "film"
        case .audio:   return "music.note"
        case .image:   return "photo"
        case .archive: return "doc.zipper"
        case .doc:     return "doc.text"
        case .code:    return "curlybraces"
        case .other:   return "doc"
        }
    }
}
