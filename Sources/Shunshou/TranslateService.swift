import Foundation
import CryptoKit
import SwiftUI

// 翻译渠道层（v23）：统一语言对抽象 + 三家 HTTP 渠道（百度 MD5 / 腾讯 TC3 / 火山 V4 签名）。
// 产品红线不变：默认系统翻译零依赖零 key（Apple Translation 框架，语言包系统自动下载）；
// 自定义接口一律用户自填免费 key，绝不内置网关/私设服务——
// 调研佐证（2026-11-15）：Bob 官方 FAQ 承认内置试用服务已因成本停用、主服务同样要用户自申密钥。
//
// 渠道做成 enum 可扩展：新渠道=加 case + 凭据字段 + translate 分发分支 + tutorialSteps。

// ── 语言对抽象：一套显示名，四家各自的语言代码映射 ──
// 百度特殊：日语=jp、韩语=kor、法语=fra、西语=spa（不是 ISO 639-1）
struct TranslateLanguage: Identifiable, Hashable {
    let id: String          // 统一代码（本机内部用，OCR 浮窗存偏好也用它）
    let label: String       // UI 显示
    let apple: String       // Apple Translation 框架 identifier
    let baidu: String       // 百度开放平台语言代码
    let tencent: String     // 腾讯云 TMT 语言代码
    let volc: String        // 火山引擎语言代码

    static let zh = TranslateLanguage(id: "zh", label: "中文", apple: "zh-Hans", baidu: "zh", tencent: "zh", volc: "zh")
    static let en = TranslateLanguage(id: "en", label: "英文", apple: "en", baidu: "en", tencent: "en", volc: "en")
    static let ja = TranslateLanguage(id: "ja", label: "日语", apple: "ja", baidu: "jp", tencent: "ja", volc: "ja")
    static let ko = TranslateLanguage(id: "ko", label: "韩语", apple: "ko", baidu: "kor", tencent: "ko", volc: "ko")
    static let fr = TranslateLanguage(id: "fr", label: "法语", apple: "fr", baidu: "fra", tencent: "fr", volc: "fr")
    static let de = TranslateLanguage(id: "de", label: "德语", apple: "de", baidu: "de", tencent: "de", volc: "de")
    static let es = TranslateLanguage(id: "es", label: "西语", apple: "es", baidu: "spa", tencent: "es", volc: "es")
    static let ru = TranslateLanguage(id: "ru", label: "俄语", apple: "ru", baidu: "ru", tencent: "ru", volc: "ru")

    static let all: [TranslateLanguage] = [.zh, .en, .ja, .ko, .fr, .de, .es, .ru]
    /// 语言包列表目标侧（中文固定是源侧，不含 zh；设置页语言包列表用）
    static let targets: [TranslateLanguage] = [.en, .ja, .ko, .fr, .de, .es, .ru]
    /// OCR 翻译浮窗目标语言下拉：含中文（英译中反向翻译是高频场景，放最前）
    static let ocrTargets: [TranslateLanguage] = [.zh, .en, .ja, .ko, .fr, .de, .es, .ru]

    static func byID(_ id: String) -> TranslateLanguage? { all.first { $0.id == id } }

    /// 轻量语言检测（按 Unicode 区块）：假名→日、谚文→韩、西里尔→俄、汉字→中、其余→英。
    /// 法/德/西拉丁文本会归到英文（⇄ 按钮可手动指定），够用不过度设计。
    static func detect(_ s: String) -> TranslateLanguage {
        for ch in s.unicodeScalars {
            switch ch.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF: return .ja   // 平/片假名
            case 0xAC00...0xD7A3: return .ko                     // 谚文音节
            case 0x0400...0x04FF: return .ru                     // 西里尔
            default: break
            }
        }
        for ch in s.unicodeScalars where (0x4E00...0x9FFF).contains(ch.value) { return .zh }
        return .en
    }
}

