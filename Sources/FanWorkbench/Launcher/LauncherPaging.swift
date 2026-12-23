import SwiftUI

// Times are supplied by the input device, not by the rate at which SwiftUI redraws.
struct SwipeSpeed {
    private var sample: (distance: CGFloat, time: TimeInterval)?
    private var speed: CGFloat = 0

    mutating func record(_ distance: CGFloat, at time: TimeInterval) {
        guard let sample else { self.sample = (distance, time); return }
        let dt = time - sample.time
        guard dt > 0, distance != sample.distance else { return }
        let instant = (distance - sample.distance) / max(dt, 1.0 / 240)
        // Don't let the outward part of a swipe overpower a deliberate reversal.
        let mix = speed * instant <= 0 ? 1 : 1 - exp(-dt / 0.032)
        speed = dt > 0.12 ? 0 : speed + (instant - speed) * mix
        self.sample = (distance, time)
    }

    func at(_ time: TimeInterval) -> CGFloat {
        guard let sample else { return 0 }
        let decay = min(1, max(0, (time - sample.time - 0.025) / 0.085))
        return speed * (1 - decay)
    }
}

// A single coordinate in page units lets the next gesture pick up an unfinished glide.
struct PageGlide: Equatable {
    let from: CGFloat
    let to: CGFloat
    let start: TimeInterval
    let duration: TimeInterval
    private let x1, y1: CGFloat
    private let x2: CGFloat = 0.44

    init(from: CGFloat, to: CGFloat, velocity: CGFloat, start: TimeInterval) {
        self.from = from
        self.to = to
        self.start = start
        let distance = to - from
        let forward = velocity * distance > 0 ? velocity : 0
        duration = 0.19 + 0.29 * sqrt(min(1, abs(distance))) - min(0.09, abs(forward) * 0.018)
        // Keep the release slope, even on a fast flick near the landing. Shorten
        // the first handle rather than letting its height cause an overshoot.
        let slope = distance == 0 ? 0 : forward * duration / distance
        x1 = min(0.30, max(0.08, 1 / max(1, slope)))
        y1 = min(1, x1 * slope)
    }

    var animation: Animation { .timingCurve(x1, y1, x2, 1, duration: duration) }

    private func cubic(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let u = 1 - t
        return t * (3 * u * (u * a + t * b) + t * t)
    }

    private func derivative(_ t: CGFloat, _ a: CGFloat, _ b: CGFloat) -> CGFloat {
        let u = 1 - t
        return 3 * (u * u * a + 2 * u * t * (b - a) + t * t * (1 - b))
    }

    // Only on re-touch or retarget. SwiftUI draws the frames; invert its time
    // curve here so a new gesture takes over at the same position and speed.
    private func parameter(at time: TimeInterval) -> CGFloat {
        let fraction = (time - start) / duration
        guard fraction > 0 else { return 0 }
        guard fraction < 1 else { return 1 }
        var t = fraction
        for _ in 0..<6 {
            let error = cubic(t, x1, x2) - fraction
            if abs(error) < 1e-10 { break }
            t -= error / derivative(t, x1, x2)
        }
        return t
    }

    func position(at time: TimeInterval) -> CGFloat {
        from + (to - from) * cubic(parameter(at: time), y1, 1)
    }

    func speed(at time: TimeInterval) -> CGFloat {
        let t = parameter(at: time)
        return (to - from) * derivative(t, y1, 1) / (duration * derivative(t, x1, x2))
    }

    static func step(distance: CGFloat, speed: CGFloat, width: CGFloat) -> Int {
        guard width > 0, abs(distance) >= 12 else { return 0 }
        let projected = distance + speed * 0.15
        guard projected * distance > 0, abs(projected) >= width * 0.18 else { return 0 }
        return distance < 0 ? 1 : -1
    }

    static func track(origin: CGFloat, distance: CGFloat, width: CGFloat, page: Int, count: Int) -> CGFloat {
        guard width > 0, count > 1 else { return CGFloat(page) }
        let last = CGFloat(count - 1)
        let bound = min(last, max(0, origin))
        // Undo resistance before adding movement so a second touch at the edge stays continuous.
        let extra = origin - bound
        let raw = bound + extra / max(0.01, 0.5 * (1 - abs(extra) / 0.12)) - distance / width
        let clamped = min(last, max(0, raw))
        let pull = (raw - clamped) * 0.5
        let position = clamped + pull / (1 + abs(pull) / 0.12)
        // A long drag may travel one page. Ease the last part into that limit
        // instead of hitting it at full finger speed. A re-touch starts 1:1.
        let direction: CGFloat = position < origin ? -1 : 1
        let limit = CGFloat(page) + direction
        guard (0...last).contains(limit) else { return position }
        let available = max(0, (limit - origin) * direction)
        let ramp = min(0.12, available / 2)
        // Arriving at the first/last page is still a one-page movement. Apply
        // rubber-banding only when pulling outwards *from* a catalog edge.
        let remaining = (limit - raw) * direction
        if remaining >= ramp { return position }
        guard ramp > 0 else { return origin }
        let t = max(0, (ramp + remaining) / (2 * ramp))
        return limit - direction * ramp * t * t
    }
}

