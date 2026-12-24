import SwiftUI

// 引导窗功能演示区（2026-11-15 用户拍板：程序化示意动画路线，实录毙掉）。
// 纯代码绘制：零体积、UI 改版动画跟改、悬停功能行联动切换。
//
// ═══ v6 架构（用户三轮反馈"鼠标跟着走慢半拍"后推倒重写，数据驱动）═══
// 之前三版的病灶：时间分段架构——"先排画面时刻表，再给光标分段配缓动"，
// 光标和画面是两套插值，永远缝不齐。
// v6 唯一自变量 = 光标弧长 s ∈ [0, 0.96]：
//    pathScript  剧本表（目标弧长 s + 该段耗时 + 点按事件）→ arcAt(p) 得 s
//    cursorPath  路径点表（弧长 s → 平面坐标）→ pathPoint(s) 得光标位置
//    画面元素全部从 s 线性派生（选区=拖拽段光标轨迹、箭头线尾=画线段光标轨迹、
//    椭圆进度=拖圈段光标弧位置），零缓动、零错位——光标画到哪，画面长到哪。
// 甩手感 = 剧本表里段耗时长短不一（短段=快速甩一下，停顿段=点按）。
//
// MacDesktop（壁纸+菜单栏+Dock）独立组件：后面每个功能的动画都用这个底。
// 菜单栏左上 app 名 =「顺手」，右侧状态区 🖊 排最左（wifi/电池/放大镜之前）。

