// GitHubSweeper.swift — GitHub 开源项目 / 作者资料抓取模块
//
// 归属:a0-standard/macOS软件开发通用素材/关于页/GitHub抓取/
// 用途:供启动页(进度条期间后台扫描)与关于页(读缓存)共用的唯一数据源。
//
// 拉取内容:
//   1. 仓库列表:name / description / language / stars / pushedAt / 主分支 / URL
//      ——收录标准:仓库根目录存在 icon.gif 或 icon.png(没有就自动排除,fork 排除)
//   2. 每个收录仓库根目录的 icon.gif(动图)/ icon.png(静图),下载到本地缓存
//   3. profile README 的 splash / quote 区块(作者介绍 / 金句)
//
// 网络三态降级(行为统一:失败即止、沿用旧缓存、不阻塞界面):
//   · 没联网 / GitHub 受限(国内超时、RESET)/ 直连成功 —— 由 URLError 类型诊断区分,
//     全部走「失败 → 旧缓存 → 调用方兜底(内置快照)」
//   · 双源:raw 文件(icon / README)按「Gitee 直连 → GitHub+镜像」顺序取,
//     Gitee 命中即用(国内快稳);仓库列表仍走 GitHub API(匿名、响应小、历来稳定)
//
// ── 集成方法(以后接 App 时)──────────────────────────────────────────
//   1. 把本文件拷进 App 工程,与启动页 / 关于页模板一起 swiftc 编译(本文件无顶层代码,零冲突)
//   2. 启动页:applicationDidFinishLaunching 里调
//        GitHubSweeper.shared.sweepInBackground()          // 即发即忘,回调可空
//   3. 关于页:GitHubSweeper.shared.loadResult()             // 读缓存,可能为 nil(自己兜底快照)
//   4. 仓库方配合:新项目上线 = 填 description + 根目录放 icon.gif / icon.png
// ── 独立自测 ─────────────────────────────────────────────────────────
//   swiftc -O -o /tmp/sweeper_demo main.swift GitHubSweeper.swift && /tmp/sweeper_demo
//   (demo 入口在同级 main.swift;真实跑一次扫描,打印结果 JSON 与缓存目录)

import Foundation

// ============================================================
// 接入配置区 —— 只改这一块
// ============================================================

/// GitHub 用户名
let GH_USER = "llitgq"
/// profile README 所在仓库(作者介绍 / 金句来源)
let GH_PROFILE_REPO = "llitgq"
/// raw.githubusercontent.com 镜像前缀。
/// 实测(2026-12-23,本机):直连 raw 大文件限速 ~60KB/s 且中途断流(icon.png 两次均断),
/// gh-proxy.com 完整下载成功(icon.png 5s / icon.gif 26s,字节齐全),故默认走镜像。
/// 直连快的机器(有代理)置空 "" 即恢复直连;镜像失效时换一个重测后填入。
let RAW_MIRROR = "https://gh-proxy.com/https://raw.githubusercontent.com"
/// Gitee(码云)用户名:raw 文件的第一优先源(仓库须从 GitHub 同步而来、分支名一致)。
/// 实测(2026-12-23,本机):Gitee raw 直连快而稳(icon.png 2.3s / icon.gif 5s / README 0.75s,
/// 与 GitHub 版逐字节一致),且不受 GitHub 受限影响;Gitee 上没有的仓库自动落回 GitHub+镜像。
/// 停用双源置空 ""(全部走 GitHub+镜像)。
let GITEE_USER = "llitgq"
/// 缓存新鲜期:距今 24h 内不重扫(GitHub 匿名限流 60 req/h)
let GH_STALE: TimeInterval = 24 * 3600
/// 单请求超时(秒):短超时,失败不重试
let GH_TIMEOUT: TimeInterval = 3
/// 项目收录探测的文件(仓库根目录)
let GH_ICON_FILES = ["icon.gif", "icon.png"]

// ============================================================
// 数据模型(缓存文件 projects.json 的 schema)
// ============================================================

struct ProjectInfo: Codable {
    let name: String        // 仓库名
    let desc: String        // GitHub description(上线时填的简介)
    let lang: String        // 主语言
    let stars: Int
    let pushedAt: String    // 最近推送(ISO8601)
    let url: String         // 仓库主页
    var iconGif: String?    // 缓存内相对路径 "icons/xxx.gif"(无则 nil)
    var iconPng: String?
}

