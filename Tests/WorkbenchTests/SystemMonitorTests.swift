import AppKit
import FanCore
import QuartzCore
import SwiftUI
import Testing
@testable import FanWorkbench

@MainActor
final class SystemMonitorTests {
    // Start the fixture when its first sample is requested, not while other UI tests own the main actor.
    private lazy var start = ContinuousClock.now
    private lazy var date = Date().addingTimeInterval(-61)
    private let wifi = NetworkPort(kind: .wifi, name: "en0", index: 4)
    private let ethernet = NetworkPort(kind: .ethernet, name: "en12", index: 17)

    private func counters(_ seconds: Int, missing: Bool = false, ports: NetworkCounter.ByPort? = nil) -> SystemCounters {
        let ticks = UInt32(seconds)
        let bytes = UInt64(seconds)
        let devices = [UInt64(1): ByteCounts(input: bytes * 900_000, output: bytes * 2_000_000)]
        let cpu = CPUTicks(user: 30 * ticks, system: 10 * ticks, idle: 55 * ticks, nice: 5 * ticks)
        let memory = MemoryUsage(capacity: Capacity(used: 32 << 30, total: 48 << 30)!,
                                 compressed: 12 << 30, swap: 14 << 30,
                                 swapBytes: ByteCounts(input: bytes * 16_384, output: seconds >= 45 ? 1_000_000 : 0))
        let timestamp = date.addingTimeInterval(Double(seconds) + (ports == nil ? 0 : 56))
        return SystemCounters(date: timestamp, instant: start.advanced(by: .seconds(seconds)),
                              cpu: missing ? nil : cpu, memory: missing ? nil : memory,
                              storage: missing ? nil : Capacity(used: 1_890_000_000_000, total: 2_000_000_000_000),
                              disks: missing ? nil : devices,
                              network: missing ? nil : ports ?? [wifi: NetworkCounter(bytes: devices[1]!, linkMbps: 866.7)],
                              load: missing ? SystemLoad() : SystemLoad(minute: seconds == 42 ? 16.5 : 6.82,
                                    pressure: seconds == 45 ? .warning : .normal, thermal: .nominal))
    }

    @Test func performancePeaksTrackRangeAndPinnedTime() throws {
        let monitor = SystemMonitor()
        monitor.receive(counters(40))
        #expect(monitor.latest?.swapRate == nil)
        monitor.receive(counters(42))
        #expect(monitor.latest?.swapRate?.input == 16_384 && monitor.latest?.swapRate?.output == 0)
        for i in 43...60 { monitor.receive(counters(i)) }
        #expect(Vital.load.peak(in: monitor.visibleSamples)?.date == date.addingTimeInterval(42))
        #expect(Vital.swapOut.peak(in: monitor.visibleSamples)?.value == 1_000_000)
        let cursor = MonitorCursor()
        cursor.togglePin(fraction: 0.75, samples: monitor.visibleSamples, range: monitor.range)
        let pinned = try #require(cursor.sample)
        #expect(Vital.pressure.format(Vital.pressure.value(pinned)) == "偏高")
        #expect(Vital.swapOut.format(Vital.swapOut.value(pinned)) == "1.0 MB/s")
        #expect(Vital.swapOut.format(monitor.latest?.swapRate?.output) == "0 B/s")
        for i in 61...106 { monitor.receive(counters(i)) }
        #expect(Vital.swapOut.peak(in: monitor.visibleSamples)?.value == 0)
        monitor.range = .fiveMinutes
        #expect(Vital.swapOut.peak(in: monitor.visibleSamples)?.date == pinned.date)
        #expect(MemoryPressure(rawValue: 99) == nil && Vital.pressure.format(nil) == "—")
        #expect(TransferRate(current: ByteCounts(input: 2, output: 0), previous: ByteCounts(input: 1, output: 3), seconds: 1) == nil)
    }

