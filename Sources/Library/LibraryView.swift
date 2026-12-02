import AppKit
import AVFoundation
import SwiftUI

@MainActor @Observable
final class LibraryNavigation {
    enum Page: Hashable { case all, generating, settings(SettingsCategory) }

    static let windowID = "library"

    var selection: Page? = .all {
        didSet {
            if case .settings(let category) = selection { lastSettingsCategory = category }
        }
    }
    private(set) var playingItemID: UUID?
    private var lastSettingsCategory = SettingsCategory.general

    func play(_ id: UUID) { playingItemID = id }
    func closePlayer() { playingItemID = nil }

    func openSettings(_ category: SettingsCategory? = nil, using openWindow: OpenWindowAction) {
        playingItemID = nil
        selection = .settings(category ?? lastSettingsCategory)
        openWindow(id: Self.windowID)
    }
}

struct LibraryView: View {
    @Bindable var navigation: LibraryNavigation
    @Environment(Library.self) private var library
    @Environment(SubtitlePipeline.self) private var pipeline
    @AppStorage(AppSettings.Key.libraryViewMode) private var viewMode = LibraryViewMode.list
    @State private var search = ""
    @State private var pendingDelete: LibraryItem?
    @State private var providerSettings: ProviderSettingsModel?

    private var generating: [LibraryItem] {
        library.items.filter { pipeline.status[$0.id] != nil }
    }

    private var visibleItems: [LibraryItem] {
        let items = navigation.selection == .generating ? generating : library.items
        return search.isEmpty ? items : items.filter { $0.title.localizedStandardContains(search) }
    }

    var body: some View {
        content
            .modelDownloadConfirmation()
            .alert("导入失败", isPresented: Binding(get: { library.importError != nil }, set: { if !$0 { library.importError = nil } })) {
                Button("好") {}
            } message: {
                Text(library.importError ?? "")
            }
            .alert("从资料库移除“\(pendingDelete?.title ?? "")”？",
                   isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                   presenting: pendingDelete) { item in
                Button("取消", role: .cancel) {}
                    .keyboardShortcut(.defaultAction)
                Button("从资料库移除", role: .destructive) {
                    pipeline.cancel(item.id)
                    library.delete(item)
                }
            } message: { _ in
                Text("资料库中的视频副本、封面与字幕将移到废纸篓，原始文件不受影响。")
            }
    }

    @ViewBuilder private var content: some View {
        if let id = navigation.playingItemID {
            PlayerWindow(itemID: id)
                .id(id)
        } else {
            browser
        }
    }

    private var browser: some View {
        NavigationSplitView {
            List(selection: $navigation.selection) {
                Section("资料库") {
                    sidebarRow("全部视频", count: library.items.count, icon: "film.stack")
                        .tag(LibraryNavigation.Page.all)
                    if !generating.isEmpty {
                        sidebarRow("正在生成", count: generating.count, icon: "waveform")
                            .tag(LibraryNavigation.Page.generating)
                    }
                }
                Section("设置") {
                    ForEach(SettingsCategory.allCases) { category in
                        Label(category.title, systemImage: category.icon)
                            .tag(LibraryNavigation.Page.settings(category))
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(Color.sidebarBackground)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            if case .settings(let category) = navigation.selection {
                SettingsView(category: category, providers: $providerSettings)
            } else {
                libraryDetail
            }
        }
    }

    private var libraryDetail: some View {
        Group {
            if visibleItems.isEmpty {
                emptyState
            } else {
                ScrollView {
                    if viewMode == .grid {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 20)], spacing: 24) {
                            ForEach(visibleItems) { item in
                                MovieItemView(item: item, mode: .grid) { pendingDelete = item }
                            }
                        }
                        .padding(24)
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(visibleItems) { item in
                                MovieItemView(item: item, mode: .list) { pendingDelete = item }
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 20)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.windowBackground)
        .navigationTitle(navigation.selection == .generating ? "正在生成" : "全部视频")
        .toolbar {
            ToolbarItem {
                if library.importing > 0 {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在导入…")
                            .font(.system(size: 11))
                    }
                }
            }
            ToolbarItem {
                Picker("视图方式", selection: $viewMode) {
                    ForEach(LibraryViewMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.icon).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelStyle(.iconOnly)
                .help("切换列表或网格视图")
            }
            ToolbarItem {
                Button { library.presentImportPanel() } label: {
                    Label("导入视频", systemImage: "plus")
                }
                .help("导入视频 (⌘O)")
            }
        }
        .searchable(text: $search, placement: .toolbar, prompt: "搜索视频标题")
        .dropDestination(for: URL.self) { urls, _ in
            Task { await library.importFiles(urls) }
            return true
        }
    }

    private func sidebarRow(_ title: String, count: Int, icon: String) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            Text(count.formatted())
                .font(.system(size: 11))
                .foregroundStyle(Color.textSecondary)
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !search.isEmpty {
            ContentUnavailableView("没有找到“\(search)”", systemImage: "magnifyingglass",
                                   description: Text("试试其他标题。"))
        } else if navigation.selection == .generating {
            ContentUnavailableView("没有字幕任务", systemImage: "waveform",
                                   description: Text("可从视频卡片或播放器的字幕菜单开始生成。"))
        } else {
            ContentUnavailableView {
                Label("把本地视频放到这里", systemImage: "square.and.arrow.down")
            } description: {
                Text("拖入 MP4、MOV 或 M4V 文件，或点击“导入视频”。")
            } actions: {
                Button("导入视频") { library.presentImportPanel() }
            }
        }
    }
}

enum LibraryViewMode: String, CaseIterable, Identifiable {
    case list, grid
    var id: String { rawValue }
    var title: String { self == .grid ? "网格" : "列表" }
    var icon: String { self == .grid ? "square.grid.2x2" : "list.bullet" }
}

private struct VideoMetadata {
    var resolution: String?
    var format: String?
    var description: String?

    var summary: String { [resolution, format].compactMap { $0 }.joined(separator: " · ") }

    static func load(from url: URL) async -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        var meta = VideoMetadata(format: url.pathExtension.uppercased().nilIfEmpty)
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            if let size = try? await track.load(.naturalSize),
               let transform = try? await track.load(.preferredTransform) {
                let r = CGRect(origin: .zero, size: size).applying(transform)
                let (w, h) = (Int(abs(r.width).rounded()), Int(abs(r.height).rounded()))
                if w > 0, h > 0 { meta.resolution = "\(w)×\(h)" }
            }
            if let desc = try? await track.load(.formatDescriptions).first {
                let codec: String? = switch CMFormatDescriptionGetMediaSubType(desc) {
                case kCMVideoCodecType_H264: "H.264"
                case kCMVideoCodecType_HEVC: "HEVC"
                default: nil
                }
                meta.format = [meta.format, codec].compactMap { $0 }.joined(separator: " · ").nilIfEmpty
            }
        }
        if let items = try? await asset.load(.commonMetadata),
           let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierDescription).first,
           let text = try? await item.load(.stringValue)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty {
            meta.description = text
        }
        return meta
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

private struct MovieItemView: View {
    let item: LibraryItem
    let mode: LibraryViewMode
    let onDelete: () -> Void

