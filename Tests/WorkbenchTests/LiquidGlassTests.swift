import AppKit
import FangxiaAppearance
import SwiftUI
import Testing
@testable import FanWorkbench

// Keep screenshots from each run together without replacing earlier visual baselines.
private let previewDirectory = URL(fileURLWithPath: ".build/ui-previews", isDirectory: true)
    .appendingPathComponent(UUID().uuidString, isDirectory: true)

func savePreview(_ image: Data, named name: String) throws {
    if !FileManager.default.fileExists(atPath: previewDirectory.path) {
        try FileManager.default.createDirectory(at: previewDirectory, withIntermediateDirectories: true)
        print("UI previews: \(previewDirectory.path)")
    }
    try image.write(to: previewDirectory.appendingPathComponent(name), options: .withoutOverwriting)
}

struct LiquidGlassTests {
    @Test func springAndLensSettle() {
        for spring in [LiquidSpring.press, .hoverX, .hoverY, .slide, .budOut, .budIn] {
            #expect(spring.response(at: 0) == 0)
            #expect(abs(spring.response(at: 3) - 1) < 0.00001)
        }
        #expect(LiquidSpring.press.response(at: 0.24) > 1)
        #expect(LiquidSpring.budIn.response(at: 0.24) < 1)
        #expect(LiquidLens.swell(0) == CGSize(width: 1, height: 1))
        #expect(LiquidLens.swell(1) == CGSize(width: 1.12, height: 1.35))
    }

    @MainActor @Test func durationButtonsStayAligned() throws {
        _ = NSApplication.shared
        let timer = FocusTimer()
        let host = NSHostingView(rootView: GlassTabs(title: "运行时长", options: [5, 15, 30],
            selection: Binding(get: { timer.duration }, set: { timer.configure(.focus, minutes: $0) }),
            label: { "\($0) 分钟" }).frame(width: 224).environment(\.accessibilityEnabled, true))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 224, height: 34),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        func buttons(_ element: AnyObject) -> [AnyObject] {
            if element.accessibilityRole?() == .button { return [element] }
            return (element.accessibilityChildren?() ?? []).flatMap { buttons($0 as AnyObject) }
        }
        let controls = buttons(host)
        try #require(controls.count == 3)
        for (button, minutes) in zip(controls, [5, 15, 30]) {
            let frame = try #require(button.accessibilityFrame?())
            #expect(abs(frame.width - (224 - 6) / 3.0) < 1)
            try #require(button.accessibilityPerformPress?() == true)
            #expect(timer.duration == minutes)
        }
    }
}
