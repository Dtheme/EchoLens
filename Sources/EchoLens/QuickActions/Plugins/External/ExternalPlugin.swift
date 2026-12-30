import CryptoKit
import Foundation
import Security

struct PluginCommand: Codable, Equatable, Sendable, Identifiable {
    static let maximumKeywordLength = 24
    let keyword: String
    let name: String
    let localizedNames: [String: String]?
    let example: String
    var browserAction: PluginBrowserAction?

    var id: String { keyword }
    var title: String { PluginManifest.localized(name, localizedNames) }
    var exampleCommand: String { "/\(keyword) \(example)" }

    var isValid: Bool {
        keyword.utf8.count <= Self.maximumKeywordLength &&
        keyword.range(of: #"^[a-z][a-z0-9-]+\z"#, options: .regularExpression) != nil &&
        !QuickAction.Command.isReserved(keyword) && (browserAction == nil || browserAction?.keyword == keyword) &&
        PluginManifest.validNames(name, localizedNames) && PluginManifest.isLine(example, limit: 100)
    }
}

struct PluginManifest: Codable, Equatable, Sendable {
    let protocolVersion: Int
    private(set) var id: String
    let name: String
    let localizedNames: [String: String]?
    let version: String
    var icon: String?
    let commands: [PluginCommand]
    var settings: [PluginSettingGroup]?

    var title: String { Self.localized(name, localizedNames) }
    var keywords: Set<String> { Set(commands.map(\.keyword)) }

    func compareVersion(to other: PluginManifest) -> ComparisonResult {
        func threeParts(_ raw: String) -> String {
            raw.filter { $0 == "." }.count == 1 ? raw + ".0" : raw
        }
        return threeParts(version).compare(threeParts(other.version), options: .numeric,
                                          locale: Locale(identifier: "en_US_POSIX"))
    }

    @discardableResult
    mutating func migrateExampleIdentifier(excluding installed: Set<String> = []) -> Bool {
        let parts = id.components(separatedBy: ".")
        guard parts.count == 4, parts.prefix(3) == ["com", "echolens", "demo"],
              ["time", "browser", "tools"].contains(parts[3]) else { return false }
        let replacement = "com.echolens.plugin." + parts[3]
        guard !installed.contains(replacement) else { return false }
        id = replacement
        return true
    }

