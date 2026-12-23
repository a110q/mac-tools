import Combine
import Foundation

struct CPUTicks: Sendable {
    let user, system, idle, nice: UInt32

    func usage(since old: Self) -> CPUUsage? {
        // A wrap or reset invalidates this interval, not the next sample.
        guard user >= old.user, system >= old.system, idle >= old.idle, nice >= old.nice else { return nil }
        let apps = Double(user - old.user) + Double(nice - old.nice)
        let kernel = Double(system - old.system)
        let total = apps + kernel + Double(idle - old.idle)
        guard total > 0 else { return nil }
        return CPUUsage(user: apps / total, system: kernel / total)
    }
}

struct CPUUsage: Sendable {
    let user, system: Double
    var fraction: Double { min(1, user + system) }
}

struct Capacity: Sendable {
    let used, total: UInt64
    var fraction: Double { Double(used) / Double(total) }

    init?(used: UInt64, total: UInt64) {
        guard total > 0, used <= total else { return nil }
        self.used = used
        self.total = total
    }
}

struct MemoryUsage: Sendable {
    let capacity: Capacity
    let compressed: UInt64
    let swap: UInt64?
    var swapBytes: ByteCounts?
}

enum MemoryPressure: Int32, Sendable {
    case normal = 1, warning = 2, critical = 4
}

struct SystemLoad: Sendable {
    var minute: Double?
    var pressure: MemoryPressure?
    var thermal: ProcessInfo.ThermalState?
}

struct ByteCounts: Sendable {
    let input, output: UInt64
    typealias ByDevice = [UInt64: ByteCounts]
}

struct NetworkPort: Hashable, Sendable {
    enum Kind: String, Sendable { case wifi = "Wi-Fi", ethernet = "以太网" }
    let kind: Kind
    let name: String
    let index: UInt16
    var title: String { "\(kind.rawValue) · \(name)" }
}

struct NetworkCounter: Sendable {
    let bytes: ByteCounts
    let linkMbps: Double?
    typealias ByPort = [NetworkPort: NetworkCounter]
}

struct TransferRate: Sendable {
    let input, output: Double

    init?(current: ByteCounts?, previous: ByteCounts?, seconds: Double) {
        guard seconds.isFinite, seconds > 0, let current, let previous,
              current.input >= previous.input, current.output >= previous.output else { return nil }
        input = Double(current.input - previous.input) / seconds
        output = Double(current.output - previous.output) / seconds
    }

    init?<Key>(current: [Key: ByteCounts]?, previous: [Key: ByteCounts]?, seconds: Double) {
        guard seconds.isFinite, seconds > 0, let current, let previous,
              !current.isEmpty, current.keys == previous.keys else { return nil }
        var incoming = 0.0, outgoing = 0.0
        for (id, counts) in current {
            guard let old = previous[id], counts.input >= old.input, counts.output >= old.output else { return nil }
            incoming += Double(counts.input - old.input)
            outgoing += Double(counts.output - old.output)
        }
        input = incoming / seconds
        output = outgoing / seconds
    }
}

struct NetworkActivity: Sendable {
    let linkMbps: Double?
    let rate: TransferRate?
}

struct SystemCounters: Sendable {
    let date: Date
    let instant: ContinuousClock.Instant
    let cpu: CPUTicks?
    let memory: MemoryUsage?
    let storage: Capacity?
    let disks: ByteCounts.ByDevice?
    // Empty means disconnected. A failed read must not look like a disconnect.
    let network: NetworkCounter.ByPort?
    var load = SystemLoad()
}

struct SystemSample: Sendable {
    let date: Date
    let startsSegment: Bool
    let cpu: CPUUsage?
    let memory: MemoryUsage?
    let storage: Capacity?
    let disks, network: TransferRate?
    let connections: [NetworkPort: NetworkActivity]?
    let load: SystemLoad
    let swapRate: TransferRate?

    func networkRate(on port: NetworkPort?) -> TransferRate? {
        guard let port else { return network }
        return connections?[port]?.rate
    }
}

@MainActor
final class MonitorCursor: ObservableObject {
    @Published private(set) var sample: SystemSample?
    @Published private(set) var pinned = false

    func inspect(fraction: Double, samples: ArraySlice<SystemSample>, range: MonitorRange) {
        guard !pinned else { return }
        guard let end = samples.last?.date else { clear(); return }
        let target = end.addingTimeInterval((min(1, max(0, fraction)) - 1) * Double(range.rawValue))
        let nearest = samples.min { abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target)) }
        guard let nearest, abs(nearest.date.timeIntervalSince(target)) <= 1 else { clear(); return }
        if nearest.date != sample?.date { sample = nearest }
    }

    func togglePin(fraction: Double, samples: ArraySlice<SystemSample>, range: MonitorRange) {
        if pinned { clear(); return }
        inspect(fraction: fraction, samples: samples, range: range)
        pinned = sample != nil
    }

    func clear() {
        if pinned { pinned = false }
        if sample != nil { sample = nil }
    }
}

