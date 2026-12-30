import AppKit
import Testing
@testable import EchoLens

@MainActor
struct WindowPresentationTests {
    @Test func waitsForTheVisibleSceneAndIgnoresStaleWindows() async throws {
        _ = NSApplication.shared
        func scene(_ id: String) -> NSWindow {
            let frame = CGRect(x: -30_000, y: -30_000, width: 100, height: 100)
            let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
            window.identifier = NSUserInterfaceItemIdentifier(id)
            window.alphaValue = 0
            window.isExcludedFromWindowsMenu = true
            return window
        }
        let hidden = scene(WindowID.history)
        let settings = scene(WindowID.settings)
        let history = scene(WindowID.history)
        settings.orderBack(nil)
        defer {
            settings.orderOut(nil)
            history.orderOut(nil)
        }
        var attempts = 0
        let selected = try await waitForWorkspaceWindow(WindowID.history) {
            attempts += 1
            if attempts == 2 { history.orderBack(nil) }
            return [settings, hidden, history]
        }
        #expect(attempts == 2)
        #expect(selected === history)
    }

    @Test func supersededPresentationDoesNotLookUpOrRaiseAWindow() async {
        let pending = Task { @MainActor in
            try await waitForWorkspaceWindow(WindowID.documentTranslation) {
                Issue.record("Cancelled presentation queried the window list")
                return []
            }
        }
        pending.cancel()
        await #expect(throws: CancellationError.self) { try await pending.value }
    }

    @Test func targetsOnlyTheRequestedWorkspaceScene() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: true)
        window.title = "\(WindowID.settingsTitle) — \(SettingsSection.shortcuts.title)"
        #expect(WindowID.isSettingsWindow(window))
        window.title = "批量翻译文件"
        #expect(WindowID.workspaceID(of: window) == WindowID.documentTranslation)
        window.title = "其他窗口"
        #expect(!WindowID.isWorkspaceWindow(window))
        window.identifier = NSUserInterfaceItemIdentifier(WindowID.history)
        #expect(WindowID.workspaceID(of: window) == WindowID.history)
        let panel = QuickTranslationPanel(size: CGSize(width: 620, height: 56))
        panel.title = WindowID.documentTranslationTitle
        #expect(!WindowID.isWorkspaceWindow(panel))
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.collectionBehavior.contains([.moveToActiveSpace, .fullScreenAuxiliary, .canJoinAllApplications]))
        #expect(panel.level == .floating)
    }

    @Test func preservesUsableFramesAndBringsClippedEdgesBackInside() {
        let visible = CGRect(x: -1440, y: 40, width: 1440, height: 860)
        let frame = CGRect(x: -1280, y: 70, width: 1160, height: 760)
        #expect(workspaceWindowFrame(frame, minimumSize: .zero, in: visible) == frame)
        let clipped = frame.offsetBy(dx: 150, dy: 90)
        let repaired = workspaceWindowFrame(clipped, minimumSize: .zero, in: visible)
        #expect(visible.contains(repaired))
        #expect(repaired.size == frame.size)
        #expect(repaired.maxX == visible.maxX && repaired.maxY == visible.maxY)
    }

    @Test func movesLostWindowsToTheInvokingDisplayAndKeepsTheTitleBarReachable() {
        let visible = CGRect(x: 20, y: 60, width: 1024, height: 700)
        let lost = CGRect(x: -1750, y: 150, width: 880, height: 600)
        let restored = workspaceWindowFrame(lost, minimumSize: .zero, in: visible)
        #expect(restored.size == lost.size)
        #expect(restored.midX == visible.midX && restored.midY == visible.midY)
        let oversized = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        #expect(workspaceWindowFrame(oversized, minimumSize: .zero, in: visible) == visible)
        let minimum = CGSize(width: 1100, height: 760)
        let limited = workspaceWindowFrame(oversized, minimumSize: minimum, in: visible)
        #expect(limited.size == minimum)
        #expect(limited.minX == visible.minX && limited.maxY == visible.maxY)
    }
}
