import SwiftUI
import AppKit

// 控制面板 v3（用户 2026-11-14 定格式）：
//   ┌────────────────────────────┐
//   │ 🖐 顺手              [总开关] │
//   ├────────────────────────────┤
//   │ ▭ APP 窗口吸附       [开关]  │ ← 悬停展开：停靠中的 APP 详情（左右侧/状态/召回）
//   ├────────────────────────────┤
//   │ ⏻ 退出                      │
//   └────────────────────────────┘
// 功能行架构：将来加新功能 = 加一行（插件式雏形）

struct PanelView: View {
    @ObservedObject private var engine = Engine.shared
    @ObservedObject private var shot = ScreenshotManager.shared
    @State private var snapshot: Engine.Snapshot?
    @State private var dockingHover = false
    @State private var shotHover = false
    @State private var ocrHover = false
    @State private var translateHover = false
    @State private var textTranslateHover = false
    @State private var textTranslateOn = ConfigStore.shared.textTranslateOn
    @State private var clipboardHover = false
    @State private var voiceHover = false
    @State private var compressHover = false
    @State private var launcherHover = false
    @State private var bigfilesHover = false
    @State private var everySearchHover = false
    // 快捷启动行：规则徽章跟设置页改动即时刷（rulesChanged 广播）
    @State private var launcherRules: [LaunchRule] = ConfigStore.shared.launchRules
    @State private var launcherOn: Bool = ConfigStore.shared.launcherOn
    // 热键徽章跟随设置页改键即时刷（设置页保存后广播 hotkeysChanged）
    @State private var captureBadge = ConfigStore.shared.captureHotKey.display
    @State private var ocrBadge = ConfigStore.shared.ocrHotKey.display
    @State private var translateBadge = ConfigStore.shared.translateHotKey.display

    var body: some View {
        VStack(spacing: 0) {
            head
            Divider().opacity(0.5)
            if let s = snapshot {
                // 横幅直接订阅 engine.authorized（@Published）：系统设置里开完开关，
                // 轮询一命中横幅立即消失，不依赖手动刷新。
                // 悬浮 overlay 而非占布局位——占位会把窗口撑破 560（hosting fittingSize 协商），
                // quitRow 沉出视野（2026-11-15 app 化无授权时实测 560→672，底部按钮点击失灵）
                VStack(alignment: .leading, spacing: 0) {
                    // 排序按用户使用频率（2026-11-15 拍板）：截图/OCR/翻译/语音/贴边/剪贴板/启动/图片/大文件
                    shotBlock(s)
                    ocrBlock(s)
                    translateBlock(s)
                    textTranslateBlock()
                    voiceBlock(s)
                    dockingBlock(s)
                    clipboardBlock(s)
                    launcherBlock()
                    compressBlock()
                    bigfilesBlock()
                    everySearchBlock()
                }
                .overlay(alignment: .top) {
                    if !engine.authorized { authBanner }
                }
                .opacity(rowsIn ? 1 : 0)
                .offset(y: rowsIn ? 0 : 10)
                Spacer(minLength: 0)
                supportRow
                quitRow
                    .opacity(rowsIn ? 1 : 0)
                    .offset(y: rowsIn ? 0 : 10)
            } else {
                Spacer()
                ProgressView().controlSize(.small)
                Spacer()
            }
        }
        .frame(width: 300, height: 560)
        .background(.ultraThinMaterial)
        .onAppear { snapshot = engine.panelSnapshot() }
        .onReceive(NotificationCenter.default.publisher(for: .init("shunshou.hotkeysChanged"))) { _ in
            captureBadge = ConfigStore.shared.captureHotKey.display
            ocrBadge = ConfigStore.shared.ocrHotKey.display
            translateBadge = ConfigStore.shared.translateHotKey.display
        }
        .onReceive(NotificationCenter.default.publisher(for: .init("shunshou.rulesChanged"))) { _ in
            launcherRules = ConfigStore.shared.launchRules
            launcherOn = ConfigStore.shared.launcherOn
        }
        .onChange(of: engine.cfgVersion) { _ in snapshot = engine.panelSnapshot() }
        .onChange(of: engine.docked) { _ in snapshot = engine.panelSnapshot() }
        // 授权轮询：横幅在屏时每秒查一次 AXIsProcessTrusted，开完开关自动亮绿灯。
        // 挂 .task 上——面板收起自动取消，不开面板不空转
        .task {
            while !engine.authorized {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                engine.refreshAuth()
            }
            // 授权落地的瞬间：横幅消失之外，引擎/tap 也必须补启动（启动时没权限是跳过的）
            if !engine.running { engine.start() }
            snapshot = engine.panelSnapshot()
        }
    }

