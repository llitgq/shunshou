import AppKit

/// 无边框面板默认 canBecomeKey = false（AppKit 铁律），永远收不到键盘事件——
/// 这是截图编辑面板文字输入四轮修复失败的总根因（SwiftUI FocusState、
/// initialFirstResponder、makeFirstResponder 全在一个没资格收键盘的窗口里操作）。
/// 覆写为 true：全屏覆盖窗从此有资格成为 key window。
/// 框选遮罩与定住编辑两个面板都用它（框选层的 Esc/回车同样受益）。
final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
