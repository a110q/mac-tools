// Offline artwork for the launcher. Run from the project root; no rendering loop in the app.
import Foundation
import CoreGraphics
import ImageIO

typealias RGB = SIMD3<Double>
let light = CommandLine.arguments.contains("--light")
let width = 2160, height = 1620
var pixels = [UInt8](repeating: 0, count: width * height * 4)
func blend(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { a + (b - a) * min(1, max(0, t)) }

// Three broad folds of light. Keep the valley under the labels dark and continuous.
func silk(_ x: Double, _ y: Double) -> RGB {
    let u = x + 0.07 * sin(4.2 * y - 0.5)
    let edge = 0.31 + 0.25 * cos(3.7 * u - 0.6) - 0.21 * u
    let d = y - edge
    let turquoise = blend(RGB(31, 217, 170), RGB(20, 121, 244), u * 1.3)
    let hue = blend(turquoise, RGB(171, 93, 254), (u - 0.48) * 2.6)
    var rgb = light ? blend(RGB(234, 253, 250), RGB(245, 243, 255), x) : blend(RGB(5, 15, 26), RGB(17, 19, 40), x)
    let fold = 0.36 * exp(-abs(d) * 3.7) + 0.18 * exp(-abs(d - 0.04) * 13)
    rgb += (light ? (hue - rgb) * 0.67 : hue) * fold
    for i in 0...2 {
        let n = Double(i)
        let t = d + (0.045 + 0.06 * n) * cos(u * (4.8 + n) + n * 0.45) + 0.066 * n
        let intensity = exp(-abs(t) * (t > 0 ? 12 : 72)) * (0.14 + 0.07 * cos(9 * u + n))
        rgb += (light ? (RGB(repeating: 255) - rgb) * 2.8 : hue) * intensity
    }
    let base = y - 1.03 + 0.21 * sin(x * 3.8 - 2.14) + 0.26 * x
    let lower = blend(RGB(1, 144, 172), RGB(222, 81, 155), x * x)
    rgb += (light ? (lower - rgb) * 0.66 : lower) * (0.4 * exp(-abs(base) * (base > 0 ? 12 : 5)))
    let rim = base - 0.06 * sin(x * 6.2)
    rgb += (light ? (RGB(repeating: 255) - rgb) * 1.9 : lower) * (0.28 * exp(-abs(rim) * (rim > 0 ? 9 : 64)))
    return rgb
}

var seed: UInt32 = 71
for j in 0..<height {
    for i in 0..<width {
        let rgb = silk(Double(i) / Double(width), Double(j) / Double(height))
        seed = seed &* 1664525 &+ 1013904223
        let grain = Double(seed >> 24) / 64 - 2
        for k in 0..<3 { pixels[4 * (j * width + i) + k] = UInt8(clamping: Int(rgb[k] + grain)) }
    }
}
let provider = CGDataProvider(data: Data(pixels) as CFData)!
let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
let url = URL(fileURLWithPath: light ? "Resources/LauncherAuroraLight.jpg" : "Resources/LauncherAurora.jpg")
let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
precondition(CGImageDestinationFinalize(dest))
