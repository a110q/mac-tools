import AppKit
import SwiftUI
import Testing
@testable import FangxiaRoutes

// Window events can stop SwiftPM's single CFRunLoopRun before tests finish.
// Give AppKit its usual event loop in the command-line test host only.
@MainActor private let sheetApplication: NSApplication = {
    let app = NSApplication.shared
    if !app.isRunning && ProcessInfo.processInfo.processName == "swiftpm-testing-helper" {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
            app.run()
        }
    }
    return app
}()

/// No privileged or network command may leave this fixture.
private final class RouteFixture: CommandRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var table = ""
    private var writes = 0
    private let deny: Bool
    init(deny: Bool = false) { self.deny = deny }
    var authorizations: Int { lock.withLock { writes } }
    func run(_ path: String, _ args: [String], timeout: TimeInterval) throws -> CommandResult {
        try lock.withLock {
            switch path {
            case "/usr/sbin/netstat":
                return CommandResult(status: 0, output: "Destination Gateway Flags Netif\n" + table)
            case "/sbin/route":
                return CommandResult(status: 0, output: "gateway: 192.0.2.1\ninterface: en0")
            case "/usr/sbin/networksetup": return CommandResult(status: 0, output: "")
            case "/usr/bin/osascript":
                writes += 1
                if deny { return CommandResult(status: 1, output: "-128") }
                if args.last?.contains("add -net 198.51.100.0/24 192.0.2.1") == true {
                    table = "198.51.100/24 192.0.2.1 UGS en0\n"
                } else if args.last?.contains("delete -net 198.51.100.0/24 192.0.2.1") == true {
                    table = ""
                } else { throw AppError("Unexpected route") }
                return CommandResult(status: 0, output: "")
            default: throw AppError("Unexpected command")
            }
        }
    }
}

@MainActor struct RouteTests {
    private let directory = URL(fileURLWithPath: ".build/box-0100-tests", isDirectory: true)
        .appendingPathComponent(UUID().uuidString, isDirectory: true)

    private func button(_ title: String, in view: NSView) throws -> NSButton {
        func find(_ node: NSView) -> NSButton? {
            if let button = node as? NSButton, button.title == title { return button }
            return node.subviews.lazy.compactMap { find($0) }.first
        }
        return try #require(find(view))
    }

