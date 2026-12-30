import CryptoKit
import Darwin
import Foundation
import UniformTypeIdentifiers

enum PluginPackage {
    static let fileExtension = "elpk"
    static let type = UTType(exportedAs: "com.echolens.plugin-package", conformingTo: .data)
    static let manifestLimit = 16_384
    static let executableLimit = 32 * 1024 * 1024
    private static let headerSize = 16

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && ["", "localhost"].contains(url.host?.lowercased() ?? "") &&
            url.pathExtension.lowercased() == fileExtension
    }

    // ELPK v1 carries exactly two payloads, without paths or compression.
    static func withFolder<T>(for url: URL, _ use: (URL) throws -> T) throws -> T {
        guard url.pathExtension.lowercased() == fileExtension else { return try use(url) }
        guard accepts(url) else { throw PluginError.package }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw PluginError.package }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw PluginError.package }
        let header = try read(headerSize, from: file)
        guard header.starts(with: "ELPK".utf8) else { throw PluginError.package }
        func number(at offset: Int) -> Int {
            Int(header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self) }.bigEndian)
        }
        guard number(at: 4) == 1 else { throw PluginError.packageVersion }
        let metadataSize = number(at: 8), programSize = number(at: 12)
        guard (1...manifestLimit).contains(metadataSize), (1...executableLimit).contains(programSize),
              info.st_size == headerSize + metadataSize + programSize + SHA256.Digest.byteCount else {
            throw PluginError.package
        }

        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appending(path: "EchoLens-Import-" + UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: folder) }
        let program = folder.appending(path: "plugin")
        var hash = SHA256()
        hash.update(data: header)
        let manifest = try read(metadataSize, from: file)
        hash.update(data: manifest)
        try manifest.write(to: folder.appending(path: "plugin.json"), options: .withoutOverwriting)

        guard manager.createFile(atPath: program.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw PluginError.storage
        }
        let output = try FileHandle(forWritingTo: program)
        do {
            var remaining = programSize
            while remaining > 0 {
                try Task.checkCancellation()
                let bytes = try read(min(remaining, 256 * 1024), from: file)
                hash.update(data: bytes)
                try output.write(contentsOf: bytes)
                remaining -= bytes.count
            }
            let checksum = try read(SHA256.Digest.byteCount, from: file)
            let trailing = try file.read(upToCount: 1)
            guard checksum == Data(hash.finalize()), trailing?.isEmpty ?? true else {
                throw PluginError.package
            }
            try preserveQuarantine(from: fd, to: output.fileDescriptor)
            guard fchmod(output.fileDescriptor, 0o700) == 0 else { throw PluginError.storage }
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        try Task.checkCancellation()
        return try use(folder)
    }

    private static func read(_ count: Int, from file: FileHandle) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let chunk = try autoreleasepool(invoking: { try file.read(upToCount: count - bytes.count) }),
                  !chunk.isEmpty else { throw PluginError.package }
            if chunk.count == count { return chunk }
            bytes.append(chunk)
        }
        return bytes
    }

    private static func preserveQuarantine(from source: Int32, to output: Int32) throws {
        let name = "com.apple.quarantine"
        let count = fgetxattr(source, name, nil, 0, 0, 0)
        if count == -1 && (errno == ENOATTR || errno == ENOTSUP) { return }
        guard (1...65_536).contains(count) else { throw PluginError.package }
        var bytes = [UInt8](repeating: 0, count: count)
        guard fgetxattr(source, name, &bytes, count, 0, 0) == count,
              fsetxattr(output, name, bytes, count, 0, 0) == 0 else { throw PluginError.storage }
    }
}
