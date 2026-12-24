import AppKit
import Foundation

// SupportNudge.swift — 支持提醒路由（2026-11-15 用户拍板）
// 完全独立模块：外部只有 track()（功能触发处一行打点）、startMonitor()（AppDelegate 一行挂钩）、
// disableForever()（支持窗「不再提醒」按钮），不侵入任何现有结构。
//
// 界定（用户拍板讨论定案）：顺手是菜单栏常驻应用，「启动次数/挂机天数」无意义——
//   活跃日 = 当天至少真实触发过一次功能（各功能入口 track() 打点）；纯挂机不涨数。
// 拍板参数：
//   首弹 = 累计活跃日 ≥ 3 且功能调用 ≥ 20 次（3 个不同自然日防一天狂点凑数）；
//   之后每 90 天一个窗口期，窗口内只弹一次；
//   窗口期到了但期间无活跃日 → 顺延（等下次 track 再判断，不给没用的人弹）；
//   「不再提醒」永久关闭（support.neverRemind）。
// 行业依据：Hyprland 年 2 弹、Tiled 用满 1 个月+7 次启动才弹、Bottles 每天弹被骂惨——
//   低频 + 有门槛 + 弹一次就收 + 可永久关。

enum SupportNudge {
    // ── 拍板参数 ──
    private static let minActiveDays = 3
    private static let minActions = 20
    private static let windowSeconds: TimeInterval = 90 * 86400
    private static let checkInterval: TimeInterval = 30 * 60   // 常驻应用每 30 分钟查一次

    private static let kActiveDays = "support.activeDays"
    private static let kActionCount = "support.actionCount"
    private static let kLastNudgedAt = "support.lastNudgedAt"
    private static let kNeverRemind = "support.neverRemind"

    private static var monitor: Timer?
    private static let df: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    // ── 打点：功能真实触发处调用（线程安全；纯挂机不走这里）──
    static func track() {
        let d = UserDefaults.standard
        d.set(d.integer(forKey: kActionCount) + 1, forKey: kActionCount)
        let today = df.string(from: Date())
        var days = d.stringArray(forKey: kActiveDays) ?? []
        if !days.contains(today) {
            days.append(today)
            d.set(days, forKey: kActiveDays)
        }
    }

    // ── 是否该弹（纯判断）──
    static func shouldNudge(now: Date = Date()) -> Bool {
        let d = UserDefaults.standard
        guard !d.bool(forKey: kNeverRemind) else { return false }
        guard d.integer(forKey: kActionCount) >= minActions,
              (d.stringArray(forKey: kActiveDays) ?? []).count >= minActiveDays
        else { return false }
        guard let last = d.object(forKey: kLastNudgedAt) as? Date else { return true }
        // 窗口期未到不弹；到了还要看期间有没有真用过（没用过顺延）
        return now.timeIntervalSince(last) >= windowSeconds && hasActivity(after: last)
    }

    private static func hasActivity(after date: Date) -> Bool {
        let cutoff = df.string(from: date)   // yyyy-MM-dd 字典序即时间序
        return (UserDefaults.standard.stringArray(forKey: kActiveDays) ?? []).contains { $0 > cutoff }
    }

    // ── 弹出（记录本窗口已弹）──
    @MainActor
    static func checkAndNudge() {
        guard shouldNudge() else { return }
        UserDefaults.standard.set(Date(), forKey: kLastNudgedAt)
        SupportWindowController.shared.show()
    }

    // ── 永久关闭（支持窗「不再提醒」）──
    static func disableForever() {
        UserDefaults.standard.set(true, forKey: kNeverRemind)
    }

    // ── 启动挂钩：启动后先查一次，之后每 30 分钟一查（睡眠唤醒也能赶上）──
    static func startMonitor() {
        guard monitor == nil else { return }
        monitor = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { _ in
            Task { @MainActor in checkAndNudge() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            Task { @MainActor in checkAndNudge() }
        }
    }
}