struct SweepResult: Codable {
    var fetchedAt: Date
    var about: String       // 作者介绍(README splash 区块;空 = 未取到)
    var quote: String       // 金句(README quote 区块;空 = 未取到)
    var projects: [ProjectInfo]
    var skipped: [String: String]?   // 负面缓存:确认无 icon 的仓库 → 跳过时的 pushedAt;
                                     // 该仓库下次 push(pushedAt 变)即自动重探,无需定时器
}

// GitHub repos API 响应(只声明用到的字段)
private struct RepoDTO: Codable {
    let name: String
    let description: String?
    let language: String?
    let stargazersCount: Int
    let pushedAt: String
    let htmlUrl: String
    let defaultBranch: String
    let fork: Bool

    enum CodingKeys: String, CodingKey {
        case name, description, language, fork
        case stargazersCount = "stargazers_count"
        case pushedAt = "pushed_at"
        case htmlUrl = "html_url"
        case defaultBranch = "default_branch"
    }
}

// ============================================================
// 扫描器
// ============================================================

final class GitHubSweeper {
    static let shared = GitHubSweeper()

    private let session: URLSession = {
        let conf = URLSessionConfiguration.ephemeral
        conf.timeoutIntervalForRequest = GH_TIMEOUT          // 空闲超时(连接/数据间隙):短,防挂死
        conf.timeoutIntervalForResource = 65                 // 总时长上限:必须 > download 的 60s 信号灯,
                                                             // 否则 session 层 9s 就掐断大文件下载(实测踩坑)
        return URLSession(configuration: conf)
    }()

    // MARK: 缓存路径(Application Support/GitHubSweeper/<user>/,所有 App 共享一份)
    // cacheDir/iconsDir 公开:关于页渲染时需要拼图标完整路径

