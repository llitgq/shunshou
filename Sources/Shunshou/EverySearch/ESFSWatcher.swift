import AppKit
import CoreServices
import Foundation

// ═══ EverySearch 文件变更监听（M2）：FSEvents → 防抖 → 单目录 diff（空洞法）═══
// 信任链（方案定案见 调研-EverySearch-20261221.md M2）：
//   快照加载信任 → FSEvents since lastEventId 续传 → MustScanSubDirs/丢段/根变更
//   → 全量重建兜底 → 用户手动「重建」永远兜底。
// 事件语义（FileEvents 模式逐文件/目录报）：条目事件 dirty 其父目录 → 500ms 防抖 →
//   后台逐目录 FileManager 列举 diff → store.applyIncremental（锁内原子）。
// diff 发现的新目录：当场递归收集子树（拷入目录树/目录改名一步到位；symlink 不跟随、
// 跨卷跳过，语义对齐 builder）。parent 用「未来 id」= store.count + 批内下标，
// 与 applyIncremental 的分配规则一致（diffQueue 串行，批间 store.count 不漂移）。
// watch-first：Manager 在扫盘前先挂流，扫描期间的变更只累积 dirtyPaths（phase!=.ready
// 不 flush），install 后 rearm → drain，杜绝「扫描窗口盲区」。
// 膨胀控制：dead 超 max(3万, 30%总条数) → 全量重建压实。
@MainActor
final class ESFSWatcher {
    static let shared = ESFSWatcher()

    private var stream: FSEventStreamRef?
    private(set) var lastEventId: UInt64 = 0
    private var dirtyPaths = Set<String>()
    private var oldestDirtyAt: Date?          // 防饿死：首事件时刻（持续事件流下最迟 2s 必结账）
    private var flushItem: DispatchWorkItem?
    private var persistItem: DispatchWorkItem?
    private var watchingRoot = ""
    private let diffQueue = DispatchQueue(label: "shunshou.everysearch.watch", qos: .userInitiated)
    private var wakeObserver: (any NSObjectProtocol)?
    private var watchdog: Timer?

    var isRunning: Bool { stream != nil }

