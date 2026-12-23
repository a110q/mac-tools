public enum CoolingPreset: UInt8, CaseIterable, Sendable {
    // The raw value is the preset ID sent over the live session socket.
    case light = 1, enhanced, strong

    public var title: String {
        switch self {
        case .light: "轻度散热"
        case .enhanced: "加强散热"
        case .strong: "强力散热"
        }
    }

    public func targets(for fans: [FanReading]) -> [Int]? {
        guard !fans.isEmpty else { return nil }
        let fraction = switch self {
        case .light: 0.35
        case .enhanced: 0.60
        case .strong: 0.85
        }
        var targets: [Int] = []
        for fan in fans {
            guard let min = fan.minimum, let max = fan.maximum, min < max else { return nil }
            let speed = Double(min) + (Double(max) - Double(min)) * fraction
            let rounded = Int((speed / 50).rounded()) * 50
            targets.append(Swift.min(max, Swift.max(min, rounded)))
        }
        return targets
    }
}
