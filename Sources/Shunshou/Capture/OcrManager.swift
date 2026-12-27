import Foundation
import AppKit

// 截图提字插件（OCR 独立线）：⌥S / 面板行点击 → 框选 → Vision 识别 → 结果浮窗。
// 与截图标注线共用框选（CaptureOverlay）与截屏（captureImage），
// 出口互不相干：标注线进编辑器，提字线直接出浮窗。
// 2026-11-15 拍板：提字=识别完直接原文+译文对照，无需二次点翻译（autoTranslate 默认开）。

@MainActor
final class OcrManager: ObservableObject {
    static let shared = OcrManager()

    private var cfg: ConfigStore { ConfigStore.shared }

    /// 按当前配置对齐热键（启动、面板拨开关、设置页改键时调用）
    func refresh() {
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.ocr,
                                 enabled: cfg.ocrOn,
                                 want: cfg.ocrHotKey) {
            Self.shared.hotKeyFired()
        }
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.translate,
                                 enabled: cfg.translateOn,
                                 want: cfg.translateHotKey) {
            Self.shared.translateHotKeyFired()
        }
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.textTranslate,
                                 enabled: cfg.textTranslateOn,
                                 want: cfg.textTranslateHotKey) {
            Self.shared.textTranslateHotKeyFired()
        }
    }

    func hotKeyFired() {
        guard cfg.ocrOn else { return }
        if CaptureOverlay.shared.isVisible { return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            NSLog("[shunshou] ⌥S 触发但无屏幕录制权限，已弹系统授权请求")
            return
        }
        CaptureOverlay.shared.begin { [weak self] screenRect in
            guard let self, let rect = screenRect else { return }   // nil = 用户取消
            self.captureAndRecognize(appKitRect: rect)
        }
    }

    /// 截屏翻译：与提字同一条框选/识别链，只差识别完自动开翻
    func translateHotKeyFired() {
        guard cfg.translateOn else { return }
        if CaptureOverlay.shared.isVisible { return }
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            NSLog("[shunshou] 翻译热键触发但无屏幕录制权限，已弹系统授权请求")
            return
        }
        CaptureOverlay.shared.begin { [weak self] screenRect in
            guard let self, let rect = screenRect else { return }
            self.captureAndRecognize(appKitRect: rect, autoTranslate: true)
        }
    }

    /// 划词翻译（⌥D）：取选中文字直接进翻译浮窗，不框选不截屏（2026-11-19）
    /// 没选中时不再警告音收场——弹空白输入窗直接打字翻（2026-11-21 用户拍板）
    func textTranslateHotKeyFired() {
        guard cfg.textTranslateOn else { return }
        if TranslateInputPanel.shared.isVisible {
            TranslateInputPanel.shared.close()   // 输入窗开着再按热键 = 关掉
            return
        }
        SupportNudge.track()
        Task { @MainActor in
            if let s = await TextPicker.selectedText() {
                let lines = s.components(separatedBy: "\n")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                    .map { OcrLine(text: $0, confidence: 1.0) }
                OcrResultPanel.shared.show(lines: lines, autoTranslate: true,
                                           nearMouse: cfg.textTranslateNearMouse)
            } else {
                // 无选中/安全输入取不到词 → 空白输入窗接驾（打字 → ⌘↩ 照常翻）
                TranslateInputPanel.shared.show(nearMouse: cfg.textTranslateNearMouse)
            }
        }
    }

    private func captureAndRecognize(appKitRect: NSRect, autoTranslate: Bool = true) {
        SupportNudge.track()   // 支持提醒活跃度打点（真实执行提字/翻译）
        Task { @MainActor in
            guard let img = await ScreenshotManager.captureImage(appKitRect: appKitRect) else {
                SoundFX.play("Basso")   // 失败有声反馈（阶段3#15）：此前静默 return，按了热键没反应像没按到
                Log.e("提字截屏失败（captureImage 返回空）")
                return
            }
            OcrResultPanel.shared.show(lines: nil, running: true)
            let lines = await OcrService.recognize(image: img)
            OcrResultPanel.shared.show(lines: lines, autoTranslate: autoTranslate)
        }
    }
}