    @State private var waveAngle: Double = 0
    @State private var lastWave = Date.distantPast
    // 头部入场动画（2026-11-15 用户认可保留）：手弹出→挥两下→文字从手后展开→徽章/功能区跟进
    @State private var handIn = false
    @State private var colsIn = false
    @State private var badgeIn = false
    @State private var rowsIn = false

    // ── 头部（2026-11-15 v4 定版，按 HTML 设计稿 head-design.html 1:1 翻译）──
    // 大 🖖 居中主导；左右两列（顺手/诸般小器 · Handy/顺手而生）紧贴；整块即主开关
    // 亮=运行中（底部绿色悬浮徽章）/ 暗=已关闭（整块压暗去饱和+灰徽章）
    private var head: some View {
        let on = snapshot?.enabled ?? false
        return Button {
            engine.toggleMaster(); snapshot = engine.panelSnapshot()
            launcherOn = ConfigStore.shared.launcherOn   // 快捷启动行状态即时同步（否则它等 rulesChanged 通知才更新，视觉延迟）
            textTranslateOn = ConfigStore.shared.textTranslateOn   // 划词行同款同步（它走独立 @State 不在 snapshot 里，漏了会视觉上还亮着）
        } label: {
            HStack(spacing: 3) {
                VStack(spacing: 5) {
                    Text("顺手")
                        .font(.system(size: 14, weight: .semibold))
                        .kerning(0.5).frame(height: 20)
                    Text("诸般小器")
                        .font(.system(size: 11))
                        .kerning(1).frame(height: 20)
                }
                .scaleEffect(colsIn ? 1 : 0.5)
                .opacity(colsIn ? 1 : 0)
                .offset(x: colsIn ? 0 : 34)   // 初始藏在手的右侧
                Text("🖖")
                    .font(.system(size: 40))
                    .rotationEffect(.degrees(waveAngle), anchor: UnitPoint(x: 0.5, y: 0.82))
                    .scaleEffect(handIn ? 1 : 0.15)
                    .opacity(handIn ? 1 : 0)
                VStack(spacing: 5) {
                    Text("Handy")
                        .font(.custom("Avenir Next", size: 15).weight(.semibold))
                        .kerning(1.5).frame(height: 20)
                    Text("顺手而生")
                        .font(.system(size: 11))
                        .kerning(1).frame(height: 20)
                }
                .scaleEffect(colsIn ? 1 : 0.5)
                .opacity(colsIn ? 1 : 0)
                .offset(x: colsIn ? 0 : -34)  // 初始藏在手的左侧
            }
            .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 22)
            .overlay(alignment: .bottom) {
                masterBadge(on)
                    .opacity(badgeIn ? 1 : 0)
                    .offset(y: badgeIn ? 0 : 6)
            }
            .saturation(on ? 1 : 0.45)
            .opacity(on ? 1 : 0.62)
            .contentShape(Rectangle())
            .animation(.easeInOut(duration: 0.22), value: on)
        }
        .buttonStyle(.plain)
        .onAppear { playIntro() }
        .onHover { h in if h { runWave() } }
        .accessibilityLabel(on ? "已启用，点按停用" : "已停用，点按启用")
    }

    // 头部入场编排：0s 手弹出+功能区渐入 → 0.5s 文字从手后展开+挥两下 → 0.85s 徽章浮现
    // （上一版功能区永不显示的根因：rowsIn 只挂修饰从没置位——这次同步置 true）
    private func playIntro() {
        guard !handIn else { return }   // SwiftUI 有时会重放 onAppear，防重入
        withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { handIn = true }
        withAnimation(.easeOut(duration: 0.3)) { rowsIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.7)) { colsIn = true }
            runWave()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            withAnimation(.easeOut(duration: 0.3)) { badgeIn = true }
        }
    }

    // 底部悬浮状态徽章：绿点发光「运行中」/ 灰点「已关闭」
    private func masterBadge(_ on: Bool) -> some View {
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)
        return HStack(spacing: 5) {
            Circle()
                .fill(on ? green : Color(nsColor: .systemGray))
                .frame(width: 6, height: 6)
                .shadow(color: on ? green.opacity(0.8) : .clear, radius: 3)
            Text(on ? "运行中" : "已关闭")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(on ? green : Color(nsColor: .systemGray))
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Capsule().fill((on ? green : Color(nsColor: .systemGray)).opacity(0.12)))
        .padding(.bottom, 7)
    }

    // 🖖 挥手：正弦两轮 ±14°（转轴在腕部 0.82），1.6s 防抖
    private func runWave() {
        guard Date().timeIntervalSince(lastWave) > 1.6 else { return }
        lastWave = Date()
        withAnimation(.easeInOut(duration: 0.42).repeatCount(4, autoreverses: true)) {
            waveAngle = -14
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) {
            withAnimation(.easeOut(duration: 0.18)) { waveAngle = 0 }
        }
    }

    private var authBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text("需要辅助功能权限").font(.system(size: 11.5))
            Spacer()
            Button("去授权") {
                // 与引导窗同入口：原生授权框+正式注册进系统列表（曾被拒则框内按钮去设置）
                PermissionAsker.accessibility()
                engine.refreshAuth()
            }.buttonStyle(.link).font(.system(size: 11.5))
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(Color(nsColor: .windowBackgroundColor).opacity(0.96))
                .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.orange.opacity(0.4), lineWidth: 1)
        )
        .padding(.horizontal, 8).padding(.top, 6)
    }

    // ── 功能一：贴边收纳（行 + 悬停详情：停靠中的 APP） ──
    // hover 监听挂在整个容器（行+详情）上：只挂行的话，鼠标从行挪进详情的
    // 瞬间行离开 hover → 详情收起 → "召回"永远点不到
    private func dockingBlock(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            dockingRow(s)
            if dockingHover { dockingDetail(s) }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { dockingHover = h } }
    }

    private func dockingRow(_ s: Engine.Snapshot) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "sidebar.left")   // 经典 symbol：旧名在新系统渲染空白（用户实测）
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 22)
            Text("贴边收纳").font(.system(size: 14, weight: .medium))
            if !s.docked.isEmpty {
                Text("\(s.docked.count)")
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor.opacity(0.75)))
            }
            Spacer(minLength: 8)
            HandyToggle(isOn: s.docking) {
                engine.toggleDocking(); snapshot = engine.panelSnapshot()
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .contentShape(Rectangle())
        .background(RoundedRectangle(cornerRadius: 7).fill(dockingHover ? Color.primary.opacity(0.05) : .clear))
        .opacity(s.docking ? 1 : 0.45)
    }

    private func dockingDetail(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if s.docked.isEmpty {
                Text("当前没有停靠窗口 · 拖任意窗口到屏幕左/右边缘松手即收纳")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 5)
            } else {
                ForEach(s.docked) { e in
                    HStack(spacing: 8) {
                        Dot(name: e.app)
                        Text(e.app).font(.system(size: 12)).lineLimit(1)
                        Spacer(minLength: 4)
                        statePill(e)
                        Button("拉黑") { blackDock(e) }
                            .buttonStyle(.bordered).controlSize(.mini)
                            .font(.system(size: 10.5))
                        Button("召回") { engine.recall(e.id) }
                            .buttonStyle(.bordered).controlSize(.mini)
                            .font(.system(size: 10.5))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 3)
                }
                Button {
                    engine.recallAll(); snapshot = engine.panelSnapshot()
                } label: {
                    Text("全部召回").font(.system(size: 11)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.horizontal, 12).padding(.vertical, 3)
                }.buttonStyle(.plain)
            }
            if !s.blacklist.isEmpty { blacklistSection(s) }
        }
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
        .padding(.horizontal, 5)
    }

    // 拉黑 = 该 APP 全部停靠窗召回 + 进黑名单（以后即便贴边也不收纳）
    private func blackDock(_ e: DockedEntry) {
        for d in engine.docked where d.pid == e.pid { engine.recall(d.id) }
        ConfigStore.shared.blackDockApp(bundleId: Engine.blackKey(pid: e.pid, app: e.app),
                                        appName: e.app)
        snapshot = engine.panelSnapshot()
    }

    // 已拉黑小节：列出黑名单 APP，一键恢复收纳资格
    private func blacklistSection(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.4)
            Text("已拉黑 · 贴边不收纳")
                .font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                .padding(.horizontal, 12).padding(.top, 5).padding(.bottom, 1)
            ForEach(s.blacklist) { b in
                HStack(spacing: 8) {
                    Dot(name: b.appName)
                    Text(b.appName).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("恢复") {
                        ConfigStore.shared.restoreDockApp(b.bundleId)
                        snapshot = engine.panelSnapshot()
                    }
                    .buttonStyle(.bordered).controlSize(.mini)
                    .font(.system(size: 10.5))
                }
                .padding(.horizontal, 12).padding(.vertical, 3)
            }
        }
    }

    // ── 功能二：截图标注（⌥A 或点行 → 框选 → 定住标注 → 复制/另存为） ──
    private func shotBlock(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("截图标注").font(.system(size: 14, weight: .medium))
                Text(captureBadge).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 8)
                HandyToggle(isOn: s.screenshot) {
                    engine.toggleScreenshot(); snapshot = engine.panelSnapshot()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            // 点行本体 = 立即触发一次截图（popover 由 AppDelegate 通知收起）
            .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.capture"), object: nil) }
            .background(RoundedRectangle(cornerRadius: 7).fill(shotHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(s.screenshot ? 1 : 0.45)

            if shotHover {
                VStack(alignment: .leading, spacing: 0) {
                    if !shot.screenAuthorized {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("需要屏幕录制权限").font(.system(size: 11))
                            Spacer()
                            Button("去授权") {
                                // 弹系统请求框 + 深链到屏幕录制页
                                _ = CGRequestScreenCaptureAccess()
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                    NSWorkspace.shared.open(url)
                                }
                                shot.refresh()
                            }.buttonStyle(.link).font(.system(size: 11))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                    } else {
                        Text("⌥A 全局框选 · Esc 取消 · 回车全屏 · 截完标注、复制或保存")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                    }
                }
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { shotHover = h } }
    }

    // ── 功能三：OCR提字（⌥S 或点行 → 框选 → Vision 离线识别 → 结果浮窗）──
    private func ocrBlock(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "doc.text.viewfinder")
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("OCR提字").font(.system(size: 14, weight: .medium))
                Text(ocrBadge).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 8)
                HandyToggle(isOn: s.ocr) {
                    engine.toggleOcr(); snapshot = engine.panelSnapshot()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            // 点行本体 = 立即触发一次提字
            .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.ocr"), object: nil) }
            .background(RoundedRectangle(cornerRadius: 7).fill(ocrHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(s.ocr ? 1 : 0.45)

            if ocrHover {
                VStack(alignment: .leading, spacing: 0) {
                    if !shot.screenAuthorized {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("需要屏幕录制权限").font(.system(size: 11))
                            Spacer()
                            Button("去授权") {
                                _ = CGRequestScreenCaptureAccess()
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                    NSWorkspace.shared.open(url)
                                }
                                shot.refresh()
                            }.buttonStyle(.link).font(.system(size: 11))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                    } else {
                        Text("⌥S 全局框选 · Vision 离线识别中文/英文 · 结果浮窗即关即走")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                    }
                }
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { ocrHover = h } }
    }

    // ── 功能八：剪贴板历史（⌘⇧V 或点行 → 浮窗：搜索/↑↓选/回车复制回剪贴板）──
    private func clipboardBlock(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "doc.on.clipboard")   // 经典 symbol
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("剪贴板历史").font(.system(size: 14, weight: .medium))
                Text(ConfigStore.shared.clipboardHotKey.display)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 8)
                HandyToggle(isOn: s.clipboard) {
                    engine.toggleClipboardLine(); snapshot = engine.panelSnapshot()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.clipboard"), object: nil) }
            .background(RoundedRectangle(cornerRadius: 7).fill(clipboardHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(s.clipboard ? 1 : 0.45)

            if clipboardHover {
                Text("文字/图像/文件复制自动记录 · 搜索过滤 · 回车复制回 · 密码类内容（1Password 等）自动忽略")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                    .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { clipboardHover = h } }
    }

    // ── 功能九：语音输入（⌥V 按一下开始说话再按结束 → 本机识别 → 可编辑卡片）──
    private func voiceBlock(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "mic.fill")   // 经典 symbol
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("语音输入").font(.system(size: 14, weight: .medium))
                Text(ConfigStore.shared.voiceHotKey.display)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 8)
                HandyToggle(isOn: s.voice) {
                    engine.toggleVoiceLine(); snapshot = engine.panelSnapshot()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.voice"), object: nil) }
            .background(RoundedRectangle(cornerRadius: 7).fill(voiceHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(s.voice ? 1 : 0.45)

            if voiceHover {
                Text("按 ⌥V 开始说话 · 再按结束 · 本机识别 · 出字后可编辑、复制 · 首次使用需在设置里下载模型")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                    .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { voiceHover = h } }
    }

    // ── 功能五：图片压缩（点行 → 拖放窗，拖入即压；对标 ImageOptim 本地压缩）──
    private func compressBlock() -> some View {
        HStack(spacing: 9) {
            Image(systemName: "photo")   // 经典 symbol（新 symbol 有渲染空白前科，选稳的）
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 22)
            Text("图片工具").font(.system(size: 14, weight: .medium))
            Spacer(minLength: 8)
            Text("压缩 · 转换").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.compress"), object: nil) }
        .background(RoundedRectangle(cornerRadius: 7).fill(compressHover ? Color.primary.opacity(0.05) : .clear))
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { compressHover = h } }
    }

    // ── 功能四：截屏翻译（⌥T 或点行 → 框选 → 识别 → 自动翻译浮窗）──
    private func translateBlock(_ s: Engine.Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "globe")   // 经典 symbol（language 旧名渲染空白）
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("截屏翻译").font(.system(size: 14, weight: .medium))
                Text(translateBadge).font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 8)
                HandyToggle(isOn: s.translate) {
                    engine.toggleTranslateLine(); snapshot = engine.panelSnapshot()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            // 点行本体 = 立即触发一次框选翻译
            .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.translate"), object: nil) }
            .background(RoundedRectangle(cornerRadius: 7).fill(translateHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(s.translate ? 1 : 0.45)

            if translateHover {
                VStack(alignment: .leading, spacing: 0) {
                    if !shot.screenAuthorized {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            Text("需要屏幕录制权限").font(.system(size: 11))
                            Spacer()
                            Button("去授权") {
                                _ = CGRequestScreenCaptureAccess()
                                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                    NSWorkspace.shared.open(url)
                                }
                                shot.refresh()
                            }.buttonStyle(.link).font(.system(size: 11))
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                    } else {
                        Text("⌥T 框选即翻 · 方向自动检测（中⇄英）· 卡片上 ⇄ 可手动互换")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                    }
                }
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { translateHover = h } }
    }

    // ── 功能十：划词翻译（⌥D 选中文字直接翻，不截屏；取词/触发都在别处，点行无动作）──
    private func textTranslateBlock() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "textformat")   // 经典 symbol
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("划词翻译").font(.system(size: 14, weight: .medium))
                Text(ConfigStore.shared.textTranslateHotKey.display)
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                Spacer(minLength: 8)
                HandyToggle(isOn: textTranslateOn) {
                    ConfigStore.shared.toggleTextTranslate()
                    OcrManager.shared.refresh()
                    textTranslateOn = ConfigStore.shared.textTranslateOn
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7).fill(textTranslateHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(textTranslateOn ? 1 : 0.45)

            if textTranslateHover {
                Text("先在任意应用选中文字，按 \(ConfigStore.shared.textTranslateHotKey.display) 直接翻 · 原生应用直读不碰剪贴板 · 网页取词后立即还原")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .padding(.vertical, 3)
                    .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                    .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { textTranslateHover = h } }
    }

    // ── 功能行：查找大文件（点行 → 独立窗口：扫描目标 / 进度 / treemap + 排序列表 / 面包屑 / 删除）──
    private func bigfilesBlock() -> some View {
        HStack(spacing: 9) {
            Image(systemName: "internaldrive")   // 经典 symbol
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 22)
            Text("查找大文件").font(.system(size: 14, weight: .medium))
            Spacer(minLength: 8)
            Text("空间可视化").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.bigfiles"), object: nil) }
        .background(RoundedRectangle(cornerRadius: 7).fill(bigfilesHover ? Color.primary.opacity(0.05) : .clear))
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { bigfilesHover = h } }
    }

    // ── 功能行：EverySearch 即时文件搜索（点行/⌥F → Spotlight 式浮窗，输入即搜）──
    private func everySearchBlock() -> some View {
        HStack(spacing: 9) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 15)).foregroundStyle(.secondary)
                .frame(width: 22)
            Text("即时文件搜索").font(.system(size: 14, weight: .medium))
            Spacer(minLength: 8)
            Text("\(ConfigStore.shared.everySearchHotKey.display) 秒搜").font(.system(size: 10)).foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.everysearch"), object: nil) }
        .background(RoundedRectangle(cornerRadius: 7).fill(everySearchHover ? Color.primary.opacity(0.05) : .clear))
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { everySearchHover = h } }
    }

    // ── 功能六：快捷启动（热键开 app：运行→前台 / 未运行→启动；点行进设置页管理规则）──
    private func launcherBlock() -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "keyboard")   // 经典 symbol
                    .font(.system(size: 15)).foregroundStyle(.secondary)
                    .frame(width: 22)
                Text("快捷启动").font(.system(size: 14, weight: .medium))
                if !launcherRules.isEmpty {
                    Text("\(launcherRules.filter { !$0.bundleId.isEmpty }.count)")
                        .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.accentColor.opacity(0.75)))
                }
                Spacer(minLength: 8)
                HandyToggle(isOn: launcherOn) {
                    ConfigStore.shared.toggleLauncher()
                    LauncherManager.shared.refresh()
                    launcherOn = ConfigStore.shared.launcherOn
                    NotificationCenter.default.post(name: .init("shunshou.rulesChanged"), object: nil)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
            // 点行本体 = 打开设置页管理规则（规则管理在设置页）
            .onTapGesture { NotificationCenter.default.post(name: .init("shunshou.launcher"), object: nil) }
            .background(RoundedRectangle(cornerRadius: 7).fill(launcherHover ? Color.primary.opacity(0.05) : .clear))
            .opacity(launcherOn ? 1 : 0.45)

            if launcherHover {
                VStack(alignment: .leading, spacing: 0) {
                    let active = launcherRules.filter { !$0.bundleId.isEmpty }
                    if active.isEmpty {
                        Text("还没配置 · 点击本行进设置，录制快捷键并选择应用")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .padding(.horizontal, 12).padding(.vertical, 5)
                    } else {
                        ForEach(active) { r in
                            HStack(spacing: 8) {
                                Text(r.hotKey.display + (r.doubleTap ? " ×2" : ""))
                                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary)
                                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                                    .background(Capsule().stroke(Color.primary.opacity(0.15)))
                                Text(r.appName).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 12).padding(.vertical, 3)
                        }
                        Text("运行中→调前台 · 未运行→启动 · 同键多应用弹选择面板")
                            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
                            .padding(.horizontal, 12).padding(.vertical, 3)
                    }
                }
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.035)))
                .padding(.horizontal, 5)
            }
        }
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { launcherHover = h } }
    }

    private func statePill(_ e: DockedEntry) -> some View {
        let (text, color): (String, Color) = {
            switch e.state {
            case .inView, .slideIn: return ("已滑入", .green)
            case .out: return (e.side == .right ? "右侧屏外" : "左侧屏外", .orange)
            case .animating: return ("…", .secondary)
            }
        }()
        return HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 10, weight: .medium))
        }
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.12)))
        .foregroundStyle(color)
    }

    // ── 支持作者行（2026-11-15 新增：低调一行，不进功能列表；点击开支持窗）──
    private var supportRow: some View {
        Button {
            SupportWindowController.shared.show()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "cup.and.saucer.fill").font(.system(size: 11))
                Text("顺手好用？请作者喝杯咖啡")
                    .font(.system(size: 11.5))
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }

    // ── 退出 + 设置 + 授权 + 关于（2026-11-15 四等宽；授权=引导窗复用，2026-11-15 用户点名加在设置与关于之间）──
    private var quitRow: some View {
        VStack(spacing: 0) {
            Divider().opacity(0.5)
            HStack(spacing: 0) {
                quitButton(icon: "power", title: "退出") {
                    engine.shutdown()
                    NSApp.terminate(nil)
                }
                Divider().opacity(0.4).frame(height: 18)
                quitButton(icon: "gearshape", title: "设置") {
                    SettingsWindowController.shared.show()
                }
                Divider().opacity(0.4).frame(height: 18)
                quitButton(icon: "hand.raised", title: "授权") {
                    WelcomeWindowController.shared.show()
                }
                Divider().opacity(0.4).frame(height: 18)
                quitButton(icon: "info.circle", title: "关于") {
                    ShunshouAbout.show()   // 素材库 AboutTemplate 接入层(旧 AboutWindowController 已替换)
                }
            }
            .padding(.vertical, 4).padding(.horizontal, 8)
        }
    }

    private func quitButton(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11))
                Text(title).font(.system(size: 13, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

/// 首字色点：名字 hash 出稳定色相
struct Dot: View {
    let name: String
    var body: some View {
        let hue = name.unicodeScalars.reduce(0) { ($0 * 31 &+ numericCast($1.value)) & 0xFFFF }
        return RoundedRectangle(cornerRadius: 2.5)
            .fill(Color(hue: Double(hue % 360) / 360, saturation: 0.52, brightness: 0.62))
            .frame(width: 8, height: 8)
    }
}

/// 自绘开关（仿系统 NSSwitch 外观）：
/// accessory 应用的 popover 拿不到 key window，系统开关在非激活窗口里永远渲染灰色
/// "未激活"外观（打开也是灰的）——自绘用强调色实底，不受窗口激活状态影响。
/// 尺寸对齐系统 regular NSSwitch（38×22，球 18，边距 2）。
struct HandyToggle: View {
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule()
                .fill(isOn ? Color(nsColor: .controlAccentColor)
                           : Color.primary.opacity(0.14))
            Circle()
                .fill(Color.white)
                .shadow(color: .black.opacity(0.22), radius: 0.8, y: 0.5)
                .padding(2)
        }
        .frame(width: 38, height: 22)
        .contentShape(Rectangle())
        .onTapGesture { action() }
        .onHover { h in if h { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
        .animation(.easeInOut(duration: 0.18), value: isOn)
        .accessibilityLabel(isOn ? "开" : "关")
    }
}
