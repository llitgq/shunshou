import AppKit
import CoreGraphics

// 长截图拼接器：NCC 模板匹配（移植 wayscrollshot stitch/template_match.rs，MIT）
// 交接文档坑3定案参数，勿乱调：
//   新帧内容区顶部横带 → 在上一帧内容区滑窗 NCC → offset = 滚动量
//   三重保险：得分 ≥0.72 / 第二名差距 ≥0.015 / 重叠区 MAD ≤18
//   content_roi：顶 12% / 底 8% / 左右 4% 忽略（≥24px）——粘性头部靠这个躲
//   帧对帧匹配（不匹配长图累积），防误差传播
// 坑2红线：行签名/列签名类"对齐"方案已判死勿复活；
//   本文件的帧签名只做"连续相同帧"去重（wayscrollshot 同款），不参与对齐。

final class Stitcher {

    enum Outcome: Equatable {
        case firstFrame
        case appended(added: Int)       // 拼上 added 物理像素
        case noProgress(offset: Int)    // 滚动量 < minAppend，不拼（锚点更新到本帧）
        case duplicate                  // 连续相同帧（没在滚 / 已到底）
        case noMatch(String)            // 没接上（滚太快 / 内容无特征 / 歧义）
    }

    // ── 定案常量（wayscrollshot template_match.rs + session.rs）──
    private static let minScore: Float = 0.72
    private static let minMargin: Float = 0.015
    private static let maxVerifyDiff: Float = 18.0
    private static let templateMinHeight = 48
    private static let roiTopRatio: Float = 0.12
    private static let roiBottomRatio: Float = 0.08
    private static let roiSideRatio: Float = 0.04
    private static let roiMinIgnore = 24
    private static let minAppend = 15
    private static let sigCols = 18
    private static let sigRows = 24
    private static let dupAvgDiff: Float = 1.1
    private static let dupMaxDiff: UInt8 = 4

    private(set) var fullImage: CGImage?       // 累积长图（物理像素）
    private(set) var frameCount = 0
    private(set) var lastOffset = 0            // 上次滚动量（下一帧搜索预测起点）

    private var lastGray: GrayBuf?
    private var lastSig: [UInt8]?

    // ── 灰度缓冲：按行排列的 Float ──
    struct GrayBuf {
        let w: Int
        let h: Int
        let px: [Float]
    }

    /// 喂一帧（物理像素 CGImage），返回拼接结果。所有帧必须同尺寸。
    func push(_ frame: CGImage) -> Outcome {
        let gray = Self.toGray(frame)

        // 连续相同帧去重（在匹配之前，省算力也不污染锚点）
        let sig = Self.signature(gray)
        if let prev = lastSig, Self.isDuplicate(prev, sig) {
            return .duplicate
        }
        lastSig = sig

        guard let prev = lastGray else {
            fullImage = frame
            lastGray = gray
            frameCount = 1
            lastOffset = 0
            return .firstFrame
        }

        // 尺寸门槛（坑4：全屏截+本地裁剪后每帧尺寸恒定，这里只在异常时响亮报错）
        guard gray.w == prev.w, gray.h == prev.h else {
            return .noMatch("帧尺寸突变 \(prev.w)×\(prev.h) → \(gray.w)×\(gray.h)")
        }
        let w = prev.w
        let h = prev.h
        guard h >= 100, w >= 50 else { return .noMatch("选区太小（<100×50）") }

        // content_roi：排除固定边缘
        let side = max(Int(Float(w) * Self.roiSideRatio), Self.roiMinIgnore)
        let top = max(Int(Float(h) * Self.roiTopRatio), Self.roiMinIgnore)
        let bottom = max(Int(Float(h) * Self.roiBottomRatio), Self.roiMinIgnore)
        let roiX = min(side, w - 1)
        let roiY = min(top, h - 1)
        let roiW = max(w - roiX * 2, 1)
        let roiH = max(h - roiY - bottom, 1)
        guard roiH >= Self.templateMinHeight * 2, roiW >= 40 else {
            return .noMatch("选区太小（内容区不足）")
        }
        let templateH = min(max(roiH / 3, Self.templateMinHeight), roiH - 1)
        let searchStart = roiY
        let searchEnd = roiY + roiH - templateH
        guard searchEnd > searchStart else { return .noMatch("选区太小") }
        // 搜索上限：重叠 ≥ 1/4 帧
        let overlapCap = h - max(h / 4, 60) - roiY
        let range = min(searchEnd - searchStart, overlapCap)
        guard range > 0 else { return .noMatch("选区太小（重叠上限为 0）") }

        // 预测中心扩散遍历（上次滚动量优先试）
        let predict = min(max(lastOffset, 0), range)
        var bestOffset = 0
        var bestScore = -Float.greatestFiniteMagnitude
        var secondScore = -Float.greatestFiniteMagnitude
        var scan: (Int) -> Void = { _ in }
        scan = { offset in
            let searchY = searchStart + offset
            let score = Self.nccRegion(prev, gray, w: w, roiX: roiX, roiW: roiW,
                                       imageY: searchY, templateY: roiY, templateH: templateH)
            if score > bestScore {
                secondScore = bestScore
                bestScore = score
                bestOffset = offset
            } else if score > secondScore {
                secondScore = score
            }
        }
        scan(predict)
        for delta in 1...range {
            if predict + delta <= range { scan(predict + delta) }
            if predict - delta >= 0 { scan(predict - delta) }
        }

        guard bestScore >= Self.minScore else {
            return .noMatch(String(format: "得分不足（%.2f < %.2f）", bestScore, Self.minScore))
        }
        guard bestScore - secondScore >= Self.minMargin else {
            return .noMatch(String(format: "歧义（差距 %.3f）", bestScore - secondScore))
        }

        // 重叠区 MAD 验证（防误匹配）：取重叠区底部样本比对
        let overlap = h - bestOffset
        let mad = Self.overlapMAD(prev, gray, w: w, roiX: roiX, roiW: roiW, offset: bestOffset, overlapH: overlap)
        guard mad <= Self.maxVerifyDiff else {
            return .noMatch(String(format: "重叠区差异过大（MAD %.1f）", mad))
        }

        if bestOffset < Self.minAppend {
            lastGray = gray       // 锚点跟进（wayscrollshot 同款）
            lastOffset = bestOffset
            return .noProgress(offset: bestOffset)
        }

        // 拼接：长图 + 新帧底部 bestOffset 行（新内容）
        guard let prevFull = fullImage,
              let slice = frame.cropping(to: CGRect(x: 0, y: h - bestOffset, width: w, height: bestOffset)),
              let combined = Self.combine(top: prevFull, bottom: slice, added: bestOffset) else {
            return .noMatch("拼接合成失败")
        }
        fullImage = combined
        lastGray = gray
        lastOffset = bestOffset
        frameCount += 1
        return .appended(added: bestOffset)
    }

