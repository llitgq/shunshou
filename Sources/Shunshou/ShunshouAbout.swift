import AppKit
import SwiftUI

// 关于页接入层(素材库 AboutTemplate 集成,2026-12-23):
// 唯一对外入口 ShunshouAbout.show(),调用点 = 面板「关于」按钮(PanelView)。
// 参数为顺手真实值(与素材库 demo v8 用户验收版一致);模板正本 =
// a0-standard/macOS软件开发通用素材/关于页/。旧 340×640 About.swift 已整体替换。

@MainActor
enum ShunshouAbout {

    /// 资源根:打包 .app 读 Contents/Resources;dev(debug)裸二进制按源文件位置反推
    /// 项目根 assets/(与 SplashTemplate 同口径:以 spock-splash.gif 是否在 Bundle 判定)。
    /// release 构建不携带任何本机路径,Bundle 缺资源走占位,不崩。
    #if DEBUG
    private static let assetDir = Bundle.main.url(forResource: "spock-splash", withExtension: "gif")?
        .deletingLastPathComponent().path
        ?? URL(fileURLWithPath: #filePath)           // .../Sources/Shunshou/ShunshouAbout.swift
            .deletingLastPathComponent()             // Sources/Shunshou
            .deletingLastPathComponent()             // Sources
            .deletingLastPathComponent()             // 项目根
            .appendingPathComponent("assets").path
    #else
    private static let assetDir = Bundle.main.url(forResource: "spock-splash", withExtension: "gif")?
        .deletingLastPathComponent().path ?? ""
    #endif

    private static func img(_ name: String) -> NSImage? {
        NSImage(contentsOfFile: assetDir + "/" + name)
    }

    /// 头像双路径(与引导窗/旧关于页同源):bundle avatar.png → ~/.claudeFile 兜底
    private static var avatar: NSImage? {
        if let url = Bundle.main.url(forResource: "avatar", withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        return NSImage(contentsOfFile: NSHomeDirectory() + "/.claudeFile/avatar-llitgq.png")
    }

    /// 打开关于页窗口(480 宽、高度自适应;开源项目列表/金句来自 GitHubSweeper 缓存,
    /// 启动页 SWEEP_GITHUB=true 已在启动时后台抓取)
    static func show() {
        let config = makeConfig()
        let win = AboutPage.makeWindow(config: config)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private static func makeConfig() -> AboutConfig {
        AboutConfig(
            appName: "顺手",
            appEnglish: "Handy",
            // 主标语(与素材库 demo v8 验收版一致)+ 发展故事(旧关于页 2026-11-15 定稿照搬)
            appSlogan: "诸般小器,顺手而生。住在菜单栏里的 macOS 小工具组,不占 Dock、不打扰、轻若无物。\n2026 年 11 月 14 日诞生,两天跑了二十四个版本:从一张截图标注开始,长出了提字、翻译、语音输入、贴边收纳、剪贴板历史、快捷启动、图片工具、查找大文件。",
            fallbackLogo: NSApp.applicationIconImage,
            avatar: avatar,
            authorName: "Shan Ding",
            authorBadge: "LLITGQ",
            contacts: [
                ContactItem(label: "邮箱:llitgq@gmail.com", icon: nil, sfSymbol: "envelope",
                            kind: .url(URL(string: "mailto:llitgq@gmail.com")!)),
                ContactItem(label: "GitHub", icon: img("github.png"), sfSymbol: nil,
                            kind: .url(URL(string: "https://github.com/llitgq/llitgq")!)),
                ContactItem(label: "微信:SDCEWAN", icon: img("wechat.png"), sfSymbol: nil,
                            kind: .showQR("微信扫码加好友", img("wechat-qr.jpg"))),
                ContactItem(label: "Bilibili", icon: img("bilibili.png"), sfSymbol: nil,
                            kind: .url(URL(string: "https://space.bilibili.com/43323541")!)),
                ContactItem(label: "小红书", icon: img("xhs.ico"), sfSymbol: nil,
                            kind: .url(URL(string: "https://www.xiaohongshu.com/user/profile/62b32ecc000000001b02aa61")!)),
            ],
            credits: [
                CreditItem(name: "sherpa-onnx", note: "语音识别引擎 · Apache-2.0"),
                CreditItem(name: "onnxruntime", note: "模型推理运行时 · MIT"),
                CreditItem(name: "kaldi-native-fbank", note: "语音特征提取 · Apache-2.0"),
                CreditItem(name: "kissfft", note: "快速傅里叶变换 · BSD-3-Clause"),
                CreditItem(name: "Maccy", note: "剪贴板历史 · 设计参考 · MIT"),
            ],
            attribution: "本项目参考的开源作品 · 感谢原作者",
            copyright: "© 2026 LLITGQ",
            // 咖啡按钮 → 现有支持作者窗(SupportPanel.swift 定稿保留,4 个调用点不动)
            coffeeAction: { SupportWindowController.shared.show() },
            // 当前软件的 GitHub 地址(模板「给本项目点个赞」的默认跳转;AboutPage.currentConfig 记录)
            projectURL: URL(string: "https://github.com/llitgq/shunshou"),
            fallbackSnapshot: nil   // bundled 快照兜底素材待补(素材库待办)
        )
    }
}
