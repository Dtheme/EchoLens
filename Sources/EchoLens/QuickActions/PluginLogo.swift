import Darwin
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

@MainActor
@Observable
final class PluginLogo {
    nonisolated static let types: [UTType] = [.png, .jpeg, .heic, .webP]
    private(set) var image: CGImage?
    private var started = false
    let file: URL

    private init(file: URL, image: CGImage? = nil) {
        self.file = file
        self.image = image
    }

    static func restore(for id: String, defaults: UserDefaults, in directory: URL) -> PluginLogo? {
        guard let saved = defaults.string(forKey: key(id)), let token = UUID(uuidString: saved) else { return nil }
        return PluginLogo(file: location(token, in: directory))
    }

    func loadIfNeeded() async {
        guard image == nil, !started else { return }
        started = true
        image = try? await Self.thumbnail(from: file, stored: true)
        if Task.isCancelled && image == nil { started = false }
    }

    static func save(from source: URL, in directory: URL) async throws -> PluginLogo {
        let file = location(UUID(), in: directory)
        let image = try await thumbnail(from: source, stored: false)
        try await write(image, to: file)
        return PluginLogo(file: file, image: image)
    }

    static func remember(_ logo: PluginLogo?, for id: String, defaults: UserDefaults) {
        defaults.set(logo?.file.deletingPathExtension().lastPathComponent, forKey: key(id))
    }

    func delete() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        guard Self.isStorage(file), unlink(file.path) == 0 || errno == ENOENT else { throw PluginError.storage }
    }

    private static func key(_ id: String) -> String { "quickActionLogo.v1." + id }

    private static func location(_ token: UUID, in directory: URL) -> URL {
        directory.appending(path: "Logos", directoryHint: .isDirectory).appending(path: token.uuidString + ".png")
    }

    private nonisolated static func isStorage(_ file: URL) -> Bool {
        let folder = file.deletingLastPathComponent()
        return [folder, folder.deletingLastPathComponent()].allSatisfy { url in
            let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
            return attrs?[.type] as? FileAttributeType == .typeDirectory
        }
    }

    @concurrent
    private static func thumbnail(from url: URL, stored: Bool) async throws -> CGImage {
        let scoped = !stored && url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        try Task.checkCancellation()
        guard url.isFileURL, !stored || isStorage(url),
              let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              let size = info[.size] as? Int, (1...20 * 1024 * 1024).contains(size),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let type = CGImageSourceGetType(source) as String?, types.contains(where: { $0.identifier == type }),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 64_000_000 / height else { throw CocoaError(.fileReadCorruptFile) }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 256,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return image
    }

    @concurrent
    private static func write(_ image: CGImage, to file: URL) async throws {
        let png = NSMutableData()
        guard let output = CGImageDestinationCreateWithData(png, UTType.png.identifier as CFString, 1, nil) else {
            throw PluginError.storage
        }
        CGImageDestinationAddImage(output, image, nil)
        guard CGImageDestinationFinalize(output) else { throw PluginError.storage }
        try Task.checkCancellation()
        let folder = file.deletingLastPathComponent()
        let files = FileManager.default
        let parent = folder.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try files.attributesOfItem(atPath: parent.path)[.type] as? FileAttributeType == .typeDirectory else {
            throw PluginError.storage
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard isStorage(file) else { throw PluginError.storage }
        try (png as Data).write(to: file, options: .atomic)
    }
}
