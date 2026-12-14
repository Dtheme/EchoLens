import AVFoundation
import CoreAudio
import ScreenCaptureKit
import Security
import Testing
@testable import EchoLens

struct PermissionsTests {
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
