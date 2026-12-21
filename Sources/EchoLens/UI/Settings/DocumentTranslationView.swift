import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct DocumentTranslationView: View {
    struct TranslationSetup: Equatable, Sendable {
        let source: LanguageSelection
        let target: LanguageSelection
        let engine: TranslationEngine
        let config: CloudEngineConfig?
        let glossary: String
    }

    struct QueuedDocument: Identifiable, Sendable {
        let url: URL
        let format: TranslationDocumentFormat
        var exportFormat: TranslationDocumentFormat
        var ast: TranslationDocumentAST?
        var isParsing: Bool = true
        var parseFailure: String?
        var translationFailure: String?
        var completedSegments: Int = 0
        var estimatedRemainingSeconds: Double?
        var resolvedPairLabel: String?
        var translationTarget: SpeechLanguage?
        var isTranslated: Bool = false
        var setup: TranslationSetup?
        var hasUnexportedEdits = false

        var id: URL { url }

        var totalSegments: Int {
            ast?.segments.count ?? 0
        }

        var progressFraction: Double {
            let total = totalSegments
            guard total > 0 else { return 0 }
            return min(1.0, max(0.0, Double(completedSegments) / Double(total)))
        }

        var canExport: Bool {
            totalSegments > 0 && (isTranslated || completedSegments > 0)
        }

        mutating func restoreTranslation(from previous: Self) {
            let chosenFormat = exportFormat
            self = previous
            exportFormat = chosenFormat
        }

        mutating func applyProgress(_ progress: BatchTranslationProgress) {
            // Each callback carries a delta. Cancellation may prevent earlier deltas
            // from arriving, so only count translations present in the exportable AST.
            for update in progress.updates {
                guard ast?.segments.indices.contains(update.segmentID) == true else { continue }
                if ast?.segments[update.segmentID].engineTranslatedText == nil {
                    completedSegments += 1
                }
                ast?.applyEngineTranslation(update.translation, forSegmentID: update.segmentID)
            }
            if completedSegments == totalSegments {
                estimatedRemainingSeconds = 0
            } else if progress.completedSegments == completedSegments {
                estimatedRemainingSeconds = progress.estimatedRemainingSeconds
            }
        }
    }

    private enum WorkbenchError: LocalizedError, Sendable {
        case emptyDocument
        case noAvailableFilename

        var errorDescription: String? {
            switch self {
            case .emptyDocument:
                return L10n.tr("未提取到可翻译的文本。")
            case .noAvailableFilename:
                return L10n.tr("同名文件过多，请选择其他保存位置。")
            }
        }
    }

    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    @State private var documents: [QueuedDocument] = []
    @State private var readingMode: DocumentReadingMode
    @State private var showsQueue: Bool

    init(documents: [QueuedDocument] = [], readingMode: DocumentReadingMode = .parallel) {
        _documents = State(initialValue: documents)
        _selectedFile = State(initialValue: documents.first?.url)
        _readingMode = State(initialValue: readingMode)
        _showsQueue = State(initialValue: documents.count > 1)
    }

    @State private var parseTasks: [URL: Task<Void, Never>] = [:]
    @State private var waitingForParse: (url: URL, completion: AsyncStream<Void>.Continuation)?
    private static let concurrentParseLimit = 2
    @State private var catalog = LanguageCapabilities.Catalog()
    @State private var outputLayout: DocumentOutputLayout = .bilingualTranslationFirst
    @State private var engineChoice: TranslationEngineChoice = .apple
    @State private var didInitializeSettings = false
    @State private var source = LanguageSelection.auto
    @State private var target = LanguageSelection.auto

    @State private var operation: Task<Void, Never>?
    @State private var isExporting = false
    @State private var activeFile: URL?
    @State private var selectedFile: URL?
    @State private var statusMessage: String?
    @State private var needsSettingsShortcut = false

    @State private var edit: DocumentReader.Edit?
    @State private var rememberedPositions: [URL: Int] = [:]
    @State private var showsExport = false
    @State private var exportAll = false
    @State private var confirmsRetranslation = false
    @State private var confirmsBatchRestart = false
    @State private var pendingRemoval: URL?
    @State private var confirmsClear = false

    private var pendingIndices: [Int] {
        documents.indices.filter { !documents[$0].isTranslated && (documents[$0].isParsing || documents[$0].totalSegments > 0) }
    }

    private var canChangeFiles: Bool { operation == nil }
    private var hasPendingEdits: Bool { edit != nil || documents.contains(where: \.hasUnexportedEdits) }

    private var finishedDocuments: [QueuedDocument] {
        documents.filter(\.canExport)
    }

    private var selectedIndex: Int? {
        guard let selectedFile else { return nil }
        return documents.firstIndex { $0.url == selectedFile }
    }

    private var selectedDocument: QueuedDocument? {
        guard let idx = selectedIndex else { return nil }
        return documents[idx]
    }

    private var resolvedCloudEngine: TranslationEngine {
        if state.translationEngine.isCloud && !state.translationEngine.usesLiveAudio {
            return state.translationEngine
        }
        if state.quickTranslationEngine.isCloud && !state.quickTranslationEngine.usesLiveAudio {
            return state.quickTranslationEngine
        }
        let preferred = state.preferredCloudTranslationEngine
        return preferred.usesLiveAudio ? .custom : preferred
    }

    private var resolvedEngine: TranslationEngine {
        engineChoice == .customAI ? resolvedCloudEngine : .apple
    }

    private var availableLanguages: [SpeechLanguage] {
        var seen: Set<SpeechLanguage> = []
        var ordered: [SpeechLanguage] = []
        for lang in SpeechLanguage.tier1LiveLanguages + catalog.translation + catalog.speech {
            if seen.insert(lang).inserted {
                ordered.append(lang)
            }
        }
        return ordered
    }

    var body: some View {
        VStack(spacing: 0) {
            if let statusMessage {
                notice(statusMessage)
            }
            if documents.isEmpty {
                DocumentImportView(chooseFiles: chooseFiles)
                    .modifier(DocumentFileDrop(add: appendFiles))
            } else {
                HStack(spacing: 0) {
                    if showsQueue {
                        sidebarQueue.frame(width: 224)
                            .modifier(DocumentFileDrop(add: appendFiles))
                        Divider()
                    }
                    if let doc = selectedDocument {
                        stageBody(for: doc)
                            .id(doc.url)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .modifier(DocumentFileDrop(add: appendFiles))
                    }
                }
            }
        }
        .frame(minWidth: 760, minHeight: 490)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                if !documents.isEmpty {
                    Button { showsQueue.toggle() } label: {
                        Label(L10n.tr("文件列表"), systemImage: "sidebar.left")
                    }
                    .keyboardShortcut("s", modifiers: [.command, .control])
                    .help(L10n.tr("显示或隐藏文件列表 (⌃⌘S)"))
                }
                Button(action: chooseFiles) { Label(L10n.tr("添加文件…"), systemImage: "plus") }
                    .keyboardShortcut("o", modifiers: .command)
                    .help(L10n.tr("添加文件 (⌘O)"))
            }

            ToolbarItemGroup(placement: .primaryAction) {
                if let url = selectedDocument?.url, url.isFileURL {
                    Button { revealInFinder(url) } label: {
                        Label(L10n.tr("在访达中显示原文件"), systemImage: "finder")
                            .labelStyle(.iconOnly)
                    }
                    .help(L10n.tr("在访达中显示「%@」", url.lastPathComponent))
                }
                engineMenu.disabled(!canChangeFiles)
                directionMenu.disabled(!canChangeFiles)
                if !documents.isEmpty {
                    if let operation {
                        Button(L10n.tr("停止")) {
                            statusMessage = L10n.tr("正在停止…")
                            operation.cancel()
                        }
                        .keyboardShortcut(".", modifiers: .command)
                    } else {
                        if selectedDocument?.canExport == true {
                            Button { confirmsRetranslation = true } label: {
                                Label(L10n.tr("重新翻译当前文件"), systemImage: "arrow.clockwise")
                            }
                            .help(L10n.tr("用所选引擎和语言重新翻译当前文件"))
                        }
                        if !finishedDocuments.isEmpty {
                            Button {
                                exportAll = selectedDocument?.canExport != true
                                showsExport = true
                            } label: {
                                Label(L10n.tr("导出"), systemImage: "square.and.arrow.up")
                                    .labelStyle(.titleAndIcon)
                            }
                            .keyboardShortcut("s", modifiers: .command)
                            .help(L10n.tr("选择导出范围与排版 (⌘S)"))
                            .popover(isPresented: $showsExport, arrowEdge: .bottom) { exportOptions }
                        }
                        if !pendingIndices.isEmpty {
                            Button(translationButtonTitle) { translateFiles(indices: pendingIndices) }
                                .buttonStyle(EchoButtonStyle(.prominent))
                                .keyboardShortcut(.return, modifiers: .command)
                                .disabled(edit != nil)
                                .help(engineChoice == .apple ? L10n.tr("在本机翻译 (⌘↩)") : L10n.tr("将待译文本发送至所选云端引擎 (⌘↩)"))
                        }
                    }
                }
            }
        }
        .confirmationDialog(L10n.tr("翻译设置已更改"), isPresented: $confirmsBatchRestart) {
            Button(L10n.tr("按新设置翻译")) { translateFiles(indices: pendingIndices, restart: true) }
        } message: {
            Text(L10n.tr("未完成的文件将从头翻译。目标语言不变时保留手工修改。已完成的文件不受影响。"))
        }
        .confirmationDialog(L10n.tr("重新翻译当前文件？"), isPresented: $confirmsRetranslation) {
            Button(L10n.tr("重新翻译")) {
                if let selectedIndex { translateFiles(indices: [selectedIndex], restart: true) }
            }
        } message: {
            Text(L10n.tr("将替换当前文件的机器译文。目标语言不变时保留手工修改，切换目标语言会清除修改。"))
        }
        .confirmationDialog(L10n.tr("移除文件？"), isPresented: Binding(
            get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }
        ), presenting: pendingRemoval) { url in
            Button(L10n.tr("移除"), role: .destructive) { removeDocument(url) }
        } message: { url in
            Text(L10n.tr("「%@」尚未导出的译文和修改将丢失。原文件会保留。", url.lastPathComponent))
        }
        .confirmationDialog(L10n.tr("清空文件列表？"), isPresented: $confirmsClear) {
            Button(L10n.tr("清空列表"), role: .destructive, action: clearQueue)
        } message: {
            Text(L10n.tr("尚未导出的译文和修改将丢失。原文件会保留。"))
        }
        .onAppear {
            startPendingParses()
            if !didInitializeSettings {
                didInitializeSettings = true
                let prefersCloud = (state.translationEngine.isCloud && !state.translationEngine.usesLiveAudio)
                    || (state.quickTranslationEngine.isCloud && !state.quickTranslationEngine.usesLiveAudio)
                engineChoice = prefersCloud ? .customAI : .apple
            }
        }
        .task {
            let loaded = await LanguageCapabilities.catalog()
            if !loaded.translation.isEmpty || !loaded.speech.isEmpty {
                catalog = loaded
            }
        }
        .onChange(of: hasPendingEdits, initial: true) {
            state.hasUnexportedDocumentEdits = hasPendingEdits
        }
        .dismissalConfirmationDialog(L10n.tr("关闭文档翻译？"), shouldPresent: hasPendingEdits) {
            Button(L10n.tr("放弃修改并关闭"), role: .destructive) { edit = nil }
            Button(L10n.tr("返回校订"), role: .cancel) {}
        } message: {
            Text(L10n.tr("尚未导出的校订将丢失。"))
        }
        .onDisappear {
            state.hasUnexportedDocumentEdits = false
            operation?.cancel()
            for task in parseTasks.values { task.cancel() }
            parseTasks.removeAll()
        }
        .echoWorkspaceStyle()
    }

    private var translationButtonTitle: String {
        if pendingIndices.count > 1 { return L10n.tr("翻译 %@ 个文件", "\(pendingIndices.count)") }
        guard let i = pendingIndices.first else { return L10n.tr("开始翻译") }
        if documents.count > 1 && selectedFile != documents[i].url { return L10n.tr("翻译 1 个待译文件") }
        if documents[i].canExport { return L10n.tr("继续翻译") }
        return documents[i].translationFailure == nil ? L10n.tr("开始翻译") : L10n.tr("重试翻译")
    }

    private func notice(_ message: String) -> some View {
        HStack(spacing: 10) {
            if operation != nil { ProgressView().controlSize(.small) }
            Text(message).lineLimit(2).help(message)
            Spacer(minLength: 4)
            if needsSettingsShortcut && operation == nil {
                Button(L10n.tr("打开设置…")) { showWorkspaceWindow(WindowID.settings, with: openWindow) }
            }
            if operation == nil {
                Button { statusMessage = nil } label: {
                    Label(L10n.tr("关闭提示"), systemImage: "xmark").labelStyle(.iconOnly)
                }.buttonStyle(.plain)
            }
        }
        .font(.callout)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(EchoPanelPalette.controlFill)
    }

    // MARK: - Toolbar Menus

    private var engineMenu: some View {
        let cloudName = resolvedCloudEngine == .custom ? L10n.tr("自定义 AI") : resolvedCloudEngine.displayName
        let currentTitle = engineChoice == .apple ? L10n.tr("Apple 本地") : cloudName
        return Menu {
            Picker(L10n.tr("翻译引擎"), selection: $engineChoice) {
                Text(L10n.tr("Apple 本地")).tag(TranslationEngineChoice.apple)
                Text(cloudName).tag(TranslationEngineChoice.customAI)
            }
            .pickerStyle(.inline)
        } label: {
            Text(currentTitle)
        }
        .help(L10n.tr("翻译引擎"))
    }

    private var directionMenu: some View {
        let sourceTitle = source == .auto ? L10n.tr("自动") : (source.concrete?.compactSymbol ?? source.shortName)
        let targetTitle = target == .auto ? L10n.tr("自动") : (target.concrete?.compactSymbol ?? target.shortName)
        let summary = (source == .auto && target == .auto) ? L10n.tr("自动互译") : "\(sourceTitle) → \(targetTitle)"

        return Menu {
            Button(L10n.tr("自动中英互译")) {
                source = .auto
                target = .auto
            }
            Button(L10n.tr("英 → 中")) {
                source = .english
                target = .chinese
            }
            Button(L10n.tr("中 → 英")) {
                source = .chinese
                target = .english
            }
            Button(L10n.tr("日 → 中")) {
                source = .japanese
                target = .chinese
            }
            Button(L10n.tr("韩 → 中")) {
                source = .korean
                target = .chinese
            }

            Divider()

            Menu(L10n.tr("原语言")) {
                Picker(L10n.tr("原语言"), selection: $source) {
                    Text(L10n.tr("自动识别")).tag(LanguageSelection.auto)
                    Divider()
                    ForEach(availableLanguages) { lang in
                        Text(lang.menuDisplayName).tag(LanguageSelection(language: lang))
                    }
                }
                .pickerStyle(.inline)
            }

            Menu(L10n.tr("译文语言")) {
                Picker(L10n.tr("译文语言"), selection: $target) {
                    Text(L10n.tr("自动目标")).tag(LanguageSelection.auto)
                    Divider()
                    ForEach(availableLanguages) { lang in
                        Text(lang.menuDisplayName).tag(LanguageSelection(language: lang))
                    }
                }
                .pickerStyle(.inline)
            }
        } label: {
            Text(summary)
        }
        .help(L10n.tr("翻译语言方向"))
    }

    @ViewBuilder
    private var exportOptions: some View {
        let ready = finishedDocuments
        let exportingQueue = exportAll || selectedDocument?.canExport != true
        let scope = exportingQueue ? ready : ready.filter { $0.url == selectedFile }
        VStack(alignment: .leading, spacing: 15) {
            Text(L10n.tr("导出译文")).font(.headline)
            if ready.count > 1 && selectedDocument?.canExport == true {
                Picker(L10n.tr("范围"), selection: $exportAll) {
                    Text(L10n.tr("当前文件")).tag(false)
                    Text(L10n.tr("全部可导出文件 (%@)", "\(ready.count)")).tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            if scope.count == 1, let file = scope.first {
                Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                Picker(L10n.tr("文件格式"), selection: Binding(
                    get: { file.exportFormat },
                    set: { format in
                        if let i = documents.firstIndex(where: { $0.url == file.url }) {
                            documents[i].exportFormat = format
                        }
                    }
                )) {
                    ForEach(file.format.supportedExportFormats) { format in
                        Text(format.exportMenuTitle(sourceFormat: file.format, originalExtension: file.ast?.originalFileExtension))
                            .tag(format)
                    }
                }.disabled(file.format.supportedExportFormats.count == 1)
            } else if selectedDocument?.canExport != true {
                Text(L10n.tr("全部可导出文件 (%@)", "\(scope.count)")).foregroundStyle(.secondary)
            }
            Picker(L10n.tr("排版"), selection: $outputLayout) {
                ForEach(DocumentOutputLayout.allCases) { layout in
                    Text(layout.displayName).tag(layout)
                }
            }.pickerStyle(.segmented)
            if scope.contains(where: { $0.exportFormat == .pdf }) {
                Text(L10n.tr("PDF 将按段落重新排版。")).font(.callout).foregroundStyle(.secondary)
            }
            if scope.contains(where: { !$0.isTranslated }) {
                Label(L10n.tr("部分段落尚未翻译，将保留原文。"), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(EchoPanelPalette.warning)
            }
            Button(scope.count > 1 ? L10n.tr("选择导出文件夹…") : L10n.tr("选择保存位置…")) {
                showsExport = false
                if exportingQueue { saveAllFinished() }
                else if let doc = scope.first { saveSingleDocument(doc) }
            }
            .buttonStyle(.borderedProminent)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .disabled(scope.isEmpty)
        }.padding(20).frame(width: 330)
    }

    private var sidebarQueue: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L10n.tr("文件")).font(.headline)
                Text("\(documents.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button { confirmsClear = true } label: {
                    Label(L10n.tr("清空列表"), systemImage: "trash").labelStyle(.iconOnly)
                }.buttonStyle(.plain).disabled(!canChangeFiles).help(L10n.tr("清空列表"))
            }
            .padding(.horizontal, 16)
            .frame(height: 52)
            List(selection: Binding(
                get: { selectedFile },
                set: { if let url = $0, edit == nil { selectedFile = url } }
            )) {
                ForEach(documents) { doc in
                    SidebarFileRow(
                        document: doc,
                        isQueued: doc.isParsing && parseTasks[doc.url] == nil,
                        isActive: activeFile == doc.url,
                        canRemove: canChangeFiles,
                        onRemove: { requestRemoval(doc) }
                    )
                    .tag(doc.id)
                    .contextMenu {
                        Button(L10n.tr("在访达中显示")) { revealInFinder(doc.url) }
                        if canChangeFiles {
                            Divider()
                            Button(L10n.tr("移除"), role: .destructive) { requestRemoval(doc) }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .onDeleteCommand {
                if let selectedDocument, canChangeFiles { requestRemoval(selectedDocument) }
            }
            if documents.count > 1 {
                Divider()
                HStack {
                    Text(L10n.tr("已完成 %@ / %@", "\(documents.filter(\.isTranslated).count)", "\(documents.count)"))
                    Spacer()
                    Button(action: chooseFiles) { Label(L10n.tr("添加"), systemImage: "plus") }
                }
                .font(.callout).foregroundStyle(.secondary)
                .padding(.horizontal, 14).frame(height: 42)
            }
        }
        .background(EchoPanelPalette.controlFill.opacity(0.48))
    }

    private func requestRemoval(_ doc: QueuedDocument) {
        if doc.canExport { pendingRemoval = doc.url }
        else { removeDocument(doc.url) }
    }

    @ViewBuilder
    private func stageBody(for doc: QueuedDocument) -> some View {
        if doc.isParsing {
            ProgressView(parseTasks[doc.url] == nil ? L10n.tr("等待解析…") : L10n.tr("正在解析 %@…", doc.url.lastPathComponent))
                .controlSize(.small)
        } else if let ast = doc.ast, !ast.segments.isEmpty {
            DocumentReader(
                document: doc, segments: ast.segments, readingMode: $readingMode, edit: $edit,
                isBusy: operation != nil, isTranslating: activeFile == doc.url,
                startingID: rememberedPositions[doc.url],
                remember: { id in
                    if documents.contains(where: { $0.url == doc.url }) { rememberedPositions[doc.url] = id }
                },
                onRemove: { requestRemoval(doc) },
                onReveal: { revealInFinder(doc.url) },
                onEdit: { id, text in
                    guard let idx = documents.firstIndex(where: { $0.url == doc.url }) else { return nil }
                    let before = documents[idx].ast?.segments[id].translatedText
                    if let text { documents[idx].ast?.updateUserTranslation(text, forSegmentID: id) }
                    else { documents[idx].ast?.restoreEngineTranslation(forSegmentID: id) }
                    if before != documents[idx].ast?.segments[id].translatedText {
                        documents[idx].hasUnexportedEdits = true
                    }
                    return documents[idx].ast?.segments[id]
                }
            )
        } else {
            ContentUnavailableView {
                Label(doc.url.lastPathComponent, systemImage: "doc.badge.ellipsis")
            } description: {
                Text(doc.parseFailure ?? L10n.tr("未检测到可翻译的文本"))
            } actions: {
                Button(L10n.tr("重新读取")) { retryParse(for: doc.url) }.disabled(!canChangeFiles)
                Button(L10n.tr("移除")) { removeDocument(doc.url) }.disabled(!canChangeFiles)
            }
        }
    }

    // MARK: - Queue Operations

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = TranslationDocumentFormat.allowedOpenContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = L10n.tr("添加")
        guard panel.runModal() == .OK else { return }
        appendFiles(panel.urls)
    }

    private func appendFiles(_ urls: [URL]) {
        let previousCount = documents.count
        let report = Self.append(urls, to: &documents)
        if operation == nil || report != nil { statusMessage = report }
        if operation == nil { needsSettingsShortcut = false }
        guard documents.count > previousCount else { return }
        if canChangeFiles || selectedFile == nil { selectedFile = documents[previousCount].url }
        showsQueue = documents.count > 1
        startPendingParses()
    }

    static func append(_ urls: [URL], to documents: inout [QueuedDocument]) -> String? {
        var known = Set(documents.map(\.url))

        var unsupported = 0
        var duplicates = 0
        var overflow = 0
        for url in urls {
            guard url.isFileURL, !url.hasDirectoryPath,
                  let format = TranslationDocumentFormat(fileExtension: url.pathExtension) else {
                unsupported += 1
                continue
            }
            guard known.insert(url).inserted else {
                duplicates += 1
                continue
            }
            guard documents.count < 30 else {
                overflow += 1
                continue
            }
            documents.append(QueuedDocument(url: url, format: format, exportFormat: format.defaultExportFormat))
        }
        var notices: [String] = []
        if unsupported > 0 { notices.append(L10n.tr("%@ 个文件格式不支持", "\(unsupported)")) }
        if duplicates > 0 { notices.append(L10n.tr("已跳过 %@ 个重复文件", "\(duplicates)")) }
        if overflow > 0 { notices.append(L10n.tr("队列上限为 30 个文件，另有 %@ 个未添加", "\(overflow)")) }
        return notices.isEmpty ? nil : notices.joined(separator: L10n.tr("，"))
    }

    private func retryParse(for url: URL) {
        guard let idx = documents.firstIndex(where: { $0.url == url }) else { return }
        documents[idx].isParsing = true
        documents[idx].parseFailure = nil
        documents[idx].translationFailure = nil
        startPendingParses()
    }

    private func startPendingParses() {
        // Leave room for the active translator and avoid rasterizing an entire
        // queue of scanned PDFs at the same time.
        for doc in documents where doc.isParsing && parseTasks[doc.url] == nil {
            guard parseTasks.count < Self.concurrentParseLimit else { break }
            scheduleParse(for: doc.url)
        }
    }

    private func scheduleParse(for url: URL) {
        let task = Task { @MainActor in
            defer {
                // A removed file may have been added back under the same URL.
                if !Task.isCancelled {
                    parseTasks.removeValue(forKey: url)
                    if waitingForParse?.url == url { waitingForParse?.completion.finish() }
                    startPendingParses()
                }
            }
            do {
                let parsedAST = try await TranslationDocumentAST.parse(url: url)
                try Task.checkCancellation()
                if let idx = documents.firstIndex(where: { $0.url == url }) {
                    documents[idx].ast = parsedAST
                    documents[idx].isParsing = false
                    documents[idx].parseFailure = nil
                }
            } catch {
                guard !Task.isCancelled else { return }
                if let idx = documents.firstIndex(where: { $0.url == url }) {
                    documents[idx].isParsing = false
                    documents[idx].parseFailure = error.localizedDescription
                }
            }
        }
        parseTasks[url] = task
    }

    private func removeDocument(_ url: URL) {
        guard operation == nil, edit == nil else { return }
        parseTasks[url]?.cancel()
        parseTasks.removeValue(forKey: url)
        rememberedPositions[url] = nil
        let oldIndex = documents.firstIndex { $0.url == url }
        documents.removeAll { $0.url == url }
        if documents.count <= 1 { showsQueue = false }
        startPendingParses()
        if selectedFile == url {
            if let oldIndex, !documents.isEmpty {
                selectedFile = documents[min(oldIndex, documents.count - 1)].url
            } else {
                selectedFile = nil
            }
        }
        if documents.isEmpty {
            statusMessage = nil
            needsSettingsShortcut = false
        }
    }

    private func clearQueue() {
        guard operation == nil, edit == nil else { return }
        for task in parseTasks.values { task.cancel() }
        parseTasks.removeAll()
        rememberedPositions.removeAll()
        showsQueue = false
        documents.removeAll()
        selectedFile = nil
        statusMessage = nil
        needsSettingsShortcut = false
    }

    // MARK: - Batch Translation

    private var translationSetup: TranslationSetup {
        let engine = QuickTextTranslation.provider(for: resolvedEngine)
        return TranslationSetup(source: source, target: target, engine: engine,
                                config: engine == .apple ? nil : state.cloudConfig(for: engine),
                                glossary: state.translationGlossary)
    }

    private func translateFiles(indices: [Int], restart: Bool = false) {
        guard operation == nil, edit == nil else { return }
        let setup = translationSetup
        if !restart && indices.contains(where: { documents[$0].canExport && documents[$0].setup != setup }) {
            confirmsBatchRestart = true
            return
        }
        needsSettingsShortcut = false
        statusMessage = nil

        let engine = setup.engine

        let backend: any BatchTranslationBackend
        if engine == .apple {
            backend = AppleBatchTranslationBackend()
        } else {
            let config = state.cloudConfig(for: engine)
            do {
                try QuickTextTranslation.validateCloudEndpoint(config.baseURL)
            } catch {
                statusMessage = error.localizedDescription
                needsSettingsShortcut = true
                return
            }
            guard let key = KeychainStore.apiKey(for: engine, baseURL: config.baseURL)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                statusMessage = L10n.tr("%@ 未配置密钥", engine.displayName)
                needsSettingsShortcut = true
                return
            }
            backend = CloudBatchTranslationBackend(engine: engine, config: config, apiKey: key)
        }

        operation = Task { @MainActor in
            defer {
                activeFile = nil
                operation = nil
            }

            let batchTranslator = BatchDocumentTranslator()

            for (offset, index) in indices.enumerated() {
                guard !Task.isCancelled else { break }
                let fileURL = documents[index].url
                activeFile = fileURL
                if selectedFile == nil { selectedFile = fileURL }

                if documents[index].isParsing {
                    // Stopping translation should not wait for a queued PDF or
                    // cancel its independent import and preview.
                    let (stream, completion) = AsyncStream<Void>.makeStream()
                    waitingForParse = (fileURL, completion)
                    var iterator = stream.makeAsyncIterator()
                    _ = await iterator.next()
                    waitingForParse = nil
                }
                guard !Task.isCancelled else { break }

                guard var initialAST = documents[index].ast else {
                    documents[index].translationFailure = documents[index].parseFailure ?? L10n.tr("无法读取文件")
                    continue
                }
                guard !initialAST.segments.isEmpty else {
                    documents[index].translationFailure = WorkbenchError.emptyDocument.localizedDescription
                    continue
                }

                if documents.count > 1 {
                    statusMessage = L10n.tr("正在翻译 %@ / %@ · %@", "\(offset + 1)", "\(indices.count)", fileURL.lastPathComponent)
                }

                // Keep the last exportable version intact if a retranslation fails.
                let previous = documents[index]
                var resuming = false
                documents[index].translationFailure = nil
                do {
                    let sample = initialAST.languageSample(maxCharacters: 800)
                    let resolvedReq = try await QuickTextTranslation.resolveRequest(
                        sample.isEmpty ? initialAST.segments[0].sourceText : sample,
                        from: setup.source,
                        to: setup.target,
                        engine: engine
                    )
                    try Task.checkCancellation()
                    resuming = !restart && previous.canExport && previous.setup == setup
                        && previous.translationTarget == resolvedReq.target
                    if previous.canExport && !resuming {
                        initialAST.prepareForRetranslation(preservingEdits: previous.translationTarget == resolvedReq.target)
                        documents[index].ast = initialAST
                    }
                    documents[index].setup = setup
                    if !resuming { documents[index].completedSegments = 0 }
                    documents[index].estimatedRemainingSeconds = nil
                    documents[index].isTranslated = false
                    documents[index].translationTarget = resolvedReq.target
                    documents[index].resolvedPairLabel = "\(resolvedReq.source.compactSymbol) → \(resolvedReq.target.compactSymbol)"

                    let onBatchProgress: @MainActor @Sendable (BatchTranslationProgress) -> Void = { progress in
                        applyLiveBatchProgress(progress, for: fileURL)
                    }

                    let (translatedAST, _) = try await batchTranslator.translate(
                        ast: initialAST,
                        from: resolvedReq.source,
                        to: resolvedReq.target,
                        glossary: setup.glossary,
                        backend: backend,
                        resume: resuming
                    ) { progress in
                        await onBatchProgress(progress)
                    }

                    try Task.checkCancellation()
                    documents[index].ast = translatedAST
                    documents[index].completedSegments = translatedAST.segments.count
                    documents[index].estimatedRemainingSeconds = 0
                    documents[index].isTranslated = true
                    if previous.translationTarget != resolvedReq.target { documents[index].hasUnexportedEdits = false }
                } catch {
                    if previous.canExport && !resuming { documents[index].restoreTranslation(from: previous) }
                    if Task.isCancelled || error is CancellationError { break }
                    if let failure = QuickTextTranslation.providerFailure(for: error) {
                        documents[index].translationFailure = failure.message
                        if failure.destination != nil {
                            needsSettingsShortcut = true
                        }
                    } else {
                        documents[index].translationFailure = error.localizedDescription
                    }
                }
            }

            let failedCount = indices.count { documents[$0].translationFailure != nil || documents[$0].parseFailure != nil }
            if Task.isCancelled {
                statusMessage = L10n.tr("已停止")
            } else if failedCount > 0 {
                statusMessage = L10n.tr("%@ 个文件未完成", "\(failedCount)")
            } else {
                statusMessage = nil
            }
        }
    }

    @MainActor
    private func applyLiveBatchProgress(_ progress: BatchTranslationProgress, for fileURL: URL) {
        guard activeFile == fileURL, let docIdx = documents.firstIndex(where: { $0.url == fileURL }) else { return }
        documents[docIdx].applyProgress(progress)
    }

    // MARK: - Export

    private func saveSingleDocument(_ doc: QueuedDocument) {
        guard let ast = doc.ast, doc.canExport else { return }
        let targetFormat = doc.exportFormat
        let ext = targetFormat.preferredFileExtension(originalExtension: ast.originalFileExtension)
        let suffix = outputLayout.isBilingual ? L10n.tr("-双语") : L10n.tr("-译文")
        let baseName = doc.url.deletingPathExtension().lastPathComponent + suffix

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? targetFormat.contentType]
        panel.nameFieldStringValue = "\(baseName).\(ext)"
        panel.prompt = L10n.tr("导出")
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        startExport([doc], to: destination, inFolder: false)
    }

    private func saveAllFinished() {
        let ready = finishedDocuments
        guard !ready.isEmpty else { return }
        if ready.count == 1, let single = ready.first {
            saveSingleDocument(single)
            return
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L10n.tr("导出")
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        startExport(ready, to: folder, inFolder: true)
    }

    private func startExport(_ ready: [QueuedDocument], to destination: URL, inFolder: Bool) {
        guard operation == nil else { return }
        let layout = outputLayout
        isExporting = true
        needsSettingsShortcut = false
        operation = Task { @MainActor in
            let scoped = destination.startAccessingSecurityScopedResource()
            defer {
                if scoped { destination.stopAccessingSecurityScopedResource() }
                isExporting = false
                operation = nil
            }
            for (index, doc) in ready.enumerated() {
                statusMessage = L10n.tr("正在导出 %@ / %@", "\(index + 1)", "\(ready.count)")
                do {
                    try await Self.exportDocument(doc, layout: layout, to: destination, inFolder: inFolder)
                    if let i = documents.firstIndex(where: { $0.url == doc.url }) {
                        documents[i].hasUnexportedEdits = false
                    }
                } catch is CancellationError {
                    statusMessage = L10n.tr("已停止，已导出 %@ 个文件", "\(index)")
                    return
                } catch {
                    statusMessage = L10n.tr("导出失败：%@ · %@", doc.url.lastPathComponent, error.localizedDescription)
                    return
                }
            }
            statusMessage = L10n.tr("已导出 %@ 个文件", "\(ready.count)")
        }
    }

    @concurrent
    static func exportDocument(
        _ doc: QueuedDocument, layout: DocumentOutputLayout, to destination: URL, inFolder: Bool
    ) async throws {
        guard let ast = doc.ast else { throw WorkbenchError.emptyDocument }
        let data = try ast.exportData(as: doc.exportFormat, layout: layout)
        try Task.checkCancellation()
        if inFolder {
            let ext = doc.exportFormat.preferredFileExtension(originalExtension: ast.originalFileExtension)
            try writeUniqueFile(data: data, originalURL: doc.url, targetExtension: ext, layout: layout, toFolder: destination)
        } else {
            try data.write(to: destination, options: .atomic)
        }
    }

    nonisolated private static func writeUniqueFile(
        data: Data,
        originalURL: URL,
        targetExtension: String,
        layout: DocumentOutputLayout,
        toFolder folder: URL
    ) throws {
        let manager = FileManager.default
        let staged = folder.appending(component: ".echolens-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: staged) }
        try data.write(to: staged, options: .atomic)

        let stem = originalURL.deletingPathExtension().lastPathComponent + (layout.isBilingual ? L10n.tr("-双语") : L10n.tr("-译文"))
        for number in 1...1_000 {
            try Task.checkCancellation()
            let disambiguator = number == 1 ? "" : "-\(number)"
            let candidate = folder
                .appending(component: stem + disambiguator)
                .appendingPathExtension(targetExtension)
            do {
                try manager.moveItem(at: staged, to: candidate)
                return
            } catch CocoaError.fileWriteFileExists {
                continue
            }
        }
        throw WorkbenchError.noAvailableFilename
    }

    private func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

}

// MARK: - Native Sidebar Row

private struct SidebarFileRow: View {
    let document: DocumentTranslationView.QueuedDocument
    let isQueued: Bool
    let isActive: Bool
    let canRemove: Bool
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: document.format.isSubtitle ? "captions.bubble" : "doc.text")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(EchoPanelPalette.iconInk)
                .frame(width: 24, height: 28)
                .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 6))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(document.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 7) {
                    if !hasError && !isActive {
                        Text(document.format.badgeTitle)
                            .foregroundStyle(EchoPanelPalette.iconInk)
                    }
                    Text(subtitle)
                        .foregroundStyle(hasError ? EchoPanelPalette.warning : EchoPanelPalette.detailInk)
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isHovered && canRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("移除"))
                .accessibilityLabel(L10n.tr("移除 %@", document.url.lastPathComponent))
            } else if isActive && document.completedSegments > 0 {
                ProgressView(value: document.progressFraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("翻译进度"))
            } else if !isQueued && (document.isParsing || isActive) {
                ProgressView()
                    .controlSize(.small)
            } else if hasError {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.warning)
                    .accessibilityHidden(true)
            } else if document.isTranslated {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.liveDot)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    private var hasError: Bool {
        document.parseFailure != nil || document.translationFailure != nil
    }

    private var subtitle: String {
        if let err = document.parseFailure ?? document.translationFailure {
            return err
        }
        if document.isParsing {
            return isQueued ? L10n.tr("等待解析…") : L10n.tr("解析中…")
        }
        let total = document.totalSegments
        if isActive {
            let progress = "\(document.completedSegments) / \(total)"
            guard let seconds = document.estimatedRemainingSeconds, seconds >= 1 else { return progress }
            let time = seconds >= 60 ? L10n.tr("%@ 分钟", "\(Int(ceil(seconds / 60)))") : L10n.tr("%@ 秒", "\(Int(ceil(seconds)))")
            return L10n.tr("%@ · 约剩 %@", progress, time)
        }
        if document.canExport && !document.isTranslated {
            return L10n.tr("已译 %@ / %@", "\(document.completedSegments)", "\(total)")
        }
        if let pages = document.ast?.pageCount {
            return L10n.tr("%@ 页", "\(pages)")
        }
        return document.format.isSubtitle ? L10n.tr("%@ 条字幕", "\(total)") : L10n.tr("%@ 段", "\(total)")
    }
}
