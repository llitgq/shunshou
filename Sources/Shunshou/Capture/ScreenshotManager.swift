import Foundation
import AppKit
import ScreenCaptureKit   // macOS 15 SDK 起 CGWindowListCreateImage 不可用，截屏统一走 SCK

// 截图标注插件（MVP1）：全局热键 ⌥A → 框选遮罩 → 截屏 → 标注浮窗 → 复制/保存
// 热键走 Carbon RegisterEventHotKey：系统级全局热键，不需要额外权限
// 截屏需要"屏幕录制"权限（TCC ScreenCapture）——与贴边收纳的辅助功能权限是两回事

@MainActor
final class ScreenshotManager: ObservableObject {
    static let shared = ScreenshotManager()

    @Published var screenAuthorized = CGPreflightScreenCaptureAccess()

    private var cfg: ConfigStore { ConfigStore.shared }

    /// 按当前配置对齐热键（启动、面板拨开关、设置页改键时调用）。
    /// 注册/注销/换键细节都在 HotKeyCenter（单 handler 按 ID 分发）。
    func refresh() {
        screenAuthorized = CGPreflightScreenCaptureAccess()
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.capture,
                                 enabled: cfg.screenshotOn,
                                 want: cfg.captureHotKey) {
            Self.shared.hotKeyFired()
        }
    }

    func hotKeyFired() {
        guard cfg.screenshotOn else { return }
        // 框选期间不重复入（遮罩已在屏）
        if CaptureOverlay.shared.isVisible { return }
        // 长截图会话进行中不重复入（遮罩/面板已在屏）
        if ScrollShotManager.shared.isActive { return }
        screenAuthorized = CGPreflightScreenCaptureAccess()
        guard screenAuthorized else {
            // 没权限 → 直接弹系统授权请求（首次），并在日志留痕
            _ = CGRequestScreenCaptureAccess()
            screenAuthorized = CGPreflightScreenCaptureAccess()
            NSLog("[shunshou] ⌥A 触发但无屏幕录制权限，已弹系统授权请求")
            return
        }
        CaptureOverlay.shared.begin { [weak self] screenRect in
            guard let self, let rect = screenRect else { return }   // nil = 用户取消
            self.captureAndAnnotate(appKitRect: rect)
        }
    }

    // MARK: 截屏 + 打开标注

    private func captureAndAnnotate(appKitRect: NSRect) {
        Task { @MainActor in
            guard let image = await Self.captureImage(appKitRect: appKitRect) else {
                NSLog("[shunshou] 截屏失败（权限或区域异常）"); return
            }
            // 定住编辑：不弹窗，截图贴回原位直接标注（Snipaste 手感）
            FreezeEditor.shared.show(shot: image, appKitRect: appKitRect)
        }
    }

    /// 框选区域截屏（ScreenCaptureKit）。截图标注线与提字线（OcrManager）共用。
    /// AppKit 全局 rect → CG 翻转 → 所在屏 filter → sourceRect 裁剪；Retina 按 scale 输出物理像素
    static func captureImage(appKitRect: NSRect) async -> NSImage? {
        guard let cg = await captureCG(appKitRect: appKitRect) else { return nil }
        return NSImage(cgImage: cg, size: appKitRect.size)
    }

    /// 同 captureImage，返回底层 CGImage（物理像素）。长截图线复用此翻转/选屏逻辑。
    static func captureCG(appKitRect: NSRect) async -> CGImage? {
        // AppKit(左下原点) → CG(左上原点)：y 翻转公式基于主屏高度
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let cgRect = CGRect(x: appKitRect.minX,
                            y: primaryH - appKitRect.maxY,
                            width: appKitRect.width,
                            height: appKitRect.height)
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.frame.intersects(cgRect) })
                ?? content.displays.first else { return nil }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        // 真实缩放 = 显示器物理像素宽 ÷ 点宽。旧写法 NSScreen.frame == SCDisplay.frame 因两套
        // 坐标系 y 原点不同（AppKit 左下原点 vs CG 左上原点）副屏永远匹配不上而误走默认 2 倍：
        // 非 Retina 副屏截出 2 倍插值糊图，Vision 提字大面积失败（20261121 诊断实证：同屏
        // 1x=172 行全对 / 2x=72 行乱码）
        let scale: CGFloat = {
            let px = CGDisplayPixelsWide(display.displayID)
            return (px > 0 && display.frame.width > 0) ? CGFloat(px) / display.frame.width : 2
        }()
        let config = SCStreamConfiguration()
        config.sourceRect = CGRect(x: cgRect.minX - display.frame.minX,
                                   y: cgRect.minY - display.frame.minY,
                                   width: cgRect.width, height: cgRect.height)
        config.width = max(1, Int(cgRect.width * scale))
        config.height = max(1, Int(cgRect.height * scale))
        config.showsCursor = false
        config.captureResolution = .best
        guard let cg = try? await SCScreenshotManager.captureImage(contentFilter: filter,
                                                                   configuration: config) else { return nil }
        return cg
    }
}