struct FeatureDemoView: View {
    let feature: String?   // nil = 默认演示第一个功能；悬停时传功能名

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14)
                .fill(Color(nsColor: .separatorColor).opacity(0.15))
            if feature == nil || feature == "截图标注" {
                ShotDemo()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else if feature == "OCR 提取文字" {
                OcrDemo()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else if feature == "一键翻译" {
                TranslateDemo()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else if feature == "语音输入" {
                VoiceDemo()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else if feature == "快捷启动" {
                QuickLaunchDemo()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else if feature == "APP 贴边收纳" {
                TuckDemo()
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            } else {
                // 其余功能的演示动画逐个补（占位兜底）
                VStack(spacing: 10) {
                    Image(systemName: "play.rectangle")
                        .font(.system(size: 44, weight: .light))
                        .foregroundStyle(Color(nsColor: .quaternaryLabelColor))
                    Text("\(feature ?? "") · 演示动画")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Text("即将呈现")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

// ══════════════ 公共工具 ══════════════

private let demoCycle = 6.4   // 循环时长 6.4s

private func demoPhase(_ date: Date, from origin: Date?, cycle: Double = demoCycle) -> Double {
    let t = date.timeIntervalSince(origin ?? date)
    guard t > 0 else { return 0 }   // 视图刚插入的首帧 = 剧本第 0 帧
    let tt = t.truncatingRemainder(dividingBy: cycle)
    return tt / cycle
}

private func clamp01(_ x: Double) -> Double {
    min(max(x, 0), 1)
}

/// 带过冲的弹出（工具条"啪"地弹出）
private func demoPop(_ x: Double) -> Double {
    let c = min(max(x, 0), 1)
    let c1 = 1.70158, c3 = c1 + 1
    return 1 + c3 * pow(c - 1, 3) + c1 * pow(c - 1, 2)
}

/// 演示光标（各功能动画共用）：位置来自 pathPoint(s)（与画面同源），
/// 点按停顿段显示涟漪；完成时刻 end 后淡出
private func demoCursor(pos: CGPoint, tap: String?, p: Double, end: Double) -> some View {
    let fadeIn = clamp01(p / 0.015)
    let fadeOut = p > end ? max(1 - (p - end) / 0.025, 0) : 1
    let alpha = fadeIn * fadeOut
    return ZStack {
        if alpha > 0.01 {
            if tap != nil {
                Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5)
                    .frame(width: 18, height: 18)
                    .position(x: pos.x, y: pos.y)
            }
            MacCursor()
                .frame(width: 13, height: 19)
                .scaleEffect(tap != nil ? 0.88 : 1, anchor: .topLeading)
                .shadow(color: .black.opacity(0.5), radius: 1.5, x: 1, y: 1)
                // hotspot 对齐：顶点对准操作点
                .position(x: pos.x + 6.5, y: pos.y + 9.5)
                .opacity(alpha)
        }
    }
}

// ══════════════ 剧本机制（每个功能一份剧本表+路径表）══════════════
// 剧本表每行 = 「光标走到弧长 s」+「该段耗时 p」+「停下点按的事件」。
// 段耗时长短不一 = 鼠标甩动手感（短段快甩、停顿段点按）。
private struct DemoScript {
    let rows: [(s: Double, dur: Double, tap: String?)]
    /// 活动期结束的 p 值 = dur 累计（快门/完成时刻）
    var end: Double { rows.reduce(0) { $0 + $1.dur } }

    /// p（0~end）→ s：分段线性，停顿段 s 不动（点按）
    func arc(_ p: Double) -> Double {
        var t = p
        var prevS = 0.0
        for seg in rows {
            if t < seg.dur {
                return prevS + (seg.s - prevS) * (t / seg.dur)
            }
            t -= seg.dur
            prevS = seg.s
        }
        return rows.last?.s ?? 0
    }

    /// 当前所处的点按事件（涟漪用），不在停顿段则 nil
    func tap(_ p: Double) -> String? {
        var t = p
        for seg in rows {
            if t < seg.dur { return seg.tap }
            t -= seg.dur
        }
        return nil
    }

    /// 光标到达某目标弧长 s 的 p 时刻（上升段=该段走完；停顿段=立即），供画面元素做延迟
    func pAt(_ targetS: Double) -> Double {
        var acc = 0.0
        for seg in rows {
            if seg.s >= targetS { return acc + seg.dur }
            acc += seg.dur
        }
        return end
    }
}

// ── 截图标注剧本 ──
private let shotScript = DemoScript(rows: [
    (s: 0.000, dur: 0.050, tap: nil),        // 入场：Dock 上方 → 选区起点
    (s: 0.100, dur: 0.016, tap: "press"),    // 停：按下（涟漪）
    (s: 0.360, dur: 0.120, tap: nil),        // 拖拽：选区从起点拉到右下
    (s: 0.360, dur: 0.012, tap: nil),        // 停：松手 → 工具条弹出
    (s: 0.450, dur: 0.055, tap: nil),        // 甩到「箭头」工具
    (s: 0.450, dur: 0.015, tap: "arrow"),    // 停：点箭头（高亮瞬变）
    (s: 0.520, dur: 0.045, tap: nil),        // 甩到落笔点
    (s: 0.640, dur: 0.110, tap: nil),        // 落笔画箭头（线尾=光标）
    (s: 0.640, dur: 0.012, tap: nil),        // 停：提笔
    (s: 0.730, dur: 0.055, tap: nil),        // 甩到「椭圆」工具
    (s: 0.730, dur: 0.015, tap: "ellipse"),  // 停：点椭圆（高亮瞬变）
    (s: 0.900, dur: 0.150, tap: nil),        // 拖画椭圆（圈进度=光标弧位）
    (s: 0.900, dur: 0.012, tap: nil),        // 停：收笔
    (s: 0.960, dur: 0.060, tap: nil),        // 甩到「复制⏎」
    (s: 0.960, dur: 0.016, tap: "copy"),     // 停：点复制 → 触发快门
])

// ── OCR 提字剧本：框选窗口文字 → 松手 → 识别中 → 结果卡弹出 → 点复制 ──
private let ocrScript = DemoScript(rows: [
    (s: 0.000, dur: 0.045, tap: nil),        // 入场
    (s: 0.100, dur: 0.014, tap: "press"),    // 停：按下
    (s: 0.380, dur: 0.100, tap: nil),        // 框选文字区域
    (s: 0.380, dur: 0.012, tap: nil),        // 停：松手 → 蒙层消失
    (s: 0.380, dur: 0.085, tap: nil),        // 识别中…（光标原地等，卡片浮现）
    (s: 0.500, dur: 0.050, tap: nil),        // 甩到卡片「复制」按钮
    (s: 0.500, dur: 0.014, tap: "copy"),     // 停：点复制 → ✓
])

// ── 截图标注路径点表 ──
private func shotPath(_ w: CGFloat, _ h: CGFloat) -> [(s: Double, pt: CGPoint)] {
    let sx = w * 0.14, sy = h * 0.17
    let ex = w * 0.84, ey = h * 0.74
    let cx = (sx + ex) / 2
    let barY1 = ey + 19
    let barY2 = ey + 37

    var pts: [(s: Double, pt: CGPoint)] = [
        (s: 0.000, pt: CGPoint(x: w * 0.76, y: h * 0.88)),   // Dock 上方（入场起点）
        (s: 0.100, pt: CGPoint(x: sx, y: sy)),               // 选区起点（按下）
        (s: 0.360, pt: CGPoint(x: ex, y: ey)),               // 选区右下（松手）
        (s: 0.450, pt: CGPoint(x: cx - 42, y: barY1)),       // 「箭头」工具按钮
        (s: 0.520, pt: CGPoint(x: w * 0.28 + 3, y: h * 0.55 + 3)),  // 箭头笔起点
        (s: 0.640, pt: CGPoint(x: w * 0.55 + 3, y: h * 0.34 + 3)),  // 箭头笔终点
        (s: 0.730, pt: CGPoint(x: cx - 60, y: barY1)),       // 「椭圆」工具按钮
    ]
    // 椭圆弧采样 6 点（-0.30π → 0.75π，顺时针绕过底部；含 -8° 旋转）
    for i in 1...6 {
        let ang = -0.30 * Double.pi + (1.05 / 6.0) * Double(i) * Double.pi
        pts.append((s: 0.745 + (0.155 / 6.0) * Double(i - 1) + 0.0001,
                    pt: ellipsePoint(w: w, h: h, ang: ang)))
    }
    pts.append((s: 0.960, pt: CGPoint(x: cx + 48, y: barY2)))   // 「复制⏎」按钮
    return pts
}

// ── OCR 提字路径点表（框住假窗口两行文字，终点=结果卡「复制」圆钮）──
private func ocrPath(_ w: CGFloat, _ h: CGFloat) -> [(s: Double, pt: CGPoint)] {
    return [
        (s: 0.000, pt: CGPoint(x: w * 0.74, y: h * 0.86)),          // 入场起点
        (s: 0.100, pt: CGPoint(x: w * 0.245, y: h * 0.435)),        // 框选起点（文字左上）
        (s: 0.380, pt: CGPoint(x: w * 0.665, y: h * 0.545)),        // 框选终点（松手→提字）
        (s: 0.500, pt: CGPoint(x: w * 0.872, y: h * 0.114)),        // 结果卡「复制」圆钮（夹屏后位置）
    ]
}

/// s → 光标坐标（相邻路径点线性插值）
private func pathPoint(_ s: Double, pts: [(s: Double, pt: CGPoint)]) -> CGPoint {
    if s <= pts[0].s { return pts[0].pt }
    for i in 1..<pts.count {
        if s <= pts[i].s {
            let a = pts[i - 1], b = pts[i]
            let u = CGFloat((s - a.s) / (b.s - a.s))
            return CGPoint(x: a.pt.x + (b.pt.x - a.pt.x) * u,
                           y: a.pt.y + (b.pt.y - a.pt.y) * u)
        }
    }
    return pts[pts.count - 1].pt
}

/// 椭圆弧上某角度的点（与标注椭圆同一几何：中心/半径/旋转）
private func ellipsePoint(w: CGFloat, h: CGFloat, ang: Double) -> CGPoint {
    let ccx = w * 0.44, ccy = h * 0.44
    let rx = w * 0.12, ry = h * 0.065
    let ca = CGFloat(cos(ang)), sa = CGFloat(sin(ang))
    let rot = -8.0 * Double.pi / 180.0
    let cr = CGFloat(cos(rot)), sr = CGFloat(sin(rot))
    let x = ca * rx
    let y = sa * ry
    return CGPoint(x: ccx + x * cr - y * sr, y: ccy + x * sr + y * cr)
}

// ══════════════ 截图标注动画（6.4s 无缝循环）══════════════

struct ShotDemo: View {
    init() { _demoStart = State(initialValue: Date()) }   // 每次悬停进入都从剧本第 0 帧放起（不会撞上上一轮的尾巴）
    @State private var demoStart: Date?
    var body: some View {
        TimelineView(.animation) { ctx in
            let p = demoPhase(ctx.date, from: demoStart)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                // 唯一自变量：弧长 s → 光标位置 → 一切画面元素
                let s = shotScript.arc(p)
                let pos = pathPoint(s, pts: shotPath(w, h))
                let end = shotScript.end
                let done = p >= end               // 点完复制 = 快门 = 完成态

                let sx = w * 0.14, sy = h * 0.17
                let ex = w * 0.84, ey = h * 0.74
                // 选区进度（s∈[0.100,0.360] 拖拽段）：线性派生，与光标恒等同步
                let dragU = clamp01((s - 0.100) / (0.360 - 0.100))
                let selW = (ex - sx) * CGFloat(dragU)
                let selH = (ey - sy) * CGFloat(dragU)
                // 箭头进度（s∈[0.520,0.640] 画线段）：线性，线尾=光标
                let arrowU = clamp01((s - 0.520) / (0.640 - 0.520))
                // 椭圆进度（s∈[0.730,0.900] 拖圈段）：线性，圈头=光标弧位
                let ellipU = clamp01((s - 0.730) / (0.900 - 0.730))
                // 工具高亮（由弧长区间决定，瞬变）
                let arrowToolOn = s >= 0.450 && s < 0.730
                let ellipseToolOn = s >= 0.730 && s < 0.960

                // 收尾淡出（只淡叠加物，底层桌面恒定 → 首尾帧一致）
                let outFade = p < 0.900 ? 1.0
                    : max(1 - (p - 0.900) / 0.060, 0)
                let tap = shotScript.tap(p)

                ZStack {
                    // ═══ 底：Mac 桌面（六功能共用组件）═══
                    MacDesktop {
                        FakeReportWindow(width: w * 0.52, height: h * 0.44)
                            .position(x: w * 0.21 + w * 0.26, y: h * 0.23 + h * 0.22)
                    }

                    // ═══ 蒙层：按下拖拽瞬现，快门消失 ═══
                    if !done && s >= 0.100 {
                        maskLayer(w: w, h: h, sx: sx, sy: sy, sw: selW, sh: selH)
                    }

                    // ═══ 标注（完成态保留，收尾一起淡出）═══
                    Group {
                        if arrowU > 0 {
                            ArrowShape(from: CGPoint(x: w * 0.28, y: h * 0.55),
                                       to: CGPoint(x: w * 0.55, y: h * 0.34),
                                       progress: arrowU)
                                .stroke(Color(red: 1.00, green: 0.23, blue: 0.19),
                                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        }
                        if ellipU > 0 {
                            Ellipse()
                                .trim(from: 0, to: CGFloat(ellipU))
                                .stroke(Color(red: 1.00, green: 0.23, blue: 0.19),
                                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .frame(width: w * 0.24, height: h * 0.13)
                                .position(x: w * 0.44, y: h * 0.44)
                                .rotationEffect(.degrees(-8))
                        }
                    }
                    .opacity(outFade)

                    // ═══ 快门白闪（点完复制瞬间脉冲）═══
                    if p >= end && p < end + 0.030 {
                        let f = 1 - (p - end) / 0.030
                        Rectangle().fill(Color.white.opacity(0.85 * f))
                            .frame(width: selW, height: selH)
                            .position(x: sx + selW / 2, y: sy + selH / 2)
                    }

                    // ═══ 选区框 + 尺寸标签 + 图钉 ═══
                    if !done && s >= 0.100 {
                        selectionBox(sx: sx, sy: sy, sw: selW, sh: selH, doneDrag: s >= 0.360)
                        pinButton(sx: sx, sy: sy, selW: selW)
                    }

                    // ═══ 工具条（松手弹出；全功能照抄 FreezeEditor）═══
                    if !done && s >= 0.360 {
                        annoToolbar(sx: sx, sy: sy, sw: selW, sh: selH, p: p,
                                    arrowOn: arrowToolOn, ellipseOn: ellipseToolOn)
                    }

                    // ═══ 「已复制到剪贴板」气泡 ═══
                    if p >= end + 0.024 {
                        toastBadge(sx: sx, sy: sy, selW: selW, selH: selH, p: p, end: end)
                            .opacity(outFade)
                    }

                    // ═══ 鼠标光标 ═══
                    demoCursor(pos: pos, tap: tap, p: p, end: end)
                }
                .clipped()
            }
        }
    }

    // 蒙层：选区外四块黑罩
    private func maskLayer(w: CGFloat, h: CGFloat,
                           sx: CGFloat, sy: CGFloat, sw: CGFloat, sh: CGFloat) -> some View {
        let m = Color.black.opacity(0.45)
        return ZStack {
            Rectangle().fill(m).frame(width: w, height: max(sy, 0))
                .position(x: w / 2, y: sy / 2)
            Rectangle().fill(m).frame(width: w, height: max(h - sy - sh, 0))
                .position(x: w / 2, y: sy + sh + max(h - sy - sh, 0) / 2)
            Rectangle().fill(m).frame(width: max(sx, 0), height: sh)
                .position(x: sx / 2, y: sy + sh / 2)
            Rectangle().fill(m).frame(width: max(w - sx - sw, 0), height: sh)
                .position(x: sx + sw + max(w - sx - sw, 0) / 2, y: sy + sh / 2)
        }
    }

    // 选区：白虚线框 + 四角抓手 + 右下角尺寸标签（定型后出现）
    private func selectionBox(sx: CGFloat, sy: CGFloat,
                              sw: CGFloat, sh: CGFloat, doneDrag: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color.white.opacity(0.05))
            RoundedRectangle(cornerRadius: 3)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(.white.opacity(0.95))
            ForEach([(0, 0), (1, 0), (0, 1), (1, 1)], id: \.0) { c in
                Circle()
                    .fill(.white)
                    .frame(width: 5, height: 5)
                    .position(x: sx + sw * CGFloat(c.0), y: sy + sh * CGFloat(c.1))
            }
            if doneDrag {
                Text("\(Int(sw * 1.82)) × \(Int(sh * 1.82))")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2.5)
                    .background(Capsule().fill(Color.black.opacity(0.68)))
                    .position(x: sx + sw - 30, y: sy + sh + 12)
            }
        }
        .frame(width: max(sw, 0.5), height: max(sh, 0.5))
        .position(x: sx + sw / 2, y: sy + sh / 2)
    }

    // 右上角图钉
    private func pinButton(sx: CGFloat, sy: CGFloat, selW: CGFloat) -> some View {
        ZStack {
            Circle().fill(Color.black.opacity(0.55))
            Image(systemName: "pin.fill")
                .font(.system(size: 7, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
        }
        .frame(width: 15, height: 15)
        .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 0.8))
        .position(x: sx + selW + 12, y: sy - 8)
    }

    // 完成气泡
    private func toastBadge(sx: CGFloat, sy: CGFloat,
                            selW: CGFloat, selH: CGFloat, p: Double, end: Double) -> some View {
        let tin = demoPop((p - end - 0.024) / 0.030)
        return HStack(spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.green)
            Text("已复制到剪贴板")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(Capsule().fill(Color.black.opacity(0.72)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.15)))
        .scaleEffect(CGFloat(min(max(tin, 0.001), 1.15)), anchor: .bottom)
        .position(x: sx + selW / 2, y: sy + selH / 2)
    }

    // 标注工具条：两行全功能（照抄 FreezeEditor）；松手 spring 过冲弹出
    private func annoToolbar(sx: CGFloat, sy: CGFloat,
                             sw: CGFloat, sh: CGFloat, p: Double,
                             arrowOn: Bool, ellipseOn: Bool) -> some View {
        // 松手（barShowP）后 0.030p 内 spring 过冲弹出
        let tb = demoPop(clamp01((p - shotScript.pAt(0.360)) / 0.030))
        let red = Color(red: 1.00, green: 0.23, blue: 0.19)
        let yellow = Color(red: 1.00, green: 0.80, blue: 0.00)
        let green = Color(red: 0.20, green: 0.78, blue: 0.35)
        let blue = Color(red: 0.00, green: 0.48, blue: 1.00)
        let cx = sx + sw / 2
        let cy = sy + sh + 28
        return VStack(spacing: 4) {
            // 行1：六工具 | 五色点 | 三线宽
            HStack(spacing: 2) {
                toolIcon("rectangle", on: false)
                toolIcon("circle", on: ellipseOn)
                toolIcon("arrow.up.right", on: arrowOn)
                toolIcon("pencil.tip", on: false)
                toolText("A", on: false)
                toolIcon("square.grid.3x3", on: false)
                Divider().frame(height: 12).opacity(0.4)
                colorDot(red, on: true)
                colorDot(yellow, on: false)
                colorDot(green, on: false)
                colorDot(blue, on: false)
                colorDot(.white, on: false)
                Divider().frame(height: 12).opacity(0.4)
                ForEach([3.0, 5.0, 7.0], id: \.self) { lw in
                    Circle().fill(.white.opacity(0.85))
                        .frame(width: lw, height: lw)
                        .frame(width: 14, height: 14)
                }
            }
            .padding(.horizontal, 7).padding(.vertical, 4)
            // 行2：撤销+条数 | 提字 | 滚动截图 | 关闭 | 复制⏎ | 另存为（主按钮）
            HStack(spacing: 8) {
                Label("撤销", systemImage: "arrow.uturn.backward")
                    .font(.system(size: 8))
                Text("2 条").font(.system(size: 7)).foregroundStyle(.white.opacity(0.45))
                Label("提字", systemImage: "doc.text.viewfinder")
                    .font(.system(size: 8))
                Label("滚动截图", systemImage: "arrow.down.square")
                    .font(.system(size: 8))
                Text("关闭").font(.system(size: 8))
                Label("复制 ⏎", systemImage: "doc.on.doc")
                    .font(.system(size: 8, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 2.5)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white.opacity(0.12)))
                Label("另存为", systemImage: "square.and.arrow.down")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5).padding(.vertical, 2.5)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(Color(nsColor: .controlAccentColor)))
            }
            .foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 9).padding(.vertical, 3.5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.10)))
        }
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.black.opacity(0.62)))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.white.opacity(0.14)))
        .shadow(color: .black.opacity(0.4), radius: 7, y: 3)
        .scaleEffect(CGFloat(min(max(tb, 0.001), 1.12)), anchor: .top)
        .offset(y: (1 - CGFloat(min(max(tb, 0), 1))) * 8)
        .position(x: cx, y: cy)
    }

    private func toolIcon(_ name: String, on: Bool) -> some View {
        Image(systemName: name)
            .font(.system(size: 9, weight: .medium))
            .frame(width: 18, height: 16)
            .background(RoundedRectangle(cornerRadius: 4)
                .fill(on ? Color(nsColor: .controlAccentColor).opacity(0.40) : .clear))
            .foregroundStyle(on ? Color(nsColor: .controlAccentColor) : .white.opacity(0.85))
    }
    private func toolText(_ s: String, on: Bool) -> some View {
        Text(s).font(.system(size: 9.5, weight: .bold))
            .frame(width: 18, height: 16)
            .background(RoundedRectangle(cornerRadius: 4)
                .fill(on ? Color(nsColor: .controlAccentColor).opacity(0.40) : .clear))
            .foregroundStyle(on ? Color(nsColor: .controlAccentColor) : .white.opacity(0.85))
    }
    private func colorDot(_ c: Color, on: Bool) -> some View {
        Circle().fill(c)
            .frame(width: 9, height: 9)
            .overlay(Circle().strokeBorder(on ? Color.white : .clear, lineWidth: 1.5))
    }

    // 光标已抽全局 demoCursor（OcrDemo 等共用）
}

