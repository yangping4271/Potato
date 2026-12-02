import SwiftUI

extension View {
    /// 呈现 `SubtitlePipeline.pendingDownload` 的模型下载确认（design-spec §6）。
    func modelDownloadConfirmation() -> some View { modifier(ModelDownloadConfirmation()) }
}

private struct ModelDownloadConfirmation: ViewModifier {
    @Environment(SubtitlePipeline.self) private var pipeline

    func body(content: Content) -> some View {
        content.alert(
            "下载本地语音识别模型",
            isPresented: Binding(get: { pipeline.pendingDownload != nil }, set: { if !$0 { pipeline.pendingDownload = nil } })
        ) {
            Button("取消", role: .cancel) { pipeline.pendingDownload = nil }
            Button("下载并继续") {
                if let p = pipeline.pendingDownload { pipeline.enqueue(p.item, p.kind) }
                pipeline.pendingDownload = nil
            }
        } message: {
            Text("英文识别完全在这台 Mac 上完成。首次使用需下载约 450 MB 模型，之后可离线识别。翻译时只发送字幕文本给你选择的 AI 供应商，不上传视频或音频。")
        }
    }
}

struct SubtitleStatusChip: View {
    let item: LibraryItem

    @Environment(Library.self) private var library
    @Environment(SubtitlePipeline.self) private var pipeline

    private var display: (symbol: String, title: String, color: Color, active: Bool) {
        switch pipeline.status[item.id] {
        case .queued?:
            return ("clock", "等待中", .info, false)
        case .downloadingModel?:
            if case .downloading(let done, let total) = ModelStore.shared.state {
                return ("", "模型 \(done)/\(total)", .info, true)
            }
            return ("", "下载模型", .info, true)
        case .recognizing(_, let progress)?:
            return ("", progress.map { "识别 \(Int($0 * 100))%" } ?? "识别中", .info, true)
        case .translating?:
            let stage = pipeline.translationStage[item.id]?
                .replacingOccurrences(of: "翻译中 ", with: "翻译 ")
                .replacingOccurrences(of: " 批", with: "") ?? "翻译中"
            return ("", stage, .info, true)
        case .failed?:
            return ("exclamationmark.triangle.fill", "生成失败", .error, false)
        case nil:
            if pipeline.needsProvider.contains(item.id) {
                return ("exclamationmark.triangle.fill", "待翻译", .warning, false)
            }
            if let notice = pipeline.notice[item.id] {
                return ("exclamationmark.triangle.fill", notice, .warning, false)
            }
            switch library.state(of: item) {
            case .none: return ("captions.bubble", "无字幕", .textSecondary, false)
            case .original: return ("captions.bubble", "仅原文", .textSecondary, false)
            case .partial(let done, let total): return ("captions.bubble.fill", "双语 \(done)/\(total)", .info, false)
            case .bilingual: return ("checkmark.circle.fill", "双语字幕", .success, false)
            }
        }
    }

    var body: some View {
        let value = display
        HStack(spacing: 4) {
            if value.active {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: value.symbol)
            }
            Text(value.title)
                .lineLimit(1)
        }
        .font(.system(size: 11))
        .foregroundStyle(value.color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(value.color.opacity(0.1), in: Capsule())
        .help(pipeline.needsProvider.contains(item.id)
              ? "英文字幕已生成，设置 AI 供应商后可翻译" : value.title)
    }
}