    @Test func vitalsWindowFollowsPinnedPressureAndReturnsToLive() throws {
        _ = NSApplication.shared
        let monitor = SystemMonitor()
        for i in 40...60 { monitor.receive(counters(i)) }
        let cursor = MonitorCursor()
        let view = MonitorVitals(samples: monitor.visibleSamples, range: monitor.range,
                                 stale: false, compact: true, cursor: cursor)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func pressure(_ node: AnyObject) -> String? {
            if node.accessibilityIdentifier?() == "vital-内存压力" {
                return node.accessibilityValueDescription?()
            }
            for child in node.accessibilityChildren?() ?? [] {
                if let value = pressure(child as AnyObject) { return value }
            }
            return nil
        }
        host.layoutSubtreeIfNeeded()
        let live = try #require(pressure(host))
        #expect(live == "当前 正常，60 秒峰值 偏高")
        cursor.togglePin(fraction: 0.75, samples: monitor.visibleSamples, range: monitor.range)
        host.layoutSubtreeIfNeeded()
        let historical = try #require(pressure(host))
        #expect(historical.hasSuffix(" 偏高，60 秒峰值 偏高"))
        cursor.togglePin(fraction: 0.75, samples: monitor.visibleSamples, range: monitor.range)
        host.layoutSubtreeIfNeeded()
        #expect(pressure(host) == live)
    }

    @Test func connectedPortsUseIndependentRatesAndHistory() throws {
        let monitor = SystemMonitor()
        func links(_ second: Int) -> NetworkCounter.ByPort {
            let n = UInt64(second)
            return [wifi: NetworkCounter(bytes: ByteCounts(input: 300 * n, output: 200 * n), linkMbps: 866.7),
                    ethernet: NetworkCounter(bytes: ByteCounts(input: 9_000_000 + 100 * n, output: 30 * n), linkMbps: 2500)]
        }
        monitor.receive(counters(0, ports: links(0).filter { $0.key == wifi }))
        #expect(monitor.displayPort == wifi)
        monitor.receive(counters(1, ports: links(1)))
        #expect(monitor.ports == [wifi, ethernet] && monitor.displayPort == nil)
        #expect(monitor.latest?.network == nil && monitor.latest?.networkRate(on: ethernet) == nil)
        #expect(monitor.latest?.networkRate(on: wifi)?.input == 300)
        monitor.receive(counters(2, ports: links(2)))
        let sample = try #require(monitor.latest)
        #expect(sample.network?.input == 400 && sample.network?.output == 230)
        monitor.selectedPort = ethernet
        #expect(monitor.displayPort == ethernet)
        #expect(MonitorMetric.network(ethernet).values(sample).0 == 100)
        #expect(MonitorMetric.network(wifi).values(sample).1 == 200)
        let wiredSpeed = MonitorFormat.linkSpeed(sample.connections?[ethernet]?.linkMbps)
        let wirelessSpeed = MonitorFormat.linkSpeed(sample.connections?[wifi]?.linkMbps)
        #expect(wiredSpeed.hasSuffix(" Gbps"))
        #expect(wirelessSpeed.hasSuffix(" Mbps"))
        #expect(MonitorFormat.linkSpeed(nil) == "—")
        try render(monitor, name: "network-dual", compact: true)
        monitor.receive(counters(3, ports: links(3).filter { $0.key == wifi }))
        #expect(monitor.selectedPort == nil && monitor.displayPort == wifi)
        #expect(monitor.latest?.networkRate(on: wifi)?.input == 300)
        monitor.receive(counters(4, ports: [:]))
        #expect(monitor.ports.isEmpty && monitor.missingMetrics.isEmpty && monitor.latest?.network == nil)
        try render(monitor, name: "network-offline", compact: true)
        monitor.receive(counters(5, ports: links(5)))
        #expect(monitor.latest?.networkRate(on: ethernet) == nil && monitor.latest?.networkRate(on: wifi) == nil)
    }

    @Test func ratesUseElapsedTimeNotTimerFrequency() throws {
        let monitor = SystemMonitor()
        monitor.receive(counters(0))
        #expect(monitor.latest?.cpu == nil && monitor.latest?.disks == nil && monitor.latest?.network == nil)
        #expect(monitor.latest?.storage?.fraction == 0.945)
        monitor.receive(counters(3))
        let latest = try #require(monitor.latest)
        let cpu = try #require(latest.cpu)
        #expect(abs(cpu.fraction - 0.45) < 0.000001 && cpu.user == 0.35 && cpu.system == 0.10)
        #expect(latest.disks?.output == 2_000_000 && latest.network?.input == 900_000)
        #expect(MonitorFormat.speed(latest.disks?.output).unit == "MB/s")
        #expect(MonitorFormat.speed(latest.network?.input).unit == "KB/s")
    }

