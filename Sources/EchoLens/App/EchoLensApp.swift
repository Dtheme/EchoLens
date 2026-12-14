import AppKit
import os
import SwiftUI

@main
struct EchoLensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var state = AppState.shared
    @AppStorage("lastSettingsSection") private var settingsSection = SettingsSection.general

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(settingsSection: $settingsSection)
                .environment(state)
        } label: {
            MenuBarLabel(settingsSection: $settingsSection)
                .environment(state)
        }
        .menuBarExtraStyle(.window)

        Window(WindowID.settingsTitle, id: WindowID.settings) {
            SettingsView(selection: $settingsSection)
                .environment(state)
                .navigationTitle("\(WindowID.settingsTitle) — \(settingsSection.title)")
        }
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 812, height: 664)
        .windowResizability(.contentSize)
        .defaultPosition(.center)
        .commands {
            WorkspaceSettingsCommands()
        }

        Window(WindowID.historyTitle, id: WindowID.history) {
            HistoryView()
                .environment(state)
        }
        .defaultLaunchBehavior(.suppressed)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1100, height: 720)
        .defaultPosition(.center)

        Window("会前检查", id: WindowID.readiness) {
            SessionReadinessView(settingsSection: $settingsSection)
                .environment(state)
        }
        .defaultLaunchBehavior(UserDefaults.standard.bool(forKey: SessionReadinessView.seenKey) ? .suppressed : .presented)
        .defaultSize(width: 584, height: 520)
        .defaultPosition(.center)

        Window(WindowID.documentTranslationTitle, id: WindowID.documentTranslation) {
            DocumentTranslationView()
                .environment(state)
        }
        .defaultLaunchBehavior(.suppressed)
        .windowToolbarStyle(.unified)
        .defaultSize(width: 1160, height: 760)
        .defaultPosition(.center)
    }
}

private struct WorkspaceSettingsCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                showWorkspaceWindow(WindowID.settings, with: openWindow)
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}

enum WindowID {
    static let settings = "settings"
    static let history = "history"
    static let readiness = "session-readiness"
    static let documentTranslation = "document-translation"
    static let settingsTitle = "EchoLens 设置"
    static let historyTitle = "会话记录"
    static let documentTranslationTitle = "文档与字幕翻译"

    @MainActor
    static func isSettingsWindow(_ window: NSWindow) -> Bool {
        window.title == settingsTitle || window.title.hasPrefix("\(settingsTitle) — ")
    }

    @MainActor
    static func isWorkspaceWindow(_ window: NSWindow) -> Bool {
        guard !(window is NSPanel), window.styleMask.contains(.titled) else { return false }
        return isSettingsWindow(window)
            || [historyTitle, "会前检查", documentTranslationTitle, "批量翻译文件"].contains(window.title)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor private var retentionChecks: Task<Void, Never>?
    @MainActor private var scheduledRetentionPolicy: TranscriptRetentionPolicy?
    private let lastObservedRetentionRawValue = OSAllocatedUnfairLock<String?>(initialState: nil)

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let savedRetention = UserDefaults.standard.string(forKey: TranscriptRetentionPolicy.preferenceKey)
        lastObservedRetentionRawValue.withLock { $0 = savedRetention }
        NotificationCenter.default.addObserver(self, selector: #selector(windowDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(retentionPreferencesDidChange(_:)),
                                               name: UserDefaults.didChangeNotification, object: UserDefaults.standard)
        MainActor.assumeIsolated {
            SessionController.shared.bootstrap()
            OverlayController.shared.install()
            HotkeyManager.shared.onQuickTranslation = { QuickTranslationController.shared.toggle() }
            HotkeyManager.shared.onRegionQuickTranslation = { RegionCaptureController.shared.toggleCapture() }
            HotkeyManager.shared.registerDefaults()
            EchoLensUpdates.checkOnLaunch()
            scheduleRetentionChecks()
        }
    }

    @objc private func retentionPreferencesDidChange(_ notification: Notification) {
        let current = UserDefaults.standard.string(forKey: TranscriptRetentionPolicy.preferenceKey)
        let changed = lastObservedRetentionRawValue.withLock { last -> Bool in
            guard last != current else { return false }
            last = current
            return true
        }
        guard changed else { return }
        Task { @MainActor [weak self] in self?.scheduleRetentionChecks() }
    }

    @MainActor
    private func scheduleRetentionChecks() {
        let saved = UserDefaults.standard.string(forKey: TranscriptRetentionPolicy.preferenceKey)
        let policy = saved.flatMap(TranscriptRetentionPolicy.init(rawValue:)) ?? .forever
        guard policy != scheduledRetentionPolicy else { return }
        scheduledRetentionPolicy = policy
        retentionChecks?.cancel()
        guard policy != .forever else {
            retentionChecks = nil
            return
        }
        retentionChecks = Task {
            repeat {
                do {
                    _ = try await TranscriptLog.shared.applyRetention(policy)
                } catch is CancellationError {
                    return
                } catch {
                    EchoLog.session.error("Transcript retention check failed: \(error.localizedDescription, privacy: .private)")
                }
                do { try await Task.sleep(for: .seconds(86_400)) }
                catch { return }
            } while !Task.isCancelled
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        MainActor.assumeIsolated {
            SessionController.shared.refreshMicrophoneAccess()
            EchoLensUpdates.checkOnLaunch()
        }
    }

    @objc private func windowDidBecomeKey(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let window = notification.object as? NSWindow,
                  WindowID.isWorkspaceWindow(window), NSApp.activationPolicy() != .regular else { return }
            NSApp.setActivationPolicy(.regular)
        }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        MainActor.assumeIsolated {
            guard let closing = notification.object as? NSWindow,
                  WindowID.isWorkspaceWindow(closing) else { return }
            Task { @MainActor in
                guard !NSApp.windows.contains(where: { window in
                    window !== closing && WindowID.isWorkspaceWindow(window)
                        && (window.isVisible || window.isMiniaturized)
                }) else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let state = AppState.shared
            if state.hasUnexportedDocumentEdits {
                let alert = NSAlert()
                alert.messageText = "文档译文有尚未导出的校订"
                alert.informativeText = "退出后将丢失这些修改。"
                alert.addButton(withTitle: "取消")
                alert.addButton(withTitle: "放弃修改并退出")
                guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
                state.hasUnexportedDocumentEdits = false
            }
            guard state.isRunning || state.isStarting || state.isStopping else { return .terminateNow }
            Task { @MainActor in
                await SessionController.shared.stop()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            retentionChecks?.cancel()
            TranscriptLog.shared.endSession()
        }
    }
}
