import AppKit
import SwiftUI

struct ChipPicker<T: Hashable>: View {
    @Binding var selection: T
    let options: [T]
    let label: (T) -> String
    var enabled: (T) -> Bool = { _ in true }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options, id: \.self) { option in
                let selected = selection == option
                Button { selection = option } label: {
                    Text(label(option))
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(selected ? Color.accent : Color.controlHover, in: Capsule())
                        .foregroundStyle(selected ? Color.onAccent : Color.controlText)
                }
                .buttonStyle(.plain)
                .disabled(!enabled(option))
            }
        }
    }
}

struct PipelineStatusView: View {
    let item: LibraryItem
    var compact = false
    @Environment(SubtitlePipeline.self) private var pipeline
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if pipeline.needsProvider.contains(item.id) {
                Label("英文字幕已生成，设置 AI 供应商后可翻译", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.warning)
                Button("打开 AI 设置") { openSettings() }
            } else if let notice = pipeline.notice[item.id] {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.warning)
            } else {
                switch pipeline.status[item.id] {
                case .queued?: active("等待中", since: nil)
                case .downloadingModel?:
                    if case .downloading(let done, let total) = ModelStore.shared.state {
                        active("模型 \(done)/\(total)", since: nil)
                    } else { active("下载模型", since: nil) }
                case .recognizing(let since, let progress)?:
                    active(progress.map { "识别 \(Int($0 * 100))%" } ?? "识别中", since: since)
                case .translating(let since)?:
                    active(pipeline.translationStage[item.id] ?? "翻译中", since: since)
                case .failed(let message)?:
                    Label(compact ? "生成失败" : failureText(message), systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(Color.error).lineLimit(2)
                    if !compact {
                        HStack {
                            Button("重试") { pipeline.request(item, .translate) }
                            Button("查看日志") { NSWorkspace.shared.open(item.logURL) }
                        }
                    }
                case nil:
                    Label(item.translationURL != nil ? "双语字幕" : item.originalURL != nil ? "仅原文" : "无字幕",
                          systemImage: item.translationURL != nil ? "checkmark.circle.fill" : "captions.bubble")
                        .foregroundStyle(item.translationURL != nil ? Color.success : Color.controlTextSecondary)
                }
            }
        }
        .font(.system(size: 11))
    }

    private func active(_ title: String, since: Date?) -> some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            if let since {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("\(title) · 已用 \(formatTime(context.date.timeIntervalSince(since)))")
                }
            } else { Text(title) }
            Spacer()
            if !compact { Button("取消") { pipeline.cancel(item.id) } }
        }
        .foregroundStyle(Color.info)
    }

    private func failureText(_ raw: String) -> String {
        let text = raw.lowercased()
        if text.contains("401") || text.contains("403") || text.contains("api key") { return "供应商拒绝了请求，请检查 API Key 和模型权限。" }
        if text.contains("download") || text.contains("网络") { return "模型下载失败，请检查网络后重试。" }
        if item.originalURL != nil { return "翻译未完成，英文字幕已保留。" }
        return "无法识别此视频的音频，你仍可继续播放。"
    }
}

struct SubtitleMenu: View {
    let model: PlayerModel
    @Environment(SubtitlePipeline.self) private var pipeline
    @Environment(\.openSettings) private var openSettings
    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    @AppStorage(AppSettings.Key.subtitleSize) private var size = SubtitleSize.medium
    @AppStorage(AppSettings.Key.subtitleBackgroundStyle) private var background = SubtitleBackground.outline

    var body: some View {
        let item = model.item
        let hasOriginal = !model.original.isEmpty
        let hasTranslation = !model.translation.isEmpty
        let busy = pipeline.isBusy(item.id)
        VStack(alignment: .leading, spacing: 12) {
            section("显示") {
                ChipPicker(selection: $mode, options: SubtitleMode.allCases, label: \.label) { option in
                    switch option {
                    case .off: true
                    case .original: hasOriginal
                    case .translation: hasTranslation
                    case .bilingual: hasOriginal && hasTranslation
                    }
                }
                if !hasOriginal { Text("还没有字幕").foregroundStyle(Color.controlTextSecondary) }
                else if !hasTranslation { Text("译文尚未生成").foregroundStyle(Color.controlTextSecondary) }
            }
            divider
            section("字幕生成") {
                PipelineStatusView(item: item)
                if !hasOriginal {
                    Button("生成双语字幕") { pipeline.request(item, .translate) }
                        .buttonStyle(.borderedProminent).disabled(busy)
                } else {
                    HStack {
                        Button("重新识别") { pipeline.request(item, .recognize) }
                        Button(hasTranslation ? "重新翻译" : "添加译文") { pipeline.request(item, .translate) }
                    }.disabled(busy)
                }
            }
            divider
            section("外观") {
                Text("字号").foregroundStyle(Color.controlTextSecondary)
                ChipPicker(selection: $size, options: SubtitleSize.allCases, label: \.label)
                Text("背景").foregroundStyle(Color.controlTextSecondary)
                ChipPicker(selection: $background, options: SubtitleBackground.allCases, label: \.label)
            }
            divider
            Button("字幕设置…") { openSettings() }
                .buttonStyle(.plain).foregroundStyle(Color.accent)
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.controlText)
        .padding(16)
        .frame(width: 320)
        .background(Color.playerChrome)
    }

    private var divider: some View { Color.controlSeparator.frame(height: 1) }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.controlTextSecondary)
            content()
        }
    }
}
