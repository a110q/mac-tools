import CoreWLAN
import Darwin
import Foundation
import IOKit
import SystemConfiguration

// All counters are local and read-only. No SMC dependency or privileged helper.
actor SystemReader {
    static let chip: String = {
        var bytes = [UInt8](repeating: 0, count: 256)
        var size = bytes.count
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0, size > 1 else { return "Mac" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }()

    func read() -> SystemCounters {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        return SystemCounters(date: Date(), instant: .now, cpu: cpuTicks(host), memory: memory(host),
                              storage: storage(), disks: disks(), network: network(), load: systemLoad())
    }

    private func systemLoad() -> SystemLoad {
        var average = 0.0
        let available = getloadavg(&average, 1) == 1 && average.isFinite && average >= 0
        // The kernel pressure level is not available on every release. Never infer it from used RAM.
        var level: Int32 = 0
        var size = MemoryLayout.size(ofValue: level)
        let status = sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        return SystemLoad(minute: available ? average : nil,
                          pressure: status == 0 && size == MemoryLayout<Int32>.size ? MemoryPressure(rawValue: level) : nil,
                          thermal: ProcessInfo.processInfo.thermalState)
    }

    private func cpuTicks(_ host: host_t) -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        let words = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(words)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: words) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == words else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        return CPUTicks(user: user, system: system, idle: idle, nice: nice)
    }

    private func memory(_ host: host_t) -> MemoryUsage? {
        var info = vm_statistics64_data_t()
        let words = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(words)
        let result = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: words) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, count == words else { return nil }
        let page = UInt64(getpagesize())
        // Approximate app memory without counting file caches or purgeable pages.
        let apps = UInt64(max(info.internal_page_count, info.purgeable_count) - info.purgeable_count)
        let compressed = UInt64(info.compressor_page_count) * page
        let used = (apps + UInt64(info.wire_count)) * page + compressed
        guard let capacity = Capacity(used: used, total: ProcessInfo.processInfo.physicalMemory) else { return nil }
        var swap = xsw_usage()
        var size = MemoryLayout.size(ofValue: swap)
        let status = sysctlbyname("vm.swapusage", &swap, &size, nil, 0)
        // swapins/swapouts count pages, not bytes on disk or the net change in space used.
        let input = info.swapins.multipliedReportingOverflow(by: page)
        let output = info.swapouts.multipliedReportingOverflow(by: page)
        let bytes = input.overflow || output.overflow ? nil : ByteCounts(input: input.partialValue, output: output.partialValue)
        return MemoryUsage(capacity: capacity, compressed: compressed, swap: status == 0 ? swap.xsu_used : nil,
                           swapBytes: bytes)
    }

    private func storage() -> Capacity? {
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        guard let values = try? root.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityKey]),
              let total = values.volumeTotalCapacity, let free = values.volumeAvailableCapacity,
              total > 0, (0...total).contains(free) else { return nil }
        return Capacity(used: UInt64(total - free), total: UInt64(total))
    }

    private func disks() -> ByteCounts.ByDevice? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        func property(_ entry: io_registry_entry_t, _ name: String) -> [String: Any]? {
            IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any]
        }
        var counts: ByteCounts.ByDevice = [:]
        while true {
            let driver = IOIteratorNext(iterator)
            guard driver != IO_OBJECT_NULL else { break }
            defer { IOObjectRelease(driver) }
            var device: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &device) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(device) }
            // Exclude file-backed disk images: their underlying I/O is already counted.
            guard let props = property(device, "Protocol Characteristics"),
                  props["Physical Interconnect Location"] as? String == "Internal",
                  props["Physical Interconnect"] as? String != "Virtual Interface" else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(driver, &id) == KERN_SUCCESS,
                  let stats = property(driver, "Statistics"),
                  let read = stats["Bytes (Read)"] as? UInt64,
                  let written = stats["Bytes (Write)"] as? UInt64 else { return nil }
            counts[id] = ByteCounts(input: read, output: written)
        }
        return counts.isEmpty ? nil : counts
    }

    private var kinds = [String: NetworkPort.Kind]()
    private var lastInterfaces = [String: UInt16]()

    private func network() -> NetworkCounter.ByPort? {
        let pattern = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
                                                                    "en[0-9]+" as CFString, kSCEntNetLink)
        guard let status = SCDynamicStoreCopyMultiple(nil, nil, [pattern] as CFArray) as? [String: [String: Any]]
        else { return nil }
        guard let interfaces = interfaceData() else { return nil }
        let indices = interfaces.mapValues(\.ifm_index)
        if indices != lastInterfaces {
            guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return nil }
            kinds.removeAll(keepingCapacity: true)
            for interface in all {
                guard let name = SCNetworkInterfaceGetBSDName(interface) as String?, indices[name] != nil,
                      let type = SCNetworkInterfaceGetInterfaceType(interface) as String? else { continue }
                if type == kSCNetworkInterfaceTypeIEEE80211 as String { kinds[name] = .wifi }
                if type == kSCNetworkInterfaceTypeEthernet as String { kinds[name] = .ethernet }
            }
            lastInterfaces = indices
        }
        var result: NetworkCounter.ByPort = [:]
        var foundStatus = false
        for (name, kind) in kinds {
            let key = SCDynamicStoreKeyCreateNetworkInterfaceEntity(nil, kSCDynamicStoreDomainState,
                                                                    name as CFString, kSCEntNetLink)
            guard let message = interfaces[name],
                  let active = status[key as String]?[kSCPropNetLinkActive as String] as? Bool else { continue }
            foundStatus = true
            guard active else { continue }
            let data = message.ifm_data
            let port = NetworkPort(kind: kind, name: name, index: message.ifm_index)
            // Wi-Fi's negotiated transmit rate is not the user's internet throughput.
            let mbps = kind == .wifi ? CWWiFiClient.shared().interface(withName: name)?.transmitRate() ?? 0
                                      : Double(data.ifi_baudrate) / 1_000_000
            result[port] = NetworkCounter(bytes: ByteCounts(input: data.ifi_ibytes, output: data.ifi_obytes),
                                          linkMbps: mbps.isFinite && mbps > 0 ? mbps : nil)
        }
        return foundStatus || interfaces.isEmpty ? result : nil
    }

    private func interfaceData() -> [String: if_msghdr2]? {
        // NET_RT_IFLIST2 exposes 64-bit byte counters, unlike getifaddrs' if_data.
        var mib = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var data = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &data, &size, nil, 0) == 0 else { return nil }
        // if_indextoname walks all interfaces on every call. Take one name snapshot instead.
        guard let names = if_nameindex() else { return nil }
        defer { if_freenameindex(names) }
        var namesByIndex: [UInt16: String] = [:]
        var entry = names
        while let pointer = entry.pointee.if_name {
            let name = String(cString: pointer)
            if name.hasPrefix("en"), let index = UInt16(exactly: entry.pointee.if_index) {
                namesByIndex[index] = name
            }
            entry = entry.advanced(by: 1)
        }
        return data.withUnsafeBytes { bytes in
            var interfaces: [String: if_msghdr2] = [:]
            var offset = 0
            while offset < size {
                guard size - offset >= 4 else { return nil }
                let length = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
                guard length >= 4, length <= size - offset else { return nil }
                defer { offset += length }
                guard bytes[offset + 3] == RTM_IFINFO2 else { continue }
                guard length >= MemoryLayout<if_msghdr2>.size else { return nil }
                let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                guard let name = namesByIndex[message.ifm_index] else { continue }
                interfaces[name] = message
            }
            return interfaces
        }
    }
}
