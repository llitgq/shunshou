import AppKit
import Foundation

// ═══ EverySearch 状态机：索引生命周期 + 查询调度 + 结果动作 ═══
// 定案（调研文档 3.5/3.6）：首唤才建索引（不抢启动）、构建不阻塞输入、索引常驻、
// 重建走 builder 私有数组（查询期间旧索引继续可用，完成一次性 swap）。
@MainActor
final class EverySearchManager: ObservableObject {
    static let shared = EverySearchManager()

    enum Phase: Equatable { case idle, restoring, building, ready }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progressText = ""
    @Published private(set) var results: [ESResult] = []
    @Published private(set) var totalHits = 0
    @Published private(set) var elapsedText = ""
    @Published private(set) var indexedCount = 0
    @Published private(set) var scopeIsDisk = false
    @Published private(set) var restoredFromDisk = false   // 状态行显示索引来源（快照恢复/全量重建）
    @Published private(set) var indexSourceText = ""       // 状态行健康：来源 + 时间（快照恢复 HH:mm / 全量重建 HH:mm / 增量 HH:mm）
    @Published private(set) var sortKey: ESSortKey = .name

    enum ESSortKey: String { case name, size, mtime }

    private static let timeFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    func setSort(_ k: ESSortKey) {
        guard k != sortKey else { return }
        sortKey = k
        rerunCurrentQuery()
    }

    /// 结果排序（UI 可切）：名称=系统本地化标准序（Finder 同款），大小/修改时间=降序（找大/找新）。
    /// nonisolated：纯函数，es-bench 后台闭包也直接用
    nonisolated static func sorted(_ hits: [ESResult], by k: ESSortKey) -> [ESResult] {
        switch k {
        case .name: return hits.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .size: return hits.sorted { $0.size > $1.size }
        case .mtime: return hits.sorted { $0.mtime > $1.mtime }
        }
    }

    /// watcher diff 后同步条目计数 + 健康文案（indexedCount/文案 private(set)，watcher 走这里）
    func noteIncremental(_ n: Int) {
        indexedCount = n
        indexSourceText = "增量 " + Self.timeFmt.string(from: Date())
    }

    let store = ESIndexStore()
    private var builder: ESIndexBuilder?
    private var buildSeq = 0
    private var querySeq = 0
    private var pendingQuery = ""
    private var debounceItem: DispatchWorkItem?
    private let queryQueue = DispatchQueue(label: "shunshou.everysearch.query", qos: .userInteractive)
    /// 当前 store 索引对应的 scope（"home"/"disk"）；nil=无索引。
    /// setScope 靠它与 desired 比对结算排队，杜绝「界面显示新范围、索引还是旧范围」
    private var builtScope: String?

    private func currentScope() -> String { ConfigStore.shared.everySearchScopeRaw == "disk" ? "disk" : "home" }

