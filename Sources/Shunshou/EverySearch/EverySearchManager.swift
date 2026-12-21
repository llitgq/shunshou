import AppKit
import Foundation

// ═══ EverySearch 状态机：索引生命周期 + 查询调度 + 结果动作 ═══
// 定案（调研文档 3.5/3.6）：首唤才建索引（不抢启动）、构建不阻塞输入、索引常驻、
// 重建走 builder 私有数组（查询期间旧索引继续可用，完成一次性 swap）。
@MainActor
final class EverySearchManager: ObservableObject {
    static let shared = EverySearchManager()

    enum Phase: Equatable { case idle, building, ready }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var progressText = ""
    @Published private(set) var results: [ESResult] = []
    @Published private(set) var totalHits = 0
    @Published private(set) var elapsedText = ""
    @Published private(set) var indexedCount = 0
    @Published private(set) var scopeIsDisk = false

    let store = ESIndexStore()
    private var builder: ESIndexBuilder?
    private var buildSeq = 0
    private var querySeq = 0
    private var pendingQuery = ""
    private var debounceItem: DispatchWorkItem?
    private let queryQueue = DispatchQueue(label: "shunshou.everysearch.query", qos: .userInteractive)

    // ── 热键对齐（ClipboardManager.refresh 同款模式；启动/开关拨动/改键时调）──
    func refresh() {
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.everySearch,
                                 enabled: ConfigStore.shared.everySearchOn,
                                 want: ConfigStore.shared.everySearchHotKey) {
            EverySearchWindowController.shared.toggle()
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

    /// 范围切换（浮窗底行 Menu）：换范围=重建
    func setScope(disk: Bool) {
        ConfigStore.shared.setEverySearchScope(disk ? "disk" : "home")
        scopeIsDisk = disk
        guard phase != .building else { return }
        startBuild()
    }

    private func startBuild() {
        let path = ConfigStore.shared.everySearchScopeRaw == "disk" ? "/" : NSHomeDirectory()
        buildSeq += 1
        let seq = buildSeq
        phase = .building
        progressText = "正在构建索引…"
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
            NSLog("[everysearch] 就绪：%d 条（文件 %d，无权限跳过 %d，跨卷拦 %d）",
                  entries.count, files, denied, crossVol)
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
        guard !trimmed.isEmpty, phase == .ready else {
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
                self.results = out.hits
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
                           "config", "swift !library", "/downloads", "case:README"]
            for q in queries {
                let out = ESSearchEngine.search(store: store, text: q)
                NSLog("[es-bench] 查询「%@」→ %ld 条 / %.1f ms", q, out.total, out.elapsedMs)
            }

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
            exit(0)
        }
        return true
    }
}
