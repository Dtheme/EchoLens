import SwiftUI

struct TranslationSettingsTab: View {
    @Environment(AppState.self) private var state

    @State private var baseURLInput = ""
    @State private var baseURLError: String?
    @State private var modelDraft: String?
    @State private var apiKeyInput = ""
    @State private var apiKeyError: String?
    @State private var fetchedModels: [String] = []
    @State private var modelTask: Task<Void, Never>?
    @State private var modelsMessage: String?

    @State private var testTask: Task<Void, Never>?
    @State private var activeTestID: UUID?
    @State private var testResult: String?
    @State private var testIsError = false

    private enum ScrollTarget: Hashable { case interfaceConfiguration }

    private var selectedEngine: TranslationEngine { state.cloudConfigurationEngine ?? state.translationEngine }
    private var configuresQuickTranslation: Bool { state.quickCloudConfigurationEngine != nil }
    private var baseURL: String { state.cloudConfig(for: selectedEngine).baseURL }
    private var model: String { state.cloudConfig(for: selectedEngine).model }
    private var hasUnappliedBaseURL: Bool {
        baseURLInput.trimmingCharacters(in: .whitespacesAndNewlines) != baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var hasUnappliedModel: Bool {
        guard let modelDraft else { return false }
        return modelDraft.trimmingCharacters(in: .whitespacesAndNewlines) != model.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private var isTesting: Bool { testTask != nil }

    var body: some View {
        ScrollViewReader { proxy in
            form
                .task(id: state.cloudSetupRequest) { @MainActor in
                    guard state.cloudConfigurationEngine != nil else { return }
                    await Task.yield()
                    guard !Task.isCancelled, state.cloudConfigurationEngine != nil else { return }
                    proxy.scrollTo(ScrollTarget.interfaceConfiguration, anchor: .center)
                }
        }
    }

    private var form: some View {
        @Bindable var bindableState = state

        return SettingsPane {
            SettingsGroup {
                if configuresQuickTranslation {
                    LabeledContent("Echo快译引擎", value: TranslationEngineChoice.customAI.displayName)
                    if state.quickTranslationEngine != selectedEngine {
                        Text("快译引擎待配置")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    LabeledContent("翻译引擎") {
                        EchoMenuPicker(
                            "翻译引擎",
                            selection: Binding(
                                get: { selectedEngine.isCloud ? .customAI : .apple },
                                set: {
                                    let active = state.translationEngine
                                    if state.chooseTranslationEngine($0), state.translationEngine != active {
                                        SessionController.shared.applyTranslationSettingsChange()
                                    }
                                }
                            ),
                            options: TranslationEngineChoice.allCases,
                            optionTitle: \.displayName
                        )
                    }
                    if state.pendingCloudTranslationEngine != nil {
                        Text("引擎待配置")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if state.needsRestartForTranslationEngine {
                        Text("下次会话生效")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if selectedEngine.isCloud {
                SettingsGroup("接口配置") {
                    cloudAddressField

                    if !selectedEngine.usesLiveAudio {
                        cloudModelFields
                            .disabled(hasUnappliedBaseURL)
                    }

                    apiKeyFields
                    connectionTestFields
                    if selectedEngine.usesLiveAudio {
                        Text("实时音频将发送至云端")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !configuresQuickTranslation && !selectedEngine.usesLiveAudio {
                SettingsGroup {
                    DisclosureGroup("高级选项") {
                        VStack(alignment: .leading, spacing: 12) {
                            translationToggle("边说边译", isOn: $bindableState.simultaneousMode)
                                .help("按意群实时预译并流式刷新译文")

                            if selectedEngine.isCloud {
                                translationToggle("本地预译，云端定稿", isOn: $bindableState.hybridTranslation)
                                    .help("先显示本地草稿，定稿后替换为云端译文")

                                translationToggle("缺少离线包时云端预览", isOn: $bindableState.cloudLivePreview)
                                    .help("说话时将未定稿文本发送至云服务以生成实时预览")

                                translationToggle("停顿时提前请求云端定稿", isOn: $bindableState.prefetchCloudFinal)
                                    .help("句末停顿时提前发起云端翻译以降低延迟")

                                if selectedEngine == .deepseek && model.trimmingCharacters(in: .whitespacesAndNewlines) != "deepseek-flash" {
                                    translationToggle("使用快速模型预览", isOn: $bindableState.fastPreviewModel)
                                        .help("预览使用快速模型，定稿使用所选主模型")
                                }

                                CloudGlossaryField(text: $bindableState.translationGlossary)
                            }
                        }
                    }
                }
            }
        }
        .onAppear { baseURLInput = baseURL }
        .onChange(of: selectedEngine) { _, _ in
            baseURLInput = baseURL
            baseURLError = nil
            modelDraft = nil
            apiKeyInput = ""
            apiKeyError = nil
            resetModels()
            resetConnectionTest()
        }
        .onChange(of: baseURL) { _, newURL in
            baseURLInput = newURL
            baseURLError = nil
            resetModels()
            resetConnectionTest()
        }
        .onChange(of: baseURLInput) { _, _ in
            baseURLError = nil
            resetModels()
            resetConnectionTest()
        }
        .onChange(of: model) { _, _ in
            resetConnectionTest()
        }
        .onChange(of: modelDraft) { _, _ in
            resetConnectionTest()
        }
        .onChange(of: apiKeyInput) { _, _ in
            resetModels()
            resetConnectionTest()
        }
        .onChange(of: state.apiKeyRevision) { _, _ in
            resetModels()
            resetConnectionTest()
        }
        .onDisappear {
            resetModels()
            resetConnectionTest()
            state.cancelCloudSetup()
        }
    }

    private func translationToggle(_ title: String, isOn: Binding<Bool>, note: String? = nil) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                if let note {
                    Text(note)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .onChange(of: isOn.wrappedValue) { _, _ in
            SessionController.shared.applyTranslationSettingsChange()
        }
    }

    // MARK: - Cloud Config

    @ViewBuilder
    private var cloudAddressField: some View {
        cloudField("服务地址") {
            HStack(spacing: 8) {
                TextField("服务地址", text: $baseURLInput, prompt: Text("https://api.example.com/v1"))
                    .labelsHidden()
                    .echoTextField()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.leading)
                    .onSubmit(applyBaseURL)

                if hasUnappliedBaseURL {
                    Button("应用", action: applyBaseURL)
                        .accessibilityLabel("应用服务地址")
                }

                if baseURL != selectedEngine.defaultBaseURL || hasUnappliedBaseURL {
                    Button("恢复默认服务地址", systemImage: "arrow.counterclockwise") {
                        baseURLInput = selectedEngine.defaultBaseURL
                        applyBaseURL()
                    }
                    .labelStyle(.iconOnly)
                    .help("恢复默认服务地址")
                }
            }
        }
        .id(ScrollTarget.interfaceConfiguration)

        if let baseURLError {
            Label(baseURLError, systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder
    private var cloudModelFields: some View {
        let modelBinding = Binding<String>(
            get: { model },
            set: applyModel
        )
        let draftBinding = Binding<String>(
            get: { modelDraft ?? model },
            set: { modelDraft = $0 }
        )

        cloudField("模型") {
            HStack(spacing: 8) {
                TextField("模型", text: draftBinding, prompt: Text(selectedEngine.defaultModel))
                    .labelsHidden()
                    .echoTextField()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.leading)
                    .onSubmit { applyModel(draftBinding.wrappedValue) }

                if hasUnappliedModel {
                    Button("应用") { applyModel(draftBinding.wrappedValue) }
                        .accessibilityLabel("应用模型")
                }

                Button(modelTask == nil ? "获取模型" : "获取中…", action: fetchModels)
                    .disabled(modelTask != nil || hasUnappliedBaseURL)

                if model != selectedEngine.defaultModel || hasUnappliedModel {
                    Button("恢复默认模型", systemImage: "arrow.counterclockwise") { applyModel(selectedEngine.defaultModel) }
                        .labelStyle(.iconOnly)
                        .help("恢复默认模型")
                }
            }
        }

        if !fetchedModels.isEmpty {
            let options = fetchedModels.contains(model) ? fetchedModels : [model] + fetchedModels
            LabeledContent("可用模型") {
                EchoMenuPicker("可用模型", selection: modelBinding, options: options) { $0 }
                    .frame(maxWidth: 460, alignment: .trailing)
                    .help(model)
            }
        }

        if let modelsMessage {
            Text(modelsMessage)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - API Key (Keychain)

    @ViewBuilder
    private var apiKeyFields: some View {
        let _ = state.apiKeyRevision
        let savedInKeychain = KeychainStore.get(selectedEngine.keychainAccount)
        let effectiveKey = savedInKeychain ?? KeychainStore.apiKey(for: selectedEngine, baseURL: baseURL)

        cloudField("API Key") {
            HStack(spacing: 8) {
                SecureField("API Key", text: $apiKeyInput, prompt: Text("输入密钥"))
                    .labelsHidden()
                    .echoTextField()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.leading)
                    .onSubmit(saveAPIKey)

                Button("保存") {
                    saveAPIKey()
                }
                .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let savedInKeychain, !savedInKeychain.isEmpty {
                    Button("清除", role: .destructive) {
                        updateAPIKey(nil)
                    }
                }
            }
            .disabled(hasUnappliedBaseURL)
        }

        HStack(spacing: 8) {
            if let savedInKeychain, !savedInKeychain.isEmpty {
                Label("已保存 ••••\(String(savedInKeychain.suffix(4)))", systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else if let effectiveKey, !effectiveKey.isEmpty {
                Label("来自环境变量 ••••\(String(effectiveKey.suffix(4)))", systemImage: "terminal")
                    .foregroundStyle(.secondary)
            } else {
                Text(KeychainStore.readFailed(selectedEngine.keychainAccount) ? "无法读取钥匙串中的密钥" : "未配置密钥")
                    .foregroundStyle(.secondary)
            }
            if KeychainStore.readFailed(selectedEngine.keychainAccount) {
                Button("重新读取") {
                    let engine = selectedEngine
                    _ = KeychainStore.get(engine.keychainAccount, retryIfFailed: true)
                    state.noteAPIKeyChange(for: engine)
                    if !KeychainStore.readFailed(engine.keychainAccount) { applyConfigurationChange() }
                }
                .help("重新读取钥匙串中的 API Key")
            }

            if !hasUnappliedBaseURL, let apiKeyLink {
                Spacer()
                Link("获取 API Key", destination: apiKeyLink)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(.subheadline)

        if let apiKeyError {
            Label(apiKeyError, systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
    }

    private func cloudField<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .accessibilityHidden(true)
            content()
        }
    }

    private var apiKeyLink: URL? {
        switch selectedEngine {
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .deepseek: return URL(string: "https://platform.deepseek.com")
        case .doubao: return URL(string: "https://console.volcengine.com/speech")
        case .kimi:
            let isGlobal = URL(string: baseURL)?.host?.lowercased() == "api.moonshot.ai"
            return URL(string: isGlobal ? "https://platform.kimi.ai" : "https://platform.moonshot.cn")
        case .apple, .custom: return nil
        }
    }

    // MARK: - Test Connection

    @ViewBuilder
    private var connectionTestFields: some View {
        Button(isTesting ? "测试中…" : "测试连接", action: testConnection)
            .disabled(isTesting || hasUnappliedBaseURL || hasUnappliedModel)

        if let testResult {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: testIsError ? "exclamationmark.circle" : (isTesting ? "ellipsis" : "checkmark"))
                    .foregroundStyle(testIsError ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                Text(testResult)
                    .font(.subheadline)
                    .foregroundStyle(testIsError ? .red : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Actions

    private func applyModel(_ input: String) {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        modelDraft = nil
        guard name != model else { return }
        let engine = selectedEngine
        var config = state.cloudConfig(for: engine)
        config.model = name
        state.cloudConfigs[engine] = config
        applyConfigurationChange()
    }

    private func applyBaseURL() {
        guard hasUnappliedBaseURL else { return }
        let address = baseURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try state.applyCloudAddress(address)
            baseURLInput = baseURL
            baseURLError = nil
            apiKeyInput = ""
            applyConfigurationChange()
        } catch {
            baseURLError = error.localizedDescription
        }
    }

    private func applyConfigurationChange() {
        if configuresQuickTranslation {
            if !hasUnappliedBaseURL && !hasUnappliedModel {
                _ = state.completeQuickCloudSetupIfReady()
            }
            return
        }
        if state.pendingCloudTranslationEngine != nil, !state.completeCloudSetupIfReady() { return }
        SessionController.shared.applyTranslationSettingsChange()
    }

    private func resetModels() {
        modelTask?.cancel()
        modelTask = nil
        fetchedModels = []
        modelsMessage = nil
    }

    private func resetConnectionTest() {
        activeTestID = nil
        testTask?.cancel()
        testTask = nil
        testResult = nil
        testIsError = false
    }

    private func saveAPIKey() {
        let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        updateAPIKey(trimmed)
    }

    private func updateAPIKey(_ key: String?) {
        let engine = selectedEngine
        do {
            try KeychainStore.set(key, for: engine.keychainAccount)
            apiKeyError = nil
            apiKeyInput = ""
            state.noteAPIKeyChange(for: engine)
            applyConfigurationChange()
        } catch {
            let action = key == nil ? "清除" : "保存"
            apiKeyError = "\(action) API Key 失败：\(error.localizedDescription)"
        }
    }

    private func resolvedAPIKey() -> String? {
        let typed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return KeychainStore.apiKey(for: selectedEngine, baseURL: baseURL)
    }

    private func fetchModels() {
        guard let key = resolvedAPIKey(), !key.isEmpty else {
            modelsMessage = "请先输入或保存 API Key。"
            return
        }
        let engine = selectedEngine
        let baseURL = state.cloudConfig(for: engine).baseURL
        let keyInput = apiKeyInput
        let keyRevision = state.apiKeyRevision
        modelsMessage = nil

        modelTask = Task { @MainActor in
            defer { if !Task.isCancelled { modelTask = nil } }
            let isCurrent = {
                !Task.isCancelled && selectedEngine == engine && state.cloudConfig(for: engine).baseURL == baseURL
                    && apiKeyInput == keyInput && state.apiKeyRevision == keyRevision
            }
            do {
                let models = try await CloudTranslator.listModels(baseURL: baseURL, apiKey: key)
                guard isCurrent() else { return }
                fetchedModels = models
                modelsMessage = models.isEmpty ? "服务未返回模型列表，请手动填写模型。" : nil
            } catch {
                guard isCurrent() else { return }
                modelsMessage = "获取失败：\(error.localizedDescription)"
            }
        }
    }

    private func testConnection() {
        guard let key = resolvedAPIKey(), !key.isEmpty else {
            testIsError = true
            testResult = "未找到 API Key，请先输入或保存。"
            return
        }
        let config = state.cloudConfig(for: selectedEngine)
        let engine = selectedEngine
        let keyInput = apiKeyInput
        let keyRevision = state.apiKeyRevision
        let runID = UUID()
        activeTestID = runID
        testResult = nil
        testIsError = false
        let startTime = CFAbsoluteTimeGetCurrent()

        testTask = Task { @MainActor in
            defer {
                if activeTestID == runID {
                    activeTestID = nil
                    testTask = nil
                }
            }
            let isCurrent: @MainActor () -> Bool = {
                activeTestID == runID && selectedEngine == engine && state.cloudConfig(for: engine) == config
                    && apiKeyInput == keyInput && state.apiKeyRevision == keyRevision
            }
            do {
                if engine.usesLiveAudio {
                    try await DoubaoInterpretation.checkConnection(apiKey: key)
                    guard isCurrent() else { return }
                    testResult = "同传连接成功。"
                    return
                }
                let translator = CloudTranslator(engine: engine, config: config, apiKey: key)
                let output = try await translator.translateStream(
                    "你好，很高兴认识你。",
                    from: .chinese,
                    to: .english,
                    context: []
                ) { partial in
                    Task { @MainActor in
                        guard isCurrent() else { return }
                        testResult = partial
                    }
                }
                guard isCurrent() else { return }
                let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded()))
                testIsError = false
                testResult = "\(output)\n耗时 \(elapsedMs) ms"
            } catch {
                guard isCurrent() else { return }
                testIsError = true
                testResult = error.localizedDescription
            }
        }
    }
}
