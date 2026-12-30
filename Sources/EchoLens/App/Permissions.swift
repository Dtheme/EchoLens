import AVFoundation
import AppKit
import CoreGraphics
import Darwin

enum Permissions {
    static var microphoneStatus: AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    static func requestMicrophone(
        status: AVAuthorizationStatus = microphoneStatus,
        request: () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) }
    ) async -> Bool {
        switch status {
        case .authorized: return true
        case .notDetermined: return await request()
        default: return false
        }
    }

    static var screenCaptureGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    static var applicationURL: URL? {
        let url = Bundle.main.bundleURL
        return url.pathExtension == "app" ? url : nil
    }

    static func requestScreenCapture(
        preflight: () -> Bool = CGPreflightScreenCaptureAccess,
        request: () -> Bool = CGRequestScreenCaptureAccess
    ) -> Bool {
        preflight() || request() || preflight()
    }

    @concurrent
    static func requestSearchAccess(to folder: URL) async throws {
        guard folder.isFileURL, folder.host?.isEmpty != false else { throw POSIXError(.EINVAL) }
        try folder.withUnsafeFileSystemRepresentation { path in
            guard let path else { throw POSIXError(.EINVAL) }
            // Opening the selected directory lets macOS ask for access without enumerating its contents.
            let descriptor = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            Darwin.close(descriptor)
        }
    }

    enum PrivacyPane: String {
        case microphone = "Privacy_Microphone"
        case systemAudio = "Privacy_AudioCapture"
        case screenCapture = "Privacy_ScreenCapture"
        case filesAndFolders = "Privacy_FilesAndFolders"
        case fullDiskAccess = "Privacy_AllFiles"
    }

    @discardableResult
    static func openPrivacySettings(_ pane: PrivacyPane, open: (URL) -> Bool = NSWorkspace.shared.open) -> Bool {
        let privacy = "x-apple.systempreferences:com.apple.preference.security"
        if let url = URL(string: "\(privacy)?\(pane.rawValue)"), open(url) { return true }
        guard let fallback = URL(string: privacy) else { return false }
        return open(fallback)
    }
}

enum AudioSourceIssue: LocalizedError, Equatable {
    case microphoneAccess(AVAuthorizationStatus)
    case systemAudioAccess
    case failure(String)

    var errorDescription: String? { message }

    var message: String {
        switch self {
        case .microphoneAccess(.restricted): L10n.tr("麦克风访问受系统限制，请联系设备管理员。")
        case .microphoneAccess: L10n.tr("请在「隐私与安全性 › 麦克风」中允许 EchoLens，然后重试。")
        case .systemAudioAccess: L10n.tr("无法访问系统音频，请在「隐私与安全性 › 录屏与系统录音」中检查 EchoLens 的录音权限。")
        case .failure(let message): message
        }
    }

    var privacyPane: Permissions.PrivacyPane? {
        switch self {
        case .microphoneAccess(.restricted), .failure: nil
        case .microphoneAccess: .microphone
        case .systemAudioAccess: .systemAudio
        }
    }
}
