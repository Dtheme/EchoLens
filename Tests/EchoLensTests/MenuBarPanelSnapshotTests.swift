import AppKit
import Foundation
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct MenuBarPanelSnapshotTests {
    @Test func shortcutHintsFollowRowHoverAndKeepTheirSpace() throws {
        _ = NSApplication.shared
        func image(_ value: String, hover: Bool, enabled: Bool = true) throws -> CGImage {
            let view = PanelShortcut(value: value)
                .modifier(PanelControlSurface(cornerRadius: 4, isHovered: hover))
                .disabled(!enabled)
            return try #require(ImageRenderer(content: view).cgImage)
        }
        func pixels(_ value: String, hover: Bool, enabled: Bool = true) throws -> Data {
            let result = try image(value, hover: hover, enabled: enabled)
            return try #require(result.dataProvider?.data) as Data
        }
        let plain = try image("⌘Q", hover: false)
        let hovered = try image("⌘Q", hover: true)
        #expect(plain.width == hovered.width && plain.height == hovered.height)
        #expect(try pixels("⌘1", hover: false) == pixels("⌘2", hover: false))
        #expect(try pixels("⌘1", hover: true) != pixels("⌘2", hover: true))
        #expect(try pixels("⌘1", hover: true, enabled: false) == pixels("⌘2", hover: true, enabled: false))
    }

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
        state.audioSourceIssues[.microphone] = .microphoneAccess(.denied)
        #expect(MenuBarSessionStatus(state) == .running)
        state.audioSourceIssues[.system] = .systemAudioAccess
        #expect(MenuBarSessionStatus(state) == .interrupted)
        state.audioSourceIssues[.microphone] = nil
        state.audioSourceIssues[.system] = .failure("中断")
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

    @Test func rendersCaptureIssuesWhenEnabled() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_PANEL_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let model = AnchoredRegionTranslationModel()
        let fixture = ProcessInfo.processInfo.environment["ECHOLENS_PERMISSION_FIXTURE"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        }
        for state in [AnchoredRegionTranslationModel.ScreenAccess.needed, .waiting, .checkFailed, .granted, nil] {
            model.presentCaptureIssue(state == nil ? .captureFailed : .permissionRequired)
            model.cardLimit.width = state == nil ? AnchoredRegionTranslationView.cardWidth : AnchoredRegionTranslationView.permissionWidth
            if let state { model.screenAccess = state }
            let card = AnchoredRegionTranslationView(
                model: model, onClose: {}, onRecapture: {}, onConfirmCopyAndClose: {},
                applicationURL: fixture ?? Permissions.applicationURL
            )
            let name = state == .needed ? "permissionRequired" : state.map { "permission-\($0)" } ?? "captureFailed"
            for (appearance, suffix) in [(NSAppearance.Name.aqua, ""), (.darkAqua, "-dark")] {
                try await renderSnapshot(
                    card, width: model.cardLimit.width, appearanceName: appearance,
                    to: output.appendingPathComponent("\(name)\(suffix).png")
                )
            }
        }
    }

    @Test func rendersDocumentReaderWhenEnabled() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_DOCUMENT_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "EchoLensTests.DocumentReader.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)

        typealias Document = DocumentTranslationView.QueuedDocument
        func document(_ name: String, format: TranslationDocumentFormat, text: String,
                      translations: [String]) throws -> Document {
            var ast = try TranslationDocumentAST.parse(text: text, format: format)
            #expect(ast.segments.count == translations.count)
            for (id, translation) in translations.enumerated() {
                ast.applyEngineTranslation(translation, forSegmentID: id)
            }
            return Document(
                url: output.appendingPathComponent(name), format: format, exportFormat: format.defaultExportFormat,
                ast: ast, isParsing: false, completedSegments: ast.segments.count,
                resolvedPairLabel: "\(SpeechLanguage.english.compactSymbol) → \(SpeechLanguage.chinese.compactSymbol)",
                translationTarget: .chinese, isTranslated: true
            )
        }

        let chapter = try document("沿岸手记.md", format: .md, text: """
        # Chapter 8 · The Rain Nobody Forecast

        **West Pier, early September**

        The first drop landed on the only blank square in my notebook. I had left it for the time of the morning ferry, which was already ten minutes late.

        Across the water, the last few houses on the island faded from view. The postman rolled his bicycle under the awning, took a dry handkerchief from his pocket and tied it over the bell.

        “It rings all the way home if it gets wet,” he said.

        ## The missing hour

        Inside the ticket office, a little printer spat out the weather report. The line for seven o’clock read `RAIN=0`. A thin stream of water ran down the wall behind it.

        I asked the woman at the counter where they kept the rain gauge. She pointed through the window at a patch of empty sky.

        “Up there. On the hill.”

        The hill was three miles inland. From the top, on a clear day, you could see both sides of the island and the two white stripes on the ferry’s funnel.

        ## A pencil mark

        At eight the boat came in. I pencilled a small blue dot beside the time. By the time I closed the notebook, it had spread into the shape of an island.
        """, translations: [
            "第 8 章 · 未经预报的雨",
            "**九月初，西码头**",
            "第一滴雨落在笔记本里唯一的空格上。我原想在那里记下早班渡轮靠岸的时间，可船已经晚了十分钟。",
            "海那头，岛上最后几栋房子也渐渐看不见了。邮递员把自行车推到雨棚下，从口袋里掏出一块干手帕，扎在车铃上。",
            "“这铃一沾水，就得一路响到家。”他说。",
            "消失的一小时",
            "售票室里，一台小打印机吐出气象报告。七点那一栏印着 `RAIN=0`。在它背后的墙上，一线水正往下淌。",
            "我问售票员，雨量筒放在哪儿。她隔着窗子，指了指一片空荡荡的天空。",
            "“那上头。山顶上。”",
            "那座山离海岸有三英里。天晴的时候，站在山顶能望见岛的两岸，连渡轮烟囱上的两道白杠都看得清。",
            "铅笔印",
            "八点，船靠岸了。我用铅笔在时间旁点了个蓝点。等我合上笔记本，那个点已经洇成了一座岛的形状。"
        ])
        let subtitles = try document("西码头访谈.srt", format: .srt, text: """
        1
        00:00:03,200 --> 00:00:06,800
        When did you take over the morning run?

        2
        00:00:07,100 --> 00:00:10,500
        The summer they painted the lighthouse blue.

        3
        00:00:12,300 --> 00:00:17,000
        We used to leave at six, just ahead of the mail boat.

        4
        00:01:02,000 --> 00:01:05,800
        And how did you find the pier in fog?

        5
        00:01:06,000 --> 00:01:10,500
        We listened for the postman’s bicycle bell.
        """, translations: [
            "您什么时候开始跑早班船的？",
            "就灯塔刷成蓝色的那个夏天。",
            "以前我们六点开船，赶在邮船前头走。",
            "那起雾的时候，您怎么找码头？",
            "我们就听邮递员的自行车铃声。"
        ])

        func capture(_ name: String, _ documents: [Document], mode: DocumentReadingMode = .parallel,
                     appearance: NSAppearance.Name = .aqua, width: CGFloat = 1180, height: CGFloat = 780) async throws {
            try await renderSnapshot(
                DocumentTranslationView(documents: documents, readingMode: mode)
                    .environment(state).frame(width: width, height: height),
                width: width, appearanceName: appearance, to: output.appendingPathComponent("\(name).png")
            )
        }
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            try await capture("reader_parallel_\(suffix)", [chapter], appearance: appearance, height: 740)
            try await capture("reader_compact_\(suffix)", [chapter], appearance: appearance, width: 760, height: 606)
            try await capture("reader_import_\(suffix)", [], appearance: appearance, width: 810, height: 490)
        }
        try await capture("reader_translation_light", [chapter], mode: .translation)
        try await capture("reader_queue", [chapter, subtitles], appearance: .darkAqua)
        try await capture("reader_empty", [])
        try await capture("reader_empty_dark", [], appearance: .darkAqua, width: 760, height: 490)
        try await capture("reader_queue_compact", [chapter, subtitles], width: 760, height: 490)
        try await capture("reader_subtitles", [subtitles], mode: .interleaved)
        try await capture("reader_original", [chapter], mode: .original)
        if ProcessInfo.processInfo.environment["ECHOLENS_DOCUMENT_BENCHMARK"] == "1" {
            let texts = (1...12_000).map { "Log entry \($0) of the morning ferry at West Pier." }
            let longDocument = try document("航行记录.md", format: .md, text: texts.joined(separator: "\n\n"),
                                            translations: (1...12_000).map { "西码头早班渡轮的第 \($0) 条航行记录。" })
            let start = ContinuousClock.now
            try await capture("reader_long", [longDocument])
            print("12,000 rows, native offscreen snapshot including PNG encoding \(start.duration(to: .now))")
        }
    }

    @Test func rendersReadinessAndLiveArchiveWhenEnabled() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_PANEL_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let output = URL(filePath: dir, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let suite = "EchoLensTests.Review.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appending(component: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let state = AppState(defaults: defaults)
        let log = TranscriptLog(storageDirectory: folder)
        let now = Date.now
        log.beginSession(speakers: [], engine: "Apple", route: "Headphones", at: now)
        defer { log.endSession() }
        log.record(Caption(id: UUID(), source: .system, speaker: "Speaker",
                           original: "Can we share the new timeline today?", translation: "我们今天能分享新的时间表吗？",
                           translationEngine: "Apple", sourceLanguage: .english, targetLanguage: .chinese,
                           isFinal: true, startedAt: now, updatedAt: now))
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            try await renderSnapshot(
                SessionReadinessView(settingsSection: .constant(.audio)).environment(state)
                    .defaultAppStorage(defaults).frame(width: 584, height: 520),
                width: 584, appearanceName: appearance, to: output.appending(component: "readiness_\(suffix).png")
            )
            try await renderSnapshot(
                HistoryView(log: log, archiveDirectory: folder).environment(state)
                    .defaultAppStorage(defaults).frame(width: 900, height: 560),
                width: 900, appearanceName: appearance, to: output.appending(component: "history_\(suffix).png")
            )
        }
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
        state.audioSourceIssues[.system] = .failure("系统音频输入已中断。请检查播放设备后重试。")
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
        try #require(model.selectResult())
        try await captureQuick("selected")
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
            try await renderSnapshot(
                SettingsView(selection: .constant(.shortcuts)).environment(workspace).frame(width: 812, height: 664),
                width: 812, appearanceName: appearance,
                to: outDir.appendingPathComponent("shortcuts_\(suffix).png")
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

    func renderSnapshot(_ view: some View, width: CGFloat, appearanceName: NSAppearance.Name, to url: URL) async throws {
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