/// 「识别中…」小卡（OCR/翻译动画共用；照抄 OcrCardView running 态 200×100 → 示意 0.30w×0.18h）
private func demoRunningCard(w: CGFloat, h: CGFloat, p: Double, arrowDx: CGFloat) -> some View {
    VStack(spacing: 6) {
        Circle()
            .trim(from: 0, to: 0.65)
            .stroke(Color.white.opacity(0.7),
                    style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: 14, height: 14)
            .rotationEffect(.degrees(p * 720))
        Text("识别中…")
            .font(.system(size: 8.5))
            .foregroundStyle(.white.opacity(0.7))
    }
    .frame(width: w * 0.30, height: h * 0.18)
    .background(RoundedRectangle(cornerRadius: 8).fill(.ultraThinMaterial))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
    .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
    .overlay(alignment: .top) {
        ArrowTip()
            .fill(.ultraThinMaterial)
            .overlay(ArrowTip().stroke(Color.white.opacity(0.15), lineWidth: 1))
            .frame(width: 11, height: 6)
            .offset(x: arrowDx, y: -5)   // 骑在卡片顶边，尖朝上指向 logo
    }
}

/// 蒙层：选区外四块黑罩（OCR/翻译动画共用）
private func demoMask(w: CGFloat, h: CGFloat,
                      sx: CGFloat, sy: CGFloat, sw: CGFloat, sh: CGFloat) -> some View {
    let m = Color.black.opacity(0.45)
    return ZStack {
        Rectangle().fill(m).frame(width: w, height: max(sy, 0))
            .position(x: w / 2, y: sy / 2)
        Rectangle().fill(m).frame(width: w, height: max(h - sy - sh, 0))
            .position(x: w / 2, y: sy + sh + max(h - sy - sh, 0) / 2)
        Rectangle().fill(m).frame(width: max(sx, 0), height: sh)
            .position(x: sx / 2, y: sy + sh / 2)
        Rectangle().fill(m).frame(width: max(w - sx - sw, 0), height: sh)
            .position(x: sx + sw + max(w - sx - sw, 0) / 2, y: sy + sh / 2)
    }
}

/// 选区：白虚线框 + 四角抓手（OCR/翻译动画共用）
private func demoSelectionRect(sx: CGFloat, sy: CGFloat,
                               sw: CGFloat, sh: CGFloat) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: 3)
            .fill(Color.white.opacity(0.05))
            .frame(width: sw, height: sh)
            .position(x: sx + sw / 2, y: sy + sh / 2)
        RoundedRectangle(cornerRadius: 3)
            .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
            .foregroundStyle(.white.opacity(0.95))
            .frame(width: sw, height: sh)
            .position(x: sx + sw / 2, y: sy + sh / 2)
        ForEach([(0, 0), (1, 0), (0, 1), (1, 1)], id: \.0) { c in
            Circle()
                .fill(.white)
                .frame(width: 5, height: 5)
                .position(x: sx + sw * CGFloat(c.0), y: sy + sh * CGFloat(c.1))
        }
    }
}

