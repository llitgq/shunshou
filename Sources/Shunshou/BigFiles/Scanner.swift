import Foundation
import Darwin
import SwiftUI

// ═══ 查找大文件：扫描引擎 + 树模型 ═══
// 核心=getattrlistbulk 批量目录枚举（一次系统调用返回整批目录项带类型/大小）+ 并行目录队列。
// 预研实测（A5-Scratch/20261114-shunshou-大文件预研/bench.swift）：31.1万文件 3.0-3.4s，比 FileManager.enumerator 快 ~2 倍。
//
// getattrlistbulk 布局定案（2026-11-14 hex 逐字节校准 + man getattrlist(2)）：
//   每条记录: [u32 总长][attribute_set_t 20字节: common/vol/dir/file/fork 各 u32 位图]
//             [属性按 sys/attr.h 宏定义顺序排列，RETURNED set 永远最前]
//   ATTR_CMN_NAME(0x1) = attrreference_t{dataoffset i32, length u32}，数据在 ref起点+dataoffset
//   ATTR_CMN_DEVID(0x2) = u32；ATTR_CMN_OBJTYPE(0x8) = u32 (vtype_t: VREG=1 VDIR=2 VLNK=5)
//   ATTR_CMN_MODTIME(0x400) = ⚠️ 实测 16B timespec64 {i64 tv_sec, i64 tv_nsec}（2026-11-14 devprobe13
//     三配置 hex 定案，推翻手册 8B 说法）：sec 在前 4B（低 32 位），nsec 槽在 +8；按 8B 跳过会把
//     nsec 当 fsize 读——nsec<10⁹ × 119 万文件 ≈ 550TB，正是 546TB 垃圾总量的真因。
//   ATTR_CMN_ERROR(0x20000000) = u32（ERROR 位无辜：此前"ERROR+MODTIME 组合触发内核 bug"系误诊，
//     真因即上面的 MODTIME 16B；ERROR 可正常请求，但现版不再请求——出错条目由 open 失败计数兜底）
//   ATTR_FILE_TOTALSIZE(0x2) = u64（fileattr 域；⚠️ ATTR_CMN_DATALENGTH 不存在，大小在 file 域；
//     ⚠️ 请求 MODTIME 时 TOTALSIZE 落在 MODTIME 槽 +16，一切按实际请求位序推进游标，不能按固定偏移）
//   ⚠️ 宏位值不能凭记忆写，全部以 SDK sys/attr.h 为准
//
//   ⚠️ 跨卷判定不能用 DEVID（2026-11-14 实锤：getattrlistbulk 对挂载点条目返回的 DEVID
//     = 枚举目录所在卷（父卷）的 dev，/System/Volumes 下 12 个挂载点全部报同值 16777230，
//     导致全盘扫描把 Data 卷 171GB 重复计入，总量虚胖 425GB vs df 实际 183GB）。
//     定案=init 时 getfsstat 预取全部挂载点路径集合，入队前按路径跳过；
//     firmlink 合成条目（/Users /Applications /Library）不是挂载点、不在集合内，照常走入只算一次。
//   ⚠️ ATTR_DIR_MOUNTSTATUS 兜底不可用：请求组合会让 getattrlistbulk 返回 -1（EINVAL），放弃。

// ─── attrlist C 结构同布局替身（Swift 未导出位值宏，自建同布局结构直传指针） ───
struct AttrListBF {
    var bitmapcount: CUnsignedShort = 5
    var reserved: CUnsignedShort = 0
    var commonattr: UInt32 = 0
    var volattr: UInt32 = 0
    var dirattr: UInt32 = 0
    var fileattr: UInt32 = 0
    var forkattr: UInt32 = 0
}

let A_RETURNED: UInt32 = 0x80000000
let A_ERROR: UInt32   = 0x20000000
let A_NAME: UInt32    = 0x00000001
let A_DEVID: UInt32   = 0x00000002
let A_OBJTYPE: UInt32 = 0x00000008
let A_MODTIME: UInt32 = 0x00000400   // 真值（sys/attr.h）；0x80=PAROBJID 勿用
let A_FILE_TOTALSIZE: UInt32 = 0x00000002   // fileattr 域