    @Test func resetOrDisconnectedDoesNotBecomeTraffic() {
        let disk = ByteCounts(input: 10, output: 20)
        let more = ByteCounts(input: 30, output: 40)
        let same = TransferRate(current: [1: disk], previous: [1: disk], seconds: 1)
        #expect(same?.input == 0 && same?.output == 0)
        #expect(TransferRate(current: [1: disk], previous: [1: more], seconds: 1) == nil)
        #expect(TransferRate(current: [1: disk, 2: more], previous: [1: disk], seconds: 1) == nil)
        #expect(TransferRate(current: [1: more, 2: more], previous: [1: disk, 2: disk], seconds: 0.5)?.input == 80)
        #expect(TransferRate(current: [1: more], previous: [1: disk], seconds: 0) == nil)
        let ticks = CPUTicks(user: 0, system: 1, idle: 1, nice: 0)
        #expect(ticks.usage(since: ticks) == nil)
        #expect(ticks.usage(since: CPUTicks(user: .max, system: 0, idle: 0, nice: 0)) == nil)
        #expect(Capacity(used: 10, total: 9) == nil && Capacity(used: 0, total: 0) == nil)
    }

    @Test func recoveryRequiresTwoFreshReadings() {
        let monitor = SystemMonitor()
        monitor.receive(counters(0))
        monitor.receive(counters(1, missing: true))
        #expect(monitor.missingMetrics.count == 5 && monitor.latest?.memory == nil)
        monitor.receive(counters(2))
        #expect(monitor.latest?.swapRate == nil)
        #expect(monitor.latest?.disks == nil && monitor.latest?.cpu == nil && monitor.missingMetrics.isEmpty)
        monitor.receive(counters(3))
        #expect(monitor.latest?.disks != nil && monitor.latest?.cpu != nil)
        monitor.receive(counters(10))
        #expect(monitor.history.count == 1 && monitor.latest?.network == nil)
    }

    @Test func monitorOnlyRunsWhenItsPageIsExposed() {
        for active in [false, true] {
            for page in ToolboxPage.allCases {
                #expect(MonitorActivity(page: page, visible: false, active: active).interval == nil)
                let activity = MonitorActivity(page: page, visible: true, active: active)
                if page == .monitor {
                    #expect(activity.interval == (active ? .seconds(1) : .seconds(2)))
                    #expect((activity == .foreground) == active)
                } else {
                    #expect(activity == .paused)
                }
            }
        }
    }

    @Test func shortPauseDoesNotInventTrafficOrJoinGraphSegments() async throws {
        let monitor = SystemMonitor()
        monitor.receive(counters(0))
        monitor.receive(counters(1))
        monitor.range = .fiveMinutes
        await monitor.monitor(.paused)
        #expect(monitor.history.count == 2)
        monitor.receive(counters(3))
        let resumed = try #require(monitor.latest)
        #expect(resumed.swapRate == nil)
        #expect(resumed.startsSegment && resumed.disks == nil && resumed.network == nil && resumed.cpu == nil)
        #expect(resumed.memory != nil && resumed.connections?[wifi]?.rate == nil)
        #expect(monitor.history.count == 3 && monitor.range == .fiveMinutes)
        monitor.receive(counters(4))
        #expect(monitor.latest?.startsSegment == false && monitor.latest?.network?.input == 900_000)
        await monitor.monitor(.paused)
        monitor.receive(counters(11))
        #expect(monitor.history.count == 1 && monitor.latest?.network == nil)
    }

    @Test func stalledSamplerAnnouncesExpiryWithoutAnotherFanReading() async {
        let monitor = SystemMonitor()
        date = Date().addingTimeInterval(-4.7)
        monitor.receive(counters(0))
        var notifications = 0
        let subscription = monitor.objectWillChange.sink { notifications += 1 }
        await monitor.notifyOnExpiry()
        #expect(monitor.stale(at: .now) && notifications == 1)
        #expect(monitor.history.count == 1)
        subscription.cancel()
    }

