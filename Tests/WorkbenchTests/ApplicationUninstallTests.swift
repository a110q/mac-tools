import AppKit
import SwiftUI
import Testing
@testable import FanWorkbench

@MainActor
struct ApplicationUninstallTests {
    private struct Fixture: Sendable {
        let root: URL
        let app: LauncherItem
        var library: URL { root.appendingPathComponent("Library", isDirectory: true) }
        var cache: URL { library.appendingPathComponent("Caches/" + app.identifier, isDirectory: true) }
        var prefs: URL { library.appendingPathComponent("Preferences/\(app.identifier).plist", isDirectory: false) }
        var info: URL { app.id.appendingPathComponent("Contents/Info.plist", isDirectory: false) }
        var contents: URL { cache.appendingPathComponent("cached.bin", isDirectory: false) }

        init() throws {
            root = URL(fileURLWithPath: ".build/uninstall-tests/\(UUID())", isDirectory: true).standardizedFileURL
            app = LauncherItem(url: root.appendingPathComponent("Applications/Test.app", isDirectory: true),
                               name: "卸载测试", identifier: "test.fangxia.example", system: false,
                               categoryType: "public.app-category.utilities")
            let code = app.id.appendingPathComponent("Contents/MacOS/Test", isDirectory: false)
            try write(code, "")
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: code.path)
            let plist = ["CFBundleIdentifier": app.identifier, "CFBundlePackageType": "APPL", "CFBundleExecutable": "Test"]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: info)
            try write(contents, "cache")
            try write(prefs, "settings")
        }

        func write(_ url: URL, _ value: String) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(value.utf8).write(to: url)
        }

        func retained(_ url: URL) -> URL {
            root.appendingPathComponent("Retained/" + url.path.dropFirst(root.path.count + 1), isDirectory: url.hasDirectoryPath)
        }

        // Move only our generated fixtures. Preserve every byte inside the project, never use real Trash.
        func service(running: @escaping @MainActor @Sendable (LauncherItem) -> Bool = { _ in false },
                     copies: @escaping @MainActor @Sendable (String) -> [URL] = { _ in [] },
                     failure: URL? = nil, noMove: Bool = false,
                     beforeMove: @escaping @Sendable (URL) async throws -> Void = { _ in }) -> ApplicationUninstaller {
            ApplicationUninstaller(applications: [app.id.deletingLastPathComponent()], library: library,
                                   running: running, copies: copies, recycle: { url in
                guard url.path.hasPrefix(root.path + "/"), url != failure else { throw CocoaError(.fileWriteNoPermission) }
                try await beforeMove(url)
                let target = retained(url)
                if noMove { return target }
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: url, to: target)
                return target
            }, reveal: { _ in }, inTrash: { $0.path == retained(app.id).path })
        }
    }

    @Test func exactMatchesAndSelection() async throws {
        let f = try Fixture()
        let service = f.service()
        let sandbox = f.library.appendingPathComponent("Containers/\(f.app.identifier)/Data", isDirectory: true)
        let support = sandbox.appendingPathComponent("Library/Application Support/" + f.app.identifier, isDirectory: true)
        let profile = support.appendingPathComponent("profile")
        try f.write(profile, "content")
        let untouched = [sandbox.appendingPathComponent("Documents/draft"),
                         f.library.appendingPathComponent("Group Containers/\(f.app.identifier)/shared"),
                         f.library.appendingPathComponent("Caches/\(f.app.identifier).beta/db"),
                         f.library.appendingPathComponent("Application Support/Test/db")]
        for file in untouched { try f.write(file, "kept") }
        let plan = try await service.inspect(f.app)
        #expect(plan.defaults == [f.app.id, f.cache])
        #expect(plan.related.map(\.id) == [f.cache, f.prefs, support])
        #expect(plan.entries.allSatisfy { $0.bytes > 0 })
        let result = await service.perform(plan, selected: plan.defaults.union([support, untouched[0]]))
        #expect(result.map(\.id) == [f.app.id, f.cache, support])
        #expect(result.allSatisfy { $0.problem == nil })
        #expect(try String(contentsOf: f.retained(profile), encoding: .utf8) == "content")
        #expect(try String(contentsOf: f.retained(f.contents), encoding: .utf8) == "cache")
        #expect(try String(contentsOf: f.prefs, encoding: .utf8) == "settings")
        for url in untouched { #expect(try String(contentsOf: url, encoding: .utf8) == "kept") }
    }

    @Test func rejectsProtectedAndRedirectedPaths() async throws {
        let f = try Fixture()
        let service = f.service()
        func item(_ id: String, _ system: Bool = false, url: URL? = nil) -> LauncherItem {
            LauncherItem(url: url ?? f.app.id, name: "Test", identifier: id, system: system)
        }
        for id in ["", "com.APPLE.test", "local.fanworkbench.mac", "group.com.vendor", "com.test/../../shared", "a..b", "*"] {
            #expect(!service.allows(item(id)))
        }
        #expect(!service.allows(item(f.app.identifier, true)))
        #expect(!service.allows(item(f.app.identifier, url: f.root.appendingPathComponent("Test.app"))))
        let alias = f.app.id.deletingLastPathComponent().appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: f.app.id)
        let redirected = item(f.app.identifier, url: alias)
        await #expect(throws: ApplicationUninstaller.Problem.protected) { try await service.inspect(redirected) }
        try FileManager.default.createSymbolicLink(at: f.library.appendingPathComponent("Logs"),
                                                   withDestinationURL: f.cache.deletingLastPathComponent())
        let plan = try await service.inspect(f.app)
        #expect(plan.notes.count == 1 && plan.related.map(\.id) == [f.cache, f.prefs])
        #expect(await service.perform(plan, selected: [f.cache]).isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.contents.path))
    }

    @Test func rechecksActiveAppAndNestedChanges() async throws {
        let f = try Fixture()
        let service = f.service()
        let plan = try await service.inspect(f.app)
        let active = f.service(running: { _ in true })
        await #expect(throws: ApplicationUninstaller.Problem.active) { try await active.inspect(f.app) }
        let blocked = await active.perform(plan, selected: plan.defaults)
        #expect(blocked.count == 1 && blocked.first?.problem != nil)
        try f.write(f.app.id.appendingPathComponent("Contents/MacOS/Test"), "changed")
        let stale = await service.perform(plan, selected: plan.defaults)
        #expect(stale.count == 1 && stale.first?.problem != nil)
        #expect(FileManager.default.fileExists(atPath: f.info.path))
        let fresh = try await service.inspect(f.app)
        try f.write(f.contents, "new data")
        let result = await service.perform(fresh, selected: fresh.defaults.union([f.prefs]))
        #expect(result.map { $0.problem == nil } == [true, false, true])
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "new data")
        #expect(try String(contentsOf: f.retained(f.prefs), encoding: .utf8) == "settings")
    }

    @Test func stopsOnFailureOrUnverifiedMove() async throws {
        let f = try Fixture()
        for service in [f.service(failure: f.app.id), f.service(noMove: true)] {
            let plan = try await service.inspect(f.app)
            let result = await service.perform(plan, selected: plan.defaults)
            #expect(result.count == 1 && result.first?.problem != nil)
            #expect(FileManager.default.fileExists(atPath: f.info.path))
            #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        }
    }

    @Test func preservesDataForAnotherCopy() async throws {
        let f = try Fixture()
        let other = f.root.appendingPathComponent("Other.app")
        let both = f.service(copies: { _ in [f.app.id, other] })
        let protected = try await both.inspect(f.app)
        #expect(protected.related.isEmpty && !protected.notes.isEmpty)
        let original = try await f.service().inspect(f.app)
        let result = await both.perform(original, selected: original.defaults)
        #expect(result.map { $0.problem == nil } == [true, false])
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
    }

    @Test func permissionCodesAndCancellation() async throws {
        let f = try Fixture()
        let plan = try await f.service().inspect(f.app)
        let errors: [(NSError, ApplicationUninstaller.Problem)] = [
            (NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                     userInfo: [NSLocalizedDescriptionKey: "没有访问该诊断报告的许可。",
                                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))]), .permission),
            (NSError(domain: NSOSStatusErrorDomain, code: Int(afpAccessDenied)), .permission),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)), .permission),
            (NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError), .cancelled),
            (NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                     userInfo: [NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: Int(errAuthorizationCanceled))]), .cancelled),
            (NSError(domain: NSPOSIXErrorDomain, code: Int(EIO)), .failed)
        ]
        for (error, expected) in errors {
            let service = f.service(beforeMove: { _ in throw error })
            let result = await service.perform(plan, selected: plan.defaults)
            #expect(result.map(\.problem) == [expected])
            if error === errors.first?.0 { #expect(result.first?.diagnostic == "Cocoa 513 · POSIX 13") }
            #expect(FileManager.default.fileExists(atPath: f.info.path))
            #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        }
    }

    @Test func finderRequestMovesOnlyApp() async throws {
        let f = try Fixture()
        var service = f.service(failure: f.app.id)
        service.finderTrash = FinderTrash(authorize: {}, move: { url in
            try #require(url == f.app.id)
            _ = try await f.service().recycle(url)
        })
        let original = try await service.inspect(f.app)
        #expect(!original.useFinder)
        let plan = try await service.inspect(f.app, preferFinder: true)
        #expect(plan.useFinder)
        let result = await service.perform(plan, selected: plan.defaults)
        #expect(result.map(\.id) == [f.app.id, f.cache])
        #expect(result.allSatisfy { $0.problem == nil })
        #expect(try String(contentsOf: f.retained(f.contents), encoding: .utf8) == "cache")
        #expect(try String(contentsOf: f.prefs, encoding: .utf8) == "settings")
    }

    @Test func finderDenialCancellationAndFalseSuccess() async throws {
        let f = try Fixture()
        let cases: [(Int32, Int32, ApplicationUninstaller.Problem)] = [
            (Int32(errAEEventNotPermitted), 0, .automationDenied),
            (0, Int32(userCanceledErr), .cancelled),
            (0, Int32(errAETimeout), .unverified),
            (0, 0, .finderFailed)
        ]
        for (consent, reply, expected) in cases {
            var service = f.service()
            service.finderTrash = FinderTrash(authorize: { try FinderTrash.check(consent) }, move: { _ in
                #expect(consent == 0)
                try FinderTrash.check(reply)
            })
            let plan = try await service.inspect(f.app, preferFinder: true)
            let result = await service.perform(plan, selected: plan.defaults)
            #expect(result.map(\.problem) == [expected])
            #expect(FileManager.default.fileExists(atPath: f.info.path))
            #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        }
    }

    @Test func finderRechecksAfterConsent() async throws {
        let f = try Fixture()
        var service = f.service()
        service.finderTrash = FinderTrash(authorize: {
            try f.write(f.app.id.appendingPathComponent("Contents/MacOS/Test"), "replacement")
        }, move: { _ in Issue.record("The changed app must not be sent to Finder") })
        let plan = try await service.inspect(f.app, preferFinder: true)
        let result = await service.perform(plan, selected: plan.defaults)
        #expect(result.map(\.problem) == [.changed])
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
    }

    @Test func finderScriptCompilesWithoutExecution() throws {
        let script = try #require(NSAppleScript(source: FinderTrash.script))
        var error: NSDictionary?
        #expect(script.compileAndReturnError(&error))
        #expect(error == nil)
    }

    @Test func finderRequiresSameApplicationInTrash() async throws {
        let f = try Fixture()
        var service = f.service(failure: f.app.id)
        var shown: URL?
        service.reveal = { shown = $0 }
        let plan = try await service.inspect(f.app)
        let denied = await service.perform(plan, selected: plan.defaults)
        #expect(denied.map(\.problem) == [.permission] && shown == nil)
        let handoff = try await service.prepareFinder(plan)
        #expect(shown == f.app.id)
        let notMoved = await service.perform(plan, selected: plan.defaults, finderMove: handoff)
        #expect(notMoved.map(\.problem) == [.stillInstalled])
        let other = f.root.appendingPathComponent("NotTrash.app", isDirectory: true)
        try FileManager.default.moveItem(at: f.app.id, to: other)
        let wrong = await service.perform(plan, selected: plan.defaults, finderMove: handoff)
        #expect(wrong.map(\.problem) == [.unverified])
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        let destination = f.retained(f.app.id)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: other, to: destination)
        let recovered = await service.perform(plan, selected: plan.defaults, finderMove: handoff)
        #expect(recovered.map(\.id) == [f.app.id, f.cache])
        #expect(recovered.allSatisfy { $0.problem == nil })
        #expect(try String(contentsOf: f.retained(f.contents), encoding: .utf8) == "cache")
        #expect(try String(contentsOf: f.prefs, encoding: .utf8) == "settings")
    }

    @Test func targetOrContentsChangedDuringHandoff() async throws {
        let f = try Fixture()
        let service = f.service()
        let plan = try await service.inspect(f.app)
        let handoff = try await service.prepareFinder(plan)
        _ = try await service.recycle(f.app.id)
        try f.write(f.retained(f.app.id).appendingPathComponent("Contents/MacOS/Test"), "updated")
        let changed = await service.perform(plan, selected: plan.defaults, finderMove: handoff)
        #expect(changed.map(\.problem) == [.unverified])
        try FileManager.default.copyItem(at: f.retained(f.app.id), to: f.app.id)
        let replaced = await service.perform(plan, selected: plan.defaults, finderMove: handoff)
        #expect(replaced.map(\.problem) == [.changed])
        await #expect(throws: ApplicationUninstaller.Problem.changed) { try await service.prepareFinder(plan) }
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        #expect(try String(contentsOf: f.prefs, encoding: .utf8) == "settings")
    }

    @Test func changedWhileSystemOperationIsPending() async throws {
        let f = try Fixture()
        let service = f.service(beforeMove: { url in
            guard url == f.app.id else { return }
            await Task.yield()
            try f.write(url.appendingPathComponent("Contents/new-file"), "new")
        })
        let plan = try await service.inspect(f.app)
        let result = await service.perform(plan, selected: plan.defaults)
        #expect(result.map(\.problem) == [.unverified])
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
    }

    @Test func cancelDuringDataMoveStopsRemainingMoves() async throws {
        let f = try Fixture()
        let service = f.service(beforeMove: { if $0 == f.cache { throw CocoaError(.userCancelled) } })
        let plan = try await service.inspect(f.app)
        let result = await service.perform(plan, selected: plan.defaults.union([f.prefs]))
        #expect(result.map(\.problem) == [nil, .cancelled])
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        #expect(try String(contentsOf: f.prefs, encoding: .utf8) == "settings")
    }

    // Only a nonexistent URL. Exercise the real workspace callback without trashing any file.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_RECYCLE_MISSING"] == "1"))
    func systemRejectsMissingSource() async throws {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: ".build/uninstall-tests/\(UUID())/NeverCreated.app", isDirectory: true).standardizedFileURL
        try #require(!FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
        do {
            let destination = try await ApplicationUninstaller.live.recycle(url)
            #expect(destination == nil)
        } catch {
            let ns = error as NSError
            print("Workspace rejected missing source: \(ns.domain) \(ns.code)")
            #expect(ns.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(ns.code))
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func unregisteredCopyInLauncherDirectory() async throws {
        let f = try Fixture()
        let service = f.service()
        let other = f.app.id.deletingLastPathComponent().appendingPathComponent("Duplicate.app", isDirectory: true)
        try FileManager.default.copyItem(at: f.app.id, to: other)
        let plan = try await service.inspect(f.app)
        #expect(plan.related.isEmpty && !plan.notes.isEmpty)
        let result = await service.perform(plan, selected: [f.app.id, f.cache])
        #expect(result.map(\.id) == [f.app.id])
        #expect(FileManager.default.fileExists(atPath: other.path))
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_NATIVE_MENU"] == "1"))
    func nativeUninstallMenu() async throws {
        try await exerciseMenu(permissionDenied: false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_UNINSTALL_DENIED"] == "1"))
    func nativePermissionRecovery() async throws {
        try await exerciseMenu(permissionDenied: true)
    }

    private func exerciseMenu(permissionDenied: Bool) async throws {
        _ = NSApplication.shared
        let f = try Fixture()
        let system = LauncherItem(url: f.app.id.deletingLastPathComponent().appendingPathComponent("Other.app"),
                                  name: "A 系统测试", identifier: "test.other", system: true)
        let target = LauncherItem(url: f.app.id, name: "卸载测试" + String(repeating: "长应用名称", count: 10),
                                  identifier: f.app.identifier, system: false)
        var shown: URL?
        var service = f.service(failure: permissionDenied ? f.app.id : nil)
        service.reveal = { shown = $0 }
        let model = LauncherModel(uninstaller: service, load: {
            LauncherCatalog(items: FileManager.default.fileExists(atPath: f.info.path) ? [system, target] : [system])
        }, opener: { _ in })
        model.section = .apps
        await model.refresh()
        await model.launch(target)
        model.query = "测试"
        try #require(model.visible.map(\.id) == [system.id, target.id])
        let grid = ApplicationGrid(model: model, compact: true, searching: true)
            .environment(\.accessibilityEnabled, true).transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: grid)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -3200, y: 0, width: 640, height: 590),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        defer { window.orderOut(nil) }

        func find(_ node: AnyObject, _ id: String) -> AnyObject? {
            if node.accessibilityIdentifier?() == id { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(child as AnyObject, id) { return match }
            }
            return nil
        }
        func openMenu(_ item: LauncherItem) throws {
            host.layoutSubtreeIfNeeded()
            let tile = try #require(find(host, "launcher-app-" + item.identifier))
            let frame = try #require(tile.accessibilityFrame?())
            let point = window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
            let event = try #require(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            let menu = try #require(host.hitTest(point)?.menu(for: event))
            menu.update()
            let index = try #require(menu.items.firstIndex { $0.title == "卸载…" })
            try #require(menu.items[index].isEnabled == !item.system)
            if !item.system { menu.performActionForItem(at: index) }
        }
        func button(_ id: String) async throws -> AnyObject {
            func checkbox(_ view: NSView) -> NSButton? {
                if let button = view as? NSButton, button.title == id || button.accessibilityLabel() == id { return button }
                return view.subviews.lazy.compactMap { checkbox($0) }.first
            }
            for _ in 0..<100 {
                try await Task.sleep(for: .milliseconds(25))
                if let content = window.attachedSheet?.contentView {
                    content.layoutSubtreeIfNeeded()
                    if let node = find(content, "uninstall-" + id) { return node }
                    if let control = checkbox(content) { return control }
                }
            }
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "未找到控件：\(id)"])
        }
        func press(_ id: String) async throws {
            let action = try await button(id)
            if let control = action as? NSButton {
                try #require(control.isEnabled)
                control.performClick(nil)
                return
            }
            try #require(action.accessibilityPerformPress?() == true)
        }
        func capture(_ stage: String) async throws {
            try await Task.sleep(for: .milliseconds(300))
            let content = try #require(window.attachedSheet?.contentView)
            #expect(content.bounds.width <= 640 && content.bounds.height <= 590)
            if ProcessInfo.processInfo.environment["WORKBENCH_LAYOUT_IMAGES"] == "1" {
                let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let png = try #require(bitmap.representation(using: .png, properties: [:]))
                try png.write(to: f.root.appendingPathComponent("uninstall-\(stage).png"))
                print("Uninstall image: \(f.root.lastPathComponent)/uninstall-\(stage).png")
            }
        }
        try openMenu(system)
        try openMenu(target)
        _ = try await button("confirm")
        #expect(model.uninstallTarget?.id == target.id)
        try await capture("light")
        try await press("cancel")
        try await Task.sleep(for: .milliseconds(450))
        #expect(window.attachedSheet == nil && model.uninstallTarget == nil)
        #expect(FileManager.default.fileExists(atPath: f.info.path))
        #expect(FileManager.default.fileExists(atPath: f.contents.path))
        window.appearance = NSAppearance(named: .darkAqua)
        model.section = .recent
        try openMenu(target)
        _ = try await button("confirm")
        try await press("缓存")
        try await press("偏好设置")
        try await capture("dark")
        try await press("confirm")
        if permissionDenied {
            _ = try await button("finder")
            try await capture("permission")
            try await press("retry")
            _ = try await button("confirm")
            #expect(shown == nil && FileManager.default.fileExists(atPath: f.info.path))
            try await press("confirm")
            try await press("finder")
            _ = try await button("verify")
            #expect(shown == f.app.id)
            try await press("verify")
            _ = try await button("verify")
            try await capture("finder")
            #expect(try String(contentsOf: f.prefs, encoding: .utf8) == "settings")
            _ = try await f.service().recycle(f.app.id)
            try await press("verify")
        }
        _ = try await button("done")
        try await capture("result")
        #expect(model.results.isEmpty)
        #expect(FileManager.default.fileExists(atPath: f.retained(f.info).path))
        #expect(try String(contentsOf: f.contents, encoding: .utf8) == "cache")
        #expect(try String(contentsOf: f.retained(f.prefs), encoding: .utf8) == "settings")
        try await press("done")
        try await Task.sleep(for: .milliseconds(450))
        #expect(window.attachedSheet == nil && model.uninstallTarget == nil)
        model.section = .apps
        #expect(model.visible.map(\.id) == [system.id])
    }
}