// vtype_t
let VREG: UInt32 = 1
let VDIR: UInt32 = 2
let VLNK: UInt32 = 5

// ─── 文件类型分类 + 着色 ───
enum FileKind: Equatable {
    case folder, app, video, audio, image, archive, doc, code, other

    /// fileSize：供 .ts 这类双重身份扩展名按大小分拣（2026-11-15 全盘对账发现
    /// 8.4万个 node_modules 的 TypeScript 代码被误归"视频"——代码 KB 级，真 MPEG-TS 视频
    /// 几百 MB 级，10MB 分界干净利落）
    static func of(name: String, isDir: Bool, isSymlink: Bool, fileSize: UInt64 = 0) -> FileKind {
        if isSymlink { return .other }
        if isDir { return name.hasSuffix(".app") || name.hasSuffix(".bundle") ? .app : .folder }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "mp4", "mov", "mkv", "avi", "m4v", "webm", "flv", "wmv":
            return .video
        case "ts":
            return fileSize >= 10_000_000 ? .video : .other   // 双重身份：MPEG-TS 视频 vs TypeScript 代码
        case "mp3", "wav", "flac", "m4a", "aac", "ogg", "aiff", "wma":
            return .audio
        case "jpg", "jpeg", "png", "gif", "heic", "heif", "webp", "tiff", "tif", "bmp", "raw", "dng", "psd", "svg":
            return .image
        case "zip", "rar", "7z", "tar", "gz", "bz2", "xz", "dmg", "pkg", "iso":
            return .archive
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "rtf", "pages", "numbers", "key", "epub", "csv":
            return .doc
        case "swift", "py", "js", "ts", "json", "html", "css", "c", "cpp", "h", "go", "rs", "java", "sh", "yaml", "yml", "xml", "toml", "ipynb", "lua":
            return .code
        default:
            return .other
        }
    }

    /// 着色（固定色相，深浅色通用；不涉财经红涨绿跌语义）
    var colorForDisplay: Color {
        switch self {
        case .folder:  return Color(hue: 0.58, saturation: 0.28, brightness: 0.66)
        case .app:     return Color(hue: 0.72, saturation: 0.42, brightness: 0.58)
        case .video:   return Color(hue: 0.80, saturation: 0.45, brightness: 0.60)
        case .audio:   return Color(hue: 0.92, saturation: 0.40, brightness: 0.58)
        case .image:   return Color(hue: 0.55, saturation: 0.45, brightness: 0.60)
        case .archive: return Color(hue: 0.07, saturation: 0.48, brightness: 0.62)
        case .doc:     return Color(hue: 0.14, saturation: 0.32, brightness: 0.60)
        case .code:    return Color(hue: 0.35, saturation: 0.38, brightness: 0.56)
        case .other:   return Color(nsColor: .systemGray)
        }
    }

    var label: String {
        switch self {
        case .folder: return "文件夹"; case .app: return "应用"; case .video: return "视频"
        case .audio: return "音频"; case .image: return "图片"; case .archive: return "压缩包"
        case .doc: return "文档"; case .code: return "代码"; case .other: return "其他"
        }
    }
}

// ─── 树节点 ───
final class BFNode {
    let name: String          // 根节点=完整扫描路径；其余=文件名
    let isDir: Bool
    let isSymlink: Bool
    weak var parent: BFNode?
    var children: [BFNode] = []          // 仅目录有（挂接在引擎锁内完成）
    var ownSize: UInt64 = 0              // 文件自身大小；目录恒 0（du 口径）
    var subtreeSize: UInt64 = 0          // 子树聚合（文件=ownSize）
    var fileCount = 0                    // 子树文件数
    var dirCount = 0                     // 子树目录数（不含自己）
    var deniedInside = false             // 子树内有跳过的无权限目录
    let modDate: Date?
    let dev: UInt32

    init(name: String, isDir: Bool, isSymlink: Bool, modDate: Date?, dev: UInt32) {
        self.name = name
        self.isDir = isDir
        self.isSymlink = isSymlink
        self.modDate = modDate
        self.dev = dev
    }