// ══════════════ MacDesktop：模拟 Mac 桌面底（六功能动画共用）══════════════

/// 壁纸 + 菜单栏 + Dock。各功能动画把桌面内容（窗口等）作为 content 放进
/// 桌面层（Dock 之下），演出层（蒙层/选区/光标）由调用方叠在最上。
struct MacDesktop<Content: View>: View {
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.44),
                                    Color(red: 0.36, green: 0.24, blue: 0.52),
                                    Color(red: 0.10, green: 0.14, blue: 0.30)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            content
            VStack(spacing: 0) {
                macMenuBar()
                Spacer()
                macDock()
            }
        }
    }

    // 菜单栏：左上「顺手」；右侧状态区 🖊 排最左（wifi/电池/放大镜之前）
    private func macMenuBar() -> some View {
        HStack(spacing: 10) {
            Text("顺手")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(.white)
            ForEach(["文件", "编辑", "显示", "帮助"], id: \.self) { m in
                Text(m)
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
            Text("🖖")
                .font(.system(size: 10))
            Image(systemName: "wifi").font(.system(size: 7))
            Image(systemName: "battery.100").font(.system(size: 7))
            Image(systemName: "magnifyingglass").font(.system(size: 7))
        }
        .foregroundStyle(.white.opacity(0.75))
        .padding(.horizontal, 10)
        .frame(height: 16)
        .frame(maxWidth: .infinity)
        .background(Color.black.opacity(0.42))
    }

    // Dock：半透明胶囊 + 彩色圆角小方块图标 + 垃圾桶
    private func macDock() -> some View {
        HStack(spacing: 6) {
            ForEach([(0.20, 0.55, 0.95), (0.95, 0.60, 0.15), (0.20, 0.78, 0.35),
                     (0.70, 0.30, 0.80), (0.95, 0.40, 0.25), (0.90, 0.30, 0.55)],
                    id: \.0) { c in
                RoundedRectangle(cornerRadius: 5)
                    .fill(LinearGradient(colors: [Color(red: c.0, green: c.1, blue: c.2),
                                                  Color(red: c.0 * 0.7, green: c.1 * 0.7, blue: c.2 * 0.7)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 20, height: 20)
            }
            Divider().frame(height: 18).opacity(0.5)
            Image(systemName: "trash")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 20, height: 20)
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.white.opacity(0.18)))
        .padding(.bottom, 6)
    }
}

/// 演示素材：假窗口「季度数据报告」（框选/标注的对象；OCR/翻译等动画也复用）
private struct FakeReportWindow: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 4) {
                Circle().fill(Color(red: 1.00, green: 0.23, blue: 0.19)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 1.00, green: 0.80, blue: 0.00)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 0.20, green: 0.78, blue: 0.35)).frame(width: 7, height: 7)
                Spacer()
                Text("季度数据报告")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Color.clear.frame(width: 30, height: 7)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            VStack(alignment: .leading, spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.55)).frame(width: width * 0.40, height: 8)
                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.28)).frame(width: width * 0.72, height: 5)
                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.28)).frame(width: width * 0.60, height: 5)
                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.28)).frame(width: width * 0.66, height: 5)
            }
            .padding(10)
            Spacer()
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}

// ══════════════ 一键翻译剧本（⌥T 截屏翻译：框选→识别→自动翻→原文译文对照→复制）══════════════
private let translateScript = DemoScript(rows: [
    (s: 0.000, dur: 0.045, tap: nil),        // 入场
    (s: 0.100, dur: 0.014, tap: "press"),    // 停：按下
    (s: 0.380, dur: 0.100, tap: nil),        // 框选文字区域
    (s: 0.380, dur: 0.012, tap: nil),        // 停：松手 → 蒙层消失
    (s: 0.380, dur: 0.085, tap: nil),        // 识别中…（小卡；完成即自动开翻）
    (s: 0.500, dur: 0.050, tap: nil),        // 甩到结果卡「复制」圆钮（对照瞬出）
    (s: 0.500, dur: 0.014, tap: "copy"),     // 停：点复制 → ✓
])

// ── 一键翻译路径点表（框选同窗口文字，终点=翻译卡「复制」圆钮）──
private func translatePath(_ w: CGFloat, _ h: CGFloat) -> [(s: Double, pt: CGPoint)] {
    return [
        (s: 0.000, pt: CGPoint(x: w * 0.74, y: h * 0.86)),          // 入场起点
        (s: 0.100, pt: CGPoint(x: w * 0.245, y: h * 0.435)),        // 框选起点（文字左上）
        (s: 0.380, pt: CGPoint(x: w * 0.665, y: h * 0.545)),        // 框选终点（松手→提字）
        (s: 0.500, pt: CGPoint(x: w * 0.823, y: h * 0.114)),        // 翻译卡「复制」圆钮（夹屏后位置）
    ]
}

// ══════════════ 语音输入剧本（⌥V：底部中央录音胶囊 → 直打流式出字 → 说完了 → 识别中）══════════════
private let voiceScript = DemoScript(rows: [
    (s: 0.000, dur: 0.045, tap: nil),        // 入场
    (s: 0.100, dur: 0.020, tap: "press"),    // 停：按 ⌥V → 录音胶囊弹出
    (s: 0.100, dur: 0.220, tap: nil),        // 录音中：计时走 + 直打流式出字（s 不动）
    (s: 0.260, dur: 0.045, tap: nil),        // 甩到「说完了」
    (s: 0.260, dur: 0.014, tap: "done"),     // 停：点下 → 胶囊变识别态
    (s: 0.260, dur: 0.060, tap: nil),        // 识别中… → 关胶囊
])

// ── 语音输入路径点表（桌面中央按 ⌥V，终点=胶囊「说完了」按钮）──
private func voicePath(_ w: CGFloat, _ h: CGFloat) -> [(s: Double, pt: CGPoint)] {
    return [
        (s: 0.000, pt: CGPoint(x: w * 0.74, y: h * 0.86)),          // 入场起点
        (s: 0.100, pt: CGPoint(x: w * 0.46, y: h * 0.52)),          // 桌面中央按 ⌥V
        (s: 0.260, pt: CGPoint(x: w * 0.554, y: h * 0.823)),        // 胶囊「说完了」按钮
    ]
}

/// 语音输入演示打的这句话（直打流式逐字蹦出）
private let voiceMessage = "这行字是我用语音说的，一个字没打。"

// ══════════════ 快捷启动剧本（从头重写：空桌面停一拍 → 键帽 ⌘⌥A 按下 → Dock 方块跳两下 → 窗口弹出）══════════════
private let quickScript = DemoScript(rows: [
    (s: 0.000, dur: 0.045, tap: nil),        // 入场（空桌面，什么都没有）
    (s: 0.160, dur: 0.060, tap: nil),        // 甩到桌面中央，停一拍（看清空桌面）
    (s: 0.160, dur: 0.016, tap: "hotkey"),   // 按 ⌘⌥A（键帽下沉按下标识）
    (s: 0.160, dur: 0.220, tap: nil),        // 停：Dock 方块跳两下 → 窗口弹出 → 展示
])
// end = 0.341

private func quickPath(_ w: CGFloat, _ h: CGFloat) -> [(s: Double, pt: CGPoint)] {
    return [
        (s: 0.000, pt: CGPoint(x: w * 0.74, y: h * 0.86)),
        (s: 0.160, pt: CGPoint(x: w * 0.50, y: h * 0.68)),   // 空桌面中央
    ]
}

// ══════════════ APP 贴边收纳剧本（桌面原有窗口，其中竖长方形清单窗：
//    先点击操作 → 快拖贴边直接吸入 → 在报告窗继续操作 → 触碰边缘滑出 →
//    在滑出的窗口上操作 → 回报告窗点击 → 竖窗自动收回；独立 12s 循环）══════════════
private let demoTuckCycle = 12.0   // 贴边收纳专用循环（动作多）

