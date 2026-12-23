import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum LauncherTheme: String, CaseIterable, Codable, Sendable {
    case glass, aurora, night, wallpaper

    var title: String {
        switch self {
        case .glass: "原生玻璃"
        case .aurora: "极光流动"
        case .night: "纯色沉浸"
        case .wallpaper: "自定义壁纸"
        }
    }
}

private struct AppearanceFile: Codable, Sendable {
    var theme: LauncherTheme = .aurora
    var wallpaper: Data?

    static func read(_ url: URL) async throws -> Self {
        do { return try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url)) }
        catch CocoaError.fileReadNoSuchFile { return Self() }
    }

    func save(_ url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(self).write(to: url, options: .atomic)
    }

    // Re-encode only the oriented first frame. Don't retain the original path or photo metadata.
    static func importPhoto(_ url: URL) async throws -> Data {
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let image = try thumbnail(source)
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.91] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
        return data as Data
    }

    func decode() async throws -> CGImage? {
        guard theme == .wallpaper else { return nil }
        guard let wallpaper, let source = CGImageSourceCreateWithData(wallpaper as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try Self.thumbnail(source)
    }

    private static func thumbnail(_ source: CGImageSource) throws -> CGImage {
        let options: [CFString: Any] = [kCGImageSourceThumbnailMaxPixelSize: 2160,
                                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }
}

@MainActor final class LauncherAppearance: ObservableObject {
    static var local: LauncherAppearance {
        LauncherAppearance(file: URL.applicationSupportDirectory
            .appending(path: "local.fanworkbench.mac/Launcher.plist"))
    }

    @Published private(set) var theme: LauncherTheme = .aurora
    @Published private(set) var image: CGImage?
    @Published private(set) var busy = false
    @Published var error: String?
    private var settings = AppearanceFile()
    private var loaded = false
    private let file: URL?
    var hasPhoto: Bool { settings.wallpaper != nil }

    init(file: URL? = nil) { self.file = file }

    func load() async {
        guard let file, !loaded, !busy else { return }
        busy = true
        defer { loaded = true; busy = false }
        do {
            let saved = try await AppearanceFile.read(file)
            image = try await saved.decode()
            settings = saved
            theme = saved.theme
        } catch { self.error = "无法读取外观设置，已使用极光背景。请重新选择外观。" }
    }

    func select(_ choice: LauncherTheme, photo: URL? = nil) async {
        await load()
        guard !busy else { return }
        busy = true
        defer { busy = false }
        var next = settings
        next.theme = choice
        let preview: CGImage?
        do {
            if let photo { next.wallpaper = try await AppearanceFile.importPhoto(photo) }
            preview = try await next.decode()
        } catch {
            self.error = "无法读取这张图片，请换一张壁纸。"
            return
        }
        do {
            if let file { try await next.save(file) }
            settings = next
            image = preview
            theme = choice
            error = nil
        } catch { self.error = "外观未能保存，请检查磁盘空间和文件权限。" }
    }

    func choosePhoto() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.prompt = "用作壁纸"
        panel.message = "保存一份缩小的图片到本机。更换壁纸会替换这份副本，不修改原图。"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { await self?.select(.wallpaper, photo: url) }
        }
    }
}

struct AppearanceMenu: View {
    @ObservedObject var appearance: LauncherAppearance

    var body: some View {
        Menu {
            ForEach(LauncherTheme.allCases, id: \.self) { theme in
                Button {
                    if theme == .wallpaper && !appearance.hasPhoto { appearance.choosePhoto() }
                    else { Task { await appearance.select(theme) } }
                } label: {
                    if appearance.theme == theme { Label(theme.title, systemImage: "checkmark") }
                    else { Text(theme.title) }
                }
            }
            if appearance.hasPhoto {
                Divider()
                Button("更换壁纸…", action: appearance.choosePhoto)
            }
        } label: {
            if appearance.busy { ProgressView().controlSize(.small) }
            else { Image(systemName: "paintpalette").font(.system(size: 16, weight: .medium)) }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(appearance.busy)
        .help("应用与工具背景 · \(appearance.theme.title)").accessibilityIdentifier("launcher-appearance")
        .accessibilityLabel("应用与工具背景").accessibilityValue(appearance.theme.title)
    }
}