    var kind: FileKind { FileKind.of(name: name, isDir: isDir, isSymlink: isSymlink, fileSize: ownSize) }
    var isApp: Bool { isDir && (name.hasSuffix(".app") || name.hasSuffix(".bundle")) }
    var displayName: String { isDir && name == "/" ? "磁盘根" : name }

    /// 从父树摘除自己（删除后调用），随后需重新聚合
    func detach() {
        guard let p = parent else { return }
        p.children.removeAll { $0 === self }
        parent = nil
    }

    /// DFS 全树聚合（完成后/删除后调用；31 万节点毫秒级）
    @discardableResult
    func aggregate() -> (UInt64, Int, Int) {
        var size = ownSize
        var fc = isDir ? 0 : 1
        var dc = 0
        var denied = false
        for c in children {
            let r = c.aggregate()
            size += r.0; fc += r.1; dc += r.2
            if c.deniedInside { denied = true }
        }
        if isDir { dc += 1 }
        subtreeSize = size
        fileCount = fc
        dirCount = dc
        deniedInside = denied
        return (size, fc, dc)
    }

    /// 根到本节点的链（面包屑用，从根到叶）
    func breadcrumb() -> [BFNode] {
        var chain: [BFNode] = []
        var n: BFNode? = self
        while let x = n { chain.append(x); n = x.parent }
        return chain.reversed()
    }

    /// 全路径（删除/Finder 用）：根 name=完整路径，逐级拼
    func fullPath() -> String {
        let chain = breadcrumb()
        guard chain.count > 1 else { return chain[0].name }
        let rootName = chain[0].name
        let rest = chain.dropFirst().map { $0.name }.joined(separator: "/")
        return rootName.hasSuffix("/") ? rootName + rest : rootName + "/" + rest
    }
}

// ═══ 扫描引擎（后台 worker 池） ═══
final class ScanEngine: @unchecked Sendable {
    private let lock = NSLock()            // 队列/计数/挂接/进度 一把锁（挂接点每目录一次，微秒级）
    private var queue: [(BFNode, String)] = []   // (目录节点, 全路径)
    private var pending = 0                // 在途任务数
    private var cancelled = false
    private var finished = false
    private var files = 0
    private var bytes: UInt64 = 0
    private var progressSeq = 0           // 进度快照序号：Task 异步派发不保序，主线程按 seq 拒旧（2026-11-15
                                          // 全盘对账时实锤：顶栏定格在扫描中途旧值 113.92GB，树却完整 133.19GB）
    private var denied = 0                 // 无权限跳过目录数
    private var crossVol = 0               // 跨卷/挂载点跳过数
    private let root: BFNode
    private let rootDev: UInt32
    private let mountPoints: Set<String>   // getfsstat 预取（挂载点判定唯一可靠口径，见头注释）
    private let workers: Int
    private var lastProgressAt = 0.0

    init(root: BFNode, rootDev: UInt32, rootPath: String) {
        self.root = root
        self.rootDev = rootDev
        var set: Set<String> = []
        // 挂载点清单（含隐藏卷；勿带 .skipHiddenVolumes，Preboot/VM 这些隐藏卷正是要拦的）
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        for u in volumes {
            var p = u.path
            while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
            set.insert(p)
        }
        self.mountPoints = set
        NSLog("[bigfiles] mountPoints=\(set.count): \(set.sorted().joined(separator: " "))")
        self.workers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
        queue = [(root, rootPath)]
        pending = 1
    }

    func cancel() {
        lock.lock()
        cancelled = true
        queue.removeAll()
        lock.unlock()
    }

    /// 启动 worker 池；onProgress/onDone 均派回主线程
    func run(onProgress: @escaping @MainActor (Int, UInt64, Int, Int) -> Void,
             onDone: @escaping @MainActor (BFNode, Int, Int) -> Void) {
        for _ in 0..<workers {
            Task.detached(priority: .userInitiated) { [weak self] in
                self?.workerLoop(onProgress: onProgress, onDone: onDone)
            }
        }
    }