// Keep the one or two pages actually on screen in place. A distant destination
// occupies the next free slot, not a strip of every intervening application.
struct PageLane: Equatable {
    private(set) var shift = 0
    private var retained: [Int: Int] = [:] // visible slot -> catalog page

    func slot(for page: Int) -> Int {
        retained.first { $0.value == page }?.key ?? page - shift
    }

    func page(at slot: Int) -> Int { retained[slot] ?? slot + shift }

    func progress(at position: CGFloat) -> CGFloat {
        let left = Int(floor(position))
        let fraction = position - CGFloat(left)
        return CGFloat(page(at: left)) * (1 - fraction) + CGFloat(page(at: left + 1)) * fraction
    }

    func pages(around page: Int, count: Int) -> [Int] {
        guard (0..<count).contains(page) else { return [] }
        let neighbours = (max(0, page - 1)...min(count - 1, page + 1)).filter { index in
            self.page(at: slot(for: index)) == index
        }
        return Set(neighbours).union(retained.values.filter { (0..<count).contains($0) }).sorted()
    }

    func moving(from position: CGFloat, to target: Int, forward: Bool, count: Int) -> PageLane {
        let left = Int(floor(position)), right = Int(ceil(position))
        var next = PageLane()
        for slot in left...right {
            let index = page(at: slot)
            if (0..<count).contains(index) { next.retained[slot] = index }
        }
        let landing = next.retained.first { $0.value == target }?.key ?? (forward ? right + 1 : left - 1)
        next.shift = target - landing
        next.retained = next.retained.filter { $0.key + next.shift != $0.value || abs($0.key - landing) > 1 }
        return next
    }
}

struct PageScroll {
    enum Change: Equatable { case stay, track(CGFloat), release(CGFloat, speed: CGFloat), cancel, step(Int) }
    private var speed = SwipeSpeed()
    private var horizontal: Bool?
    private var accumulated = CGSize.zero
    private var lastStep: (direction: Int, time: TimeInterval)?
    private var lastSample: TimeInterval = -.infinity

    mutating func receive(x: CGFloat, y: CGFloat, precise: Bool, phase: NSEvent.Phase,
                          momentum: NSEvent.Phase, time: TimeInterval) -> Change {
        guard momentum.isEmpty else { return .stay }
        if phase.contains(.cancelled) {
            self = Self()
            return .cancel
        }
        if phase.contains(.mayBegin) { return .stay }
        if phase.contains(.began) { self = Self() }
        if phase.isEmpty && time - lastSample > 0.18 { self = Self() }
        lastSample = time
        accumulated.width += x
        accumulated.height += y
        let dominantX = abs(accumulated.width) > abs(accumulated.height)
        if horizontal == nil && max(abs(accumulated.width), abs(accumulated.height)) >= 6 { horizontal = dominantX }
        let distance = (horizontal ?? dominantX) ? accumulated.width : accumulated.height
        if phase.isEmpty {
            // A notched wheel has no begin/end pair. Group bursts, but allow immediate reversal.
            guard distance != 0, !precise || abs(distance) >= 24 else { return .stay }
            let step = distance < 0 ? 1 : -1
            accumulated = .zero
            horizontal = nil
            if let lastStep, lastStep.direction == step, time - lastStep.time < 0.16 { return .stay }
            lastStep = (step, time)
            return .step(step)
        }
        speed.record(horizontal == nil ? 0 : distance, at: time)
        if phase.contains(.ended) {
            let velocity = speed.at(time)
            self = Self()
            return .release(distance, speed: velocity)
        }
        return horizontal == nil ? .stay : .track(distance)
    }
}

// SwiftUI buttons must retain ordinary hit testing. Only intercept scroll-wheel events over this grid.
struct LauncherScrollInput: NSViewRepresentable {
    var onChange: (PageScroll.Change) -> Void

    func makeNSView(context: Context) -> Region { Region() }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Region, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }
    func updateNSView(_ view: Region, context: Context) { view.onChange = onChange }
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.stop() }

    final class Region: NSView {
        var onChange: ((PageScroll.Change) -> Void)?
        private var input = PageScroll()
        private var monitor: Any?
        private var tracking = false

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      !self.isHiddenOrHasHiddenAncestor, window.attachedSheet == nil else { return event }
                let handled = self.scroll(at: self.convert(event.locationInWindow, from: nil),
                                          x: event.scrollingDeltaX, y: event.scrollingDeltaY,
                                          precise: event.hasPreciseScrollingDeltas, phase: event.phase,
                                          momentum: event.momentumPhase, time: event.timestamp)
                return handled ? nil : event
            }
        }

        func scroll(at point: CGPoint, x: CGFloat, y: CGFloat, precise: Bool, phase: NSEvent.Phase,
                    momentum: NSEvent.Phase, time: TimeInterval) -> Bool {
            let inside = bounds.contains(point) && visibleRect.contains(point)
            if phase.contains(.began) { tracking = inside }
            guard inside || tracking else { return false }
            let change = input.receive(x: x, y: y, precise: precise, phase: phase, momentum: momentum, time: time)
            if phase.contains(.ended) || phase.contains(.cancelled) { tracking = false }
            if change != .stay { onChange?(change) }
            return true
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            tracking = false
            input = PageScroll()
        }
    }
}
