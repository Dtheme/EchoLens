// swift Scripts/package_plugin.swift <output-directory> <plugin-folder> [...]
import CryptoKit
import Foundation
import Security

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func readFile(_ url: URL, limit: Int) throws -> Data {
    let info = try FileManager.default.attributesOfItem(atPath: url.path)
    guard info[.type] as? FileAttributeType == .typeRegular, let size = info[.size] as? Int,
          (1...limit).contains(size) else { fail("Invalid file or size limit exceeded \(url.path)") }
    let bytes = try Data(contentsOf: url)
    guard size == bytes.count else { fail("File changed while reading \(url.path)") }
    return bytes
}

func package(_ folder: URL, in destination: URL) throws {
    let files = FileManager.default
    guard try files.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory else {
        fail("Expected a plugin directory \(folder.path)")
    }
    let manifest = try readFile(folder.appending(path: "plugin.json"), limit: 16_384)
    guard let json = try JSONSerialization.jsonObject(with: manifest) as? [String: Any],
          json["protocolVersion"] as? Int == 1, json["id"] is String, json["version"] is String,
          let commands = json["commands"] as? [[String: Any]], !commands.isEmpty else {
        fail("Expected a v1 plugin manifest in \(folder.path)")
    }
    let executable = folder.appending(path: "plugin")
    let program = try readFile(executable, limit: 32 * 1024 * 1024)
    var code: SecStaticCode?
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
    guard files.isExecutableFile(atPath: executable.path),
          SecStaticCodeCreateWithPath(executable as CFURL, [], &code) == errSecSuccess, let code,
          SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else {
        fail("Expected a signed macOS executable \(executable.path)")
    }
    var data = Data("ELPK".utf8)
    for value in [1, manifest.count, program.count] {
        withUnsafeBytes(of: UInt32(value).bigEndian) { data.append(contentsOf: $0) }
    }
    data.append(manifest)
    data.append(program)
    let checksum = SHA256.hash(data: data)
    data.append(contentsOf: checksum)
    let output = destination.appending(path: folder.lastPathComponent + ".elpk")
    try data.write(to: output, options: .atomic)
    print(output.path)
}

guard CommandLine.arguments.count >= 3 else {
    fail("Usage: swift Scripts/package_plugin.swift <output-directory> <plugin-folder> [...]")
}
do {
    let destination = URL(filePath: CommandLine.arguments[1], directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let folders = CommandLine.arguments.dropFirst(2).map { URL(filePath: $0).standardizedFileURL }
    guard Set(folders.map { $0.lastPathComponent.lowercased() }).count == folders.count else {
        fail("Choose plugin folders with distinct names.")
    }
    for folder in folders { try package(folder, in: destination) }
} catch {
    fail(error.localizedDescription)
}
