import FangxiaAppearance
import SwiftUI

struct ApplicationCategoryMenu: View {
    @ObservedObject var model: LauncherModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let title = model.category?.rawValue ?? "全部分类"
        let counts = model.categoryCounts
        Menu {
            Picker("应用分类", selection: Binding(get: { model.category }, set: { model.select(category: $0) })) {
                Text("全部分类（\(counts.values.reduce(0, +))）").tag(LauncherCategory?.none)
                ForEach(LauncherCategory.allCases, id: \.self) { category in
                    if let count = counts[category] {
                        Text("\(category.rawValue)（\(count)）").tag(Optional(category))
                    }
                }
            }.pickerStyle(.inline).labelsHidden()
        } label: {
            Label(title, systemImage: "square.grid.2x2")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.category == nil ? Color.primary : Palette.accent(scheme))
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .disabled(model.loading || counts.isEmpty)
        .accessibilityIdentifier("launcher-category")
        .accessibilityLabel("应用分类").accessibilityValue(title).help("按应用分类筛选")
    }
}

struct ApplicationInitials: View {
    @ObservedObject var model: LauncherModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still
    @Namespace private var highlight
    private static let letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ#".map(String.init)

    var body: some View {
        HStack(spacing: 0) {
            option(nil, count: model.initialCounts.values.reduce(0, +)).frame(width: 46)
            ForEach(Self.letters, id: \.self) { letter in
                option(letter, count: model.initialCounts[letter, default: 0])
            }
        }
        .frame(maxWidth: 758).padding(.horizontal, 4)
        .background { GlassSurface(shape: Capsule(), frosted: true) }
        .animation(still ? nil : LiquidSpring.slide.animation, value: model.initial)
        .disabled(model.loading)
    }

    private func option(_ letter: String?, count: Int) -> some View {
        let selected = model.initial == letter
        let title = letter.map { $0 == "#" ? "数字和符号" : "首字母 \($0)" } ?? "全部首字母"
        return Button { model.select(initial: letter) } label: {
            Text(letter ?? "全部")
                .font(.system(size: 12, weight: selected ? .bold : .medium, design: .rounded))
                .foregroundStyle(selected ? (scheme == .dark ? Color.black : .white) : .primary.opacity(0.85))
                .frame(maxWidth: .infinity).frame(height: 22)
                .background {
                    if selected {
                        Capsule().fill(scheme == .dark ? MonitorInk.mint : Palette.accent(.light)).padding(.horizontal, 1)
                            .matchedGeometryEffect(id: "initial", in: highlight)
                    }
                }
                .frame(height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(letter != nil && count == 0)
        .accessibilityIdentifier("launcher-initial-\(letter ?? "all")")
        .accessibilityLabel(title).accessibilityValue("\(count) 个应用")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(title) · \(count) 个应用")
    }
}
