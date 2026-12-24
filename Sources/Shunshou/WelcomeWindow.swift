import AppKit
import SwiftUI
import AVFoundation
import ApplicationServices

// 首次启动引导窗（2026-11-15 用户点名，app 化后必须有的"第一面"）：
//   大 🖊 动画 + 欢迎 → 功能卡（截图/语音/快捷启动）——想用哪个点哪个的「开启」
//   → 系统才去申请对应权限。**不直接摆三项系统权限**（2026-11-15 用户红线：
//   用户还没用上就见他没听过的权限名=吓人；功能先行，权限只是脚注）
// 只在首次启动自动弹（UserDefaults shunshou.welcomeShown）；稍后再说=不再自动弹。
// 功能 → 权限映射：
//   截图标注·提字·翻译·长截图 → 屏幕录制 Privacy_ScreenCapture
//   语音输入                  → 麦克风 AVCaptureDevice.requestAccess（原生弹窗）
//   快捷启动·贴边收纳          → 辅助功能 Privacy_Accessibility

@MainActor
final class WelcomeWindowController {
    static let shared = WelcomeWindowController()
    private var window: NSWindow?

    private static let shownKey = "shunshou.welcomeShown"
    static var needsShow: Bool { !UserDefaults.standard.bool(forKey: shownKey) }
    static func markShown() { UserDefaults.standard.set(true, forKey: shownKey) }

    func show() {
        Self.markShown()   // 弹出即算完成展示（「稍后再说」后不再自动弹）
        if let w = window {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 500),
                         styleMask: [.titled, .closable],
                         backing: .buffered, defer: false)
        w.title = "欢迎使用 顺手"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: WelcomeView())
        w.center()
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 首次启动自动弹（延迟等菜单栏图标就稳）
    func showIfFirst(delay: TimeInterval) {
        guard Self.needsShow else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.show()
        }
    }
}

// 权限种类（对用户只说功能名，权限名只出现在卡片小字里）
private enum PermKind: String, CaseIterable {
    case screen, microphone, accessibility
}