    var isValid: Bool {
        protocolVersion == 1 &&
        id.utf8.count <= 100 && id.range(of: #"^[a-z][a-z0-9-]*(\.[a-z0-9-]+)+\z"#, options: .regularExpression) != nil &&
        version.range(of: #"^[0-9]+(\.[0-9]+){1,2}\z"#, options: .regularExpression) != nil && version.utf8.count <= 24 &&
        Self.validNames(name, localizedNames) && (icon.map { Self.isLine($0, limit: 32) } ?? true) &&
        PluginSettingGroup.valid(settings ?? []) && (1...12).contains(commands.count) &&
        keywords.count == commands.count && commands.allSatisfy(\.isValid)
    }

    static func localized(_ name: String, _ names: [String: String]?) -> String {
        guard let language = L10n.bundle.preferredLocalizations.first else { return name }
        return names?[language] ?? names?[String(language.prefix(2))] ?? name
    }

    static func validNames(_ name: String, _ names: [String: String]?, limit: Int = 60) -> Bool {
        isLine(name, limit: limit) && (names?.allSatisfy { isLine($0.key, limit: 20) && isLine($0.value, limit: limit) } ?? true)
    }

    static func isLine(_ value: String, limit: Int) -> Bool {
        value.count <= limit && !value.contains(where: \.isNewline) && isText(value)
    }

    static func isText(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !value.unicodeScalars.contains {
            $0.properties.isBidiControl || (CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0.value != 0x200D)
        }
    }
}

struct ExternalPlugin: Codable, Equatable, Sendable {
    static let directory = URL.applicationSupportDirectory.appending(path: "EchoLens/Plugins", directoryHint: .isDirectory)
    var manifest: PluginManifest
    let token: UUID
    let digest: String
    var enabled = false

    var id: String { "external." + manifest.id }

    func executable(in directory: URL) -> URL {
        directory.appending(path: token.uuidString, directoryHint: .notDirectory)
    }

    private static func readManifest(in folder: URL) throws -> PluginManifest {
        let url = folder.appending(path: "plugin.json")
        guard folder.isFileURL, isDirectory(folder), regularFile(url, limit: PluginPackage.manifestLimit),
              let data = try? Data(contentsOf: url), data.count <= PluginPackage.manifestLimit,
              var manifest = try? JSONDecoder().decode(PluginManifest.self, from: data),
              manifest.isValid else { throw PluginError.manifest }
        manifest.migrateExampleIdentifier()
        return manifest
    }

    @concurrent
    static func inspect(_ source: URL) async throws -> (PluginManifest, String) {
        try Task.checkCancellation()
        return try PluginPackage.withFolder(for: source) { folder in
            let manifest = try readManifest(in: folder)
            return (manifest, try validatedDigest(at: folder.appending(path: "plugin")))
        }
    }

    @concurrent
    static func importCopy(from source: URL, into directory: URL) async throws -> ExternalPlugin {
        try Task.checkCancellation()
        return try PluginPackage.withFolder(for: source) { try copyFolder($0, into: directory) }
    }

    private static func copyFolder(_ folder: URL, into directory: URL) throws -> ExternalPlugin {
        let files = FileManager.default
        let manifest = try readManifest(in: folder)
        let source = folder.appending(path: "plugin")
        guard isExecutable(source) else { throw PluginError.binary }
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard isDirectory(directory) else { throw PluginError.binary }
        let token = UUID()
        let destination = directory.appending(path: token.uuidString)
        try files.copyItem(at: source, to: destination)
        do {
            return Self(manifest: manifest, token: token, digest: try validatedDigest(at: destination))
        } catch {
            unlink(destination.path)
            throw error
        }
    }

    private static func validatedDigest(at url: URL) throws -> String {
        guard let digest = try verifiedDigest(at: url), hasValidSignature(url) else {
            throw PluginError.binary
        }
        try Task.checkCancellation()
        return digest
    }

    @concurrent
    static func importFolders(_ urls: [URL]) async -> [URL] {
        var seen = Set<URL>()
        let folders = urls.filter { seen.insert($0.standardizedFileURL).inserted }
        guard folders.count == 1, let parent = folders.first, !PluginPackage.accepts(parent) else { return folders }
        return collection(in: parent) ?? folders
    }

    private static func collection(in parent: URL) -> [URL]? {
        guard parent.isFileURL, isDirectory(parent),
              !FileManager.default.fileExists(atPath: parent.appending(path: "plugin.json").path),
              let enumerator = FileManager.default.enumerator(
                at: parent, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
              ) else { return nil }
        // A collection contains only plugin folders. Don't search arbitrary directory trees.
        var children: [URL] = []
        for case let child as URL in enumerator {
            guard !Task.isCancelled, children.count < 64, isDirectory(child),
                  FileManager.default.fileExists(atPath: child.appending(path: "plugin.json").path)
            else { return nil }
            children.append(child)
        }
        return children.isEmpty ? nil : children.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func deleteCopy(in directory: URL) throws {
        guard Self.isDirectory(directory) else {
            if !FileManager.default.fileExists(atPath: directory.path) { return }
            throw PluginError.storage
        }
        let url = executable(in: directory)
        if unlink(url.path) != 0 && errno != ENOENT { throw PluginError.storage }
    }

    func checkedExecutable(in directory: URL) throws -> URL {
        let url = executable(in: directory)
        guard Self.isDirectory(directory), try Self.verifiedDigest(at: url) == digest else {
            throw PluginError.changed
        }
        return url
    }

    @concurrent
    func isIntact(in directory: URL) async -> Bool {
        (try? checkedExecutable(in: directory)) != nil
    }

    private static func isDirectory(_ url: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return attributes?[.type] as? FileAttributeType == .typeDirectory
    }

    private static func regularFile(_ url: URL, limit: Int) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,
              let size = attrs[.size] as? Int else { return false }
        return (1...limit).contains(size)
    }

    private static func isExecutable(_ url: URL) -> Bool {
        regularFile(url, limit: PluginPackage.executableLimit) && FileManager.default.isExecutableFile(atPath: url.path)
    }

    private static func verifiedDigest(at url: URL) throws -> String? {
        try Task.checkCancellation()
        guard isExecutable(url), let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        var hash = SHA256()
        var size = 0
        while true {
            try Task.checkCancellation()
            let block: Data?
            do { block = try autoreleasepool { try file.read(upToCount: 256 * 1024) } }
            catch { return nil }
            guard let bytes = block, !bytes.isEmpty else { break }
            if size == 0 {
                // Accept native 64-bit Mach-O and universal binaries only.
                let magic = Array(bytes.prefix(4))
                guard magic == [0xcf, 0xfa, 0xed, 0xfe] || magic == [0xca, 0xfe, 0xba, 0xbe] ||
                        magic == [0xca, 0xfe, 0xba, 0xbf] else { return nil }
            }
            size += bytes.count
            guard size <= PluginPackage.executableLimit else { return nil }
            hash.update(data: bytes)
        }
        guard size > 0 else { return nil }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func hasValidSignature(_ url: URL) -> Bool {
        var code: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return false }
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }
}

enum PluginError: LocalizedError {
    case package, packageVersion
    case manifest, binary, conflict, olderVersion, versionInUse, storage, changed, input, output, timeout, execution

    var errorDescription: String? {
        switch self {
        case .package: L10n.tr("无法读取插件包，请重新下载。")
        case .packageVersion: L10n.tr("此插件包格式需要其他版本的 EchoLens。")
        case .manifest: L10n.tr("请检查 plugin.json、协议版本和指令名。")
        case .binary: L10n.tr("需要已签名的本机可执行文件 plugin，最大 32 MB。")
        case .conflict: L10n.tr("其他插件已使用该指令。")
        case .olderVersion: L10n.tr("已安装更高版本，未更改现有插件。")
        case .versionInUse: L10n.tr("此版本的内容与已安装的插件不同，请使用更高版本。")
        case .storage: L10n.tr("无法保存插件更改。")
        case .changed: L10n.tr("插件文件丢失或已更改，请重新导入。")
        case .input: L10n.tr("插件参数最多 8,000 个字符，请缩短后重试。")
        case .output: L10n.tr("插件返回的结果不符合协议。")
        case .timeout: L10n.tr("插件响应超时。")
        case .execution: L10n.tr("插件运行失败，请检查兼容性。")
        }
    }
}
