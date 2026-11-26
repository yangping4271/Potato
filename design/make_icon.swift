import AppKit
// Potato 图标：石墨色圆角底板 + 视觉居中的圆角播放三角
let cs = CGColorSpace(name: CGColorSpace.sRGB)!
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a) }
func gradient(_ colors: [CGColor]) -> CGGradient { CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: nil)! }

func render(_ px: Int) -> Data {
    let s = CGFloat(px), k = s / 1024
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // 底板（macOS 网格 824，四周留 100）
    let plate = CGPath(roundedRect: CGRect(x: 100 * k, y: 100 * k, width: 824 * k, height: 824 * k),
                       cornerWidth: 185 * k, cornerHeight: 185 * k, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 28 * k, color: rgb(0, 0, 0, 0.35))
    ctx.addPath(plate); ctx.setFillColor(rgb(28, 28, 30)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(plate); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(58, 58, 62), rgb(22, 22, 24)]), start: CGPoint(x: 0, y: 924 * k), end: CGPoint(x: 0, y: 100 * k), options: [])
    // 顶部柔光
    ctx.drawRadialGradient(gradient([rgb(255, 255, 255, 0.10), rgb(255, 255, 255, 0)]),
                           startCenter: CGPoint(x: 512 * k, y: 980 * k), startRadius: 0,
                           endCenter: CGPoint(x: 512 * k, y: 980 * k), endRadius: 620 * k, options: [])
    ctx.restoreGState()
    // 内描边
    ctx.addPath(CGPath(roundedRect: CGRect(x: 101 * k, y: 101 * k, width: 822 * k, height: 822 * k), cornerWidth: 184 * k, cornerHeight: 184 * k, transform: nil))
    ctx.setStrokeColor(rgb(255, 255, 255, 0.08)); ctx.setLineWidth(2 * k); ctx.strokePath()

    // 三角形：重心落在画布中心
    let h: CGFloat = 470, w = h * 0.88, L = 512 - w / 3
    let a = CGPoint(x: L * k, y: (512 - h / 2) * k), b = CGPoint(x: L * k, y: (512 + h / 2) * k), c = CGPoint(x: (L + w) * k, y: 512 * k)
    let tri = CGMutablePath(), r = 62 * k
    tri.move(to: CGPoint(x: a.x, y: 512 * k))
    tri.addArc(tangent1End: b, tangent2End: c, radius: r)
    tri.addArc(tangent1End: c, tangent2End: a, radius: r)
    tri.addArc(tangent1End: a, tangent2End: b, radius: r)
    tri.closeSubpath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * k), blur: 30 * k, color: rgb(0, 0, 0, 0.5))
    ctx.addPath(tri); ctx.setFillColor(rgb(240, 240, 242)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tri); ctx.clip()
    ctx.drawLinearGradient(gradient([rgb(255, 255, 255), rgb(206, 206, 212)]), start: b, end: CGPoint(x: c.x, y: a.y), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    ctx.restoreGState()
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

let out = CommandLine.arguments[1]
var images: [String] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try! render(pt * scale).write(to: URL(fileURLWithPath: "\(out)/\(name)"))
        images.append(#"{"idiom":"mac","size":"\#(pt)x\#(pt)","scale":"\#(scale)x","filename":"\#(name)"}"#)
    }
}
try! #"{"images":[\#(images.joined(separator: ","))],"info":{"version":1,"author":"xcode"}}"#.write(toFile: "\(out)/Contents.json", atomically: true, encoding: .utf8)
try! render(1024).write(to: URL(fileURLWithPath: "design/icon-preview.png"))
