import Foundation
import Darwin

// ═══ EverySearch 索引构建器 ═══
// 改造自 BigFiles/Scanner.swift 的 ScanEngine：getattrlistbulk 布局定案（MODTIME 16B 坑、
// 游标按实际请求位序推进）、跨卷三件套拦截（挂载点路径集 + /System/Volumes/ 前缀 + dev 对比）
// 全部原样搬运——坑的来龙去脉见 Scanner.swift 头注释，此处不重复。
// 差异：产出平铺 ESIndexEntry 数组（id=数组下标，构建期间锁内连续分配）而非 BFNode 树；
// 写私有数组、完成时一次性 install（原因见 ESIndexStore 头注释）。
final class ESIndexBuilder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [ESIndexEntry] = []
    private var children: [Int32: [Int32]] = [:]
    private var queue: [(Int32, String)] = []   // (目录下标, 全路径)
    private var pending = 0
    private var cancelled = false
    private var finished = false
    private var files = 0
    private var nextID: Int32 = 1               // 0 号=根（init 里占位）
    private var denied = 0
    private var crossVol = 0
    private var progressSeq = 0
    private var lastProgressAt = 0.0
    private let rootPath: String
    private let rootDev: UInt32
    private let mountPoints: Set<String>
    private let workers: Int

    init(rootPath: String) {
        var p = rootPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        self.rootPath = p
        var st = stat()
        stat(p, &st)
        self.rootDev = UInt32(st.st_dev)
        var set: Set<String> = []
        // 挂载点清单（勿带 .skipHiddenVolumes——Preboot/VM 隐藏卷正是要拦的，Scanner.swift 同款）
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: []) ?? []
        for u in volumes {
            var vp = u.path
            while vp.count > 1 && vp.hasSuffix("/") { vp.removeLast() }
            set.insert(vp)
        }
        self.mountPoints = set
        self.workers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount))
        NSLog("[everysearch] builder 根=\(p) dev=\(rootDev) 挂载点=\(set.count) workers=\(workers)")
        entries = [ESIndexEntry(name: p, parent: -1, size: 0, mtime: 0, flags: 1)]
        queue = [(0, p)]
        pending = 1
    }

    func cancel() {
        lock.lock()
        cancelled = true
        queue.removeAll()
        lock.unlock()
    }

    /// 启动 worker 池；onProgress/onDone 均派回主线程
    func run(onProgress: @escaping @MainActor (Int, Int) -> Void,             // files, seq
             onDone: @escaping @MainActor ([ESIndexEntry], [Int32: [Int32]], Int, Int, Int) -> Void) {
        for _ in 0..<workers {
            Task.detached(priority: .userInitiated) { [weak self] in
                self?.workerLoop(onProgress: onProgress, onDone: onDone)
            }
        }
    }

    private func workerLoop(onProgress: @escaping @MainActor (Int, Int) -> Void,
                            onDone: @escaping @MainActor ([ESIndexEntry], [Int32: [Int32]], Int, Int, Int) -> Void) {
        let bufSize = 1 << 20
        let buf = UnsafeMutableRawPointer.allocate(byteCount: bufSize, alignment: 16)
        defer { buf.deallocate() }
        while true {
            var task: (Int32, String)?
            lock.lock()
            if !cancelled && queue.isEmpty && pending > 0 {
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.0002)
                continue
            }
            if cancelled || (queue.isEmpty && pending == 0) {
                lock.unlock()
                tryFinish(onDone: onDone)
                return
            }
            if !queue.isEmpty { task = queue.removeLast() }
            lock.unlock()
            if let (dirID, path) = task { processDir(dirID, path: path, buf: buf, bufSize: bufSize, onProgress: onProgress) }
            lock.lock()
            pending -= 1
            let nowDone = pending == 0 && queue.isEmpty
            lock.unlock()
            if nowDone { tryFinish(onDone: onDone) }
        }
    }

    private func tryFinish(onDone: @escaping @MainActor ([ESIndexEntry], [Int32: [Int32]], Int, Int, Int) -> Void) {
        lock.lock()
        if finished { lock.unlock(); return }
        finished = true
        let (e, c, f, d, cv) = (entries, children, files, denied, crossVol)
        lock.unlock()
        NSLog("[everysearch] 构建完成：%d 条（文件 %d，无权限 %d，跨卷拦 %d）", e.count, f, d, cv)
        Task { @MainActor in
            onDone(e, c, f, d, cv)
        }
    }

    /// 单目录：getattrlistbulk 循环 + 解析 + id 连续分配 + 批量提交 + 子目录入队
    private func processDir(_ dirID: Int32, path dirPath: String,
                            buf: UnsafeMutableRawPointer, bufSize: Int,
                            onProgress: @escaping @MainActor (Int, Int) -> Void) {
        var al = AttrListBF()
        // 布局照 Scanner.swift 定案：MODTIME 槽 16B，TOTALSIZE 随游标跟随
        al.commonattr = A_RETURNED | A_NAME | A_DEVID | A_OBJTYPE | A_MODTIME
        al.fileattr = A_FILE_TOTALSIZE

        let fd = open(dirPath, O_RDONLY | O_DIRECTORY)
        if fd < 0 {
            lock.lock()
            denied += 1
            lock.unlock()
            return
        }
        defer { close(fd) }

        // 本地收集（无锁），目录处理完一次性锁内提交
        var localEntries: [(String, UInt64, TimeInterval, UInt8)] = []     // name, size, mtime, flags
        var localDirTasks: [(String, String)] = []                         // name, 全路径（含跨卷过滤后）
        var localDirIDs: [Int32] = []                                      // 与 localDirTasks 对齐（锁内分配）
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

                var p = off + 32
                var dev: UInt32 = rootDev
                if (setCommon & A_DEVID) != 0 { dev = rd32(p); p += 4 }
                let otype: UInt32 = (setCommon & A_OBJTYPE) != 0 ? rd32(p) : 0
                if (setCommon & A_OBJTYPE) != 0 { p += 4 }
                var mtime: TimeInterval = 0
                if (setCommon & A_MODTIME) != 0 {
                    let sec = Int32(bitPattern: rd32(p))     // timespec64 低 32 位（Scanner.swift 定案）
                    mtime = sec > 0 ? TimeInterval(sec) : 0
                    p += 16                                   // ⚠️ 实测 16B：{i64 sec, i64 nsec}
                }
                let fsize: UInt64 = (setFile & A_FILE_TOTALSIZE) != 0 ? rd64(p) : 0

                var name: String?
                if nameLen > 0, nameLen < 4096 {
                    name = String(cString: buf.advanced(by: off + 24 + nameOff).assumingMemoryBound(to: CChar.self))
                }

                off += entryLen
                done += 1
                guard let name, !name.isEmpty else { continue }

                if otype == VDIR {
                    let cp = dirPath.hasSuffix("/") ? dirPath + name : dirPath + "/" + name
                    // 跨卷三件套拦截（Scanner.swift 定案，勿动）
                    if cp != dirPath && (dev != rootDev || mountPoints.contains(cp) || cp.hasPrefix("/System/Volumes/")) {
                        lock.lock()
                        crossVol += 1
                        lock.unlock()
                        continue
                    }
                    localDirTasks.append((name, cp))
                } else {
                    var flags: UInt8 = 0
                    if otype == VLNK { flags |= 2 }
                    localEntries.append((name, otype == VLNK ? 0 : fsize, mtime, flags))
                    localBytes += fsize
                    localFilesN += 1
                }
            }
        }

        // 锁内批量提交：id 连续段分配（数组顺序=id 顺序不变式）
        lock.lock()
        if cancelled { lock.unlock(); return }
        let total = localEntries.count + localDirTasks.count
        let base = nextID
        nextID += Int32(total)
        var appended = 0
        // 先文件（无 id 依赖），后目录（分配 id、children 挂接、入队）——顺序只影响数组序，不影响正确性
        for (name, size, mtime, flags) in localEntries {
            let id = base + Int32(appended)
            appended += 1
            entries.append(ESIndexEntry(name: name, parent: dirID, size: size, mtime: mtime, flags: flags))
            // 文件也必须挂 children：路径词 BFS 靠它传播后代（M1 只挂目录导致 /dir 查询漏全部文件，
            // 2026-12-21 持久化对账 children 93244 vs 724362 暴露）
            children[dirID, default: []].append(id)
        }
        for (name, cp) in localDirTasks {
            let id = base + Int32(appended)
            appended += 1
            entries.append(ESIndexEntry(name: name, parent: dirID, size: 0, mtime: 0, flags: 1))
            children[dirID, default: []].append(id)
            localDirIDs.append(id)
        }
        for (i, t) in localDirTasks.enumerated() {
            queue.append((localDirIDs[i], t.1))
            pending += 1
        }
        files += localFilesN
        let now = CFAbsoluteTimeGetCurrent()
        let fireProgress = now - lastProgressAt > 0.15
        if fireProgress { lastProgressAt = now }
        let f = files
        progressSeq += 1
        let sq = progressSeq
        lock.unlock()
        if fireProgress {
            Task { @MainActor in onProgress(f, sq) }
        }
    }
}
