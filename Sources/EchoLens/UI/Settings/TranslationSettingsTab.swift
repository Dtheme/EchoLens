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
                let pending = configuresQuickTranslation
                    ? state.quickTranslationEngine != selectedEngine
                    : state.pendingCloudTranslationEngine != nil
                LabeledContent(configuresQuickTranslation ? L10n.tr("Echo快译引擎") : L10n.tr("翻译引擎")) {
                    HStack(spacing: 8) {
                        if pending {
                            Text(L10n.tr("待配置")).font(.subheadline).foregroundStyle(.secondary)
                        } else if !configuresQuickTranslation && state.needsRestartForTranslationEngine {
                            Text(L10n.tr("下次会话生效")).font(.subheadline).foregroundStyle(.secondary)
                        }

                        if configuresQuickTranslation {
                            Text(TranslationEngineChoice.customAI.displayName)
                        } else {
                            EchoMenuPicker(
                                L10n.tr("翻译引擎"),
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
                    }
                }
            }

            if selectedEngine.isCloud {
                SettingsGroup(L10n.tr("接口配置")) {
                    cloudAddressField

                    if !selectedEngine.usesLiveAudio {
                        cloudModelFields
                            .disabled(hasUnappliedBaseURL)
                    }

                    apiKeyFields
                    connectionTestFields
                    if selectedEngine.usesLiveAudio {
                        Text(L10n.tr("实时音频将发送至云端"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !configuresQuickTranslation && !selectedEngine.usesLiveAudio {
                SettingsGroup {
                    DisclosureGroup(L10n.tr("高级选项")) {
                        VStack(alignment: .leading, spacing: 12) {
                            translationToggle(L10n.tr("边说边译"), isOn: $bindableState.simultaneousMode)

                            if selectedEngine.isCloud {
                                translationToggle(L10n.tr("本地预译，云端定稿"), isOn: $bindableState.hybridTranslation)

                                translationToggle(L10n.tr("缺少离线包时云端预览"), isOn: $bindableState.cloudLivePreview)
                                    .help(L10n.tr("未定稿文本将发送至云端"))

                                translationToggle(L10n.tr("停顿时提前请求云端定稿"), isOn: $bindableState.prefetchCloudFinal)

                                if selectedEngine == .deepseek && model.trimmingCharacters(in: .whitespacesAndNewlines) != "deepseek-flash" {
                                    translationToggle(L10n.tr("使用快速模型预览"), isOn: $bindableState.fastPreviewModel)
                                        .help(L10n.tr("定稿仍使用主模型"))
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

    private func translationToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .onChange(of: isOn.wrappedValue) { _, _ in
                SessionController.shared.applyTranslationSettingsChange()
            }
    }

    // MARK: - Cloud Config

    @ViewBuilder
    private var cloudAddressField: some View {
        cloudField(L10n.tr("服务地址")) {
            HStack(spacing: 8) {
                TextField(L10n.tr("服务地址"), text: $baseURLInput, prompt: Text("https://api.example.com/v1"))
                    .labelsHidden()
                    .echoTextField()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.leading)
                    .onSubmit(applyBaseURL)

                if hasUnappliedBaseURL {
                    Button(L10n.tr("应用"), action: applyBaseURL)
                        .accessibilityLabel(L10n.tr("应用服务地址"))
                }

                if baseURL != selectedEngine.defaultBaseURL || hasUnappliedBaseURL {
                    Button(L10n.tr("恢复默认服务地址"), systemImage: "arrow.counterclockwise") {
                        baseURLInput = selectedEngine.defaultBaseURL
                        applyBaseURL()
                    }
                    .labelStyle(.iconOnly)
                    .help(L10n.tr("恢复默认服务地址"))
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

        cloudField(L10n.tr("模型")) {
            HStack(spacing: 8) {
                TextField(L10n.tr("模型"), text: draftBinding, prompt: Text(selectedEngine.defaultModel))
                    .labelsHidden()
                    .echoTextField()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.leading)
                    .onSubmit { applyModel(draftBinding.wrappedValue) }

                if hasUnappliedModel {
                    Button(L10n.tr("应用")) { applyModel(draftBinding.wrappedValue) }
                        .accessibilityLabel(L10n.tr("应用模型"))
                }

                Button(modelTask == nil ? L10n.tr("获取模型") : L10n.tr("获取中…"), action: fetchModels)
                    .disabled(modelTask != nil || hasUnappliedBaseURL)

                if model != selectedEngine.defaultModel || hasUnappliedModel {
                    Button(L10n.tr("恢复默认模型"), systemImage: "arrow.counterclockwise") { applyModel(selectedEngine.defaultModel) }
                        .labelStyle(.iconOnly)
                        .help(L10n.tr("恢复默认模型"))
                }
            }
        }

        if !fetchedModels.isEmpty {
            let options = fetchedModels.contains(model) ? fetchedModels : [model] + fetchedModels
            LabeledContent(L10n.tr("可用模型")) {
                EchoMenuPicker(L10n.tr("可用模型"), selection: modelBinding, options: options) { $0 }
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

        cloudField(L10n.tr("API Key")) {
            HStack(spacing: 8) {
                SecureField(L10n.tr("API Key"), text: $apiKeyInput, prompt: Text(L10n.tr("输入密钥")))
                    .labelsHidden()
                    .echoTextField()
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.leading)
                    .onSubmit(saveAPIKey)

                Button(L10n.tr("保存")) {
                    saveAPIKey()
                }
                .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                if let savedInKeychain, !savedInKeychain.isEmpty {
                    Button(L10n.tr("清除"), role: .destructive) {
                        updateAPIKey(nil)
                    }
                }
            }
            .disabled(hasUnappliedBaseURL)
        }

        HStack(spacing: 8) {
            if let savedInKeychain, !savedInKeychain.isEmpty {
                Label(L10n.tr("已保存 ••••%@", String(savedInKeychain.suffix(4))), systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else if let effectiveKey, !effectiveKey.isEmpty {
                Label(L10n.tr("来自环境变量 ••••%@", String(effectiveKey.suffix(4))), systemImage: "terminal")
                    .foregroundStyle(.secondary)
            } else {
                Text(KeychainStore.readFailed(selectedEngine.keychainAccount) ? L10n.tr("无法读取钥匙串中的密钥") : L10n.tr("未配置密钥"))
                    .foregroundStyle(.secondary)
            }
            if KeychainStore.readFailed(selectedEngine.keychainAccount) {
                Button(L10n.tr("重新读取")) {
                    let engine = selectedEngine
                    _ = KeychainStore.get(engine.keychainAccount, retryIfFailed: true)
                    state.noteAPIKeyChange(for: engine)
                    if !KeychainStore.readFailed(engine.keychainAccount) { applyConfigurationChange() }
                }
                .help(L10n.tr("重新读取钥匙串中的 API Key"))
            }

            if !hasUnappliedBaseURL, let apiKeyLink {
                Spacer()
                Link(L10n.tr("获取 API Key"), destination: apiKeyLink)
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
        Button(isTesting ? L10n.tr("测试中…") : L10n.tr("测试连接"), action: testConnection)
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
            apiKeyError = key == nil
                ? L10n.tr("清除 API Key 失败：%@", error.localizedDescription)
                : L10n.tr("保存 API Key 失败：%@", error.localizedDescription)
        }
    }

    private func resolvedAPIKey() -> String? {
        let typed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return KeychainStore.apiKey(for: selectedEngine, baseURL: baseURL)
    }

    private func fetchModels() {
        guard let key = resolvedAPIKey(), !key.isEmpty else {
            modelsMessage = L10n.tr("请先输入或保存 API Key。")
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
                modelsMessage = models.isEmpty ? L10n.tr("服务未返回模型列表，请手动填写模型。") : nil
            } catch {
                guard isCurrent() else { return }
                modelsMessage = L10n.tr("获取失败：%@", error.localizedDescription)
            }
        }
    }

    private func testConnection() {
        guard let key = resolvedAPIKey(), !key.isEmpty else {
            testIsError = true
            testResult = L10n.tr("未找到 API Key，请先输入或保存。")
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
                    testResult = L10n.tr("同传连接成功。")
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
                testResult = L10n.tr("%@\n耗时 %@ ms", output, "\(elapsedMs)")
            } catch {
                guard isCurrent() else { return }
                testIsError = true
                testResult = error.localizedDescription
            }
        }
    }
}
