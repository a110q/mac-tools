import AppKit
import Combine

enum LauncherSection: CaseIterable {
    case apps, recent, tools
}

enum Utility: String, CaseIterable {
    case calendar = "日历", focus = "专注计时", lock = "锁定屏幕", clean = "屏幕清洁"

    var legacyName: String {
        switch self {
        case .calendar: "日历"
        case .focus: "番茄时钟"
        case .lock: "锁屏"
        case .clean: "清洁模式"
        }
    }

    var keywords: String {
        switch self {
        case .calendar: "calendar 日期 农历 节日 节假日 假期 放假 调休 节气"
        case .focus: "pomodoro timer 专注 倒计时 番茄钟"
        case .lock: "lock screen 锁定"
        case .clean: "clean screen 擦屏 黑屏"
        }
    }
}

struct LauncherItem: Identifiable, Sendable {
    let id: URL
    let name: String
    let identifier: String
    let system: Bool
    let category: LauncherCategory
    let initial: String
    var isInstalled: Bool {
        FileManager.default.fileExists(atPath: id.path) && Bundle(url: id)?.bundleIdentifier == identifier
    }
    private let sortKey: String
    private let aliases: [String]

    init(url: URL, name: String, identifier: String, system: Bool, categoryType: String? = nil,
         alternateNames: [String] = []) {
        id = url
        self.name = name
        self.identifier = identifier
        self.system = system
        category = LauncherCategory.resolve(type: categoryType, identifier: identifier)
        let display = Self.index(name)
        sortKey = display.key
        if let first = sortKey.first, first.isASCII && first.isLetter {
            initial = first.uppercased()
        } else {
            initial = "#"
        }
        var names = Set(alternateNames)
        names.insert(url.deletingPathExtension().lastPathComponent)
        names.remove(name)
        aliases = display.aliases + names.flatMap(Self.searchNames)
    }

    static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.initial != rhs.initial {
            return rhs.initial == "#" || (lhs.initial != "#" && lhs.initial < rhs.initial)
        }
        let order = lhs.sortKey.compare(rhs.sortKey, options: .numeric)
        return order == .orderedSame ? lhs.identifier < rhs.identifier : order == .orderedAscending
    }

    static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .filter { !$0.isWhitespace }
    }

    static func searchNames(_ name: String) -> [String] {
        index(name).aliases
    }

    private static func index(_ name: String) -> (key: String, aliases: [String]) {
        let original = normalize(name)
        guard !name.utf8.allSatisfy({ $0 < 128 }) else { return (original, [original]) }
        // Foundation can transliterate 茄 as jiā even in 番茄.
        let phonetic = name.replacingOccurrences(of: "番茄", with: " fan qie ")
        guard let latin = phonetic.applyingTransform(.toLatin, reverse: false) else { return (original, [original]) }
        let initials = String(latin.split(whereSeparator: \.isWhitespace).compactMap(\.first))
        let key = normalize(latin)
        return (key, [original, key, normalize(initials)])
    }

    func rank(for query: String) -> Int {
        if aliases.contains(query) { return 0 }
        if aliases.contains(where: { $0.hasPrefix(query) }) { return 1 }
        return aliases.contains(where: { $0.contains(query) }) ? 2 : 3
    }
}

struct LauncherCatalog: Sendable {
    struct Folder: Sendable {
        let url: URL
        var system = false
        var optional = false
    }

    let items: [LauncherItem]
    let unavailable: [String]

    init(items: [LauncherItem] = [], unavailable: [String] = []) {
        self.items = items.sorted(by: LauncherItem.precedes)
        self.unavailable = unavailable
    }

