import SwiftUI

struct SystemMonitorView: View {
    @ObservedObject var monitor: SystemMonitor
    let fans: WorkbenchModel
    var activity: MonitorActivity = .paused
    @StateObject private var cursor = MonitorCursor()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    private var teal: Color { Palette.accent(scheme) }
    private var blue: Color { Palette.fan(1, scheme: scheme) }
    private var latest: SystemSample? { monitor.latest }
    private var animate: Bool { activity == .foreground && !reduced && !monitor.stale(at: .now) }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.width < 740 || proxy.size.height < 720
            let gap: CGFloat = compact ? 10 : 17
            let inset: CGFloat = compact ? 20 : 32
            // Include the performance rows and dual-network picker before sharing space between plots.
            let controlsHeight = GlassTabMetrics.height + (compact ? 419 : 550)
            let plotHeight = min(230, max(64, (proxy.size.height - controlsHeight) / 2))
            ScrollView {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: gap) {
                        header
                        if latest == nil {
                            ProgressView("正在读取系统数据").frame(maxWidth: .infinity, minHeight: 240)
                        } else {
                            MonitorVitals(samples: monitor.visibleSamples, range: monitor.range,
                                          stale: monitor.stale(at: .now), compact: compact, cursor: cursor)
                            if monitor.stale(at: .now) {
                                Label("采样中断，显示上次读数", systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(Palette.warning(scheme)).font(.callout)
                            } else if !monitor.missingMetrics.isEmpty {
                                Label("暂时无法读取：" + monitor.missingMetrics.joined(separator: "、"),
                                      systemImage: "exclamationmark.triangle")
                                    .foregroundStyle(Palette.warning(scheme)).font(.callout)
                            }
                            HStack(spacing: gap) {
                                usage(.cpu, compact: compact, height: plotHeight)
                                Divider()
                                usage(.memory, compact: compact, height: plotHeight)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, inset).padding(.vertical, gap)
                    .frame(maxWidth: 1280).frame(maxWidth: .infinity)
                    .background { InstrumentPanel() }
                    .tint(MonitorInk.teal(scheme))
                    if latest != nil {
                        VStack(spacing: gap) {
                            storage
                            Divider()
                            HStack(spacing: gap) {
                                transfers(.disks, compact: compact, height: plotHeight)
                                Divider()
                                transfers(.network(monitor.displayPort), compact: compact, height: plotHeight)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, inset).padding(.vertical, gap)
                        .frame(maxWidth: 1280)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .top)
            }
            .background { GlassWash() }
            .scrollBounceBehavior(.basedOnSize)
        }
        .tint(teal)
        .task(id: activity == .paused ? nil : latest?.date) {
            if activity != .paused { await monitor.notifyOnExpiry() }
        }
        .onChange(of: monitor.range) { cursor.clear() }
        .onChange(of: monitor.displayPort) { cursor.clear() }
        .onChange(of: monitor.visibleSamples.first?.date) {
            if let sample = cursor.sample, let first = monitor.visibleSamples.first, sample.date < first.date { cursor.clear() }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Label(SystemReader.chip, systemImage: "cpu").font(.headline).lineLimit(1).help(SystemReader.chip)
            Text("\(ProcessInfo.processInfo.processorCount) 个逻辑核心").foregroundStyle(.secondary).fixedSize()
            Spacer()
            if let latest {
                Text("更新于 \(latest.date.formatted(.dateTime.hour().minute().second()))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
            }
            GlassTabs(title: "趋势时长", options: MonitorRange.allCases, selection: $monitor.range, label: { $0.title })
                .frame(width: 132).accessibilityIdentifier("monitor-range")
        }
    }

    private func title(_ text: String, _ symbol: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).accessibilityAddTraits(.isHeader)
        }
        .font(.title3.weight(.semibold))
    }

    private func usage(_ metric: MonitorMetric, compact: Bool, height: CGFloat) -> some View {
        let cpu = metric == .cpu
        let memory = latest?.memory
        let fraction = cpu ? latest?.cpu?.fraction : memory?.capacity.fraction
        let color = cpu ? MonitorInk.teal(scheme) : MonitorInk.blue(scheme)
        return VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            HStack(spacing: compact ? 12 : 22) {
                MonitorDial(fraction: fraction, cpu: cpu, compact: compact, animate: animate)
                    .overlay { if animate { PrismPulse(tint: color, trigger: monitor.range) } }
                VStack(alignment: .leading, spacing: compact ? 7 : 10) {
                    Text(cpu ? "CPU 使用率" : "内存占用")
                        .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    if cpu {
                        TemperatureLabel(fans: fans).foregroundStyle(color)
                    } else {
                        Text("\(MonitorFormat.memory(memory?.capacity.used)) / \(MonitorFormat.memory(memory?.capacity.total))")
                            .foregroundStyle(color).help("估算已用物理内存 / 总内存，不含交换空间")
                    }
                    Divider()
                    if cpu {
                        detail("用户", MonitorFormat.percent(latest?.cpu?.user))
                        detail("系统", MonitorFormat.percent(latest?.cpu?.system))
                    } else {
                        detail("已压缩", MonitorFormat.memory(memory?.compressed))
                        detail("交换空间", MonitorFormat.memory(memory?.swap))
                    }
                }
                .font(.body.monospacedDigit().weight(.medium))
                .lineLimit(1).minimumScaleFactor(0.82)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            trend(metric, color: color, height: height)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func detail(_ name: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium)
        }.accessibilityElement(children: .combine)
    }

