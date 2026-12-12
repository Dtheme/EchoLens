import AppKit
import Foundation
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct MenuBarPanelSnapshotTests {
    @Test func statusTracksUsableInputsAndRecovery() throws {
        let suite = "EchoLensTests.Status.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        #expect(MenuBarSessionStatus(state) == .idle)
        state.micEnabled = false
        state.systemEnabled = false
        #expect(MenuBarSessionStatus(state) == .noInput)
        state.isRunning = true
        state.micEnabled = true
        state.systemEnabled = true
        state.audioSourceIssues[.system] = "中断"
        #expect(MenuBarSessionStatus(state) == .running)
        state.micEnabled = false
        #expect(MenuBarSessionStatus(state) == .interrupted)
        state.audioSourcesRecovering.insert(.system)
        #expect(MenuBarSessionStatus(state) == .recovering)
        state.systemEnabled = false
        #expect(MenuBarSessionStatus(state) == .noInput)
        state.isCapturePaused = true
        #expect(MenuBarSessionStatus(state) == .paused)
        state.isStopping = true
        #expect(MenuBarSessionStatus(state) == .stopping)
    }

    @Test func rendersLightAndDarkMenuBarSnapshotsWhenEnabled() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_PANEL_SNAPSHOT"] else { return }

        _ = NSApplication.shared
        let outDir = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let suite = "EchoLensTests.MenuBarPanel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)

        state.currentRoute = .speakers(name: "MacBook Pro 扬声器")
        try await renderSnapshots(for: state, scenario: "idle", in: outDir)

        state.isStarting = true
        try await renderSnapshots(for: state, scenario: "starting", in: outDir)
        state.isStarting = false

        state.isRunning = true
        try await renderSnapshots(for: state, scenario: "listening", in: outDir)

        state.micLevel = 0.62
        state.systemLevel = 0.35
        insertCaption(
            "Good design is as little design as possible.",
            translation: "好的设计，是尽可能少的设计。",
            isFinal: false,
            into: state
        )
        try await renderSnapshots(for: state, scenario: "running", in: outDir)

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
        try await renderSnapshots(for: state, scenario: "paused", in: outDir)

        state.isCapturePaused = false
        state.systemLevel = 0
        state.systemAudioAppBundleID = "com.example.meeting"
        state.systemSpeakerName = "林晓"
        state.currentRoute = .headphones(name: "Studio Wireless Headphones — Conference Room 2")
        state.audioSourceIssues[.system] = "系统音频输入已中断。请检查播放设备后重试。"
        try await renderSnapshots(for: state, scenario: "warning", in: outDir)

        let model = QuickTranslationModel(state: state, translate: { _, _, _, engine in
            .init(text: "我们今天能分享新的时间表吗？", source: .english, target: .chinese, engine: engine)
        })
        func captureQuick(_ scenario: String) async throws {
            for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                try await renderSnapshot(
                    QuickTranslationView(model: model, onClose: {}).frame(width: 620),
                    width: 620, appearanceName: appearance,
                    to: outDir.appendingPathComponent("quick_\(scenario)_\(suffix).png")
                )
            }
        }
        try await captureQuick("idle")
        model.didPaste("Can we share the new timeline today?")
        let deadline = ContinuousClock.now + .seconds(2)
        while model.isTranslating && ContinuousClock.now < deadline { await Task.yield() }
        try #require(model.result != nil)
        try await captureQuick("result")
        model.clear()
        try await captureQuick("undo")
        model.input = String(repeating: "word ", count: 650)
        try await captureQuick("limit")

        let workspace = AppState(defaults: defaults)
        workspace.quickSourceLanguage = .english
        workspace.quickTargetLanguage = .chinese
        let example = "The discount increased from 12% to 18%."
        let check = QuickTranslationModel(state: workspace, translate: { _, _, _, engine in
            .init(text: "折扣从 12% 提高到了 80%。", source: .english, target: .chinese, engine: engine)
        })
        check.didPaste(example)
        try workspace.quickPhrasebook.save(
            .init(text: "引き続きよろしくお願いします。", source: .japanese, target: .chinese),
            translation: "接下来也请多关照。"
        )
        try workspace.quickPhrasebook.save(
            .init(text: "会议纪要", source: .chinese, target: .english), translation: "Meeting minutes"
        )
        try workspace.quickPhrasebook.save(
            .init(text: "Push the changes", source: .english, target: .chinese), translation: "推送更改"
        )
        let saved = QuickTranslationModel(state: workspace)
        saved.didPaste("Push the changes")
        let region = AnchoredRegionTranslationModel(state: workspace)
        region.sourceText = "Push the changes"
        region.isSourceDrawerExpanded = true
        region.translateEditedTextNow()
        let end = ContinuousClock.now + .seconds(2)
        while (saved.isTranslating || check.isTranslating || region.isTranslating), ContinuousClock.now < end {
            await Task.yield()
        }
        try #require(saved.result?.isSavedPhrase == true && check.result != nil && region.result?.isSavedPhrase == true)
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            try await renderSnapshot(
                QuickTranslationView(model: check, onClose: {}).frame(width: 620),
                width: 620, appearanceName: appearance, to: outDir.appendingPathComponent("quick_review_\(suffix).png")
            )
            try await renderSnapshot(
                QuickTranslationView(model: saved, onClose: {}).frame(width: 620),
                width: 620, appearanceName: appearance, to: outDir.appendingPathComponent("quick_saved_\(suffix).png")
            )
            try await renderSnapshot(
                AnchoredRegionTranslationView(model: region, onClose: {}, onRecapture: {}, onConfirmCopyAndClose: {}),
                width: 480, appearanceName: appearance, to: outDir.appendingPathComponent("region_\(suffix).png")
            )
            try await renderSnapshot(
                SavedPhrasesView(book: workspace.quickPhrasebook), width: 540, appearanceName: appearance,
                to: outDir.appendingPathComponent("phrases_\(suffix).png")
            )
            try await renderSnapshot(
                DocumentTranslationView().environment(workspace).frame(width: 920, height: 620),
                width: 920, appearanceName: appearance,
                to: outDir.appendingPathComponent("documents_\(suffix).png")
            )
            try await renderSnapshot(
                SettingsView(selection: .constant(.appearance)).environment(workspace).frame(width: 812, height: 664),
                width: 812, appearanceName: appearance,
                to: outDir.appendingPathComponent("appearance_\(suffix).png")
            )
        }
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

    private func renderSnapshots(for state: AppState, scenario: String, in directory: URL) async throws {
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            try await renderSnapshot(
                MenuBarView(settingsSection: .constant(.general)).environment(state),
                width: EchoTheme.popoverWidth, appearanceName: appearance,
                to: directory.appendingPathComponent("menubar_\(scenario)_\(suffix).png")
            )
        }
    }

    private func renderSnapshot(_ view: some View, width: CGFloat, appearanceName: NSAppearance.Name, to url: URL) async throws {
        let colorScheme: ColorScheme = appearanceName == .darkAqua ? .dark : .light
        let hosting = NSHostingView(
            rootView: view
                .environment(\.colorScheme, colorScheme)
                .background(Color(nsColor: .windowBackgroundColor))
        )
        hosting.appearance = NSAppearance(named: appearanceName)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: 800),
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

        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 800)
        hosting.layoutSubtreeIfNeeded()

        // Let AppKit report the text editor height back to SwiftUI before capture.
        await Task.yield()
        hosting.layoutSubtreeIfNeeded()
        let fitting = hosting.fittingSize
        let targetSize = NSSize(width: width, height: max(56, ceil(fitting.height)))
        window.setContentSize(targetSize)
        hosting.frame = NSRect(origin: .zero, size: targetSize)
        hosting.layoutSubtreeIfNeeded()

        let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try data.write(to: url, options: .atomic)
    }
}