enum TranslateEngine: String, Codable, CaseIterable, Identifiable {
    case system
    case baidu
    case tencent
    case volc
    case zhipu

    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "系统翻译"
        case .baidu: return "百度翻译"
        case .tencent: return "腾讯翻译"
        case .volc: return "火山翻译"
        case .zhipu: return "智谱翻译"
        }
    }
    /// 浮窗渠道徽章短名（多渠道并列展示用）
    var badge: String {
        switch self {
        case .system: return "系统"
        case .baidu: return "百度"
        case .tencent: return "腾讯"
        case .volc: return "火山"
        case .zhipu: return "智谱"
        }
    }
    /// 浮窗渠道徽章色（深底卡片上的明亮变体）
    var badgeColor: Color {
        switch self {
        case .system: return Color(red: 0.35, green: 0.65, blue: 1.0)
        case .baidu: return Color(red: 1.0, green: 0.62, blue: 0.30)
        case .tencent: return Color(red: 0.30, green: 0.85, blue: 0.75)
        case .volc: return Color(red: 0.72, green: 0.55, blue: 1.0)
        case .zhipu: return Color(red: 0.40, green: 0.90, blue: 0.80)
        }
    }
    /// 免费额度卖点（设置页服务行显示）
    var quotaNote: String {
        switch self {
        case .system: return "零配置 · 离线可用"
        case .baidu: return "免费 5 万字符/月 · 认证升 100 万/月"
        case .tencent: return "免费 500 万字符/月"
        case .volc: return "免费 200 万字符/月"
        case .zhipu: return "glm-4-flash 免费模型"
        }
    }
    var isAvailable: Bool { true }   // v23：五渠道全部可用
    /// 官网/控制台入口（教程引导窗里「打开官网」用）
    var tutorialURL: URL? {
        switch self {
        case .system: return nil
        case .baidu: return URL(string: "https://fanyi-api.baidu.com/")
        case .tencent: return URL(string: "https://console.cloud.tencent.com/tmt")
        case .volc: return URL(string: "https://console.volcengine.com/translate")
        case .zhipu: return URL(string: "https://open.bigmodel.cn/")
        }
    }
    var note: String {
        switch self {
        case .system:
            return "零配置 · 离线可用 · 语言包在设置页按需下载"
        case .baidu:
            return "百度翻译开放平台 · 标准版免费 5 万字符/月，完成个人认证免费升高级版（100 万/月）"
        case .tencent:
            return "腾讯云机器翻译 · 每月免费发放 500 万字符资源包，后付费默认关闭不担心扣费"
        case .volc:
            return "火山引擎翻译 · 每月 200 万字符免费额度"
        case .zhipu:
            return "智谱 AI 开放平台 · glm-4-flash 模型免费，注册后在 API Keys 页创建密钥"
        }
    }
    /// 凭据是否已配置（设置页提示 + 翻译前检查）。单一真源=provider.missingCredential（阶段3#14 后=Keychain）
    var credentialsConfigured: Bool {
        switch self {
        case .system: return true
        default: return TranslateService.provider(for: self)?.missingCredential == nil
        }
    }
}

// ── 应用内分步教程（替代裸网页：注册→实名→开通→拿密钥，直达链接每步一个）──
// 借 Bob 经验：截图会过期但步骤不会，所以每步只写关键动作+直达 URL，不贴截图。
struct TutorialStep: Identifiable {
    let title: String
    let detail: String
    let url: URL?
    var id: String { title }
}

