import SwiftUI

struct ApplicationInfo: Identifiable {
    let item: LauncherItem
    var id: URL { item.id }
    let version: String?
    let build: String?

    init?(_ item: LauncherItem) {
        guard item.isInstalled, let values = Bundle(url: item.id)?.infoDictionary else { return nil }
        self.item = item
        func value(_ key: String) -> String? {
            let text = (values[key] as? String ?? (values[key] as? NSNumber)?.stringValue ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        version = value("CFBundleShortVersionString")
        build = value("CFBundleVersion")
    }
}

struct ApplicationInfoSheet: View {
    let info: ApplicationInfo
    let thumbnail: LauncherThumbnail
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                AppIcon(thumbnail: thumbnail, size: 62)
                VStack(alignment: .leading, spacing: 4) {
                    Text(info.item.name).font(.title2.weight(.semibold)).lineLimit(2)
                        .help(info.item.name).accessibilityIdentifier("app-info-name")
                    Text(info.item.category.rawValue).foregroundStyle(.secondary)
                }
            }
            Divider()
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 12) {
                row("版本", info.version)
                row("构建号", info.build)
                row("应用标识符", info.item.identifier)
                row("位置", info.id.path)
            }.textSelection(.enabled)
            HStack {
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 460)
        .background { GlassWash() }
        .onExitCommand { dismiss() }
    }

    private func row(_ title: String, _ value: String?) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing).fixedSize()
            Text(value ?? "未提供").lineLimit(3).truncationMode(.middle).help(value ?? "未提供")
        }
    }
}
