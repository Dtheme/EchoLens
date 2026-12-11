import AppKit
import Foundation
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct MenuBarPanelSnapshotTests {
    @Test func rendersLightAndDarkMenuBarSnapshotsWhenEnabled() throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_PANEL_SNAPSHOT"] else { return }

        _ = NSApplication.shared
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let suite = "EchoLensTests.MenuBarPanel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)

        state.currentRoute = .speakers(name: "MacBook Pro 扬声器")
        try renderSnapshots(for: state, scenario: "idle", in: outDir)

        state.isStarting = true
        try renderSnapshots(for: state, scenario: "starting", in: outDir)
        state.isStarting = false

        state.isRunning = true
        try renderSnapshots(for: state, scenario: "listening", in: outDir)

        state.micLevel = 0.62
        state.systemLevel = 0.35
        insertCaption(
            "Good design is as little design as possible.",
            translation: "好的设计，是尽可能少的设计。",
            isFinal: false,
            into: state
        )
        try renderSnapshots(for: state, scenario: "running", in: outDir)

        state.isCapturePaused = true
        state.micEnabled = false
        insertCaption(
            "Could you share the revised timeline after the call?",
            translation: "通话结束后，可以把更新后的时间表发给我们吗？",
            isFinal: true,
            into: state
        )
        insertCaption(
            "I’ll include the remaining milestones and owners.",
            translation: "我会附上剩余的里程碑和负责人。",
            isFinal: true,
            into: state
        )
        try renderSnapshots(for: state, scenario: "paused", in: outDir)

        state.isCapturePaused = false
        state.systemLevel = 0
        state.systemAudioAppBundleID = "com.example.meeting"
        state.systemSpeakerName = "林晓"
        state.currentRoute = .headphones(name: "Studio Wireless Headphones — Conference Room 2")
        state.audioSourceIssues[.system] = "系统音频输入已中断。请检查播放设备后重试。"
        try renderSnapshots(for: state, scenario: "warning", in: outDir)
    }

    private func insertCaption(_ original: String, translation: String, isFinal: Bool, into state: AppState) {
        let sampleID = UUID()
        state.captions.upsert(
            source: .system,
            speaker: "发言者 B",
            event: TranscriptEvent(
                segmentID: sampleID,
                text: original,
                isFinal: isFinal,
                language: .english
            ),
            target: .chinese
        )
        state.captions.setTranslation(
            translation,
            engine: TranslationEngine.apple.displayName,
            for: sampleID
        )
    }

    private func renderSnapshots(for state: AppState, scenario: String, in directory: URL) throws {
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            try renderSnapshot(
                for: state,
                appearanceName: appearance,
                to: directory.appendingPathComponent("menubar_\(scenario)_\(suffix).png")
            )
        }
    }

    private func renderSnapshot(for state: AppState, appearanceName: NSAppearance.Name, to url: URL) throws {
        let colorScheme: ColorScheme = appearanceName == .darkAqua ? .dark : .light
        let hosting = NSHostingView(
            rootView: MenuBarView(settingsSection: .constant(.general))
                .environment(state)
                .environment(\.colorScheme, colorScheme)
                .background(Color(nsColor: .windowBackgroundColor))
        )
        hosting.appearance = NSAppearance(named: appearanceName)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: EchoTheme.popoverWidth, height: 800),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: appearanceName)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = hosting
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        hosting.frame = NSRect(x: 0, y: 0, width: EchoTheme.popoverWidth, height: 800)
        hosting.layoutSubtreeIfNeeded()

        let fitting = hosting.fittingSize
        let targetSize = NSSize(width: EchoTheme.popoverWidth, height: max(100, ceil(fitting.height)))
        window.setContentSize(targetSize)
        hosting.frame = NSRect(origin: .zero, size: targetSize)
        hosting.layoutSubtreeIfNeeded()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
    }
}