    private func number(_ value: String, size: CGFloat) -> some View {
        Text(value).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.8)
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                title("启动盘", "internaldrive", color: teal)
                Spacer()
                if let capacity = latest?.storage {
                    let high = StorageScale.high(capacity.fraction)
                    HStack(spacing: 5) {
                        if high { Image(systemName: "exclamationmark.triangle").accessibilityLabel("占用较高") }
                        Text("已用 \(MonitorFormat.percent(capacity.fraction))")
                    }.font(.headline.monospacedDigit()).foregroundStyle(high ? Palette.warning(scheme) : Color.primary)
                }
            }
            if let capacity = latest?.storage {
                StorageScale(fraction: capacity.fraction)
                HStack {
                    Text("已用 \(MonitorFormat.disk(capacity.used))，共 \(MonitorFormat.disk(capacity.total))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("可用 \(MonitorFormat.disk(capacity.total - capacity.used))").fontWeight(.medium)
                }.font(.body.monospacedDigit())
            } else {
                Text("容量暂不可用").foregroundStyle(.secondary)
            }
        }.accessibilityElement(children: .combine)
    }

    private var networkHeading: some View {
        let ports = monitor.ports
        let port = monitor.displayPort
        return HStack(spacing: 6) {
            if ports.count > 1 {
                Image(systemName: "network").foregroundStyle(blue).accessibilityHidden(true)
                Picker("网络接口", selection: $monitor.selectedPort) {
                    Text("全部网络").tag(nil as NetworkPort?)
                    ForEach(ports, id: \.self) { item in Text(item.title).tag(Optional(item)) }
                }
                .pickerStyle(.menu).labelsHidden().fixedSize().accessibilityIdentifier("monitor-interface")
            } else if let port {
                title(port.title, port.kind == .wifi ? "wifi" : "cable.connector", color: blue)
            } else {
                title("网络流量", "network", color: blue)
            }
            Spacer(minLength: 0)
            Group {
                if let port {
                    let mbps = latest?.connections?[port]?.linkMbps
                    Text("连接 \(MonitorFormat.linkSpeed(mbps))")
                        .help(port.kind == .wifi ? "Wi-Fi 当前发送链路速率，不代表互联网带宽" : "以太网接口报告的链路速率，不代表互联网带宽")
                } else if ports.count > 1 {
                    Text("\(ports.count) 个连接")
                } else if latest?.connections?.isEmpty == true {
                    Text("未连接")
                }
            }.font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
        }
    }

    private func transfers(_ metric: MonitorMetric, compact: Bool, height: CGFloat) -> some View {
        let disk = metric == .disks
        let rate = disk ? latest?.disks : latest?.networkRate(on: monitor.displayPort)
        return VStack(alignment: .leading, spacing: compact ? 7 : 12) {
            if disk {
                title("内置磁盘读写", "externaldrive", color: teal).help("内置物理存储设备合计，不含磁盘镜像")
            } else {
                networkHeading
            }
            HStack(spacing: 10) {
                speed(disk ? "读取" : "下载", rate?.input, outgoing: false, compact: compact)
                speed(disk ? "写入" : "上传", rate?.output, outgoing: true, compact: compact)
            }
            trend(metric, color: teal, secondary: blue, height: height)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }

    private func speed(_ name: String, _ bytes: Double?, outgoing: Bool, compact: Bool) -> some View {
        let speed = MonitorFormat.speed(bytes)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Image(systemName: outgoing ? "arrow.up.right" : "arrow.down.left")
                    .font(.callout.weight(.bold)).foregroundStyle(outgoing ? blue : teal).accessibilityHidden(true)
                Text(name).font(.callout.weight(.medium))
                Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: 18, y: 0)) }
                    .stroke(outgoing ? blue : teal, style: StrokeStyle(lineWidth: 2, dash: outgoing ? [4, 3] : []))
                    .frame(width: 18, height: 1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                number(speed.value, size: compact ? 22 : 27)
                    .foregroundStyle(bytes != nil ? (outgoing ? blue : teal) : .primary)
                Text(speed.unit).font(.callout).foregroundStyle(.secondary).fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func trend(_ metric: MonitorMetric, color: Color, secondary: Color? = nil, height: CGFloat) -> some View {
        let samples = monitor.visibleSamples
        return MonitorTrend(samples: samples, range: monitor.range, metric: metric, color: color, secondary: secondary,
                            cursor: cursor, stale: monitor.stale(at: .now), animate: animate)
            .frame(height: height)
            .overlay {
                if case .network = metric, latest?.connections?.isEmpty == true {
                    Text("Wi-Fi 和以太网均未连接").font(.callout).foregroundStyle(.secondary)
                } else if let latest, metric.values(latest).0 == nil, !samples.contains(where: { metric.values($0).0 != nil }) {
                    Text(samples.count == 1 ? "正在采样…" : "等待读数…").font(.callout).foregroundStyle(.secondary)
                }
            }
    }
}

// Only this readout depends on the independent hardware sampling clock.
private struct TemperatureLabel: View {
    @ObservedObject var fans: WorkbenchModel

    var body: some View {
        let value = fans.fresh ? fans.reading?.cpuTemperature.map { String(format: "%.1f °C", $0) } : nil
        Label(value ?? "—", systemImage: "thermometer.medium")
            .help("CPU 最高温度").accessibilityLabel("CPU 最高温度")
            .accessibilityValue(value ?? "暂无读数")
    }
}