    @Test func hidingOnlyPausesIdleAutomaticFanReads() throws {
        let session = TestSession()
        let model = WorkbenchModel { session }
        func checkProtected() {
            #expect(model.needsBackgroundReadings)
            #expect(model.readingInterval(visible: false, active: false) == .seconds(1))
            #expect(model.readingInterval(visible: true, active: false) == .seconds(1))
        }
        model.receive(sample([]))
        #expect(!model.needsBackgroundReadings)
        model.receive(sample(mode: 1))
        checkProtected()
        model.receive(sample())
        #expect(!model.needsBackgroundReadings)
        #expect(model.readingInterval(visible: true, active: true) == .seconds(1))
        #expect(model.readingInterval(visible: true, active: false) == .seconds(2))
        #expect(model.readingInterval(visible: false, active: true) == nil)
        model.select(.light)
        checkProtected()
        session.ready?()
        checkProtected()
        session.confirm([2900, 2900])
        let deadline = try #require(model.deadline)
        checkProtected()
        #expect(model.needsBackgroundReadings && model.phase == .manual)
        model.select(.enhanced)
        checkProtected()
        #expect(model.needsBackgroundReadings && model.phase == .switching)
        session.confirm([4000, 4000])
        #expect(model.deadline == deadline && !session.stopped)
        model.restore()
        checkProtected()
        #expect(model.needsBackgroundReadings && model.phase == .returning)
        session.finished?(.success("已恢复系统自动"))
        #expect(model.confirming && model.needsBackgroundReadings)
        model.receive(sample())
        #expect(model.authorizationActive && model.needsBackgroundReadings)
        session.completed?(.success(""))
        checkProtected()
        #expect(model.confirming && model.needsBackgroundReadings)
        model.receive(sample())
        #expect(!model.needsBackgroundReadings)
        #expect(model.readingInterval(visible: false, active: false) == nil)
    }

    @Test func trendsStayBoundedAndCanChangeRange() {
        let monitor = SystemMonitor()
        for second in 0...605 { monitor.receive(counters(second)) }
        #expect(monitor.history.count == 301 && monitor.visibleSamples.count == 61)
        monitor.range = .fiveMinutes
        #expect(monitor.visibleSamples.count == 301)
        #expect(monitor.visibleSamples.last?.date == monitor.latest?.date)
        #expect(MonitorTrend.ceiling(0) == 1000 && MonitorTrend.ceiling(14_000) == 20_000)
    }

    @Test func inspectionMatchesRealSamplesOnly() {
        let monitor = SystemMonitor()
        for i in 40...60 { monitor.receive(counters(i)) }
        let cursor = MonitorCursor()
        cursor.inspect(fraction: 0.75, samples: monitor.visibleSamples, range: .minute)
        #expect(cursor.sample?.date == date.addingTimeInterval(45))
        cursor.inspect(fraction: 0, samples: monitor.visibleSamples, range: .minute)
        #expect(cursor.sample == nil)
        cursor.togglePin(fraction: 0.75, samples: monitor.visibleSamples, range: .minute)
        cursor.inspect(fraction: 1, samples: monitor.visibleSamples, range: .minute)
        #expect(cursor.pinned && cursor.sample?.date == date.addingTimeInterval(45))
        cursor.togglePin(fraction: 1, samples: monitor.visibleSamples, range: .minute)
        #expect(!cursor.pinned && cursor.sample == nil)
        #expect(!monitor.stale(at: date.addingTimeInterval(64)))
        #expect(monitor.stale(at: date.addingTimeInterval(65)))
    }

    @Test func pageChangesKeepSessionAndCustomDraft() throws {
        _ = NSApplication.shared
        let session = TestSession()
        let model = WorkbenchModel { session }
        model.receive(sample())
        let navigation = ToolboxNavigation()
        let host = NSHostingView(rootView: ToolboxView(model: model, navigation: navigation, appearance: AppearancePreference()))
        host.frame.size = NSSize(width: 900, height: 740)
        func switchPages() {
            navigation.page = .launcher
            host.layoutSubtreeIfNeeded()
            navigation.page = .monitor
            host.layoutSubtreeIfNeeded()
            navigation.page = .fans
            host.layoutSubtreeIfNeeded()
        }
        navigation.page = .fans
        model.customExpanded = true
        model.editTarget("3000", for: 0)
        switchPages()
        #expect(model.customExpanded && model.targetInputs[0] == "3000" && session.messages.isEmpty)
        model.select(.light)
        session.ready?()
        session.confirm([2900, 2900])
        let deadline = try #require(model.deadline)
        switchPages()
        #expect(model.deadline == deadline && model.selectedMode == 1 && model.authorizationActive)
        #expect(!session.stopped && session.messages == ["manual 5 2900 2900"])
    }

