import AppKit
import SwiftUI

// Native port of liquid-glass/controls/glass/tokens.ts and engine.ts.
// See ThirdParty/liquid-glass for the pinned upstream source and MIT notice.
public struct LiquidPalette {
    public let surface: NSColor
    public let track: NSColor
    public let frostCenter: NSColor
    public let frostEdge: NSColor
    public let well: NSColor
    public static let accent = rgb(0x3291ff)

    public init(dark: Bool) {
        surface = Self.rgb(dark ? 0x17181c : 0xdedfe2)
        track = Self.rgb(dark ? 0x34353b : 0xc6c5c9)
        frostCenter = Self.rgb(dark ? 0x2a2c31 : 0xf9fafc)
        frostEdge = Self.rgb(dark ? 0x1c1d21 : 0xe2e4e9)
        well = dark ? .white.withAlphaComponent(0.06) : .black.withAlphaComponent(0.055)
    }

    private static func rgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }
}

public struct LiquidSpring: Sendable {
    let omega: Double
    let zeta: Double

    public static let press = Self(omega: 16, zeta: 0.6)
    public static let hoverX = Self(omega: 17, zeta: 0.42)
    public static let hoverY = Self(omega: 12, zeta: 0.34)
    public static let slide = Self(omega: 14, zeta: 0.75)
    public static let budOut = Self(omega: 10.8, zeta: 0.75)
    public static let budIn = Self(omega: 31.46, zeta: 1)

    public var animation: Animation {
        .interpolatingSpring(mass: 1, stiffness: omega * omega, damping: 2 * omega * zeta)
    }

    // Closed-form unit step, starting at rest. Sampled only on AppKit tab changes.
    public func response(at time: Double) -> Double {
        let t = max(0, time)
        if zeta > 0.9995 { return 1 - (1 + omega * t) * exp(-omega * t) }
        let wd = omega * sqrt(1 - zeta * zeta)
        let decay = zeta * omega
        return 1 - exp(-decay * t) * (cos(wd * t) + decay / wd * sin(wd * t))
    }
}

public enum LiquidLens {
    // glass-lens.tsx: widen across travel, bulge more on the short axis.
    public static func swell(_ progress: CGFloat) -> CGSize {
        let p = max(-0.12, min(1.15, progress))
        return CGSize(width: 1 + 0.12 * p, height: 1 + 0.35 * p)
    }
}
