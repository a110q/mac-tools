import AppKit
import FangxiaExplorer
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import FanWorkbench

@MainActor
struct NavigationTests {
    @Test func automaticSidebarChangesRespectExplicitChoice() {
        let navigation = ToolboxNavigation(launcher: LauncherModel(load: { LauncherCatalog() }))
        navigation.capacity = .expanded
        navigation.choose(.icons)
        navigation.capacity = .hidden
        #expect(navigation.sidebar == .hidden)
        navigation.capacity = .expanded
        #expect(navigation.sidebar == .icons)
        navigation.toggleSidebar()
        navigation.capacity = .hidden
        navigation.capacity = .expanded
        #expect(navigation.sidebar == .hidden)
        navigation.toggleSidebar()
        #expect(navigation.sidebar == .icons)
        navigation.choose(.expanded)
        navigation.capacity = .icons
        navigation.toggleSidebar()
        navigation.toggleSidebar()
        navigation.capacity = .expanded
        #expect(navigation.sidebar == .expanded)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_SIDEBAR_MOTION"] == "1"))
    func nativeSidebarMotion() async throws {
        _ = NSApplication.shared
        let launcher = LauncherModel(load: { LauncherCatalog() })
        let navigation = ToolboxNavigation(launcher: launcher)
        navigation.page = .tool(.calendar)
        let content = ToolboxLayout(navigation: navigation) {
            LauncherView(model: launcher)
        }.environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        let size = CGSize(width: 980, height: 680)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.setContentSize(size)
        window.alphaValue = 0.01
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(400))

        func find(_ id: String, _ node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == id { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let result = find(id, child as AnyObject) { return result }
            }
            return nil
        }
        var frames: [(CGImage, Double)] = []
        func capture(_ delay: Double) throws {
            guard ProcessInfo.processInfo.environment["WORKBENCH_SIDEBAR_GIF"] == "1" else { return }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let image = try #require(bitmap.cgImage)
            let context = try #require(CGContext(data: nil, width: 784, height: 544, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: 784, height: 544))
            frames.append((try #require(context.makeImage()), delay))
        }
        host.layoutSubtreeIfNeeded()
        try capture(0.7)
        for action in ["sidebar-fold", "sidebar-6", "sidebar-hide", "restore", "sidebar-fold", "sidebar-8", "sidebar-5"] {
            if action == "restore" { navigation.toggleSidebar() }
            else {
                let button = try #require(find(action, host))
                try #require(button.accessibilityPerformPress?() == true)
            }
            var positions: [CGFloat] = []
            let start = ContinuousClock.now
            for frame in 0...13 {
                try await Task.sleep(until: start.advanced(by: .milliseconds(45 * frame)), clock: .continuous)
                host.layoutSubtreeIfNeeded()
                if let button = find("sidebar-1", host), let rect = button.accessibilityFrame?() {
                    positions.append(rect.width)
                }
                try capture(frame == 13 ? 0.48 : 0.05)
            }
            if action == "sidebar-fold" {
                print("Sidebar row widths:", positions.map { Int($0.rounded()) })
                #expect(positions.contains { $0 > 43 && $0 < 163 })
                #expect(positions.last == (navigation.sidebar == .icons ? 42 : 164))
            }
            if action == "sidebar-hide" { #expect(positions.last == nil || find("sidebar-1", host) == nil) }
            #expect(launcher.cleaning.seconds == 0)
        }
        #expect(navigation.sidebar == .expanded && navigation.page == .tool(.calendar))
        guard !frames.isEmpty else { return }
        let url = URL(fileURLWithPath: ".build/prism-preview.gif")
        let gif = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, frames.count, nil))
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (image, delay) in frames {
            CGImageDestinationAddImage(gif, image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(gif))
        let saved = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetCount(saved) == frames.count)
    }

    @Test func directRoutesShareState() async throws {
        var loads = 0
        let launcher = LauncherModel(load: { loads += 1; return LauncherCatalog() })
        let navigation = ToolboxNavigation(launcher: launcher)
        #expect(ToolboxPage.allCases == [.monitor, .fans, .routes, .launcher, .recent, .files, .tool(.calendar), .tool(.focus), .tool(.lock), .tool(.clean)])
        #expect(ToolboxPage.allCases.map(\.number) == [1, 2, 0, 3, 4, 9, 5, 6, 7, 8])
        #expect(!ToolboxPage.routes.usesLauncher && MonitorActivity(page: .routes, visible: true, active: true) == .paused)
        #expect(!ToolboxPage.files.usesLauncher && MonitorActivity(page: .files, visible: true, active: true) == .paused)
        for tool in Utility.allCases {
            launcher.query = "锁屏"
            navigation.page = .tool(tool)
            await launcher.refresh()
            #expect(launcher.query.isEmpty && launcher.section == .tools && launcher.utility == tool)
            #expect(launcher.cleaning.seconds == 0 && loads == 0)
        }
        launcher.cleaning.beginCountdown(now: .now)
        navigation.page = .launcher
        #expect(launcher.cleaning.seconds == 0 && launcher.section == .apps)
        await launcher.refresh()
        launcher.query = "test"
        navigation.page = .fans
        navigation.page = .launcher
        #expect(launcher.query == "test")
        navigation.page = .recent
        await launcher.refresh()
        #expect(loads == 1 && launcher.section == .recent && launcher.query.isEmpty)
    }

    @Test func sidebarWindow() throws {
        _ = NSApplication.shared
        let session = TestSession()
        let fans = WorkbenchModel { session }
        fans.receive(sample())
        let launcher = LauncherModel(load: { LauncherCatalog() })
        let folder = URL(fileURLWithPath: "Tests/WorkbenchTests", isDirectory: true).standardizedFileURL
        let navigation = ToolboxNavigation(launcher: launcher, explorer: ExplorerWorkspace(initial: folder))
        let root = ToolboxView(model: fans, navigation: navigation, appearance: AppearancePreference())
            .environment(\.accessibilityEnabled, true).transaction { $0.disablesAnimations = true }
        let host = NSHostingView(rootView: root)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1080, height: 740),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        func find(_ id: String, _ node: AnyObject) -> AnyObject? {
            if node.accessibilityIdentifier?() == id { return node }
            for child in node.accessibilityChildren?() ?? [] {
                if let match = find(id, child as AnyObject) { return match }
            }
            return nil
        }
        func control(_ id: String) throws -> AnyObject {
            host.layoutSubtreeIfNeeded()
            let target = try #require(find(id, host))
            let frame = try #require(target.accessibilityFrame?())
            #expect(window.convertToScreen(host.convert(host.bounds, to: nil)).contains(frame))
            return target
        }
        func press(_ id: String) throws {
            let target = try control(id)
            try #require(target.accessibilityPerformPress?() == true)
            host.layoutSubtreeIfNeeded()
        }
        func capture(_ label: String) throws {
            guard ProcessInfo.processInfo.environment["WORKBENCH_NAV_IMAGES"] == "1" else { return }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try #require(bitmap.representation(using: .png, properties: [:]))
            try savePreview(data, named: "navigation-\(label).png")
        }
        func detailWidth(_ node: NSView) -> CGFloat? {
            if let scroll = node as? NSScrollView { return scroll.frame.width }
            return node.subviews.compactMap { detailWidth($0) }.first
        }
        let restore = NSHostingView(rootView: SidebarToggle(navigation: navigation).environment(\.accessibilityEnabled, true))
        let toolbar = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 160, height: 44),
                               styleMask: [.titled], backing: .buffered, defer: false)
        toolbar.contentView = restore
        func toggle() throws {
            restore.layoutSubtreeIfNeeded()
            let button = try #require(find("toggle-sidebar", restore))
            try #require(button.accessibilityPerformPress?() == true)
            host.layoutSubtreeIfNeeded()
        }
        for width in [1080, 825, 824, 701, 700, 640, 900, 1440] {
            window.appearance = NSAppearance(named: width < 900 ? .darkAqua : .aqua)
            window.setContentSize(NSSize(width: width, height: width < 900 ? 590 : 740))
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.width == CGFloat(width))
            let expected: SidebarMode = width >= 825 ? .expanded : (width >= 701 ? .icons : .hidden)
            #expect(navigation.sidebar == expected)
            #expect((find("sidebar-1", host) != nil) == (width >= 701))
            if width >= 701 {
                _ = try control("sidebar-9")
                try press("sidebar-2")
                #expect(detailWidth(host) == CGFloat(width) - expected.width - 1)
                if width >= 825 {
                    try press("sidebar-fold")
                    #expect(navigation.sidebar == .icons && detailWidth(host) == CGFloat(width - 61))
                }
                try capture("\(width)-icons")
                _ = try control("sidebar-9")
                try press("sidebar-hide")
                #expect(find("sidebar-1", host) == nil && navigation.sidebar == .hidden)
                #expect(detailWidth(host) == CGFloat(width))
                try capture("\(width)-hidden")
                try toggle()
                #expect(navigation.sidebar == .icons && navigation.page == .fans)
                if width >= 825 { try press("sidebar-fold") }
                for page in ToolboxPage.allCases {
                    try press("sidebar-\(page.number)")
                    #expect(navigation.page == page)
                    if page == .tool(.calendar) {
                        let month = launcher.calendar
                        let initial = month.date
                        try press("calendar-next")
                        #expect(!month.calendar.isDate(initial, equalTo: month.date, toGranularity: .month))
                        let day = try #require(month.cells.first { $0.day == 12 })
                        try press("calendar-day-\(day.year)-\(day.month)-12")
                        #expect(month.date == day.id)
                        try press("calendar-previous")
                        #expect(month.calendar.isDate(initial, equalTo: month.date, toGranularity: .month))
                        try press("calendar-today")
                        #expect(month.date == month.today)
                    }
                    if page == .tool(.lock) { _ = try control("confirm-lock") }
                    if page == .tool(.clean) { _ = try control("confirm-clean") }
                    if page == .tool(.focus) {
                        func segments() throws -> [AnyObject] {
                            let group = try control("focus-kind")
                            let children = (group.accessibilityChildren?() ?? []).map { $0 as AnyObject }
                            try #require(children.count == 2)
                            return children
                        }
                        let kinds = try segments()
                        try #require(kinds[1].accessibilityPerformPress?() == true)
                        host.layoutSubtreeIfNeeded()
                        #expect(launcher.timer.kind == .rest && launcher.timer.seconds == 300)
                        let focus = try segments()[0]
                        try #require(focus.accessibilityPerformPress?() == true)
                        #expect(launcher.timer.kind == .focus && launcher.timer.seconds == 1500)
                        try press("focus-action")
                        #expect(launcher.timer.status == .running)
                        let locked = try segments()[1]
                        #expect(locked.isAccessibilityEnabled?() == false)
                    }
                    if page.usesLauncher || page == .fans {
                        try capture("\(width)-\(page.number)")
                    }
                }
                #expect(launcher.timer.status == .running)
                try press("sidebar-6")
                try press("focus-action")
                #expect(launcher.timer.status == .paused)
                try capture("\(width)-paused")
                try press("sidebar-hide")
                #expect(find("sidebar-1", host) == nil)
                try toggle()
                #expect(navigation.sidebar == expected && launcher.timer.status == .paused)
                try press("focus-reset")
                #expect(launcher.timer.status == .ready)
                try press("sidebar-3")
                launcher.query = "测试"
                try toggle()
                try toggle()
                #expect(navigation.page == .launcher && launcher.query == "测试")
            } else {
                navigation.page = .fans
                host.layoutSubtreeIfNeeded()
                #expect(detailWidth(host) == CGFloat(width))
                navigation.page = .tool(.calendar)
                host.layoutSubtreeIfNeeded()
                try capture("\(width)-5")
                navigation.page = .tool(.focus)
                _ = try control("focus-action")
            }
            #expect(launcher.cleaning.seconds == 0 && session.messages.isEmpty)
        }
    }
}