    @Test func monitorFitsNativeWindows() throws {
        let monitor = SystemMonitor()
        try render(monitor, name: "loading", compact: true)
        for i in 0...60 { monitor.receive(counters(i)) }
        try render(monitor, name: "overview", compact: true)
        try render(monitor, name: "threshold", compact: false, size: NSSize(width: 740, height: 640))
        try render(monitor, name: "regular", compact: false, size: NSSize(width: 740, height: 720))
        try render(monitor, name: "wide", compact: false, size: NSSize(width: 1542, height: 846))
        monitor.range = .fiveMinutes
        try render(monitor, name: "overview", compact: false)
        monitor.receive(counters(61, missing: true))
        try render(monitor, name: "error", compact: true)
    }

    @Test func dialMatchesMeasurementsAndStopsWithoutMotion() throws {
        _ = NSApplication.shared
        let gauge = DialSweep.ArcView(frame: NSRect(x: 0, y: 0, width: 132, height: 132))
        func show(_ progress: Double, animate: Bool = true) {
            gauge.display(DialSweep(progress: progress, track: 103, stroke: 8, start: .teal,
                                    tint: MonitorInk.mint, animate: animate))
        }
        show(0)
        let gradient = try #require(gauge.layer?.sublayers?.first as? CAGradientLayer)
        let arc = try #require(gradient.mask as? CAShapeLayer)
        let marker = try #require(gauge.layer?.sublayers?.last)
        #expect(gradient.isHidden && marker.isHidden && arc.strokeEnd == 0)
        #expect(MonitorFormat.percent(0) == "0.0%" && MonitorFormat.percent(nil) == "—")
        show(0.25)
        #expect(!gradient.isHidden && !marker.isHidden && arc.strokeEnd == 0.25)
        show(0.8)
        #expect(arc.strokeEnd == 0.8 && arc.animation(forKey: "strokeEnd")?.duration == 0.38)
        #expect(marker.animation(forKey: "transform.rotation.z")?.duration == 0.38)
        show(0.8, animate: false)
        #expect(arc.animationKeys() == nil && marker.animationKeys() == nil)
        show(1, animate: false)
        #expect(arc.strokeEnd == 1 && arc.animationKeys() == nil)
        show(0.35)
        show(0)
        #expect(gradient.isHidden && marker.isHidden && arc.animationKeys() == nil)
    }

