import Foundation
import AVFoundation
import AppKit

// 语音输入引擎（v22 MVP）：懒加载 + 空闲释放 + toggle 录音 + 识别管线。
// 策略定案（2026-11-16 修订）：首次触发才加载，默认空闲 10 分钟释放（voiceReleaseMinutes，
// 2026-11-16 前默认 0 永不释放——精准模型 740MB 常驻曾把 16GB 机器推到 swap 卡死）。
// 加载后台化：按热键立即开录，模型在背后就绪，识别段在 gate 上等（第一句稍慢，体验不卡）。
// 录音触发：toggle 模式（按一下开始/再按结束），复用 HotKeyCenter Carbon 热键零新机制；
// 按住式（keyUp 检测需 CGEventTap）留作后续增强。
// 管线：16k 单声道采集 → SenseVoice/FireRed CTC → 标点 → 词表替换 → 直打/卡片。

@MainActor
final class VoiceEngine: NSObject, ObservableObject {
    static let shared = VoiceEngine()

    enum Phase: Equatable {
        case idle           // 模型未加载（不占内存）
        case loading
        case loaded         // 常驻中
        case recording      // 录音中
        case transcribing   // 识别中（松手后短暂）
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastError: String?
    /// 识别用时（毫秒，设置页/卡片显示用）
    @Published private(set) var lastLatencyMs: Int = 0

    /// nonisolated(unsafe)：引用跨 MainActor/asrQueue 两域是有意设计（sherpa C 推理不能占主线程），
    /// VoiceRecognizer 内部自管线程安全；let 不可变引用，重绑不可能
    nonisolated(unsafe) private let recognizer = VoiceRecognizer()
    private var audioEngine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var samples: [Float] = []
    private var lastUsedAt = Date.distantPast
    private var idleTimer: Timer?
    /// 后台加载代数：release/切模型时 +1，在途旧加载完成即作废卸载（防僵尸模型占内存）
    private var loadGeneration = 0
    /// 后台加载在途标记（MainActor 读写）
    private var loadInFlight = false
    /// 加载完成门（成功/失败各 signal 一次）：识别线程在后台等它，不占主线程
    private let modelGate = DispatchSemaphore(value: 0)
    /// 开始录音时的前台 app pid（直打模式注入目标校验：说话期间切走了就不打，防打错地方）
    private var recordingFrontPid: Int32?

    // ── 直打流式（VAD 分句）：说话中每句一停就识别注入，不用等整段说完 ──
    private var sentenceStartIndex = 0     // samples 里当前句起点
    private var vadSpeaking = false
    private var vadSilenceSince: Date?
    private var calibUntil = Date.distantPast   // 开头 0.3s 当背景噪声校准窗
    private var calibRMS: [Double] = []
    private var ambientRMS = 0.004
    private var vadLoggedReady = false    // 首次分析埋一次日志（确认 mode/阈值，排障用）
    private var pendingSegments = 0        // 在途识别段数（收尾判据：清零才关 HUD）
    /// 直打流式已注入字数（HUD 显示）
    @Published private(set) var injectedChars = 0
    // 训练模式流式（2026-11-16）：VAD 切句随说随识别，说完拼接出一张卡——
    // 90s 整段送 FireRed 识别要几十秒（用户报「后台一直跑很久突然输出」的真因），
    // 分句后说完只等最后一句。
    private var cardSegsFixed: [String] = []   // 词表替换后（卡片初始文本）
    private var cardSegsPunct: [String] = []   // 标点后词表前（diff 基准）
    /// 段间保序的串行识别队列
    private let asrQueue = DispatchQueue(label: "shunshou.voice.asr", qos: .userInitiated)
    /// 本次结束是否要自动发送（回车结束 + 设置开着 + 直打模式）——收尾完成后补发回车
    private var pendingAutoSend = false
    /// 切前台丢弃段的剪贴板暂存（2026-11-21 修「空头支票」：文案承诺 ⌘V，必须真写进去）
    private var droppedClipText = ""
    /// 本次录音实际送识别的句数（收尾判断「说了话却零出字」用，2026-11-21 加）
    private var sentencesSent = 0

