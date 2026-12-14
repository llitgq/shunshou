import AppKit
import SwiftUI

// 关于窗口（2026-11-15 改版定稿）：
//   图标+名称+版本 → 一句话描述+发展故事 → 作者区（头像/LLITGQ/联系方式）→ 开源致谢（链接可点）
// 作者联系方式是源码常量（用户给值后填 contactEmail / contactWeChat，空则自动隐藏行）。
// 头像从 Resources/avatar.png 读（build-app.sh 打包时拷入）；裸二进制无 bundle 时显示 LL 占位圆。

@MainActor
final class AboutWindowController {
    static let shared = AboutWindowController()
    private var window: NSWindow?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 640),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "关于 顺手"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: AboutView())
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct AboutView: View {
    // ── 作者信息（2026-11-15 用户点名展示；值待用户给出后填入）──
    private let contactEmail = ""       // 例: me@example.com，空则不显示该行
    private let contactWeChat = "SDCEWAN"      // 例: llitgq，空则不显示该行

    private var version: String {
        // debug 裸二进制无 bundle，给 dev 后缀；.app 里读 Info.plist
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.7.1 (dev)"
    }

    // 头像双路径（与引导窗同源）：bundle avatar.png → ~/.claudeFile/avatar-llitgq.png（dev 裸二进制靠兜底）
    private var avatar: NSImage? {
        if let url = Bundle.main.url(forResource: "avatar", withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        let p = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".claudeFile/avatar-llitgq.png")
        return NSImage(contentsOf: p)
    }

    // 开源致谢：实打实静态链接进二进制的库 + 设计参考项目（2026-11-15 用户点名列出）
    private let credits: [(name: String, usage: String, license: String, url: String)] = [
        ("sherpa-onnx", "语音识别引擎", "Apache-2.0", "https://github.com/k2-fsa/sherpa-onnx"),
        ("onnxruntime", "模型推理运行时", "MIT", "https://github.com/microsoft/onnxruntime"),
        ("kaldi-native-fbank", "语音特征提取", "Apache-2.0", "https://github.com/k2-fsa/kaldi-native-fbank"),
        ("kissfft", "快速傅里叶变换", "BSD-3", "https://github.com/mborgerding/kissfft"),
        ("Maccy", "剪贴板历史 · 设计参考", "MIT", "https://github.com/p0deje/Maccy"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 96, height: 96)
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("顺手").font(.system(size: 22, weight: .bold))
                Text("Handy").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            .padding(.top, 14)
            Text("版本 \(version)").font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(.top, 3)

            Text("诸般小器，顺手而生。\n住在菜单栏里的 macOS 小工具组，不占 Dock、不打扰、轻若无物。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineSpacing(3)
                .padding(.top, 12)

            // 发展故事（2026-11-15 用户点名写发展过程）
            Text("2026 年 11 月 14 日，顺手诞生。两天跑了二十四个版本：\n从一张截图标注开始，长出了提字、翻译、语音输入、\n贴边收纳、剪贴板历史、快捷启动、图片工具、查找大文件。")
                .font(.system(size: 11)).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center).lineSpacing(3)
                .padding(.top, 10)

            Spacer(minLength: 16)
            Divider().opacity(0.5).padding(.horizontal, 30)

            // 作者区：头像 + ID + 联系方式（值空则隐藏行）
            VStack(spacing: 8) {
                HStack(spacing: 10) {
                    if let avatar {
                        Image(nsImage: avatar)
                            .resizable()
                            .frame(width: 40, height: 40)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                    } else {
                        ZStack {
                            Circle().fill(Color(nsColor: .controlAccentColor).opacity(0.25))
                            Text("LL").font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
                        }
                        .frame(width: 40, height: 40)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LLITGQ").font(.system(size: 14, weight: .semibold))
                        Text("作者 · 出品").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
                if !contactEmail.isEmpty {
                    creditRow(label: "邮箱", value: contactEmail, url: "mailto:\(contactEmail)")
                }
                if !contactWeChat.isEmpty {
                    creditRow(label: "微信", value: contactWeChat, url: nil)   // 微信号点按复制
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 14)

            Spacer(minLength: 14)
            Divider().opacity(0.5).padding(.horizontal, 30)

            // 开源致谢：链接可点（GitHub 直达）
            VStack(alignment: .leading, spacing: 6) {
                Text("开源致谢").font(.system(size: 12, weight: .semibold))
                ForEach(credits, id: \.name) { c in
                    HStack(spacing: 0) {
                        Text("\(c.name) ").font(.system(size: 11, weight: .medium))
                        Text("· \(c.usage) · \(c.license)").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                        Spacer()
                        Button {
                            if let url = URL(string: c.url) { NSWorkspace.shared.open(url) }
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help(c.url)
                    }
                    .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)

            Spacer(minLength: 12)

            // 支持作者入口（2026-11-15 新增）
            Button {
                SupportWindowController.shared.show()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "heart.fill").font(.system(size: 11))
                    Text("请作者喝杯咖啡").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color(nsColor: .controlAccentColor))
                .padding(.vertical, 6).padding(.horizontal, 14)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlAccentColor).opacity(0.12)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }

            Text("© 2026 LLITGQ").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                .padding(.top, 10)
            Spacer(minLength: 14)
        }
        .frame(width: 340, height: 640)
    }

    // 联系方式行：点击复制/打开
    private func creditRow(label: String, value: String, url: String?) -> some View {
        Button {
            if let url, let u = URL(string: url) {
                NSWorkspace.shared.open(u)
            } else {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
            }
        } label: {
            HStack {
                Text("\(label) ").font(.system(size: 11)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 11, weight: .medium))
                Spacer()
                Image(systemName: url == nil ? "doc.on.doc" : "arrow.up.right.square")
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url == nil ? "点击复制微信号" : "点击打开")
    }
}
