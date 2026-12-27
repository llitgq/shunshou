// ============================================================
// 关于页模板 · AboutTemplate.swift
// (macOS软件开发通用素材 / 关于页;与 GitHubSweeper.swift 搭配编译)
//
// 版式(预览 v8 定稿):480pt 宽,高度随内容(上限 780,项目多时列表内滚动)
//   ① 软件介绍区  logo(缓存 iconPng 静态版)+ 名称 + 版本 + 一句话 + 咖啡按钮(居中、宽度自适应)
//   ② 作者区      头像 + 姓名 + 徽标 + 联系方式一排 + 介绍(README splash,永远抓中文)
//                 + 金句(README quote,按原文分段居中)
//   ③ 项目区      「我的其他开源项目」:条目图标 GIF 动图优先、描述空则不显示;无项目整区隐藏
//   ④ 致谢窄条    平铺流(自动换行)+ 右下角署名句 + ©
//
// 数据流(详见同目录 README.md):
//   GitHubSweeper 后台扫描(启动页发起)
//     → 缓存 ~/Library/Application Support/GitHubSweeper/<user>/projects.json(+ icons/)
//     → 本模板 GitHubSweeper.shared.loadResult() 读取
//     → 缓存缺失时用 config.fallbackSnapshot(bundled 快照)兜底
//
// 「空则不显示」规则:介绍/金句/描述/联系方式/致谢/咖啡动作,任一项为空即整块隐藏。
// 换 App 只改文件头 AboutConfig 的各字段。
// ============================================================

import SwiftUI
import AppKit
import ImageIO

// MARK: - 模板参数(换 App 时只改这里 + 调用方传入)

/// 联系方式条目
struct ContactItem {
    enum Kind {
        case url(URL)            // 点击打开链接(GitHub / B站 / 邮箱 / 小红书…)
        case showQR(String, NSImage?)   // 点击弹二维码浮窗(微信);参数 = 标题 + 二维码图
    }
    let label: String            // 悬停提示(如「微信:SDCEWAN」)
    let icon: NSImage?           // 位图图标(优先)
    let sfSymbol: String?        // 无位图时用 SF Symbol(如 "envelope")
    let kind: Kind
}

/// 致谢条目(平铺流:名称加粗 + 说明)
struct CreditItem {
    let name: String             // 如 sherpa-onnx
    let note: String             // 如 语音识别引擎 · Apache-2.0
}

/// 关于页全部可替换参数
struct AboutConfig {
    // ① 介绍区
    let appName: String                  // 「顺手」
    let appEnglish: String               // 「Handy」(空则不显示)
    let appSlogan: String                // 一句话描述(App 内置,非抓取)
    let fallbackLogo: NSImage?           // 缓存无 logo 时的兜底(Bundle 图标)
    // ② 作者区
    let avatar: NSImage?                 // 作者头像(空则不显示头像)
    let authorName: String               // 「Shan Ding」
    let authorBadge: String              // 「LLITGQ」徽标(空则不显示)
    let contacts: [ContactItem]          // 联系方式(空数组 → 整行隐藏)
    // ④ 致谢区
    let credits: [CreditItem]            // 致谢列表(空数组 → 平铺流与署名句隐藏,© 恒显)
    let attribution: String              // 右下角署名句
    let copyright: String                // 左下角版权(如 © 2026 LLITGQ)
    // 动作
    let coffeeAction: (() -> Void)?      // 咖啡按钮动作;nil → 按钮隐藏
    let projectURL: URL?                 // 当前软件的 GitHub 地址(支持面板「给本项目点个赞」跳这里)
    // 兜底
    let fallbackSnapshot: SweepResult?   // 缓存缺失时的 bundled 快照(可 nil)
}

// MARK: - 对外入口

@MainActor
enum AboutPage {

    /// 最近一次 makeWindow 的参数(支持面板「给本项目点个赞」默认跳转从这里取)
    static private(set) var currentConfig: AboutConfig?