private let tuckScript = DemoScript(rows: [
    (s: 0.000, dur: 0.045, tap: nil),        // 入场
    (s: 0.100, dur: 0.030, tap: nil),        // 甩到竖窗中部
    (s: 0.100, dur: 0.012, tap: "click"),    // 先点一下（做操作）
    (s: 0.140, dur: 0.020, tap: nil),        // 甩到竖窗标题栏
    (s: 0.140, dur: 0.012, tap: "press"),    // 按住标题栏
    (s: 0.480, dur: 0.055, tap: nil),        // 快拖贴边（干脆，0.66s）
    (s: 0.520, dur: 0.045, tap: nil),        // 贴边直接吸入，一气呵成（0.54s）
    (s: 0.520, dur: 0.020, tap: nil),        // 停：把手态
    (s: 0.640, dur: 0.060, tap: nil),        // 挪到报告窗（收纳后不碍事）
    (s: 0.640, dur: 0.012, tap: "click"),    // 点报告窗
    (s: 0.640, dur: 0.025, tap: nil),        // 停
    (s: 0.680, dur: 0.020, tap: nil),        // 甩报告窗另一处
    (s: 0.680, dur: 0.012, tap: "click"),    // 再点
    (s: 0.680, dur: 0.020, tap: nil),        // 停
    (s: 0.760, dur: 0.050, tap: nil),        // 挪回右缘触碰把手（不点击！）
    (s: 0.840, dur: 0.065, tap: nil),        // 触碰→窗口滑出贴边（0.78s）
    (s: 0.840, dur: 0.030, tap: nil),        // 甩到滑出的窗口上
    (s: 0.840, dur: 0.012, tap: "click"),    // 在窗口上点一下（做操作）
    (s: 0.840, dur: 0.025, tap: nil),        // 停
    (s: 0.940, dur: 0.060, tap: nil),        // 回到报告窗
    (s: 0.940, dur: 0.012, tap: "click"),    // 点报告窗（焦点离开竖窗）
    (s: 1.000, dur: 0.050, tap: nil),        // 竖窗自动收回（s 驱动滑回屏外）
    (s: 1.000, dur: 0.030, tap: nil),        // 停：把手态收尾
])
// end = 0.722（12s 循环 → 活动约 8.7s，展示 + 淡出约 3.9s）

// ── 贴边收纳路径点表 ──
private func tuckPath(_ w: CGFloat, _ h: CGFloat) -> [(s: Double, pt: CGPoint)] {
    return [
        (s: 0.000, pt: CGPoint(x: w * 0.74, y: h * 0.86)),
        (s: 0.100, pt: CGPoint(x: w * 0.68, y: h * 0.40)),   // 竖窗中部
        (s: 0.140, pt: CGPoint(x: w * 0.68, y: h * 0.20)),   // 竖窗标题栏
        (s: 0.480, pt: CGPoint(x: w - 63, y: h * 0.20)),     // 快拖到贴边
        (s: 0.520, pt: CGPoint(x: w - 63, y: h * 0.20)),     // 原地（吸入）
        (s: 0.640, pt: CGPoint(x: w * 0.30, y: h * 0.45)),   // 报告窗
        (s: 0.680, pt: CGPoint(x: w * 0.38, y: h * 0.55)),   // 报告窗另一处
        (s: 0.760, pt: CGPoint(x: w - 6, y: h * 0.42)),      // 右缘触碰把手
        (s: 0.840, pt: CGPoint(x: w - 63, y: h * 0.40)),     // 滑出的窗口上
        (s: 0.940, pt: CGPoint(x: w * 0.30, y: h * 0.45)),   // 回报告窗
        (s: 1.000, pt: CGPoint(x: w * 0.30, y: h * 0.45)),   // 原地（点击+自动收回）
    ]
}

// ── 贴边收纳把手状态（t=弹出量 fade=可见度）：吸入后出现 → 滑出时淡出 → 自动收回后再现 ──
private func tuckHandle(s: Double) -> (t: Double, fade: Double) {
    if s < 0.520 { return (0, 0) }
    if s < 0.760 { return (demoPop(clamp01((s - 0.520) / 0.020)), 1.0) }
    if s < 0.840 { return (1.0, max(1 - clamp01((s - 0.760) / 0.080), 0)) }   // 滑出时淡出
    if s < 0.940 { return (0, 0) }                                            // 窗口贴边，把手隐藏
    return (demoPop(clamp01((s - 0.940) / 0.020)), 1.0)                       // 自动收回后把手再现
}

// ══════════════ OCR 提字演示 ══════════════
// 框住窗口两行真文字 → 松手（蒙层消失）→ 识别卡弹出（识别中…→结果与窗口同文）
// → 甩到「复制」点下 → ✓ 已复制。活动段短，独立短循环。

private let demoShortCycle = 5.6   // OCR/翻译/语音等短剧本共用循环

struct OcrDemo: View {
    init() { _demoStart = State(initialValue: Date()) }   // 每次悬停进入都从剧本第 0 帧放起（不会撞上上一轮的尾巴）
    @State private var demoStart: Date?
    var body: some View {
        TimelineView(.animation) { ctx in
            let p = demoPhase(ctx.date, from: demoStart, cycle: demoShortCycle)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                // 唯一自变量：弧长 s → 光标位置 → 一切画面元素
                let s = ocrScript.arc(p)
                let pos = pathPoint(s, pts: ocrPath(w, h))
                let end = ocrScript.end
                let done = p >= end               // 点完复制 = ✓ 已复制
                let tap = ocrScript.tap(p)

                // 选区（框住窗口两行文字）：s∈[0.100,0.380] 拖拽段线性派生
                let sx = w * 0.245, sy = h * 0.435
                let ex = w * 0.665, ey = h * 0.545
                let dragU = clamp01((s - 0.100) / (0.380 - 0.100))
                let selW = (ex - sx) * CGFloat(dragU)
                let selH = (ey - sy) * CGFloat(dragU)

                // 蒙层只在按下→松手期间（松手即揭底出卡）
                let dragging = s >= 0.100 && s < 0.380

                // 识别卡：松手后 spring 弹出；结果在光标开始甩向「复制」时瞬出
                let releaseP = ocrScript.pAt(0.380)
                let cardPop = p >= releaseP + 0.012
                    ? demoPop(clamp01((p - releaseP - 0.012) / 0.035)) : 0.0
                let recognizing = p >= releaseP && s <= 0.380

                // 收尾淡出（只淡叠加物，底层桌面恒定 → 首尾帧一致）
                let outFade = p < 0.860 ? 1.0
                    : max(1 - (p - 0.860) / 0.070, 0)

                ZStack {
                    // ═══ 底：Mac 桌面 + 带真文字的窗口 ═══
                    MacDesktop {
                        FakeTextWindow(width: w * 0.52, height: h * 0.36)
                            .position(x: w * 0.46, y: h * 0.48)
                    }

                    // ═══ 蒙层 + 选区框（拖拽期间）═══
                    if dragging {
                        demoMask(w: w, h: h, sx: sx, sy: sy, sw: selW, sh: selH)
                        demoSelectionRect(sx: sx, sy: sy, sw: selW, sh: selH)
                    }

                    // ═══ 识别卡（锚在菜单栏 🖊 正下方，带小箭头指向 logo；
                    // ═══ 贴右缘时夹屏 + 箭头补偿——照抄 OcrResultPanel 行为）═══
                    if cardPop > 0 {
                        let logoX = w - 80    // 模拟菜单栏右侧组 🖊 中心（wifi/电池/放大镜之前）
                        // 识别中=小卡（0.30w×0.18h）；结果=大卡（0.44w×0.26h，高度=内容实高零空洞）
                        let cardW: CGFloat = recognizing ? w * 0.30 : w * 0.44
                        let cardH: CGFloat = recognizing ? h * 0.18 : h * 0.26
                        let cardCx = min(logoX, w - 12 - cardW / 2)   // 贴边夹屏
                        let arrowDx = logoX - cardCx                  // 夹屏后箭头仍对准 logo
                        Group {
                            if recognizing {
                                demoRunningCard(w: w, h: h, p: p, arrowDx: arrowDx)
                            } else {
                                ocrResultCard(w: w, h: h, copied: done, arrowDx: arrowDx)
                            }
                        }
                        .scaleEffect(CGFloat(min(cardPop, 1.06)), anchor: .top)
                        .opacity(Double(min(cardPop, 1)))
                        .opacity(outFade)
                        .position(x: cardCx, y: 22 + cardH / 2)   // 顶 = 菜单栏 16 + gap 6
                    }

                    // ═══ 鼠标光标 ═══
                    demoCursor(pos: pos, tap: tap, p: p, end: end)
                }
                .clipped()
            }
        }
    }

    // 蒙层/选区已抽全局 demoMask / demoSelectionRect（翻译动画共用）

    // 识别结果卡（照抄 OcrCardView 布局 → 示意 0.44w×0.26h）：
    // 头部[识别结果·段数·Spacer·复制圆钮·翻译·关闭圆钮] + Bob 式方向栏 + 分段正文
    private func ocrResultCard(w: CGFloat, h: CGFloat, copied: Bool, arrowDx: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Label("识别结果", systemImage: "doc.text.viewfinder")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("2 段")
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                // 复制圆钮（点下变 ✓ 绿）
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(copied ? Color.green : .white.opacity(0.7))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                Label("翻译", systemImage: "globe")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.white.opacity(0.85))
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            // 方向栏：自动·中文 ⇄ 自动·英语（下拉小箭头）
            HStack(spacing: 5) {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 6.5, weight: .semibold))
                    Text("自动 · 中文")
                        .font(.system(size: 9, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.65))
                HStack(spacing: 3) {
                    Text("自动 · 英语")
                        .font(.system(size: 9, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                Spacer()
            }
            .padding(.horizontal, 9).padding(.bottom, 6)
            // 分段正文（与窗口同文 = 识别闭环；紧贴方向栏，不留空洞）
            VStack(alignment: .leading, spacing: 7) {
                Text("本季度营收 1,284 万元，环比增长 23%。")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.white.opacity(0.88))
                Text("毛利率 41.6%，符合年初预期。")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.white.opacity(0.88))
            }
            .padding(.horizontal, 9).padding(.top, 2)
        }
        .frame(width: w * 0.44, height: h * 0.26)
        .background(RoundedRectangle(cornerRadius: 8).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
        .overlay(alignment: .top) {
            ArrowTip()
                .fill(.ultraThinMaterial)
                .overlay(ArrowTip().stroke(Color.white.opacity(0.15), lineWidth: 1))
                .frame(width: 11, height: 6)
                .offset(x: arrowDx, y: -5)
        }
    }
}

