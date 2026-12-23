import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func ink(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
            green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

func linear(_ context: CGContext, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
    let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil)!
    context.drawLinearGradient(gradient, start: start, end: end,
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func rounded(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat) -> CGPath {
    CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r, transform: nil)
}

func stroke(_ context: CGContext, _ path: CGPath, _ color: CGColor, _ width: CGFloat) {
    context.addPath(path)
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.strokePath()
}

func bitmap(size: Int) -> CGImage {
    // Supersample the handle and clasp, especially at Finder list sizes.
    let resolution = max(size, 128)
    let context = CGContext(data: nil, width: resolution, height: resolution, bitsPerComponent: 8,
                            bytesPerRow: 0, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(resolution) / 1024
    context.scaleBy(x: scale, y: -scale)
    context.translateBy(x: 0, y: -1024)

    let plate = CGMutablePath()
    plate.move(to: point(355, 100))
    plate.addLine(to: point(669, 100))
    plate.addCurve(to: point(924, 355), control1: point(861, 100), control2: point(924, 163))
    plate.addLine(to: point(924, 669))
    plate.addCurve(to: point(669, 924), control1: point(924, 861), control2: point(861, 924))
    plate.addLine(to: point(355, 924))
    plate.addCurve(to: point(100, 669), control1: point(163, 924), control2: point(100, 861))
    plate.addLine(to: point(100, 355))
    plate.addCurve(to: point(355, 100), control1: point(100, 163), control2: point(163, 100))
    plate.closeSubpath()

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -18 * scale), blur: 27 * scale,
                      color: ink(0x020915, 0.50))
    context.setFillColor(ink(0x071528))
    context.addPath(plate)
    context.fillPath()
    context.restoreGState()

    func paint(_ path: CGPath, _ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
        context.saveGState()
        context.addPath(path)
        context.clip(using: .evenOdd)
        linear(context, colors, start, end)
        context.restoreGState()
    }

    func cast(_ path: CGPath, down: CGFloat, blur: CGFloat) {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -down * scale), blur: blur * scale,
                          color: ink(0x00112D, 0.54))
        context.setFillColor(ink(0x052443))
        context.addPath(path)
        context.fillPath(using: .evenOdd)
        context.restoreGState()
    }

    let small = size <= 32
    paint(plate, [ink(0x244965), ink(0x0A2040), ink(0x061129)], point(250, 100), point(710, 920))
    paint(plate, [ink(0x85EFF8, 0.26), ink(0x2A6CB8, 0), ink(0x5282C4, 0.21)], point(130, 98), point(340, 930))
    stroke(context, plate, ink(0xAFDFFF, 0.42), 4)

    let handle = CGMutablePath()
    handle.addPath(rounded(361, 220, 302, 236, 81))
    handle.addPath(small ? rounded(426, 285, 172, 135, 25) : rounded(417, 276, 190, 147, 29))
    cast(handle, down: 12, blur: 21)
    paint(handle, [ink(0xFAFFFF), ink(0xDBF1F7), ink(0x85A6C1), ink(0x466785)], point(499, 220), point(526, 351))
    stroke(context, handle, ink(0xFFFFFF, 0.56), 3)

    let body = rounded(203, 359, 618, 419, 89)
    cast(body, down: 28, blur: 43)
    paint(body, [ink(0x043A62), ink(0x046F92), ink(0x009FA9), ink(0x055173)], point(733, 551), point(646, 802))
    paint(body, [ink(0x54FFE4, 0.69), ink(0x4BFFFC, 0), ink(0x003677, 0.54)], point(215, 580), point(814, 661))
    stroke(context, body, ink(0x8DFBFF, 0.4), 4)

    // The two sides of the lid dip towards the clasp like a shallow folded envelope.
    let lid = CGMutablePath()
    lid.move(to: point(286, 344))
    lid.addLine(to: point(738, 344))
    lid.addCurve(to: point(835, 441), control1: point(803, 344), control2: point(835, 376))
    lid.addLine(to: point(835, 472))
    lid.addQuadCurve(to: point(779, 539), control: point(835, 526))
    lid.addLine(to: point(512, 595))
    lid.addLine(to: point(245, 539))
    lid.addQuadCurve(to: point(189, 472), control: point(189, 526))
    lid.addLine(to: point(189, 441))
    lid.addCurve(to: point(286, 344), control1: point(189, 376), control2: point(221, 344))
    lid.closeSubpath()
    cast(lid, down: small ? 26 : 15, blur: small ? 9 : 19)
    paint(lid, [ink(0xE3FFF9), ink(0x54F9DC), ink(0x04CDC6), ink(0x0498BE)], point(300, 321), point(382, 596))
    paint(lid, [ink(0x019E98, 0), ink(0x006ED2, 0.63)], point(465, 456), point(843, 505))
    stroke(context, lid, ink(0xD1FFFF, 0.82), 5)

    // At list sizes a solid latch reads better than four subpixel inlays.
    let clasp = rounded(419, 475, 186, 186, 49)
    cast(clasp, down: 12, blur: 18)
    paint(clasp, [ink(0xFFFFFF), ink(0xEDF8FF), ink(0xB8DBE7)], point(493, 495), point(557, 658))
    stroke(context, clasp, ink(0xFFFFFF, 0.8), 4)
    if !small {
        for i in 0..<4 {
            let tile = rounded(CGFloat(454 + (i % 2) * 65), CGFloat(510 + (i / 2) * 65), 51, 51, 15)
            let colors = i == 1 ? [ink(0xFFBB3E), ink(0xFF7323)] : [ink(0x0C4365), ink(0x097E8F)]
            paint(tile, colors, point(454, tile.boundingBox.minY), point(454, tile.boundingBox.maxY))
        }
    }

    let full = context.makeImage()!
    if resolution == size { return full }
    let thumbnail = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    thumbnail.interpolationQuality = .high
    thumbnail.draw(full, in: CGRect(x: 0, y: 0, width: size, height: size))
    return thumbnail.makeImage()!
}

enum RenderError: Error {
    case usage
    case pngWrite(URL)
}

func writePNG(size: Int, url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw RenderError.pngWrite(url) }
    CGImageDestinationAddImage(destination, bitmap(size: size), nil)
    guard CGImageDestinationFinalize(destination) else { throw RenderError.pngWrite(url) }
}

// Generate the iconutil inputs and the shareable preview in one pass.
guard CommandLine.arguments.count == 3 else { throw RenderError.usage }
let iconset = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for dimension in [16, 32, 128, 256, 512] {
    let name = "icon_\(dimension)x\(dimension)"
    try writePNG(size: dimension, url: iconset.appendingPathComponent("\(name).png"))
    try writePNG(size: dimension * 2, url: iconset.appendingPathComponent("\(name)@2x.png"))
}
try writePNG(size: 256, url: URL(fileURLWithPath: CommandLine.arguments[2]))
