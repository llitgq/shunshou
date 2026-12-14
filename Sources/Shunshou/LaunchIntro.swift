import AppKit
import SwiftUI

// 开场动画（2026-11-15 用户点名，只演出场、不演退场）：
// 点菜单栏 logo → 全屏透明穿透层在屏幕中央演出：
//   大 🖖 弹出 → 晃两下 → 四行字从手的后面向两侧展开 →
//   整组缩小并飞向菜单栏 logo 落幕 → 真面板随后出现在 logo 正下方。
// 演出期间鼠标全穿透（ignoresMouseEvents），不挡用户任何操作。

@MainActor
final class LaunchIntro {
    static let shared = LaunchIntro()
    private var overlay: NSPanel?
    private var hasPlayed = false   // 只在 app 启动后第一次开面板播一次（2026-11-15 用户点名）

    var playing: Bool { overlay != nil }

    func play(screen: NSScreen, anchor: NSRect, then: @escaping @MainActor () -> Void) {
        guard !hasPlayed else { then(); return }   // 播过了：跳过演出直接上面板
        guard overlay == nil else { return }       // 防重入
        hasPlayed = true
        let p = KeyablePanel(contentRect: screen.frame,
                             styleMask: [.borderless], backing: .buffered, defer: false)
        p.level = .statusBar   // 与菜单栏同级后上屏者胜：飞向 logo 最后一刻像"钻进"菜单栏
        p.isOpaque = false
        p.backgroundColor = .clear
        p.ignoresMouseEvents = true   // 纯演出层，点击全穿透
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: IntroView(
            screenFrame: screen.frame,
            anchor: anchor,
            onFinish: { [weak self, weak p] in
                p?.orderOut(nil)
                self?.overlay = nil
                then()
            }))
        overlay = p
        p.orderFrontRegardless()   // 不抢 key，纯视觉层
    }
}

// 演出视图：坐标 = overlay 窗口内（窗口原点 = screen.frame 左上角系）
private struct IntroView: View {
    let screenFrame: NSRect
    let anchor: NSRect
    let onFinish: () -> Void

    @State private var handIn = false
    @State private var colsIn = false
    @State private var shrink = false
    @State private var waveAngle: Double = 0

    var body: some View {
        GeometryReader { geo in
            let cx = geo.size.width / 2
            let cy = geo.size.height / 2
            // AppKit 锚点（左下原点、全局）→ SwiftUI（左上原点、窗口内）
            let lx = anchor.midX - screenFrame.minX
            let ly = screenFrame.maxY - anchor.midY

            // 排列顺序：左列 | 手 | 右列（居中）；z 序用 zIndex 单独控制——手压最上层，
            // 初始时字滑到手的位置被手遮住（"从手的后边出来"）
            // （教训：声明顺序同时决定排列与 z 序，只想要 z 序靠上必须用 zIndex）
            HStack(spacing: 12) {
                VStack(spacing: 24) {
                    Text("顺手")
                        .font(.system(size: 60, weight: .semibold))
                        .kerning(2.5).frame(height: 84)
                    Text("诸般小器")
                        .font(.system(size: 44))
                        .kerning(5).frame(height: 84)
                }
                .scaleEffect(colsIn ? 1 : 0.4)
                .opacity(colsIn ? 1 : 0)
                .offset(x: colsIn ? 0 : 110)   // 初始藏在手的右侧
                .zIndex(0)

                Text("🖖")
                    .font(.system(size: 210))
                    .rotationEffect(.degrees(waveAngle), anchor: UnitPoint(x: 0.5, y: 0.82))
                    .scaleEffect(handIn ? 1 : 0.12)
                    .opacity(handIn ? 1 : 0)
                    .zIndex(2)

                VStack(spacing: 24) {
                    Text("Handy")
                        .font(.custom("Avenir Next", size: 64).weight(.semibold))
                        .kerning(7).frame(height: 84)
                    Text("顺手而生")
                        .font(.system(size: 44))
                        .kerning(5).frame(height: 84)
                }
                .scaleEffect(colsIn ? 1 : 0.4)
                .opacity(colsIn ? 1 : 0)
                .offset(x: colsIn ? 0 : -110)  // 初始藏在手的左侧
                .zIndex(0)
            }
            .foregroundColor(Color(red: 0.94, green: 0.94, blue: 0.95))   // #f0f0f2 与头部一致
            .shadow(color: .black.opacity(0.5), radius: 14, y: 2)   // 浅色壁纸也压得住
            .scaleEffect(shrink ? 0.05 : 1)
            .opacity(shrink ? 0 : 1)
            .position(shrink ? CGPoint(x: lx, y: ly) : CGPoint(x: cx, y: cy))
            .onAppear { orchestrate() }
        }
        .ignoresSafeArea()
    }

    // 时序：0s 手弹出 → 0.45s 字从手后展开+晃两下 → 1.6s 收势+整组缩小飞向 logo → 2.3s 落幕
    private func orchestrate() {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.55)) { handIn = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.72)) { colsIn = true }
            withAnimation(.easeInOut(duration: 0.42).repeatCount(4, autoreverses: true)) {
                waveAngle = -14
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) {
                withAnimation(.easeOut(duration: 0.2)) { waveAngle = 0 }
                withAnimation(.easeIn(duration: 0.55)) { shrink = true }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.85) {
                onFinish()
            }
        }
    }
}