    private func settle(_ controller: RouteController) async throws {
        for _ in 0..<160 where controller.busy || controller.gatewayRequest != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!controller.busy && controller.gatewayRequest == nil)
        controller.root.layoutSubtreeIfNeeded()
    }

    private func image(_ root: NSView, _ name: String) throws {
        guard ProcessInfo.processInfo.environment["WORKBENCH_ROUTE_IMAGES"] == "1" else { return }
        root.layoutSubtreeIfNeeded()
        let bitmap = try #require(root.bitmapImageRepForCachingDisplay(in: root.bounds))
        root.cacheDisplay(in: root.bounds, to: bitmap)
        let data = try #require(bitmap.representation(using: .png, properties: [:]))
        try savePreview(data, named: "route-\(name).png")
    }

    @Test func editorAndIndependentSwitches() async throws {
        _ = sheetApplication
        let runner = RouteFixture()
        let board = NSPasteboard.withUniqueName()
        let controller = RouteController(directory: directory, runner: runner, clipboard: board)
        let window = NSWindow(contentRect: NSRect(x: -3800, y: 0, width: 640, height: 590), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = controller.root
        window.setContentSize(NSSize(width: 640, height: 590))
        window.appearance = NSAppearance(named: .aqua)
        window.ignoresMouseEvents = true
        defer { window.orderOut(nil) }
        controller.reloadBook()
        #expect(controller.book.routes.isEmpty && !FileManager.default.fileExists(atPath: controller.store.url.path))
        try image(controller.root, "empty")
        try button("添加路线", in: controller.root).performClick(nil)
        try await settle(controller)
        let sheet = try #require(window.attachedSheet)
        let form = try #require(sheet.contentView)
        let save = try button("保存到列表", in: form)
        controller.editorName.stringValue = String(repeating: "路线", count: 25)
        controller.editorScope.selectedSegment = 1
        controller.editorDestination.stringValue = "198.51.100.1/24"
        controller.editorGatewayChoice.selectItem(at: controller.editorGatewayChoice.numberOfItems - 1)
        _ = controller.editorGatewayChoice.sendAction(controller.editorGatewayChoice.action, to: controller.editorGatewayChoice.target)
        try #require(controller.editorGateway.isEnabled && !controller.editorGateway.isHidden)
        controller.editorGateway.stringValue = "192.0.2.1"
        save.performClick(nil)
        #expect(!controller.editorWarning.isHidden && controller.book.routes.isEmpty)
        controller.editorDestination.stringValue = "198.51.100.0/24"
        controller.scopeChanged(nil)
        for platform in CommandPlatform.allCases {
            controller.editorPlatform.selectedSegment = platform.rawValue
            controller.commandPlatformChanged(nil)
            controller.editorCopyAdd.performClick(nil)
            let command = try #require(controller.editorCommands)
            #expect(board.string(forType: .string) == command.annotated(addition: true))
        }
        try image(form, "editor")
        save.performClick(nil)
        try await settle(controller)
        let disk = try BookStore(directory: directory).load()
        let route = try #require(disk.routes.first)
        #expect(disk == controller.book && disk.history.count == 1 && runner.authorizations == 0)
        var next = disk
        next.routes.append(SavedRoute(name: "本地测试", destination: "203.0.113.7", gateway: "192.0.2.1"))
        try controller.commit(next)
        controller.reloadBook()
        try await settle(controller)
        func toggle() throws -> RouteSwitch {
            try #require(controller.controls.compactMap { $0 as? RouteSwitch }.first { $0.routeID == route.id })
        }
        for expected in [NSControl.StateValue.on, .off] {
            let control = try toggle()
            try #require(control.isEnabled)
            control.performClick(nil)
            try await settle(controller)
            #expect(try toggle().state == expected)
            if expected == .on {
                await #expect(throws: AppError.self) { try await controller.service.requireInactive(route) }
            }
            #expect(controller.controls.compactMap { $0 as? RouteSwitch }.last?.state == .off)
        }
        #expect(runner.authorizations == 2)
        let reloaded = try BookStore(directory: directory).load()
        #expect(reloaded.routes == next.routes && reloaded.history.count == 3)
        for width in [640, 895] {
            window.setContentSize(NSSize(width: width, height: width == 640 ? 590 : 740))
            window.appearance = NSAppearance(named: width == 640 ? .aqua : .darkAqua)
            for index in [0, 1, 2] {
                controller.tabs.selectedSegment = index
                _ = controller.tabs.sendAction(controller.tabs.action, to: controller.tabs.target)
                try #require(controller.page.rawValue == index)
                controller.root.layoutSubtreeIfNeeded()
                for item in controller.controls where !item.isHiddenOrHasHiddenAncestor {
                    let frame = item.convert(item.bounds, to: controller.root)
                    #expect(controller.root.bounds.contains(frame) && frame.height > 8 && frame.width > 8)
                }
                try image(controller.root, "routes-\(width)-\(index)")
                if index == 1 {
                    try button("查看本机网络", in: controller.root).performClick(nil)
                    try await settle(controller)
                    #expect(controller.diagnosticSummary.contains("192.0.2.1"))
                }
            }
        }
        #expect(try controller.store.load() == controller.book)
        print("Route reload ID:", directory.lastPathComponent)
    }

    @Test func legacyEditAndExternalChange() async throws {
        _ = sheetApplication
        let original = StoredState(profile: Profile(destination: "203.0.113.7", gateway: "192.0.2.1"))
        let legacy = Store(directory: directory)
        try legacy.save(original)
        let legacyBytes = try Data(contentsOf: legacy.url)
        let runner = RouteFixture()
        let controller = RouteController(directory: directory, runner: runner)
        let window = NSWindow(contentRect: NSRect(x: -3800, y: 0, width: 640, height: 590), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = controller.root
        window.ignoresMouseEvents = true
        defer { window.orderOut(nil) }
        controller.reloadBook()
        try await settle(controller)
        let route = try #require(controller.book.routes.first)
        #expect(!FileManager.default.fileExists(atPath: controller.store.url.path))
        #expect(try controller.store.load() == controller.book)
        controller.editRoute(route)
        try await settle(controller)
        let sheet = try #require(window.attachedSheet)
        let panel = try #require(sheet.contentView)
        controller.editorDestination.stringValue = "203.0.113.8"
        try button("保存到列表", in: panel).performClick(nil)
        try await settle(controller)
        var changed = try controller.store.load()
        try #require(changed.routes.first?.destination == "203.0.113.8")
        #expect(try Data(contentsOf: legacy.url) == legacyBytes)
        changed.routes[0].gateway = "192.0.2.2"
        try BookStore(directory: directory).save(changed)
        let toggle = try #require(controller.controls.compactMap { $0 as? RouteSwitch }.first)
        toggle.performClick(nil)
        try await settle(controller)
        #expect(controller.storageError?.contains("未切换路线") == true && runner.authorizations == 0)
        #expect(try controller.store.load() == changed)
        try button("重新读取", in: controller.root).performClick(nil)
        try await settle(controller)
        #expect(controller.storageError == nil && controller.book == changed)
    }

    @Test func cancelledAuthorizationDoesNotEnableRoute() async throws {
        _ = NSApplication.shared
        let runner = RouteFixture(deny: true)
        let controller = RouteController(directory: directory, runner: runner)
        let route = SavedRoute(name: "取消测试", destination: "198.51.100.0/24", gateway: "192.0.2.1")
        try controller.commit(RouteBook(routes: [route]))
        controller.reloadBook()
        try await settle(controller)
        let toggle = try #require(controller.controls.compactMap { $0 as? RouteSwitch }.first)
        toggle.performClick(nil)
        try await settle(controller)
        let record = try #require(try controller.store.load().history.last)
        #expect(!record.success && record.output.contains("取消了系统授权") && runner.authorizations == 1)
        #expect(controller.snapshots[route.id]?.isConfigured(route.profile) == false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_ROUTE_RELOAD"] != nil))
    func savedRouteInNewProcess() throws {
        let id = try #require(UUID(uuidString: ProcessInfo.processInfo.environment["WORKBENCH_ROUTE_RELOAD"] ?? ""))
        let book = try BookStore(directory: directory.deletingLastPathComponent().appendingPathComponent(id.uuidString)).load()
        #expect(book.routes.map(\.destination) == ["198.51.100.0/24", "203.0.113.7"])
        #expect(book.history.count == 5)
    }

    @Test func embeddedWorkspaceAndConflicts() async throws {
        _ = NSApplication.shared
        let workspace = RouteWorkspace(directory: directory)
        #expect(workspace.controller == nil)
        let host = NSHostingView(rootView: EmbeddedRoutes(workspace: workspace))
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: -3800, y: 0, width: 640, height: 590), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let controller = try #require(workspace.controller)
        #expect(controller.root.window === window && controller.root.frame.width == 640)
        let route = SavedRoute(name: "隔离测试", destination: "198.51.100.0/24", gateway: "192.0.2.1")
        let changedBook = RouteBook(routes: [route])
        try BookStore(directory: directory).save(changedBook)
        #expect(throws: AppError.self) { try controller.commit(RouteBook()) }
        #expect(try controller.store.load() == changedBook)
        try button("刷新状态", in: controller.root).performClick(nil)
        #expect(!workspace.canTerminate)
        try await settle(controller)
        #expect(workspace.canTerminate && controller.snapshots[route.id] != nil)
        #expect(try controller.store.load() == changedBook)
        let gateways = try GatewayDiscovery(runner: SystemRunner()).discover()
        #expect(gateways.options.allSatisfy { validIPv4($0.address) })
        #expect(throws: AppError.self) { try changedBook.validating(SavedRoute(name: "重复", destination: route.destination, gateway: "192.0.2.2")) }
        #expect(throws: AppError.self) { try IPv4Target("0.0.0.0/0") }
    }
}