extension TranslateEngine {
    var tutorialSteps: [TutorialStep] {
        switch self {
        case .system:
            return []
        case .baidu:
            return [
                TutorialStep(title: "注册并登录开放平台",
                             detail: "打开百度翻译开放平台，用百度账号登录（没有就现注册），身份选「个人」。",
                             url: URL(string: "https://fanyi-api.baidu.com/")),
                TutorialStep(title: "完成个人实名认证",
                             detail: "控制台 → 个人主页 → 实名认证。认证后免费额度从 5 万字符/月升到 100 万字符/月，必做。",
                             url: URL(string: "https://fanyi-api.baidu.com/usercenter/profile")),
                TutorialStep(title: "开通通用文本翻译",
                             detail: "管理控制台 → 翻译服务 → 通用文本翻译 → 点击开通（标准版免费，选它就行）。",
                             url: URL(string: "https://fanyi-api.baidu.com/manage/overview")),
                TutorialStep(title: "复制 APP ID 和密钥",
                             detail: "开发者信息页里能看到「APP ID」和「密钥」两串字符，原样填到顺手设置里。",
                             url: URL(string: "https://fanyi-api.baidu.com/manage/token")),
            ]
        case .tencent:
            return [
                TutorialStep(title: "注册腾讯云账号并实名",
                             detail: "打开腾讯云控制台，微信扫码注册最快。个人实名认证即可，免费额度不需要企业认证。",
                             url: URL(string: "https://console.cloud.tencent.com/")),
                TutorialStep(title: "开通机器翻译服务",
                             detail: "进入机器翻译控制台，点击「开通」。后付费模式默认不自动扣费，每月免费发 500 万字符。",
                             url: URL(string: "https://console.cloud.tencent.com/tmt")),
                TutorialStep(title: "新建 API 密钥",
                             detail: "访问管理 → API 密钥管理 → 新建密钥。会生成 SecretId 和 SecretKey 两串字符。",
                             url: URL(string: "https://console.cloud.tencent.com/cam/capi")),
                TutorialStep(title: "填进顺手",
                             detail: "把 SecretId 和 SecretKey 分别填到下方两个输入框，勾选启用即可翻译。",
                             url: nil),
            ]
        case .volc:
            return [
                TutorialStep(title: "注册火山引擎账号并实名",
                             detail: "打开火山引擎控制台注册（手机号即可），完成个人实名认证。",
                             url: URL(string: "https://console.volcengine.com/")),
                TutorialStep(title: "开通机器翻译服务",
                             detail: "控制台搜索「机器翻译」进入并开通，每月 200 万字符免费额度自动生效。",
                             url: URL(string: "https://console.volcengine.com/translate")),
                TutorialStep(title: "新建 API 访问密钥",
                             detail: "访问控制 IAM → API 访问密钥 → 新建。会生成 AccessKey ID 和 Secret AccessKey。",
                             url: URL(string: "https://console.volcengine.com/iam/keymanage/")),
                TutorialStep(title: "填进顺手",
                             detail: "把 AccessKey ID 和 Secret AccessKey 分别填到下方两个输入框。",
                             url: nil),
            ]
        case .zhipu:
            return [
                TutorialStep(title: "注册智谱开放平台",
                             detail: "打开智谱 AI 开放平台，手机号注册/登录即可，无需企业认证。",
                             url: URL(string: "https://open.bigmodel.cn/")),
                TutorialStep(title: "创建 API Key",
                             detail: "控制台 → API Keys → 新建 API Key 并复制。glm-4-flash 模型免费，不产生费用。",
                             url: URL(string: "https://open.bigmodel.cn/usercenter/apikeys")),
                TutorialStep(title: "填进顺手",
                             detail: "把 API Key 粘贴到下方输入框，勾选启用即可翻译。",
                             url: nil),
            ]
        }
    }
}

// ── 签名工具（CryptoKit）──
private enum Sig {
    static func sha256Hex(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    static func hmacSHA256(key: Data, data: Data) -> Data {
        let code = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key))
        return Data(code)   // HashedAuthenticationCode → Data（Collection of UInt8）
    }
    static func hex(_ d: Data) -> String {
        d.map { String(format: "%02x", $0) }.joined()
    }
}

// ── 渠道协议（阶段5）：一家渠道 = 一个 provider ──
// 外壳统一（凭据短路 / 30s 超时 / 错误日志 / 拆行填充），签名各家保留——
// MD5 GET / TC3 POST / V4 POST / Bearer POST 形态各异，合并反而添乱。
private struct TranslateAPIError: Error { let detail: String }

protocol TranslationProvider {
    var engine: TranslateEngine { get }
    /// 凭据缺失描述（nil = 齐，可发请求）
    var missingCredential: String? { get }
    /// 构造签名请求并解码 → 逐行译文；抛错由外壳统一记日志
    func request(_ lines: [String], from: TranslateLanguage, to: TranslateLanguage) async throws -> [String?]
}

extension TranslationProvider {
    func translate(_ lines: [String], from: TranslateLanguage, to: TranslateLanguage) async -> [String?] {
        if let miss = missingCredential {
            NSLog("[shunshou] \(engine.label)渠道未配置：\(miss)")
            return lines.map { _ in nil }
        }
        do {
            return try await request(lines, from: from, to: to)
        } catch {
            NSLog("[shunshou] \(engine.label)失败: \(error)")
            return lines.map { _ in nil }
        }
    }
    /// 30s 超时下限兜底（阶段3#6 红线：无超时 = 网络黑洞无限等）
    func http(_ req: URLRequest) async throws -> Data {
        var r = req
        if r.timeoutInterval > 30 { r.timeoutInterval = 30 }
        let (data, _) = try await URLSession.shared.data(for: r)
        return data
    }
    /// 整段译文按 \n 拆回 count 行（不足补 nil，超出丢弃）
    func splitLines(_ full: String, count: Int, skipEmpty: Bool = false) -> [String?] {
        var out = Array(repeating: String?.none, count: count)
        for (i, p) in full.components(separatedBy: "\n").enumerated() where i < out.count {
            out[i] = (skipEmpty && p.isEmpty) ? nil : p
        }
        return out
    }
}

