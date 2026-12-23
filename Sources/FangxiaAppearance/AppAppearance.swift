import AppKit

public enum AppAppearance: String, CaseIterable, Sendable {
    case system, light, dark

    public static let key = "FangxiaAppearance"

    public static func read(_ defaults: UserDefaults) -> Self {
        Self(rawValue: defaults.string(forKey: key) ?? "") ?? .dark
    }

    @MainActor public func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
