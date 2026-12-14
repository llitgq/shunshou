import SwiftUI

// ═══ 查找大文件：squarified treemap 可视化 ═══
// 算法=Bruls, Huizing & van Wijk (2000) squarified treemap（公开论文，自实现）：
//   按大小降序贪心攒行，加入下一块使行内最大宽高比不变差就继续，否则把当前行沿短边铺出、剩余区域递归。
// 绘制=SwiftUI Canvas（万级矩形无压力）；点击命中=矩形数组直接 contains 判断。

struct TreemapItem {
    let node: BFNode
    let rect: CGRect
}

enum Squarify {
    /// 对一组子节点在给定区域内做 squarified 布局。size=0 的项不参与（占比为零）。
    static func layout(children: [BFNode], in rect: CGRect) -> [TreemapItem] {
        let sizes = children.filter { $0.subtreeSize > 0 }.sorted { $0.subtreeSize > $1.subtreeSize }
        guard !sizes.isEmpty, rect.width >= 1, rect.height >= 1 else { return [] }
        let total = sizes.reduce(0.0) { $0 + Double($1.subtreeSize) }
        guard total > 0 else { return [] }
        let scale = Double(rect.width) * Double(rect.height) / total

        var rects: [TreemapItem] = []
        rects.reserveCapacity(sizes.count)
        var rest = rect
        var idx = 0
        while idx < sizes.count {
            let w = Double(min(rest.width, rest.height))
            guard w > 0 else { break }
            // 贪心攒行：厚=h=行面积/短边；块宽=块面积/h；worst=max(块宽/h, h/块宽)
            var rowArea = 0.0
            var bestWorst = Double.infinity
            var bestEnd = idx
            var bestThick = 0.0
            var j = idx
            while j < sizes.count {
                let candArea = Double(sizes[j].subtreeSize) * scale
                let newArea = rowArea + candArea
                let h = newArea / w
                guard h > 0, h.isFinite else { break }
                var worst = 0.0
                for k in idx...j {
                    let wi = Double(sizes[k].subtreeSize) * scale / h
                    worst = max(worst, max(wi / h, h / wi))
                }
                if worst <= bestWorst {
                    bestWorst = worst
                    bestEnd = j + 1
                    bestThick = h
                    rowArea = newArea
                    j += 1
                } else {
                    break
                }
            }
            // 铺行 [idx, bestEnd) 厚 bestThick 沿剩余区域短边
            let row = sizes[idx..<bestEnd]
            if rest.width >= rest.height {
                // 短边=高 → 行竖排在左缘（厚度向右扩展）
                let rw = CGFloat(min(bestThick, Double(rest.width)))
                var yy = rest.minY
                for it in row {
                    let ih = Double(it.subtreeSize) * scale / bestThick
                    rects.append(TreemapItem(node: it, rect: CGRect(x: rest.minX, y: yy, width: rw, height: CGFloat(ih))))
                    yy += CGFloat(ih)
                }
                rest = CGRect(x: rest.minX + rw, y: rest.minY,
                              width: max(0, rest.width - rw), height: rest.height)
            } else {
                // 短边=宽 → 行横排在顶缘（厚度向下扩展）
                let rh = CGFloat(min(bestThick, Double(rest.height)))
                var xx = rest.minX
                for it in row {
                    let iw = Double(it.subtreeSize) * scale / bestThick
                    rects.append(TreemapItem(node: it, rect: CGRect(x: xx, y: rest.minY, width: CGFloat(iw), height: rh)))
                    xx += CGFloat(iw)
                }
                rest = CGRect(x: rest.minX, y: rest.minY + rh,
                              width: rest.width, height: max(0, rest.height - rh))
            }
            idx = bestEnd
        }
        return rects
    }
}

// ─── treemap 视图 ───
struct TreemapView: View {
    let node: BFNode
    let selected: BFNode?
    let onTap: (BFNode) -> Void
    let onDoubleTap: (BFNode) -> Void

    var body: some View {
        GeometryReader { geo in
            let frame = CGRect(origin: .zero, size: geo.size)
            let items = Squarify.layout(children: node.children, in: frame)
            ZStack(alignment: .center) {
                if node.children.isEmpty {
                    Text("此层级没有可见内容").font(.system(size: 12)).foregroundStyle(.tertiary)
                } else {
                    canvas(items: items, size: geo.size)
                }
            }
        }
    }

    private func canvas(items: [TreemapItem], size: CGSize) -> some View {
        // 矩形底色走 Canvas（万级无压力）；文字走普通 SwiftUI overlay（ctx.draw(Text) 在部分 SDK 有类型陷阱）
        let labeled = items.filter { $0.rect.width > 58 && $0.rect.height > 22 }
        return ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                for item in items {
                    let r = item.rect.insetBy(dx: 0.75, dy: 0.75)
                    guard r.width >= 1.5, r.height >= 1.5 else {
                        // 太小画不出：给 1px 点示意存在
                        var hair = Path()
                        hair.move(to: CGPoint(x: item.rect.minX, y: item.rect.minY))
                        hair.addLine(to: CGPoint(x: item.rect.minX, y: item.rect.minY + 1))
                        ctx.stroke(hair, with: .color(item.node.kind.colorForDisplay.opacity(0.6)), lineWidth: 1)
                        continue
                    }
                    let radius = min(5, r.width / 4, r.height / 4)
                    let path = Path(roundedRect: r, cornerRadius: radius)
                    let isSel = selected != nil && item.node === selected!
                    let color = item.node.kind.colorForDisplay
                    ctx.fill(path, with: .color(color.opacity(isSel ? 1.0 : 0.82)))
                    if isSel {
                        ctx.stroke(path, with: .color(.white.opacity(0.9)), lineWidth: 2)
                    }
                }
            }
            ForEach(labeled, id: \.node.objectIdentifier) { item in
                let r = item.rect
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.node.displayName)
                        .font(.system(size: 10.5, weight: .semibold))
                        .lineLimit(1)
                        .foregroundColor(.white)
                        .shadow(color: .black.opacity(0.4), radius: 1, y: 0.5)
                    if r.height > 44 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(item.node.subtreeSize), countStyle: .file))
                            .font(.system(size: 9.5))
                            .foregroundColor(.white.opacity(0.85))
                            .shadow(color: .black.opacity(0.4), radius: 1, y: 0.5)
                    }
                }
                .padding(.leading, 10).padding(.top, 6)
                .frame(width: r.width, height: r.height, alignment: .topLeading)
                .position(x: r.midX, y: r.midY)
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            SpatialTapGesture()
                .onEnded { v in
                    if let hit = items.last(where: { $0.rect.contains(v.location) }) {
                        onTap(hit.node)
                    }
                }
        )
        .gesture(
            SpatialTapGesture(count: 2)
                .onEnded { v in
                    if let hit = items.last(where: { $0.rect.contains(v.location) }) {
                        onDoubleTap(hit.node)
                    }
                }
        )
    }
}
