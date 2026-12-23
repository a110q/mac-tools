import AppKit
import ExplorerCore

/// All windows observe the same mount list and the same pending eject requests.
@MainActor final class ExplorerVolumes {
    static let shared = ExplorerVolumes()
    private let pages = NSHashTable<ExplorerWindowController>.weakObjects()
    private var mounted: [MountedVolume] = []
    private var ejecting: [String: MountedVolume] = [:]
    private var observers: [NSObjectProtocol] = []
    private var refreshing = false
    private var refreshAgain = false
    private var terminationReply: (() -> Void)?

    private init() {}

    func observe(_ page: ExplorerWindowController) {
        pages.add(page)
        page.displayMountedVolumes(mounted)
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                DispatchQueue.main.async { self?.refresh() }
            })
        }
        refresh()
    }

    func refresh() {
        if refreshing { refreshAgain = true; return }
        refreshing = true
        DispatchQueue.global(qos: .utility).async {
            let snapshot = VolumeService().mountedVolumes().filter { !$0.isInternal && $0.url.path != "/" }
            DispatchQueue.main.async {
                self.refreshing = false
                if self.refreshAgain {
                    self.refreshAgain = false
                    self.refresh()
                } else if snapshot != self.mounted {
                    self.mounted = snapshot
                    self.pages.allObjects.forEach { $0.displayMountedVolumes(snapshot) }
                }
            }
        }
    }

    func isEjecting(_ volume: MountedVolume) -> Bool { ejecting[volume.url.path] != nil }

    func pendingVolume(at path: String) -> MountedVolume? {
        ejecting.values.first { $0.containsResolvedPath(path) }
    }

    func finishBeforeQuitting(_ reply: @escaping () -> Void) -> Bool {
        guard !ejecting.isEmpty else { return false }
        terminationReply = reply
        return true
    }

    func eject(_ volume: MountedVolume, from origin: ExplorerWindowController) {
        guard volume.canEject, !isEjecting(volume) else { return }
        ejecting[volume.url.path] = volume
        pages.allObjects.forEach { $0.willEject(volume, requestedHere: $0 === origin) }
        DispatchQueue.global(qos: .userInitiated).async { [weak origin] in
            let service = VolumeService()
            let result = Result {
                let checked = try service.validateForEjection(volume)
                try NSWorkspace.shared.unmountAndEjectDevice(at: checked.url)
                try service.confirmEjection(checked)
            }
            DispatchQueue.main.async { [weak origin] in
                self.ejecting.removeValue(forKey: volume.url.path)
                if case .success = result {
                    self.mounted.removeAll { $0.url == volume.url && $0.uuid == volume.uuid }
                    self.pages.allObjects.forEach { $0.displayMountedVolumes(self.mounted) }
                }
                self.pages.allObjects.forEach { $0.didEject(volume, result: result, requestedHere: $0 === origin) }
                if self.ejecting.isEmpty, let reply = self.terminationReply {
                    self.terminationReply = nil
                    reply()
                } else { self.refresh() }
            }
        }
    }
}