// ══════════════ 一键翻译演示 ══════════════
// ⌥T 截屏翻译：框选窗口文字 → 松手 → 识别小卡 → 翻译卡（原文灰字/分界线/译文白字对照）
// → 点复制 ✓。卡片照抄 OcrCardView 翻译模式（v20 拍板：识别完直接对照无需二次点击）。

struct TranslateDemo: View {
    init() { _demoStart = State(initialValue: Date()) }   // 每次悬停进入都从剧本第 0 帧放起（不会撞上上一轮的尾巴）
    @State private var demoStart: Date?
    var body: some View {
        TimelineView(.animation) { ctx in
            let p = demoPhase(ctx.date, from: demoStart, cycle: demoShortCycle)   // 与 OCR 同 5.6s 短循环
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                // 唯一自变量：弧长 s → 光标位置 → 一切画面元素
                let s = translateScript.arc(p)
                let pos = pathPoint(s, pts: translatePath(w, h))
                let end = translateScript.end
                let done = p >= end
                let tap = translateScript.tap(p)

                // 选区（框住窗口两行文字）：s∈[0.100,0.380] 拖拽段线性派生
                let sx = w * 0.245, sy = h * 0.435
                let ex = w * 0.665, ey = h * 0.545
                let dragU = clamp01((s - 0.100) / (0.380 - 0.100))
                let selW = (ex - sx) * CGFloat(dragU)
                let selH = (ey - sy) * CGFloat(dragU)

                let dragging = s >= 0.100 && s < 0.380

                // 卡片：松手后 spring 弹出；识别完成（光标开甩）对照瞬出
                let releaseP = translateScript.pAt(0.380)
                let cardPop = p >= releaseP + 0.012
                    ? demoPop(clamp01((p - releaseP - 0.012) / 0.035)) : 0.0
                let recognizing = p >= releaseP && s <= 0.380

                let outFade = p < 0.860 ? 1.0
                    : max(1 - (p - 0.860) / 0.070, 0)

                ZStack {
                    // ═══ 底：Mac 桌面 + 带真文字的窗口 ═══
                    MacDesktop {
                        FakeTextWindow(width: w * 0.52, height: h * 0.36)
                            .position(x: w * 0.46, y: h * 0.48)
                    }

                    // ═══ 蒙层 + 选区框（拖拽期间）═══
                    if dragging {
                        demoMask(w: w, h: h, sx: sx, sy: sy, sw: selW, sh: selH)
                        demoSelectionRect(sx: sx, sy: sy, sw: selW, sh: selH)
                    }

                    // ═══ 翻译卡（锚 🖊 正下方；识别中=小卡，随后=原文/译文对照大卡）═══
                    if cardPop > 0 {
                        let logoX = w - 80
                        let cardW: CGFloat = recognizing ? w * 0.30 : w * 0.48
                        let cardH: CGFloat = recognizing ? h * 0.18 : h * 0.42
                        let cardCx = min(logoX, w - 12 - cardW / 2)   // 贴边夹屏
                        let arrowDx = logoX - cardCx                  // 夹屏后箭头仍对准 logo
                        Group {
                            if recognizing {
                                demoRunningCard(w: w, h: h, p: p, arrowDx: arrowDx)
                            } else {
                                translateCard(w: w, h: h, copied: done, arrowDx: arrowDx)
                            }
                        }
                        .scaleEffect(CGFloat(min(cardPop, 1.06)), anchor: .top)
                        .opacity(Double(min(cardPop, 1)))
                        .opacity(outFade)
                        .position(x: cardCx, y: 22 + cardH / 2)
                    }

                    // ═══ 鼠标光标 ═══
                    demoCursor(pos: pos, tap: tap, p: p, end: end)
                }
                .clipped()
            }
        }
    }

    // 翻译结果卡（照抄 OcrCardView 翻译模式 → 示意 0.48w×0.42h）：
    // 头部[globe·翻译结果·段数·复制圆钮·原文·关闭] + 方向栏(⇄方块/重试/eye) + 分界线
    // + 逐段对照：原文灰小字 → 细分界线 → 译文白字
    private func translateCard(w: CGFloat, h: CGFloat, copied: Bool, arrowDx: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Label("翻译结果", systemImage: "globe")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Text("2 段")
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.4))
                Spacer()
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(copied ? Color.green : .white.opacity(0.7))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.12)))
                Label("原文", systemImage: "doc.text")
                    .font(.system(size: 8.5))
                    .foregroundStyle(.white.opacity(0.85))
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 16, height: 16)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            // 方向栏：自动·中文 ⇄(方块钮) 自动·英语▾ … 右侧重试+eye（翻译模式专属）
            HStack(spacing: 5) {
                HStack(spacing: 3) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 6.5, weight: .semibold))
                    Text("自动 · 中文")
                        .font(.system(size: 9, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 7.5, weight: .bold))
                    .frame(width: 16, height: 12)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                    .foregroundStyle(.white.opacity(0.65))
                HStack(spacing: 3) {
                    Text("自动 · 英语")
                        .font(.system(size: 9, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 6, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(Capsule().fill(Color.white.opacity(0.1)))
                Spacer()
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.6))
                Image(systemName: "eye")
                    .font(.system(size: 8))
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.horizontal, 9).padding(.bottom, 5)
            Divider().opacity(0.25)
            // 逐段对照（原文与窗口同文 = 识别闭环）
            VStack(alignment: .leading, spacing: 7) {
                translateSegment(orig: "本季度营收 1,284 万元，环比增长 23%。",
                                 trans: "Q3 revenue: RMB 12.84M, up 23% YoY.")
                translateSegment(orig: "毛利率 41.6%，符合年初预期。",
                                 trans: "Gross margin 41.6%, on track.")
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
        }
        .frame(width: w * 0.48, height: h * 0.42)
        .background(RoundedRectangle(cornerRadius: 8).fill(.ultraThinMaterial))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
        .shadow(color: .black.opacity(0.4), radius: 10, y: 4)
        .overlay(alignment: .top) {
            ArrowTip()
                .fill(.ultraThinMaterial)
                .overlay(ArrowTip().stroke(Color.white.opacity(0.15), lineWidth: 1))
                .frame(width: 11, height: 6)
                .offset(x: arrowDx, y: -5)
        }
    }

    // 单段对照：原文小灰字 + 细分界线 + 译文（照抄 OcrCardView 对照段）
    private func translateSegment(orig: String, trans: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(orig)
                .font(.system(size: 8))
                .foregroundStyle(.white.opacity(0.55))
            Rectangle()
                .fill(Color.white.opacity(0.18))
                .frame(height: 1)
            Text(trans)
                .font(.system(size: 9))
                .foregroundStyle(.white.opacity(0.9))
        }
    }
}

// ══════════════ 语音输入演示 ══════════════
// 照抄 VoiceHUD：底部中央胶囊（红点脉动+计时+「已出 N 字」绿字直打流式+说完了/不识别）
// → 点「说完了」→ 胶囊变「识别中…」→ 关掉；备忘录里字已打完（直打进前台 app 的示意）。

