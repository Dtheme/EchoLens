import AppKit
import Foundation
import os

private final class UpdatesManifestDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let maxBytes: Int
    private let state = OSAllocatedUnfairLock(initialState: (received: 0, exceeded: false))

    init(maxBytes: Int) {
        self.maxBytes = maxBytes
    }

    var didExceedLimit: Bool {
        state.withLock { $0.exceeded }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let original = task.originalRequest?.url,
              let to = request.url,
              EchoLensUpdates.isSecure(to),
              original.host?.lowercased() == to.host?.lowercased(),
              (original.port ?? 443) == (to.port ?? 443) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        if let http = response as? HTTPURLResponse, http.expectedContentLength > Int64(maxBytes) {
            state.withLock { $0.exceeded = true }
            completionHandler(.cancel)
            return
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let shouldCancel = state.withLock { state -> Bool in
            let (next, overflow) = state.received.addingReportingOverflow(data.count)
            if overflow || next > maxBytes {
                state.exceeded = true
                return true
            }
            state.received = next
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }
}

@MainActor
enum EchoLensUpdates {
    static let autoCheckKey = "automaticallyCheckForEchoLensUpdates"
    private static let lastCheckKey = "lastEchoLensUpdateCheck"
    private static let maxManifestBytes = 65_536
    private static let failedAutoCheckBackoff: Duration = .seconds(15 * 60)
    private static var isChecking = false
    private static var lastFailedAutoCheck: ContinuousClock.Instant?

    private struct Release: Decodable {
        let bundleIdentifier: String
        let version: String
        let build: Int
        let downloadPage: URL
    }

    private enum UpdateError: LocalizedError {
        case unavailable, invalidRelease

        var errorDescription: String? {
            switch self {
            case .unavailable: L10n.tr("暂时无法读取更新信息。")
            case .invalidRelease: L10n.tr("更新信息格式无效。")
            }
        }
    }

    private static func configuredURL(_ key: String) -> URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              let url = URL(string: value), isSecure(url) else { return nil }
        return url
    }

    static var isConfigured: Bool {
        configuredURL("EchoLensUpdateManifestURL") != nil && configuredURL("EchoLensReleasePage") != nil
    }

    static func checkOnLaunch() {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: autoCheckKey),
              Date.now.timeIntervalSince1970 - defaults.double(forKey: lastCheckKey) >= 86_400 else { return }
        if let lastFailed = lastFailedAutoCheck,
           lastFailed.duration(to: .now) < failedAutoCheckBackoff {
            return
        }
        check(interactive: false)
    }

    static func checkForUpdates() { check(interactive: true) }

    private static func check(interactive: Bool) {
        guard !isChecking, let manifestURL = configuredURL("EchoLensUpdateManifestURL"),
              let releasePage = configuredURL("EchoLensReleasePage") else { return }
        isChecking = true
        Task {
            defer { isChecking = false }
            do {
                let release = try await fetchRelease(from: manifestURL, releasePage: releasePage)
                lastFailedAutoCheck = nil
                UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: lastCheckKey)
                let current = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0
                if release.build > current {
                    if !interactive && (AppState.shared.isRunning || AppState.shared.isStarting) {
                        AppState.shared.statusMessage = L10n.tr("EchoLens %@ 已发布，可在设置 › 通用中检查更新。", release.version)
                    } else {
                        showUpdate(release)
                    }
                } else if interactive {
                    showMessage(L10n.tr("已是最新版本"), detail: L10n.tr("当前版本已更新到最新。"))
                }
            } catch {
                if interactive {
                    showMessage(L10n.tr("无法检查更新"), detail: error.localizedDescription)
                } else {
                    lastFailedAutoCheck = .now
                }
            }
        }
    }

    private static func fetchRelease(from url: URL, releasePage: URL) async throws -> Release {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        let delegate = UpdatesManifestDelegate(maxBytes: maxManifestBytes)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let payload: Data
        let response: URLResponse
        do {
            (payload, response) = try await session.data(for: URLRequest(url: url), delegate: delegate)
        } catch {
            if delegate.didExceedLimit { throw UpdateError.invalidRelease }
            throw error
        }
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let finalURL = http.url, isSecure(finalURL), finalURL.host?.lowercased() == url.host?.lowercased(),
              (finalURL.port ?? 443) == (url.port ?? 443),
              http.expectedContentLength <= Int64(maxManifestBytes) else { throw UpdateError.unavailable }
        guard payload.count <= maxManifestBytes else { throw UpdateError.invalidRelease }
        guard let release = try? JSONDecoder().decode(Release.self, from: payload),
              release.bundleIdentifier == Bundle.main.bundleIdentifier,
              release.build > 0, !release.version.isEmpty,
              isAllowedDownloadPage(release.downloadPage, releasePage: releasePage) else {
            throw UpdateError.invalidRelease
        }
        return release
    }

    private static func isAllowedDownloadPage(_ url: URL, releasePage: URL) -> Bool {
        guard isSecure(url),
              url.host?.lowercased() == releasePage.host?.lowercased(),
              (url.port ?? 443) == (releasePage.port ?? 443) else {
            return false
        }
        if url == releasePage { return true }
        let basePath = releasePage.path()
        let candidatePath = url.path()
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        return candidatePath == basePath || candidatePath.hasPrefix(prefix)
    }

    nonisolated fileprivate static func isSecure(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    private static func showUpdate(_ release: Release) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("EchoLens %@ 已发布", release.version)
        alert.addButton(withTitle: L10n.tr("打开发行页面"))
        alert.addButton(withTitle: L10n.tr("稍后"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.downloadPage) }
    }

    private static func showMessage(_ title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L10n.tr("好"))
        alert.runModal()
    }
}