    private var cfg: ConfigStore { ConfigStore.shared }

    // MARK: 启动 / 热键

    func start() {
        refresh()
        startIdleTimer()
    }

    func refresh() {
        // 热键对齐（启动/开关拨动/改键时调，ClipboardManager.refresh 同款模式）
        HotKeyCenter.shared.sync(id: HotKeyCenter.ID.voice,
                                 enabled: cfg.voiceOn,
                                 want: cfg.voiceHotKey ?? .optV) {
            VoiceEngine.shared.hotKeyFired()
        }
        // 总开关联动：关掉即释放模型+停止录音
        if !cfg.voiceOn {
            stopRecording(discard: true)
            releaseModel()
        }
    }

    /// 统一错误出口：记 lastError + 弹错误卡（不弹的话按了 ⌥V 没反应，用户以为坏了）
    private func fail(_ msg: String) {
        lastError = msg
        VoiceCardController.shared.showError(msg)
    }

    /// 热键入口（toggle）：开始录音 / 结束并识别
    func hotKeyFired() {
        guard cfg.voiceOn else { return }
        switch phase {
        case .recording:
            finishRecording(keyCode: -1)   // ⌥V 结束：非回车，不自动发送
        case .transcribing:
            break   // 识别中忽略（很快，0.1s 级）
        default:
            beginRecording()
        }
    }

    // MARK: 录音