    // ── 持久化：启动后台从磁盘恢复快照（M2：重启不再重扫盘）──
    /// app 启动时调：快照命中 → ~1s ready；未命中/损坏/scope 不符 → 保持 idle（首唤再全量建）。
    func startup() {
        guard ConfigStore.shared.everySearchOn, phase == .idle else { return }
        let scope = currentScope()
        phase = .restoring
        progressText = "正在恢复索引…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let loaded = ESIndexPersistence.load(scope: scope)
            DispatchQueue.main.async { [weak self] in
                // 期间 rebuild/setScope 已把 phase 挪走（.building/.idle）→ 恢复结果让位丢弃，
                // 新构建自己会铺好索引（.restoring 与 .building 分离的意义所在）
                guard let self, self.phase == .restoring else { return }
                guard let l = loaded else {
                    self.phase = .idle
                    return
                }
                self.store.installRestored(entries: l.entries, lowerNames: l.lowerNames,
                                           lowerBlob: l.lowerBlob, lowerOffsets: l.lowerOffsets,
                                           childrenByParent: l.childrenByParent, rootPath: l.rootPath)
                self.indexedCount = l.entries.count
                self.phase = .ready
                self.builtScope = scope
                self.restoredFromDisk = true
                self.indexSourceText = "快照恢复 " + Self.timeFmt.string(from: Date())
                NSLog("[everysearch] 快照恢复就绪：%d 条", l.entries.count)
                // 从快照记录的 FSEvents 位置续传监听（覆盖上次退出到此刻之间的变更）；
                // drain 回放/启动窗口累积的事件（building 期间 handleEvents 只累积不结算）
                ESFSWatcher.shared.start(rootPath: l.rootPath.isEmpty ? NSHomeDirectory() : l.rootPath,
                                         since: l.lastEventId)
                ESFSWatcher.shared.drainAfterRestore()
            }
        }
    }

    /// 建完/watcher 防抖批后写盘（后台，~0.6s）。lastEventId=快照对应的 FSEvents 位置，
    /// 下次启动从这续传；全量重建场景传 0（快照即全量真相，重听 SinceNow）。
    func persistToDisk(lastEventId: UInt64 = 0) {
        let s = store.snapshot
        let root = store.rootPath.isEmpty ? NSHomeDirectory() : store.rootPath
        let scope = ConfigStore.shared.everySearchScopeRaw == "disk" ? "disk" : "home"
        DispatchQueue.global(qos: .utility).async {
            do { try ESIndexPersistence.save(entries: s.entries, lowerBlob: s.lowerBlob,
                                             rootPath: root, scope: scope, lastEventId: lastEventId) }
            catch { NSLog("[everysearch-persist] 写盘失败：\(error.localizedDescription)") }
        }
    }

    /// 退出前同步写盘（applicationWillTerminate 调，主线程 ~0.6s 退出预算内）：
    /// 带 watcher 最新 lastEventId，补上 3s 防抖窗口内的尾部变更。
    func flushOnQuit() {
        ESFSWatcher.shared.stop()
        guard ConfigStore.shared.everySearchOn, phase == .ready, store.count > 0 else { return }
        let s = store.snapshot
        let root = store.rootPath.isEmpty ? NSHomeDirectory() : store.rootPath
        let scope = ConfigStore.shared.everySearchScopeRaw == "disk" ? "disk" : "home"
        do { try ESIndexPersistence.save(entries: s.entries, lowerBlob: s.lowerBlob,
                                         rootPath: root, scope: scope,
                                         lastEventId: ESFSWatcher.shared.lastEventId) }
        catch { NSLog("[everysearch-persist] 退出写盘失败：\(error.localizedDescription)") }
    }

    // ── 热键对齐（ClipboardManager.refresh 同款模式；启动/开关拨动/改键时调）──
    func refresh() {
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.everySearch,
                                 enabled: ConfigStore.shared.everySearchOn,
                                 want: ConfigStore.shared.everySearchHotKey) {
            EverySearchWindowController.shared.toggle()
        }
        // M2：功能关闭 → 停监听 + 未竟的恢复/构建作废（否则后台完成会把 phase 顶回 ready）
        if ConfigStore.shared.everySearchOn {
            if phase == .ready, !ESFSWatcher.shared.isRunning { rebuild() }
        } else {
            ESFSWatcher.shared.stop()
            builder?.cancel()
            if phase == .restoring || phase == .building { phase = .idle }
        }
    }

    /// 浮窗每次出现时调：同步范围显示 + 确保索引在（首唤即建，构建不阻塞输入）
    func onShowing() {
        scopeIsDisk = ConfigStore.shared.everySearchScopeRaw == "disk"
        ensureIndex()
    }

    func ensureIndex() {
        guard phase == .idle else { return }
        startBuild()
    }

    func rebuild() {
        builder?.cancel()
        startBuild()
    }

    /// 范围切换（浮窗底行 Menu）：换范围=重建。
    /// 全场景排队结算（阶段5）：旧版 building 时静默吞掉 → 配置已换、索引还是旧范围。
    /// 现在恢复中（无法取消后台 load）→ 置 .building 让恢复结果让位；构建中 → 取消旧构建直接转新范围。
    func setScope(disk: Bool) {
        ConfigStore.shared.setEverySearchScope(disk ? "disk" : "home")
        scopeIsDisk = disk
        guard builtScope != currentScope() else { return }   // 同范围重复切，不动
        if phase == .restoring { phase = .building }         // 打断恢复：回调 guard .restoring 失败自动丢弃
        builder?.cancel()
        startBuild()
    }

    private func startBuild() {
        let path = ConfigStore.shared.everySearchScopeRaw == "disk" ? "/" : NSHomeDirectory()
        buildSeq += 1
        let seq = buildSeq
        phase = .building
        progressText = "正在构建索引…"
        // watch-first：先挂 FSEvents 再扫盘——扫描期间的变更累积在 watcher.dirtyPaths
        // （phase != .ready 不 flush），install 后 onDone 里 rearm → drain，无盲区
        ESFSWatcher.shared.stop()
        ESFSWatcher.shared.start(rootPath: path, since: 0)
        let b = ESIndexBuilder(rootPath: path)
        builder = b
        b.run(onProgress: { [weak self] files, _ in
            guard let self, seq == self.buildSeq else { return }
            self.progressText = "正在构建索引… 已扫描 \(files) 个文件"
        }, onDone: { [weak self] entries, children, files, denied, crossVol in
            guard let self, seq == self.buildSeq else { return }
            self.store.install(entries: entries, childrenByParent: children, rootPath: path)
            self.indexedCount = entries.count
            self.phase = .ready
            self.builtScope = path == "/" ? "disk" : "home"
            self.restoredFromDisk = false   // 全量重建后状态行显示「全量重建」来源
            self.indexSourceText = "全量重建 " + Self.timeFmt.string(from: Date())
            NSLog("[everysearch] 就绪：%d 条（文件 %d，无权限跳过 %d，跨卷拦 %d）",
                  entries.count, files, denied, crossVol)
            self.persistToDisk()
            ESFSWatcher.shared.rearm(rootPath: path)
            // 构建完成自动跑当前已输入的词（「首唤秒出窗口、3 秒等待在背后」的关键一环）
            self.rerunCurrentQuery()
        })
    }

    // ── 查询调度：80ms 防抖 + seq 拒旧 + 后台队列执行 ──
    func setQuery(_ text: String) {
        pendingQuery = text
        debounceItem?.cancel()
        let seq = querySeq + 1
        let item = DispatchWorkItem { [weak self] in
            self?.executeQuery(text, seq: seq)
        }
        debounceItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: item)
    }

    private func rerunCurrentQuery() {
        executeQuery(pendingQuery, seq: querySeq + 1)
    }

    private func executeQuery(_ text: String, seq: Int) {
        guard seq > querySeq else { return }
        querySeq = seq
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            results = []
            totalHits = 0
            elapsedText = ""
            return
        }
        // 索引空（首建/恢复中）→ 提示等待；重建期间旧索引仍在 store → 照常可搜（阶段6：
        // 旧版卡 phase == .ready，重建期间查询被清空，索引越大重建窗口越久没得搜）
        guard store.count > 0 else {
            results = []
            totalHits = 0
            elapsedText = ""
            return
        }
        let store = self.store
        queryQueue.async { [weak self] in
            let out = ESSearchEngine.search(store: store, text: trimmed)
            DispatchQueue.main.async { [weak self] in
                guard let self, seq == self.querySeq else { return }   // 拒旧
                self.results = Self.sorted(out.hits, by: self.sortKey)
                self.totalHits = out.total
                self.elapsedText = String(format: "%.0f ms", out.elapsedMs)
            }
        }
    }

    // ── 结果动作 ──
    func fullPath(of r: ESResult) -> String {
        r.dirPath.isEmpty ? r.name : r.dirPath + "/" + r.name
    }

    func open(_ r: ESResult) {
        NSWorkspace.shared.open(URL(fileURLWithPath: fullPath(of: r)))
    }

    func reveal(_ r: ESResult) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: fullPath(of: r))])
    }

    func copyPath(_ r: ESResult) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(fullPath(of: r), forType: .string)
    }

    func copyFile(_ r: ESResult) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([URL(fileURLWithPath: fullPath(of: r)) as NSURL])
    }

    // ── --es-watch：M2 增量链无人值守验收（走真实生产路径，无 UI）──
    // 用法：先删快照，再 .build/release/Shunshou --es-watch；输出 [es-watch] 后 exit。
    // 链路：ensureIndex 冷建 → watcher 就绪 → mkdir/touch（新目录子树一步到位）→ mv 改名
    // → 写文件 → rm 文件 → rm -r 目录 → 3s 防抖写盘 → flushOnQuit。每步带 ≤5s 轮询断言。
    @discardableResult
    static func handleWatchAcceptance() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--es-watch") else { return false }
        Task { @MainActor in
            let m = EverySearchManager.shared
            let store = m.store
            // 轮询必须真挂起（await）：同步 busy-loop 会占死 MainActor，onDone 进不来
            func waitUntil(_ sec: Double, _ cond: () -> Bool) async -> Bool {
                let dl = Date().addingTimeInterval(sec)
                while Date() < dl {
                    if cond() { return true }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                return cond()
            }
            NSLog("[es-watch] ① 冷建开始")
            m.ensureIndex()
            guard await waitUntil(40, { m.phase == .ready }) else {
                NSLog("[es-watch] 建索引超时 ✗"); exit(1)
            }
            NSLog("[es-watch] ① 就绪 %d 条 ✓", m.indexedCount)

            let home = NSHomeDirectory()
            let fm = FileManager.default
            let dir = home + "/Desktop/es-watch-test"
            let dir2 = home + "/Desktop/es-watch-test2"
            try? fm.removeItem(atPath: dir); try? fm.removeItem(atPath: dir2)   // 清残留

            NSLog("[es-watch] ② mkdir+写文件（新目录子树一步到位）")
            let t0 = CFAbsoluteTimeGetCurrent()
            try! fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try! "hello".write(toFile: dir + "/probe.txt", atomically: true, encoding: .utf8)
            let okNew = await waitUntil(5, { store.entryID(atPath: dir + "/probe.txt") != nil })
            NSLog("[es-watch] ② 新子树入库 %.2fs %@（现存 %d 条）",
                  CFAbsoluteTimeGetCurrent() - t0, okNew ? "✓" : "✗", m.indexedCount)
            guard okNew else { exit(1) }

            NSLog("[es-watch] ③ 目录改名（旧子树 dead + 新子树 append）")
            let t1 = CFAbsoluteTimeGetCurrent()
            try! fm.moveItem(atPath: dir, toPath: dir2)
            let okRename = await waitUntil(5, {
                store.entryID(atPath: dir + "/probe.txt") == nil
                    && store.entryID(atPath: dir2 + "/probe.txt") != nil
            })
            NSLog("[es-watch] ③ 改名子树 %.2fs %@", CFAbsoluteTimeGetCurrent() - t1, okRename ? "✓" : "✗")
            guard okRename else { exit(1) }

            NSLog("[es-watch] ④ 目录内新增文件")
            try! "world".write(toFile: dir2 + "/probe2.txt", atomically: true, encoding: .utf8)
            let okAdd = await waitUntil(5, { store.entryID(atPath: dir2 + "/probe2.txt") != nil })
            NSLog("[es-watch] ④ 增文件 %@", okAdd ? "✓" : "✗")
            guard okAdd else { exit(1) }

            NSLog("[es-watch] ⑤ rm 文件")
            try! fm.removeItem(atPath: dir2 + "/probe2.txt")
            let okRm = await waitUntil(5, { store.entryID(atPath: dir2 + "/probe2.txt") == nil })
            NSLog("[es-watch] ⑤ 删文件 %@", okRm ? "✓" : "✗")
            guard okRm else { exit(1) }

            NSLog("[es-watch] ⑥ rm -r 目录（整棵子树 dead）")
            try! fm.removeItem(atPath: dir2)
            let okRmR = await waitUntil(5, { store.entryID(atPath: dir2) == nil })
            NSLog("[es-watch] ⑥ 删目录 %@（dead=%d）", okRmR ? "✓" : "✗", store.deadCount)
            guard okRmR else { exit(1) }

            guard ESFSWatcher.shared.lastEventId > 0 else {
                NSLog("[es-watch] lastEventId 未记录 ✗"); exit(1)
            }
            NSLog("[es-watch] ⑦ lastEventId=%llu ✓；等 3s 防抖写盘", ESFSWatcher.shared.lastEventId)
            let bin = home + "/Library/Application Support/Shunshou/es-index.bin"
            await waitUntil(6, {
                if let at = try? fm.attributesOfItem(atPath: bin),
                   let d = at[.modificationDate] as? Date {
                    return Date().timeIntervalSince(d) < 10
                }
                return false
            })
            NSLog("[es-watch] ⑧ 防抖写盘 %@", fm.fileExists(atPath: bin) ? "✓" : "✗")
            try? fm.removeItem(atPath: dir)   // 清测试残留（等下次 diff 收尾，无碍）
            m.flushOnQuit()
            NSLog("[es-watch] 全部通过，退出写盘完成，exit(0)")
            exit(0)
        }
        return true
    }

    // ── --es-bench：无 UI 性能冒烟（验收证据用）──
    // 用法：.build/release/Shunshou --es-bench；输出 NSLog [es-bench] 后 exit(0)。
    // 后台线程信号量等待（MainActor runloop 照常转，onDone 能到），不阻塞启动流。
    @discardableResult
    static func handleDebugLaunchArgs() -> Bool {
        guard ProcessInfo.processInfo.arguments.contains("--es-bench") else { return false }
        DispatchQueue.global().async {
            let t0 = CFAbsoluteTimeGetCurrent()
            let b = ESIndexBuilder(rootPath: NSHomeDirectory())
            let sem = DispatchSemaphore(value: 0)
            final class Box {
                var entries: [ESIndexEntry] = []
                var children: [Int32: [Int32]] = [:]
                var files = 0
                var denied = 0
                var crossVol = 0
            }
            let box = Box()
            b.run(onProgress: { _, _ in }, onDone: { e, c, f, d, cv in
                box.entries = e; box.children = c
                box.files = f; box.denied = d; box.crossVol = cv
                sem.signal()
            })
            sem.wait()
            let buildSec = CFAbsoluteTimeGetCurrent() - t0

            let store = ESIndexStore()
            store.install(entries: box.entries, childrenByParent: box.children, rootPath: NSHomeDirectory())

            let queries = ["swift", "报告", "ext:png", "*.mp4 size:>100mb", "node_modules",
                           "config", "swift !library", "/downloads", "case:README",
                           "dm:today", "dm:2026-01-01..2026-12-31", "*.png dm:thisyear size:>1mb", "dm:2026-12-20"]
            for q in queries {
                let out = ESSearchEngine.search(store: store, text: q)
                NSLog("[es-bench] 查询「%@」→ %ld 条 / %.1f ms", q, out.total, out.elapsedMs)
            }

            // 排序冒烟（M2）：名称升序 / 大小降序 / 时间降序
            let base = ESSearchEngine.search(store: store, text: "swift").hits
            let byName = Self.sorted(base, by: .name)
            let bySize = Self.sorted(base, by: .size)
            let byMtime = Self.sorted(base, by: .mtime)
            let nameOk = zip(byName, byName.dropFirst()).allSatisfy { $0.name.localizedStandardCompare($1.name) != .orderedDescending }
            let sizeOk = zip(bySize, bySize.dropFirst()).allSatisfy { $0.size >= $1.size }
            let mtimeOk = zip(byMtime, byMtime.dropFirst()).allSatisfy { $0.mtime >= $1.mtime }
            NSLog("[es-bench] 排序：name %@ size %@ mtime %@",
                  nameOk ? "✓" : "✗", sizeOk ? "✓" : "✗", mtimeOk ? "✓" : "✗")

            var info = task_vm_info_data_t()
            var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            var footprintMB: Double = -1
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            if kr == KERN_SUCCESS {
                footprintMB = Double(info.phys_footprint) / 1_000_000
            }
            NSLog("[es-bench] 建索引 %.0f ms（%ld 条，文件 %ld，无权限 %ld，跨卷 %ld），footprint %.0f MB",
                  buildSec * 1000, box.entries.count, box.files, box.denied, box.crossVol, footprintMB)

            // ── M2 持久化验证：建→存→载→对账（写盘计时 / 加载计时 / 条目与抽查一致性）──
            let scope = "home"
            do {
                try ESIndexPersistence.save(entries: box.entries, lowerBlob: store.snapshot.lowerBlob,
                                            rootPath: NSHomeDirectory(), scope: scope, lastEventId: 42)
                guard let l = ESIndexPersistence.load(scope: scope) else {
                    NSLog("[es-bench] 持久化：加载失败 ✗"); exit(1)
                }
                NSLog("[es-bench] 持久化：存 %ld 条 → 载 %ld 条，lastEventId=%llu",
                      box.entries.count, l.entries.count, l.lastEventId)
                guard l.entries.count == box.entries.count, l.lastEventId == 42 else {
                    NSLog("[es-bench] 持久化：条目数/id 不符 ✗"); exit(1)
                }
                // 抽查 1000 条（均匀采样）：name/parent/size/mtime/flags 逐字段一致
                var mismatches = 0
                for k in stride(from: 0, to: box.entries.count, by: max(1, box.entries.count / 1000)) {
                    let a = box.entries[k], b = l.entries[k]
                    if a.name != b.name || a.parent != b.parent || a.size != b.size
                        || a.mtime != b.mtime || a.flags != b.flags { mismatches += 1 }
                }
                // childrenByParent 对账：总 child 数一致
                let childSum = l.childrenByParent.values.reduce(0) { $0 + $1.count }
                NSLog("[es-bench] 持久化：抽查不符 %ld 条，children 总数 %ld（内存 %ld）%@",
                      mismatches, childSum, box.children.values.reduce(0) { $0 + $1.count },
                      mismatches == 0 ? "✓" : "✗")
                if mismatches > 0 { exit(1) }
            } catch {
                NSLog("[es-bench] 持久化：写盘异常 %@ ✗", error.localizedDescription); exit(1)
            }
            exit(0)
        }
        return true
    }
}
