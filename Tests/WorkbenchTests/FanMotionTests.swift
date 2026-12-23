import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import FanWorkbench

// Exercise the real layer in an offscreen window without changing desktop focus.
@MainActor
private final class MotionWindow: NSWindow {
    var exposed = true {
        didSet { NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: self) }
    }
    override var occlusionState: NSWindow.OcclusionState { exposed ? [.visible] : [] }
}

@MainActor
struct FanMotionTests {
    @Test func rotationFollowsMeasuredSpeedOnly() {
        func rate(_ value: Double?) -> Double {
            RotorMotion.rate(fraction: value, fresh: true, reduced: false)
        }
        #expect(rate(nil) == 0 && rate(0) == 0 && rate(-1) == 0)
        #expect(rate(.nan) == 0 && rate(.infinity) == 0)
        #expect(rate(0.1) > 0 && rate(0.1) < rate(0.9))
        #expect(rate(1.5) == rate(1))
        #expect(RotorMotion.rate(fraction: 0.9, fresh: false, reduced: false) == 0)
        #expect(RotorMotion.rate(fraction: 0.9, fresh: true, reduced: true) == 0)
    }

    @Test func samplingAndStoppingPreserveBladeAngle() {
        var motion = RotorMotion()
        motion.setRate(0.5, at: 10)
        #expect(motion.turns(at: 12.5) == 0.25)
        motion.setRate(1.5, at: 12.5)
        #expect(motion.turns(at: 12.5) == 0.25)
        #expect(motion.turns(at: 12.75) == 0.625)
        motion.setRate(0, at: 12.75)
        #expect(motion.turns(at: 1000) == 0.625)
        motion.setRate(1, at: 1000)
        #expect(motion.turns(at: 1000.25) == 0.875)
    }

    @Test func nativeLayerPausesWhenHiddenAndStopsOnZero() throws {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 28, height: 28)
        let window = MotionWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
        let rotor = RotorView(frame: bounds)
        rotor.configure(rate: 0.5, tint: .systemBlue)
        let blades = try #require(rotor.layer?.sublayers?.first)
        #expect(blades.contents != nil && blades.animation(forKey: "spin") == nil)
        window.contentView = rotor
        let initial = try #require(blades.animation(forKey: "spin") as? CABasicAnimation)
        #expect(initial.duration == 2 && initial.keyPath == "transform.rotation.z")
        rotor.configure(rate: 1, tint: .systemBlue)
        #expect(blades.animation(forKey: "spin")?.duration == 1)
        window.exposed = false
        #expect(blades.animation(forKey: "spin") == nil)
        window.exposed = true
        #expect(blades.animation(forKey: "spin") != nil)
        rotor.configure(rate: 0, tint: .systemBlue)
        #expect(blades.animation(forKey: "spin") == nil)
        rotor.configure(rate: 1, tint: .systemBlue)
        window.contentView = nil
        #expect(blades.animation(forKey: "spin") == nil)
    }

    @Test func liveDialsStopOnReadErrorAndRestartOnlyOnFreshData() throws {
        _ = NSApplication.shared
        let model = WorkbenchModel { TestSession() }
        let reading = sample([2700, 0])
        model.receive(reading)
        let host = NSHostingView(rootView: FanReadings(model: model, reading: reading, compact: true))
        let window = MotionWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 200),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        func rotors(_ view: NSView) -> [RotorView] {
            if let rotor = view as? RotorView { return [rotor] }
            return view.subviews.flatMap { rotors($0) }
        }
        func running() -> Int {
            host.layoutSubtreeIfNeeded()
            let views = rotors(host)
            #expect(views.count == 2)
            return views.filter { $0.layer?.sublayers?.first?.animation(forKey: "spin") != nil }.count
        }
        let expected = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 1
        #expect(running() == expected)
        model.readError = "测试中断"
        #expect(running() == 0)
        model.receive(reading, at: Date().addingTimeInterval(-6))
        #expect(running() == 0)
        model.receive(reading)
        #expect(running() == expected)
    }
}