    // ── 生命周期 ──
    func start(rootPath: String, since: UInt64) {
        stop()
        watchingRoot = rootPath
        lastEventId = since
        armHealthChecks()
        // dirtyPaths 故意不清：watch-first（startBuild 先挂流再扫盘）与 rearm drain
        // 都靠它保留构建/重建窗口累积的变更；陈旧路径 diff 对账后自然失效
        var ctx = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)
        let paths = [rootPath] as CFArray
        // since 0 = 无续传基线（kFSEventStreamEventIdSinceNow）；否则从快照记录的 id 续传
        let sinceWhen = since == 0 ? UInt64(kFSEventStreamEventIdSinceNow) : FSEventStreamEventId(since)
        let createFlags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer)
        guard let st = FSEventStreamCreate(
            kCFAllocatorDefault,
            { _, info, numEvents, eventPaths, eventFlags, eventIds in
                guard let info else { return }
                let watcher = Unmanaged<ESFSWatcher>.fromOpaque(info).takeUnretainedValue()
                let cfPaths = unsafeBitCast(eventPaths, to: CFArray.self)
                var arr = [String]()
                var flags = [UInt32]()
                var ids = [UInt64]()
                arr.reserveCapacity(numEvents)
                flags.reserveCapacity(numEvents)
                ids.reserveCapacity(numEvents)
                for i in 0..<numEvents {
                    arr.append(unsafeBitCast(CFArrayGetValueAtIndex(cfPaths, i), to: CFString.self) as String)
                    flags.append(eventFlags[i])
                    ids.append(eventIds[i])
                }
                Task { @MainActor [watcher] in
                    watcher.handleEvents(paths: arr, flags: flags, ids: ids)
                }
            },
            &ctx, paths, sinceWhen, 0.3, createFlags) else {
            NSLog("[everysearch-watch] FSEventStreamCreate 失败")
            return
        }
        stream = st
        FSEventStreamScheduleWithRunLoop(st, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        guard FSEventStreamStart(st) else {
            NSLog("[everysearch-watch] FSEventStreamStart 失败")
            stop()
            return
        }
        NSLog("[everysearch-watch] 监听 %@（since=%llu）", rootPath, since)
    }

    func stop() {
        guard let st = stream else {
            // stream 已空也要收掉健康检查（stop 在本类里兼作「彻底停」语义）
            disarmHealthChecks()
            return
        }
        FSEventStreamStop(st)
        FSEventStreamInvalidate(st)
        FSEventStreamRelease(st)
        stream = nil
        disarmHealthChecks()
        flushItem?.cancel()
        persistItem?.cancel()
        NSLog("[everysearch-watch] 停止（%@）", watchingRoot)
    }

    // ── 健康检查（阶段5）：睡眠唤醒是 FSEvents 静默失效高发场景 ──
    // 唤醒 → 以 lastEventId 续传重挂（断点后的事件回放，无盲区）。
    // 远端「静默死流」无法无侵入检测（FSEvents 无 ping/pong，探针文件会污染监听根）——
    // watchdog 只查本地一致性：索引就绪但流没挂上（create/start 失败后 manager 已 ready 的裸奔态）→ 补挂。
    private func armHealthChecks() {
        disarmHealthChecks()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.stream != nil else { return }
                NSLog("[everysearch-watch] 系统唤醒 → 续传重挂（since=%llu）", self.lastEventId)
                self.start(rootPath: self.watchingRoot, since: self.lastEventId)   // start 内部先停旧流
            }
        }
        watchdog = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.healthCheck() }
        }
    }

    private func disarmHealthChecks() {
        if let o = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(o); wakeObserver = nil }
        watchdog?.invalidate(); watchdog = nil
    }

    private func healthCheck() {
        guard EverySearchManager.shared.phase == .ready, !isRunning else { return }
        NSLog("[everysearch-watch] 健康检查：索引就绪但监听未挂 → 补挂（since=%llu）", lastEventId)
        start(rootPath: watchingRoot.isEmpty ? NSHomeDirectory() : watchingRoot, since: lastEventId)
    }

    /// 全量重建安装完成后由 Manager 调：以 SinceNow 重挂监听，并 drain 扫描窗口累积的变更
    func rearm(rootPath: String) {
        start(rootPath: rootPath, since: 0)
        scheduleFlush()   // watch-first 期间累积的 dirtyPaths 在新索引上结算
    }

    /// 快照恢复路径就绪后由 Manager 调：drain since 续传回放累积的事件（rebuild 路径走 rearm）
    func drainAfterRestore() {
        scheduleFlush()
    }

    // ── 事件入口（主线程；流挂在主 RunLoop）──
    private func handleEvents(paths: [String], flags: [UInt32], ids: [UInt64]) {
        if let mx = ids.max() { lastEventId = mx }
        let manager = EverySearchManager.shared

        // 条目事件 → dirty 其父目录（构建期也累积：watch-first 的盲区防线）
        for (i, f) in flags.enumerated() {
            let isItem = f & UInt32(kFSEventStreamEventFlagItemIsFile) != 0
                || f & UInt32(kFSEventStreamEventFlagItemIsDir) != 0
                || f & UInt32(kFSEventStreamEventFlagItemIsSymlink) != 0
            if isItem, let slash = paths[i].lastIndex(of: "/") {
                dirtyPaths.insert(String(paths[i][..<slash]))
            } else {
                dirtyPaths.insert(paths[i])
            }
        }

        // 构建/重建期间：只累积不结算。兜底信号忽略——正在跑的全量重建本身就是兜底；
        // 阈值判断也不做（旧索引的 dead 还没压实，判了必然连环重建风暴——2026-12-21 实测 17 连）
        guard manager.phase == .ready else { return }

        // 兜底信号：批量洪峰/事件流丢段/事件 id 回绕/根目录变更 → 全量重建（不硬扛）
        let mustScan = flags.contains { $0 & UInt32(kFSEventStreamEventFlagMustScanSubDirs) != 0 }
        let dropped = flags.contains {
            $0 & UInt32(kFSEventStreamEventFlagUserDropped) != 0
                || $0 & UInt32(kFSEventStreamEventFlagKernelDropped) != 0
                || $0 & UInt32(kFSEventStreamEventFlagEventIdsWrapped) != 0
        }
        let rootChanged = flags.contains { $0 & UInt32(kFSEventStreamEventFlagRootChanged) != 0 }
        if mustScan || dropped || rootChanged {
            NSLog("[everysearch-watch] 兜底信号（mustScan=%@ dropped=%@ rootChanged=%@）→ 全量重建",
                  mustScan ? "1" : "0", dropped ? "1" : "0", rootChanged ? "1" : "0")
            stop()
            manager.rebuild()
            return
        }

        scheduleFlush()
    }

    private func scheduleFlush() {
        guard !dirtyPaths.isEmpty, EverySearchManager.shared.phase == .ready else { return }   // 构建期只累积
        let oldest = oldestDirtyAt ?? Date()
        if oldestDirtyAt == nil { oldestDirtyAt = oldest }
        let age = Date().timeIntervalSince(oldest)
        // 首事件 500ms 防抖；但持续事件流下最迟 2s 必结账（否则 flushItem 被 cancel 无限推后——实测饿死 21s）
        let delay = age >= 2.0 ? 0 : max(0, 0.5 - age)
        flushItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, EverySearchManager.shared.phase == .ready else { return }
            let paths = Array(self.dirtyPaths)
            self.dirtyPaths.removeAll()
            self.oldestDirtyAt = nil
            self.processDirty(paths)
        }
        flushItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // ── diff 核心：后台逐目录列举对账 → 锁内原子应用 → 主线程收尾（diffQueue 串行，批不并发）──
    private func processDirty(_ paths: [String]) {
        let manager = EverySearchManager.shared
        let store = manager.store
        diffQueue.async { [weak self] in
            guard let self else { return }
            let storeCount = store.count
            var rootStat = stat()
            stat(store.rootPath.isEmpty ? NSHomeDirectory() : store.rootPath, &rootStat)
            let rootDev = UInt32(rootStat.st_dev)
            func dev(of path: String) -> UInt32 {
                var st = stat()
                stat(path, &st)
                return UInt32(st.st_dev)
            }
            var appended = [ESIndexEntry]()
            var deadIds = Set<Int32>()
            var updates = [(id: Int32, size: UInt64, mtime: TimeInterval, flags: UInt8)]()

            // 新目录子树递归收集：parent 用未来 id（storeCount + 批内下标），与 applyIncremental 一致
            func collectSubtree(_ dirPath: String, parentFutureID: Int32, depth: Int) {
                guard depth < 64,
                      let list = try? FileManager.default.contentsOfDirectory(atPath: dirPath) else { return }
                for name in list {
                    let fp = dirPath + "/" + name
                    var isDirObj: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: fp, isDirectory: &isDirObj) else { continue }
                    var flags: UInt8 = isDirObj.boolValue ? 1 : 0
                    var size: UInt64 = 0
                    var mtime: TimeInterval = 0
                    if let attr = try? FileManager.default.attributesOfItem(atPath: fp) {
                        if let s = attr[.size] as? NSNumber { size = s.uint64Value }
                        // 截断到秒：与 builder getattrlistbulk MODTIME（秒级）同口径，
                        // 否则亚秒精度永不相等 → 大目录几万条假「改」+多余写盘（2026-12-21 实测 58008 改）
                        if let m = attr[.modificationDate] as? Date {
                            let sec = m.timeIntervalSince1970
                            mtime = sec > 0 ? TimeInterval(Int(sec)) : 0
                        }
                    }
                    // symlink 不当目录递归（对齐 builder：VLNK 记 flags bit1、不跟随）
                    if isDirObj.boolValue,
                       (try? FileManager.default.destinationOfSymbolicLink(atPath: fp)) != nil {
                        flags = 2
                    }
                    let myID = Int32(storeCount + appended.count)
                    appended.append(ESIndexEntry(name: name, parent: parentFutureID,
                                                 size: flags == 2 ? 0 : size, mtime: mtime, flags: flags))
                    if flags == 1, dev(of: fp) == rootDev {   // 跨卷目录跳过（对齐 builder）
                        collectSubtree(fp, parentFutureID: myID, depth: depth + 1)
                    }
                }
            }

            for path in paths {
                guard let dirID = store.entryID(atPath: path) else { continue }   // 不在索引（其父 diff 会补挂）
                guard let fmList = try? FileManager.default.contentsOfDirectory(atPath: path) else {
                    deadIds.formUnion(store.descendants(of: dirID))   // 目录读不到 = 被删/移走：整棵子树 dead
                    continue
                }
                var oldMap = [String: Int32]()
                for c in store.childrenIDs(of: dirID) where !store.isDead(c) {
                    // 键必须小写：fmList 查找用 name.lowercased()，键用原名会让所有含大写
                    // 名的条目永远匹配不上 → 整目录假「删+增」（2026-12-21 回放爆 43 万的根因）
                    oldMap[store.entryName(c).lowercased()] = c
                }
                var seen = Set<String>()
                for name in fmList {
                    let lower = name.lowercased()
                    seen.insert(lower)
                    let fp = path + "/" + name
                    var isDirObj: ObjCBool = false
                    guard FileManager.default.fileExists(atPath: fp, isDirectory: &isDirObj) else { continue }
                    var isSymlink = false
                    if isDirObj.boolValue,
                       (try? FileManager.default.destinationOfSymbolicLink(atPath: fp)) != nil {
                        isSymlink = true
                    }
                    var size: UInt64 = 0
                    var mtime = Date().timeIntervalSince1970
                    if let attr = try? FileManager.default.attributesOfItem(atPath: fp) {
                        if let s = attr[.size] as? NSNumber { size = s.uint64Value }
                        // 截断到秒：与 builder getattrlistbulk MODTIME（秒级）同口径，
                        // 否则亚秒精度永不相等 → 大目录几万条假「改」+多余写盘（2026-12-21 实测 58008 改）
                        if let m = attr[.modificationDate] as? Date {
                            let sec = m.timeIntervalSince1970
                            mtime = sec > 0 ? TimeInterval(Int(sec)) : 0
                        }
                    }
                    let flags: UInt8 = isSymlink ? 2 : (isDirObj.boolValue ? 1 : 0)
                    if let id = oldMap[lower] {
                        if let meta = store.entryInfo(id),
                           meta.size != size || meta.mtime != mtime || meta.flags != flags {
                            updates.append((id: id, size: size, mtime: mtime, flags: flags))
                        }
                    } else {
                        let futureID = Int32(storeCount + appended.count)
                        appended.append(ESIndexEntry(name: name, parent: dirID,
                                                     size: isSymlink ? 0 : size, mtime: mtime, flags: flags))
                        if flags == 1, dev(of: fp) == rootDev {
                            collectSubtree(fp, parentFutureID: futureID, depth: 0)   // 目录改名/拷入：子树一步到位
                        }
                    }
                }
                for (lower, id) in oldMap where !seen.contains(lower) {
                    deadIds.formUnion(store.descendants(of: id))
                }
            }

            guard !appended.isEmpty || !deadIds.isEmpty || !updates.isEmpty else { return }
            store.applyIncremental(deadIds: deadIds, appended: appended, updates: updates)
            let dead = store.deadCount
            let alive = store.count - dead
            DispatchQueue.main.async {
                manager.noteIncremental(alive)
                NSLog("[everysearch-watch] diff：%d 改 %d 增 %d 删 → 现存 %d 条",
                      updates.count, appended.count, deadIds.count, alive)
                // 重建/恢复进行中：不判阈值不写盘（旧索引的 dead 未压实，判必连环重建风暴）
                guard manager.phase == .ready else { return }
                // 膨胀控制：dead 超阈值 → 全量重建压实
                if dead > 30_000 || (store.count > 0 && dead > store.count / 3) {
                    NSLog("[everysearch-watch] dead=%d 超阈值 → 全量重建压实", dead)
                    self.stop()
                    manager.rebuild()
                    return
                }
                // 3s 防抖写盘（带写盘时刻最新 lastEventId）
                self.persistItem?.cancel()
                let item = DispatchWorkItem {
                    manager.persistToDisk(lastEventId: self.lastEventId)
                }
                self.persistItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
            }
        }
    }
}
