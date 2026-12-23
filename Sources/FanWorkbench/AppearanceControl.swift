import FangxiaAppearance
import SwiftUI

extension AppAppearance {
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }
}

@MainActor final class AppearancePreference: ObservableObject {
    private let defaults: UserDefaults
    @Published private(set) var value: AppAppearance

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        value = .read(defaults)
    }

    func select(_ choice: AppAppearance) {
        guard choice != value else { return }
        defaults.set(choice.rawValue, forKey: AppAppearance.key)
        value = choice
        choice.apply()
    }
}

struct AppearanceControl: View {
    @ObservedObject var preference: AppearancePreference
    var body: some View {
        Menu {
            AppearanceChoices(preference: preference)
        } label: {
            Label("外观", systemImage: preference.value.symbol).labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("外观 · \(preference.value.title)")
        .accessibilityIdentifier("app-appearance")
        .accessibilityValue(preference.value.title)
    }
}

struct AppearanceChoices: View {
    @ObservedObject var preference: AppearancePreference
    var body: some View {
        ForEach(AppAppearance.allCases, id: \.self) { choice in
            Button { preference.select(choice) } label: {
                Label(choice.title, systemImage: preference.value == choice ? "checkmark" : choice.symbol)
            }
        }
    }
}
