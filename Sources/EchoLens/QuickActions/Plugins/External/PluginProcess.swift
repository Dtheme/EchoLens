import Darwin
import Foundation

enum PluginProcess {
    static let characterLimit = 8_000
    private static let byteLimit = 65_536

    static func fits(_ text: String) -> Bool {
        text.unicodeScalars.prefix(characterLimit + 1).count <= characterLimit
    }

    private struct Request: Encodable {
        let version = 1
        let command: String
        let query: String
        let language: String
        let settings: [String: String]?
    }

    private struct Response: Decodable {
        struct Item: Decodable {
            let text: String
            let subtitle: String?
        }

        let version: Int
        let items: [Item]
        let message: String?
    }

    @concurrent
    static func run(_ plugin: ExternalPlugin, in directory: URL, command: PluginCommand,
                    query: String, settings: [String: String]) async throws -> QuickSearchBatch {
        guard fits(query) else { throw PluginError.input }
        let request = Request(command: command.keyword, query: query,
                              language: L10n.bundle.preferredLocalizations.first ?? "en",
                              settings: settings.isEmpty ? nil : settings)
        let data = try JSONEncoder().encode(request)
        try Task.checkCancellation()
        let executable = try plugin.checkedExecutable(in: directory)
        let output = try await exchange(executable: executable, input: data)
        let batch = try batch(from: output, keyword: command.keyword)
        guard let action = command.browserAction, !batch.results.isEmpty else { return batch }
        guard batch.results.count == 1, case .value(let value) = batch.results.first,
              let link = PluginBrowserLink(action: action, target: value.text, query: query, settings: settings)
        else { throw PluginError.output }
        return QuickSearchBatch(results: [.browser(link)])
    }

    static func batch(from data: Data, keyword: String) throws -> QuickSearchBatch {
        guard data.count <= byteLimit,
              let response = try? JSONDecoder().decode(Response.self, from: data),
              response.version == 1, response.items.count <= 12 else { throw PluginError.output }
        if let message = response.message {
            guard response.items.isEmpty, PluginManifest.isLine(message, limit: 120) else { throw PluginError.output }
            return .init(notice: "/\(keyword) · \(message)")
        }
        let results: [QuickAction] = try response.items.enumerated().map { index, item in
            guard fits(item.text), PluginManifest.isText(item.text),
                  item.subtitle.map({ PluginManifest.isLine($0, limit: 80) }) ?? true else {
                throw PluginError.output
            }
            let detail = [item.subtitle, "/" + keyword].compactMap { $0 }.joined(separator: " · ")
            let title = item.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .joined(separator: " ")
            let summary = title.count > 100 ? String(title.prefix(99)) + "…" : title
            return .value(QuickValue(text: item.text, icon: .system("puzzlepiece.extension"), description: summary,
                                     detail: detail, resultID: "\(keyword).\(index)"))
        }
        return .init(results: results)
    }

    @concurrent
    static func exchange(executable: URL, input: Data, timeout: Duration = .seconds(2)) async throws -> Data {
        guard input.count <= byteLimit else { throw PluginError.input }
        try Task.checkCancellation()
        let stdin = Pipe()
        let stdout = Pipe()
        let writer = stdin.fileHandleForWriting
        let reader = stdout.fileHandleForReading
        let descriptor = reader.fileDescriptor
        let writeDescriptor = writer.fileDescriptor
        defer { try? reader.close(); try? writer.close() }
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writeDescriptor, F_SETFL, O_NONBLOCK) != -1,
              fcntl(writeDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw PluginError.execution }

        let child = Process()
        child.executableURL = executable
        child.currentDirectoryURL = executable.deletingLastPathComponent()
        child.environment = ["LANG": "en_US.UTF-8"]
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        let deadline = ContinuousClock.now + timeout
        do { try child.run() } catch { throw PluginError.execution }
        defer {
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }

        var output = Data()
        var written = 0
        var finishedWriting = false
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw PluginError.timeout }
            // Drain output while sending input. A Unicode request can be larger than a pipe buffer.
            if written < input.count {
                let count = input.withUnsafeBytes {
                    Darwin.write(writeDescriptor, $0.baseAddress?.advanced(by: written), $0.count - written)
                }
                if count > 0 { written += count }
                if count < 0 && errno != EAGAIN && errno != EINTR { throw PluginError.execution }
            }
            if !finishedWriting && written == input.count {
                try writer.close()
                finishedWriting = true
            }
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 {
                guard output.count + count <= byteLimit else { throw PluginError.output }
                output.append(contentsOf: buffer.prefix(count))
                continue
            }
            if count == 0 && !child.isRunning { break }
            if count < 0 && errno != EAGAIN && errno != EINTR { throw PluginError.execution }
            try await Task.sleep(for: .milliseconds(8))
        }
        guard finishedWriting, child.terminationReason == .exit, child.terminationStatus == 0 else {
            throw PluginError.execution
        }
        return output
    }
}

@MainActor
final class ExternalCommandProvider: QuickSearchProvider {
    private let plugin: ExternalPlugin
    private let directory: URL
    private var task: Task<Void, Never>?

    init(_ plugin: ExternalPlugin, directory: URL) {
        self.plugin = plugin
        self.directory = directory
    }

    func accepts(_ term: String) -> Bool { !term.isEmpty }

    func search(_ term: String, excluding folders: [URL], settings: [String: String],
                publish: @escaping QuickSearchBatch.Publish) {
        cancelQuery()
        let parts = term.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, let command = plugin.manifest.commands.first(where: { $0.keyword == parts[0] }) else {
            publish(.init(notice: PluginError.input.localizedDescription))
            return
        }
        let query = String(parts[1])
        task = Task { [plugin, directory] in
            do {
                var batch = try await PluginProcess.run(plugin, in: directory, command: command, query: query, settings: settings)
                guard !Task.isCancelled else { return }
                if batch.results.isEmpty && batch.notice == nil {
                    batch.notice = L10n.tr("无结果。示例 %@", command.exampleCommand)
                }
                publish(batch)
            } catch {
                guard !Task.isCancelled else { return }
                publish(.init(notice: (error as? PluginError ?? .execution).localizedDescription))
            }
        }
    }

    func cancelQuery() {
        task?.cancel()
        task = nil
    }

    func stop() { cancelQuery() }
}
