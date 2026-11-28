import SwiftUI

/// 资料库设置 → 字幕样式。与播放画面共用 SubtitleStyleStore，修改即时作用于所有视频。
struct SubtitleStyleSettings: View {
    @AppStorage(AppSettings.Key.subtitleMode) private var mode = SubtitleMode.bilingual
    private var store = SubtitleStyleStore()
    @State private var line = SubtitleLine.translation

    var body: some View {
        let appearance = store.appearance
        preview(appearance)
        SettingsGroup(title: "预设") { presets(appearance).padding(14) }
        textControls(appearance)
        SettingsGroup(title: "背景与位置") { layoutControls }
        SettingsGroup(title: "双语") { bilingualControls }
        Button { store.reset() } label: {
            Label("恢复默认样式", systemImage: "arrow.counterclockwise")
        }
        .disabled(appearance == SubtitlePreset.all[0].appearance && !store.translationOnTop
                  && store.bottomOffset == SubtitleStyleStore.defaultOffset)
    }

    // MARK: 示例

    /// 内置双语示例，用播放时同一渲染器预览样式与位置
    private func preview(_ appearance: SubtitleAppearance) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .bottom) {
                LinearGradient(colors: [Color.sampleSceneTop, Color.sampleSceneBottom], startPoint: .top, endPoint: .bottom)
                SubtitleCaption(original: "Let’s start from the beginning.", translation: "我们从头开始。",
                                mode: .bilingual, appearance: appearance,
                                translationOnTop: store.translationOnTop,
                                videoWidth: geo.size.width, videoHeight: geo.size.height)
                    .padding(.bottom, store.bottomInset(forHeight: geo.size.height))
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxWidth: 560)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.separatorLine.opacity(0.7)))
        .overlay(alignment: .topLeading) {
            Text(mode == .off ? "示例 · 字幕已关闭" : "示例")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.controlText.opacity(0.75))
                .padding(.horizontal, 10).padding(.vertical, 8)
        }
        .animation(.easeOut(duration: 0.18), value: appearance)
        .accessibilityElement(children: .combine)
    }

    // MARK: 预设

    private func presets(_ appearance: SubtitleAppearance) -> some View {
        HStack(spacing: 8) {
            ForEach(SubtitlePreset.all) { preset in
                let sample = appearance.applying(preset)
                let selected = sample == appearance
                Button { store.appearance = sample } label: {
                    VStack(spacing: 6) {
                        ZStack {
                            LinearGradient(colors: [Color.sampleSceneTop, Color.sampleSceneBottom],
                                           startPoint: .top, endPoint: .bottom)
                            SubtitleCaption(original: nil, translation: "字幕", mode: .translation, appearance: sample,
                                            translationOnTop: false, videoWidth: 96, videoHeight: 400)
                        }
                        .frame(height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(selected ? Color.accent : Color.separatorLine, lineWidth: selected ? 2 : 1))
                        .overlay(alignment: .topTrailing) {
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(Color.onAccent, Color.accent)
                                    .padding(5)
                            }
                        }
                        Text(preset.name)
                            .font(.system(size: 11, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Color.accent : Color.textSecondary)
                    }
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel(preset.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    // MARK: 文字

    private func textControls(_ appearance: SubtitleAppearance) -> some View {
        let style = appearance[line]
        let hidden = mode != .off && mode != .bilingual && mode != (line == .original ? .original : .translation)
        return SettingsGroup(title: "文字") {
            SettingsRow("字幕行") {
                PillSegments(options: SubtitleLine.allCases, selected: line, label: \.label) { line = $0 }
                    .frame(width: 160)
            }
            SettingsRowDivider()
            SettingsRow("字体") {
                FontPickerButton(selection: binding(\.font))
            }
            if !style.font.faces.isEmpty {
                SettingsRowDivider()
                SettingsRow("字形") {
                    facePicker(binding(\.font))
                }
            }
            SettingsRowDivider()
            SettingsRow("字号") {
                NumberStepper(title: "字号",
                              value: Binding(get: { style.size ?? 32 }, set: { binding(\.size).wrappedValue = $0 }),
                              range: SubtitleLineStyle.sizeRange, unit: "pt")
            }
            SettingsRowDivider()
            SettingsRow("颜色") { swatches(selection: binding(\.color)) }
            SettingsRowDivider()
            SettingsRow("加粗") {
                Toggle("加粗", isOn: binding(\.bold))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(style.font.face != nil)
            }
            SettingsRowDivider()
            SettingsRow("套用\(line.other.label)样式",
                        detail: hidden ? "当前显示模式不含\(line.label)，修改会在切换显示后生效。" : nil) {
                Button("套用") { store.setStyle(appearance[line.other], for: line) }
                    .disabled(style == appearance[line.other])
                    .help("把\(line.other.label)的字体、字号、颜色和粗细复制到\(line.label)")
            }
        }
    }

    private func binding<V>(_ key: WritableKeyPath<SubtitleLineStyle, V>) -> Binding<V> {
        let line = line
        return Binding(get: { store.appearance[line][keyPath: key] }, set: {
            var style = store.appearance[line]
            style[keyPath: key] = $0
            store.setStyle(style, for: line)
        })
    }

    private func facePicker(_ font: Binding<SubtitleFont>) -> some View {
        let faces = font.wrappedValue.faces
        let current = font.wrappedValue.face
        return Picker("字形", selection: Binding(get: { current }, set: { font.wrappedValue.face = $0 })) {
            Text("自动").tag(String?.none)
            if let current, !faces.contains(where: { $0.name == current }) {
                Text("\(current)（未安装）").tag(Optional(current))
            }
            ForEach(faces) { Text($0.label).tag(Optional($0.name)) }
        }
        .labelsHidden()
        .controlSize(.small)
        .fixedSize()
    }

    private func swatches(selection: Binding<SubtitleColor>) -> some View {
        HStack(spacing: 6) {
            ForEach(SubtitleColor.swatches, id: \.color) { name, color in
                let selected = selection.wrappedValue == color
                Button { selection.wrappedValue = color } label: {
                    Circle()
                        .fill(color.color)
                        .overlay(Circle().strokeBorder(Color.separatorLine))
                        .frame(width: 18, height: 18)
                        .padding(3)
                        .overlay(Circle().strokeBorder(selected ? Color.accent : .clear, lineWidth: 2))
                        .contentShape(Circle())
                }
                .buttonStyle(PressableStyle())
                .help(name)
                .accessibilityLabel(name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            ColorPicker("自定义颜色", selection: Binding(get: { selection.wrappedValue.color },
                                                       set: { selection.wrappedValue = SubtitleColor($0) }))
                .labelsHidden()
                .help("自定义颜色与透明度")
        }
    }

    // MARK: 背景与位置

    private var layoutControls: some View {
        Group {
            SettingsRow("背景") {
                PillSegments(options: SubtitleBackground.allCases, selected: store.background, label: \.label) {
                    store.background = $0
                }
                .frame(width: 188)
            }
            SettingsRowDivider()
            SettingsRow("离底部", detail: "随画面高度缩放") {
                NumberStepper(title: "离底部",
                              value: Binding(get: { store.bottomOffset }, set: { store.bottomOffset = $0 }),
                              range: SubtitleStyleStore.offsetRange, step: 2, unit: "pt")
            }
        }
    }

    // MARK: 双语

    private enum Layout: CaseIterable {
        case originalTop, translationTop, translationOnly
        var label: String {
            switch self {
            case .originalTop: "原文在上"
            case .translationTop: "译文在上"
            case .translationOnly: "仅译文"
            }
        }
    }

    private var bilingualControls: some View {
        let current: Layout? = switch mode {
        case .bilingual: store.translationOnTop ? .translationTop : .originalTop
        case .translation: .translationOnly
        default: nil
        }
        return SettingsRow("排列", detail: current == nil ? "当前\(mode == .off ? "字幕已关闭" : "仅显示原文")，选择一项即可切换。" : nil) {
            PillSegments(options: Layout.allCases, selected: current, label: \.label) { layout in
                switch layout {
                case .originalTop: store.translationOnTop = false; mode = .bilingual
                case .translationTop: store.translationOnTop = true; mode = .bilingual
                case .translationOnly: mode = .translation
                }
            }
            .frame(width: 240)
        }
    }
}

/// 蓝色强调的分段选择
struct PillSegments<T: Hashable>: View {
    let options: [T]
    let selected: T?
    let label: (T) -> String
    let onSelect: (T) -> Void
    @Namespace private var pill

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selected
                Button { onSelect(option) } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .frame(height: 24)
                        .foregroundStyle(isSelected ? Color.onAccent : Color.textPrimary)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 6).fill(Color.accent)
                                    .matchedGeometryEffect(id: "pill", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.windowBackground, in: RoundedRectangle(cornerRadius: 8))
        .animation(.snappy(duration: 0.2), value: selected)
    }
}

/// 可直接输入的有界数值，配合步进按钮；失焦或回车时校正到范围内
struct NumberStepper: View {
    let title: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1
    let unit: String
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            TextField(title, text: $text)
                .labelsHidden()
                .textFieldStyle(.plain)
                .font(.system(size: 13).monospacedDigit())
                .multilineTextAlignment(.trailing)
                .focused($focused)
                .onSubmit(commit)
                .frame(width: 32)
                .padding(.horizontal, 6)
                .frame(height: 22)
                .background(Color.windowBackground, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(focused ? Color.accent : .clear, lineWidth: 1.5))
            Text(unit).font(.system(size: 11)).foregroundStyle(Color.textSecondary)
            Stepper(title, value: $value, in: range, step: step).labelsHidden()
        }
        .onAppear { text = "\(value)" }
        .onChange(of: value) { text = "\(value)" }
        .onChange(of: focused) { if !focused { commit() } }
    }

    private func commit() {
        if let n = Int(text.trimmingCharacters(in: .whitespaces)) {
            value = min(max(n, range.lowerBound), range.upperBound)
        }
        text = "\(value)"
    }
}

/// 按下时轻微缩小，给卡片与色块触感
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 字体选择：弹出带搜索的列表，列出本机全部字体族；已保存但未安装的字体保留选择
private struct FontPickerButton: View {
    @Binding var selection: SubtitleFont
    @State private var shown = false
    @State private var query = ""
    @State private var all: [SubtitleFont.Entry] = []
    @FocusState private var searching: Bool

    var body: some View {
        Button { shown = true } label: {
            HStack(spacing: 6) {
                Text(selection.label).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .controlSize(.small)
        .popover(isPresented: $shown, arrowEdge: .bottom) { list }
    }

    private var list: some View {
        let text = query.trimmingCharacters(in: .whitespaces)
        return VStack(spacing: 8) {
            TextField("搜索字体", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searching)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if text.isEmpty {
                        row(.system, "系统默认")
                        if !selection.isInstalled { row(selection, selection.label) }
                        header("常用")
                        ForEach(all.filter { SubtitleFont.common.contains($0.family) }) { entry in
                            row(SubtitleFont(family: entry.family), entry.label)
                        }
                        header("全部字体")
                        ForEach(all) { entry in row(SubtitleFont(family: entry.family), entry.label) }
                    } else {
                        if "系统默认".contains(text) { row(.system, "系统默认") }
                        ForEach(all.filter { $0.matches(text) }) { entry in
                            row(SubtitleFont(family: entry.family), entry.label)
                        }
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 260, height: 340)
        .onAppear { query = ""; all = SubtitleFont.installed; searching = true }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.textSecondary)
            .padding(.horizontal, 6).padding(.top, 8).padding(.bottom, 2)
    }

    private func row(_ font: SubtitleFont, _ title: String) -> some View {
        Button { selection = font; shown = false } label: {
            HStack {
                Text(title).lineLimit(1)
                Spacer()
                if font.family == selection.family { Image(systemName: "checkmark").foregroundStyle(Color.accent) }
            }
            .padding(.horizontal, 6).frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
