import AppKit
import FanCore
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import FanWorkbench

@MainActor
struct WindowLayoutTests {
    @Test func backgroundKeepsColorNearInstruments() throws {
        for (width, height, scheme) in [(640, 590, ColorScheme.dark), (900, 740, .light), (900, 1080, .light)] {
            let artwork = WorkbenchBackground(compact: width == 640)
                .frame(width: CGFloat(width), height: CGFloat(height))
                .environment(\.colorScheme, scheme)
            let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: artwork).cgImage))
            func sample(_ x: Int, _ y: Int) throws -> NSColor {
                try #require(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
            }
            let left = try sample(10, 10)
            let right = try sample(width - 10, 10)
            let lower = try sample(10, 380)
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ||
                NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
                #expect(left == right && left == lower)
            } else {
                #expect(left.greenComponent - left.redComponent > 0.25)
                #expect(right.blueComponent - right.greenComponent > 0.2)
                #expect(lower.greenComponent - lower.redComponent < 0.15)
            }
        }
    }

    @Test func gaugeUsesZeroAndEachFansRealMaximum() {
        #expect(Tachometer.fraction(rpm: 0, maximum: 5777) == 0)
        #expect(Tachometer.fraction(rpm: 2500, maximum: 5000) == 0.5)
        #expect(Tachometer.fraction(rpm: 6000, maximum: 5777) == 1)
        #expect(Tachometer.fraction(rpm: 2500, maximum: nil) == nil)
        #expect(Tachometer.fraction(rpm: 2500, maximum: 0) == nil)
        #expect(Tachometer.fraction(rpm: .nan, maximum: 5777) == nil)
    }

    @Test func nativePresetControlRequiresSessionConfirmation() throws {
        _ = NSApplication.shared
        let session = TestSession()
        let model = WorkbenchModel { session }
        let reading = sample()
        model.receive(reading)
        let host = NSHostingView(rootView: ModeSwitch(model: model, reading: reading, compact: true)
            .environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 58),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        host.sizingOptions = []
        window.setContentSize(NSSize(width: 600, height: 58))
        func press(_ index: Int) throws {
            host.layoutSubtreeIfNeeded()
            let modes = buttons(in: host)
            let button = try #require(modes["mode-\(index)"])
            #expect(modes.count == 4)
            #expect(button.isAccessibilityEnabled?() == true)
            #expect(button.accessibilityPerformPress?() == true)
            host.layoutSubtreeIfNeeded()
            #expect(model.selectedMode == -1)
        }
        try press(1)
        #expect(model.phase == .authorizing)
        session.ready?()
        session.confirm([2900, 2900])
        #expect(model.selectedMode == 1)
        try press(3)
        #expect(session.messages.last == "preset 3")
        session.confirm([5100, 5100])
        #expect(model.selectedMode == 3)
        try press(0)
        #expect(session.messages.last == "stop")
    }

    @Test func modeRailOnlyLightsConfirmedSegments() async throws {
        _ = NSApplication.shared
        for (width, compact) in [(836, false), (600, true)] {
            let session = TestSession()
            let model = WorkbenchModel { session }
            let reading = sample()
            model.receive(reading)
            let size = NSSize(width: width + 32, height: compact ? 86 : 94)
            let host = NSHostingView(rootView: ModeSwitch(model: model, reading: reading, compact: compact)
                .padding(.horizontal, 16).frame(width: size.width, height: size.height)
                .background(WorkbenchBackground(compact: compact).frame(height: 740, alignment: .top).offset(y: -10))
                .environment(\.colorScheme, compact ? .dark : .light)
                .environment(\.accessibilityEnabled, true))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: compact ? .darkAqua : .aqua)
            window.contentView = host
            host.sizingOptions = []
            window.setContentSize(size)

            func check(_ name: String, selected: Int = -1, pending: Int? = nil) throws {
                host.layoutSubtreeIfNeeded()
                let modes = buttons(in: host)
                #expect(modes.count == 4 && model.selectedMode == selected)
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let scale = CGFloat(bitmap.pixelsWide) / size.width
                for index in 0..<4 {
                    let button = try #require(modes["mode-\(index)"])
                    let label = try #require(button.accessibilityLabel?())
                    #expect(label.contains("等待确认") == (index == pending))
                    if index == pending { #expect(button.isAccessibilityEnabled?() == false) }
                    // Sample above the text, away from the outside rim and graphic.
                    let x = (16 + CGFloat(width) * (CGFloat(index) + 0.5) / 4) * scale
                    let color = try #require(bitmap.colorAt(x: Int(x), y: Int(22 * scale))?.usingColorSpace(.sRGB))
                    let rgb = [color.redComponent, color.greenComponent, color.blueComponent]
                    let chroma = (rgb.max() ?? 0) - (rgb.min() ?? 0)
                    #expect((chroma > 0.20) == (index == selected), "\(name) / \(index): \(rgb)")
                }
                if ProcessInfo.processInfo.environment["WORKBENCH_LAYOUT_IMAGES"] == "1" {
                    let png = try #require(bitmap.representation(using: .png, properties: [:]))
                    try savePreview(png, named: "modes-\(width)-\(name).png")
                }
            }

            try check("auto", selected: 0)
            model.select(.light)
            try check("authorizing", pending: 1)
            session.ready?()
            try check("applying", pending: 1)
            session.confirm([2900, 2900])
            try check("light", selected: 1)
            model.select(.enhanced)
            session.confirm([2900, 2900])
            try check("late-reply", pending: 2)
            session.confirm([4000, 4000])
            try check("enhanced", selected: 2)
            model.select(.strong)
            session.confirm([5100, 5100], applied: [5777, 5777], hot: true)
            try check("boost")
            session.confirm([5100, 5100])
            try check("strong", selected: 3)
            model.select(.light)
            try check("switching", pending: 1)
            session.finished?(.failure(FanError("目标转速回读不符")))
            try check("failed")
            #expect(model.notice?.isError == true && model.confirming)
            model.receive(reading)
            try check("restored", selected: 0)
            model.readError = "读数中断"
            try check("error")
            if compact && ProcessInfo.processInfo.environment["WORKBENCH_MODE_GIF"] == "1" {
                model.receive(reading)
                try await recordModeSwitch(host, model: model, session: session)
            }
        }
    }

    // Export only on request. Sample SwiftUI's actual animation, not a simulated time line.
    private func recordModeSwitch(_ host: NSView, model: WorkbenchModel, session: TestSession) async throws {
        var frames: [(CGImage, Double)] = []
        func capture(delay: Double) throws {
            host.layoutSubtreeIfNeeded()
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            frames.append((try #require(bitmap.cgImage), delay))
        }
        func transition() async throws {
            let start = ContinuousClock.now
            for frame in 0...20 {
                try await Task.sleep(until: start.advanced(by: .milliseconds(40 * frame)), clock: .continuous)
                try capture(delay: frame == 20 ? 0.55 : 0.04)
            }
        }
        try await transition()
        for preset in CoolingPreset.allCases {
            model.select(preset)
            try capture(delay: 0.32)
            try await Task.sleep(for: .milliseconds(200))
            session.confirm(try #require(preset.targets(for: sample().fans)))
            #expect(model.selectedMode == Int(preset.rawValue))
            try await transition()
        }
        let url = URL(fileURLWithPath: ".build/modes-preview.gif")
        let gif = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString,
                                                              frames.count, nil))
        CGImageDestinationSetProperties(gif, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (image, delay) in frames {
            let properties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]]
            CGImageDestinationAddImage(gif, image, properties as CFDictionary)
        }
        #expect(CGImageDestinationFinalize(gif))
    }

    // Exercise the shipped SwiftUI view with an isolated session, never the system fan controller.
    @Test func workbenchFitsNativeWindow() throws {
        _ = NSApplication.shared
        for (width, height, dark) in [(640, 590, true), (900, 740, false)] {
            let session = TestSession()
            let model = WorkbenchModel { session }
            let now = Date()
            for seconds in (1...60).reversed() {
                let speed = Double(1600 + 25 * (60 - seconds))
                model.receive(sample([speed, speed + 200]), at: now.addingTimeInterval(-Double(seconds)))
            }
            let reading = sample([3101, 3300], temperature: 102)
            model.receive(reading, at: now)
            let size = NSSize(width: width, height: height)
            let inset: CGFloat = width == 640 ? 20 : 32
            let panel = NSHostingView(rootView: ControlPanel(model: model, reading: reading, compact: width == 640)
                .environment(\.accessibilityEnabled, true))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            panel.sizingOptions = []
            window.contentView = panel
            window.setContentSize(NSSize(width: size.width - 2 * inset, height: 240))
            panel.layoutSubtreeIfNeeded()
            try verifyButtons(in: panel, window: window)
            // A confirmed boost has no selected segment. Capture it without a compositor-only glass layer.
            model.select(.enhanced)
            session.ready?()
            session.confirm([4000, 4000], applied: [5777, 5777], hot: true)
            #expect(model.thermalBoost && model.selectedMode == -1)
            let host = NSHostingView(rootView: WorkbenchView(model: model)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.accessibilityEnabled, true)
                .environment(\.colorScheme, dark ? .dark : .light))
            host.sizingOptions = []
            window.contentView = host
            window.setContentSize(size)
            host.layoutSubtreeIfNeeded()
            #expect(host.bounds.size == size)
            let scroll = try #require(findScrollView(in: host))
            let document = try #require(scroll.documentView)
            #expect(document.frame.width <= size.width && document.frame.height <= size.height + 1)
            if ProcessInfo.processInfo.environment["WORKBENCH_LAYOUT_IMAGES"] == "1" {
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let image = try #require(bitmap.representation(using: .png, properties: [:]))
                try savePreview(image, named: "test-layout-\(width).png")
            }
            model.readError = String(repeating: "风扇没有回报请求的手动模式和目标转速。", count: 20)
            host.layoutSubtreeIfNeeded()
            #expect(document.frame.width <= size.width && !model.canSelect(.strong))
        }
    }

    private func verifyButtons(in panel: NSView, window: NSWindow) throws {
        let modes = buttons(in: panel)
        #expect(modes.count == 4)
        let bounds = window.convertToScreen(panel.convert(panel.bounds, to: nil))
        var end = bounds.minX
        for i in 0..<4 {
            let button = try #require(modes["mode-\(i)"])
            let frame = try #require(button.accessibilityFrame?())
            #expect(button.isAccessibilityEnabled?() == (i != 1))
            #expect(bounds.contains(frame) && frame.minX >= end)
            #expect(frame.width >= (bounds.width - 16) / 4 && frame.height >= 50)
            let label = try #require(button.accessibilityLabel?())
            for part in label.components(separatedBy: "，") {
                let textSize = (part as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13)])
                #expect(textSize.width + 46 <= frame.width)
            }
            end = frame.maxX
        }
    }

    private func findScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        return view.subviews.compactMap { findScrollView(in: $0) }.first
    }

    private func buttons(in root: AnyObject) -> [String: AnyObject] {
        var result: [String: AnyObject] = [:]
        if let id = root.accessibilityIdentifier?(), id.hasPrefix("mode-"), root.accessibilityRole?() == .button {
            result[id] = root
        } else {
            let children: [Any] = root.accessibilityChildren?() ?? []
            for child in children { result.merge(buttons(in: child as AnyObject)) { first, _ in first } }
        }
        return result
    }
}