// ── HTTP 渠道路由（system 渠道走 SwiftUI translationTask，不经这里）──
enum TranslateService {
    private static let providers: [TranslateEngine: TranslationProvider] = [
        .baidu: BaiduProvider(), .tencent: TencentProvider(),
        .volc: VolcProvider(), .zhipu: ZhipuProvider(),
    ]
    static func provider(for engine: TranslateEngine) -> TranslationProvider? { providers[engine] }

    static func translate(lines: [String], from: TranslateLanguage, to: TranslateLanguage,
                          engine: TranslateEngine) async -> [String?] {
        guard let p = providers[engine] else { return lines.map { _ in nil } }
        return await p.translate(lines, from: from, to: to)
    }
}

// ── 百度翻译：GET + appid + salt + sign（MD5(appid+q+salt+密钥)）──
// 多行原文用 \n 合并一次请求（trans_result 返回数组按行拆回），省 QPS 也省调用次数。
struct BaiduProvider: TranslationProvider {
    let engine = TranslateEngine.baidu
    var missingCredential: String? {
        let c = ConfigStore.shared
        if c.baiduAppID.isEmpty { return "appid" }
        if c.baiduKey.isEmpty { return "key" }
        return nil
    }
    func request(_ lines: [String], from: TranslateLanguage, to: TranslateLanguage) async throws -> [String?] {
        let cfg = ConfigStore.shared
        let joined = lines.joined(separator: "\n")
        let salt = String(Int(Date().timeIntervalSince1970))
        let md5sign = md5(cfg.baiduAppID + joined + salt + cfg.baiduKey)
        var comps = URLComponents(string: "https://fanyi-api.baidu.com/api/trans/vip/translate")!
        comps.queryItems = [
            .init(name: "q", value: joined),
            .init(name: "from", value: from.baidu),
            .init(name: "to", value: to.baidu),
            .init(name: "appid", value: cfg.baiduAppID),
            .init(name: "salt", value: salt),
            .init(name: "sign", value: md5sign),
        ]
        guard let url = comps.url else { throw TranslateAPIError(detail: "URL 构造失败") }
        let data = try await http(URLRequest(url: url))
        let resp = try JSONDecoder().decode(BaiduResponse.self, from: data)
        if let code = resp.error_code {
            throw TranslateAPIError(detail: "code=\(code) msg=\(resp.error_msg ?? "")")
        }
        var out = Array(repeating: String?.none, count: lines.count)
        for (i, item) in (resp.trans_result ?? []).enumerated() where i < out.count { out[i] = item.dst }
        return out
    }