    private func beginRecording() {
        lastError = nil
        guard resolveModelPaths() != nil else { return }   // 没下载模型：报错，不起录音
        recordingFrontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
        sentenceStartIndex = 0
        vadSpeaking = false
        vadSilenceSince = nil
        pendingSegments = 0
        pendingAutoSend = false
        droppedClipText = ""
        sentencesSent = 0
        injectedChars = 0
        cardSegsFixed = []
        cardSegsPunct = []
        calibRMS = []
        calibUntil = Date().addingTimeInterval(0.3)   // 前 0.3s 只采背景噪声不判句
        ambientRMS = 0.004
        vadLoggedReady = false
        guard let device = AVCaptureDevice.default(for: .audio) else {
            fail("没有可用麦克风")
            return
        }
        _ = device
        let engine = AVAudioEngine()
        let input = engine.inputNode
        // 麦克风选择（2026-11-16）：跟随系统=显式设当前默认；指定设备拔出自动回退。
        // 必须在取 outputFormat 之前设——不同设备格式不同。
        let micName = MicDeviceManager.apply(to: input, preferredUID: cfg.voiceMicUID)
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else {
            fail("麦克风格式异常")
            return
        }
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                         channels: 1, interleaved: false),
              let conv = AVAudioConverter(from: inFormat, to: target) else {
            fail("音频格式转换初始化失败")
            return
        }
        converter = conv
        samples = []
        // 采 native 格式，tap 回调里转 16k 单声道（native buffer 声道数不定）
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.appendConverted(buffer)
        }
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            fail("麦克风启动失败：\(error.localizedDescription)")
            return
        }
        audioEngine = engine
        phase = .recording
        lastUsedAt = Date()
        beginModelLoad()   // 录音已起，模型背后加载（已在内存则 no-op）；说话期间就绪
        VoiceLog.log("录音开始 mode=\(cfg.voiceInputModeRaw) mic=\(micName) pid=\(recordingFrontPid ?? -1)")
        // 底部胶囊 HUD：红点计时 + 「说完了」「不识别」（按钮回调不抢前台焦点）
        VoiceHUDController.shared.showRecording(
            onFinish: { [weak self] code in self?.finishRecording(keyCode: code) },
            onCancel: { [weak self] in self?.stopRecording(discard: true) })
        NSLog("[shunshou] 语音录音开始（in=%@Hz ch=%d）", String(inFormat.sampleRate), inFormat.channelCount)
    }

    private func appendConverted(_ buffer: AVAudioPCMBuffer) {
        guard let conv = converter else { return }
        let target = conv.outputFormat
        // 输出容量按采样率比放大 + 余量
        let ratio = 16000.0 / max(buffer.format.sampleRate, 1)
        let cap = AVAudioFrameCount(Double(buffer.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: cap) else { return }
        var err: NSError?
        var fed = false
        let status = conv.convert(to: out, error: &err) { _, outStatus in
            if fed { outStatus.pointee = .noDataNow; return nil }
            fed = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard err == nil, status != .error else { return }
        if let ch = out.floatChannelData?[0], out.frameLength > 0 {
            let arr = Array(UnsafeBufferPointer(start: ch, count: Int(out.frameLength)))
            Task { @MainActor in
                self.samples.append(contentsOf: arr)
                self.analyzeVAD()
            }
        }
    }

    // MARK: VAD 分句（直打流式）：静音 0.7s 切一句立刻识别注入；超 20s 强切防内存积压

    /// 把当前累积的一段送识别（切句统一出口）
    private func flushSentence() {
        let len = samples.count - sentenceStartIndex
        if len > 6400 {   // >0.4s 才出句
            let sentence = Array(samples[sentenceStartIndex...])
            enqueueSentence(sentence)
        }
        // 已消费前缀立即清掉——不清的话超长录音内存一直涨（Flow 式"越用越差"隐患，2026-11-15 防线）
        samples.removeFirst(samples.count - sentenceStartIndex)
        sentenceStartIndex = 0
    }

    private func analyzeVAD() {
        // direct=切句即注入；card=切句收集拼接（说完秒出卡，2026-11-16）。
        // 20s 强切两模式都必须跑（内存防线——card 整段 92.8s 曾积压 148 万样本）。
        guard cfg.voiceInputModeRaw == "direct" || cfg.voiceInputModeRaw == "card",
              phase == .recording else { return }
        let tailN = min(480, samples.count)
        guard tailN >= 240 else { return }
        let tail = samples.suffix(tailN)
        let rms = sqrt(tail.reduce(0) { $0 + Double($1 * $1) } / Double(tailN))
        // 20s 无条件强切（放在最前，不依赖 VAD 状态——就算 VAD 全聋也不能让内存一直涨）
        if samples.count - sentenceStartIndex > 320_000 { flushSentence() }
        let now = Date()
        // 校准窗：只采「明显是背景」的样本（rms<0.02）。翻车实录（2026-11-15）：用户按下
        // ⌥V 立刻开口，0.3s 窗被语音污染 → 阈值=说话音量×2.5 → 之后说话永远判"无声"
        // → 30s 录音零切句。所以：可疑语音不采背景；窗口到期就按兜底阈值进入工作态。
        if now < calibUntil, calibRMS.count < 8 {
            if rms < 0.02 {
                calibRMS.append(rms)
                if calibRMS.count >= 5 {
                    ambientRMS = max(0.003, calibRMS.reduce(0, +) / Double(calibRMS.count) * 2.5)
                }
            }
            return
        }
        let threshold = max(0.01, ambientRMS)
        if !vadLoggedReady {
            vadLoggedReady = true
            VoiceLog.log("VAD 就绪 mode=%@ threshold=%.4f ambient=%.4f", cfg.voiceInputModeRaw, threshold, ambientRMS)
        }
        if rms > threshold {
            if !vadSpeaking { VoiceLog.log("VAD 有声 rms=%.4f", rms) }
            vadSpeaking = true
            vadSilenceSince = nil
            return
        }
        guard vadSpeaking else { return }
        if vadSilenceSince == nil { vadSilenceSince = now }
        let silent = now.timeIntervalSince(vadSilenceSince!) > 0.7
        if silent {
            flushSentence()
            vadSpeaking = false
            vadSilenceSince = nil
        }
    }

    /// 一句送后台串行队列识别+标点，回主线程过词表、注入
    private func enqueueSentence(_ audio: [Float]) {
        pendingSegments += 1
        sentencesSent += 1
        asrQueue.async { [weak self] in
            guard let self else { return }
            // 模型可能在后台加载中：在 gate 上等就绪（录音已开始，加载通常 1~3s 内完成）；
            // 已常驻则 gate 无人 signal，必须先查 loaded 再等，否则白等超时
            if !self.recognizer.loaded { _ = self.modelGate.wait(timeout: .now() + 20) }
            guard self.recognizer.loaded else {
                Task { @MainActor in self.segmentDone(raw: "", punct: "", fixed: "", ms: 0) }
                return
            }
            let t0 = Date()
            let raw = self.recognizer.transcribe(samples: audio) ?? ""
            let punct = raw.isEmpty ? "" : self.recognizer.punctuate(raw)
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            Task { @MainActor in
                self.segmentDone(raw: raw, punct: punct, fixed: VocabStore.shared.apply(punct), ms: ms)
            }
        }
    }

    @MainActor
    private func segmentDone(raw: String, punct: String, fixed: String, ms: Int) {
        pendingSegments -= 1
        defer { finishIfDrained() }
        guard phase == .recording || phase == .transcribing else { return }   // 已取消/关闭：不收集不注入
        guard cfg.voiceInputModeRaw == "direct" else {
            // 训练模式：句子收集（asrQueue 串行=按说话顺序到达），说完在 finishIfDrained 拼卡
            if !fixed.isEmpty {
                cardSegsFixed.append(fixed)
                cardSegsPunct.append(punct)
                VoiceLog.log("段识别 %dms %d字（card 已收 %d句）", ms, raw.count, cardSegsFixed.count)
            }
            return
        }
        guard !fixed.isEmpty else { return }
        VoiceLog.log("段识别 %dms %d字", ms, raw.count)
        let cur = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let target = recordingFrontPid, cur == target else {
            // 丢段必须真进剪贴板（2026-11-21 修：之前只弹卡不写剪贴板，文案是空头支票）；
            // 多段按说话顺序累积，每段都刷一次剪贴板
            droppedClipText += fixed
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(droppedClipText, forType: .string)
            if lastError?.contains("切换") != true {   // 连续段只弹一次
                fail("说话后切换了应用，怕打错地方没打——文本已放剪贴板（⌘V）")
            }
            return
        }
        if let err = TextInserter.insert(fixed) {
            VoiceLog.log("段注入失败：%@", err)
            fail(err); return
        }
        injectedChars += fixed.count
        VoiceLog.log("段注入 %d字 累计%d", fixed.count, injectedChars)
        VoiceHUDController.shared.updateInjected(injectedChars)
    }

    /// 结束后等所有在途段出完，才收 HUD、回常驻态；若回车结束+自动发送开着 → 补发回车
    private func finishIfDrained() {
        guard phase == .transcribing, pendingSegments <= 0 else { return }
        phase = modelLoaded ? .loaded : .idle
        VoiceHUDController.shared.close()
        if cfg.voiceInputModeRaw == "card" {
            // 训练模式流式收尾：拼接出一张卡（对外形态不变，2026-11-16）
            let fixedJoined = cardSegsFixed.joined()
            let punctJoined = cardSegsPunct.joined()
            cardSegsFixed = []
            cardSegsPunct = []
            guard !fixedJoined.isEmpty else {
                VoiceLog.log("卡片空：没识别出内容")
                if sentencesSent > 0 {   // 说了话却零出字：给个说法（2026-11-21 修静默）
                    fail("说了话但没识别出内容——可能没听清，再试一次")
                }
                return
            }
            VoiceLog.log("卡片就绪 %d字", fixedJoined.count)
            // original 传带标点版：diff 基准必须和卡片文本同源（见 transcribeAndShow 注释）
            VoiceCardController.shared.show(original: punctJoined, fixed: fixedJoined) { [weak self] text in
                self?.sendFromCard(text)
            }
            return
        }
        guard pendingAutoSend, injectedChars > 0 else {
            // 直打零出字：真说了话（送过识别）才提示——纯误触不开口不弹卡打扰（2026-11-21 修）
            if sentencesSent > 0, injectedChars == 0 {
                fail("说了话但没出字——可能没听清或模型没就绪，再试一次")
            }
            return
        }
        pendingAutoSend = false
        // 前台还是说话时的 app 才发（切走了绝不代按回车——会把别的东西发出去）
        let cur = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let target = recordingFrontPid, cur == target else {
            VoiceLog.log("自动发送取消：前台已切换")
            return
        }
        VoiceLog.log("回车结束→自动发送（%d字）", injectedChars)
        TextInserter.pressReturn()
    }

    /// 训练卡片「没改字按回车」直接发送：与直打同款的注入+按需回车（2026-11-16）。
    /// 误杀修复（2026-11-21，日志实锤 2 次「卡片回车发送取消：前台已切换」）：卡片弹出时
    /// NSApp.activate 把顺手带到前台，关卡后系统**异步**切回原 app——立刻查前台多半还是
    /// 顺手自己，被守卫误判取消。修法：前台=顺手自己 → 等它切回（100ms 步进最多 2s）；
    /// 等待中切成别的 app → 真切走了，才取消。
    private func sendFromCard(_ text: String) {
        trySendFromCard(text, remaining: 20)
    }

    private func trySendFromCard(_ text: String, remaining: Int) {
        let cur = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // 前台是说话时的 app：正常注入（切走了宁可不打，同直打保险）
        if let target = recordingFrontPid, cur == target {
            if let err = TextInserter.insert(text) {
                VoiceLog.log("卡片回车发送失败：%@", err)
                return
            }
            if cfg.voiceAutoSendRaw { TextInserter.pressReturn() }
            VoiceLog.log("卡片回车直接发送（%d字）", text.count)
            return
        }
        // 还是顺手自己：系统还没把前台切回去，等下一拍（不是用户切走）
        if cur == ProcessInfo.processInfo.processIdentifier {
            guard remaining > 0 else {
                VoiceLog.log("卡片回车发送取消：前台迟迟没切回")
                return
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                self.trySendFromCard(text, remaining: remaining - 1)
            }
            return
        }
        VoiceLog.log("卡片回车发送取消：前台已切换")
    }

    /// keyCode：回车=36 / 小键盘回车=76；-1=⌥V、「说完了」按钮等非键盘结束（不自动发送）
    private func finishRecording(keyCode: Int32) {
        guard let engine = audioEngine else { phase = .idle; return }
        pendingAutoSend = (keyCode == 36 || keyCode == 76)
            && cfg.voiceAutoSendRaw && cfg.voiceInputModeRaw == "direct"
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        audioEngine = nil
        converter = nil
        phase = .transcribing
        lastUsedAt = Date()
        if cfg.voiceInputModeRaw == "direct" {
            // 直打流式：剩余尾巴作为最后一段（前面各段说话中已出字）
            let rest = Array(samples[sentenceStartIndex...])
            samples = []
            VoiceHUDController.shared.showTranscribing()
            VoiceLog.log("录音结束 直打 尾巴=\(rest.count)样本 在途=\(pendingSegments)")
            if rest.count > 4000 {
                enqueueSentence(rest)
            } else {
                finishIfDrained()
            }
            return
        }
        // 训练模式：流式切句已在途，尾巴补送；一句都没切到（超短录音）兜底走整段
        VoiceHUDController.shared.showTranscribing()
        VoiceLog.log("录音结束 训练 %.1fs %d样本 在途=%d 已收=%d句",
                     Double(samples.count) / 16000, samples.count, pendingSegments, cardSegsFixed.count)
        if pendingSegments == 0, cardSegsFixed.isEmpty {
            let audio = samples
            samples = []
            transcribeAndShow(audio: audio)
        } else {
            flushSentence()          // 尾巴入队（<0.4s 则不入队）
            finishIfDrained()        // 入队了等它；没入队直接拼卡收尾
        }
    }

    private func stopRecording(discard: Bool) {
        VoiceHUDController.shared.close()
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            audioEngine = nil
            converter = nil
        }
        samples = []
        if discard { phase = modelLoaded ? .loaded : .idle }
    }

    // MARK: 识别管线（识别 → 标点 → 词表 → 卡片）

    private func transcribeAndShow(audio: [Float]) {
        guard resolveModelPaths() != nil else { phase = modelLoaded ? .loaded : .idle; return }
        beginModelLoad()   // 后台加载（常驻时 no-op）；识别线程在 gate 上等它
        guard audio.count > 8000 else {   // <0.5s：太短，丢弃（Cadenza 同款下限）
            phase = modelLoaded ? .loaded : .idle
            VoiceHUDController.shared.close()
            fail("太短了（不足半秒），没出字")
            return
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if !self.recognizer.loaded { _ = self.modelGate.wait(timeout: .now() + 20) }
            guard self.recognizer.loaded else {
                Task { @MainActor in
                    VoiceHUDController.shared.close()
                    self.fail("语音模型没准备好（加载失败或太慢）")
                }
                return
            }
            let t0 = Date()
            let raw = self.recognizer.transcribe(samples: audio)
            // 标点推理也留在后台（62MB int8 短句也要上百 ms，别占主线程）；
            // 词表替换走 NSSpellChecker，主线程限定 → 留在下方 MainActor 里
            let punctuated: String? = {
                guard let raw, !raw.isEmpty else { return nil }
                return self.recognizer.punctuate(raw)
            }()
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            Task { @MainActor in
                self.phase = self.modelLoaded ? .loaded : .idle
                VoiceHUDController.shared.close()   // 识别完/失败都收掉「识别中…」
                guard let raw, !raw.isEmpty else {
                    self.fail("没听清，再试一次")
                    return
                }
                self.lastLatencyMs = ms
                VoiceLog.log("整段识别 %dms %d字（card 兜底）", ms, (punctuated ?? raw).count)
                let fixed = VocabStore.shared.apply(punctuated ?? raw)
                NSLog("[shunshou] 语音识别 %dms：「%@」→「%@」", ms, raw, fixed)
                if self.cfg.voiceInputModeRaw == "direct" {
                    // 直打模式：前台还是说话时的 app 才打（切走了=会打错地方，宁可不打）
                    let cur = NSWorkspace.shared.frontmostApplication?.processIdentifier
                    if let target = self.recordingFrontPid, cur == target {
                        if let err = TextInserter.insert(fixed) { self.fail(err) }
                    } else {
                        // 文案承诺了剪贴板就得真写（2026-11-21 修「空头支票」）
                        self.droppedClipText += fixed
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.setString(self.droppedClipText, forType: .string)
                        self.fail("说话后切换了应用，怕打错地方没打——文本已放剪贴板（⌘V）")
                    }
                } else {
                    // 训练模式：出可编辑卡片（改词养词表 + 复制）
                    // original 传带标点版（=卡片初始文本的前身）：diff 基准必须和用户
                    // 看到的文本同源——传 raw（无标点）会剥错段，单处改动也养出脏词条
                    // 没改字按回车=直接发送（2026-11-16）：onSend 走直打同款注入
                    VoiceCardController.shared.show(original: punctuated ?? raw, fixed: fixed) { [weak self] text in
                        self?.sendFromCard(text)
                    }
                }
            }
        }
    }

    // MARK: 模型加载 / 释放（懒加载 + 后台就绪 + 空闲释放）

    private var modelLoaded: Bool { recognizer.loaded }

    /// 解析当前档位的模型路径；缺文件时报错并返回 nil（设置里选了精准但没下载等）
    private func resolveModelPaths() -> (asr: String, tokens: String, kind: VoiceRecognizer.ModelKind)? {
        let firered = ConfigStore.shared.voiceRecognizerKindRaw == "firered"
        let kind: VoiceRecognizer.ModelKind = firered ? .fireRedCtc : .senseVoice
        guard let asr = firered ? ModelDownloader.fireRedModelPath : ModelDownloader.senseVoiceModelPath,
              let tokens = firered ? ModelDownloader.fireRedTokensPath : ModelDownloader.tokensPath else {
            fail(firered ? "精准模型还没下载：设置 → 语音输入 → 下载模型" : "模型还没下载：设置 → 语音输入 → 下载模型")
            return nil
        }
        return (asr, tokens, kind)
    }

    /// 后台起模型加载（幂等）：录音/训练流程先走，模型在背后就绪。
    /// 中途 release/切模型会让 loadGeneration 前进，在途旧加载完成即作废卸载。
    private func beginModelLoad() {
        guard !modelLoaded, !loadInFlight else { return }
        guard let paths = resolveModelPaths() else { return }
        // 排干陈旧门闩令牌（2026-11-21 修）：上次 load 完成时若无等待者，信号残留——
        // 下个会话第一句 wait() 被旧令牌**立刻放行**，此刻新 load 未完 → loaded=false
        // → 首句被静默丢弃（极速档载入 ~0.5s 快于首句成形 ~1.1s 没炸过；精准档载入
        // 数秒必踩）。timeout=.now() 无令牌立即返回，不阻塞主线程。
        while modelGate.wait(timeout: .now()) == .success {}
        loadInFlight = true
        loadGeneration += 1
        let gen = loadGeneration
        if phase != .recording { phase = .loading }
        let t0 = Date()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                try self?.recognizer.load(asrModel: paths.asr, tokens: paths.tokens,
                                          punctModel: ModelDownloader.punctModelPath, kind: paths.kind)
            } catch {
                self?.modelGate.signal()
                Task { @MainActor in self?.loadFailed(gen, error: error) }
                return
            }
            self?.modelGate.signal()
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            Task { @MainActor in self?.loadReady(gen, ms: ms, kind: paths.kind) }
        }
    }

    @MainActor
    private func loadReady(_ gen: Int, ms: Int, kind: VoiceRecognizer.ModelKind) {
        loadInFlight = false
        guard gen == loadGeneration else {
            recognizer.release()   // 过期加载（中途释放/切过模型）：刚建好的引擎直接卸，不占内存
            NSLog("[shunshou] 丢弃过期后台加载（gen=\(gen)）")
            return
        }
        lastUsedAt = Date()
        if phase == .loading { phase = .loaded }
        VoiceLog.log("模型后台就绪 %@ %dms", kind == .fireRedCtc ? "firered" : "sensevoice", ms)
    }

    @MainActor
    private func loadFailed(_ gen: Int, error: Error) {
        loadInFlight = false
        guard gen == loadGeneration else { return }
        if phase == .recording { stopRecording(discard: true) }   // 录音已起而模型废了：收场
        phase = .idle
        fail(error.localizedDescription)
    }

    func releaseModel() {
        loadGeneration += 1   // 在途后台加载作废：完成后发现代数不符会自行卸载
        loadInFlight = false
        guard modelLoaded else { return }
        let idleMin = max(0, Date().timeIntervalSince(lastUsedAt) / 60)
        recognizer.release()
        phase = .idle
        VoiceLog.log("模型已释放 %@ 空闲%.0f分钟", ConfigStore.shared.voiceRecognizerKindRaw, idleMin)
        NSLog("[shunshou] 语音模型已释放（内存归还）")
    }

    /// 设置页改释放策略后调：重置计时器并按新策略检查
    func applyReleasePolicy() {
        startIdleTimer()
        checkIdle()
    }

    /// 删除模型文件后调：当前启用的模型不在盘上则释放引擎实例
    func modelAvailabilityChanged() {
        if ConfigStore.shared.voiceRecognizerKindRaw == "firered" {
            if ModelDownloader.fireRedModelPath == nil { releaseModel() }
        } else if ModelDownloader.senseVoiceModelPath == nil {
            releaseModel()
        }
    }

    private func startIdleTimer() {
        idleTimer?.invalidate()
        idleTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIdle() }
        }
    }

    private func checkIdle() {
        let minutes = cfg.voiceReleaseMinutes
        guard minutes > 0, phase != .recording, phase != .transcribing, phase != .loading,
              !loadInFlight else { return }   // 后台加载中不释放（刚触发，lastUsedAt 也新鲜）
        let idle = Date().timeIntervalSince(lastUsedAt)
        if idle > Double(minutes) * 60 { releaseModel() }
    }
}
