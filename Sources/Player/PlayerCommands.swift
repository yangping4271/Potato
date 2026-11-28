import SwiftUI

struct PlayerCommands: Commands {
    @FocusedValue(\.playerModel) private var model

    var body: some Commands {
        CommandMenu("播放") {
            Button("切换全屏") { NSApp.keyWindow?.toggleFullScreen(nil) }
                .keyboardShortcut("f", modifiers: [.control, .command])
                .disabled(model == nil)
            Button("上一句") { model?.previousCue() }
                .keyboardShortcut("[", modifiers: .command)
                .disabled(model == nil)
            Button("下一句") { model?.nextCue() }
                .keyboardShortcut("]", modifiers: .command)
                .disabled(model == nil)
        }
    }
}
