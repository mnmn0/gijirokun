// ぎじろくんのアプリアイコン(1024×1024 PNG)を描く。
//   swift scripts/make-icon.swift <出力.png>
// 「声(波形)が文字(行)になる」図柄。scripts/make-icon.sh から呼ばれる。
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let size: CGFloat = 1024
guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("使い方: swift scripts/make-icon.swift <出力.png>\n".utf8))
    exit(1)
}

let space = CGColorSpace(name: CGColorSpace.sRGB)!
let context = CGContext(
    data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: space, components: [r / 255, g / 255, b / 255, a])!
}

// 角丸の土台(macOS のアイコンの余白に合わせて一回り小さく)。
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let platePath = CGPath(roundedRect: plate, cornerWidth: 186, cornerHeight: 186, transform: nil)

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0, 0, 0, 0.3))
context.addPath(platePath)
context.setFillColor(color(60, 70, 200))
context.fillPath()
context.restoreGState()

context.saveGState()
context.addPath(platePath)
context.clip()
let gradient = CGGradient(
    colorsSpace: space,
    colors: [color(88, 101, 242), color(124, 77, 232), color(190, 75, 190)] as CFArray,
    locations: [0, 0.55, 1])!
context.drawLinearGradient(
    gradient, start: CGPoint(x: plate.minX, y: plate.maxY), end: CGPoint(x: plate.maxX, y: plate.minY),
    options: [])
// 上からの淡い光。
let glow = CGGradient(
    colorsSpace: space, colors: [color(255, 255, 255, 0.22), color(255, 255, 255, 0)] as CFArray,
    locations: [0, 1])!
context.drawLinearGradient(
    glow, start: CGPoint(x: 512, y: plate.maxY), end: CGPoint(x: 512, y: 512), options: [])
context.restoreGState()

// 左: 波形の棒。
let centerY: CGFloat = 512
let barWidth: CGFloat = 46
let barHeights: [CGFloat] = [150, 330, 470, 250, 120]
var x: CGFloat = 214
context.setFillColor(color(255, 255, 255))
for height in barHeights {
    let bar = CGRect(x: x, y: centerY - height / 2, width: barWidth, height: height)
    context.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
    context.fillPath()
    x += barWidth + 28
}

// 右: 文字の行。
let lineHeight: CGFloat = 46
let lineX: CGFloat = 606
let lines: [(y: CGFloat, width: CGFloat, alpha: CGFloat)] = [
    (centerY + 104, 204, 1), (centerY - lineHeight / 2, 204, 0.82), (centerY - 150, 128, 0.64),
]
for line in lines {
    let rect = CGRect(x: lineX, y: line.y, width: line.width, height: lineHeight)
    context.setFillColor(color(255, 255, 255, line.alpha))
    context.addPath(
        CGPath(roundedRect: rect, cornerWidth: lineHeight / 2, cornerHeight: lineHeight / 2, transform: nil))
    context.fillPath()
}

let url = URL(fileURLWithPath: CommandLine.arguments[1])
guard let image = context.makeImage(),
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
else { exit(1) }
CGImageDestinationAddImage(destination, image, nil)
exit(CGImageDestinationFinalize(destination) ? 0 : 1)
