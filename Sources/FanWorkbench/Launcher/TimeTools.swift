import AppKit
import Combine

@MainActor
final class MonthSelection: ObservableObject {
    let calendar = Calendar(identifier: .gregorian)
    @Published private(set) var date: Date
    @Published private(set) var today: Date
    private(set) var cells: [CalendarDay] = []
    private var followsToday: Bool

    init(now: Date = .now) {
        let start = calendar.startOfDay(for: now)
        date = start
        today = start
        followsToday = true
        rebuildMonth()
    }

    func select(_ day: Date) {
        let start = calendar.startOfDay(for: day)
        followsToday = calendar.isDateInToday(start)
        guard start != date, calendar.component(.era, from: start) == 1,
              (1...9999).contains(calendar.component(.year, from: start)) else { return }
        let changed = !calendar.isDate(start, equalTo: date, toGranularity: .month)
        date = start
        if changed { rebuildMonth() }
    }

    func updateToday() {
        let now = calendar.startOfDay(for: .now)
        if today != now { today = now }
        if followsToday && date != now { select(now) }
    }

    func shift(_ months: Int) {
        guard let day = calendar.date(byAdding: .month, value: months, to: date),
              (1...9999).contains(calendar.component(.year, from: day)), calendar.component(.era, from: day) == 1 else { return }
        select(day)
    }

    // Monday-first, six full weeks. Keeping the grid stable prevents the controls moving between months.
    private func rebuildMonth() {
        guard let start = calendar.dateInterval(of: .month, for: date)?.start else { cells = []; return }
        let offset = (calendar.component(.weekday, from: start) + 5) % 7
        cells = (0..<42).compactMap { calendar.date(byAdding: .day, value: $0 - offset, to: start) }
            .map { CalendarDay(date: $0, calendar: calendar) }
    }

    var days: [Date] { cells.map(\.id) }
    var selected: CalendarDay? { cells.first { $0.id == date } }
    var lunar: String { selected?.lunar ?? "" }
}

@MainActor
final class FocusTimer: ObservableObject {
    enum Kind: String, CaseIterable { case focus = "专注", rest = "休息" }
    enum Status { case ready, running, paused, done }
    @Published private(set) var status: Status = .ready
    @Published private(set) var kind: Kind = .focus
    @Published private(set) var seconds = 25 * 60
    @Published private(set) var completed = 0
    private var minutes: [Kind: Int] = [.focus: 25, .rest: 5]
    private var deadline: ContinuousClock.Instant?
    private var remaining: Duration = .seconds(25 * 60)
    private var ticker: Task<Void, Never>?
    private let onFinish: @MainActor () -> Void

    init(onFinish: @escaping @MainActor () -> Void = { NSSound(named: "Glass")?.play() }) {
        self.onFinish = onFinish
    }

    var duration: Int { minutes[kind, default: 25] }
    var editable: Bool { status == .ready || status == .done }
    var clock: String { String(format: "%02d:%02d", seconds / 60, seconds % 60) }

    func configure(_ kind: Kind, minutes value: Int? = nil) {
        guard editable else { return }
        if let value { minutes[kind] = min(90, max(1, value)) }
        self.kind = kind
        reset()
    }

    func reset() {
        stopTicking()
        seconds = duration * 60
        remaining = .seconds(seconds)
        status = .ready
    }

    func start(now: ContinuousClock.Instant = .now) {
        guard status != .running else { return }
        if status == .done { configure(kind == .focus ? .rest : .focus) }
        deadline = now.advanced(by: remaining)
        status = .running
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self else { return }
                self.tick(now: .now)
            }
        }
    }

    func pause(now: ContinuousClock.Instant = .now) {
        guard let deadline else { return }
        tick(now: now)
        guard status == .running else { return }
        remaining = now.duration(to: deadline)
        stopTicking()
        status = .paused
    }

    func tick(now: ContinuousClock.Instant) {
        guard let deadline else { return }
        let delta = now.duration(to: deadline).components
        let left = max(0, Int(delta.seconds) + (delta.attoseconds > 0 ? 1 : 0))
        if left != seconds { seconds = left }
        if now >= deadline {
            stopTicking()
            status = .done
            if kind == .focus { completed += 1 }
            onFinish()
        }
    }

    private func stopTicking() {
        ticker?.cancel()
        ticker = nil
        deadline = nil
    }
}