    @Environment(Library.self) private var library
    @Environment(SubtitlePipeline.self) private var pipeline
    @Environment(LibraryNavigation.self) private var navigation
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false
    @State private var metadata = VideoMetadata()
    @State private var coverImage: NSImage?

    var body: some View {
        Button { navigation.play(item.id) } label: {
            Group {
                if mode == .grid { gridBody } else { listBody }
            }
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
                .overlay {
                    if mode == .list, hovering { RoundedRectangle(cornerRadius: 10).fill(Color.hoverFill) }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(hovering && colorScheme == .dark ? Color.controlHover
                                      : (mode == .list ? Color.separatorLine.opacity(0.6) : .clear), lineWidth: 1)
                }
                .shadow(color: hovering && colorScheme == .light ? Color.playerCanvas.opacity(0.08) : .clear,
                        radius: hovering && colorScheme == .light ? 12 : 0, y: 2)
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .task(id: item.id) {
            coverImage = NSImage(contentsOf: item.coverURL)
            guard mode == .list else { return }
            let loaded = await VideoMetadata.load(from: item.videoURL)
            if !Task.isCancelled { metadata = loaded }
        }
        .contextMenu {
            let state = library.state(of: item)
            Button("播放") { navigation.play(item.id) }
            Button(state.isPartial ? "补全双语字幕" : "生成双语字幕") { pipeline.request(item, .translate) }
                .disabled(pipeline.isBusy(item.id) || state == .bilingual)
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
            Divider()
            Button("从资料库移除…", role: .destructive, action: onDelete)
        }
    }

    private var gridBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            cover
            Text(item.title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.textPrimary)
                .lineLimit(2)
                .frame(height: 34, alignment: .topLeading)
                .padding(.top, 8)
            SubtitleStatusChip(item: item)
                .padding(.top, 4)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var listBody: some View {
        HStack(alignment: .top, spacing: 16) {
            cover
                .frame(width: 204)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 8) {
                    Text(formatTime(item.duration))
                        .monospacedDigit()
                    if !metadata.summary.isEmpty {
                        Text("·")
                        Text(metadata.summary)
                    }
                }
                .font(.system(size: 12))
                .foregroundStyle(Color.textSecondary)
                SubtitleStatusChip(item: item)
                if let text = metadata.description {
                    Text(text)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.textTertiary)
                        .lineLimit(2)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var cover: some View {
        Color.coverPlaceholder
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = coverImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "play.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Color.controlText)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if mode == .grid {
                    Text(formatTime(item.duration))
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(Color.controlText)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.playerCanvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                        .padding(6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
