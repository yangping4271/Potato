import AppKit
import SwiftUI

struct LibraryView: View {
    private enum Page: Hashable { case all, generating }

    @Environment(Library.self) private var library
    @Environment(SubtitlePipeline.self) private var pipeline
    @State private var page: Page? = .all
    @State private var search = ""
    @State private var pendingDelete: LibraryItem?

    private var generating: [LibraryItem] {
        library.items.filter { pipeline.status[$0.id] != nil }
    }

    private var visibleItems: [LibraryItem] {
        let items = page == .generating ? generating : library.items
        return search.isEmpty ? items : items.filter { $0.title.localizedStandardContains(search) }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $page) {
                Section("资料库") {
                    sidebarRow("全部视频", count: library.items.count, icon: "film.stack")
                        .tag(Page.all)
                    if !generating.isEmpty {
                        sidebarRow("正在生成", count: generating.count, icon: "waveform")
                            .tag(Page.generating)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .background(Color.sidebarBackground)
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
        } detail: {
            Group {
                if visibleItems.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 20)], spacing: 24) {
                            ForEach(visibleItems) { item in
                                MovieCard(item: item) { pendingDelete = item }
                            }
                        }
                        .padding(24)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.windowBackground)
            .navigationTitle(page == .generating ? "正在生成" : "全部视频")
        }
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
        } else if page == .generating {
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

private struct MovieCard: View {
    let item: LibraryItem
    let onDelete: () -> Void

    @Environment(Library.self) private var library
    @Environment(SubtitlePipeline.self) private var pipeline
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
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
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(hovering && colorScheme == .dark ? Color.controlHover : .clear, lineWidth: 1)
        }
        .shadow(color: hovering && colorScheme == .light ? Color.playerCanvas.opacity(0.08) : .clear,
                radius: hovering && colorScheme == .light ? 12 : 0, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .onTapGesture(count: 2) { openWindow(value: item.id) }
        .contextMenu {
            Button("播放") { openWindow(value: item.id) }
            Button("生成双语字幕") { pipeline.request(item, .translate) }
                .disabled(pipeline.isBusy(item.id) || library.state(of: item) == .bilingual)
            Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
            Divider()
            Button("从资料库移除…", role: .destructive, action: onDelete)
        }
    }

    private var cover: some View {
        Color.coverPlaceholder
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let image = NSImage(contentsOf: item.coverURL) {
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
                Text(formatTime(item.duration))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.controlText)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.playerCanvas.opacity(0.65), in: RoundedRectangle(cornerRadius: 4))
                    .padding(6)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}
