import SwiftUI

// 渠道密钥申请教程窗（应用内分步引导）。
// 背景：旧版只有一条裸网页链接，用户不知道进了官网之后要点哪里。
// 步骤数据在 TranslateEngine.tutorialSteps（每步带直达 URL，NSWorkspace 打开浏览器）。

struct TranslateTutorialView: View {
    let engine: TranslateEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题栏
            HStack(spacing: 8) {
                Text("\(engine.label) · 密钥申请步骤")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("关闭")
            }
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 6)

            Text(engine.note)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20).padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(engine.tutorialSteps.enumerated()), id: \.element.id) { idx, step in
                        stepRow(idx: idx + 1, step: step)
                        if step.id != engine.tutorialSteps.last?.id {
                            Divider().opacity(0.15).padding(.leading, 34)
                        }
                    }
                }
            }

            // 底部：官网入口兜底 + 完成
            HStack(spacing: 8) {
                if let home = engine.tutorialURL {
                    Link("打不开直达链接？进官网 \(home.host ?? "")", destination: home)
                        .font(.system(size: 12))
                }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
        }
        .frame(width: 460, height: 430)
    }

    @ViewBuilder private func stepRow(idx: Int, step: TutorialStep) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // 序号圆点
            Text("\(idx)")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.accentColor))
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.title).font(.system(size: 13.5, weight: .medium))
                Text(step.detail)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
                if let url = step.url {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.up.right.square").font(.system(size: 11))
                            Text("直达：\(url.absoluteString)")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .buttonStyle(.link)
                    .font(.system(size: 12))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 9)
    }
}
