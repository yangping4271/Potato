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
                        .background(selected ? Color.accent : Color.playerHover, in: Capsule())
                        .foregroundStyle(selected ? Color.onAccent : Color.playerText)
                }
                .buttonStyle(.plain)
                .disabled(!enabled(option))
            }
        }
    }
}

private struct PipelineStatusView: View {
    let item: LibraryItem
    @Environment(SubtitlePipeline.self) private var pipeline

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch pipeline.status[item.id] {
            case .queued?: active("等待识别", since: nil)
            case .downloadingModel?:
                if case .downloading(let done, let total) = ModelStore.shared.state {
                    active("模型 \(done)/\(total)", since: nil)
                } else { active("下载模型", since: nil) }
            case .recognizing(let since, let progress)?:
                active(progress.map { "识别 \(Int($0 * 100))%" } ?? "识别中", since: since)
            case .failed(let message)?:
                Label(failureText(message), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.error).lineLimit(2)
                HStack {
                    Button("重试") { pipeline.requestRecognition(item) }
                    Button("查看日志") { NSWorkspace.shared.open(item.logURL) }
                }
            case nil:
                switch item.subtitleState {
                case .bilingual:
                    Label("双语字幕", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(Color.success)
                case .partial(let done, let total):
                    Label("已缓存 \(done)/\(total) 批", systemImage: "captions.bubble.fill")
                        .foregroundStyle(Color.info)
                case .original:
                    Label("仅原文", systemImage: "captions.bubble")
                        .foregroundStyle(Color.controlTextSecondary)
                case .none:
                    Label("无字幕", systemImage: "captions.bubble")
                        .foregroundStyle(Color.controlTextSecondary)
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
            Button("取消") { pipeline.cancel(item.id) }
        }
        .foregroundStyle(Color.info)
    }

    private func failureText(_ raw: String) -> String {
        let text = raw.lowercased()
        if text.contains("download") || text.contains("网络") { return "模型下载失败，请检查网络后重试。" }
        return "无法识别此视频的音频，你仍可继续播放。"
    }
}

struct SubtitleMenu: View {
    let model: PlayerModel
    let onClose: () -> Void
    @Environment(SubtitlePipeline.self) private var pipeline
    @Environment(LibraryNavigation.self) private var navigation
    @Environment(\.openWindow) private var openWindow
    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    @AppStorage(AppSettings.Key.translationTrigger) private var trigger = TranslationTrigger.autoOnPlay

    var body: some View {
        let item = model.item
        let hasOriginal = !model.original.isEmpty
        let hasTranslation = !model.translation.isEmpty
        let canSelectTranslation = hasTranslation || model.isOnDemandFollowing
        let busy = pipeline.isBusy(item.id)

        VStack(alignment: .leading, spacing: 12) {
            section("播放速度") {
                ChipPicker(selection: Binding(get: { model.rate }, set: { model.setRate($0) }),
                           options: ControlBar.rates, label: ControlBar.rateLabel)
            }
            divider
            section("显示") {
                ChipPicker(selection: $mode, options: SubtitleMode.allCases, label: \.label) { option in
                    switch option {
                    case .off: true
                    case .original: hasOriginal
                    case .translation: canSelectTranslation
                    case .bilingual: hasOriginal && canSelectTranslation
                    }
                }
                if !hasOriginal {
                    Text("还没有字幕").foregroundStyle(Color.controlTextSecondary)
                } else if !hasTranslation {
                    Text(model.isOnDemandFollowing ? "正在按播放进度翻译…" : "译文尚未生成")
                        .foregroundStyle(Color.controlTextSecondary)
                }
            }
            divider
            section("按需翻译") {
                HStack(spacing: 8) {
                    Text("触发").foregroundStyle(Color.controlTextSecondary)
                    ChipPicker(
                        selection: Binding(
                            get: { trigger },
                            set: { next in
                                trigger = next
                                model.setTranslationTrigger(next)
                            }
                        ),
                        options: TranslationTrigger.allCases,
                        label: { $0 == .autoOnPlay ? "自动" : "手动" }
                    )
                }
                statusBlock(item: item, busy: busy)
                actionButtons(item: item, hasOriginal: hasOriginal, busy: busy)
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Color.playerText)
        .padding(16)
        .frame(width: 320)
        .background(Color.playerChrome)
    }

    @ViewBuilder
    private func statusBlock(item: LibraryItem, busy: Bool) -> some View {
        if busy || pipeline.status[item.id] != nil {
            PipelineStatusView(item: item)
        } else {
            switch model.onDemandState {
            case .following(let done, let total, let inFlight, _):
                HStack(spacing: 6) {
                    if !inFlight.isEmpty { ProgressView().controlSize(.small) }
                    else { Image(systemName: "waveform.path").foregroundStyle(Color.info) }
                    Text(inFlight.isEmpty ? "按需跟随中 · 已缓存 \(done)/\(total) 批" : "按需翻译中 · 已完成 \(done)/\(total) 批")
                        .foregroundStyle(Color.info)
                    Spacer()
                    Button("暂停") { model.pauseOnDemandFollow() }
                }
                if let error = model.lastOnDemandError {
                    Text(error).foregroundStyle(Color.warning).lineLimit(2)
                }
            case .needsProvider:
                Label("请先配置 AI 供应商后再开始翻译", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.warning)
                Button("打开 AI 设置") {
                    onClose()
                    navigation.openSettings(.providers, using: openWindow)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Color.error)
                    .lineLimit(2)
                HStack {
                    Button("重试") { model.retryOnDemand() }
                    Button("打开 AI 设置") {
                        onClose()
                        navigation.openSettings(.providers, using: openWindow)
                    }
                }
            case .paused(let done, let total):
                Label("已缓存 \(done)/\(total) 批", systemImage: "captions.bubble.fill")
                    .foregroundStyle(Color.info)
            case .completed, .idle:
                PipelineStatusView(item: item)
            }
        }
    }

    @ViewBuilder
    private func actionButtons(item: LibraryItem, hasOriginal: Bool, busy: Bool) -> some View {
        if !hasOriginal {
            Button("识别并开始翻译") {
                model.startOnDemandFollow(explicit: true)
            }
            .buttonStyle(.borderedProminent)
            .disabled(busy)
        } else if model.hasFullTranslation {
            HStack {
                Button("重新识别") {
                    model.pauseOnDemandFollow()
                    pipeline.requestRecognition(item)
                }
                Button("重新翻译") { model.retranslate() }
            }
            .disabled(busy)
        } else {
            let hasCache = model.cachedProgress != nil
            HStack {
                if !model.isOnDemandFollowing {
                    Button(hasCache ? "继续按需翻译" : "开始按需翻译") {
                        model.startOnDemandFollow(explicit: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
                Button("重新识别") {
                    model.pauseOnDemandFollow()
                    pipeline.requestRecognition(item)
                }
                if hasCache {
                    Button("重新翻译") { model.retranslate() }
                }
            }
            .disabled(busy)
        }
    }

    private var divider: some View { Color.controlSeparator.frame(height: 1) }

    private func section<C: View>(_ title: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.controlTextSecondary)
            content()
        }
    }
}