    // MARK: - 算法核心（faithful 移植）

    /// 新帧内容区顶部横带 vs 上一帧同区域滑窗的归一化互相关
    /// 注意 offset 是相对 roiY 的量——模板与搜索区都从 roiY 起算，ROI 偏移相消，offset 即滚动量
    private static func nccRegion(_ img: GrayBuf, _ tmpl: GrayBuf, w: Int, roiX: Int, roiW: Int,
                                  imageY: Int, templateY: Int, templateH: Int) -> Float {
        var tmplSum: Float = 0
        var imgSum: Float = 0
        for row in 0..<templateH {
            let tb = (templateY + row) * w + roiX
            let ib = (imageY + row) * w + roiX
            for col in 0..<roiW {
                tmplSum += tmpl.px[tb + col]
                imgSum += img.px[ib + col]
            }
        }
        let count = Float(templateH * roiW)
        let tm = tmplSum / count
        let im = imgSum / count
        var num: Float = 0
        var tv: Float = 0
        var iv: Float = 0
        for row in 0..<templateH {
            let tb = (templateY + row) * w + roiX
            let ib = (imageY + row) * w + roiX
            for col in 0..<roiW {
                let t = tmpl.px[tb + col] - tm
                let i = img.px[ib + col] - im
                num += t * i
                tv += t * t
                iv += i * i
            }
        }
        if tv <= 1.0 || iv <= 1.0 { return -Float.greatestFiniteMagnitude }
        return num / (tv.squareRoot() * iv.squareRoot())
    }

    /// 重叠区平均绝对灰度差（取底部 ≤160 行样本）
    private static func overlapMAD(_ prev: GrayBuf, _ frame: GrayBuf, w: Int, roiX: Int, roiW: Int,
                                   offset: Int, overlapH: Int) -> Float {
        guard roiW > 0, overlapH > 0 else { return Float.greatestFiniteMagnitude }
        let sampleH = min(overlapH, 160)
        let startPrevY = offset + overlapH - sampleH   // = h - sampleH
        let startFrameY = overlapH - sampleH           // = h - offset - sampleH
        var sum: Float = 0
        for row in 0..<sampleH {
            let pb = (startPrevY + row) * w + roiX
            let fb = (startFrameY + row) * w + roiX
            for col in 0..<roiW {
                sum += abs(prev.px[pb + col] - frame.px[fb + col])
            }
        }
        let count = Float(sampleH * roiW)
        guard count > 0 else { return Float.greatestFiniteMagnitude }
        return sum / count
    }

    /// CGImage → RGBA8 位图 → 灰度 Float
    static func toGray(_ img: CGImage) -> GrayBuf {
        let w = img.width
        let h = img.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8,
                            bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        var px = [Float](repeating: 0, count: w * h)
        for i in 0..<w * h {
            let r = Float(rgba[i * 4 + 2])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4])
            px[i] = 0.299 * r + 0.587 * g + 0.114 * b
        }
        return GrayBuf(w: w, h: h, px: px)
    }

    /// 长图累积：top 画上方，bottom（新内容 added 行）画下方。位图上下文内存首行=顶部。
    private static func combine(top: CGImage, bottom: CGImage, added: Int) -> CGImage? {
        let w = top.width
        let newH = top.height + added
        let ctx = CGContext(data: nil, width: w, height: newH, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(top, in: CGRect(x: 0, y: CGFloat(added), width: CGFloat(w), height: CGFloat(top.height)))
        ctx.draw(bottom, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(added)))
        return ctx.makeImage()
    }

    // MARK: - 相同帧去重签名（wayscrollshot session.rs 同款；只判"没动"，不参与对齐）

    private static func signature(_ g: GrayBuf) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(sigCols * sigRows)
        for row in 0..<sigRows {
            let y = min(row * g.h / sigRows, g.h - 1)
            for col in 0..<sigCols {
                let x = min(col * g.w / sigCols, g.w - 1)
                let v = Int(g.px[y * g.w + x])
                out.append(UInt8(max(0, min(255, v))))
            }
        }
        return out
    }

    private static func isDuplicate(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        var sum: Float = 0
        var maxD: UInt8 = 0
        for i in 0..<a.count {
            let d = UInt8(abs(Int(a[i]) - Int(b[i])))
            sum += Float(d)
            if d > maxD { maxD = d }
        }
        return sum / Float(a.count) < dupAvgDiff && maxD <= dupMaxDiff
    }
}