    @Test func storageHighlightsOnlyUsedSpaceAboveNinetyPercent() throws {
        #expect(!StorageScale.high(0.8999) && StorageScale.high(0.9))
        let scale = StorageScale(fraction: 0.945).frame(width: 800, height: 14)
            .environment(\.colorScheme, .dark)
        let image = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: scale).cgImage))
        func color(_ x: Int) throws -> NSColor {
            try #require(image.colorAt(x: x, y: 7)?.usingColorSpace(.sRGB))
        }
        let normal = try color(89 * 8 + 2)
        let warning = try color(94 * 8 + 1)
        let remaining = try color(94 * 8 + 5)
        #expect(normal.greenComponent > normal.redComponent)
        #expect(warning.redComponent > warning.greenComponent && warning.greenComponent > warning.blueComponent)
        #expect(remaining.alphaComponent < 0.5)
    }

    @Test func monitorMotionFollowsWindowExposure() async {
        final class TestWindow: NSWindow {
            var exposed = true {
                didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
            }
            override var occlusionState: NSWindow.OcclusionState { exposed ? [.visible] : [] }
        }
        _ = NSApplication.shared
        let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 80, height: 80),
                                styleMask: [.borderless], backing: .buffered, defer: false)
        let probe = MonitorMotion.Observer.Probe()
        let motion = MonitorMotion()
        probe.motion = motion
        func check(_ expected: Bool) async {
            await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
            #expect(motion.visible == expected)
        }
        window.contentView = probe
        await check(true)
        window.exposed = false
        await check(false)
        window.exposed = true
        await check(true)
        window.contentView = nil
        await check(false)
    }

    @Test func narrowWindowRendersFullUtilizationAndIdleNetwork() throws {
        let monitor = SystemMonitor()
        let port = NetworkPort(kind: .ethernet, name: "en123", index: 20)
        for n in 0...1 {
            let base = counters(59 + n)
            let memory = MemoryUsage(capacity: Capacity(used: 512 << 30, total: 512 << 30)!,
                                     compressed: 123 << 30, swap: 0,
                                     swapBytes: ByteCounts(input: UInt64(n) * 999_000_000, output: UInt64(n) * 88_900_000))
            let idle = NetworkCounter(bytes: ByteCounts(input: 0, output: 0), linkMbps: 10_000)
            monitor.receive(SystemCounters(date: base.date, instant: base.instant,
                cpu: CPUTicks(user: UInt32(n), system: 0, idle: 0, nice: 0), memory: memory,
                storage: base.storage, disks: base.disks, network: [port: idle],
                load: SystemLoad(minute: 100.23, pressure: .critical, thermal: .serious)))
        }
        #expect(monitor.latest?.cpu?.fraction == 1 && monitor.latest?.network?.output == 0)
        try render(monitor, name: "full", compact: true)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["WORKBENCH_LIVE_METRICS"] == "1"))
    func localReadOnlyCounters() async throws {
        let reader = SystemReader()
        let monitor = SystemMonitor()
        for index in 0...12 {
            if index != 0 { try await Task.sleep(for: .seconds(1)) }
            let snapshot = await reader.read()
            monitor.receive(snapshot)
            #expect(monitor.missingMetrics.isEmpty)
        }
        let sample = try #require(monitor.latest)
        let cpu = try #require(sample.cpu)
        let swapping = try #require(sample.swapRate)
        #expect(swapping.input >= 0 && swapping.output >= 0)
        #expect(sample.load.thermal != nil && sample.load.pressure != nil && sample.load.minute != nil)
        for metric in Vital.allCases {
            print(metric.rawValue, metric.format(metric.value(sample)), "峰值", metric.format(metric.peak(in: monitor.visibleSamples)?.value))
        }
        let memory = try #require(sample.memory)
        let disk = try #require(sample.disks)
        let network = try #require(sample.network)
        let port = try #require(monitor.ports.first)
        let connection = try #require(sample.connections?[port])
        #expect(connection.rate != nil)
        if let speed = connection.linkMbps { #expect(speed > 0 && speed.isFinite) }
        print("Active connection: \(port.kind.rawValue), link: \(MonitorFormat.linkSpeed(connection.linkMbps))")
        let storage = try #require(sample.storage)
        #expect((0...1).contains(cpu.fraction))
        #expect(memory.capacity.total == ProcessInfo.processInfo.physicalMemory)
        #expect(disk.input >= 0 && disk.output >= 0 && network.input >= 0 && network.output >= 0)
        print("CPU \(cpu.fraction); memory \(memory.capacity); storage \(storage); disks \(disk); network \(network)")
        try render(monitor, name: "live", compact: true)
        try render(monitor, name: "live", compact: false)
        if ProcessInfo.processInfo.environment["WORKBENCH_NAV_IMAGES"] == "1" {
            let fans = WorkbenchModel { TestSession() }
            fans.receive(try HardwareReading.read())
            let navigation = ToolboxNavigation(launcher: LauncherModel(load: { LauncherCatalog() }))
            let layout = ToolboxLayout(navigation: navigation) {
                SystemMonitorView(monitor: monitor, fans: fans)
            }.transaction { $0.disablesAnimations = true }
            let host = NSHostingView(rootView: layout)
            host.sizingOptions = []
            let size = NSSize(width: 1080, height: 740)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            window.setContentSize(size)
            for (name, style) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: style)
                for mode in [SidebarMode.expanded, .icons, .hidden] {
                    navigation.choose(mode)
                    host.layoutSubtreeIfNeeded()
                    #expect(navigation.sidebar == mode)
                    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    try png.write(to: URL(fileURLWithPath: ".build/box-080-\(name)-\(mode).png"))
                }
            }
        }
    }

    private func render(_ monitor: SystemMonitor, name: String, compact: Bool, size custom: NSSize? = nil) throws {
        _ = NSApplication.shared
        let size = custom ?? (compact ? NSSize(width: 640, height: 590) : NSSize(width: 900, height: 740))
        let view = SystemMonitorView(monitor: monitor, fans: WorkbenchModel())
            .environment(\.colorScheme, compact ? .dark : .light)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: compact ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(size)
        host.layoutSubtreeIfNeeded()
        func scroll(_ root: NSView) -> NSScrollView? {
            if let view = root as? NSScrollView { return view }
            return root.subviews.compactMap { scroll($0) }.first
        }
        let document = try #require(scroll(host)?.documentView)
        #expect(document.frame.width <= size.width)
        if name != "error" { #expect(document.frame.height <= size.height + 1) }
        if ProcessInfo.processInfo.environment["WORKBENCH_LAYOUT_IMAGES"] == "1" {
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try savePreview(png, named: "monitor-\(name)-\(Int(size.width)).png")
        }
    }
}