    private func workerLoop(onProgress: @escaping @MainActor (Int, UInt64, Int, Int) -> Void,
                            onDone: @escaping @MainActor (BFNode, Int, Int) -> Void) {
        let bufSize = 1 << 20
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        while true {
            var task: (BFNode, String)?
            lock.lock()
            if !cancelled && queue.isEmpty && pending > 0 {
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.0002)   // 队列暂时空：短睡等兄弟线程续料
                continue
            }
            if cancelled || (queue.isEmpty && pending == 0) {
                lock.unlock()
                tryFinish(onDone: onDone)
                return
            }
            if !queue.isEmpty { task = queue.removeLast() }
            lock.unlock()
            if let (node, path) = task { processDir(node, path: path, buf: buf, bufSize: bufSize, onProgress: onProgress) }
            lock.lock()
            pending -= 1
            let nowDone = pending == 0 && queue.isEmpty
            lock.unlock()
            if nowDone { tryFinish(onDone: onDone) }
        }
    }

    private func tryFinish(onDone: @escaping @MainActor (BFNode, Int, Int) -> Void) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let d = denied, cv = crossVol
        lock.unlock()
        let rootCopy = root
        rootCopy.aggregate()
        let top5 = rootCopy.children.sorted { $0.subtreeSize > $1.subtreeSize }.prefix(5)
            .map { "\($0.name)=\(ByteCountFormatter.string(fromByteCount: Int64($0.subtreeSize), countStyle: .file))" }
            .joined(separator: ", ")
        NSLog("[bigfiles] 完成 top5: \(top5)")
        Task { @MainActor in
            onDone(rootCopy, d, cv)
        }
    }

    /// 单目录：getattrlistbulk 循环 + 解析 + 挂接 + 子目录入队
    private func processDir(_ dirNode: BFNode, path dirPath: String,
                            buf: UnsafeMutableRawPointer, bufSize: Int,
                            onProgress: @escaping @MainActor (Int, UInt64, Int, Int) -> Void) {
        var al = AttrListBF()
        // 布局实测见头注释（2026-11-14 devprobe12/13 hex 定案）：MODTIME 槽=16B，TOTALSIZE 随游标跟随。
        // 此前"去掉 ERROR 位修复垃圾大小"系误诊——真因是 MODTIME 按 8B 跳过导致 fsize 错位读到纳秒槽。
        al.commonattr = A_RETURNED | A_NAME | A_DEVID | A_OBJTYPE | A_MODTIME
        al.fileattr = A_FILE_TOTALSIZE

        let fd = open(dirPath, O_RDONLY | O_DIRECTORY)
        if fd < 0 {
            lock.lock()
            denied += 1
            dirNode.deniedInside = true
            lock.unlock()
            return
        }
        defer { close(fd) }

        var localChildren: [BFNode] = []
        var localTasks: [(BFNode, String)] = []
        var localBytes: UInt64 = 0
        var localFilesN = 0

        while true {
            let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
            if n <= 0 { break }
            var done = 0
            var off = 0
            while done < n {
                let entryLen = Int(buf.load(fromByteOffset: off, as: UInt32.self))
                guard entryLen >= 20, entryLen <= bufSize else { done = Int(n); break }
                func rd32(_ o: Int) -> UInt32 { buf.load(fromByteOffset: o, as: UInt32.self) }
                func rd64(_ o: Int) -> UInt64 { buf.load(fromByteOffset: o, as: UInt64.self) }

                let setCommon = rd32(off + 4)
                let setFile = rd32(off + 16)
                let nameOff = Int(Int32(bitPattern: rd32(off + 24)))
                let nameLen = Int(rd32(off + 28))

                // 游标：NAME ref(8B) 之后按宏序条件读 DEVID→OBJTYPE→MODTIME→ERROR
                var p = off + 32
                var dev: UInt32 = rootDev
                if (setCommon & A_DEVID) != 0 { dev = rd32(p); p += 4 }
                let otype: UInt32 = (setCommon & A_OBJTYPE) != 0 ? rd32(p) : 0
                if (setCommon & A_OBJTYPE) != 0 { p += 4 }
                var mdate: Date?
                if (setCommon & A_MODTIME) != 0 {
                    let sec = Int32(bitPattern: rd32(p))     // timespec64 tv_sec 低 32 位（i64，2026 年内高位恒 0）
                    mdate = sec > 0 ? Date(timeIntervalSince1970: TimeInterval(sec)) : nil
                    p += 16                                   // ⚠️ 实测 16B：{i64 sec, i64 nsec}——少跳会吃掉 nsec 槽
                }
                let err: UInt32 = (setCommon & A_ERROR) != 0 ? rd32(p) : 0
                if (setCommon & A_ERROR) != 0 { p += 4 }
                let fsize: UInt64 = (setFile & A_FILE_TOTALSIZE) != 0 ? rd64(p) : 0

                // name 数据（dataoffset 相对 ref 起点 off+24）
                var name: String?
                if nameLen > 0, nameLen < 4096 {
                    name = String(cString: buf.advanced(by: off + 24 + nameOff).assumingMemoryBound(to: CChar.self))
                }

                off += entryLen
                done += 1
                if err != 0 { continue }
                guard let name, !name.isEmpty else { continue }

                if otype == VDIR {
                    let cp = dirPath.hasSuffix("/") ? dirPath + name : dirPath + "/" + name
                    // 跨卷/挂载点拦截（2026-11-14 三件套定案）：
                    // ① 路径集为主（DEVID 对挂载点失效）② /System/Volumes/ 前缀全拦：
                    //    Data 是 firmlink 锚（整棵子树与根下 /Users /Applications /private 等合成条目
                    //    是同一份数据，走了就双计 171GB），Preboot/Update/VM 等是挂载卷且部分不在
                    //    mountedVolumeURLs 清单里——前缀拦截比维护清单稳 ③ dev 对比兜外置卷
                    if cp != dirPath && (dev != rootDev || mountPoints.contains(cp) || cp.hasPrefix("/System/Volumes/")) {
                        lock.lock()
                        crossVol += 1
                        if crossVol <= 12 { NSLog("[bigfiles] 拦截: \(cp) dev=\(dev)") }
                        lock.unlock()
                        continue
                    }
                    let child = BFNode(name: name, isDir: true, isSymlink: false, modDate: mdate, dev: dev)
                    child.parent = dirNode
                    localChildren.append(child)
                    localTasks.append((child, cp))
                } else {
                    let child = BFNode(name: name, isDir: false, isSymlink: otype == VLNK,
                                       modDate: mdate, dev: dev)
                    child.ownSize = otype == VLNK ? 0 : fsize
                    child.parent = dirNode
                    localChildren.append(child)
                    localBytes += child.ownSize
                    localFilesN += 1
                }
            }
        }

        // 挂接 + 入队 + 进度（一把锁）
        lock.lock()
        if cancelled { lock.unlock(); return }
        dirNode.children.append(contentsOf: localChildren)
        for t in localTasks { queue.append(t); pending += 1 }
        files += localFilesN
        bytes += localBytes
        let now = CFAbsoluteTimeGetCurrent()
        let fireProgress = now - lastProgressAt > 0.15
        if fireProgress { lastProgressAt = now }
        let f = files, b = bytes, dd = denied
        progressSeq += 1
        let sq = progressSeq
        lock.unlock()
        if fireProgress {
            Task { @MainActor in onProgress(f, b, dd, sq) }
        }
    }
}

// ─── Full Disk Access 探针（扫描 ~/Library 等保护区需要 FDA） ───
enum FDAProbe {
    /// 能否枚举 TCC 保护目录（~/Library/Mail）。true=有权限（或有等效授权）
    static func hasAccess() -> Bool {
        let probe = NSHomeDirectory() + "/Library/Mail"
        let fd = open(probe, O_RDONLY | O_DIRECTORY)
        if fd < 0 { return false }
        defer { close(fd) }
        var al = AttrListBF()
        al.commonattr = A_RETURNED | A_NAME
        let bufSize = 4096
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        let n = getattrlistbulk(fd, &al, buf, bufSize, 0)
        return n >= 0
    }
}