    private func md5(_ s: String) -> String {
        Insecure.MD5.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

private struct BaiduResponse: Decodable {
    let error_code: String?
    let error_msg: String?
    let trans_result: [Item]?
    struct Item: Decodable { let src: String; let dst: String }
}

// ── 腾讯云机器翻译 TMT：TC3-HMAC-SHA256 签名（POST JSON → tmt.tencentcloudapi.com）──
// TextTranslate / Version 2018-03-21；密钥=SecretId+SecretKey；多行 \n 合并一次请求按行拆回。
struct TencentProvider: TranslationProvider {
    let engine = TranslateEngine.tencent
    var missingCredential: String? {
        let c = ConfigStore.shared
        if c.tencentSecretId.isEmpty { return "SecretId" }
        if c.tencentSecretKey.isEmpty { return "SecretKey" }
        return nil
    }
    func request(_ lines: [String], from: TranslateLanguage, to: TranslateLanguage) async throws -> [String?] {
        let cfg = ConfigStore.shared
        let host = "tmt.tencentcloudapi.com"
        let service = "tmt"
        let bodyDict: [String: Any] = [
            "SourceText": lines.joined(separator: "\n"),
            "Source": from.tencent, "Target": to.tencent, "ProjectId": 0,
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyDict),
              let bodyStr = String(data: bodyData, encoding: .utf8) else {
            throw TranslateAPIError(detail: "请求体序列化失败")
        }
        let ts = String(Int(Date().timeIntervalSince1970))
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        df.timeZone = TimeZone(identifier: "UTC")
        let date = df.string(from: Date())
        // TC3 CanonicalRequest：POST / 空 query，头只签 content-type+host
        let bodyHash = Sig.sha256Hex(bodyStr)
        let canonical = "POST\n/\n\ncontent-type:application/json; charset=utf-8\nhost:\(host)\n\ncontent-type;host\n\(bodyHash)"
        let stringToSign = "TC3-HMAC-SHA256\n\(ts)\n\(date)/\(service)/tc3_request\n\(Sig.sha256Hex(canonical))"
        let kDate = Sig.hmacSHA256(key: Data("TC3\(cfg.tencentSecretKey)".utf8), data: Data(date.utf8))
        let kService = Sig.hmacSHA256(key: kDate, data: Data(service.utf8))
        let kSigning = Sig.hmacSHA256(key: kService, data: Data("tc3_request".utf8))
        let signature = Sig.hex(Sig.hmacSHA256(key: kSigning, data: Data(stringToSign.utf8)))
        let auth = "TC3-HMAC-SHA256 Credential=\(cfg.tencentSecretId)/\(date)/\(service)/tc3_request, SignedHeaders=content-type;host, Signature=\(signature)"
        var req = URLRequest(url: URL(string: "https://\(host)/")!)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue(host, forHTTPHeaderField: "Host")
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        req.setValue(ts, forHTTPHeaderField: "X-TC-Timestamp")
        req.setValue("2018-03-21", forHTTPHeaderField: "X-TC-Version")
        req.setValue("TextTranslate", forHTTPHeaderField: "X-TC-Action")
        let data = try await http(req)
        let resp = try JSONDecoder().decode(TencentResponse.self, from: data)
        if let err = resp.Response?.Error {
            throw TranslateAPIError(detail: "code=\(err.Code ?? "?") msg=\(err.Message ?? "")")
        }
        guard let full = resp.Response?.TargetText else {
            throw TranslateAPIError(detail: "响应无译文")
        }
        return splitLines(full, count: lines.count)
    }
}

private struct TencentResponse: Decodable {
    struct Body: Decodable {
        struct Err: Decodable { let Code: String?; let Message: String? }
        let TargetText: String?
        let Error: Err?
    }
    let Response: Body?
}

// ── 火山引擎机器翻译：V4 签名（AWS SigV4 风格，POST → translate.volcengineapi.com）──
// TranslateText / Version 2020-06-01 / region cn-north-1；密钥=AccessKey+SecretKey。
struct VolcProvider: TranslationProvider {
    let engine = TranslateEngine.volc
    var missingCredential: String? {
        let c = ConfigStore.shared
        if c.volcAccessKey.isEmpty { return "AccessKey" }
        if c.volcSecretKey.isEmpty { return "SecretKey" }
        return nil
    }
    func request(_ lines: [String], from: TranslateLanguage, to: TranslateLanguage) async throws -> [String?] {
        let cfg = ConfigStore.shared
        let host = "translate.volcengineapi.com"
        let query = "Action=TranslateText&Version=2020-06-01"
        let bodyDict: [String: Any] = [
            "TargetLanguage": to.volc,
            "SourceLanguage": from.volc,
            "TextList": [lines.joined(separator: "\n")],
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: bodyDict),
              let bodyStr = String(data: bodyData, encoding: .utf8) else {
            throw TranslateAPIError(detail: "请求体序列化失败")
        }
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        df.timeZone = TimeZone(identifier: "UTC")
        let xDate = df.string(from: Date())
        let dateOnly = String(xDate.prefix(8))
        let region = "cn-north-1", service = "translate"
        let bodyHash = Sig.sha256Hex(bodyStr)
        let canonical = "POST\n/\n\(query)\ncontent-type:application/json\nhost:\(host)\nx-content-sha256:\(bodyHash)\nx-date:\(xDate)\n\ncontent-type;host;x-content-sha256;x-date\n\(bodyHash)"
        let stringToSign = "HMAC-SHA256\n\(xDate)\n\(dateOnly)/\(region)/\(service)/request\n\(Sig.sha256Hex(canonical))"
        var k = Sig.hmacSHA256(key: Data(cfg.volcSecretKey.utf8), data: Data(dateOnly.utf8))
        k = Sig.hmacSHA256(key: k, data: Data(region.utf8))
        k = Sig.hmacSHA256(key: k, data: Data(service.utf8))
        k = Sig.hmacSHA256(key: k, data: Data("request".utf8))
        let signature = Sig.hex(Sig.hmacSHA256(key: k, data: Data(stringToSign.utf8)))
        let auth = "HMAC-SHA256 Credential=\(cfg.volcAccessKey)/\(dateOnly)/\(region)/\(service)/request, SignedHeaders=content-type;host;x-content-sha256;x-date, Signature=\(signature)"
        var req = URLRequest(url: URL(string: "https://\(host)/?\(query)")!)
        req.httpMethod = "POST"
        req.httpBody = bodyData
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(host, forHTTPHeaderField: "Host")
        req.setValue(xDate, forHTTPHeaderField: "X-Date")
        req.setValue(bodyHash, forHTTPHeaderField: "X-Content-Sha256")
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        let data = try await http(req)
        let resp = try JSONDecoder().decode(VolcResponse.self, from: data)
        if let err = resp.ResponseMetadata?.Error {
            throw TranslateAPIError(detail: "code=\(err.Code ?? "?") msg=\(err.Message ?? "")")
        }
        guard let full = resp.TranslationList?.first?.Translation else {
            throw TranslateAPIError(detail: "响应无译文")
        }
        return splitLines(full, count: lines.count)
    }
}

private struct VolcResponse: Decodable {
    struct Meta: Decodable {
        struct Err: Decodable { let Code: String?; let Message: String? }
        let Error: Err?
    }
    struct Item: Decodable { let Translation: String?; let DetectedSource: String? }
    let ResponseMetadata: Meta?
    let TranslationList: [Item]?
}

// ── 智谱翻译：OpenAI 兼容 v4 端点，glm-4-flash 免费模型（2026-12-08 实测通、输出干净）──
// 红线不变：key 由用户自填（注册 open.bigmodel.cn 免费拿），绝不内置。
// 免费模型保险：严苛提示词（逐行同数）+ 译文清洗（剥 <think> 残留/代码围栏/成对引号）。
struct ZhipuProvider: TranslationProvider {
    let engine = TranslateEngine.zhipu
    var missingCredential: String? {
        ConfigStore.shared.zhipuApiKey.isEmpty ? "API Key" : nil
    }
    func request(_ lines: [String], from: TranslateLanguage, to: TranslateLanguage) async throws -> [String?] {
        let cfg = ConfigStore.shared
        let sys = "你是翻译引擎。用户输入为多行文本：把每一行从\(from.label)翻译成\(to.label)，"
            + "输出必须与输入行数完全相同、每行一行译文、顺序一一对应。"
            + "只输出译文本身，不要编号、解释、引号或代码围栏。"
        let body: [String: Any] = [
            "model": "glm-4-flash",
            "temperature": 0.1,
            "messages": [
                ["role": "system", "content": sys],
                ["role": "user", "content": lines.joined(separator: "\n")],
            ],
        ]
        guard let bodyData = try? JSONSerialization.data(withJSONObject: body) else {
            throw TranslateAPIError(detail: "请求体序列化失败")
        }
        var req = URLRequest(url: URL(string: "https://open.bigmodel.cn/api/paas/v4/chat/completions")!)
        req.httpMethod = "POST"
        req.setValue("Bearer \(cfg.zhipuApiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = bodyData
        let data = try await http(req)
        let resp = try JSONDecoder().decode(ZhipuResponse.self, from: data)
        guard let content = resp.choices?.first?.message?.content else {
            throw TranslateAPIError(detail: "响应无译文")
        }
        // 空行→nil：LLM 偶发吞空行，nil 让上层按「未译」呈现而不是空串
        return splitLines(clean(content), count: lines.count, skipEmpty: true)
    }

    /// 免费模型输出清洗：只保成品译文（剥思考残留/围栏/成对引号）
    func clean(_ s: String) -> String {
        var t = s
        if let r = t.range(of: "</think>") { t = String(t[r.upperBound...]) }   // 思考在前译文在后：剥思考块
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        var ls = t.components(separatedBy: "\n")
        if ls.first?.hasPrefix("```") == true { ls.removeFirst() }               // 整体代码围栏
        if let last = ls.last, last.trimmingCharacters(in: .whitespaces) == "```" { ls.removeLast() }
        t = ls.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        for pair in [("\"", "\""), ("“", "”"), ("'", "'")] {
            if t.count >= 2, t.hasPrefix(pair.0), t.hasSuffix(pair.1) {
                t = String(t.dropFirst().dropLast())                             // 成对引号包裹
            }
        }
        return t
    }
}

private struct ZhipuResponse: Decodable {
    struct Choice: Decodable {
        struct Msg: Decodable { let content: String?; let reasoning_content: String? }
        let message: Msg?
    }
    let choices: [Choice]?
}
