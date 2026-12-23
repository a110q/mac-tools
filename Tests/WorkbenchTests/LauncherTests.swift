import AppKit
import FangxiaAppearance
import SwiftUI
import Testing
@testable import FanWorkbench

@MainActor
struct LauncherTests {
    private let folder = URL(fileURLWithPath: "dist/0.4.1", isDirectory: true).standardizedFileURL

    private func entries() -> [LauncherItem] {
        (0..<45).map { n in
            let name = n == 44 ? "系统设置" : (n == 0 ? "测试" + String(repeating: "长名称", count: 35) : "工具 \(n)")
            let filename = n == 44 ? "System Settings" : "Tool\(n)"
            return LauncherItem(url: folder.appendingPathComponent("\(filename).app"), name: name,
                                identifier: "test.item.\(n)", system: n == 44,
                                categoryType: n == 0 ? nil : "public.app-category.utilities")
        }
    }

    @Test func foldingSidebarKeepsPageAnchor() async {
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        model.go(to: 2)
        for width: CGFloat in [640, 720, 900, 700, 900] {
            model.resize(width: width)
            #expect(model.visible.contains { $0.id == apps[42].id })
        }
        model.query = "设置"
        model.resize(width: 640)
        #expect(model.page == 0 && model.visible.first?.id == apps[44].id)
    }