    static var locations: [Folder] {
        let system = URL(fileURLWithPath: "/System/Applications", isDirectory: true)
        return [Folder(url: system, system: true), Folder(url: system.appendingPathComponent("Utilities"), system: true),
                Folder(url: URL(fileURLWithPath: "/Applications", isDirectory: true)),
                Folder(url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"), optional: true)]
    }

    // A foreign bundle can default to English even when Finder uses its Chinese name.
    private static func chineseNames(in bundle: Bundle, preferences: [String]) -> [String] {
        let languages = bundle.localizations.filter { $0.hasPrefix("zh") }
        guard !languages.isEmpty,
              let language = Bundle.preferredLocalizations(from: languages, forPreferences: preferences).first,
              let url = bundle.url(forResource: language, withExtension: "lproj"),
              let localized = Bundle(url: url) else { return [] }
        return ["CFBundleDisplayName", "CFBundleName"].compactMap { key in
            let value = localized.localizedString(forKey: key, value: nil, table: "InfoPlist")
            return value == key || value.isEmpty ? nil : value
        }
    }

    private static func applicationNames(in bundle: Bundle, finder: String, languages: [String]) -> (display: String, aliases: [String]) {
        let display = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            .flatMap { $0.isEmpty ? nil : $0 } ?? finder
        let chinese = chineseNames(in: bundle, preferences: languages + ["zh-Hans", "zh-Hant"])
        let other = [bundle.object(forInfoDictionaryKey: "CFBundleName"), bundle.infoDictionary?["CFBundleDisplayName"],
                     bundle.infoDictionary?["CFBundleName"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
        let aliases = [display, finder] + chinese + other
        let localized = languages.first?.hasPrefix("zh") == true ? aliases.first { $0.contains(/\p{Han}/) } : nil
        return (localized ?? display, aliases)
    }

    // Only enumerate the first level. Never recurse through folders or follow aliases.
    static func read(_ folders: [Folder], excluding ownID: String?) async -> LauncherCatalog {
        var items: [LauncherItem] = []
        var unavailable: [String] = []
        var seen = Set<String>()
        let files = FileManager.default
        let languages = Locale.preferredLanguages
        for folder in folders {
            do {
                let urls = try files.contentsOfDirectory(at: folder.url, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                                         options: [.skipsHiddenFiles]).sorted { $0.path < $1.path }
                for url in urls where url.pathExtension.lowercased() == "app" {
                    if Task.isCancelled { return LauncherCatalog() }
                    guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
                          let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, id != ownID,
                          bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                          (bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? NSNumber)?.boolValue != true,
                          let executable = bundle.executableURL, files.isExecutableFile(atPath: executable.path),
                          seen.insert(id).inserted else { continue }
                    let finder = (files.displayName(atPath: url.path) as NSString).deletingPathExtensionIfApp
                    let names = applicationNames(in: bundle, finder: finder, languages: languages)
                    let type = bundle.object(forInfoDictionaryKey: "LSApplicationCategoryType") as? String
                    items.append(LauncherItem(url: url, name: names.display, identifier: id, system: folder.system,
                                              categoryType: type, alternateNames: names.aliases))
                }
            } catch {
                if folder.optional && (error as? CocoaError)?.code == .fileReadNoSuchFile { continue }
                unavailable.append(folder.url.path)
            }
        }
        return LauncherCatalog(items: items, unavailable: unavailable)
    }
}

private extension NSString {
    var deletingPathExtensionIfApp: String { pathExtension.lowercased() == "app" ? deletingPathExtension : self as String }
}

@MainActor
final class LauncherModel: ObservableObject {
    private(set) var previousSection: LauncherSection = .tools
    @Published var section: LauncherSection = .tools {
        didSet {
            if section != oldValue {
                previousSection = oldValue
                folder = nil
                query = ""
                launchError = nil
            }
        }
    }
    @Published var utility: Utility = .calendar
    @Published var query = "" { didSet { updateResults() } }
    @Published var systemOnly = false { didSet { updateScope() } }
    @Published private(set) var category: LauncherCategory?
    @Published private(set) var initial: String?
    @Published private(set) var grouped = false
    @Published private(set) var folder: LauncherCategory?
    private(set) var folders: [LauncherCategory: [LauncherItem]] = [:]
    private(set) var categoryCounts: [LauncherCategory: Int] = [:]
    private(set) var initialCounts: [String: Int] = [:]
    @Published private(set) var page = 0
    private var pageAnchor = 0
    @Published private(set) var results: [LauncherItem] = []
    @Published private(set) var loading = false
    @Published private(set) var opening: URL?
    @Published private(set) var unavailable: [String] = []
    @Published var launchError: String?
    @Published var information: ApplicationInfo?
    @Published var uninstallTarget: LauncherItem?
    let uninstaller: ApplicationUninstaller
    @Published private(set) var columns = 7
    let timer = FocusTimer()
    let calendar = MonthSelection()
    let cleaning = CleaningSession()
    let appearance: LauncherAppearance
    private(set) var icons = LauncherIcons()
    private var recent: [URL] = []
    private var catalog: [LauncherItem] = []
    private var scope: [LauncherItem] = []
    private var loaded = false
    private let load: () async -> LauncherCatalog
    private let opener: @MainActor (LauncherItem) async throws -> Void

    init(appearance: LauncherAppearance = LauncherAppearance(), uninstaller: ApplicationUninstaller = .live,
         load: @escaping () async -> LauncherCatalog = {
             await LauncherCatalog.read(LauncherCatalog.locations, excluding: Bundle.main.bundleIdentifier)
         },
         opener: @escaping @MainActor (LauncherItem) async throws -> Void = LauncherModel.openApplication) {
        self.appearance = appearance
        self.uninstaller = uninstaller
        self.load = load
        self.opener = opener
    }

    var tools: [Utility] {
        let needle = LauncherItem.normalize(query)
        guard !needle.isEmpty else { return Utility.allCases }
        return Utility.allCases.filter { tool in
            [tool.rawValue, tool.legacyName].contains { name in
                LauncherItem.searchNames(name).contains { $0.contains(needle) }
            } || tool.keywords.contains(needle)
        }
    }

    func selectTool(_ tool: Utility) {
        if section != .tools { section = .tools }
        if !query.isEmpty { query = "" }
        launchError = nil
        utility = tool
    }

    var slots: Int { columns * 3 }
    var hasFilters: Bool { category != nil || initial != nil || systemOnly || folder != nil }
    var pageCount: Int { max(1, (results.count + slots - 1) / slots) }
    var showingFolders: Bool { section == .apps && grouped && folder == nil }
    var folderOrder: [LauncherCategory] { LauncherCategory.allCases.filter { folders[$0] != nil } }
    var visible: [LauncherItem] { showingFolders ? [] : items(on: page) }

    var iconQueue: [URL] {
        if showingFolders { return folderOrder.flatMap { folders[$0, default: []].prefix(4).map(\.id) } }
        return [page, page + 1, page - 1].flatMap { items(on: $0).map(\.id) }
    }

    func items(on index: Int) -> [LauncherItem] {
        guard (0..<pageCount).contains(index) else { return [] }
        return Array(results.dropFirst(index * slots).prefix(slots))
    }

    func resize(width: CGFloat) {
        let count = width < 710 ? 5 : (width < 830 ? 6 : 7)
        guard columns != count else { return }
        columns = count
        // Repeated width changes should keep the same item, not round down a page each time.
        let target = pageAnchor / slots
        if page != target { page = target }
    }

    func go(to value: Int) {
        let target = min(max(0, value), pageCount - 1)
        if page != target {
            pageAnchor = target * slots
            page = target
        }
    }

    func refresh(force: Bool = false) async {
        guard section != .tools, !loading, force || !loaded else { return }
        loading = true
        defer { loading = false }
        let data = await load()
        guard !Task.isCancelled else { return }
        loaded = true
        if force { icons = LauncherIcons() }
        catalog = data.items
        unavailable = data.unavailable
        launchError = nil
        recent = recent.filter { id in catalog.contains { $0.id == id } }
        updateScope()
    }

    func select(category choice: LauncherCategory?) {
        guard section == .apps, choice != category else { return }
        if let choice, categoryCounts[choice] == nil { return }
        category = choice
        folder = nil
        updateResults()
    }

    func toggleFolders() {
        guard section == .apps else { return }
        grouped.toggle()
        folder = nil
        updateResults()
    }

    func openFolder(_ choice: LauncherCategory) {
        guard showingFolders, !loading, folders[choice] != nil else { return }
        folder = choice
        updateResults()
    }

    func closeFolder() {
        guard folder != nil else { return }
        folder = nil
        updateResults()
    }

    func select(initial choice: String?) {
        guard section == .apps, choice != initial else { return }
        if let choice, initialCounts[choice] == nil { return }
        initial = choice
        updateResults()
    }

    func clearFilters() {
        category = nil
        initial = nil
        folder = nil
        systemOnly = false
    }

    private func updateScope() {
        scope = systemOnly ? catalog.filter(\.system) : catalog
        categoryCounts = scope.reduce(into: [:]) { $0[$1.category, default: 0] += 1 }
        if let category, categoryCounts[category] == nil { self.category = nil }
        if let folder, categoryCounts[folder] == nil { self.folder = nil }
        updateResults()
    }

    private func updateResults() {
        var source: [LauncherItem]
        switch section {
        case .tools: source = []
        case .recent: source = recent.compactMap { url in catalog.first { $0.id == url } }
        case .apps:
            source = category.map { choice in scope.filter { $0.category == choice } } ?? scope
            if let folder { source = source.filter { $0.category == folder } }
            // Only drop a vanished group, never widen the user's selection while typing.
            if let initial, !source.contains(where: { $0.initial == initial }) { self.initial = nil }
        }
        let needle = LauncherItem.normalize(query)
        if !needle.isEmpty {
            let matches = source.map { ($0, $0.rank(for: needle)) }
            source = matches.filter { $0.1 < 3 }.sorted { $0.1 < $1.1 }.map(\.0)
        }
        if section == .apps {
            initialCounts = source.reduce(into: [:]) { $0[$1.initial, default: 0] += 1 }
            if let initial { source = source.filter { $0.initial == initial } }
        }
        folders = showingFolders ? Dictionary(grouping: source, by: \.category) : [:]
        results = source
        pageAnchor = 0
        page = 0
    }

    func launch(_ item: LauncherItem) async {
        guard section != .tools, !loading, opening == nil, uninstallTarget == nil,
              visible.contains(where: { $0.id == item.id }) else { return }
        opening = item.id
        launchError = nil
        defer { opening = nil }
        do {
            try await opener(item)
            recent.removeAll { $0 == item.id }
            recent.insert(item.id, at: 0)
            if section == .recent { updateResults() }
        } catch {
            launchError = "无法打开“\(item.name)”：\(error.localizedDescription)"
        }
    }

    static func openApplication(_ item: LauncherItem) async throws {
        guard item.isInstalled else { throw CocoaError(.fileReadNoSuchFile) }
        _ = try await NSWorkspace.shared.openApplication(at: item.id, configuration: .init())
    }
}