    /// 创建关于页窗口。宽度 480;高度随内容(最高 780,超出部分项目列表内滚动)。
    /// 示例:AboutPage.makeWindow(config: myConfig).makeKeyAndOrderFront(nil)
    @discardableResult
    static func makeWindow(config: AboutConfig,
                           width: CGFloat = 480,
                           maxHeight: CGFloat = 780) -> NSWindow {
        currentConfig = config
        // 高度自适应:先用「项目区全展开」版测内容总高(ScrollView 版测不出全部条目高),
        // 总高 ≤ maxHeight 时窗口随内容;超出则窗口封顶、项目区内滚。
        let ideal = NSHostingView(rootView: AboutView(config: config, projectsExpanded: true))
            .fittingSize.height
        let height = min(max(ideal, 420), maxHeight)
        let host = NSHostingView(rootView: AboutView(config: config))
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = "关于 \(config.appName)"
        win.contentView = host
        win.isReleasedWhenClosed = false
        win.center()
        return win
    }

    /// 二维码浮窗(微信等):尺寸与行为照启动页模板定稿——宽 300pt 满幅、
    /// 高度按图片比例自适应、floating 层级、可拖动、复用窗口实例。
    /// 咖啡/收款不用本浮窗,走 showSupportPanel(支持作者窗口)。
    static func showQRPanel(title: String, image: NSImage?) {
        QRPanel.show(title: title, image: image)
    }

    /// 支持作者窗口(复刻顺手项目 SupportPanel 定稿):
    /// 400×470,头像 + 标题 + 说明 + 收款码并排 + 点赞按钮。咖啡按钮动作用这个。
    /// 点赞按钮做活:likeTitle/likeAction 不传时默认「给本项目点个赞」并打开
    /// config.projectURL(当前软件的 GitHub 地址);传了则以调用方为准。
    static func showSupportPanel(avatar: NSImage?, title: String, subtitle: String,
                                 qrItems: [SupportQRItem],
                                 likeTitle: String? = nil, likeAction: (() -> Void)? = nil) {
        SupportPanel.show(avatar: avatar, title: title, subtitle: subtitle,
                          qrItems: qrItems, likeTitle: likeTitle, likeAction: likeAction)
    }
}

// MARK: - 主视图(四区)

struct AboutView: View {
    let config: AboutConfig
    let projectsExpanded: Bool               // true=测量态:项目区全展开(算内容总高用)
    private let result: SweepResult?         // 缓存优先,bundled 快照兜底

