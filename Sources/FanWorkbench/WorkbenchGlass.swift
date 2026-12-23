import AppKit
import FanCore
import FangxiaAppearance
import SwiftUI

enum Palette {
    static func warning(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? .orange : Color(red: 0.64, green: 0.30, blue: 0.02)
    }

    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.33, green: 0.86, blue: 0.76) : Color(red: 0, green: 0.42, blue: 0.37)
    }

    static func fan(_ index: Int, scheme: ColorScheme) -> Color {
        if index.isMultiple(of: 2) {
            return scheme == .dark ? accent(scheme) : Color(red: 0, green: 0.52, blue: 0.46)
        }
        return scheme == .dark ? Color(red: 0.46, green: 0.71, blue: 1) : Color(red: 0.12, green: 0.42, blue: 0.87)
    }
}

struct ModeSwitch: View {
    @ObservedObject var model: WorkbenchModel
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    let reading: HardwareReading
    let compact: Bool

    var body: some View {
        let cancel = model.phase == .authorizing
        let auto = cancel ? "取消申请" : (model.canRestore ? "恢复自动" : "系统自动")
        HStack(spacing: 0) {
            segment(nil, symbol: cancel ? "xmark.circle" : "arrow.triangle.2.circlepath",
                    title: auto, detail: cancel ? "停止等待" : "macOS 调节",
                    enabled: model.canRestore || model.selectedMode == 0,
                    help: cancel ? "取消本次调速申请" : "由 macOS 自动控制风扇", action: model.restore)
            ForEach(CoolingPreset.allCases, id: \.rawValue) { preset in
                let index = Int(preset.rawValue)
                let speeds = WorkbenchModel.rpmList(preset.targets(for: reading.fans) ?? [])
                let description = (model.thermalBoost ? "降温后恢复：" : "目标：") + speeds + " RPM"
                Divider().frame(height: 24).opacity([index - 1, index].contains(model.selectedMode) ? 0 : 1)
                segment(preset, symbol: symbol(preset), title: preset.title,
                        detail: speeds + " RPM", enabled: model.canSelect(preset) || model.selectedMode == index,
                        help: model.restriction(for: preset) ?? description) { model.select(preset) }
            }
        }
        .padding(4)
        .background {
            let rail = RoundedRectangle(cornerRadius: 19, style: .continuous)
            let plain = opaque || contrast == .increased
            let palette = LiquidPalette(dark: scheme == .dark)
            rail.fill(Color(nsColor: plain ? palette.frostCenter : palette.well))
                .overlay(rail.strokeBorder(.primary.opacity(plain ? 0.36 : 0.11), lineWidth: 1))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("散热模式")
    }

    private func symbol(_ preset: CoolingPreset) -> String {
        switch preset {
        case .light: "leaf.fill"
        case .enhanced: "wind"
        case .strong: "bolt.fill"
        }
    }

    private func segment(_ preset: CoolingPreset?, symbol: String, title: String, detail: String, enabled: Bool,
                         help: String, action: @escaping () -> Void) -> some View {
        let index = Int(preset?.rawValue ?? 0)
        let selected = model.selectedMode == index
        let waiting = preset != nil && preset == model.requestedPreset && model.fresh &&
            [.authorizing, .applying, .switching].contains(model.phase)
        return Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.system(.callout, design: .rounded)).monospacedDigit()
                    .opacity(selected ? 0.95 : 0.76).fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(ModeSegmentStyle(preset: preset, symbol: symbol, selected: selected,
                                      waiting: waiting, compact: compact))
        .disabled(!enabled)
        .help(help)
        .accessibilityIdentifier("mode-\(index)")
        .accessibilityLabel(waiting ? "\(title)，\(detail)，等待确认" : "\(title)，\(detail)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ApplyButton: View {
    @ObservedObject var model: WorkbenchModel

    var body: some View {
        let button = Button("应用自定义转速", action: model.apply)
            .disabled(!model.canApply)
        if #available(macOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }
}