    @Test func calendarWeeksAndLeapDates() throws {
        let calendar = Calendar(identifier: .gregorian)
        let date = try #require(calendar.date(from: DateComponents(year: 2024, month: 1, day: 31)))
        let month = MonthSelection(now: date)
        month.shift(1)
        #expect(calendar.component(.day, from: month.date) == 29)
        #expect(month.days.count == 42)
        #expect(calendar.component(.weekday, from: try #require(month.days.first)) == 2)
        #expect(month.days.filter { calendar.component(.month, from: $0) == 2 }.count == 29)
        month.select(try #require(calendar.date(from: DateComponents(year: 2024, month: 2, day: 10))))
        #expect(month.lunar == "农历正月初一")
        month.shift(-2)
        #expect(calendar.component(.year, from: month.date) == 2023)
        month.select(.now)
        #expect(calendar.isDateInToday(month.date))
    }

    @Test func focusKeepsSubsecondsAndFinishesOnlyOnce() {
        var finished = 0
        let clock = FocusTimer { finished += 1 }
        let start = ContinuousClock.now
        #expect(clock.clock == "25:00")
        clock.configure(.focus, minutes: 1)
        clock.start(now: start)
        clock.configure(.rest)
        #expect(clock.kind == .focus)
        clock.pause(now: start + .milliseconds(10_500))
        #expect(clock.clock == "00:50" && clock.status == .paused)
        clock.tick(now: start + .seconds(120))
        #expect(clock.clock == "00:50")
        clock.start(now: start + .seconds(120))
        clock.tick(now: start + .milliseconds(169_499))
        #expect(clock.seconds == 1)
        clock.tick(now: start + .milliseconds(169_500))
        clock.tick(now: start + .seconds(200))
        #expect(clock.status == .done && clock.completed == 1 && finished == 1)
        clock.start(now: start + .seconds(200))
        #expect(clock.kind == .rest && clock.clock == "05:00")
        clock.tick(now: start + .seconds(500))
        #expect(clock.status == .done && clock.completed == 1 && finished == 2)
        clock.configure(.focus, minutes: 120)
        #expect(clock.duration == 90)
        clock.start()
        clock.reset()
        #expect(clock.status == .ready && clock.seconds == 5400)
    }

    @Test func cleaningCountdownIsBoundedAndCanBeCancelled() {
        let session = CleaningSession()
        let now = ContinuousClock.now
        session.beginCountdown(now: now)
        session.tick(now: now + .milliseconds(59_300))
        #expect(session.seconds == 1)
        session.tick(now: now + .seconds(60))
        #expect(session.seconds == 0)
        session.beginCountdown(now: now)
        session.end()
        session.tick(now: now + .seconds(2))
        #expect(session.seconds == 0)
    }

    @Test func noApplicationReadOnToolsAndNoScreenActionOnSelection() async {
        var loads = 0
        let model = LauncherModel(load: { loads += 1; return LauncherCatalog() })
        await model.refresh(force: true)
        for query in ["fanqie", "fqsz", "番茄", "pomodoro", "专注计时", "zzjs"] {
            model.query = query
            #expect(model.tools == [.focus])
        }
        model.query = "qingjie"
        #expect(model.tools == [.clean])
        model.utility = .clean
        model.query = "lock"
        #expect(model.tools == [.lock])
        #expect(loads == 0 && model.cleaning.seconds == 0)
    }

    @Test func applicationIndexUsesDisplayNameAndNaturalOrder() {
        let names = ["微信", " ３D", "ＷＰＳ", "Tool 10", "  apple", "Éclair", "百度", "tool 2", "!Box", "番茄钟", "系统设置"]
        let apps = names.enumerated().map { index, name in
            LauncherItem(url: folder.appendingPathComponent("Alias\(index).app"), name: name,
                         identifier: "test.sort.\(index)", system: false)
        }
        let ordered = LauncherCatalog(items: apps).items
        #expect(ordered.map(\.initial) == ["A", "B", "E", "F", "T", "T", "W", "W", "X", "#", "#"])
        #expect(ordered.prefix(9).map(\.name) == ["  apple", "百度", "Éclair", "番茄钟", "tool 2", "Tool 10", "微信", "ＷＰＳ", "系统设置"])
        #expect(ordered.map(\.id) == LauncherCatalog(items: apps.reversed()).items.map(\.id))
        #expect(apps[0].rank(for: "alias0") == 0 && apps[0].rank(for: "wx") == 0)
    }

    @Test func localizedApplicationSearch() async throws {
        let root = URL(fileURLWithPath: ".build/launcher-tests/\(UUID().uuidString)", isDirectory: true).standardizedFileURL
        let app = root.appendingPathComponent("WorkClient.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources/zh-Hans.lproj")
        let binary = contents.appendingPathComponent("MacOS/WorkClient")
        let files = FileManager.default
        try files.createDirectory(at: resources, withIntermediateDirectories: true)
        try files.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(files.createFile(atPath: binary.path, contents: Data(), attributes: [.posixPermissions: 0o700]))
        let info = ["CFBundleIdentifier": "test.localized.work", "CFBundlePackageType": "APPL",
                    "CFBundleExecutable": "WorkClient", "CFBundleDevelopmentRegion": "en",
                    "CFBundleDisplayName": "Doubao Work", "CFBundleName": "Work Studio"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        try "\"CFBundleName\" = \"豆包工作\";".write(to: resources.appendingPathComponent("InfoPlist.strings"),
                                                   atomically: true, encoding: .utf8)

        var reads = 0
        let model = LauncherModel(load: {
            reads += 1
            return await LauncherCatalog.read([.init(url: root)], excluding: nil)
        }, opener: { _ in })
        model.section = .apps
        await model.refresh()
        let item = try #require(model.visible.first)
        #expect(item.id == app && item.initial == "D")
        #expect(item.name == (Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "豆包工作" : "Doubao Work"))
        for term in ["豆", "豆包工作", "工作", "doubaogongzuo", "dbgz", "Doubao Work", "work studio", "WorkClient"] {
            model.query = term
            #expect(model.visible.map(\.id) == [app], "搜索：\(term)")
        }
        model.query = "豆"
        model.systemOnly = true
        #expect(model.visible.isEmpty)
        model.clearFilters()
        await model.launch(item)
        model.section = .recent
        model.query = "豆包"
        #expect(model.visible.map(\.id) == [app])
        #expect(reads == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_INSTALLED_DOUBAO"] == "1"))
    func installedDoubaoSearch() async throws {
        _ = NSApplication.shared
        let model = LauncherModel(opener: { _ in Issue.record("Search must not launch an app") })
        model.section = .apps
        model.query = "豆"
        await model.refresh()
        let view = LauncherView(model: model).environment(\.accessibilityEnabled, true)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 740),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        let id = "com.work.pc.doubao"
        func hasButton(_ node: AnyObject) -> Bool {
            if node.accessibilityIdentifier?() == "launcher-app-" + id { return true }
            return (node.accessibilityChildren?() ?? []).contains { hasButton($0 as AnyObject) }
        }
        for term in ["豆", "豆包工作", "doubao", "dbgz", "doubaogongzuo"] {
            model.query = term
            host.layoutSubtreeIfNeeded()
            let matches = model.visible.filter { $0.identifier == id }
            #expect(matches.count == 1, "搜索：\(term)")
            #expect(hasButton(host), "应用按钮：\(term)")
            if Locale.preferredLanguages.first?.hasPrefix("zh") == true {
                #expect(matches.first?.name == "豆包工作")
            }
        }
    }

    @Test func applicationCategoriesUseMetadataAndExactIdentifiers() {
        #expect(LauncherCategory.resolve(type: "public.app-category.developer-tools", identifier: "test") == .development)
        #expect(LauncherCategory.resolve(type: "public.app-category.role-playing-games", identifier: "test") == .games)
        #expect(LauncherCategory.resolve(type: "public.app-category.graphics-design", identifier: "test") == .creative)
        #expect(LauncherCategory.resolve(type: nil, identifier: "com.apple.Safari") == .browsers)
        #expect(LauncherCategory.resolve(type: nil, identifier: "com.jetbrains.intellij") == .development)
        #expect(LauncherCategory.resolve(type: "unknown", identifier: "test.com.apple.Safari") == .other)
    }

    @Test func combinedFiltersAndCatalogChanges() async throws {
        let apps = entries()
        var available = apps
        let model = LauncherModel(load: { LauncherCatalog(items: available) }, opener: { _ in })
        model.section = .apps
        await model.refresh()
        #expect(model.categoryCounts == [.utilities: 44, .other: 1])
        #expect(model.initialCounts == ["C": 1, "G": 43, "X": 1])
        model.go(to: 2)
        model.select(category: .utilities)
        #expect(model.page == 0 && model.results.count == 44 && model.initialCounts["C"] == nil)
        model.go(to: 2)
        model.select(initial: "G")
        #expect(model.page == 0 && model.results.map(\.id) == apps[1...43].map(\.id))
        model.select(initial: "C")
        model.select(category: .games)
        #expect(model.initial == "G" && model.category == .utilities)
        model.query = "gongju10"
        #expect(model.visible.map(\.id) == [apps[10].id] && model.initialCounts == ["G": 1])
        await model.launch(apps[10])
        model.query = "xtsz"
        #expect(model.visible.isEmpty && model.initialCounts == ["X": 1])
        model.clearFilters()
        #expect(model.query == "xtsz" && model.visible.map(\.id) == [apps[44].id])
        await model.launch(apps[44])
        model.query = ""
        model.select(category: .other)
        model.select(initial: "C")
        model.systemOnly = true
        #expect(model.category == nil && model.initial == nil && model.categoryCounts == [.utilities: 1])
        model.select(category: .utilities)
        model.select(initial: "X")
        model.section = .recent
        #expect(model.visible.map(\.id) == [apps[44].id, apps[10].id])
        model.section = .apps
        #expect(model.visible.map(\.id) == [apps[44].id])
        model.systemOnly = false
        available = [apps[0]]
        await model.refresh(force: true)
        #expect(model.category == nil && model.initial == nil && model.visible.map(\.id) == [apps[0].id])
        model.section = .recent
        #expect(model.results.isEmpty)
    }

    @Test func searchPaginationAndFailureRouting() async throws {
        let apps = entries()
        let settings = try #require(apps.last)
        var attempted: [URL] = []
        let model = LauncherModel(load: { LauncherCatalog(items: apps) }, opener: { item in
            attempted.append(item.id)
            if item.system { throw CocoaError(.fileReadNoSuchFile) }
        })
        model.section = .apps
        await model.refresh()
        #expect(model.pageCount == 3 && model.visible.count == 21)
        model.go(to: 9)
        #expect(model.page == 2 && model.visible.count == 3)
        model.resize(width: 640)
        #expect(model.columns == 5 && model.visible.contains(where: { $0.id == apps[42].id }))
        model.resize(width: 760)
        #expect(model.columns == 6 && model.page == 2)
        #expect(model.visible.map(\.id) == apps[36...44].map(\.id))
        // A stale tap from the last page must not open an app after paging away.
        model.go(to: 1)
        try #require(!model.visible.contains(where: { $0.id == settings.id }))
        await model.launch(settings)
        #expect(attempted.isEmpty)
        for word in ["System Settings", "设置", "XITONG", "xtsz", "ｓｙｓＴＥＭ"] {
            model.query = word
            #expect(model.page == 0 && model.visible.map(\.id) == [settings.id])
        }
        await model.launch(settings)
        #expect(attempted == [settings.id])
        #expect(model.launchError != nil && model.opening == nil)
        model.section = .recent
        #expect(model.visible.isEmpty)
        model.section = .apps
        model.systemOnly = true
        #expect(model.visible.count == 1)
        model.systemOnly = false
        await model.launch(apps[1])
        await model.launch(apps[1])
        await model.launch(apps[3])
        model.section = .recent
        #expect(model.visible.map(\.id) == [apps[3].id, apps[1].id])
        model.query = "无结果"
        #expect(model.visible.isEmpty)
    }

    @Test func missingDirectoryAndRemovedApp() async throws {
        let missing = folder.appendingPathComponent("absent-test-directory")
        let data = await LauncherCatalog.read([.init(url: missing)], excluding: nil)
        #expect(data.unavailable == [missing.path] && data.items.isEmpty)
        let optional = await LauncherCatalog.read([.init(url: missing, optional: true)], excluding: nil)
        #expect(optional.unavailable.isEmpty)
        let item = try #require(entries().first)
        await #expect(throws: CocoaError.self) { try await LauncherModel.openApplication(item) }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_LOCAL_BUNDLE"] == "1"))
    func readsFangxiaBundle() async throws {
        let directory = URL(fileURLWithPath: "dist/0.13.1", isDirectory: true).standardizedFileURL
        let data = await LauncherCatalog.read([.init(url: directory)], excluding: nil)
        let app = try #require(data.items.first)
        #expect(data.items.count == 1 && app.id.lastPathComponent == "方匣.app")
        #expect(app.name == "方匣" && app.initial == "F" && app.category == .utilities)
        #expect(app.identifier == "local.fanworkbench.mac" && app.rank(for: "fangxia") == 0)
        let bundle = try #require(Bundle(url: app.id))
        #expect(bundle.infoDictionary?["CFBundleShortVersionString"] as? String == "0.13.1")
        #expect(bundle.infoDictionary?["CFBundleVersion"] as? String == "35")
        #expect((bundle.infoDictionary?["NSAppleEventsUsageDescription"] as? String)?.contains("访达") == true)
        let info = try #require(ApplicationInfo(app))
        #expect(info.version == "0.13.1" && info.build == "35" && info.id == app.id)
        for name in ["LICENSE.txt", "PROVENANCE.md"] {
            let url = try #require(bundle.resourceURL).appendingPathComponent("liquid-glass/\(name)")
            #expect(try Data(contentsOf: url) == Data(contentsOf: URL(fileURLWithPath: "ThirdParty/liquid-glass/\(name)")))
        }
        for name in ["LauncherAurora", "LauncherAuroraLight"] {
            let url = try #require(bundle.url(forResource: name, withExtension: "jpg"))
            #expect(NSImage(contentsOf: url)?.isValid == true)
        }
        let icon = try #require(bundle.url(forResource: "Fangxia", withExtension: "icns"))
        #expect(bundle.infoDictionary?["CFBundleIconFile"] as? String == icon.lastPathComponent)
        #expect(try Data(contentsOf: icon) == Data(contentsOf: URL(fileURLWithPath: "Resources/Fangxia.icns")))
        #expect(NSWorkspace.shared.icon(forFile: app.id.path).isValid)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_LOCAL_BUNDLE"] == "1"))
    func readsLocalToolboxBundle() async throws {
        let roots = Array(repeating: LauncherCatalog.Folder(url: folder), count: 2)
        let data = await LauncherCatalog.read(roots, excluding: nil)
        #expect(data.items.count == 1)
        let item = try #require(data.items.first)
        #expect(item.name == "Mac 工具箱" && item.identifier == "local.fanworkbench.mac")
        #expect(NSWorkspace.shared.icon(forFile: item.id.path).isValid)
        let excluded = await LauncherCatalog.read(roots, excluding: item.identifier)
        #expect(excluded.items.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_REOPEN_LOCAL"] == "1"))
    func workspaceReopensRunningLocalBundle() async throws {
        let directory = URL(fileURLWithPath: "dist/0.13.1", isDirectory: true).standardizedFileURL
        let target = directory.appendingPathComponent("方匣.app")
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "local.fanworkbench.mac")
        try #require(running.contains { $0.bundleURL?.standardizedFileURL.path == target.path })
        let model = LauncherModel(load: { await LauncherCatalog.read([.init(url: directory)], excluding: nil) })
        model.section = .apps
        await model.refresh()
        let app = try #require(model.visible.first { $0.id.path == target.path })
        #expect(app.category == .utilities && app.initial == "F")
        model.select(category: .utilities)
        model.select(initial: "F")
        await model.launch(app)
        #expect(model.launchError == nil)
        model.section = .recent
        #expect(model.visible.map(\.id) == [app.id])
    }

    @Test func scrollPhasesAndMouseBursts() {
        var input = PageScroll()
        #expect(input.receive(x: 0, y: 1, precise: true, phase: .began, momentum: [], time: 0) == .stay)
        #expect(input.receive(x: -48, y: 0, precise: true, phase: .changed, momentum: [], time: 0.1) == .track(-48))
        #expect(input.receive(x: -320, y: 4, precise: true, phase: .changed, momentum: [], time: 0.2) == .track(-368))
        #expect(input.receive(x: 0, y: 0, precise: true, phase: .ended, momentum: [], time: 0.35) == .release(-368, speed: 0))
        #expect(input.receive(x: -100, y: 0, precise: true, phase: [], momentum: .changed, time: 0.4) == .stay)
        #expect(input.receive(x: 1, y: 48, precise: true, phase: .began, momentum: [], time: 0.5) == .track(48))
        #expect(input.receive(x: 0, y: 0, precise: true, phase: .ended, momentum: [], time: 0.6) == .release(48, speed: 0))
        #expect(input.receive(x: 12, y: 0, precise: true, phase: .ended, momentum: [], time: 0.7) == .release(12, speed: 0))
        #expect(input.receive(x: -60, y: 0, precise: true, phase: .cancelled, momentum: [], time: 0.8) == .cancel)
        #expect(input.receive(x: 0, y: -1, precise: false, phase: [], momentum: [], time: 1) == .step(1))
        #expect(input.receive(x: 0, y: -1, precise: false, phase: [], momentum: [], time: 1.02) == .stay)
        #expect(input.receive(x: 0, y: 1, precise: false, phase: [], momentum: [], time: 1.05) == .step(-1))
        #expect(input.receive(x: -12, y: 0, precise: true, phase: [], momentum: [], time: 2) == .stay)
        #expect(input.receive(x: -12, y: 0, precise: true, phase: [], momentum: [], time: 2.05) == .step(1))
    }

    @Test func swipeIntentAndEdgeResistance() {
        var speed = SwipeSpeed()
        speed.record(0, at: 0)
        speed.record(-80, at: 0.06)
        #expect(PageGlide.step(distance: -80, speed: speed.at(0.07), width: 836) == 1)
        #expect(PageGlide.step(distance: -80, speed: speed.at(0.2), width: 836) == 0)
        speed.record(-260, at: 0.25)
        speed.record(-170, at: 0.30)
        #expect(PageGlide.step(distance: -170, speed: speed.at(0.31), width: 836) == 0)
        #expect(PageGlide.step(distance: 8, speed: 5000, width: 600) == 0)
        #expect(PageGlide.step(distance: 120, speed: 0, width: 600) == -1)
        #expect(PageGlide.step(distance: 120, speed: 0, width: 836) == 0)
        func pull(_ d: CGFloat) -> CGFloat { -PageGlide.track(origin: 0, distance: d, width: 800, page: 0, count: 3) }
        #expect(pull(0) == 0 && pull(40) > 0 && pull(80) < 2 * pull(40))
        #expect(pull(1_000_000) < 0.12)
        #expect(abs(PageGlide.track(origin: -pull(80), distance: 0, width: 800, page: 0, count: 3) + pull(80)) < 1e-8)
        #expect(PageGlide.track(origin: 1, distance: -2300, width: 800, page: 1, count: 5) == 2)
    }

    @Test func glideFollowsReleaseAndRetouch() async throws {
        let curve = PageGlide(from: 0.1, to: 1, velocity: 2, start: 1)
        #expect(curve.position(at: 1) == 0.1 && curve.position(at: 2) == 1)
        #expect(abs((curve.position(at: 1.00001) - 0.1) / 0.00001 - 2) < 0.001)
        for velocity: CGFloat in [-15, 0, 2, 50] {
            let path = PageGlide(from: 0.1, to: 1, velocity: velocity, start: 0)
            let frames = (0...60).map { path.position(at: Double($0) / 120) }
            #expect(frames == frames.sorted() && frames.last == 1)
        }
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        let controller = PageController()
        func input(_ change: PageScroll.Change, _ time: Double, still: Bool = false) {
            controller.respond(change, model: model, width: 800, still: still, now: time)
        }
        input(.track(-80), 0.99)
        #expect(controller.offset.position == 0.1)
        input(.release(-80, speed: -1600), 1)
        #expect(model.page == 1)
        input(.track(16), 1.12)
        let position = try #require(controller.offset.position)
        #expect(abs(position - (curve.position(at: 1.12) - 0.02)) < 1e-8)
        input(.cancel, 1.14)
        #expect(model.page == 1 && controller.offset.position == 1)
        controller.reset()
        input(.track(-200), 2, still: true)
        #expect(controller.offset.position == nil)
        input(.release(-200, speed: 0), 2.2, still: true)
        #expect(model.page == 2 && controller.offset.position == nil)
        input(.step(-1), 3)
        input(.step(-1), 3.05)
        #expect(model.page == 0 && controller.pages(around: model.page, count: 3) == [0, 1, 2])
        input(.track(-12), 3.06)
        #expect(try #require(controller.offset.position) > 1)
        controller.reset()
        #expect(controller.pages(around: 0, count: 3) == [0, 1])
        input(.step(1), 4)
        input(.step(1), 4.05)
        input(.track(-12), 4.06)
        #expect(try #require(controller.offset.position) < 1)
        input(.cancel, 4.07)
        #expect(model.page == 2 && controller.offset.position == 2)
    }

    @Test func pageMotionSoftensBothEndsWithoutLosingFlickSpeed() {
        for direction: CGFloat in [-1, 1] {
            let curve = PageGlide(from: 0, to: direction, velocity: 0, start: 0)
            let first = abs(curve.position(at: 1.0 / 60))
            let last = abs(direction - curve.position(at: curve.duration - 1.0 / 60))
            #expect(first < 0.01 && last < 0.003)
            let flick = PageGlide(from: 0, to: direction, velocity: direction * 10, start: 0)
            #expect(abs(flick.speed(at: 0) - direction * 10) < 1e-8)
            for i in 1..<20 {
                let time = flick.duration * Double(i) / 20
                let observed = (flick.position(at: time + 0.00001) - flick.position(at: time - 0.00001)) / 0.00002
                #expect(abs(observed - flick.speed(at: time)) < 0.001)
            }
            func drag(_ amount: CGFloat) -> CGFloat {
                abs(PageGlide.track(origin: 1, distance: amount * direction, width: 1000, page: 1, count: 3) - 1)
            }
            #expect(abs(drag(600) - 0.6) < 1e-8)
            #expect(drag(1100) - drag(1000) < drag(1000) - drag(900))
            #expect(drag(1100) < 1 && drag(1200) == 1)
        }
    }

    @Test func distantPageRetainsSourceDuringGlide() async throws {
        let apps = (0..<210).map { index in
            LauncherItem(url: folder.appendingPathComponent("Sample\(index).app"), name: "Sample \(index)",
                         identifier: "test.sample.\(index)", system: false)
        }
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        let paging = PageController()
        paging.turn(to: 8, model: model, still: false, now: 1)
        let pages = paging.pages(around: model.page, count: model.pageCount)
        #expect(model.page == 8 && model.visible.first?.id == apps[168].id)
        #expect(pages.contains(0) && pages.contains(8))
        #expect(pages.count <= 4)
        #expect(paging.offset.position == 1 && paging.lane.slot(for: 8) == 1)
        #expect(paging.lane.progress(at: 0.5) == 4)
        paging.respond(.track(12), model: model, width: 800, still: false, now: 1.17)
        let halfway = try #require(paging.offset.position)
        #expect(halfway > 0 && halfway < 1)
        paging.respond(.release(220, speed: 100), model: model, width: 800, still: false, now: 1.2)
        #expect(model.page == 0 && paging.offset.position == 0)
        #expect(paging.lane.slot(for: 8) == 1)
        paging.turn(to: 9, model: model, still: false, now: 1.23)
        #expect(paging.lane.slot(for: 0) == 0 && paging.lane.slot(for: 8) == 1 && paging.lane.slot(for: 9) == 2)
        #expect(paging.pages(around: 9, count: 10) == [0, 8, 9])
        paging.turn(to: 1, model: model, still: true, now: 1.24)
        #expect(model.page == 1 && paging.offset.position == nil && paging.lane == PageLane())
    }

    private func input(_ view: NSView) -> LauncherScrollInput.Region? {
        if let region = view as? LauncherScrollInput.Region { return region }
        for child in view.subviews { if let result = input(child) { return result } }
        return nil
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_LAUNCHER_MOTION"] == "1"),
          arguments: [NSSize(width: 901, height: 740), NSSize(width: 1544, height: 938)])
    func hostedLauncherMotion(detail: NSSize) async throws {
        _ = NSApplication.shared
        let apps = entries()
        var opened: [URL] = []
        let model = LauncherModel(load: { LauncherCatalog(items: apps) }, opener: { opened.append($0.id) })
        let navigation = ToolboxNavigation(launcher: model)
        navigation.page = .launcher
        await model.refresh()
        await model.icons.prepare(apps.map(\.id))
        let root = HStack(spacing: 0) {
            ToolboxSidebar(navigation: navigation, mode: .expanded)
            LauncherView(model: model, visible: true)
        }.environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let size = NSSize(width: detail.width + SidebarMode.expanded.width, height: detail.height)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setContentSize(size)
        window.ignoresMouseEvents = true
        window.alphaValue = 0.01
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))
        func find(_ id: String, _ node: AnyObject) -> AnyObject? {
            if id == "search", node.accessibilityRole?() == .textField { return node }
            if node.accessibilityIdentifier?() == (id.hasPrefix("sidebar-") ? id : "launcher-" + id) { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(id, child as AnyObject) { return match }
            }
            return nil
        }
        func press(_ id: String) throws {
            host.layoutSubtreeIfNeeded()
            let target = try #require(find(id, host))
            try #require(target.accessibilityPerformPress?() == true)
        }
        host.layoutSubtreeIfNeeded()
        let search = try #require(find("search", host)?.accessibilityFrame?())
        let first = try #require(find("app-test.item.0", host)?.accessibilityFrame?())
        func trace(_ action: String, _ item: String) async throws -> [CGFloat] {
            try press(action)
            var frames: [CGFloat] = []
            let start = CACurrentMediaTime()
            repeat {
                try await Task.sleep(for: .milliseconds(24))
                host.layoutSubtreeIfNeeded()
                #expect(find("search", host)?.accessibilityFrame?() == search)
                if let frame = find(item, host)?.accessibilityFrame?() { frames.append(frame.midX - first.midX) }
            } while CACurrentMediaTime() - start < 0.6
            print("Launcher \(action) offsets (pt):", frames.map { Int($0.rounded()) })
            return frames
        }
        let jump = try await trace("page-3", "app-test.item.42")
        #expect(jump.contains { $0 > 10 && $0 < 820 })
        #expect(abs(try #require(jump.last)) < 1 && model.page == 2)
        try press("app-test.item.42")
        for _ in 0..<10 where opened.isEmpty { await Task.yield() }
        #expect(opened == [apps[42].id])
        let recent = try await trace("sidebar-4", "app-test.item.42")
        #expect(recent.contains { $0 > 1 && $0 < 68 })
        let back = try await trace("sidebar-3", "app-test.item.0")
        #expect(back.contains { $0 < -1 && $0 > -68 })
        #expect(abs(try #require(back.last)) < 1 && model.page == 0)
        let next = try await trace("page-2", "app-test.item.21")
        #expect(next.contains { $0 > 10 && $0 < 820 })
        #expect(abs(try #require(next.last)) < 1 && model.page == 1)

        let region = try #require(input(host))
        let center = CGPoint(x: region.bounds.midX, y: region.bounds.midY)
        let width = region.bounds.width
        func scroll(_ phase: NSEvent.Phase, _ x: CGFloat, _ time: Double) throws {
            try #require(region.scroll(at: center, x: x, y: 0, precise: true, phase: phase, momentum: [], time: time))
            host.layoutSubtreeIfNeeded()
        }
        try scroll(.began, width * 0.22, 1)
        try scroll(.changed, width * 0.08, 1.05)
        let held = try #require(find("app-test.item.21", host)?.accessibilityFrame?())
        #expect(abs(held.midX - first.midX - width * 0.30) < 1)
        try scroll(.ended, 0, 1.06)
        let start = CACurrentMediaTime()
        var reverse: [CGFloat] = []
        repeat {
            try await Task.sleep(for: .milliseconds(24))
            host.layoutSubtreeIfNeeded()
            if let frame = find("app-test.item.0", host)?.accessibilityFrame?() { reverse.append(frame.midX - first.midX) }
        } while CACurrentMediaTime() - start < 0.6
        print("Launcher reverse offsets (pt):", reverse.map { Int($0.rounded()) })
        #expect(reverse.contains { $0 < -10 && $0 > -width * 0.7 })
        #expect(reverse == reverse.sorted())
        #expect(abs(try #require(reverse.last)) < 1 && model.page == 0)
        #expect(opened == [apps[42].id])
    }

    @Test func scrollOverHostedGrid() async throws {
        _ = NSApplication.shared
        var launches = 0
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) }, opener: { _ in launches += 1 })
        model.section = .apps
        await model.refresh()
        let host = NSHostingView(rootView: LauncherView(model: model))
        host.sizingOptions = []
        let size = NSSize(width: 900, height: 740)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        let region = try #require(input(host))
        #expect(region.bounds.width > 810 && region.bounds.height > 450)
        let center = CGPoint(x: region.bounds.midX, y: region.bounds.midY)
        #expect(region.hitTest(center) == nil)
        #expect(!region.scroll(at: CGPoint(x: -1, y: -1), x: 0, y: -1, precise: false, phase: [], momentum: [], time: 0))
        #expect(region.scroll(at: center, x: -80, y: 0, precise: true, phase: .began, momentum: [], time: 1))
        #expect(model.page == 0)
        #expect(region.scroll(at: center, x: 0, y: 0, precise: true, phase: .ended, momentum: [], time: 1.2))
        host.layoutSubtreeIfNeeded()
        #expect(model.page == 0)
        #expect(region.scroll(at: center, x: -10, y: 0, precise: true, phase: .began, momentum: [], time: 1.5))
        #expect(region.scroll(at: center, x: -70, y: 0, precise: true, phase: .changed, momentum: [], time: 1.55))
        host.layoutSubtreeIfNeeded()
        #expect(region.scroll(at: center, x: 0, y: 0, precise: true, phase: .ended, momentum: [], time: 1.56))
        #expect(region.scroll(at: center, x: -200, y: 0, precise: true, phase: [], momentum: .changed, time: 1.57))
        host.layoutSubtreeIfNeeded()
        #expect(model.page == 1 && model.visible.first?.id == apps[21].id)
        #expect(region.scroll(at: center, x: 0, y: -1, precise: false, phase: [], momentum: [], time: 2))
        host.layoutSubtreeIfNeeded()
        #expect(model.page == 2 && model.visible.count == 3)
        #expect(region.scroll(at: center, x: 0, y: -1, precise: false, phase: [], momentum: [], time: 3))
        #expect(model.page == 2 && launches == 0)
        #expect(region.scroll(at: center, x: 0, y: 1, precise: false, phase: [], momentum: [], time: 4))
        #expect(model.page == 1)
        model.select(category: .utilities)
        host.layoutSubtreeIfNeeded()
        let categoryRegion = try #require(input(host))
        #expect(categoryRegion !== region && model.page == 0 && model.visible.first?.id == apps[1].id)
        #expect(categoryRegion.scroll(at: center, x: 0, y: -1, precise: false, phase: [], momentum: [], time: 4.1))
        #expect(model.page == 1)
        model.select(initial: "G")
        host.layoutSubtreeIfNeeded()
        let letterRegion = try #require(input(host))
        #expect(letterRegion !== categoryRegion && model.page == 0 && model.visible.first?.id == apps[1].id)
        model.select(initial: nil)
        model.query = "设置"
        host.layoutSubtreeIfNeeded()
        #expect(model.page == 0 && model.visible.count == 1)
        #expect(input(host) == nil)
    }

    @MainActor private final class MenuSelection: NSObject {
        let title: String
        init(_ title: String) { self.title = title }

        @objc func tracking(_ note: Notification) {
            guard let menu = note.object as? NSMenu else { return }
            perform(#selector(choose(_:)), with: menu, afterDelay: 0, inModes: [.eventTracking])
        }

        @objc private func choose(_ menu: NSMenu) {
            defer { menu.cancelTrackingWithoutAnimation() }
            guard let index = menu.items.firstIndex(where: { $0.title == title }) else {
                Issue.record("Missing \(title) in \(menu.items.map(\.title))")
                return
            }
            #expect(menu.items[index].isEnabled)
            menu.performActionForItem(at: index)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_NATIVE_MENU"] == "1"))
    func nativeApplicationContextMenu() async throws {
        _ = NSApplication.shared
        let directory = URL(fileURLWithPath: "dist/0.9.1", isDirectory: true).standardizedFileURL
        let data = await LauncherCatalog.read([.init(url: directory)], excluding: nil)
        let app = try #require(data.items.first)
        let other = LauncherItem(url: directory.appendingPathComponent("Absent.app"), name: "A方匣",
                                 identifier: "test.missing", system: false, categoryType: "public.app-category.utilities")
        #expect(ApplicationInfo(other) == nil)
        var opened: [URL] = []
        let model = LauncherModel(load: { LauncherCatalog(items: [other, app]) }, opener: { opened.append($0.id) })
        model.section = .apps
        await model.refresh()
        model.query = "匣"
        try #require(model.visible.map(\.id) == [other.id, app.id])
        let board = NSPasteboard.withUniqueName()
        let grid = ApplicationGrid(model: model, compact: false, searching: true, pasteboard: board)
            .environment(\.accessibilityEnabled, true).transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: grid)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -3200, y: 0, width: 840, height: 552),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func find(_ node: AnyObject, _ id: String) -> AnyObject? {
            if node.accessibilityIdentifier?() == id { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(child as AnyObject, id) { return match }
            }
            return nil
        }
        func choose(_ title: String, for item: LauncherItem) async throws {
            host.layoutSubtreeIfNeeded()
            let tile = try #require(find(host, "launcher-app-" + item.identifier))
            let frame = try #require(tile.accessibilityFrame?())
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            let target = try #require(host.hitTest(point))
            let menu = try #require(target.menu(for: event))
            menu.update()
            let index = try #require(menu.items.firstIndex { $0.title == title })
            try #require(menu.items[index].isEnabled)
            #expect(menu.items.contains { $0.title == "在访达中显示" })
            menu.performActionForItem(at: index)
            try await Task.sleep(for: .milliseconds(150))
        }
        try await choose("复制路径", for: app)
        try #require(board.string(forType: .string) == app.id.path)
        try await choose("查看信息", for: other)
        #expect(model.launchError != nil && model.information == nil)
        try await choose("查看信息", for: app)
        try #require(model.information?.id == app.id && model.information?.version == "0.9.1")
        #expect(window.attachedSheet != nil && opened.isEmpty)
        model.information = nil
        try await Task.sleep(for: .milliseconds(450))
        model.toggleFolders(); model.openFolder(.utilities)
        try await choose("复制应用标识符", for: app)
        #expect(board.string(forType: .string) == app.identifier && opened.isEmpty)
        try await choose("打开", for: app)
        try #require(opened == [app.id])
        model.section = .recent
        try await choose("复制路径", for: app)
        #expect(board.string(forType: .string) == app.id.path && opened == [app.id])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_NATIVE_MENU"] == "1"))
    func nativeAppearanceMenu() async throws {
        _ = NSApplication.shared
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: "local.fangxia.test." + id))
        let preference = AppearancePreference(defaults: defaults)
        #expect(preference.value == .dark)
        let old = NSApp.appearance
        defer { NSApp.appearance = old }
        let control = AppearanceControl(preference: preference).onAppear { preference.value.apply() }
        let host = NSHostingView(rootView: control)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 44),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func popup(_ view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton { return button }
            return view.subviews.compactMap { popup($0) }.first
        }
        for choice in [AppAppearance.light, .dark, .system, .light] {
            host.layoutSubtreeIfNeeded()
            let button = try #require(popup(host))
            let observer = MenuSelection(choice.title)
            NotificationCenter.default.addObserver(observer, selector: #selector(MenuSelection.tracking(_:)),
                                                   name: NSMenu.didBeginTrackingNotification, object: nil)
            defer { NotificationCenter.default.removeObserver(observer) }
            button.performClick(nil)
            host.layoutSubtreeIfNeeded()
            #expect(preference.value == choice)
            #expect(AppAppearance.read(defaults) == choice)
            if choice == .system { #expect(NSApp.appearance == nil) }
            else { #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == (choice == .light ? .aqua : .darkAqua)) }
        }
        print("Appearance reload ID:", id)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_STYLE_RELOAD"] != nil))
    func storedAppearanceInNewProcess() throws {
        let id = try #require(UUID(uuidString: ProcessInfo.processInfo.environment["WORKBENCH_STYLE_RELOAD"] ?? ""))
        let defaults = try #require(UserDefaults(suiteName: "local.fangxia.test." + id.uuidString))
        #expect(AppearancePreference(defaults: defaults).value == .light)
    }

    // Run alone: tracking an AppKit menu can end the headless runner before unrelated suites finish.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_NATIVE_MENU"] == "1"))
    func nativeDestinationMenu() async throws {
        _ = NSApplication.shared
        let navigation = ToolboxNavigation(launcher: LauncherModel(load: { LauncherCatalog() }))
        let host = NSHostingView(rootView: CompactNavigation(navigation: navigation))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 185, height: 44),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func popup(_ view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton { return button }
            return view.subviews.compactMap { popup($0) }.first
        }
        for page in ToolboxPage.allCases.reversed() {
            host.layoutSubtreeIfNeeded()
            let button = try #require(popup(host))
            let observer = MenuSelection(page.title)
            NotificationCenter.default.addObserver(observer, selector: #selector(MenuSelection.tracking(_:)),
                                                   name: NSMenu.didBeginTrackingNotification, object: nil)
            defer { NotificationCenter.default.removeObserver(observer) }
            button.performClick(nil)
            try #require(navigation.page == page && navigation.launcher.cleaning.seconds == 0)
            print("Menu destination:", navigation.page.title)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_NATIVE_MENU"] == "1"))
    func nativeCategoryMenu() async throws {
        _ = NSApplication.shared
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        let host = NSHostingView(rootView: ApplicationCategoryMenu(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 44),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func popup(in view: NSView) -> NSPopUpButton? {
            if let button = view as? NSPopUpButton { return button }
            return view.subviews.compactMap { popup(in: $0) }.first
        }
        func choose(_ title: String) throws {
            host.layoutSubtreeIfNeeded()
            let button = try #require(popup(in: host))
            // SwiftUI builds the menu lazily, only while the native pop-up tracks a selection.
            let observer = MenuSelection(title)
            NotificationCenter.default.addObserver(observer, selector: #selector(MenuSelection.tracking(_:)),
                                                   name: NSMenu.didBeginTrackingNotification, object: nil)
            defer { NotificationCenter.default.removeObserver(observer) }
            button.performClick(nil)
        }
        try choose("实用工具（44）")
        #expect(model.category == .utilities && model.results.count == 44)
        try choose("其他（1）")
        #expect(model.category == .other && model.visible.map(\.id) == [apps[0].id])
        try choose("全部分类（45）")
        #expect(model.category == nil && model.results.count == 45)
    }

    @Test func nativeApplicationLetterControls() async throws {
        _ = NSApplication.shared
        let numbered = LauncherItem(url: folder.appendingPathComponent("3D.app"), name: "3D", identifier: "test.3d", system: false)
        let apps = entries() + [numbered]
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        let host = NSHostingView(rootView: LauncherView(model: model).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 740),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func controls() -> [String: AnyObject] {
            host.layoutSubtreeIfNeeded()
            var found: [String: AnyObject] = [:]
            func visit(_ node: AnyObject) {
                if let id = node.accessibilityIdentifier?(), id.hasPrefix("launcher-") { found[id] = node }
                for child in node.accessibilityChildren?() ?? [] { visit(child as AnyObject) }
            }
            visit(host)
            return found
        }
        func press(_ id: String) throws {
            let button = try #require(controls()[id])
            #expect(button.isAccessibilityEnabled?() == true)
            #expect(button.accessibilityPerformPress?() == true)
            host.layoutSubtreeIfNeeded()
        }
        for size in [NSSize(width: 640, height: 590), NSSize(width: 900, height: 740)] {
            window.setContentSize(size)
            let items = controls()
            let bounds = window.convertToScreen(host.convert(host.bounds, to: nil))
            var end = bounds.minX
            for key in ["all"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ#".map(String.init) {
                let letter = try #require(items["launcher-initial-\(key)"])
                let frame = try #require(letter.accessibilityFrame?())
                #expect(bounds.contains(frame) && frame.minX >= end && frame.width >= 19 && frame.height >= 28)
                end = frame.maxX
                #expect(letter.isAccessibilityEnabled?() == ["all", "C", "G", "X", "#"].contains(key))
            }
            model.go(to: 2)
            try press("launcher-initial-#")
            #expect(model.page == 0 && model.visible.map(\.id) == [numbered.id])
            try press("launcher-initial-G")
            #expect(model.results.count == 43 && model.initial == "G")
            model.query = "设置"
            #expect(model.results.isEmpty)
            try press("launcher-clear-filters")
            #expect(model.query == "设置" && model.visible.map(\.id) == [apps[44].id])
            model.query = ""
            try press("launcher-initial-X")
            try press("launcher-initial-all")
            #expect(model.initial == nil && model.results.count == apps.count)
        }
        model.section = .recent
        #expect(controls()["launcher-initial-all"] == nil)
    }

    @Test func hostedIconsReloadWithUnchangedResults() async throws {
        _ = NSApplication.shared
        let bundles = ProcessInfo.processInfo.environment["WORKBENCH_LOCAL_BUNDLE"] == "1"
        let apps = (1...6).map { index in
            let url = bundles && index == 1 ? URL(fileURLWithPath: "dist/0.13.1/方匣.app").standardizedFileURL
                : folder.appendingPathComponent("App\(index).app")
            return LauncherItem(url: url, name: "App \(index)", identifier: "test.icon.\(index)",
                                system: false, categoryType: "public.app-category.utilities")
        }
        let model = LauncherModel(load: { LauncherCatalog(items: apps) }, opener: { _ in })
        model.section = .apps
        await model.refresh()
        model.select(initial: "A")
        let root = LauncherView(model: model).environment(\.colorScheme, .light)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -3200, y: 0, width: 900, height: 740),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func checkIcons(_ stage: String) async throws {
            host.layoutSubtreeIfNeeded()
            let thumbnails = model.iconQueue.map { model.icons.thumbnail(for: $0) }
            try #require(!thumbnails.isEmpty)
            for _ in 0..<100 where thumbnails.contains(where: { $0.image == nil }) {
                try await Task.sleep(for: .milliseconds(20))
                host.layoutSubtreeIfNeeded()
            }
            let loaded = thumbnails.filter { $0.image?.width == 160 }.count
            #expect(loaded == thumbnails.count, "\(stage)")
            if ProcessInfo.processInfo.environment["WORKBENCH_ICON_IMAGES"] == "1" {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: URL(fileURLWithPath: ".build/launcher-icons-\(stage).png"))
            }
        }

        try await checkIcons("initial")
        await model.refresh(force: true)
        #expect(model.iconQueue == apps.map(\.id))
        try await checkIcons("refresh")
        model.query = "App 1"
        host.layoutSubtreeIfNeeded()
        await model.refresh(force: true)
        try await checkIcons("search-refresh")
        for query in ["App 2", "App 3", ""] {
            model.query = query
            host.layoutSubtreeIfNeeded()
            await Task.yield()
        }
        #expect(model.iconQueue == apps.map(\.id))
        try await checkIcons("clear-search")
        model.toggleFolders()
        try await checkIcons("folders")
        await model.refresh(force: true)
        #expect(model.iconQueue == apps.prefix(4).map(\.id))
        try await checkIcons("folders-refresh")
        model.openFolder(.utilities)
        try await checkIcons("folder-open")
        await model.refresh(force: true)
        try await checkIcons("folder-refresh")
        await model.launch(apps[0])
        model.section = .recent
        try await checkIcons("recent")
        await model.refresh(force: true)
        #expect(model.iconQueue == [apps[0].id])
        try await checkIcons("recent-refresh")
    }

    @Test func thumbnailReuseAndRefresh() async throws {
        _ = NSApplication.shared
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        let reader = IconReader()
        let icons = LauncherIcons(reader: reader)
        #expect(model.iconQueue == apps.prefix(42).map(\.id))
        for page in [0, 1, 2, 1, 0, 1, 0] {
            model.go(to: page)
            await icons.prepare(model.iconQueue)
            let first = try #require(model.visible.first)
            #expect(icons.thumbnail(for: first.id).image?.width == 160)
        }
        let reads = await reader.reads
        #expect(reads == 45)
        let original = model.icons
        await model.refresh(force: true)
        #expect(model.icons !== original)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_PAGING_BENCH"] == "1"))
    func repeatedGridRendering() async throws {
        _ = NSApplication.shared
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        model.section = .apps
        await model.refresh()
        let root = LauncherView(model: model).transaction { $0.disablesAnimations = true }
        await model.icons.prepare(model.iconQueue)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let frame = NSRect(x: 0, y: 0, width: 900, height: 740)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.setContentSize(frame.size)
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        var timings: [Double] = []
        for i in 0..<22 {
            let start = CACurrentMediaTime()
            model.go(to: i % 2)
            host.layoutSubtreeIfNeeded()
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let elapsed = CACurrentMediaTime() - start
            if i >= 2 { timings.append(elapsed * 1000) }
            #expect(model.visible.first?.id == apps[(i % 2) * 21].id)
            // Allow outstanding icon tasks to run outside the measured layout/raster interval.
            try await Task.sleep(for: .milliseconds(50))
        }
        let sorted = timings.sorted()
        print(String(format: "Launcher 900x740, 20 warm page snapshots: median %.2f ms, p95 %.2f ms", (sorted[9] + sorted[10]) / 2, sorted[18]))
    }

    @Test func appearanceRoundTripAndInvalidReplacement() async throws {
        let file = URL(fileURLWithPath: ".build/launcher-tests/\(UUID().uuidString).plist")
        let source = URL(fileURLWithPath: "Resources/LauncherAurora.jpg")
        let bytes = try Data(contentsOf: source)
        let appearance = LauncherAppearance(file: file)
        await appearance.load()
        #expect(appearance.theme == .aurora && appearance.error == nil)
        for theme in [LauncherTheme.wallpaper, .glass, .night, .aurora, .wallpaper] {
            await appearance.select(theme, photo: appearance.hasPhoto ? nil : source)
            let restored = LauncherAppearance(file: file)
            await restored.load()
            #expect(restored.theme == theme && restored.hasPhoto && restored.error == nil)
            #expect((restored.image != nil) == (theme == .wallpaper))
        }
        #expect(appearance.image?.width == 2160 && appearance.image?.height == 1620)
        let good = try Data(contentsOf: file)
        await appearance.select(.wallpaper, photo: URL(fileURLWithPath: "Package.swift"))
        #expect(appearance.error != nil && appearance.theme == .wallpaper && appearance.image != nil)
        #expect(try Data(contentsOf: file) == good)
        #expect(try Data(contentsOf: source) == bytes)
        if ProcessInfo.processInfo.environment["WORKBENCH_LAYOUT_IMAGES"] == "1" {
            print("Saved local launcher test: \(file.deletingPathExtension().lastPathComponent)")
        }
        let failed = LauncherAppearance(file: file.appendingPathComponent("invalid.plist"))
        await failed.select(.night)
        #expect(failed.error != nil && failed.theme == .aurora && !failed.busy)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_LAUNCHER_RELOAD"] != nil))
    func appearanceInNewProcess() async throws {
        let id = try #require(UUID(uuidString: ProcessInfo.processInfo.environment["WORKBENCH_LAUNCHER_RELOAD"] ?? ""))
        let appearance = LauncherAppearance(file: URL(fileURLWithPath: ".build/launcher-tests/\(id.uuidString).plist"))
        await appearance.load()
        #expect(appearance.theme == .wallpaper && appearance.image?.width == 2160 && appearance.error == nil)
    }

    @Test func auroraPausesAndResumesAtSamePosition() async throws {
        _ = NSApplication.shared
        let appearance = LauncherAppearance()
        await appearance.select(.wallpaper, photo: URL(fileURLWithPath: "Resources/FanWorkbench.png"))
        let view = AuroraDrift.Surface(image: try #require(appearance.image))
        view.frame.size = NSSize(width: 640, height: 590)
        view.layoutSubtreeIfNeeded()
        let layer = view.artwork
        #expect(layer.frame == view.bounds && layer.animationKeys() == ["aurora"])
        let start = CACurrentMediaTime()
        let position = layer.convertTime(start, from: nil)
        view.setRunning(false, now: start)
        #expect(layer.speed == 0 && layer.convertTime(start + 30, from: nil) == position)
        view.setRunning(true, now: start + 30)
        #expect(layer.speed == 1 && abs(layer.convertTime(start + 31, from: nil) - position - 1) < 0.001)
        AuroraDrift.dismantleNSView(view, coordinator: ())
        #expect(layer.animation(forKey: "aurora") == nil)
    }

    @Test func virtualFoldersRespectScopeAndVisiblePage() async throws {
        var apps = entries()
        var opened: [URL] = []
        let model = LauncherModel(load: { LauncherCatalog(items: apps) }, opener: { opened.append($0.id) })
        model.section = .apps
        await model.refresh()
        model.go(to: 2)
        model.toggleFolders()
        #expect(model.showingFolders && model.folderOrder == [.utilities, .other] && model.page == 0)
        #expect(model.visible.isEmpty && model.iconQueue.count == 5)
        model.openFolder(.games)
        await model.launch(apps[1])
        #expect(opened.isEmpty && model.folder == nil)
        model.openFolder(.utilities)
        #expect(model.initialCounts == ["G": 43, "X": 1])
        await model.launch(apps[0])
        await model.launch(apps[44])
        #expect(opened.isEmpty && model.pageCount == 3)
        model.go(to: 2)
        await model.launch(apps[44])
        #expect(opened == [apps[44].id])
        model.query = "gongju10"
        #expect(model.visible.map(\.id) == [apps[10].id] && model.page == 0)
        model.closeFolder()
        #expect(model.query == "gongju10" && model.folderOrder == [.utilities])
        model.query = ""
        model.select(initial: "C")
        #expect(model.folderOrder == [.other])
        model.openFolder(.other)
        model.systemOnly = true
        #expect(model.showingFolders && model.folderOrder == [.utilities])
        model.openFolder(.utilities)
        apps = []
        await model.refresh(force: true)
        #expect(model.showingFolders && model.folderOrder.isEmpty)
    }

    @Test func nativeFolderAndToolControls() async throws {
        _ = NSApplication.shared
        let apps = entries()
        var launches = 0
        let model = LauncherModel(load: { LauncherCatalog(items: apps) }, opener: { _ in launches += 1 })
        let navigation = ToolboxNavigation(launcher: model)
        navigation.page = .launcher
        await model.refresh()
        let root = LauncherView(model: model) { navigation.page = .tool($0) }.environment(\.accessibilityEnabled, true)
            .transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 590),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func find(_ id: String, _ node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == id { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(id, child as AnyObject) { return match }
            }
            return nil
        }
        func press(_ id: String) throws {
            host.layoutSubtreeIfNeeded()
            let button = try #require(find("launcher-" + id, host))
            let frame = try #require(button.accessibilityFrame?())
            #expect(window.convertToScreen(host.convert(host.bounds, to: nil)).contains(frame))
            #expect(button.accessibilityPerformPress?() == true)
        }
        try press("folders")
        #expect(model.showingFolders)
        try press("folder-实用工具")
        #expect(model.folder == .utilities)
        try press("app-test.item.1")
        for _ in 0..<10 where launches == 0 { await Task.yield() }
        #expect(launches == 1)
        try press("folder-back")
        try press("folders")
        #expect(!model.grouped && model.visible.first?.id == apps[0].id)
        navigation.page = .recent
        #expect(model.visible.map(\.id) == [apps[1].id])
        navigation.page = .tool(.calendar)
        for tool in Utility.allCases {
            model.query = tool.legacyName
            try press("tool-" + tool.rawValue)
            #expect(navigation.page == .tool(tool) && model.utility == tool && model.cleaning.seconds == 0)
            #expect(model.query.isEmpty)
        }
    }

    @Test func launcherWindowSizes() async throws {
        _ = NSApplication.shared
        let apps = entries()
        let model = LauncherModel(load: { LauncherCatalog(items: apps) })
        for width in [640, 900] {
            model.resize(width: CGFloat(width))
            model.section = .tools
            await model.appearance.select(.aurora)
            for tool in Utility.allCases {
                model.utility = tool
                try render(model, name: tool.rawValue, width: width)
            }
            model.utility = .calendar
            for (m, d) in [(11, 17), (2, 14), (2, 17), (4, 15), (6, 19), (6, 21), (12, 13), (12, 24), (12, 25)] {
                let date = try #require(model.calendar.calendar.date(from: DateComponents(year: 2026, month: m, day: d)))
                model.calendar.select(date)
                try render(model, name: "calendar-\(m)-\(d)", width: width)
            }
            let collision = try #require(model.calendar.calendar.date(from: DateComponents(year: 2020, month: 10, day: 1)))
            model.calendar.select(collision)
            try render(model, name: "calendar-double", width: width)
            model.calendar.select(.now)
            model.section = .apps
            await model.refresh()
            await model.icons.prepare(model.iconQueue)
            try render(model, name: "apps", width: width)
            model.toggleFolders()
            await model.icons.prepare(model.iconQueue)
            try render(model, name: "folders", width: width)
            model.openFolder(.utilities)
            try render(model, name: "folder-open", width: width)
            model.toggleFolders()
            for choice in [LauncherTheme.night, .glass, .wallpaper] {
                await model.appearance.select(choice, photo: choice == .wallpaper ? URL(fileURLWithPath: "Resources/FanWorkbench.png") : nil)
                #expect(model.appearance.theme == choice)
                try render(model, name: choice.rawValue, width: width)
            }
            await model.appearance.select(.aurora)
            model.select(category: .utilities)
            model.select(initial: "G")
            try render(model, name: "filtered", width: width)
            model.query = "设置"
            try render(model, name: "no-filter-match", width: width)
            model.clearFilters()
            model.query = "absent"
            try render(model, name: "empty", width: width)
            model.launchError = String(repeating: "无法打开应用", count: 50)
            try render(model, name: "error", width: width)
        }
    }

    private func render(_ model: LauncherModel, name: String, width: Int) throws {
        let compact = width == 640
        let size = NSSize(width: width, height: compact ? 590 : 740)
        let root = LauncherView(model: model).environment(\.colorScheme, compact ? .dark : .light)
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: compact ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        #expect(host.bounds.size == size)
        #expect(host.fittingSize.width <= size.width && host.fittingSize.height <= size.height)
        if ProcessInfo.processInfo.environment["WORKBENCH_LAYOUT_IMAGES"] == "1" {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try savePreview(png, named: "launcher-\(name)-\(width).png")
        }
    }
}
