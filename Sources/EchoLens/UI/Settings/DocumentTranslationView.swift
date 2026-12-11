import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct DocumentTranslationView: View {
    struct QueuedDocument: Identifiable {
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
        var isTranslated: Bool = false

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
            guard let ast, !ast.segments.isEmpty else { return false }
            return isTranslated || ast.translatedSegmentCount > 0
        }
    }

    private enum WorkbenchError: LocalizedError, Sendable {
        case emptyDocument
        case noAvailableFilename

        var errorDescription: String? {
            switch self {
            case .emptyDocument:
                return "未提取到可翻译的文本。"
            case .noAvailableFilename:
                return "同名文件过多，请选择其他保存位置。"
            }
        }
    }

    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    @State private var documents: [QueuedDocument] = []
    @State private var parseTasks: [URL: Task<Void, Never>] = [:]
    @State private var catalog = LanguageCapabilities.Catalog()
    @State private var outputLayout: DocumentOutputLayout = .bilingualTranslationFirst
    @State private var engineChoice: TranslationEngineChoice = .apple
    @State private var didInitializeSettings = false
    @State private var source = LanguageSelection.auto
    @State private var target = LanguageSelection.auto

    @State private var operation: Task<Void, Never>?
    @State private var activeFile: URL?
    @State private var selectedFile: URL?
    @State private var statusMessage: String?
    @State private var needsSettingsShortcut = false
    @State private var isDropTargeted = false

    @State private var showsOriginalPDFSplit = false
    @State private var focusedPDFPage: Int = 1
    @State private var editingSegmentKey: SegmentEditKey?
    @State private var editingDraft: String = ""

    private struct SegmentEditKey: Equatable {
        let fileURL: URL
        let segmentID: Int
    }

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
        Group {
            if documents.isEmpty {
                emptyDropView
            } else {
                HSplitView {
                    sidebarQueue
                        .padding(.leading, 14)
                        .padding(.trailing, 7)
                        .frame(minWidth: 220, idealWidth: 250, maxWidth: 310)

                    detailStage
                        .padding(.leading, 7)
                        .padding(.trailing, 14)
                        .frame(minWidth: 478, maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(.vertical, 12)
            }
        }
        .frame(minWidth: 780, minHeight: 500)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: PanelMetrics.groupRadius)
                    .strokeBorder(EchoPanelPalette.liveDot.opacity(0.72), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: chooseFiles) {
                    Label("添加文件…", systemImage: "plus")
                }
                .keyboardShortcut("o", modifiers: .command)
                .help("添加文件 (⌘O)")
                .disabled(operation != nil)
            }

            ToolbarItem(placement: .principal) {
                Picker("排版", selection: $outputLayout) {
                    ForEach(DocumentOutputLayout.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .help("输出排版")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                engineMenu
                    .disabled(operation != nil)

                directionMenu
                    .disabled(operation != nil)

                if !documents.isEmpty {
                    exportToolbarItem

                    if let operation {
                        Button("停止") {
                            operation.cancel()
                        }
                        .keyboardShortcut(".", modifiers: .command)
                    } else {
                        Button("开始翻译", action: translateFiles)
                            .buttonStyle(EchoButtonStyle(.prominent))
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(documents.allSatisfy(\.isParsing))
                    }
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard operation == nil else { return false }
            return appendFiles(urls)
        } isTargeted: { targeted in
            isDropTargeted = targeted && operation == nil
        }
        .onAppear {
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
        .onChange(of: selectedFile) { _, _ in
            cancelInlineEditing()
            focusedPDFPage = 1
        }
        .onDisappear {
            operation?.cancel()
            for task in parseTasks.values { task.cancel() }
        }
        .echoWorkspaceStyle()
    }

    // MARK: - Toolbar Menus

    private var engineMenu: some View {
        let cloudName = resolvedCloudEngine == .custom ? "自定义 AI" : resolvedCloudEngine.displayName
        let currentTitle = engineChoice == .apple ? "Apple 本地" : cloudName
        return Menu {
            Picker("翻译引擎", selection: $engineChoice) {
                Text("Apple 本地").tag(TranslationEngineChoice.apple)
                Text(cloudName).tag(TranslationEngineChoice.customAI)
            }
            .pickerStyle(.inline)
        } label: {
            Text(currentTitle)
        }
        .help("翻译引擎")
    }

    private var directionMenu: some View {
        let sourceTitle = source == .auto ? "自动" : (source.concrete?.compactSymbol ?? source.shortName)
        let targetTitle = target == .auto ? "自动" : (target.concrete?.compactSymbol ?? target.shortName)
        let summary = (source == .auto && target == .auto) ? "自动互译" : "\(sourceTitle) → \(targetTitle)"

        return Menu {
            Button("自动中英互译") {
                source = .auto
                target = .auto
            }
            Button("英 → 中") {
                source = .english
                target = .chinese
            }
            Button("中 → 英") {
                source = .chinese
                target = .english
            }
            Button("日 → 中") {
                source = .japanese
                target = .chinese
            }
            Button("韩 → 中") {
                source = .korean
                target = .chinese
            }

            Divider()

            Menu("原语言") {
                Picker("原语言", selection: $source) {
                    Text("自动识别").tag(LanguageSelection.auto)
                    Divider()
                    ForEach(availableLanguages) { lang in
                        Text(lang.menuDisplayName).tag(LanguageSelection(language: lang))
                    }
                }
                .pickerStyle(.inline)
            }

            Menu("译文语言") {
                Picker("译文语言", selection: $target) {
                    Text("自动目标").tag(LanguageSelection.auto)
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
        .help("翻译语言方向")
    }

    @ViewBuilder
    private var exportToolbarItem: some View {
        if finishedDocuments.count > 1 {
            Menu {
                if let doc = selectedDocument {
                    Button("导出「\(doc.url.lastPathComponent)」…") {
                        saveSingleDocument(doc)
                    }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(!doc.canExport)
                }
                Button("全部导出 (\(finishedDocuments.count))…", action: saveAllFinished)
                    .keyboardShortcut("s", modifiers: [.command, .shift])
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            .disabled(operation != nil)
            .help("导出译文")
        } else {
            Button {
                if let doc = selectedDocument, doc.canExport {
                    saveSingleDocument(doc)
                } else if let first = finishedDocuments.first {
                    saveSingleDocument(first)
                }
            } label: {
                Label("导出…", systemImage: "square.and.arrow.up")
            }
            .keyboardShortcut("s", modifiers: .command)
            .disabled((selectedDocument?.canExport != true && finishedDocuments.isEmpty) || operation != nil)
            .help("导出译文 (⌘S)")
        }
    }

    // MARK: - Empty Drop Canvas

    private var emptyDropView: some View {
        VStack(spacing: 15) {
            Image(systemName: "doc.badge.plus")
                .font(.system(size: 24, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(EchoPanelPalette.iconInk)
                .frame(width: 53, height: 53)
                .background(EchoPanelPalette.channel, in: .rect(cornerRadius: 13))
                .accessibilityHidden(true)

            VStack(spacing: 7) {
                Text("拖入文档或字幕")
                    .font(.system(size: 22, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)

                Text("支持 PDF、Word、Markdown、TXT、SRT、VTT、ASS")
                    .font(.system(size: 13))
                    .foregroundStyle(EchoPanelPalette.detailInk)
                    .multilineTextAlignment(.center)
            }

            Button("选择文件…", action: chooseFiles)
                .buttonStyle(EchoButtonStyle(.prominent))
                .padding(.top, 3)
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 24)
        .padding(.vertical, 30)
        .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Sidebar Queue

    private var sidebarQueue: some View {
        VStack(spacing: 6) {
            HStack {
                Text("文件队列")
                    .font(.system(size: 12, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(documents.count, format: .number)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(EchoPanelPalette.detailInk)
            }
            .padding(.horizontal, 11)
            .padding(.top, 12)
            .padding(.bottom, 3)

            List(selection: $selectedFile) {
                ForEach(documents) { doc in
                    SidebarFileRow(
                        document: doc,
                        isActive: activeFile == doc.url,
                        canRemove: operation == nil,
                        onRemove: { removeDocument(doc.url) }
                    )
                    .tag(doc.id)
                    .contextMenu {
                        if doc.canExport && operation == nil {
                            Button("导出…") { saveSingleDocument(doc) }
                        }
                        Button("在访达中显示") { revealInFinder(doc.url) }
                        if operation == nil {
                            Divider()
                            Button("移除", role: .destructive) { removeDocument(doc.url) }
                            if documents.count > 1 {
                                Button("清空列表", role: .destructive, action: clearQueue)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .onDeleteCommand {
                if let selectedFile, operation == nil {
                    removeDocument(selectedFile)
                }
            }

            if statusMessage != nil || needsSettingsShortcut {
                HStack(spacing: 8) {
                    if let statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if needsSettingsShortcut && operation == nil {
                        Button("设置…") {
                            showWorkspaceWindow(WindowID.settings, with: openWindow)
                        }
                        .buttonStyle(EchoButtonStyle(.quiet))
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
        }
        .padding(4)
        .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
    }

    // MARK: - Detail Stage

    @ViewBuilder
    private var detailStage: some View {
        if let index = selectedIndex {
            let doc = documents[index]
            VStack(spacing: 8) {
                stageHeader(for: doc, index: index)

                stageBody(for: doc)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
                    .clipShape(.rect(cornerRadius: PanelMetrics.groupRadius))
                    .buttonStyle(EchoButtonStyle())
            }
        } else {
            Text("未选择文件")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
        }
    }

    private func stageHeader(for doc: QueuedDocument, index: Int) -> some View {
        let exportOptions = doc.format.supportedExportFormats
        let exportBinding = Binding<TranslationDocumentFormat>(
            get: { documents.indices.contains(index) ? documents[index].exportFormat : doc.exportFormat },
            set: { newFormat in
                if documents.indices.contains(index) {
                    documents[index].exportFormat = newFormat
                }
            }
        )

        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(doc.url.lastPathComponent)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 9) {
                    ForEach(stageMetadata(for: doc), id: \.self) { label in
                        Text(label)
                            .lineLimit(1)
                    }
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(EchoPanelPalette.detailInk)
            }

            Spacer(minLength: 8)

            if doc.format == .pdf {
                Toggle(isOn: $showsOriginalPDFSplit) {
                    Label("原稿", systemImage: "sidebar.left")
                }
                .toggleStyle(.button)
                .controlSize(.small)
                .help("分屏显示原 PDF")
            }

            if exportOptions.count > 1 {
                Picker("导出格式", selection: exportBinding) {
                    ForEach(exportOptions) { fmt in
                        Text(fmt.exportMenuTitle(sourceFormat: doc.format, originalExtension: doc.ast?.originalFileExtension))
                            .tag(fmt)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()
                .help("导出格式")
            }
        }
        .padding(.horizontal, 15)
        .frame(height: 56)
        .background(EchoPanelPalette.console, in: .rect(cornerRadius: PanelMetrics.groupRadius))
    }

    @ViewBuilder
    private func stageBody(for doc: QueuedDocument) -> some View {
        if doc.isParsing {
            ProgressView("正在解析…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let failure = doc.parseFailure {
            VStack(spacing: 10) {
                Text(failure)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                if operation == nil {
                    Button("重试") { scheduleParse(for: doc.url) }
                        .controlSize(.small)
                }
            }
            .padding(32)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let ast = doc.ast {
            if ast.segments.isEmpty {
                Text("未检测到可翻译的文本")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if doc.format == .pdf && showsOriginalPDFSplit {
                HSplitView {
                    OriginalPDFPreviewRepresentable(url: doc.url, targetPageNumber: focusedPDFPage)
                        .frame(minWidth: 218, idealWidth: 320)
                        .background(EchoPanelPalette.surface)

                    segmentList(doc: doc, ast: ast)
                        .frame(minWidth: 290)
                }
            } else {
                segmentList(doc: doc, ast: ast)
            }
        }
    }

    private func segmentList(doc: QueuedDocument, ast: TranslationDocumentAST) -> some View {
        let gutterWidth: CGFloat = doc.format.isSubtitle ? 132 : 76

        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 7) {
                if let failure = doc.translationFailure {
                    PanelNotice(symbol: "exclamationmark.circle", tint: EchoPanelPalette.warning, message: failure)
                }

                ForEach(ast.segments) { segment in
                    let isEditing = editingSegmentKey == SegmentEditKey(fileURL: doc.url, segmentID: segment.id)

                    SegmentInspectorRow(
                        format: doc.format,
                        segment: segment,
                        layout: outputLayout,
                        gutterWidth: gutterWidth,
                        canEditInline: operation == nil && segment.translatedText != nil,
                        isEditing: isEditing,
                        editingDraft: $editingDraft,
                        onActivateRow: {
                            if let page = segment.pageNumber {
                                focusedPDFPage = page
                            }
                            if operation == nil, let currentTrans = segment.translatedText {
                                editingSegmentKey = SegmentEditKey(fileURL: doc.url, segmentID: segment.id)
                                editingDraft = currentTrans
                            }
                        },
                        onCommitEdit: {
                            commitInlineEditing(fileURL: doc.url, segmentID: segment.id)
                        },
                        onRestoreOriginalTranslation: {
                            restoreOriginalSegmentTranslation(fileURL: doc.url, segmentID: segment.id)
                        },
                        onCancelEdit: {
                            cancelInlineEditing()
                        }
                    )
                }
            }
            .padding(8)
        }
    }

    // MARK: - Queue Operations

    private func chooseFiles() {
        guard operation == nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = TranslationDocumentFormat.allowedOpenContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "添加"
        guard panel.runModal() == .OK else { return }
        _ = appendFiles(panel.urls)
    }

    @discardableResult
    private func appendFiles(_ urls: [URL]) -> Bool {
        var known = Set(documents.map(\.url))
        var addedURLs: [URL] = []

        for url in urls where url.isFileURL {
            guard let format = TranslationDocumentFormat(fileExtension: url.pathExtension) else {
                continue
            }
            guard documents.count < 30 else {
                statusMessage = "单次最多添加 30 个文件"
                break
            }
            if known.insert(url).inserted {
                documents.append(
                    QueuedDocument(
                        url: url,
                        format: format,
                        exportFormat: format.defaultExportFormat
                    )
                )
                addedURLs.append(url)
            }
        }

        if selectedFile == nil {
            selectedFile = documents.first?.url
        }
        for url in addedURLs {
            scheduleParse(for: url)
        }
        return !addedURLs.isEmpty
    }

    private func scheduleParse(for url: URL) {
        parseTasks[url]?.cancel()
        if let idx = documents.firstIndex(where: { $0.url == url }) {
            documents[idx].isParsing = true
            documents[idx].parseFailure = nil
        }

        let task = Task { @MainActor in
            defer { parseTasks.removeValue(forKey: url) }
            do {
                let parsedAST = try await Task.detached(priority: .userInitiated) {
                    try await TranslationDocumentAST.parse(url: url)
                }.value
                try Task.checkCancellation()
                if let idx = documents.firstIndex(where: { $0.url == url }) {
                    documents[idx].ast = parsedAST
                    documents[idx].isParsing = false
                    documents[idx].parseFailure = nil
                }
            } catch is CancellationError {
                return
            } catch {
                if let idx = documents.firstIndex(where: { $0.url == url }) {
                    documents[idx].isParsing = false
                    documents[idx].parseFailure = error.localizedDescription
                }
            }
        }
        parseTasks[url] = task
    }

    private func removeDocument(_ url: URL) {
        guard operation == nil else { return }
        parseTasks[url]?.cancel()
        parseTasks.removeValue(forKey: url)
        if editingSegmentKey?.fileURL == url {
            cancelInlineEditing()
        }
        let oldIndex = documents.firstIndex { $0.url == url }
        documents.removeAll { $0.url == url }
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
        guard operation == nil else { return }
        for task in parseTasks.values { task.cancel() }
        parseTasks.removeAll()
        cancelInlineEditing()
        documents.removeAll()
        selectedFile = nil
        statusMessage = nil
        needsSettingsShortcut = false
    }

    // MARK: - Inline Post-Editing

    private func commitInlineEditing(fileURL: URL, segmentID: Int) {
        if let idx = documents.firstIndex(where: { $0.url == fileURL }) {
            documents[idx].ast?.updateUserTranslation(editingDraft, forSegmentID: segmentID)
        }
        cancelInlineEditing()
    }

    private func restoreOriginalSegmentTranslation(fileURL: URL, segmentID: Int) {
        if let idx = documents.firstIndex(where: { $0.url == fileURL }) {
            documents[idx].ast?.restoreEngineTranslation(forSegmentID: segmentID)
        }
        cancelInlineEditing()
    }

    private func cancelInlineEditing() {
        editingSegmentKey = nil
        editingDraft = ""
    }

    // MARK: - Batch Translation

    private func translateFiles() {
        cancelInlineEditing()
        needsSettingsShortcut = false
        statusMessage = nil

        let selectedSource = source
        let selectedTarget = target
        let engine = QuickTextTranslation.provider(for: resolvedEngine)
        let glossary = state.translationGlossary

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
                statusMessage = "\(engine.displayName) 未配置密钥"
                needsSettingsShortcut = true
                return
            }
            backend = CloudBatchTranslationBackend(engine: engine, config: config, apiKey: key)
        }

        for idx in documents.indices {
            documents[idx].translationFailure = nil
            documents[idx].completedSegments = 0
            documents[idx].estimatedRemainingSeconds = nil
            documents[idx].isTranslated = false
            if var ast = documents[idx].ast {
                for segIdx in ast.segments.indices {
                    ast.segments[segIdx].translatedText = nil
                    ast.segments[segIdx].engineTranslatedText = nil
                    ast.segments[segIdx].isUserEdited = false
                }
                documents[idx].ast = ast
            }
        }

        operation = Task { @MainActor in
            defer {
                activeFile = nil
                operation = nil
            }

            let batchTranslator = BatchDocumentTranslator()

            for index in documents.indices {
                guard !Task.isCancelled else { break }
                let fileURL = documents[index].url
                activeFile = fileURL
                if selectedFile == nil { selectedFile = fileURL }

                if let pendingParse = parseTasks[fileURL] {
                    await pendingParse.value
                }
                guard !Task.isCancelled else { break }

                if documents[index].ast == nil && documents[index].parseFailure == nil {
                    do {
                        let parsed = try await Task.detached(priority: .userInitiated) {
                            try await TranslationDocumentAST.parse(url: fileURL)
                        }.value
                        documents[index].ast = parsed
                        documents[index].isParsing = false
                    } catch is CancellationError {
                        break
                    } catch {
                        documents[index].isParsing = false
                        documents[index].parseFailure = error.localizedDescription
                        documents[index].translationFailure = error.localizedDescription
                        continue
                    }
                }

                guard let initialAST = documents[index].ast else {
                    documents[index].translationFailure = documents[index].parseFailure ?? "无法读取文件"
                    continue
                }
                guard !initialAST.segments.isEmpty else {
                    documents[index].translationFailure = WorkbenchError.emptyDocument.localizedDescription
                    continue
                }

                if documents.count > 1 {
                    statusMessage = "正在翻译 \(index + 1) / \(documents.count)"
                }

                do {
                    let sample = initialAST.languageSample(maxCharacters: 800)
                    let resolvedReq = try await QuickTextTranslation.resolveRequest(
                        sample.isEmpty ? initialAST.segments[0].sourceText : sample,
                        from: selectedSource,
                        to: selectedTarget,
                        engine: engine
                    )
                    documents[index].resolvedPairLabel = "\(resolvedReq.source.compactSymbol) → \(resolvedReq.target.compactSymbol)"

                    let onBatchProgress: @MainActor @Sendable (BatchTranslationProgress) -> Void = { progress in
                        applyLiveBatchProgress(progress, for: fileURL)
                    }

                    let (translatedAST, _) = try await batchTranslator.translate(
                        ast: initialAST,
                        from: resolvedReq.source,
                        to: resolvedReq.target,
                        glossary: glossary,
                        backend: backend
                    ) { progress in
                        await onBatchProgress(progress)
                    }

                    try Task.checkCancellation()
                    documents[index].ast = translatedAST
                    documents[index].completedSegments = translatedAST.segments.count
                    documents[index].estimatedRemainingSeconds = 0
                    documents[index].isTranslated = true
                } catch is CancellationError {
                    break
                } catch {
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

            let failedCount = documents.reduce(0) {
                $0 + (($1.translationFailure != nil || $1.parseFailure != nil) ? 1 : 0)
            }
            if Task.isCancelled {
                statusMessage = "已停止"
            } else if failedCount > 0 {
                statusMessage = "\(failedCount) 个文件未完成"
            } else {
                statusMessage = nil
            }
        }
    }

    @MainActor
    private func applyLiveBatchProgress(_ progress: BatchTranslationProgress, for fileURL: URL) {
        guard let docIdx = documents.firstIndex(where: { $0.url == fileURL }) else { return }
        documents[docIdx].completedSegments = progress.completedSegments
        documents[docIdx].estimatedRemainingSeconds = progress.estimatedRemainingSeconds
        for update in progress.updates {
            documents[docIdx].ast?.applyEngineTranslation(update.translation, forSegmentID: update.segmentID)
        }
    }

    // MARK: - Export

    private func saveSingleDocument(_ doc: QueuedDocument) {
        guard let ast = doc.ast, doc.canExport else { return }
        let targetFormat = doc.exportFormat
        let ext = targetFormat.preferredFileExtension(originalExtension: ast.originalFileExtension)
        let suffix = outputLayout.isBilingual ? "-双语" : "-译文"
        let baseName = doc.url.deletingPathExtension().lastPathComponent + suffix

        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [targetFormat.contentType]
        panel.nameFieldStringValue = "\(baseName).\(ext)"
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let scoped = destination.startAccessingSecurityScopedResource()
        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }

        do {
            let exportedData = try ast.exportData(as: targetFormat, layout: outputLayout)
            try exportedData.write(to: destination, options: .atomic)
        } catch {
            statusMessage = "导出失败：\(error.localizedDescription)"
        }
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
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        for doc in ready {
            guard let ast = doc.ast else { continue }
            do {
                let data = try ast.exportData(as: doc.exportFormat, layout: outputLayout)
                let ext = doc.exportFormat.preferredFileExtension(originalExtension: ast.originalFileExtension)
                try writeUniqueFile(data: data, originalURL: doc.url, targetExtension: ext, layout: outputLayout, toFolder: folder)
            } catch {
                statusMessage = "导出失败：\(error.localizedDescription)"
                return
            }
        }
    }

    private func writeUniqueFile(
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

        let stem = originalURL.deletingPathExtension().lastPathComponent + (layout.isBilingual ? "-双语" : "-译文")
        for number in 1...1_000 {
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

    private func stageMetadata(for doc: QueuedDocument) -> [String] {
        guard let ast = doc.ast else { return [] }
        var parts: [String] = []
        if let pages = ast.pageCount {
            parts.append("\(pages) 页")
        }
        parts.append(doc.format.isSubtitle ? "\(ast.segments.count) 条" : "\(ast.segments.count) 段")
        if let pair = doc.resolvedPairLabel {
            parts.append(pair)
        }
        return parts
    }
}

// MARK: - Native Sidebar Row

private struct SidebarFileRow: View {
    let document: DocumentTranslationView.QueuedDocument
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

            if document.isParsing || isActive {
                ProgressView()
                    .controlSize(.small)
            } else if isHovered && canRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("移除")
                .accessibilityLabel("移除 \(document.url.lastPathComponent)")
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
            return "解析中…"
        }
        let total = document.totalSegments
        if isActive {
            return "\(document.completedSegments) / \(total)"
        }
        if let pages = document.ast?.pageCount {
            return "\(pages) 页"
        }
        return "\(total) \(document.format.isSubtitle ? "条" : "段")"
    }
}

// MARK: - Zero-Jitter Segment Inspector Row

private struct SegmentInspectorRow: View {
    let format: TranslationDocumentFormat
    let segment: TranslationSegment
    let layout: DocumentOutputLayout
    let gutterWidth: CGFloat
    let canEditInline: Bool
    let isEditing: Bool
    @Binding var editingDraft: String
    let onActivateRow: () -> Void
    let onCommitEdit: () -> Void
    let onRestoreOriginalTranslation: () -> Void
    let onCancelEdit: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.tileRadius)
        return HStack(alignment: .top, spacing: 16) {
            leftGutter
                .frame(width: gutterWidth, alignment: .leading)

            rightContent
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background(EchoPanelPalette.channel.opacity(0.66), in: shape)
        .background {
            shape.fill(isEditing ? EchoPanelPalette.selectionFill : EchoPanelPalette.rowHover)
                .opacity(isEditing || (isHovered && canEditInline) ? 1 : 0)
                .allowsHitTesting(false)
        }
        .contentShape(shape)
        .onTapGesture {
            if !isEditing {
                onActivateRow()
            }
        }
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : PanelMotion.feedback, value: isHovered)
    }

    private var leftGutter: some View {
        VStack(alignment: .leading, spacing: 4) {
            if format.isSubtitle {
                Text("#\(segment.ordinal)")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(HistoryPalette.muted)

                if let time = segment.timeRangeLabel {
                    Text(time)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(HistoryPalette.muted)
                        .lineLimit(2)
                }
            } else if format == .pdf, let page = segment.pageNumber {
                Text("第 \(page) 页")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(HistoryPalette.muted)
                Text("第 \(segment.paragraphInPage ?? segment.ordinal) 段")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(HistoryPalette.muted)
            } else {
                Text("\(segment.ordinal)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(HistoryPalette.muted)
            }

            if let speaker = segment.speaker, !speaker.isEmpty {
                Text(speaker)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(HistoryPalette.accent)
                    .lineLimit(1)
            } else if let kindBadge = segment.kind.badgeLabel {
                Text(kindBadge)
                    .font(.system(size: 10))
                    .foregroundStyle(HistoryPalette.muted)
            }
        }
    }

    @ViewBuilder
    private var rightContent: some View {
        if isEditing {
            VStack(alignment: .leading, spacing: 8) {
                Text(segment.sourceText)
                    .font(.system(size: 12.5))
                    .foregroundStyle(HistoryPalette.sourceInk)
                    .lineSpacing(3)
                    .textSelection(.enabled)

                TextField("译文", text: $editingDraft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .foregroundStyle(HistoryPalette.ink)
                    .lineLimit(2...10)
                    .padding(8)
                    .background(EchoPanelPalette.selectionFill, in: .rect(cornerRadius: 6))
                    .onExitCommand(perform: onCancelEdit)

                HStack(spacing: 8) {
                    Button("完成", action: onCommitEdit)
                        .keyboardShortcut(.return, modifiers: .command)
                        .controlSize(.small)

                    if let engineOriginal = segment.engineTranslatedText,
                       (segment.isUserEdited || editingDraft.trimmingCharacters(in: .whitespacesAndNewlines) != engineOriginal) {
                        Button("还原", action: onRestoreOriginalTranslation)
                            .controlSize(.small)
                    }

                    Button("取消", action: onCancelEdit)
                        .keyboardShortcut(.cancelAction)
                        .controlSize(.small)
                }
            }
        } else if let translated = segment.translatedText {
            VStack(alignment: .leading, spacing: 6) {
                switch layout {
                case .translationOnly:
                    translatedBlock(translated)

                case .bilingualTranslationFirst:
                    translatedBlock(translated)
                    secondaryOriginalBlock(segment.sourceText)

                case .bilingualOriginalFirst:
                    primaryOriginalBlock(segment.sourceText)
                    secondaryTranslatedBlock(translated)
                }
            }
        } else {
            primaryOriginalBlock(segment.sourceText)
        }
    }

    private func translatedBlock(_ text: String) -> some View {
        let isHeading = segment.kind.isHeading
        return Text(text)
            .font(.system(size: isHeading ? 16 : 14.5, weight: isHeading ? .semibold : .regular))
            .foregroundStyle(HistoryPalette.ink)
            .lineSpacing(3.5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secondaryTranslatedBlock(_ text: String) -> some View {
        let isHeading = segment.kind.isHeading
        return HStack(alignment: .top, spacing: 8) {
            Rectangle()
                .fill(HistoryPalette.accent)
                .frame(width: 2)
                .padding(.vertical, 2)

            Text(text)
                .font(.system(size: isHeading ? 15.5 : 14.5, weight: isHeading ? .semibold : .regular))
                .foregroundStyle(HistoryPalette.ink)
                .lineSpacing(3.5)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func primaryOriginalBlock(_ text: String) -> some View {
        let isHeading = segment.kind.isHeading
        return Text(text)
            .font(.system(size: isHeading ? 15 : 13.5, weight: isHeading ? .semibold : .regular))
            .foregroundStyle(HistoryPalette.sourceInk)
            .lineSpacing(3)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func secondaryOriginalBlock(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12.5))
            .foregroundStyle(HistoryPalette.muted)
            .lineSpacing(2.5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - PDFKit Split Preview

private struct OriginalPDFPreviewRepresentable: NSViewRepresentable {
    let url: URL
    let targetPageNumber: Int

    final class Coordinator {
        var loadedURL: URL?
        var lastSyncedPage: Int = 1
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        loadIfNeeded(into: pdfView, coordinator: context.coordinator)
        return pdfView
    }

    func updateNSView(_ pdfView: PDFView, context: Context) {
        loadIfNeeded(into: pdfView, coordinator: context.coordinator)
        guard context.coordinator.lastSyncedPage != targetPageNumber,
              let doc = pdfView.document,
              targetPageNumber >= 1,
              targetPageNumber <= doc.pageCount,
              let page = doc.page(at: targetPageNumber - 1) else {
            return
        }
        context.coordinator.lastSyncedPage = targetPageNumber
        pdfView.go(to: page)
    }

    private func loadIfNeeded(into pdfView: PDFView, coordinator: Coordinator) {
        guard coordinator.loadedURL != url else { return }
        coordinator.loadedURL = url
        coordinator.lastSyncedPage = 1
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        pdfView.document = PDFDocument(url: url)
    }
}