/// 权限申请统一入口：引导窗与面板横幅共用。
/// 原则（2026-11-15 用户红线）：启动不申请任何权限；用户点「开启/去授权」才弹，一个一个来。
enum PermissionAsker {
    /// 辅助功能：prompt=true 弹原生框并把"顺手"正式注册进系统列表
    /// （不 prompt 的 AXIsProcessTrusted 不注册——列表里没条目，用户开了也无效）
    static func accessibility() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// 屏幕录制：先试原生弹框；1.2s 后仍未授权（曾被拒的场景系统不再弹框）→ 深链设置面板
    static func screen() {
        _ = CGRequestScreenCaptureAccess()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if !CGPreflightScreenCaptureAccess() {
                NSWorkspace.shared.open(URL(string:
                    "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            }
        }
    }

    /// 麦克风：未决定→原生弹框；曾被拒→深链设置面板
    static func microphone() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
        default:
            NSWorkspace.shared.open(URL(string:
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!)
        }
    }
}

struct WelcomeView: View {
    @State private var handIn = false
    @State private var waveAngle: Double = 0
    @State private var wiggle = false   // 头像右下角 👍 来回晃动
    // 三权限实时状态（1s 轮询：用户去系统设置开完回来立即变绿）
    @State private var axOK = AXIsProcessTrusted()
    @State private var screenOK = CGPreflightScreenCaptureAccess()
    @State private var micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
    @State private var hoveredFeature: String?   // 悬停的功能行 → 高亮 + 右侧演示区联动
    private let refresh = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            // ── 头部镜像对称（2026-11-15 用户定）：
            //    左[🖖+标题块]贴左缘 · 分割线居中于两块间隙 · 右[创作者块+头像]贴右缘
            HStack(spacing: 0) {
                // 左块：手 logo + 标题块
                HStack(spacing: 16) {
                    Text("🖖")
                        .font(.system(size: 42))
                        .rotationEffect(.degrees(waveAngle), anchor: UnitPoint(x: 0.5, y: 0.82))
                        .scaleEffect(handIn ? 1 : 0.15)
                        .opacity(handIn ? 1 : 0)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("欢迎使用 顺手")
                                .font(.system(size: 23, weight: .bold))
                            Text("汇能于一 · 简去冗杂 · 应手而生")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                        (Text("想用哪个功能，点")
                            + Text("「开启」").font(.system(size: 14, weight: .heavy))
                                .foregroundColor(Color(nsColor: .controlAccentColor))
                            + Text(" 就好；不用不打扰")
                            ).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 28)
                // 分割线（双 Spacer 均分 → 居中于左右块间隙）
                Divider()
                    .frame(height: 64)
                Spacer(minLength: 28)

                // 右块：创作者块 + 头像（镜像排版：文字右对齐、LLITGQ 在最右；github 蓝色可点）
                HStack(spacing: 24) {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("器物不必循旧 · 随心构筑所需")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.secondary)
                            Text("LLITGQ")
                                .font(.system(size: 23, weight: .bold))
                        }
                        HStack(spacing: 0) {
                            Text("github.com/llitgq/shunshou")
                                .font(.system(size: 13))
                                .foregroundStyle(Color(nsColor: .controlAccentColor))
                                .onTapGesture {
                                    if let url = URL(string: "https://github.com/llitgq/shunshou") {
                                        NSWorkspace.shared.open(url)
                                    }
                                }
                                .help("打开 GitHub 仓库")
                            Text(" · 微信 SDCEWAN")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }
                    }
                    avatarBadge
                }
            }
            .padding(.horizontal, 28).padding(.top, 16).padding(.bottom, 14)

            // ── 主体两栏：左侧功能列表 | 右侧视频区 ──
            HStack(alignment: .top, spacing: 18) {
                // 左栏：六行功能，每行箭头指向所依赖的权限
                VStack(spacing: 8) {
                    featureRow(.screen, icon: "camera.viewfinder",
                               title: "截图标注", perm: "屏幕录制", ok: screenOK)
                    featureRow(.screen, icon: "doc.text.magnifyingglass",
                               title: "OCR 提取文字", perm: "屏幕录制", ok: screenOK)
                    featureRow(.screen, icon: "globe",
                               title: "一键翻译", perm: "屏幕录制", ok: screenOK)
                    featureRow(.microphone, icon: "mic",
                               title: "语音输入", perm: "麦克风", ok: micOK)
                    featureRow(.accessibility, icon: "bolt",
                               title: "快捷启动", perm: "辅助功能", ok: axOK)
                    featureRow(.accessibility, icon: "sidebar.right",
                               title: "APP 贴边收纳", perm: "辅助功能", ok: axOK)
                }
                .frame(width: 348)

                // 右栏：功能演示动画（程序化 SwiftUI 示意动画，见 FeatureDemos.swift；
                // 悬停功能行联动切换；默认演示「截图标注」）
                FeatureDemoView(feature: hoveredFeature)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 28).padding(.top, 22)

            // ── 底部按钮（紧跟内容，2026-11-15 用户报贴边：窗加高+上下留白加大）──
            HStack(spacing: 12) {
                Button {
                    close()
                } label: {
                    Text("稍后再说")
                        .font(.system(size: 14))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Capsule())   // 命中区域=整颗胶囊（plain 样式默认只有文字可点）
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .background(Capsule().fill(Color(nsColor: .quaternaryLabelColor)))

                Button {
                    close()
                } label: {
                    Text("开始使用")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .contentShape(Capsule())   // 命中区域=整颗胶囊（plain 样式默认只有文字可点）
                }
                .buttonStyle(.plain)
                .background(Capsule().fill(Color(nsColor: .controlAccentColor)))
            }
            .padding(.horizontal, 28).padding(.top, 14).padding(.bottom, 26)
        }
        .frame(width: 900, height: 532)
        .background(.ultraThinMaterial)
        .onAppear { playIntro() }
        .onReceive(refresh) { _ in
            axOK = AXIsProcessTrusted()
            screenOK = CGPreflightScreenCaptureAccess()
            micOK = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        }
    }

    private func playIntro() {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { handIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            withAnimation(.easeInOut(duration: 0.42).repeatCount(4, autoreverses: true)) {
                waveAngle = -14
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) {
                withAnimation(.easeOut(duration: 0.18)) { waveAngle = 0 }
            }
        }
    }

    // 头部右侧头像徽章（与左手 🖊 镜像对称）：打包版读 Resources/avatar.png；
    // dev 裸二进制无 bundle，兜底读本机 ~/.claudeFile 头像方便调试预览；都没有则 LL 占位圆。
    // 头像静态缓存只加载一次——2026-11-15 用户报"鼠标滑功能区头像闪烁"，
    // 根因是 body 重算时 computed property 每次新建 NSImage（磁盘 IO），SwiftUI 视为不同图重绘
    private static let avatarImage: NSImage? = {
        if let url = Bundle.main.url(forResource: "avatar", withExtension: "png"),
           let img = NSImage(contentsOf: url) { return img }
        let p = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claudeFile/avatar-llitgq.png")
        return NSImage(contentsOf: p)
    }()

    private var avatarBadge: some View {
        ZStack(alignment: .bottomTrailing) {
            // 头像本体（点击弹支持窗）
            avatarCore
            // 右下角 👍：水平反转 + 来回晃动，点它同样弹支持窗
            Text("👍")
                .font(.system(size: 19))
                .scaleEffect(x: -1, y: 1)   // 反转（掌心朝向与左手镜像）
                .rotationEffect(.degrees(wiggle ? 14 : -14), anchor: .bottom)
                .onAppear {
                    withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                        wiggle = true
                    }
                }
                .offset(x: -3, y: -1)
        }
        .onTapGesture { SupportWindowController.shared.show() }
        .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        .help("支持作者")
    }

    private var avatarCore: some View {
        Group {
            if let img = Self.avatarImage {
                Image(nsImage: img)
                    .resizable()
                    .frame(width: 60, height: 60)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1.5))
            } else {
                ZStack {
                    Circle().fill(Color(nsColor: .controlAccentColor).opacity(0.25))
                    Text("LL").font(.system(size: 20, weight: .semibold)).foregroundStyle(.secondary)
                }
                .frame(width: 60, height: 60)
            }
        }
    }

    // ── 功能行：一个功能一行（图标底座+功能名 →箭头→ 权限胶囊）──
    private func featureRow(_ kind: PermKind, icon: String, title: String,
                            perm: String, ok: Bool) -> some View {
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)
        return HStack(spacing: 12) {
            // 功能块
            HStack(spacing: 11) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill((ok ? green : Color(nsColor: .controlAccentColor)).opacity(0.14))
                    Image(systemName: icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(ok ? green : Color(nsColor: .controlAccentColor))
                }
                .frame(width: 30, height: 30)
                Text(title).font(.system(size: 14.5, weight: .bold))
            }
            .frame(width: 148, alignment: .leading)   // 按最长功能名「OCR 提取文字」定宽，箭头贴住它

            // 箭头紧跟功能名
            Image(systemName: "arrow.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: .quaternaryLabelColor))

            // 权限胶囊（紧接箭头，整行无空档；2026-11-15 用户要求紧凑充实）
            HStack(spacing: 8) {
                Text(perm).font(.system(size: 12.5, weight: .medium))
                if ok {
                    HStack(spacing: 3) {
                        Circle().fill(green).frame(width: 6, height: 6)
                        Text("已就绪").font(.system(size: 11.5, weight: .semibold))
                    }
                    .foregroundStyle(green)
                } else {
                    Button {
                        request(kind)
                    } label: {
                        Text("开启")
                            .font(.system(size: 12, weight: .bold))
                            .padding(.horizontal, 13).padding(.vertical, 4)
                    }
                    .buttonStyle(.plain)
                    .background(Capsule().fill(Color(nsColor: .controlAccentColor).opacity(0.18)))
                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(width: 132)
            .background(
                RoundedRectangle(cornerRadius: 11)
                    .fill(Color(nsColor: .separatorColor).opacity(0.25))
            )
        }
        .padding(.horizontal, 13).padding(.vertical, 8)
        .frame(width: 348)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(hoveredFeature == title
                      ? Color(nsColor: .controlAccentColor).opacity(0.10)
                      : Color(nsColor: .separatorColor).opacity(0.14))
        )
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                hoveredFeature = hovering ? title : nil
            }
        }
    }

    // 开启：全部走 PermissionAsker（原生弹框优先，曾被拒才深链；回来后 1s 轮询自动变绿）
    private func request(_ kind: PermKind) {
        switch kind {
        case .accessibility: PermissionAsker.accessibility()
        case .screen:        PermissionAsker.screen()
        case .microphone:    PermissionAsker.microphone()
        }
    }

    private func close() {
        NSApp.keyWindow?.close()
        // 授权已就绪则补启动引擎（首次启动时无权限是跳过的）
        if Engine.shared.authorized, !Engine.shared.running {
            Engine.shared.start()
        }
    }
}
