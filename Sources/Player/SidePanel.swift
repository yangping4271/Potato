import SwiftUI

struct SidePanel: View {
    let model: PlayerModel
    @Environment(SubtitlePipeline.self) private var pipeline
    @State private var query = ""

    private var rows: [TranscriptRow] {
        guard !query.isEmpty else { return model.rows }
        return model.rows.filter {
            ($0.original ?? "").localizedCaseInsensitiveContains(query)
                || ($0.translation ?? "").localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if model.rows.isEmpty {
                ContentUnavailableView {
                    Label("还没有字幕", systemImage: "text.bubble")
                } description: {
                    Text("生成字幕后可在这里阅读文稿，点击片段跳转。")
                } actions: {
                    Button("生成双语字幕") { pipeline.request(model.item, .translate) }
                        .disabled(pipeline.isBusy(model.item.id))
                }
            } else {
                TextField("搜索文稿", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .padding(12)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(rows) { row in
                                Button { model.seek(to: row.start) } label: { rowView(row) }
                                    .buttonStyle(.plain)
                                    .id(row.id)
                            }
                        }
                        .padding(.horizontal, 8)
                    }
                    .onChange(of: model.currentRow) { _, new in
                        if let new, rows.contains(where: { $0.id == new }) {
                            withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(new, anchor: .center) }
                        }
                    }
                }
            }
        }
        .background(Color.playerChrome)
    }

    private func rowView(_ row: TranscriptRow) -> some View {
        HStack(spacing: 0) {
            (row.id == model.currentRow ? Color.accent : .clear).frame(width: 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(formatTime(row.start))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Color.controlTextSecondary)
                if let original = row.original {
                    Text(original).font(.system(size: 13)).foregroundStyle(Color.controlText)
                }
                if let translation = row.translation {
                    Text(translation).font(.system(size: 13))
                        .foregroundStyle(row.original == nil ? Color.controlText : Color.controlTextSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .background(row.id == model.currentRow ? Color.controlHover : .clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }
}
