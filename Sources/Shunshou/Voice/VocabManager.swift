import SwiftUI

// 语音词表管理面板（设置页 → sheet）：查看/手动增删配对替换。
// 每条词条 = term（正确写法）+ aliases（识别常出的错写）；识别文本命中 alias
// 即替换成 term。增删直接走 VocabStore，操作后本地重读刷 UI（VocabStore 非 Observable）。

struct VocabManagerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [VocabEntry] = VocabStore.shared.entries
    @State private var newTerm = ""
    @State private var newAlias = ""
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 标题栏
            HStack(spacing: 8) {
                Text("语音词表 · \(entries.count) 条")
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
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 4)

            Text("识别出「错写」时自动替换成「正确写法」。改词卡片、直打、手动添加都汇到这里。")
                .font(.system(size: 12)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20).padding(.bottom, 10)

            // 词条列表
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if entries.isEmpty {
                        Text("还没有词条——说话→改词→复制，会自动养；或在下方手动加。")
                            .font(.system(size: 12.5)).foregroundStyle(.tertiary)
                            .padding(.horizontal, 20).padding(.vertical, 24)
                            .frame(maxWidth: .infinity)
                    }
                    ForEach(entries, id: \.term) { e in
                        entryRow(e)
                        if e.term != entries.last?.term {
                            Divider().opacity(0.15).padding(.leading, 20)
                        }
                    }
                }
            }

            Divider()
            // 添加行
            HStack(spacing: 8) {
                TextField("正确写法", text: $newTerm)
                    .textFieldStyle(.roundedBorder).font(.system(size: 13.5))
                    .frame(width: 150)
                Text("←").font(.system(size: 12)).foregroundStyle(.tertiary)
                TextField("识别常出的错写", text: $newAlias)
                    .textFieldStyle(.roundedBorder).font(.system(size: 13.5))
                Button("添加") { addEntry() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty
                              || newAlias.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(.orange)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
        }
        .frame(width: 500, height: 440)
    }

    @ViewBuilder private func entryRow(_ e: VocabEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(e.term)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 110, alignment: .leading)
            // 错写胶囊：识别出它→替换成左边 term
            FlowAliases(aliases: e.aliases, term: e.term, onRemove: { a in
                VocabStore.shared.removeAlias(term: e.term, alias: a)
                entries = VocabStore.shared.entries
            })
            Spacer(minLength: 6)
            Button {
                VocabStore.shared.remove(term: e.term)
                entries = VocabStore.shared.entries
            } label: {
                Image(systemName: "trash").font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("删除整条词条")
        }
        .padding(.horizontal, 20).padding(.vertical, 8)
    }

    private func addEntry() {
        let ok = VocabStore.shared.addOrUpdate(term: newTerm, alias: newAlias)
        if ok {
            entries = VocabStore.shared.entries
            newTerm = ""; newAlias = ""
            note = nil
        } else {
            note = "没加上：两端不能为空、不能相同，错写/词长 ≤60 字符"
        }
    }
}

/// 错写胶囊横排（≤12 个，放得下就一行，放不下截断显示数量）
private struct FlowAliases: View {
    let aliases: [String]
    let term: String
    let onRemove: (String) -> Void

    var body: some View {
        HStack(spacing: 5) {
            ForEach(aliases, id: \.self) { a in
                HStack(spacing: 3) {
                    Text(a).font(.system(size: 12))
                    Button {
                        onRemove(a)
                    } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("删这个错写")
                }
                .padding(.horizontal, 7).padding(.vertical, 2.5)
                .background(Capsule().fill(Color.primary.opacity(0.07)))
            }
            if aliases.count >= 10 {
                Text("…共 \(aliases.count) 个")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
            }
        }
    }
}