struct VoiceDemo: View {
    init() { _demoStart = State(initialValue: Date()) }   // 每次悬停进入都从剧本第 0 帧放起（不会撞上上一轮的尾巴）
    @State private var demoStart: Date?
    var body: some View {
        TimelineView(.animation) { ctx in
            let p = demoPhase(ctx.date, from: demoStart, cycle: demoShortCycle)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                // 唯一自变量：弧长 s → 光标位置 → 一切画面元素
                let s = voiceScript.arc(p)
                let pos = pathPoint(s, pts: voicePath(w, h))
                let end = voiceScript.end
                let tap = voiceScript.tap(p)

                let pressP = voiceScript.pAt(0.100)   // 按 ⌥V 完成 = 胶囊弹出
                let doneP = voiceScript.pAt(0.260)    // 点「说完了」时刻

                // 录音胶囊：按下 spring 弹出 → 点「说完了」变识别态 → end 后关掉
                let capIn = p >= pressP
                    ? demoPop(clamp01((p - pressP) / 0.030)) : 0.0
                let recognizing = p >= doneP
                // 直打流式：按下后 0.025p 出首字，0.185p 内 17 字出完
                let typeU = clamp01((p - (pressP + 0.025)) / 0.185)
                let n = voiceMessage.count
                let shown = String(voiceMessage.prefix(Int(Double(n) * typeU)))
                let injN = Int(Double(n) * typeU)

                // 计时 0:00 → 0:04（录音段内线性走）
                let secs = min(Int((p - pressP) / max(doneP - pressP, 0.001) * 4), 4)
                // 红点脉动（真实 0.7s 循环 = 0.125p）：0→1→0 平滑
                let pulseK = 0.5 - 0.5 * cos(p * 16.0 * .pi)

                // 收尾淡出（窗口文字+胶囊；底层桌面恒定 → 首尾帧一致）
                let outFade = p < 0.860 ? 1.0
                    : max(1 - (p - 0.860) / 0.070, 0)
                // 胶囊在 end+0.06 后关闭（识别完整体关掉）
                let capFade = p >= end + 0.060
                    ? max(1 - (p - end - 0.060) / 0.025, 0) : 1.0

                ZStack {
                    // ═══ 底：Mac 桌面 + 备忘录（流式打字）═══
                    MacDesktop {
                        FakeNoteWindow(width: w * 0.52, height: h * 0.30, typed: shown)
                            .position(x: w * 0.46, y: h * 0.42)
                            .opacity(outFade)
                    }

                    // ═══ 录音/识别胶囊（底部中央，Dock 之上；照抄 VoiceHUD）═══
                    if capIn > 0 && capFade > 0.01 {
                        Group {
                            if recognizing {
                                // 识别态：转圈 + 识别中…
                                HStack(spacing: 6) {
                                    Circle()
                                        .trim(from: 0, to: 0.65)
                                        .stroke(Color.secondary,
                                                style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                                        .frame(width: 12, height: 12)
                                        .rotationEffect(.degrees(p * 720))
                                    Text("识别中…")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 13).padding(.vertical, 9)
                            } else {
                                // 录音态：红点脉动 + 计时 + 出字进度 + 说完了/不识别
                                HStack(spacing: 8) {
                                    Circle().fill(Color.red)
                                        .frame(width: 9, height: 9)
                                        .scaleEffect(1 + 0.45 * pulseK)
                                        .opacity(1 - 0.5 * pulseK)
                                    Text("0:\(secs)")
                                        .font(.system(size: 11, weight: .medium))
                                        .monospacedDigit()
                                        .frame(width: 26, alignment: .leading)
                                    Text(injN > 0 ? "已出 \(injN) 字" : "任意键结束")
                                        .font(.system(size: 9))
                                        .foregroundStyle(injN > 0 ? Color.green : Color.secondary)
                                    Text("说完了")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 9).padding(.vertical, 4)
                                        .background(Capsule().fill(Color(nsColor: .controlAccentColor)))
                                    Text("不识别")
                                        .font(.system(size: 10))
                                        .padding(.horizontal, 9).padding(.vertical, 4)
                                        .background(Capsule().strokeBorder(Color.primary.opacity(0.2)))
                                }
                                .padding(.horizontal, 11).padding(.vertical, 8)
                            }
                        }
                        .background(RoundedRectangle(cornerRadius: 10)
                            .fill(Color(nsColor: .windowBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.primary.opacity(0.12)))
                        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                        .scaleEffect(CGFloat(min(capIn, 1.06)), anchor: .bottom)
                        .opacity(Double(min(capIn, 1)) * capFade * outFade)
                        .position(x: w / 2, y: h - 40 - 16)   // 底部中央，Dock 之上
                    }

                    // ═══ 鼠标光标 ═══
                    demoCursor(pos: pos, tap: tap, p: p, end: end)
                }
                .clipped()
            }
        }
    }
}

// ══════════════ 快捷启动演示（从头重写：空桌面 → 键帽下沉按下 → Dock 方块跳两下 → 窗口弹出）══════════════
struct QuickLaunchDemo: View {
    init() { _demoStart = State(initialValue: Date()) }   // 每次悬停进入都从剧本第 0 帧放起（不会撞上上一轮的尾巴）
    @State private var demoStart: Date?
    var body: some View {
        TimelineView(.animation) { ctx in
            let p = demoPhase(ctx.date, from: demoStart, cycle: demoShortCycle)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                // 唯一自变量：弧长 s → 光标位置 → 一切画面元素
                let s = quickScript.arc(p)
                let pos = pathPoint(s, pts: quickPath(w, h))
                let end = quickScript.end
                let tap = quickScript.tap(p)

                let pressP = quickScript.pAt(0.160)   // 按 ⌘⌥A 时刻 = app 启动
                let launched = p >= pressP

                // 键帽组：pressP 前一瞬弹出 → pressP 时刻下沉按住（按下感）→ +0.16p 淡出
                let keycapIn = p >= pressP - 0.006
                let keycapPop = keycapIn ? demoPop(clamp01((p - (pressP - 0.006)) / 0.020)) : 0.0
                let keyDown = p >= pressP
                let keycapFade = p >= pressP + 0.160
                    ? max(1 - (p - (pressP + 0.160)) / 0.020, 0) : 1.0

                // Dock 方块跳两下：pressP+0.01 起 0.25p 两跳后落回
                let hopU = clamp01((p - pressP - 0.010) / 0.250)
                let hopY = -abs(sin(Double(hopU) * 2 * .pi)) * 13.0
                // 跳块盖在 Dock 第 3 块（绿色）上：Dock 总宽 199，块 i 中心 = (w-199)/2+18+i*26，y = h-21
                let hopX = (w - 199) / 2 + 18 + 2 * 26

                // 窗口弹出：第一跳顶点后出现，中心 scale 弹出 + 淡入
                let launchT = p >= pressP + 0.080
                    ? demoPop(clamp01((p - (pressP + 0.080)) / 0.050)) : 0.0

                // 收尾淡出（窗口；底层桌面恒定 → 首尾帧一致）
                let outFade = p < 0.860 ? 1.0
                    : max(1 - (p - 0.860) / 0.070, 0)

                ZStack {
                    // ═══ 底：Mac 桌面（空桌面，启动前什么都没有）═══
                    MacDesktop { Color.clear }

                    // ═══ 弹出的窗口（中心弹出 + 淡入）═══
                    if launchT > 0.01 {
                        FakeNoteWindow(width: w * 0.44, height: h * 0.34, typed: "会议纪要 · 11 月 15 日")
                            .scaleEffect(CGFloat(0.5 + 0.5 * launchT))
                            .opacity(Double(min(launchT * 1.8, 1)) * outFade)
                            .position(x: w * 0.50, y: h * 0.44)
                    }

                    // ═══ Dock 方块跳两下（盖在原块上跳，跳完落回重合）═══
                    if launched && hopU > 0 && hopU < 1.0 {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.78, blue: 0.35),
                                                          Color(red: 0.14, green: 0.55, blue: 0.25)],
                                                 startPoint: .top, endPoint: .bottom))
                            .frame(width: 20, height: 20)
                            .offset(y: CGFloat(hopY))
                            .position(x: hopX, y: h - 21)
                            .opacity(outFade)
                    }

                    // ═══ 键帽组 ⌘⌥A（按下标识：出现 → 下沉按住 → 淡出）═══
                    if keycapIn && keycapFade > 0.01 {
                        HStack(spacing: 5) {
                            quickKey("⌘")
                            quickKey("⌥")
                            quickKey("A")
                        }
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(Color(nsColor: .controlAccentColor)
                                .opacity(keyDown ? 1 : 0.4), lineWidth: 2))
                        .scaleEffect(CGFloat(min(keycapPop, 1.06)) * (keyDown ? 0.90 : 1.0))
                        .opacity(Double(min(keycapPop * 2, 1)) * keycapFade)
                        .position(x: pos.x, y: pos.y - 46)
                    }

                    // ═══ 鼠标光标 ═══
                    demoCursor(pos: pos, tap: tap, p: p, end: end)
                }
                .clipped()
            }
        }
    }
}

/// 快捷启动键帽组里的单个键帽（黑底白字方块键）
private func quickKey(_ label: String) -> some View {
    Text(label)
        .font(.system(size: 15, weight: .semibold, design: .monospaced))
        .foregroundStyle(.white)
        .frame(width: 30, height: 30)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color.black.opacity(0.85)))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(Color.white.opacity(0.35)))
}

// ── 贴边收纳竖窗 x 分段派生（唯一自变量 s）：初始 → 快拖 → 贴边直吸 → 把手态 → 触碰滑出贴边 → 焦点离开自动收回 ──
private func tuckWinX(s: Double, w: CGFloat) -> CGFloat {
    if s < 0.140 { return w * 0.68 }
    if s < 0.480 { return w * 0.68 + ((w - 63) - w * 0.68) * CGFloat(clamp01((s - 0.140) / 0.340)) }
    if s < 0.520 { return (w - 63) + ((w + 63) - (w - 63)) * CGFloat(clamp01((s - 0.480) / 0.040)) }
    if s < 0.760 { return w + 63 }                               // 完全出屏，把手态
    if s < 0.840 { return (w + 63) + ((w - 63) - (w + 63)) * CGFloat(clamp01((s - 0.760) / 0.080)) }
    if s < 0.940 { return w - 63 }                               // 滑出后贴边停着
    if s < 1.000 { return (w - 63) + ((w + 63) - (w - 63)) * CGFloat(clamp01((s - 0.940) / 0.060)) } // 焦点离开自动收回
    return w + 63
}

