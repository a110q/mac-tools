import Foundation

public struct MountedVolume: Equatable, Sendable {
    public let url: URL
    public let name: String
    public let uuid: String?
    public let isEjectable: Bool
    public let isRemovable: Bool
    public let isInternal: Bool

    public init(url: URL, name: String, uuid: String? = nil, isEjectable: Bool, isRemovable: Bool, isInternal: Bool?) {
        self.url = url.standardizedFileURL
        self.name = name
        self.uuid = uuid
        self.isEjectable = isEjectable
        self.isRemovable = isRemovable
        // Disk images can omit the internal flag while explicitly reporting ejectability.
        self.isInternal = isInternal ?? !(isEjectable || isRemovable)
    }

    public var canEject: Bool { url.path != "/" && !isInternal && (isEjectable || isRemovable) }

    /// The caller has already resolved the directory while it was mounted. No disk access.
    public func containsResolvedPath(_ path: String) -> Bool {
        let root = url.path
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }

    public func contains(_ location: URL) -> Bool {
        let path = location.resolvingSymlinksInPath().standardizedFileURL.path
        let root = url.resolvingSymlinksInPath().standardizedFileURL.path
        return path == root || path.hasPrefix(root == "/" ? "/" : root + "/")
    }
}

public enum VolumeServiceError: LocalizedError {
    case unavailable, protectedVolume, changedVolume, stillMounted
    public var errorDescription: String? {
        switch self {
        case .unavailable: return "此磁盘已经断开，或不再挂载。请刷新磁盘列表。"
        case .protectedVolume: return "此位置不能推出。只有可推出的外置磁盘和磁盘镜像支持此操作。"
        case .changedVolume: return "此位置的磁盘已经变化，请在更新后的列表中重新选择。"
        case .stillMounted: return "系统仍显示此磁盘已挂载，请稍后重试。"
        }
    }
}

public struct VolumeService {
    public init() {}

    private let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeUUIDStringKey, .volumeIsEjectableKey, .volumeIsRemovableKey, .volumeIsInternalKey]

    private func volume(at url: URL) throws -> MountedVolume {
        let values = try url.resourceValues(forKeys: keys)
        return MountedVolume(url: url, name: values.volumeName ?? url.lastPathComponent, uuid: values.volumeUUIDString,
                             isEjectable: values.volumeIsEjectable ?? false,
                             isRemovable: values.volumeIsRemovable ?? false, isInternal: values.volumeIsInternal)
    }

    public func mountedVolumes() -> [MountedVolume] {
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes]) ?? []
        return urls.compactMap { try? volume(at: $0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func mountedURL(for requested: MountedVolume) throws -> URL? {
        guard let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [], options: []) else { throw VolumeServiceError.unavailable }
        return urls.first { $0.standardizedFileURL == requested.url }
    }

    public func validateForEjection(_ requested: MountedVolume) throws -> MountedVolume {
        guard let url = try mountedURL(for: requested) else { throw VolumeServiceError.unavailable }
        let actual = try volume(at: url)
        guard actual.canEject else { throw VolumeServiceError.protectedVolume }
        guard actual.uuid == requested.uuid else { throw VolumeServiceError.changedVolume }
        return actual
    }

    public func confirmEjection(_ requested: MountedVolume) throws {
        guard let url = try mountedURL(for: requested) else { return }
        if let original = requested.uuid, let now = try volume(at: url).uuid, now != original { return }
        throw VolumeServiceError.stillMounted
    }
}
