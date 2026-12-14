import Foundation

// 轻量文件日志：这台机器 log show 对 Shunshou 进程拿不到日志（2026-11-15 多次实证无效），
// 语音线的流式分句/识别耗时/注入结果落到文件里可查：
//   tail -f ~/Library/Logs/shunshou-voice.log
// 只在主线程调用（segmentDone/beginRecording/finishRecording 均主线程），不加锁。
enum VoiceLog {
    private static let path = NSHomeDirectory() + "/Library/Logs/shunshou-voice.log"

    static func log(_ fmt: String, _ args: CVarArg...) {
        let s = args.isEmpty ? fmt : String(format: fmt, arguments: args)
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        let line = "\(df.string(from: Date())) \(s)\n"
        if let fh = FileHandle(forWritingAtPath: path) {
            defer { try? fh.close() }
            fh.seekToEndOfFile()
            if let d = line.data(using: .utf8) { fh.write(d) }
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
