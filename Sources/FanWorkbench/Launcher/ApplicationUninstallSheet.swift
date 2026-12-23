import SwiftUI

struct ApplicationUninstallSheet: View {
    let item: LauncherItem
    let thumbnail: LauncherThumbnail
    let service: ApplicationUninstaller
    let refresh: @MainActor () async -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = Session()

    @MainActor private final class Session: ObservableObject {
        @Published var attempt = 0
        @Published var phase = Phase.inspecting
        @Published var selected: Set<URL> = []
        var preferFinder = false
    }

    private enum Phase {
        case inspecting, blocked(String), review(ApplicationUninstaller.Plan), moving
        case finder(ApplicationUninstaller.Plan, ApplicationUninstaller.FinderMove, String?)
        case finished(ApplicationUninstaller.Plan, [ApplicationUninstaller.Outcome])
    }

    private var busy: Bool {
        if case .moving = session.phase { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                if case .finished(_, let results) = session.phase {
                    let complete = results.count == session.selected.count && results.allSatisfy { $0.problem == nil }
                    let cancelled = results.first?.problem == .cancelled
                    Image(systemName: complete ? "checkmark.circle.fill" : cancelled ? "minus.circle" : "exclamationmark.triangle.fill")
                        .font(.system(size: 38)).foregroundStyle(complete ? Color.green : cancelled ? Color.secondary : Color.orange)
                        .frame(width: 52, height: 52).accessibilityHidden(true)
                } else {
                    AppIcon(thumbnail: thumbnail, size: 52)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("卸载“\(item.name)”").font(.title2.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle).help(item.name)
                    Text(item.identifier).foregroundStyle(.secondary).lineLimit(1)
                        .truncationMode(.middle).help(item.identifier).textSelection(.enabled)
                }
            }
            Divider()
            switch session.phase {
            case .inspecting: progress("正在检查应用和关联文件…")
            case .blocked(let message):
                VStack(spacing: 12) {
                    Label(message, systemImage: "exclamationmark.triangle").multilineTextAlignment(.center)
                    Button("重新检查") { session.phase = .inspecting; session.attempt += 1 }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            case .review(let plan): review(plan)
            case .moving: progress(session.preferFinder ? "正在等待访达处理并核验移动结果…" : "正在复核并移到废纸篓…")
            case .finder(let plan, _, let message): finderReview(plan, message: message)
            case .finished(_, let results): report(results)
            }
            Divider()
            HStack {
                Spacer()
                if case .finished(let plan, let results) = session.phase {
                    if let failure = results.first?.problem,
                       failure == .permission || failure == .automationDenied || failure == .finderFailed || (plan.useFinder && failure == .failed) {
                        Button("在访达中显示") { beginFinder(plan) }.accessibilityIdentifier("uninstall-finder")
                    }
                    if let problem = results.first?.problem, problem != .unverified {
                        Button("重新检查") {
                            if problem == .permission { session.preferFinder = true }
                            session.phase = .inspecting
                            session.attempt += 1
                        }
                            .accessibilityIdentifier("uninstall-retry")
                    }
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("uninstall-done")
                } else if case .finder(let plan, let move, _) = session.phase {
                    Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("uninstall-close")
                    Button(session.selected.count == 1 ? "核验移动结果" : "核验并继续", role: .destructive) {
                        confirm(plan, finderMove: move)
                    }.accessibilityIdentifier("uninstall-verify")
                } else {
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
                        .accessibilityIdentifier("uninstall-cancel")
                    if case .review(let plan) = session.phase {
                        Button(plan.useFinder ? "通过访达移到废纸篓" : "移到废纸篓", role: .destructive) { confirm(plan) }
                            .accessibilityIdentifier("uninstall-confirm")
                    }
                }
            }
        }
        .padding(22).frame(width: 530, height: 498)
        .background { GlassWash() }
        .interactiveDismissDisabled(busy)
        .task(id: session.attempt) {
            guard case .inspecting = session.phase else { return }
            do {
                let plan = try await service.inspect(item, preferFinder: session.preferFinder)
                try Task.checkCancellation()
                session.preferFinder = plan.useFinder
                session.selected = session.selected.isEmpty ? plan.defaults : session.selected.intersection(plan.entries.map(\.id))
                session.phase = .review(plan)
            } catch where !Task.isCancelled { session.phase = .blocked(error.localizedDescription) }
            catch { return }
        }
    }