// ══════════════ APP 贴边收纳演示（竖清单窗：点击→快拖直吸→报告窗操作→触碰滑出→操作→回报告窗自动收回）══════════════
struct TuckDemo: View {
    init() { _demoStart = State(initialValue: Date()) }   // 每次悬停进入都从剧本第 0 帧放起（不会撞上上一轮的尾巴）
    @State private var demoStart: Date?
    var body: some View {
        TimelineView(.animation) { ctx in
            let p = demoPhase(ctx.date, from: demoStart, cycle: demoTuckCycle)
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let s = tuckScript.arc(p)
                let pos = pathPoint(s, pts: tuckPath(w, h))
                let end = tuckScript.end
                let tap = tuckScript.tap(p)

                let winW = w * 0.26          // 竖长方形清单窗（窄高，方便贴边）
                let winH = h * 0.52
                let winX = tuckWinX(s: s, w: w)
                let winY = h * 0.42
                // 把手三态：吸入后出现 → 触碰滑出时淡出 → 焦点离开自动收回后再现
                let handle = tuckHandle(s: s)
                // 触碰把手瞬间的高亮（表达「触碰不是点击」）
                let handleGlow = s >= 0.740 && s < 0.800
                // 吸附提示：拖近右缘时窗口 accent 描边 + 右缘光条（吸入段/触碰段各亮一次）
                let snapHint = s >= 0.420 && s < 0.520
                let edgeHint = (s >= 0.420 && s < 0.560) || (s >= 0.720 && s < 0.800)

                let outFade = p < 0.860 ? 1.0
                    : max(1 - (p - 0.860) / 0.070, 0)

                ZStack {
                    // ═══ 底：Mac 桌面 + 报告窗（常驻工作窗）+ 竖长方形清单窗 ═══
                    MacDesktop {
                        FakeReportWindow(width: w * 0.48, height: h * 0.40)
                            .position(x: w * 0.28, y: h * 0.46)
                            .opacity(outFade)
                        FakeListWindow(width: winW, height: winH)
                            .overlay(RoundedRectangle(cornerRadius: 7)
                                .strokeBorder(Color(nsColor: .controlAccentColor)
                                    .opacity(snapHint ? 0.9 : 0), lineWidth: 2))
                            .position(x: winX, y: winY)
                            .opacity(outFade)
                    }

                    // ═══ 右缘热区光条（吸附/触碰触发提示）═══
                    if edgeHint {
                        Rectangle()
                            .fill(Color(nsColor: .controlAccentColor).opacity(0.30))
                            .frame(width: 3, height: h)
                            .position(x: w - 1.5, y: h / 2)
                            .opacity(outFade)
                    }

                    // ═══ 收纳把手（右缘竖条 + app 图标，触碰时 accent 高亮）═══
                    if handle.t > 0 && handle.fade > 0.01 {
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(LinearGradient(colors: [Color(red: 0.20, green: 0.55, blue: 0.95),
                                                              Color(red: 0.13, green: 0.36, blue: 0.64)],
                                                     startPoint: .top, endPoint: .bottom))
                                .frame(width: 18, height: 18)
                            Capsule()
                                .fill(Color.white.opacity(0.55))
                                .frame(width: 3, height: 26)
                        }
                        .padding(.vertical, 6).padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 9)
                            .fill(Color(nsColor: .windowBackgroundColor).opacity(0.85)))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(Color.primary.opacity(0.18)))
                        .overlay(RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(Color(nsColor: .controlAccentColor)
                                .opacity(handleGlow ? 0.9 : 0), lineWidth: 2))
                        .shadow(color: .black.opacity(0.30), radius: 5, y: 2)
                        .scaleEffect(CGFloat(min(handle.t, 1.08)), anchor: .trailing)
                        .opacity(Double(min(handle.t, 1)) * handle.fade * outFade)
                        .position(x: w - 13, y: winY)
                    }

                    // ═══ 鼠标光标 ═══
                    demoCursor(pos: pos, tap: tap, p: p, end: end)
                }
                .clipped()
            }
        }
    }
}

/// 演示素材：竖长方形假窗口「任务清单」（贴边收纳主角：窄高比例，竖排清单条目）
private struct FakeListWindow: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(Color(red: 1.00, green: 0.23, blue: 0.19)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 1.00, green: 0.80, blue: 0.00)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 0.20, green: 0.78, blue: 0.35)).frame(width: 7, height: 7)
                Spacer()
                Text("任务清单")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Color.clear.frame(width: 30, height: 7)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            VStack(alignment: .leading, spacing: 9) {
                ForEach(0..<7, id: \.self) { i in
                    HStack(spacing: 6) {
                        Circle().stroke(Color.white.opacity(0.45), lineWidth: 1.2)
                            .frame(width: 8, height: 8)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white.opacity(i % 2 == 0 ? 0.55 : 0.30))
                            .frame(width: width * (i % 3 == 0 ? 0.62 : 0.48), height: 6)
                    }
                }
            }
            .padding(.leading, 14).padding(.trailing, 10).padding(.top, 14)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}

/// 演示素材：假备忘录窗口（语音输入对象：空文本区 + 流式打出的字 + 竖线光标）
private struct FakeNoteWindow: View {
    let width: CGFloat
    let height: CGFloat
    let typed: String   // 已打出的文字（流式增长）

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(Color(red: 1.00, green: 0.23, blue: 0.19)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 1.00, green: 0.80, blue: 0.00)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 0.20, green: 0.78, blue: 0.35)).frame(width: 7, height: 7)
                Spacer()
                Text("备忘录")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Color.clear.frame(width: 30, height: 7)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            HStack(alignment: .center, spacing: 1) {
                Text(typed)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.88))
                Rectangle()
                    .fill(Color(nsColor: .controlAccentColor))
                    .frame(width: 1.5, height: 14)
            }
            .padding(.horizontal, 12).padding(.top, 16)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}

/// 演示素材：带真文字的假窗口「季度数据报告」（OCR 提字对象：两行可读文字）
private struct FakeTextWindow: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Circle().fill(Color(red: 1.00, green: 0.23, blue: 0.19)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 1.00, green: 0.80, blue: 0.00)).frame(width: 7, height: 7)
                Circle().fill(Color(red: 0.20, green: 0.78, blue: 0.35)).frame(width: 7, height: 7)
                Spacer()
                Text("季度数据报告")
                    .font(.system(size: 8, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Color.clear.frame(width: 30, height: 7)
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.55))
            VStack(alignment: .leading, spacing: 8) {
                Text("本季度营收 1,284 万元")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.primary.opacity(0.88))
                Text("环比增长 23%，毛利率 41.6%")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.72))
            }
            .padding(.leading, 22).padding(.trailing, 12).padding(.top, 16)
            Spacer(minLength: 0)
        }
        .frame(width: width, height: height)
        .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .windowBackgroundColor).opacity(0.92)))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }
}

// ══════════════ 基础图形 ══════════════

/// 经典 macOS 光标箭头（白色填充黑描边，顶点在原点）
struct MacCursor: View {
    var body: some View {
        ZStack {
            CursorPath().fill(.white)
            CursorPath().stroke(.black, lineWidth: 1)
        }
    }
}

struct CursorPath: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 13.0
        let sy = rect.height / 19.0
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * sx, y: y * sy)
        }
        var p = Path()
        p.move(to: pt(0, 0))
        p.addLine(to: pt(0, 16))
        p.addLine(to: pt(3.5, 12.5))
        p.addLine(to: pt(6, 18))
        p.addLine(to: pt(8.5, 17))
        p.addLine(to: pt(6.2, 11.5))
        p.addLine(to: pt(11, 11))
        p.closeSubpath()
        return p
    }
}

/// 从 from 指向 to 的箭头：progress 控制线画到哪，>0.96 时箭头头出现
struct ArrowShape: Shape {
    let from: CGPoint
    let to: CGPoint
    let progress: Double

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let c = CGFloat(min(max(progress, 0), 1))
        let tipX = from.x + (to.x - from.x) * c
        let tipY = from.y + (to.y - from.y) * c
        let tip = CGPoint(x: tipX, y: tipY)
        path.move(to: from)
        path.addLine(to: tip)
        if progress > 0.96 {
            let dx = to.x - from.x
            let dy = to.y - from.y
            let ang = CGFloat(atan2(dy, dx))
            let head = CGFloat(11)
            let back1 = ang - 0.42
            let back2 = ang + 0.42
            let a1 = CGPoint(x: tip.x - head * cos(back1),
                             y: tip.y - head * sin(back1))
            let a2 = CGPoint(x: tip.x - head * cos(back2),
                             y: tip.y - head * sin(back2))
            path.move(to: a1)
            path.addLine(to: tip)
            path.addLine(to: a2)
        }
        return path
    }
}
