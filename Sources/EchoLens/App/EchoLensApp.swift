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

        Window(WindowID.readinessTitle, id: WindowID.readiness) {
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
            Button(L10n.tr("设置…")) {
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
    static let settingsTitle = L10n.tr("EchoLens 设置")
    static let historyTitle = L10n.tr("会话记录")
    static let readinessTitle = L10n.tr("会前检查")
    static let documentTranslationTitle = L10n.tr("文档与字幕翻译")

    @MainActor
    static func isSettingsWindow(_ window: NSWindow) -> Bool {
        workspaceID(of: window) == settings
    }

    @MainActor
    static func isWorkspaceWindow(_ window: NSWindow) -> Bool {
        workspaceID(of: window) != nil
    }

    @MainActor
    static func workspaceID(of window: NSWindow) -> String? {
        guard !(window is NSPanel), window.sheetParent == nil else { return nil }
        if let id = window.identifier?.rawValue, [settings, history, readiness, documentTranslation].contains(id) {
            return id
        }
        guard window.styleMask.contains(.titled) else { return nil }
        switch window.title {
        case historyTitle: return history
        case readinessTitle: return readiness
        case documentTranslationTitle, "批量翻译文件": return documentTranslation
        case settingsTitle: return settings
        default: return window.title.hasPrefix("\(settingsTitle) — ") ? settings : nil
        }
    }
}

extension NSScreen {
    static var invocationScreen: NSScreen? {
        let pointer = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(pointer) } ?? main ?? screens.first
    }
}

@MainActor private var pendingWorkspaceWindow: (id: String, task: Task<Void, Never>)?

@MainActor
func showWorkspaceWindow(_ id: String, with openWindow: OpenWindowAction) {
    pendingWorkspaceWindow?.task.cancel()
    let screen = NSScreen.invocationScreen
    let previousApp = NSWorkspace.shared.frontmostApplication
    dismissMenuBarPopover()
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    if NSApp.isHidden { NSApp.unhideWithoutActivation() }
    if let window = NSApp.windows.first(where: { WindowID.workspaceID(of: $0) == id }),
       !window.styleMask.contains(.fullScreen), !window.collectionBehavior.contains(.canJoinAllSpaces) {
        window.collectionBehavior.insert(.moveToActiveSpace)
    }

    pendingWorkspaceWindow = (id, Task { @MainActor in
        defer { if !Task.isCancelled { pendingWorkspaceWindow = nil } }
        guard let window = try? await waitForWorkspaceWindow(id, windows: { NSApp.windows }),
              !NSApp.isHidden, NSApp.isActive || NSWorkspace.shared.frontmostApplication == previousApp else { return }
        presentWorkspaceWindow(window, on: screen)

        // MenuBarExtra can return activation to the previous app after dismissal.
        do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        guard !Task.isCancelled, window.isVisible, !window.isMiniaturized, !NSApp.isHidden,
              !NSApp.isActive, NSWorkspace.shared.frontmostApplication == previousApp,
              let url = NSRunningApplication.current.bundleURL, url.pathExtension == "app" else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.addsToRecentItems = false
        let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        guard !Task.isCancelled, app == NSRunningApplication.current, window.isVisible,
              !window.isMiniaturized, !NSApp.isHidden, NSApp.isActive else { return }
        presentWorkspaceWindow(window, on: screen)
    })
    openWindow(id: id)
    NSApp.activate()
}

@MainActor
func waitForWorkspaceWindow(_ id: String, windows: () -> [NSWindow]) async throws -> NSWindow? {
    // A new SwiftUI scene may not have a visible NSWindow on the first turn.
    for delay in [0, 40, 90, 160, 300] {
        if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
        try Task.checkCancellation()
        if let window = windows().first(where: {
            ($0.isVisible || $0.isMiniaturized) && WindowID.workspaceID(of: $0) == id
        }) { return window }
    }
    return nil
}

@MainActor
private func presentWorkspaceWindow(_ window: NSWindow, on screen: NSScreen?) {
    if window.isMiniaturized { window.deminiaturize(nil) }
    if !window.styleMask.contains(.fullScreen), let visible = screen?.visibleFrame {
        let frame = workspaceWindowFrame(window.frame, minimumSize: window.minSize, in: visible)
        if window.frame != frame { window.setFrame(frame, display: true) }
    }
    if !NSApp.isActive { NSApp.activate() }
    let target = window.attachedSheet ?? window
    window.makeKeyAndOrderFront(nil)
    if target !== window { target.makeKeyAndOrderFront(nil) }
    if !NSApp.isActive { target.orderFrontRegardless() }
}

func workspaceWindowFrame(_ frame: CGRect, minimumSize: CGSize, in visible: CGRect) -> CGRect {
    guard !visible.isEmpty, !frame.isEmpty, !visible.contains(frame) else { return frame }
    let width = max(minimumSize.width, min(frame.width, visible.width))
    let height = max(minimumSize.height, min(frame.height, visible.height))
    let recenter = !visible.contains(CGPoint(x: frame.midX, y: frame.midY))
    let left = recenter ? visible.midX - width / 2 : frame.minX
    let top = recenter ? visible.midY + height / 2 : frame.maxY
    return CGRect(
        x: max(visible.minX, min(left, visible.maxX - width)),
        y: min(visible.maxY, max(top, visible.minY + height)) - height,
        width: width, height: height
    )
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor private var retentionChecks: Task<Void, Never>?
    @MainActor private var scheduledRetentionPolicy: TranscriptRetentionPolicy?
    private let lastObservedRetentionRawValue = OSAllocatedUnfairLock<String?>(initialState: nil)

    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.enqueuePluginFiles(urls)
    }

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
                  let id = WindowID.workspaceID(of: closing) else { return }
            if pendingWorkspaceWindow?.id == id {
                pendingWorkspaceWindow?.task.cancel()
                pendingWorkspaceWindow = nil
            }
            Task { @MainActor in
                guard pendingWorkspaceWindow == nil, !NSApp.windows.contains(where: { window in
                    WindowID.isWorkspaceWindow(window) && (window.isVisible || window.isMiniaturized)
                }) else { return }
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let state = AppState.shared
            if let warning = state.documentCloseWarning {
                let alert = NSAlert()
                alert.messageText = L10n.tr("退出 EchoLens")
                alert.informativeText = warning
                alert.addButton(withTitle: L10n.tr("取消"))
                alert.addButton(withTitle: L10n.tr("放弃修改并退出")).hasDestructiveAction = true
                guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
                state.documentCloseWarning = nil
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
