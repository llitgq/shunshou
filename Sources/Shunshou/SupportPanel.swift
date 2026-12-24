import AppKit
import SwiftUI

// 支持作者（2026-11-15）：「请作者喝杯咖啡」+「点个赞（跳 GitHub）」。
// 入口：关于窗 ♥ 按钮 + 面板底部支持行。
// 收款码资源：Bundle 里 support-wechat.png / support-alipay.png（build-app.sh 打包时拷入）；
// 裸二进制无 bundle 显示占位框。头像同引导窗：bundle avatar.png → ~/.claudeFile/avatar-llitgq.png。

@MainActor
final class SupportWindowController {
    static let shared = SupportWindowController()
    private var window: NSWindow?

    func show() {
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 470),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "支持作者"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SupportView())
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct SupportView: View {
    @State private var liked = false

    /// 点赞跳转的 GitHub 仓库（与引导窗同址）
    private let githubLikeURL = "https://github.com/llitgq/shunshou"

    private var avatar: NSImage? {
        if let url = Bundle.main.url(forResource: "avatar", withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        // 与引导窗头像同源：裸二进制回退读用户目录
        let p = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".claudeFile/avatar-llitgq.png")
        return NSImage(contentsOf: p)
    }

    /// 收款码：Bundle（打包 app）；dev(debug) 直跑按源文件位置反推项目根 素材/ 兜底
    /// （跟随源码、零硬编码）；release 构建无 Bundle 资源时返回 nil 显示占位框。
    private func qr(_ name: String) -> NSImage? {
        if let url = Bundle.main.url(forResource: name, withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        #if DEBUG
        let p = URL(fileURLWithPath: #filePath)      // .../Sources/Shunshou/SupportPanel.swift
            .deletingLastPathComponent()             // Sources/Shunshou
            .deletingLastPathComponent()             // Sources
            .deletingLastPathComponent()             // 项目根
            .appendingPathComponent("素材/\(name).png").path
        return NSImage(contentsOf: URL(fileURLWithPath: p))
        #else
        return nil
        #endif
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)

            // ── 头像（引导窗同款）+ 文案 ──
            avatarView
            Text("请作者喝杯咖啡")
                .font(.system(size: 18, weight: .bold))
                .padding(.top, 12)
            Text("顺手完全免费，不弹广告、不上架收费。\n如果它帮你省过时间，请作者喝杯咖啡 ☕")
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).lineSpacing(4)
                .padding(.top, 10)

            Spacer(minLength: 14)

            // ── 收款码：两码并排（白底圆角，扫码才认）──
            HStack(spacing: 14) {
                qrCard(image: qr("support-wechat"), label: "微信收款",
                       tint: Color(red: 0.20, green: 0.78, blue: 0.35))
                qrCard(image: qr("support-alipay"), label: "支付宝收款",
                       tint: Color(red: 0.15, green: 0.50, blue: 0.90))
            }

            // ── 点个赞：跳 GitHub（仓库地址在 githubLikeURL）──
            Button {
                liked = true
                if let url = URL(string: githubLikeURL) { NSWorkspace.shared.open(url) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: liked ? "heart.fill" : "heart")
                        .font(.system(size: 12))
                        .foregroundStyle(liked ? .pink : Color(nsColor: .controlAccentColor))
                    Text(liked ? "感谢点赞 ♡" : "给顺手点个赞")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color.primary)
                .padding(.vertical, 7).padding(.horizontal, 16)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .controlAccentColor).opacity(liked ? 0.08 : 0.12)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            .help("跳转 GitHub")
            .padding(.top, 14)

            // 不再提醒（支持提醒路由的永久关闭口，低调小字）
            Button {
                SupportNudge.disableForever()
            } label: {
                Text("不再提醒")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    .padding(.vertical, 2).padding(.horizontal, 8)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
            .help("以后不再自动弹出本窗口")
            .padding(.top, 6)

            Spacer(minLength: 16)
        }
        .frame(width: 400, height: 470)
    }

    // 头像（与引导窗同款：bundle avatar.png → ~/.claudeFile/avatar-llitgq.png）
    private var avatarView: some View {
        Group {
            if let avatar {
                Image(nsImage: avatar)
                    .resizable()
                    .frame(width: 56, height: 56)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            } else {
                ZStack {
                    Circle().fill(Color(nsColor: .controlAccentColor).opacity(0.25))
                    Text("LL").font(.system(size: 18, weight: .semibold)).foregroundStyle(.secondary)
                }
                .frame(width: 56, height: 56)
            }
        }
    }

    // 单张收款码卡：白底 160×160 + 下方小标签；无图显示占位
    private func qrCard(image: NSImage?, label: String, tint: Color) -> some View {
        VStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.white)
                if let image {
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
            Text(label)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}
