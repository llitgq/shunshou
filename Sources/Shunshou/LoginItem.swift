import ServiceManagement

// 登录自启动（阶段3#9）：SMAppService.mainApp，注册/注销即系统「登录项」。
// 注意：开发形态（swift build 裸二进制，无 .app bundle）register 必失败（系统要求
// 打包 app），错误上屏到设置页行内；发布形态（scripts/build-app.sh 打包）正常。
// 状态以系统 SMAppService.status 为唯一事实源，不在 config 里冗余存储。

@MainActor
enum LoginItem {
    static var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    static func setEnabled(_ on: Bool) throws {
        if on {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