    private func progress(_ text: String) -> some View {
        ProgressView(text).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func review(_ plan: ApplicationUninstaller.Plan) -> some View {
        let bytes = plan.entries.filter { session.selected.contains($0.id) }.reduce(Int64(0)) { $0 + $1.bytes }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("已选 \(session.selected.count) 项").fontWeight(.medium)
                Spacer()
                Text("清空废纸篓后预计释放 \(size(bytes))").monospacedDigit()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    row(plan.application)
                    ForEach(plan.related.filter { !$0.optionalData }) { row($0) }
                    if plan.related.contains(where: \.optionalData) {
                        Divider()
                        Text("可选数据 · 可能包含账号、设置和本地内容").font(.callout.weight(.medium))
                        ForEach(plan.related.filter(\.optionalData)) { row($0) }
                    } else if plan.related.isEmpty && plan.notes.isEmpty {
                        Text("未找到可确认归属的关联文件。").foregroundStyle(.secondary)
                    }
                    ForEach(plan.notes, id: \.self) { note in
                        Label(note, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled)
                    }
                }.padding(.trailing, 12).padding(.vertical, 3)
            }
            if plan.useFinder {
                Label("应用本体将交给访达移动。macOS 可能要求允许方匣控制访达，并验证管理员身份。", systemImage: "lock")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            Text("保留未勾选项、共享文件、文稿目录、钥匙串和系统组件。已移走的项目可在清空废纸篓前恢复。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ entry: ApplicationUninstaller.Entry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                FileCheckbox(title: entry.title, isOn: Binding(get: { session.selected.contains(entry.id) }, set: { value in
                    if value { session.selected.insert(entry.id) } else { session.selected.remove(entry.id) }
                })).fixedSize().disabled(entry.id == item.id)
                Spacer()
                Text(size(entry.bytes)).monospacedDigit().foregroundStyle(.secondary)
            }
            path(entry.id).padding(.leading, 22)
        }
    }

    private func path(_ url: URL) -> some View {
        Text(url.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func beginFinder(_ plan: ApplicationUninstaller.Plan) {
        guard case .finished = session.phase else { return }
        session.phase = .moving
        Task {
            do {
                let move = try await service.prepareFinder(plan)
                session.phase = .finder(plan, move, nil)
            } catch {
                session.phase = .blocked(error.localizedDescription)
            }
        }
    }

    private func finderReview(_ plan: ApplicationUninstaller.Plan, message: String?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("请在访达中将所选应用移到废纸篓").font(.headline)
            path(plan.application.id)
            if let message { Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            let pending = plan.related.filter { session.selected.contains($0.id) }
            Text(pending.isEmpty ? "返回后核验应用的位置。未选择关联文件。" : "核验原应用已在废纸篓后，将继续移走以下 \(pending.count) 项。关闭则保留这些文件。")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(pending) { entry in
                        Text(entry.title)
                        path(entry.id)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func confirm(_ plan: ApplicationUninstaller.Plan, finderMove: ApplicationUninstaller.FinderMove? = nil) {
        guard !busy else { return }
        session.phase = .moving
        Task { [selected = session.selected] in
            let results = await service.perform(plan, selected: selected, finderMove: finderMove)
            if let finderMove, results.first?.problem == .stillInstalled {
                session.phase = .finder(plan, finderMove, ApplicationUninstaller.Problem.stillInstalled.rawValue)
                return
            }
            await refresh()
            session.phase = .finished(plan, results)
        }
    }

    private func report(_ results: [ApplicationUninstaller.Outcome]) -> some View {
        let moved = results.filter { $0.problem == nil }.count
        let summary = switch results.first?.problem {
        case .permission: "权限不足，应用和关联文件仍在原处。"
        case .cancelled: "已取消卸载，关联文件未处理。"
        case .unverified: "无法核实应用的去向，关联文件未处理。"
        default: moved == 0 ? "未完成卸载，关联文件未处理。" : "已移到废纸篓 \(moved) 项，未完成 \(session.selected.count - moved) 项。"
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text(summary).font(.headline)
            if results.first?.problem == .automationDenied {
                Text("可在「系统设置 → 隐私与安全性 → 自动化」中允许方匣控制访达，或在访达中手动移到废纸篓。")
                    .fixedSize(horizontal: false, vertical: true)
            } else if results.first?.problem == .permission || results.first?.problem == .finderFailed {
                Text(session.preferFinder ? "可在访达中手动移到废纸篓，并按系统提示授权。" : "重新检查后可通过访达移到废纸篓，也可以在访达中手动移动。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(results) { result in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: result.problem == nil ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(result.problem == nil ? Color.secondary : Color.orange)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(result.entry.title)
                                path(result.id)
                                if let problem = result.problem { Text(problem.rawValue).font(.callout).textSelection(.enabled) }
                                if let diagnostic = result.diagnostic {
                                    Text(diagnostic).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 12)
            }
        }
    }
}

private struct FileCheckbox: NSViewRepresentable {
    let title: String
    @Binding var isOn: Bool

    @MainActor final class Coordinator: NSObject {
        var value: Binding<Bool>
        init(_ value: Binding<Bool>) { self.value = value }
        @objc func toggle(_ sender: NSButton) { value.wrappedValue = sender.state == .on }
    }

    func makeCoordinator() -> Coordinator { Coordinator($isOn) }

    func makeNSView(context: Context) -> NSButton {
        NSButton(checkboxWithTitle: title, target: context.coordinator, action: #selector(Coordinator.toggle(_:)))
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.value = $isOn
        button.title = title
        button.setAccessibilityIdentifier("uninstall-" + title)
        button.state = isOn ? .on : .off
        button.isEnabled = context.environment.isEnabled
    }
}