    init(config: AboutConfig, projectsExpanded: Bool = false) {
        self.config = config
        self.projectsExpanded = projectsExpanded
        self.result = GitHubSweeper.shared.loadResult() ?? config.fallbackSnapshot
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            introZone                     // ① 软件介绍(恒显)
            authorZone                    // ② 作者(恒显,子项空则隐藏)
            if let projects = result?.projects, !projects.isEmpty {
                projectZone(projects)     // ③ 项目:无项目整区隐藏
            }
            creditsZone                   // ④ 致谢 + ©(子项空则隐藏)
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: ① 软件介绍区

    private var introZone: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 15) {
                logoView
                    .frame(width: 62, height: 62)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(config.appName)
                            .font(.system(size: 21, weight: .bold))
                        if !config.appEnglish.isEmpty {
                            Text(config.appEnglish)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        Text(appVersion)
                            .font(.system(size: 10.5))
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(Color.primary.opacity(0.055)))
                    }
                    Text(config.appSlogan)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(3)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)

            // 点赞 + 咖啡:并列一行(2026-12-24 用户定稿。原版咖啡单按钮居中、点赞藏在
            // 支持窗二级页,用户视角即「点赞不见了」——此缺陷在素材库正本同在,两处同步修)。
            // 空则不显示规则保持:无 projectURL 隐点赞,无 coffeeAction 隐咖啡。
            HStack(spacing: 10) {
                if config.projectURL != nil {
                    Button {
                        if let u = config.projectURL { NSWorkspace.shared.open(u) }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "star.fill").font(.system(size: 11))
                            Text("给本项目点个赞").font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(.primary.opacity(0.75))
                        .padding(.horizontal, 18).padding(.vertical, 7)
                        .background(Capsule().fill(Color.primary.opacity(0.07)))
                    }
                    .buttonStyle(.plain)
                }
                if let action = config.coffeeAction {
                    Button {
                        action()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "heart.fill").font(.system(size: 11))
                            Text("请作者喝杯咖啡").font(.system(size: 12.5, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 7)
                        .background(Capsule().fill(Color(red: 0.91, green: 0.63, blue: 0.23)))
                        .shadow(color: Color(red: 0.91, green: 0.63, blue: 0.23).opacity(0.35),
                                radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 13)

            Spacer().frame(height: 14)
        }
    }

    /// logo:优先「当前软件自家仓库」的缓存 iconPng(按 config.projectURL 匹配仓库 url)。
    /// 2026-12-24 修:原逻辑取 projects.first——列表按推送时间排,任何仓库一推送就顶掉
    /// 自家 logo(顺手关于页挂 feiqx logo 的根因,素材库正本同缺陷,两处同步修)。
    /// 匹配不到自家条目时兜底 config.fallbackLogo(Bundle 图标)。
    @ViewBuilder
    private var logoView: some View {
        let me = config.projectURL?.absoluteString.lowercased()
        let own = result?.projects.first { me != nil && $0.url.lowercased() == me }
        if let img = cachedImage(from: own?.iconPng) {
            Image(nsImage: img).resizable().scaledToFill()
        } else if let fallback = config.fallbackLogo {
            Image(nsImage: fallback).resizable().scaledToFill()
        } else {
            Color.gray.opacity(0.15)
        }
    }

    /// 版本:Info.plist 优先,读不到显示 dev(开发态兜底)
    private var appVersion: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        if v.isEmpty { return "dev" }
        return b.isEmpty ? "v\(v)" : "v\(v) (\(b))"
    }

    // MARK: ② 作者区

    private var authorZone: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().padding(.top, 0)
            HStack(alignment: .center, spacing: 12) {
                if let ava = config.avatar {
                    Image(nsImage: ava)
                        .resizable().scaledToFill()
                        .frame(width: 40, height: 40)
                        .clipShape(Circle())
                }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 0) {
                        Text(config.authorName).font(.system(size: 13.5, weight: .bold))
                        if !config.authorBadge.isEmpty {
                            Text(config.authorBadge)
                                .font(.system(size: 10.5))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 5)
                                    .fill(Color.primary.opacity(0.055)))
                                .padding(.leading, 7)
                        }
                    }
                    if !config.contacts.isEmpty {
                        HStack(spacing: 8) {
                            ForEach(Array(config.contacts.enumerated()), id: \.offset) {
                                ContactButton(item: $1)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)

            // 介绍(README splash,永远抓中文);空则不显示
            if let about = result?.about, !about.isEmpty {
                Text(about)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .padding(.horizontal, 22)
            }

            // 金句(README quote):按原文分段居中,13pt 主体色;空则不显示
            if let quote = result?.quote, !quote.isEmpty {
                VStack(spacing: 5) {
                    ForEach(Array(quote
                        .components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(size: 13))
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 26)
                .padding(.top, 10)
            }

            Spacer().frame(height: 12)
        }
    }

    // MARK: ③ 项目区(弹性;无项目整区隐藏)

    private func projectZone(_ projects: [ProjectInfo]) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Text("我的其他开源项目")
                    .font(.system(size: 12.5, weight: .bold))
                Text("\(projects.count)")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7).padding(.vertical, 1)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 22).padding(.top, 12).padding(.bottom, 8)

            if projectsExpanded {
                // 测量态:全展开,fittingSize 才含全部条目(窗口高度随内容的依据)
                VStack(spacing: 0) {
                    projectRows(projects)
                }
                Spacer().frame(height: 6)
            } else {
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        projectRows(projects)
                        Spacer().frame(height: 6)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func projectRows(_ projects: [ProjectInfo]) -> some View {
        ForEach(Array(projects.enumerated()), id: \.offset) { _, p in
            ProjectRow(project: p, cacheDir: GitHubSweeper.shared.cacheDir)
        }
    }

    // MARK: ④ 致谢窄条(平铺流 + 右下角署名句)

    private var creditsZone: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            if !config.credits.isEmpty {
                Text("致谢")
                    .font(.system(size: 12.5, weight: .bold))
                    .padding(.horizontal, 22).padding(.top, 10)
                FlowLayout(spacing: 14) {
                    ForEach(Array(config.credits.enumerated()), id: \.offset) { _, c in
                        HStack(spacing: 0) {
                            Text(c.name).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Text(" \(c.note)")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 4)
            }
            HStack {
                Text(config.copyright).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                Spacer()
                if !config.credits.isEmpty, !config.attribution.isEmpty {
                    Text(config.attribution).font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 7).padding(.bottom, 11)
        }
    }

    // MARK: - 工具

    /// 从缓存相对路径(icons/xxx.png|gif)读图;读不到返回 nil
    private func cachedImage(from relative: String?) -> NSImage? {
        guard let relative, !relative.isEmpty else { return nil }
        return NSImage(contentsOf: GitHubSweeper.shared.cacheDir.appendingPathComponent(relative))
    }
}

// MARK: - 联系方式按钮

private struct ContactButton: View {
    let item: ContactItem
    @State private var hovering = false

    var body: some View {
        Group {
            if let img = item.icon {
                Image(nsImage: img).resizable().scaledToFit()
                    .frame(width: 16, height: 16)
            } else if let sf = item.sfSymbol {
                Image(systemName: sf)
                    .font(.system(size: 13))
                    .frame(width: 16, height: 16)
            }
        }
        .frame(width: 30, height: 30)
        .background(RoundedRectangle(cornerRadius: 8)
            .fill(Color.primary.opacity(hovering ? 0.10 : 0.055)))
        .onHover { hovering = $0 }
        .onTapGesture { tap() }
        .help(item.label)
    }

    private func tap() {
        switch item.kind {
        case .url(let url):
            openURL(url)
        case .showQR(let title, let image):
            QRPanel.show(title: title, image: image)
        }
    }

    /// mailto: 强制带参数交给 Mail.app(直接进写信窗口)。
    /// 原因:系统默认邮件程序可能被浏览器接管(LaunchServices mailto → Edge 等),
    /// 走系统默认 NSWorkspace.open 会弹出浏览器;强制指定 Mail.app 与系统设置无关。
    private func openURL(_ url: URL) {
        if url.scheme?.lowercased() == "mailto" {
            let mailApp = URL(fileURLWithPath: "/System/Applications/Mail.app")
            if FileManager.default.fileExists(atPath: mailApp.path) {
                NSWorkspace.shared.open([url], withApplicationAt: mailApp,
                                        configuration: NSWorkspace.OpenConfiguration(),
                                        completionHandler: nil)
                return
            }
        }
        NSWorkspace.shared.open(url)
    }
}

// MARK: - 二维码浮窗(微信/咖啡)

@MainActor
private enum QRPanel {
    private static var cached: NSWindow?

    /// 照启动页模板定稿:300pt 宽满幅、高度按图比例、floating、可拖动、复用实例、
    /// isReleasedWhenClosed=false(悬垂指针崩溃红线)。
    static func show(title: String, image: NSImage?) {
        if let w = cached {
            w.orderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        guard let image else { return }
        let w = 300.0
        let h = w * image.size.height / image.size.width
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = title
        win.level = .floating
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        iv.image = image
        iv.imageScaling = .scaleProportionallyUpOrDown
        iv.autoresizingMask = [.width, .height]
        win.contentView = iv
        win.center()
        cached = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - 支持作者窗口(复刻顺手项目 SupportPanel 定稿,收款/点赞一体)

/// 一张收款码卡:标签 + 颜色 + 码图
struct SupportQRItem {
    let label: String            // 「微信收款」
    let tint: Color              // 标签色(微信绿 / 支付宝蓝)
    let image: NSImage?
}

@MainActor
private enum SupportPanel {
    private static var cached: NSWindow?

    /// 窗口 400×470:头像 56 + 标题 18 + 说明 15 + 收款码并排(白底 160 卡、内图 144、
    /// interpolation .none 保码清晰)+ 点赞按钮。样式与顺手 SupportPanel 逐项一致。
    static func show(avatar: NSImage?, title: String, subtitle: String,
                     qrItems: [SupportQRItem],
                     likeTitle: String?, likeAction: (() -> Void)?) {
        if let w = cached {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        // 点赞按钮做活:调用方未指定时用默认——「给本项目点个赞」+ config.projectURL
        let effTitle = likeTitle ?? "给本项目点个赞"
        let effAction: () -> Void = likeAction ?? {
            if let u = AboutPage.currentConfig?.projectURL { NSWorkspace.shared.open(u) }
        }
        let showLike = likeTitle != nil || likeAction != nil
            || AboutPage.currentConfig?.projectURL != nil
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 470),
                           styleMask: [.titled, .closable],
                           backing: .buffered, defer: false)
        win.title = title
        win.isReleasedWhenClosed = false
        win.contentView = NSHostingView(rootView:
            VStack(spacing: 0) {
                Spacer(minLength: 24)
                if let avatar {
                    Image(nsImage: avatar)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                }
                Text(title)
                    .font(.system(size: 18, weight: .bold))
                    .padding(.top, 12)
                Text(subtitle)
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineSpacing(4)
                    .padding(.top, 10)
                Spacer(minLength: 14)
                HStack(spacing: 14) {
                    ForEach(Array(qrItems.enumerated()), id: \.offset) { _, item in
                        qrCard(item)
                    }
                }
                if showLike {
                    Button {
                        effAction()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "heart.fill").font(.system(size: 12))
                            Text(effTitle).font(.system(size: 12, weight: .medium))
                        }
                        .foregroundStyle(Color.primary)
                        .padding(.vertical, 7).padding(.horizontal, 16)
                        .background(RoundedRectangle(cornerRadius: 8)
                            .fill(Color(nsColor: .controlAccentColor).opacity(0.12)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 14)
                }
                Spacer(minLength: 16)
            }
            .frame(width: 400, height: 470)
        )
        win.center()
        cached = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 单张收款码卡(白底圆角,扫码才认;无图显示占位虚线框)
    private static func qrCard(_ item: SupportQRItem) -> some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.white)
                if let image = item.image {
                    Image(nsImage: image)
                        .resizable().interpolation(.none)
                        .frame(width: 144, height: 144)
                } else {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.gray.opacity(0.35),
                                      style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                        .frame(width: 144, height: 144)
                    VStack(spacing: 4) {
                        Image(systemName: "qrcode").font(.system(size: 20)).foregroundStyle(.gray)
                        Text("收款码待放入").font(.system(size: 11)).foregroundStyle(.gray)
                    }
                }
            }
            .frame(width: 160, height: 160)
            Text(item.label)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(item.tint)
        }
    }
}

