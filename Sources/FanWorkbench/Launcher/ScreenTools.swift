import AppKit
import Combine
import SwiftUI

enum ScreenLock {
    // The system login framework is private and may be absent. Never substitute sleep or a black overlay.
    @MainActor static func request() -> Bool {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) else {
            return false
        }
        defer { dlclose(handle) }
        guard let symbol = dlsym(handle, "SACLockScreenImmediate") else { return false }
        let lock = unsafeBitCast(symbol, to: (@convention(c) () -> Int32).self)
        return lock() == 0
    }
}

@MainActor
final class CleaningSession: ObservableObject {
    @Published private(set) var seconds = 0
    private var deadline: ContinuousClock.Instant?
    private var windows: [NSWindow] = []
    private var subscriptions = Set<AnyCancellable>()

    func start() -> Bool {
        guard NSApp.isActive, windows.isEmpty, !NSScreen.screens.isEmpty else { return false }
        windows = NSScreen.screens.map { screen in
            let window = CleaningWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.backgroundColor = .black
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            window.hidesOnDeactivate = true
            window.contentView = NSHostingView(rootView: CleaningOverlay(session: self))
            window.exit = { [weak self] in self?.end() }
            return window
        }
        beginCountdown(now: .now)
        for window in windows { window.orderFront(nil) }
        windows.first?.makeKeyAndOrderFront(nil)
        for name in [NSApplication.didResignActiveNotification, NSApplication.didChangeScreenParametersNotification] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in self?.end() }.store(in: &subscriptions)
        }
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.end() }.store(in: &subscriptions)
        Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.tick(now: .now) }.store(in: &subscriptions)
        return true
    }

    func beginCountdown(now: ContinuousClock.Instant) {
        seconds = 60
        deadline = now.advanced(by: .seconds(seconds))
    }

    func tick(now: ContinuousClock.Instant) {
        guard let deadline else { return }
        if deadline <= now { end(); return }
        let delta = now.duration(to: deadline).components
        let left = Int(delta.seconds) + (delta.attoseconds > 0 ? 1 : 0)
        if seconds != left { seconds = left }
    }

    func end() {
        subscriptions.removeAll()
        deadline = nil
        seconds = 0
        for window in windows { window.close() }
        windows.removeAll()
    }
}

private final class CleaningWindow: NSWindow {
    var exit: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { exit?() }
    }
    override func cancelOperation(_ sender: Any?) { exit?() }
}

private struct CleaningOverlay: View {
    @ObservedObject var session: CleaningSession

    var body: some View {
        VStack {
            Spacer()
            HStack(spacing: 16) {
                Text("\(session.seconds) 秒").monospacedDigit()
                Button("退出清洁") { session.end() }.keyboardShortcut(.cancelAction).help("退出清洁（Esc）")
            }
            .foregroundStyle(.secondary).padding(.bottom, 32)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black).environment(\.colorScheme, .dark)
    }
}
