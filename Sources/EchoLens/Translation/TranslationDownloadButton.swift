import AppKit
import SwiftUI
import Translation

/// A compact control for the Settings window that shows the install status of an Apple
/// Translation language pair and, when tapped, triggers the system download sheet via
/// `.translationTask(configuration)` + `session.prepareTranslation()`.
/// Shows: "已安装 ✓" / "下载" button / "不支持".
struct TranslationDownloadButton: View {
    let from: SpeechLanguage
    let to: SpeechLanguage

    @State private var status: AppleTranslator.PairStatus?
    @State private var configuration: TranslationSession.Configuration?
    @State private var isPreparing = false
    @State private var errorMessage: String?

    private var pairTaskID: String {
        "\(from.rawValue)->\(to.rawValue)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent("\(from.displayName) → \(to.displayName)") {
                statusControl
            }
            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .task(id: pairTaskID) {
            configuration = nil
            errorMessage = nil
            isPreparing = false
            await refreshStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: .echoLensTranslationStatusChanged)) { _ in
            Task { await refreshStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { notification in
            guard !(notification.object is NSPanel) else { return }
            Task { await refreshStatus() }
        }
        .translationTask(configuration) { session in
            do {
                try await session.prepareTranslation()
            } catch is CancellationError {
                // User dismissed the system sheet.
            } catch {
                let nsError = error as NSError
                if nsError.domain != NSCocoaErrorDomain || nsError.code != NSUserCancelledError {
                    await MainActor.run { errorMessage = error.localizedDescription }
                }
                NSLog("[EchoLens][Translation] prepareTranslation error: %@", error.localizedDescription)
            }
            await refreshStatus()
            await MainActor.run {
                isPreparing = false
                NotificationCenter.default.post(name: .echoLensTranslationStatusChanged, object: nil)
            }
        }
    }

    @ViewBuilder
    private var statusControl: some View {
        switch status {
        case .installed:
            Label(L10n.tr("已安装"), systemImage: "checkmark")
        case .downloadable:
            if isPreparing {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text(L10n.tr("下载中…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button(L10n.tr("下载")) {
                    triggerDownload()
                }
                .buttonStyle(EchoButtonStyle())
                .controlSize(.small)
            }
        case .unsupported:
            Text(L10n.tr("不支持"))
                .font(.callout)
                .foregroundStyle(.secondary)
        case nil:
            ProgressView()
                .controlSize(.small)
        }
    }

    private func triggerDownload() {
        errorMessage = nil
        isPreparing = true
        NSApp.activate()
        if configuration == nil {
            configuration = TranslationSession.Configuration(
                source: from.translationLanguage,
                target: to.translationLanguage
            )
        } else {
            configuration?.invalidate()
        }
    }

    @MainActor
    private func refreshStatus() async {
        let latest = await AppleTranslator.status(from: from, to: to)
        if let status, status != latest {
            LanguageCapabilities.invalidateAppleStatusCache()
        }
        status = latest
    }
}

extension Notification.Name {
    static let echoLensTranslationStatusChanged = Notification.Name("EchoLensTranslationStatusChanged")
}
