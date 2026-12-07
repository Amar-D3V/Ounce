// Draws the Ounce app icon (Assets.xcassets/OunceIcon.appiconset/icon.png): swift tools/make_icon.swift <out.png>
import CoreGraphics
import ImageIO
import Foundation
import UniformTypeIdentifiers
let n = 1024
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let c = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(colorSpace: cs, components: [r, g, b, a])! }
// background: near-black with a soft lift toward the top
let bg = CGGradient(colorsSpace: cs, colors: [col(0.16, 0.17, 0.20), col(0.06, 0.06, 0.08)] as CFArray, locations: [0, 1])!
c.drawLinearGradient(bg, start: CGPoint(x: 0, y: CGFloat(n)), end: CGPoint(x: 0, y: 0), options: [])
let center = CGPoint(x: 512, y: 512), radius: CGFloat = 270, width: CGFloat = 112
// the ring in two halves: blue on the left, red on the right, each with a slight vertical sheen
func half(_ from: CGFloat, _ to: CGFloat, _ top: CGColor, _ bottom: CGColor) {
    c.saveGState()
    let p = CGMutablePath()
    p.addArc(center: center, radius: radius, startAngle: from, endAngle: to, clockwise: false)
    c.addPath(p.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .round, miterLimit: 1))
    c.clip()
    let g = CGGradient(colorsSpace: cs, colors: [top, bottom] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: 820), end: CGPoint(x: 0, y: 200), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
}
let gap: CGFloat = 0.10
half(.pi / 2 + gap, 3 * .pi / 2 - gap, col(0.20, 0.86, 1.0), col(0.0, 0.58, 0.86))
half(-.pi / 2 + gap, .pi / 2 - gap, col(1.0, 0.42, 0.46), col(0.90, 0.20, 0.27))
// a small white dot inside, like a drop: the "ounce"
c.setFillColor(col(0.97, 0.97, 0.98))
c.fillEllipse(in: CGRect(x: 512 - 54, y: 512 - 54, width: 108, height: 108))
let img = c.makeImage()!
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