// MARK: - 项目条目

private struct ProjectRow: View {
    let project: ProjectInfo
    let cacheDir: URL
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            iconView
                .frame(width: 34, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(project.name).font(.system(size: 13, weight: .semibold))
                    Spacer(minLength: 8)
                    Text(metaLine).font(.system(size: 11)).foregroundStyle(.tertiary)
                }
                // 描述:空则不显示(缓存 desc 为空串时不渲染)
                if !project.desc.isEmpty {
                    Text(project.desc)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .padding(.horizontal, 10)
        .background(RoundedRectangle(cornerRadius: 10)
            .fill(Color.primary.opacity(hovering ? 0.045 : 0)))
        .onHover { hovering = $0 }
        .onTapGesture {
            if let url = URL(string: project.url) { NSWorkspace.shared.open(url) }
        }
        .help(project.url)
    }

    /// 条目图标:GIF 动图优先(逐帧解码+抠白),iconPng 兜底,再兜底灰底
    @ViewBuilder
    private var iconView: some View {
        if let gifRel = project.iconGif, !gifRel.isEmpty,
           FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent(gifRel).path) {
            AnimatedImageView(url: cacheDir.appendingPathComponent(gifRel))
        } else {
            pngIcon
        }
    }

    /// PNG/灰底兜底
    @ViewBuilder
    private var pngIcon: some View {
        if let pngRel = project.iconPng, !pngRel.isEmpty,
           let png = NSImage(contentsOf: cacheDir.appendingPathComponent(pngRel)) {
            Image(nsImage: png).resizable().scaledToFill()
        } else {
            Color.gray.opacity(0.15)
        }
    }

    /// meta 行:语言(空则省)· ★ 数 · 更新于 yyyy-MM-dd
    private var metaLine: String {
        var parts: [String] = []
        if !project.lang.isEmpty { parts.append(project.lang) }
        parts.append("★ \(project.stars)")
        if project.pushedAt.count >= 10 {
            parts.append("更新于 \(String(project.pushedAt.prefix(10)))")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - 动图视图(CGImageSource 逐帧解码 + 定时翻帧播放器)
//
// 根因记录(2026-12-23):
// 1. NSImage(contentsOf:) 对本素材 GIF 只解出第 1 帧(reps=1),animates 无帧可播;
// 2. 手动合成多帧 rep 的 NSImage,NSImageView.animates 也不启动(其动画机制绑定 GIF 文件源)。
// 因此自己做播放器:逐帧解码(缩放 + 近白抠透,白底 GIF 也能透)→ 定时器按帧时延翻页。
// 素材本身透明时抠白零命中,无损;非透明白底素材也会被抠掉,两种都兼容。

private struct AnimatedImageView: NSViewRepresentable {
    let url: URL

    /// 帧序列 + 帧间隔(NSCache 缓存单位:线程安全、内存紧张自动驱逐)
    final class Frames {
        let images: [NSImage]
        let interval: Double
        init(images: [NSImage], interval: Double) {
            self.images = images
            self.interval = interval
        }
    }
    private static let frameCache = NSCache<NSURL, Frames>()

    /// 翻帧播放器(替代 NSImageView.animates:后者不认合成帧)
    final class Player: NSImageView {
        var frames: [NSImage] = []
        var timer: Timer?
        var idx = 0

        func start(interval: Double, frames: [NSImage]) {
            stop()
            self.frames = frames
            idx = 0
            image = frames.first
            guard frames.count > 1 else { return }
            let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                guard let self, !self.frames.isEmpty else { return }
                self.idx = (self.idx + 1) % self.frames.count
                self.image = self.frames[self.idx]
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        func stop() {
            timer?.invalidate()
            timer = nil
        }
        deinit { stop() }
    }

    /// 逐帧处理:缩放 → 近白→透明 → 帧序列;帧间隔取全部帧 DelayTime 均值
    static func frames(from url: URL) -> Frames? {
        if let hit = frameCache.object(forKey: url as NSURL) { return hit }
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(src) > 0 else { return nil }
        let maxPixel: CGFloat = 136                          // 34pt 图标,4x 屏余量
        let rgb = CGColorSpaceCreateDeviceRGB()
        let premulRGBA = CGImageAlphaInfo.premultipliedLast.rawValue
        var images: [NSImage] = []
        var delaySum = 0.0, delayN = 0
        for i in 0..<CGImageSourceGetCount(src) {
            guard let cg = CGImageSourceCreateImageAtIndex(src, i, nil) else { continue }
            if let props = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any],
               let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any],
               let d = gif[kCGImagePropertyGIFDelayTime] as? Double, d > 0 {
                delaySum += d; delayN += 1
            }
            let w = CGFloat(cg.width), h = CGFloat(cg.height)
            let scale = min(maxPixel / w, maxPixel / h, 1.0)  // 只缩不放
            let dw = max(1, Int((w * scale).rounded()))
            let dh = max(1, Int((h * scale).rounded()))
            var buf = [UInt8](repeating: 0, count: dw * dh * 4)
            let drawn = buf.withUnsafeMutableBytes { ptr -> Bool in
                guard let ctx = CGContext(data: ptr.baseAddress, width: dw, height: dh,
                                          bitsPerComponent: 8, bytesPerRow: dw * 4,
                                          space: rgb, bitmapInfo: premulRGBA) else { return false }
                ctx.interpolationQuality = .high
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: dw, height: dh))
                return true
            }
            guard drawn else { continue }
            // 近白 → 透明(阈值 235;premultiplied 布局,alpha 置 0 时 RGB 一并清零)
            for p in 0..<(dw * dh) {
                let o = p * 4
                if buf[o] >= 235, buf[o + 1] >= 235, buf[o + 2] >= 235 {
                    buf[o] = 0; buf[o + 1] = 0; buf[o + 2] = 0; buf[o + 3] = 0
                }
            }
            guard let provider = CGDataProvider(data: Data(buf) as CFData),
                  let frame = CGImage(width: dw, height: dh, bitsPerComponent: 8,
                                      bitsPerPixel: 32, bytesPerRow: dw * 4, space: rgb,
                                      bitmapInfo: CGBitmapInfo(rawValue: premulRGBA),
                                      provider: provider, decode: nil,
                                      shouldInterpolate: false, intent: .defaultIntent) else { continue }
            images.append(NSImage(cgImage: frame, size: NSSize(width: 34, height: 34)))
        }
        guard !images.isEmpty else { return nil }
        let interval = delayN > 0 ? delaySum / Double(delayN) : 0.1
        let f = Frames(images: images, interval: interval)
        frameCache.setObject(f, forKey: url as NSURL)
        return f
    }

    func makeNSView(context: Context) -> Player {
        let v = Player()
        v.imageScaling = .scaleProportionallyUpOrDown
        // NSImageView 默认停在图像原始尺寸,SwiftUI 宿主缩小时它不跟随,必须开 autoresizing
        v.autoresizingMask = [.width, .height]
        func apply(_ f: Frames) {
            v.start(interval: f.interval, frames: f.images)
        }
        if let hit = Self.frameCache.object(forKey: url as NSURL) {
            apply(hit)
        } else {
            // 150 帧解码约几百毫秒,放后台,完成后上屏开播
            DispatchQueue.global(qos: .userInitiated).async { [url] in
                let f = Self.frames(from: url)
                DispatchQueue.main.async {
                    if let f { apply(f) }
                }
            }
        }
        return v
    }
    static func dismantleNSView(_ v: Player, coordinator: ()) {
        v.stop()
    }
    func updateNSView(_ v: Player, context: Context) {}
}

// MARK: - 平铺流布局(致谢用;macOS 13+)

private struct FlowLayout: Layout {
    var spacing: CGFloat = 14

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxW = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineH: CGFloat = 0, maxLineW: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0, x + s.width > maxW {
                x = 0; y += lineH + spacing; lineH = 0
            }
            x += s.width + spacing
            lineH = max(lineH, s.height)
            maxLineW = max(maxLineW, x - spacing)
        }
        return CGSize(width: maxLineW, height: y + lineH)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX, x + s.width > bounds.maxX {
                x = bounds.minX; y += lineH + spacing; lineH = 0
            }
            v.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: .unspecified)
            x += s.width + spacing
            lineH = max(lineH, s.height)
        }
    }
}