enum MonitorRange: Int, CaseIterable {
    case minute = 60, fiveMinutes = 300
    var title: String { self == .minute ? "60 秒" : "5 分钟" }
}

enum MonitorActivity {
    case paused, background, foreground

    init(page: ToolboxPage, visible: Bool, active: Bool) {
        guard visible, page == .monitor else { self = .paused; return }
        self = active ? .foreground : .background
    }

    var interval: Duration? {
        switch self {
        case .paused: nil
        case .background: .seconds(2)
        case .foreground: .seconds(1)
        }
    }
}

@MainActor
final class SystemMonitor: ObservableObject {
    @Published private(set) var history: [SystemSample] = []
    @Published var range = MonitorRange.minute
    @Published var selectedPort: NetworkPort?
    private var previous: SystemCounters?
    private let reader = SystemReader()
    private var interrupted = false
    var latest: SystemSample? { history.last }
    var ports: [NetworkPort] { latest?.connections?.keys.sorted { $0.index < $1.index } ?? [] }
    var displayPort: NetworkPort? { ports.count == 1 ? ports.first : selectedPort }

    func stale(at now: Date) -> Bool {
        guard let latest else { return false }
        return !(0..<5).contains(now.timeIntervalSince(latest.date))
    }

    // A stalled reader cannot publish the next sample. Don't rely on fan updates to repaint the warning.
    func notifyOnExpiry() async {
        guard let date = latest?.date, !stale(at: .now) else { return }
        do { try await Task.sleep(for: .seconds(max(0, 5 + date.timeIntervalSinceNow))) }
        catch { return }
        guard !Task.isCancelled, latest?.date == date, stale(at: .now) else { return }
        objectWillChange.send()
    }

    var visibleSamples: ArraySlice<SystemSample> {
        guard let latest else { return [] }
        let start = latest.date.addingTimeInterval(-Double(range.rawValue))
        return history.drop { $0.date < start }
    }

    func monitor(_ activity: MonitorActivity) async {
        guard !Task.isCancelled else { return }
        guard let interval = activity.interval else {
            interrupted = true
            return
        }
        while !Task.isCancelled {
            // A focus change changes cadence, not the rate baseline. A hidden window resumes immediately.
            if !interrupted, let previous {
                do { try await Task.sleep(until: previous.instant + interval, clock: .continuous) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            let counters = await reader.read()
            guard !Task.isCancelled else { return }
            receive(counters)
        }
    }

    func receive(_ counters: SystemCounters) {
        let duration = previous?.instant.duration(to: counters.instant).components
        let seconds = Double(duration?.seconds ?? 0) + Double(duration?.attoseconds ?? 0) / 1e18
        let wall = counters.date.timeIntervalSince(previous?.date ?? counters.date)
        // Never spread sleep, clock changes or stalled reads across the next second.
        if seconds <= 0 || seconds >= 5 || wall <= 0 || wall >= 5 || abs(wall - seconds) > 1 {
            previous = nil
            history.removeAll(keepingCapacity: true)
        }
        if interrupted {
            previous = nil
            interrupted = false
        }
        let cpu = previous?.cpu.flatMap { counters.cpu?.usage(since: $0) }
        let current = counters.network?.mapValues(\.bytes)
        let old = previous?.network?.mapValues(\.bytes)
        let connections = counters.network.map { ports in
            var result = [NetworkPort: NetworkActivity]()
            for (port, counter) in ports {
                let rate = old?[port].flatMap {
                    TransferRate(current: [port: counter.bytes], previous: [port: $0], seconds: seconds)
                }
                result[port] = NetworkActivity(linkMbps: counter.linkMbps, rate: rate)
            }
            return result
        }
        if let selectedPort, let connections, connections[selectedPort] == nil { self.selectedPort = nil }
        let sample = SystemSample(date: counters.date, startsSegment: previous == nil,
                                  cpu: cpu, memory: counters.memory, storage: counters.storage,
                                  disks: TransferRate(current: counters.disks, previous: previous?.disks, seconds: seconds),
                                  network: TransferRate(current: current, previous: old, seconds: seconds),
                                  connections: connections, load: counters.load,
                                  swapRate: TransferRate(current: counters.memory?.swapBytes,
                                                         previous: previous?.memory?.swapBytes, seconds: seconds))
        previous = counters
        let cutoff = counters.date.addingTimeInterval(-Double(MonitorRange.fiveMinutes.rawValue))
        if let first = history.first, first.date < cutoff {
            history.removeAll { $0.date < cutoff }
        }
        history.append(sample)
    }

    var missingMetrics: [String] {
        guard let previous else { return [] }
        var missing: [String] = []
        if previous.cpu == nil { missing.append("CPU") }
        if previous.memory == nil { missing.append("内存") }
        if previous.disks == nil { missing.append("磁盘读写") }
        if previous.network == nil { missing.append("网络") }
        if previous.storage == nil { missing.append("启动盘容量") }
        return missing
    }
}
