import os

// Log.swift — 统一日志组件（阶段 2 可观测性地基，2026-12-24）
//
// 双写：os_log（Console.app 过滤 subsystem == "com.llitgq.shunshou" 可见，带级别）
//      + stderr（dev 直跑裸二进制时终端可见；打包 app 的 stderr 无害）
// 约定：失败必须留痕（e/w），「绝不崩」不等于「静默」——
//      打捞静默失效雷点的抓手就在这里（对应扫描雷点：EventTap/ESFSWatcher/Config 静默失败）。
// 逐步替换散落的 NSLog：阶段 3 各条速修碰到哪个文件就顺手换哪个，不做一次性的机械全换。
enum Log {
    private static let logger = Logger(subsystem: "com.llitgq.shunshou", category: "app")

    private static func emit(_ level: String, _ msg: String,
                             _ osFn: (String) -> Void) {
        let line = "[shunshou][\(level)] \(msg)"
        osFn("[shunshou] \(msg)")
        fputs(line + "\n", stderr)   // dev 直跑可见；os_log 管线上系统日志
    }

    /// 错误：功能性失败（写盘失败、流创建失败、资源缺失走不到的分支）
    static func e(_ msg: String) {
        emit("e", msg) { logger.error("\($0, privacy: .public)") }
    }
    /// 警告：降级/异常但已自愈（重试成功、留档回默认、兜底生效）
    static func w(_ msg: String) {
        emit("w", msg) { logger.warning("\($0, privacy: .public)") }
    }
    /// 信息：关键生命周期（启动摘要、迁移、重建）
    static func i(_ msg: String) {
        emit("i", msg) { logger.info("\($0, privacy: .public)") }
    }
    /// 调试：细节流水（默认 Console 不显示，需要时 log stream --level debug 开）
    static func d(_ msg: String) {
        emit("d", msg) { logger.debug("\($0, privacy: .public)") }
    }
}
