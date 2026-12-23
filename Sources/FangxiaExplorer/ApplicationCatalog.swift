import Foundation

struct DeskApplication: Equatable {
    let url: URL
    let name: String
    let modified: Date
    private let names: [String]
    private let phonetics: [String]

    init(url: URL, localizedName: String?, modified: Date) {
        self.url = url
        self.modified = modified
        let base = url.deletingPathExtension().lastPathComponent
        let label = localizedName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = label.lowercased().hasSuffix(".app") ? String(label.dropLast(4)) : label
        name = title.isEmpty ? base : title
        names = [name, base, url.lastPathComponent].map(Self.fold)
        // Transliterate once during discovery, never for each keystroke.
        phonetics = Set([name, base]).flatMap { value -> [String] in
            let latin = value.applyingTransform(.toLatin, reverse: false) ?? value
            let words = latin.split(whereSeparator: { $0.isWhitespace || $0 == "-" || $0 == "_" })
            var variants = [Self.fold(latin), Self.fold(String(words.compactMap(\.first)))]
            // Foundation transliterates 行 as xing even in words pronounced hang.
            for word in ["命令行", "银行", "行业", "行号"] where value.contains(word) {
                let alternate = word.replacingOccurrences(of: "行", with: "航")
                let spelling = value.replacingOccurrences(of: word, with: alternate).applyingTransform(.toLatin, reverse: false) ?? value
                variants += [Self.fold(spelling), Self.fold(String(spelling.split(whereSeparator: \.isWhitespace).compactMap(\.first)))]
            }
            return variants
        }.sorted()
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive], locale: Locale(identifier: "zh_CN"))
            .filter { !$0.isWhitespace }
    }

    func rank(for query: String) -> Int? {
        if names.contains(query) { return 0 }
        if names.contains(where: { $0.hasPrefix(query) }) { return 1 }
        if phonetics.contains(query) { return 2 }
        if names.contains(where: { $0.contains(query) }) { return 3 }
        if phonetics.contains(where: { $0.hasPrefix(query) }) { return 4 }
        return phonetics.contains(where: { $0.contains(query) }) ? 5 : nil
    }
}

/// A launcher index only. A result never becomes part of a file command's selection.
struct ApplicationCatalog {
    static var live: Self {
        let env = ProcessInfo.processInfo.environment
        if env["CHUANGGE_UI_TEST_OFFSCREEN"] == "1", let path = env["CFFIXED_USER_HOME"] {
            let home = URL(fileURLWithPath: path, isDirectory: true)
            return Self(root: home.appendingPathComponent("TestMac", isDirectory: true), home: home)
        }
        return Self()
    }
    let applications: URL
    let system: URL
    let personal: URL

    init(root: URL = URL(fileURLWithPath: "/", isDirectory: true), home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        applications = root.appendingPathComponent("Applications", isDirectory: true)
        system = root.appendingPathComponent("System/Applications", isDirectory: true)
        personal = home.appendingPathComponent("Applications", isDirectory: true)
    }

    struct Snapshot {
        var apps: [DeskApplication] = []
        var failures: [String] = []
    }

    func read() -> Snapshot {
        var result = Snapshot(), seen = Set<String>()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isApplicationKey, .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .contentModificationDateKey]
        // One extra level covers Utilities and vendor folders without descending into app bundles.
        func scan(_ directory: URL, top: Bool) {
            do {
                let children = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
                for child in children {
                    guard let values = try? child.resourceValues(forKeys: keys) else { continue }
                    if child.pathExtension.lowercased() == "app", values.isApplication == true {
                        guard seen.insert(child.resolvingSymlinksInPath().path).inserted else { continue }
                        result.apps.append(DeskApplication(url: child, localizedName: fm.displayName(atPath: child.path),
                                                           modified: values.contentModificationDate ?? .distantPast))
                    } else if top, values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true {
                        scan(child, top: false)
                    }
                }
            } catch {
                let code = (error as NSError).code
                if directory == personal && [NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(code) { return }
                result.failures.append(directory.path + "：" + error.localizedDescription)
            }
        }
        for directory in [applications, system, personal] { scan(directory, top: true) }
        result.apps.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        return result
    }
}

final class ApplicationPins: NSObject {
    static let shared = ApplicationPins(defaults: explorerDefaults)
    static let changed = Notification.Name("ApplicationPins.changed")
    private let defaults: UserDefaults
    private let key = "applicationPins.v1"
    var paths: [String] { defaults.stringArray(forKey: key) ?? [] }

    init(defaults: UserDefaults) { self.defaults = defaults }

    func toggle(_ url: URL) {
        var next = paths
        if next.contains(url.path) { next.removeAll { $0 == url.path } }
        else { next.append(url.path) }
        defaults.set(next, forKey: key)
        NotificationCenter.default.post(name: Self.changed, object: self)
    }
}
