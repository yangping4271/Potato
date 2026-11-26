import AVFoundation
import AppKit
import SwiftUI

final class PlayerNSView: NSView {
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
}

struct VideoSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerNSView {
        let view = PlayerNSView()
        view.wantsLayer = true
        (view.layer as? AVPlayerLayer)?.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: PlayerNSView, context: Context) {
        (view.layer as? AVPlayerLayer)?.player = player
    }
}
