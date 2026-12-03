import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let iconset = output.appending(path: "BangumiIcon.iconset", directoryHint: .isDirectory)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerWidth: radius,
           cornerHeight: radius, transform: nil)
}

func line(_ context: CGContext, points: [CGPoint], color: CGColor, width: CGFloat) {
    context.beginPath()
    context.addLines(between: points)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color)
    context.strokePath()
}

func fill(_ context: CGContext, path: CGPath, color: CGColor) {
    context.addPath(path)
    context.setFillColor(color)
    context.fillPath()
}

func stroke(_ context: CGContext, path: CGPath, color: CGColor, width: CGFloat) {
    context.addPath(path)
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.strokePath()
}

func shade(_ context: CGContext, path: CGPath, colors: [CGColor], from start: CGPoint, to end: CGPoint) {
    context.saveGState()
    context.addPath(path)
    context.clip()
    let gradient = CGGradient(colorsSpace: colorSpace, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
}

func drawApp(_ context: CGContext) {
    let tile = CGMutablePath()
    tile.move(to: CGPoint(x: 384, y: 100))
    tile.addLine(to: CGPoint(x: 640, y: 100))
    tile.addCurve(to: CGPoint(x: 924, y: 384), control1: CGPoint(x: 888, y: 100), control2: CGPoint(x: 924, y: 136))
    tile.addLine(to: CGPoint(x: 924, y: 640))
    tile.addCurve(to: CGPoint(x: 640, y: 924), control1: CGPoint(x: 924, y: 888), control2: CGPoint(x: 888, y: 924))
    tile.addLine(to: CGPoint(x: 384, y: 924))
    tile.addCurve(to: CGPoint(x: 100, y: 640), control1: CGPoint(x: 136, y: 924), control2: CGPoint(x: 100, y: 888))
    tile.addLine(to: CGPoint(x: 100, y: 384))
    tile.addCurve(to: CGPoint(x: 384, y: 100), control1: CGPoint(x: 100, y: 136), control2: CGPoint(x: 136, y: 100))
    tile.closeSubpath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x10152F, alpha: 0.24))
    fill(context, path: tile, color: color(0xFFFFFF))
    context.restoreGState()
    shade(context, path: tile, colors: [color(0xFFFFFF), color(0xF2F3F8)],
          from: CGPoint(x: 512, y: 310), to: CGPoint(x: 512, y: 925))
    stroke(context, path: tile, color: color(0xFFFFFF, alpha: 0.75), width: 4)

    let play = CGMutablePath()
    play.move(to: CGPoint(x: 289, y: 328))
    play.addCurve(to: CGPoint(x: 420, y: 260), control1: CGPoint(x: 289, y: 251), control2: CGPoint(x: 353, y: 219))
    play.addLine(to: CGPoint(x: 756, y: 458))
    play.addCurve(to: CGPoint(x: 756, y: 566), control1: CGPoint(x: 802, y: 485), control2: CGPoint(x: 802, y: 539))
    play.addLine(to: CGPoint(x: 420, y: 764))
    play.addCurve(to: CGPoint(x: 289, y: 696), control1: CGPoint(x: 353, y: 805), control2: CGPoint(x: 289, y: 773))
    play.closeSubpath()

    context.beginTransparencyLayer(auxiliaryInfo: nil)
    shade(context, path: play, colors: [color(0xFF437C), color(0xCB38D5), color(0x6250F5)],
          from: CGPoint(x: 303, y: 268), to: CGPoint(x: 626, y: 692))
    context.setBlendMode(.destinationOut)
    line(context, points: [CGPoint(x: 414, y: 518), CGPoint(x: 477, y: 581), CGPoint(x: 598, y: 451)],
         color: color(0x000000), width: 62)
    context.endTransparencyLayer()
}

func drawMenu(_ context: CGContext) {
    let ink = color(0x000000)
    stroke(context, path: rounded(1.7, 3.0, 14.6, 12.0, 2.1), color: ink, width: 1.45)
    line(context, points: [CGPoint(x: 5.0, y: 3.8), CGPoint(x: 5.0, y: 14.2)], color: ink, width: 1.1)
    line(context, points: [CGPoint(x: 7.5, y: 9.2), CGPoint(x: 9.5, y: 11.1), CGPoint(x: 13.0, y: 7.3)],
         color: ink, width: 1.45)
}

func render(size: Int, designSize: CGFloat, to url: URL, draw: (CGContext) -> Void) throws {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                            bytesPerRow: 0, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setShouldAntialias(true)
    let scale = CGFloat(size) / designSize
    context.translateBy(x: 0, y: CGFloat(size))
    context.scaleBy(x: scale, y: -scale)
    draw(context)
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

for size in [16, 32, 128, 256, 512] {
    try render(size: size, designSize: 1024, to: iconset.appending(component: "icon_\(size)x\(size).png"), draw: drawApp)
    try render(size: size * 2, designSize: 1024, to: iconset.appending(component: "icon_\(size)x\(size)@2x.png"), draw: drawApp)
}
try render(size: 36, designSize: 18, to: output.appending(component: "MenuBarTemplate.png"), draw: drawMenu)
