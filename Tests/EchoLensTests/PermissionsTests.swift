import AVFoundation
import AppKit
import CoreAudio
import ScreenCaptureKit
import Security
import SwiftUI
import Testing
@testable import EchoLens

struct PermissionsTests {
    @Test func filePrivacySettingsOpenOnlyTheRequestedPaneWithPrivacyFallback() {
        let privacy = "x-apple.systempreferences:com.apple.preference.security"
        var visited: [String] = []
        let opened = Permissions.openPrivacySettings(.fullDiskAccess) {
            visited.append($0.absoluteString)
            return true
        }
        #expect(opened && visited == [privacy + "?Privacy_AllFiles"])
        visited.removeAll()
        let fallback = Permissions.openPrivacySettings(.filesAndFolders) {
            visited.append($0.absoluteString)
            return $0.absoluteString == privacy
        }
        #expect(fallback && visited == [privacy + "?Privacy_FilesAndFolders", privacy])
        #expect(!Permissions.openPrivacySettings(.fullDiskAccess, open: { _ in false }))
    }

    @Test func folderAccessChecksOnlyAnExistingReadableLocalDirectory() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: root) }
        let file = root.appending(path: "sample.txt")
        try Data().write(to: file)
        let link = root.appending(path: "shortcut")
        try manager.createSymbolicLink(at: link, withDestinationURL: root)
        try await Permissions.requestSearchAccess(to: root)
        let remote = try #require(URL(string: "https://example.org/"))
        for target in [file, link, remote, root.appending(path: "missing")] {
            await #expect(throws: POSIXError.self) { try await Permissions.requestSearchAccess(to: target) }
        }
        if getuid() != 0 {
            try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            await #expect(throws: POSIXError(.EACCES)) { try await Permissions.requestSearchAccess(to: root) }
        }
    }

    @MainActor
    @Test func draggingApplicationPublishesFileURLWithoutOpeningSettings() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let url = root.appending(path: "Test Folder/回声 EchoLens.app", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var clicks = 0
        let source = ApplicationDragSource(url: url, icon: NSImage(size: NSSize(width: 48, height: 48))) {
            clicks += 1
        }
        let item = source.draggingItem(at: CGPoint(x: 100, y: 80))
        #expect(item.draggingFrame == CGRect(x: 76, y: 56, width: 48, height: 48))
        let writer = try #require(item.item as? NSPasteboardWriting)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(board.writeObjects([writer]))
        let value = try #require(board.string(forType: .fileURL))
        #expect(URL(string: value)?.path == url.path)
        #expect(clicks == 0)
    }

    @MainActor
    @Test func permissionGuideAcceptsDragsAcrossTheEntireRow() async throws {
        _ = NSApplication.shared
        let model = AnchoredRegionTranslationModel()
        model.presentCaptureIssue(.permissionRequired)
        model.cardLimit.width = AnchoredRegionTranslationView.permissionWidth
        let card = AnchoredRegionTranslationView(
            model: model, onClose: {}, onRecapture: {}, onConfirmCopyAndClose: {},
            applicationURL: URL(fileURLWithPath: "/Applications/EchoLens.app", isDirectory: true)
        )
        let host = OverlayHostingView(rootView: card)
        host.sizingOptions = []
        let panel = AnchoredRegionTranslationPanel(size: CGSize(width: model.cardLimit.width, height: 192))
        panel.contentView = host
        defer { panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        func findRow(_ view: NSView) -> ApplicationDragSource.DragView? {
            if let row = view as? ApplicationDragSource.DragView { return row }
            return view.subviews.lazy.compactMap { findRow($0) }.first
        }
        let row = try #require(findRow(host))
        #expect(row.acceptsFirstMouse(for: nil))
        #expect(!row.mouseDownCanMoveWindow)
        #expect(row.bounds.width >= 320 && row.bounds.height >= 60)
        for x in [CGFloat(24), row.bounds.midX, row.bounds.maxX - 20] {
            let point = row.convert(CGPoint(x: x, y: row.bounds.midY), to: host.superview)
            #expect(host.hitTest(point) === row)
        }
    }

    @MainActor
    @Test func permissionGuideChecksAccessWithoutStartingCapture() {
        let model = AnchoredRegionTranslationModel()
        model.presentCaptureIssue(.permissionRequired)
        #expect(model.screenAccess == .needed)
        model.screenAccess = .waiting
        model.updateScreenAccess(granted: false)
        #expect(model.screenAccess == .waiting)
        model.updateScreenAccess(granted: false, explicit: true)
        #expect(model.screenAccess == .checkFailed)
        model.updateScreenAccess(granted: true)
        #expect(model.screenAccess == .granted)
        #expect(model.mode == .permissionRequired)
        #expect(model.thumbnail == nil)
        model.presentCaptureIssue(.captureFailed)
        model.updateScreenAccess(granted: true)
        #expect(model.screenAccess == .needed)
        #expect(model.mode == .captureFailed)
    }

    @Test func permissionGuideLeavesSwitchesVisibleAcrossScreens() {
        let size = CGSize(width: 352, height: 192)
        for (x, width, origin) in [(0.0, 1440.0, 10.0), (-1440, 1440, 680), (0, 1024, 150), (1280, 800, 32)] {
            let screen = CGRect(x: x, y: 40, width: width, height: 670)
            let settings = CGRect(x: x + origin, y: 90, width: 725, height: 605)
            let guide = RegionPopoverPlacement.permissionGuide(size: size, beside: settings, in: screen)
            #expect(screen.contains(guide))
            #expect(!guide.intersects(CGRect(x: settings.maxX - 80, y: settings.minY, width: 80, height: settings.height)))
            if width >= 1440 { #expect(!guide.intersects(settings)) }
            #expect(guide.size == size)
        }
    }

    @Test func screenCaptureChecksAccessBeforePromptingAndRechecksOnRetry() {
        var granted = false
        var requests = 0
        func attempt() -> Bool {
            Permissions.requestScreenCapture(preflight: { granted }, request: {
                requests += 1
                return false
            })
        }

        #expect(!attempt())
        granted = true
        #expect(attempt())
        #expect(requests == 1)
        granted = false
        #expect(!attempt())
        #expect(requests == 2)
        #expect(Permissions.requestScreenCapture(preflight: { granted }, request: {
            granted = true
            return false
        }))
        #expect(Permissions.requestScreenCapture(preflight: { false }, request: { true }))
    }

    @MainActor
    @Test func screenCaptureDistinguishesDenialFromCancellationAndDisplayFailures() {
        func streamError(_ code: SCStreamError.Code) -> NSError {
            NSError(domain: SCStreamError.errorDomain, code: code.rawValue)
        }
        #expect(RegionCaptureController.captureFailureMode(for: streamError(.userDeclined)) == .permissionRequired)
        #expect(RegionCaptureController.captureFailureMode(for: streamError(.userStopped)) == nil)
        #expect(RegionCaptureController.captureFailureMode(for: CancellationError()) == nil)
        for code in [SCStreamError.Code.noDisplayList, .noCaptureSource, .missingEntitlements, .failedToStart] {
            #expect(RegionCaptureController.captureFailureMode(for: streamError(code)) == .captureFailed)
        }
        let unrelated = NSError(domain: "other", code: SCStreamError.Code.userDeclined.rawValue)
        #expect(RegionCaptureController.captureFailureMode(for: unrelated) == .captureFailed)
    }

    @Test func microphonePromptsOnlyWhileUndecided() async {
        var requests = 0
        func attempt(_ status: AVAuthorizationStatus, answer: Bool = false) async -> Bool {
            await Permissions.requestMicrophone(status: status, request: {
                requests += 1
                return answer
            })
        }
        #expect(await attempt(.authorized))
        #expect(await !attempt(.restricted))
        #expect(await !attempt(.denied))
        #expect(requests == 0)
        #expect(await !attempt(.notDetermined))
        #expect(await attempt(.notDetermined, answer: true))
        #expect(requests == 2)
    }

    @Test func audioIssuesOfferOnlyApplicablePrivacySettings() {
        #expect(AudioSourceIssue.microphoneAccess(.denied).privacyPane == .microphone)
        #expect(AudioSourceIssue.microphoneAccess(.restricted).privacyPane == nil)
        #expect(AudioSourceIssue.systemAudioAccess.privacyPane == .systemAudio)
        #expect(AudioSourceIssue.failure("设备未连接").privacyPane == nil)
        let permission = CoreAudioUtil.makeError(status: kAudioDevicePermissionsError, operation: "test", message: "")
        let device = CoreAudioUtil.makeError(status: kAudioHardwareBadDeviceError, operation: "test", message: "")
        #expect(CoreAudioUtil.isPermissionError(permission))
        #expect(!CoreAudioUtil.isPermissionError(device))
        #expect(!CoreAudioUtil.isPermissionError(NSError(domain: "other", code: permission.code)))
    }

    @Test(arguments: [errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed])
    func keychainAccessFailureWaitsForExplicitRetry(status: OSStatus) {
        let account = UUID().uuidString
        var reads = 0
        func lookup(_ account: String) -> (OSStatus, Data?) {
            reads += 1
            return reads == 1 ? (status, nil) : (errSecSuccess, Data("test".utf8))
        }
        #expect(KeychainStore.get(account, lookup: lookup) == nil)
        #expect(KeychainStore.readFailed(account))
        #expect(KeychainStore.get(account, lookup: lookup) == nil)
        #expect(reads == 1)
        #expect(KeychainStore.get(account, retryIfFailed: true, lookup: lookup) == "test")
        #expect(!KeychainStore.readFailed(account))
        #expect(KeychainStore.get(account, lookup: lookup) == "test")
        #expect(reads == 2)
    }
}