    var cacheDir: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("GitHubSweeper/\(GH_USER)", isDirectory: true)
    }
    var jsonURL: URL { cacheDir.appendingPathComponent("projects.json") }
    var iconsDir: URL { cacheDir.appendingPathComponent("icons", isDirectory: true) }

    // MARK: 对外入口

    /// 读缓存(关于页用)。可能返回 nil(从未扫过),调用方自行兜底快照。
    func loadResult() -> SweepResult? {
        guard let data = try? Data(contentsOf: jsonURL) else { return nil }
        return try? JSONDecoder().decode(SweepResult.self, from: data)
    }

    /// 后台扫描(启动页用):即发即忘,不阻塞调用线程;completion 可空(收尾通知,后台队列回调)。
    func sweepInBackground(completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let _ = self.sweep()
            completion?()
        }
    }

    /// 缓存是否过期(启动页可先查再决定是否发起扫描;scan 内部也会查)
    func isStale() -> Bool {
        guard let r = loadResult() else { return true }
        return Date().timeIntervalSince(r.fetchedAt) > GH_STALE
    }

    // MARK: 扫描主流程(同步;后台线程调用)

    @discardableResult
    func sweep() -> SweepResult? {
        // ① 新鲜度:未过期直接复用缓存,零请求
        if !isStale(), let fresh = loadResult() {
            log("缓存新鲜(<24h),跳过扫描")
            return fresh
        }

        // ② 拉仓库列表(离线 / 受限 / 成功三态都在这里统一体现为「成功 or 失败」)
        let reposOutcome: FetchOutcome<[RepoDTO]> =
            fetchJSON(URL(string: "https://api.github.com/users/\(GH_USER)/repos?per_page=100&sort=pushed")!)
        let repos: [RepoDTO]
        switch reposOutcome {
        case .success(let r): repos = r
        case .failure(let err):
            log("仓库列表拉取失败[\(describe(err))],沿用旧缓存")
            return loadResult()
        }

        // ③④ 三层缓存判定 + 探测 + 下载(稳态:除列表/README 外零请求零下载)
        let old = loadResult()
        var skipped = old?.skipped ?? [:]
        var projects: [ProjectInfo] = []
        try? FileManager.default.createDirectory(at: iconsDir, withIntermediateDirectories: true)
        for repo in repos where !repo.fork {
            // 正缓存:已收录且 pushedAt 未变 → 复用旧数据(icon 本地已有,不重下)
            if let cached = old?.projects.first(where: { $0.name == repo.name }),
               cached.pushedAt == repo.pushedAt {
                projects.append(cached)
                log("复用已收录:\(repo.name)")
                continue
            }
            // 负面缓存:曾确认无 icon 且 pushedAt 未变 → 零请求跳过;pushedAt 一变自动重探
            if skipped[repo.name] == repo.pushedAt {
                log("负面缓存跳过:\(repo.name)")
                continue
            }
            var p = ProjectInfo(name: repo.name,
                                desc: repo.description ?? "",
                                lang: repo.language ?? "",
                                stars: repo.stargazersCount,
                                pushedAt: repo.pushedAt,
                                url: repo.htmlUrl,
                                iconGif: nil, iconPng: nil)
            for file in GH_ICON_FILES {
                let ext = (file as NSString).pathExtension      // gif / png
                if let hit = probeSource(repo.name, repo.defaultBranch, file) {
                    let local = "icons/\(repo.name).\(ext)"
                    if download(hit.url, to: iconsDir.appendingPathComponent("\(repo.name).\(ext)")) {
                        if ext == "gif" { p.iconGif = local } else { p.iconPng = local }
                        log("\(file) ← \(hit.label)")
                    }
                }
            }
            if p.iconGif != nil || p.iconPng != nil {
                projects.append(p)
                skipped[repo.name] = nil    // 曾被跳过的仓库现在有 icon 了,解除负面缓存
                log("收录:\(repo.name)")
            } else {
                skipped[repo.name] = repo.pushedAt
                log("负面缓存记录:\(repo.name)(根目录无 icon)")
            }
        }
        log("收录 \(projects.count)/\(repos.count) 个仓库;负面缓存 \(skipped.count) 项")

        // ⑤ 作者介绍 / 金句(profile README 区块标记,见 README 约定;main→master 兜底,双源同序)
        var about = "", quote = ""
        if let md = fetchTextFromSources(repo: GH_PROFILE_REPO, branches: ["main", "master"], file: "README.md") {
            about = extractBlock(md, "splash") ?? ""
            quote = extractBlock(md, "quote") ?? ""
        }

        // ⑥ 原子写缓存(失败不动旧文件)
        let result = SweepResult(fetchedAt: Date(), about: about, quote: quote,
                                 projects: projects, skipped: skipped.isEmpty ? nil : skipped)
        do {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(result)
            try data.write(to: jsonURL, options: .atomic)
            log("缓存已写 \(jsonURL.path)")
        } catch { log("缓存写入失败:\(error.localizedDescription)") }
        return loadResult() ?? result
    }

    // MARK: 网络原子操作

    private enum FetchError: Error { case badStatus(Int) }
    private typealias FetchOutcome<T> = Result<T, Error>

    /// 同步请求:dataTask + 信号灯(不用 async 版 data(from:),避免并发歧义);错误透传。
    /// resourceTimeout = 总时长上限(信号灯等待):实测国内直连 raw 大文件仅 ~60KB/s,
    /// 探测/列表/README 用默认短超时快失败;下载 icon 放宽到 60s 才下得完。
    /// 数据间隙空闲超时由 session 配置(GH_TIMEOUT=3s)兜底,不会无限挂。
    private func syncData(_ url: URL, method: String = "GET", resourceTimeout: TimeInterval = 10) -> Result<(Data, URLResponse), Error> {
        var out: Result<(Data, URLResponse), Error> = .failure(URLError(.timedOut))
        let sem = DispatchSemaphore(value: 0)
        var req = URLRequest(url: url)
        req.httpMethod = method
        let task = session.dataTask(with: req) { data, resp, err in
            defer { sem.signal() }
            if let err { out = .failure(err) }
            else if let d = data, let r = resp { out = .success((d, r)) }
            else { out = .failure(URLError(.badServerResponse)) }
        }
        task.resume()
        if sem.wait(timeout: .now() + resourceTimeout) == .timedOut {
            task.cancel()
            sem.wait()          // 等 handler 收尾,防竞态写 out
            return .failure(URLError(.timedOut))
        }
        return out
    }

    private func fetchJSON<T: Codable>(_ url: URL) -> FetchOutcome<T> {
        switch syncData(url) {
        case .failure(let err): return .failure(err)
        case .success(let (data, resp)):
            guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
                return .failure(FetchError.badStatus((resp as? HTTPURLResponse)?.statusCode ?? -1))
            }
            do { return .success(try JSONDecoder().decode(T.self, from: data)) }
            catch { return .failure(error) }
        }
    }

    /// raw 文件的源顺序(已镜像化,直接可用):Gitee 直连优先,GitHub+镜像兜底。
    /// 前提约定:Gitee 仓库由 GitHub 同步而来、保留同名分支(repo.defaultBranch 直接复用)。
    private func rawSources(_ repo: String, _ branch: String, _ file: String) -> [(label: String, url: URL)] {
        var out: [(label: String, url: URL)] = []
        if !GITEE_USER.isEmpty,
           let g = URL(string: "https://gitee.com/\(GITEE_USER)/\(repo)/raw/\(branch)/\(file)") {
            out.append((label: "gitee", url: g))
        }
        if let u = URL(string: mirrored("https://raw.githubusercontent.com/\(GH_USER)/\(repo)/\(branch)/\(file)")) {
            out.append((label: GITEE_USER.isEmpty ? "github" : "github+镜像", url: u))
        }
        return out
    }

    /// 逐源取文本(README):命中 200 即返回,全落空返回 nil
    private func fetchTextFromSources(repo: String, branches: [String], file: String) -> String? {
        for branch in branches {
            for (_, url) in rawSources(repo, branch, file) {
                if case .success(let (data, resp)) = syncData(url),
                   (resp as? HTTPURLResponse)?.statusCode == 200,
                   let s = String(data: data, encoding: .utf8) { return s }
            }
        }
        return nil
    }

    /// HEAD 探测文件是否存在,返回第一个命中的源(2xx);全落空返回 nil
    private func probeSource(_ repo: String, _ branch: String, _ file: String) -> (label: String, url: URL)? {
        for (label, url) in rawSources(repo, branch, file) {
            if case .success(let (_, resp)) = syncData(url, method: "HEAD"),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) {
                return (label, url)
            }
        }
        return nil
    }

    /// GET 下载到本地(覆盖写)。总时长 60s:直连 raw 大文件 ~60KB/s,icon.gif 可达 2MB+
    private func download(_ url: URL, to dest: URL) -> Bool {
        guard case .success(let (data, resp)) = syncData(url, resourceTimeout: 60),
              (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return (try? data.write(to: dest, options: .atomic)) != nil
    }

    /// 镜像替换:RAW_MIRROR 非空时把 raw.githubusercontent.com 换成前缀
    private func mirrored(_ raw: String) -> String {
        RAW_MIRROR.isEmpty ? raw : raw.replacingOccurrences(of: "https://raw.githubusercontent.com", with: RAW_MIRROR)
    }

    /// README 区块解析:<!-- tag:start --> ... <!-- tag:end -->
    /// 同名标记可出现多组(如 README 中英双语各放一组):永远取含中文的那组(方案 B,
    /// 2026-12-23 定稿);没有中文组时回落第一组。组内多行文本按原样保留(金句分段用)。
    private func extractBlock(_ md: String, _ tag: String) -> String? {
        let startMark = "<!-- \(tag):start -->"
        let endMark = "<!-- \(tag):end -->"
        var blocks: [String] = []
        var searchStart = md.startIndex
        while let s = md.range(of: startMark, range: searchStart..<md.endIndex),
              let e = md.range(of: endMark, range: s.upperBound..<md.endIndex) {
            let body = String(md[s.upperBound..<e.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { blocks.append(body) }
            searchStart = e.upperBound
        }
        guard !blocks.isEmpty else { return nil }
        return blocks.first(where: { containsCJK($0) }) ?? blocks[0]
    }

    /// 是否含 CJK 汉字(基本区 + 扩展A)——「永远抓中文」的判定依据
    private func containsCJK(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || (0x3400...0x4DBF).contains($0.value) }
    }

    /// 三态诊断(日志用):离线 / 超时受限 / 其他
    private func describe(_ error: Error) -> String {
        let ue = error as? URLError
        switch ue?.code {
        case .notConnectedToInternet, .cannotFindHost: return "离线或域名不可达"
        case .timedOut: return "超时(GitHub 受限?可配 RAW_MIRROR)"
        default: return ue?.localizedDescription ?? "\(error)"
        }
    }

    private func log(_ s: String) { fputs("[GitHubSweeper] \(s)\n", stderr) }
}

// ============================================================
// 独立自测入口在同级目录 main.swift(demo 编译时才带上,集成时不拷):
//   swiftc -o /tmp/sweeper_demo main.swift GitHubSweeper.swift
// ============================================================
