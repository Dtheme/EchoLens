import Foundation
import Observation

enum LiveLanguageScope: String, CaseIterable, Sendable {
    case shared, bySource
}

/// Central observable app state. Persisted settings write through to UserDefaults.
/// All UI reads from here; `SessionController` drives the live values.
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    private struct CloudSetup {
        enum Target: Equatable { case realtime, quickTranslation }

        var engine: TranslationEngine
        let target: Target
    }

    private let defaults: UserDefaults
    let quickPhrasebook: QuickPhrasebook
    let quickActionPlugins: QuickActionPlugins
    var pluginSettingsID: String?
    private(set) var pendingPluginImports: [URL] = []

    func enqueuePluginFiles(_ urls: [URL]) {
        var seen = Set(pendingPluginImports)
        for url in urls where PluginPackage.accepts(url) {
            let file = url.standardizedFileURL
            if seen.insert(file).inserted { pendingPluginImports.append(file) }
        }
    }

    func takePluginFiles(excluding active: [URL] = []) -> [URL] {
        let excluded = Set(active.map(\.standardizedFileURL))
        pendingPluginImports.removeAll(where: excluded.contains)
        guard active.isEmpty else { return [] }
        defer { pendingPluginImports.removeAll() }
        return pendingPluginImports
    }

    // MARK: Live (not persisted)

    var isRunning = false
    var isStarting = false
    var isOpeningSystemAudio = false
    var isStopping = false
    var isCapturePaused = false
    var audioSourceIssues: [AudioSource: AudioSourceIssue] = [:]
    var audioSourcesRecovering: Set<AudioSource> = []
    var micLevel: Float = 0          // 0...1
    var systemLevel: Float = 0       // 0...1
    var micGated = false             // true while EchoGuard suppresses mic (speaker echo)
    var currentRoute: OutputRoute = .unknown
    var outputIsMuted = false        // true when system default output is muted or volume == 0
    var inputIsBluetoothHFP = false
    var statusMessage: String?       // transient info / error text shown in menu bar panel
    var speakerDiarizationNote: String?
    var overlapTranslationNote: String?
    var isLayoutEditing = false      // overlay accepts mouse for drag/resize
    var documentCloseWarning: String?
    var pendingDocumentImports: [URL] = []

    func takePendingDocumentImports() -> [URL] {
        defer { pendingDocumentImports.removeAll() }
        return pendingDocumentImports
    }

    var subtitleInteractive = false  // overlay accepts mouse/scroll for history browsing (⌥⌘P)
    var optionHoverUnlocked = false  // temporary interactive unlock while holding ⌥ over subtitle bar
    var subtitleHoverActive = false
    private var apiKeyRevisions: [TranslationEngine: Int] = [:]
    var isCheckingAudio = false
    private var cloudSetup: CloudSetup?
    private(set) var cloudSetupRequest = 0
    let captions = CaptionStore()

    var effectiveRoute: EffectiveRoute {
        switch routeMode {
        case .headphones: return .headphones
        case .speakers: return .speakers
        case .auto: return currentRoute.isHeadphones ? .headphones : .speakers
        }
    }

    /// Whether speaker→mic echo suppression should actually run.
    /// Automatically off in headphones mode, when system speakers are muted/volume=0,
    /// or when "静音看字幕" mutes tapped playback.
    var shouldSuppressEcho: Bool {
        effectiveRoute == .speakers && !outputIsMuted && !muteSystemOutputWhileRunning
    }

    /// True whenever the subtitle bar should accept mouse wheel / click interactions for scrolling history.
    var isSubtitleScrollInteractive: Bool {
        subtitleInteractive || optionHoverUnlocked
    }

    var keepsSubtitlePanelVisible: Bool {
        isLayoutEditing || subtitleInteractive
            || (!captions.items.isEmpty && (subtitlePinned || subtitleHoverActive || optionHoverUnlocked))
    }

    var canDragSubtitleBar: Bool {
        displayMode == .subtitleBar && !subtitlePinned && !isSubtitleScrollInteractive
    }

    var subtitleContentAcceptsMouse: Bool {
        displayMode == .subtitleBar && (isLayoutEditing || isSubtitleScrollInteractive)
    }

    // MARK: Persisted settings

    var micEnabled: Bool { didSet { defaults.set(micEnabled, forKey: K.micEnabled) } }
    var systemEnabled: Bool { didSet { defaults.set(systemEnabled, forKey: K.systemEnabled) } }
    var liveLanguageScope: LiveLanguageScope {
        didSet {
            guard oldValue != liveLanguageScope else { return }
            if liveLanguageScope == .bySource,
               [K.micLanguage, K.systemLanguage, K.micTargetLanguage, K.systemTargetLanguage]
                   .allSatisfy({ defaults.object(forKey: $0) == nil }) {
                micLanguage = sharedSourceLanguage
                systemLanguage = sharedSourceLanguage
                micTargetLanguage = sharedTargetLanguage
                systemTargetLanguage = sharedTargetLanguage
            }
            defaults.set(liveLanguageScope.rawValue, forKey: K.liveLanguageScope)
        }
    }
    var sharedSourceLanguage: LanguageSelection { didSet { defaults.set(sharedSourceLanguage.rawValue, forKey: K.sharedSourceLanguage) } }
    var sharedTargetLanguage: LanguageSelection { didSet { defaults.set(sharedTargetLanguage.rawValue, forKey: K.sharedTargetLanguage) } }
    var micLanguage: LanguageSelection { didSet { defaults.set(micLanguage.rawValue, forKey: K.micLanguage) } }
    var systemLanguage: LanguageSelection { didSet { defaults.set(systemLanguage.rawValue, forKey: K.systemLanguage) } }
    var micTargetLanguage: LanguageSelection { didSet { defaults.set(micTargetLanguage.rawValue, forKey: K.micTargetLanguage) } }
    var systemTargetLanguage: LanguageSelection { didSet { defaults.set(systemTargetLanguage.rawValue, forKey: K.systemTargetLanguage) } }
    var quickSourceLanguage: LanguageSelection { didSet { defaults.set(quickSourceLanguage.rawValue, forKey: K.quickSourceLanguage) } }
    var quickTargetLanguage: LanguageSelection { didSet { defaults.set(quickTargetLanguage.rawValue, forKey: K.quickTargetLanguage) } }
    var micSpeakerName: String { didSet { defaults.set(micSpeakerName, forKey: K.micSpeakerName) } }
    var systemSpeakerName: String { didSet { defaults.set(systemSpeakerName, forKey: K.systemSpeakerName) } }
    var routeMode: RouteMode { didSet { defaults.set(routeMode.rawValue, forKey: K.routeMode) } }
    var displayMode: DisplayMode { didSet { defaults.set(displayMode.rawValue, forKey: K.displayMode) } }
    /// When true, uses `CATapMuteBehavior.mutedWhenTapped` so system audio is captured without playing out loud.
    var muteSystemOutputWhileRunning: Bool { didSet { defaults.set(muteSystemOutputWhileRunning, forKey: K.muteSystemOutputWhileRunning) } }
    /// 0...1 — how aggressively mic is gated while system audio plays through speakers.
    var echoSuppression: Double { didSet { defaults.set(echoSuppression, forKey: K.echoSuppression) } }
    /// Enable high-pass noise filter + gentle speech automatic gain control before ASR.
    var autoGainControl: Bool { didSet { defaults.set(autoGainControl, forKey: K.autoGainControl) } }
    var automaticallyDetectSpeakers: Bool {
        didSet { defaults.set(automaticallyDetectSpeakers, forKey: K.automaticallyDetectSpeakers) }
    }
    var overlapTranslationEnabled: Bool {
        didSet { defaults.set(overlapTranslationEnabled, forKey: K.overlapTranslationEnabled) }
    }
    /// Optional explicit mic device UID; nil = system default input.
    var micDeviceUID: String? { didSet { defaults.set(micDeviceUID, forKey: K.micDeviceUID) } }
    var systemAudioAppBundleID: String? { didSet { defaults.set(systemAudioAppBundleID, forKey: K.systemAudioAppBundleID) } }

    // Translation
    var translationEngine: TranslationEngine {
        didSet {
            if translationEngine.isCloud {
                defaults.set(translationEngine.rawValue, forKey: K.lastCloudTranslationEngine)
            } else if oldValue.isCloud {
                defaults.set(oldValue.rawValue, forKey: K.lastCloudTranslationEngine)
            }
            defaults.set(translationEngine.rawValue, forKey: K.translationEngine)
        }
    }

    var translationEngineChoice: TranslationEngineChoice {
        get { translationEngine.isCloud ? .customAI : .apple }
        set {
            guard newValue != translationEngineChoice else { return }
            switch newValue {
            case .apple:
                translationEngine = .apple
            case .customAI:
                translationEngine = preferredCloudTranslationEngine
            }
        }
    }

    var preferredCloudTranslationEngine: TranslationEngine {
        if translationEngine.isCloud { return translationEngine }
        let last = defaults.string(forKey: K.lastCloudTranslationEngine).flatMap(TranslationEngine.init(rawValue:))
        return last.flatMap { $0.isCloud ? $0 : nil } ?? .custom
    }

    var pendingCloudTranslationEngine: TranslationEngine? {
        cloudSetup?.target == .realtime ? cloudSetup?.engine : nil
    }

    var quickCloudConfigurationEngine: TranslationEngine? {
        cloudSetup?.target == .quickTranslation ? cloudSetup?.engine : nil
    }

    var cloudConfigurationEngine: TranslationEngine? { cloudSetup?.engine }

    var apiKeyRevision: Int { apiKeyRevisions.values.reduce(0, &+) }

    func apiKeyRevision(for engine: TranslationEngine) -> Int { apiKeyRevisions[engine, default: 0] }

    func noteAPIKeyChange(for engine: TranslationEngine) { apiKeyRevisions[engine, default: 0] &+= 1 }

    func chooseTranslationEngine(
        _ choice: TranslationEngineChoice,
        keyProvider: (TranslationEngine, String) -> String? = KeychainStore.apiKey(for:baseURL:)
    ) -> Bool {
        if choice == .apple {
            cancelCloudSetup()
            translationEngineChoice = .apple
            return true
        }

        let engine = pendingCloudTranslationEngine ?? preferredCloudTranslationEngine
        cloudSetup = CloudSetup(engine: engine, target: .realtime)
        if completeCloudSetupIfReady(keyProvider: keyProvider) { return true }
        cloudSetupRequest += 1
        return false
    }

    func completeCloudSetupIfReady(
        keyProvider: (TranslationEngine, String) -> String? = KeychainStore.apiKey(for:baseURL:)
    ) -> Bool {
        guard let engine = pendingCloudTranslationEngine else { return false }
        let config = cloudConfig(for: engine)
        guard config.isReady(for: engine, apiKey: keyProvider(engine, config.baseURL)) else { return false }
        cancelCloudSetup()
        if translationEngine != engine { translationEngine = engine }
        return true
    }

    func cancelCloudSetup() {
        cloudSetup = nil
    }

    /// When a cloud engine is selected: show Apple translation instantly, then replace with the cloud result.
    var hybridTranslation: Bool { didSet { defaults.set(hybridTranslation, forKey: K.hybridTranslation) } }
    /// Enable clause-by-clause incremental translation + streaming cloud output during speech.
    var simultaneousMode: Bool { didSet { defaults.set(simultaneousMode, forKey: K.simultaneousMode) } }
    /// When Apple local translation pack is unavailable, allow rate-limited cloud live preview during speech.
    var cloudLivePreview: Bool { didSet { defaults.set(cloudLivePreview, forKey: K.cloudLivePreview) } }
    var prefetchCloudFinal: Bool { didSet { defaults.set(prefetchCloudFinal, forKey: K.prefetchCloudFinal) } }
    /// When using DeepSeek flagship (`deepseek-v4-pro`), use `deepseek-flash` for faster volatile previews.
    var fastPreviewModel: Bool { didSet { defaults.set(fastPreviewModel, forKey: K.fastPreviewModel) } }
    /// Optional user-provided domain context / terminology hints injected into LLM translation prompts.
    var translationGlossary: String { didSet { defaults.set(translationGlossary, forKey: K.translationGlossary) } }
    var cloudConfigs: [TranslationEngine: CloudEngineConfig] {
        didSet {
            let dict = Dictionary(uniqueKeysWithValues: cloudConfigs.map { ($0.key.rawValue, $0.value) })
            if let data = try? JSONEncoder().encode(dict) { defaults.set(data, forKey: K.cloudConfigs) }
        }
    }

    // Overlay appearance & behavior
    var overlayFontSize: Double { didSet { defaults.set(overlayFontSize, forKey: K.overlayFontSize) } }
    var overlayOpacity: Double { didSet { defaults.set(overlayOpacity, forKey: K.overlayOpacity) } }
    var subtitleTextColorRGB: Int? { didSet { defaults.set(subtitleTextColorRGB, forKey: K.subtitleTextColorRGB) } }
    var showOriginalText: Bool { didSet { defaults.set(showOriginalText, forKey: K.showOriginalText) } }
    var subtitleTheme: SubtitleTheme { didSet { defaults.set(subtitleTheme.rawValue, forKey: K.subtitleTheme) } }
    var subtitleFontStyle: SubtitleFontStyle { didSet { defaults.set(subtitleFontStyle.rawValue, forKey: K.subtitleFontStyle) } }
    var subtitleAlignment: SubtitleAlignment { didSet { defaults.set(subtitleAlignment.rawValue, forKey: K.subtitleAlignment) } }
    var subtitleTextOrder: SubtitleTextOrder { didSet { defaults.set(subtitleTextOrder.rawValue, forKey: K.subtitleTextOrder) } }
    var micSpeakerColor: SpeakerColorPreset { didSet { defaults.set(micSpeakerColor.rawValue, forKey: K.micSpeakerColor) } }
    var systemSpeakerColor: SpeakerColorPreset { didSet { defaults.set(systemSpeakerColor.rawValue, forKey: K.systemSpeakerColor) } }
    var subtitleMaxVisible: Int { didSet { defaults.set(subtitleMaxVisible, forKey: K.subtitleMaxVisible) } }
    var subtitleAutoHideSeconds: Double { didSet { defaults.set(subtitleAutoHideSeconds, forKey: K.subtitleAutoHideSeconds) } }
    var subtitlePinned: Bool { didSet { defaults.set(subtitlePinned, forKey: K.subtitlePinned) } }
    var danmakuSpeed: Double { didSet { defaults.set(danmakuSpeed, forKey: K.danmakuSpeed) } }   // points / second
    var danmakuLanes: Int { didSet { defaults.set(danmakuLanes, forKey: K.danmakuLanes) } }
    /// Saved overlay frame (subtitle bar) in screen coordinates, as NSStringFromRect.
    var overlayFrame: String? { didSet { defaults.set(overlayFrame, forKey: K.overlayFrame) } }
    /// Display ID (CGDirectDisplayID) to show overlay on; nil = main screen.
    var overlayScreenID: UInt32? { didSet { defaults.set(overlayScreenID.map { Int($0) }, forKey: K.overlayScreenID) } }

    // Transcript
    var saveTranscripts: Bool { didSet { defaults.set(saveTranscripts, forKey: K.saveTranscripts) } }
    var quickTranslationStartMode: QuickTranslationStartMode {
        didSet { defaults.set(quickTranslationStartMode.rawValue, forKey: K.quickTranslationStartMode) }
    }
    var searchFolders: Set<SearchFolder> {
        didSet { defaults.set(searchFolders.map(\.rawValue).sorted(), forKey: K.searchFolders) }
    }
    var excludedSearchFolders: [URL] {
        SearchFolder.allCases.filter { !searchFolders.contains($0) }.map(\.url)
    }
    func chooseFullDiskAccess(openSettings: () -> Bool = { Permissions.openPrivacySettings(.fullDiskAccess) }) -> Bool {
        guard openSettings() else { return false }
        searchFolders = Set(SearchFolder.allCases)
        return true
    }

    var quickTranslationAutoImport: Bool {
        didSet { defaults.set(quickTranslationAutoImport, forKey: K.quickTranslationAutoImport) }
    }

    var showQuickTranslationIcon: Bool {
        didSet { defaults.set(showQuickTranslationIcon, forKey: K.showQuickTranslationIcon) }
    }
    var quickPanelAppearance: QuickPanelAppearance {
        didSet {
            guard oldValue != quickPanelAppearance else { return }
            if quickPanelAppearance == QuickPanelAppearance() {
                defaults.removeObject(forKey: K.quickPanelAppearance)
            } else if let data = try? JSONEncoder().encode(quickPanelAppearance) {
                defaults.set(data, forKey: K.quickPanelAppearance)
            }
        }
    }
    private(set) var quickTranslationEngine: TranslationEngine {
        didSet {
            if quickTranslationEngine.isCloud {
                defaults.set(quickTranslationEngine.rawValue, forKey: K.lastQuickCloudTranslationEngine)
            } else if oldValue.isCloud {
                defaults.set(oldValue.rawValue, forKey: K.lastQuickCloudTranslationEngine)
            }
            defaults.set(quickTranslationEngine.rawValue, forKey: K.quickTranslationEngine)
        }
    }

    var quickTranslationEngineChoice: TranslationEngineChoice {
        quickTranslationEngine.isCloud ? .customAI : .apple
    }

    func chooseQuickTranslationEngine(
        _ choice: TranslationEngineChoice,
        keyProvider: (TranslationEngine, String) -> String? = KeychainStore.apiKey(for:baseURL:)
    ) -> Bool {
        if choice == .apple {
            if quickCloudConfigurationEngine != nil { cancelCloudSetup() }
            if quickTranslationEngine != .apple { quickTranslationEngine = .apple }
            return true
        }

        let engine = quickCloudConfigurationEngine ?? preferredQuickCloudTranslationEngine
        let config = cloudConfig(for: engine)
        if config.isReady(for: engine, apiKey: keyProvider(engine, config.baseURL)) {
            if quickTranslationEngine != engine { quickTranslationEngine = engine }
            return true
        }
        openQuickTranslationCloudSetup()
        return false
    }

    func openQuickTranslationCloudSetup() {
        let engine = quickCloudConfigurationEngine ?? preferredQuickCloudTranslationEngine
        cloudSetup = CloudSetup(engine: engine, target: .quickTranslation)
        cloudSetupRequest += 1
    }

    func completeQuickCloudSetupIfReady(
        keyProvider: (TranslationEngine, String) -> String? = KeychainStore.apiKey(for:baseURL:)
    ) -> Bool {
        guard let engine = quickCloudConfigurationEngine else { return false }
        let config = cloudConfig(for: engine)
        guard config.isReady(for: engine, apiKey: keyProvider(engine, config.baseURL)) else { return false }
        if quickTranslationEngine != engine { quickTranslationEngine = engine }
        return true
    }

    private var preferredQuickCloudTranslationEngine: TranslationEngine {
        if quickTranslationEngine.isCloud { return quickTranslationEngine }
        if let stored = defaults.string(forKey: K.lastQuickCloudTranslationEngine),
           let last = TranslationEngine(rawValue: stored), last.isCloud, !last.usesLiveAudio { return last }
        let engine = preferredCloudTranslationEngine
        return engine.usesLiveAudio ? .custom : engine
    }

    // MARK: Helpers

    func speakerName(for source: AudioSource) -> String {
        let name = source == .microphone ? micSpeakerName : systemSpeakerName
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? source.defaultSpeakerName : trimmed
    }

    func languageSelection(for source: AudioSource) -> LanguageSelection {
        if liveLanguageScope == .shared { return sharedSourceLanguage }
        return source == .microphone ? micLanguage : systemLanguage
    }

    func targetLanguageSelection(for source: AudioSource) -> LanguageSelection {
        if liveLanguageScope == .shared { return sharedTargetLanguage }
        return source == .microphone ? micTargetLanguage : systemTargetLanguage
    }

    func targetLanguage(for source: AudioSource, recognizedAs language: SpeechLanguage) -> SpeechLanguage {
        targetLanguageSelection(for: source).concrete ?? languageSelection(for: source).counterpart(for: language)
    }

    func setLanguageSelection(_ language: LanguageSelection, for source: AudioSource) {
        if liveLanguageScope == .shared {
            sharedSourceLanguage = language
        } else if source == .microphone {
            micLanguage = language
        } else {
            systemLanguage = language
        }
    }

    func resetSourceLanguageSelections() {
        if liveLanguageScope == .shared {
            sharedSourceLanguage = .auto
        } else {
            micLanguage = .auto
            systemLanguage = .auto
        }
    }

    func speakerColor(for source: AudioSource) -> SpeakerColorPreset {
        source == .microphone ? micSpeakerColor : systemSpeakerColor
    }

    func isEnabled(_ source: AudioSource) -> Bool {
        source == .microphone ? micEnabled : systemEnabled
    }

    func cloudConfig(for engine: TranslationEngine) -> CloudEngineConfig {
        var config = cloudConfigs[engine] ?? CloudEngineConfig(baseURL: engine.defaultBaseURL, model: engine.defaultModel)
        if engine == .openAI || engine.usesLiveAudio { config.baseURL = engine.defaultBaseURL }
        return config
    }

    func applyCloudAddress(_ input: String) throws {
        let address = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let currentAddress = cloudConfig(for: cloudConfigurationEngine ?? translationEngine).baseURL
        guard address != currentAddress else { return }

        let engine: TranslationEngine
        if address == TranslationEngine.doubao.defaultBaseURL {
            guard quickCloudConfigurationEngine == nil else {
                throw TranslatorError.badResponse(L10n.tr("Echo快译需要支持文本翻译的接口。"))
            }
            engine = .doubao
        } else {
            let endpoint = try CloudTranslator.endpointURL(baseURL: address, path: "chat/completions")
            if let currentEndpoint = try? CloudTranslator.endpointURL(baseURL: currentAddress, path: "chat/completions"),
               currentEndpoint == endpoint {
                return
            }
            engine = Self.cloudEngine(for: endpoint)
        }

        var config = cloudConfig(for: engine)
        config.baseURL = engine == .openAI || engine.usesLiveAudio ? engine.defaultBaseURL : address
        cloudConfigs[engine] = config
        if var setup = cloudSetup {
            setup.engine = engine
            cloudSetup = setup
            if setup.target == .realtime {
                defaults.set(engine.rawValue, forKey: K.lastCloudTranslationEngine)
            }
        } else {
            translationEngine = engine
        }
    }

    private static func cloudEngine(for endpoint: URL) -> TranslationEngine {
        guard endpoint.scheme?.lowercased() == "https", (endpoint.port ?? 443) == 443 else { return .custom }
        switch endpoint.host?.lowercased() {
        case "api.openai.com" where endpoint.path(percentEncoded: true) == "/v1/chat/completions": return .openAI
        case "api.deepseek.com": return .deepseek
        case "api.moonshot.cn", "api.moonshot.ai": return .kimi
        default: return .custom
        }
    }

    var sessionTranslationEngine: TranslationEngine?

    var needsRestartForTranslationEngine: Bool {
        guard let sessionTranslationEngine else { return false }
        return sessionTranslationEngine.usesLiveAudio != translationEngine.usesLiveAudio
    }

    /// Swap the two audio sources' translation directions.
    func swapLanguages() {
        guard liveLanguageScope == .bySource else { return }
        let source = micLanguage
        let target = micTargetLanguage
        micLanguage = systemLanguage
        micTargetLanguage = systemTargetLanguage
        systemLanguage = source
        systemTargetLanguage = target
    }

    // MARK: Init

    init(defaults d: UserDefaults = .standard, plugins: [QuickActionPlugin]? = nil,
         pluginDirectory: URL = ExternalPlugin.directory) {
        func savedNumber(_ key: String, in range: ClosedRange<Double>, fallback: Double) -> Double {
            guard let value = d.object(forKey: key) as? Double, value.isFinite else { return fallback }
            return min(range.upperBound, max(range.lowerBound, value))
        }

        defaults = d
        quickPhrasebook = QuickPhrasebook(defaults: d)
        quickActionPlugins = QuickActionPlugins(defaults: d, installed: plugins, directory: pluginDirectory)
        micEnabled = d.object(forKey: K.micEnabled) as? Bool ?? true
        systemEnabled = d.object(forKey: K.systemEnabled) as? Bool ?? true
        let savedMicSource = d.string(forKey: K.micLanguage).flatMap(LanguageSelection.init(rawValue:)) ?? .auto
        let savedSystemSource = d.string(forKey: K.systemLanguage).flatMap(LanguageSelection.init(rawValue:)) ?? .auto
        let savedMicTarget = d.string(forKey: K.micTargetLanguage).flatMap(LanguageSelection.init(rawValue:)) ?? .auto
        let savedSystemTarget = d.string(forKey: K.systemTargetLanguage).flatMap(LanguageSelection.init(rawValue:)) ?? .auto
        micLanguage = savedMicSource
        systemLanguage = savedSystemSource
        micTargetLanguage = savedMicTarget
        systemTargetLanguage = savedSystemTarget
        let sameSource = savedMicSource == savedSystemSource
        let sameTarget = savedMicTarget == savedSystemTarget
        let savedScope = d.string(forKey: K.liveLanguageScope).flatMap(LiveLanguageScope.init(rawValue:))
        let savedSharedSource = d.string(forKey: K.sharedSourceLanguage).flatMap(LanguageSelection.init(rawValue:))
        let savedSharedTarget = d.string(forKey: K.sharedTargetLanguage).flatMap(LanguageSelection.init(rawValue:))
        let initialScope: LiveLanguageScope = savedScope ?? (sameSource && sameTarget ? .shared : .bySource)
        let initialSharedSource = savedSharedSource ?? (sameSource ? savedMicSource : .auto)
        let initialSharedTarget = savedSharedTarget ?? (sameTarget ? savedMicTarget : .auto)
        liveLanguageScope = initialScope
        sharedSourceLanguage = initialSharedSource
        sharedTargetLanguage = initialSharedTarget
        if savedScope == nil { d.set(initialScope.rawValue, forKey: K.liveLanguageScope) }
        if savedSharedSource == nil { d.set(initialSharedSource.rawValue, forKey: K.sharedSourceLanguage) }
        if savedSharedTarget == nil { d.set(initialSharedTarget.rawValue, forKey: K.sharedTargetLanguage) }
        quickSourceLanguage = LanguageSelection(rawValue: d.string(forKey: K.quickSourceLanguage) ?? "") ?? .auto
        quickTargetLanguage = LanguageSelection(rawValue: d.string(forKey: K.quickTargetLanguage) ?? "") ?? .auto
        let savedMicName = d.string(forKey: K.micSpeakerName)
        micSpeakerName = (savedMicName == "发言者A" ? nil : savedMicName) ?? AudioSource.microphone.defaultSpeakerName
        let savedSystemName = d.string(forKey: K.systemSpeakerName)
        systemSpeakerName = (savedSystemName == "发言者B" ? nil : savedSystemName) ?? AudioSource.system.defaultSpeakerName
        routeMode = RouteMode(rawValue: d.string(forKey: K.routeMode) ?? "") ?? .auto
        displayMode = DisplayMode(rawValue: d.string(forKey: K.displayMode) ?? "") ?? .subtitleBar
        muteSystemOutputWhileRunning = d.object(forKey: K.muteSystemOutputWhileRunning) as? Bool ?? false
        echoSuppression = savedNumber(K.echoSuppression, in: 0...1, fallback: 0.6)
        autoGainControl = d.object(forKey: K.autoGainControl) as? Bool ?? true
        automaticallyDetectSpeakers = d.object(forKey: K.automaticallyDetectSpeakers) as? Bool ?? true
        overlapTranslationEnabled = d.object(forKey: K.overlapTranslationEnabled) as? Bool ?? true
        micDeviceUID = d.string(forKey: K.micDeviceUID)
        systemAudioAppBundleID = d.string(forKey: K.systemAudioAppBundleID)
        let savedRealtimeEngine = TranslationEngine(rawValue: d.string(forKey: K.translationEngine) ?? "") ?? .apple
        translationEngine = savedRealtimeEngine
        hybridTranslation = d.object(forKey: K.hybridTranslation) as? Bool ?? true
        simultaneousMode = d.object(forKey: K.simultaneousMode) as? Bool ?? true
        cloudLivePreview = d.object(forKey: K.cloudLivePreview) as? Bool ?? false
        prefetchCloudFinal = d.object(forKey: K.prefetchCloudFinal) as? Bool ?? false
        fastPreviewModel = d.object(forKey: K.fastPreviewModel) as? Bool ?? true
        translationGlossary = d.string(forKey: K.translationGlossary) ?? ""
        if let data = d.data(forKey: K.cloudConfigs),
           let dict = try? JSONDecoder().decode([String: CloudEngineConfig].self, from: data) {
            cloudConfigs = Dictionary(uniqueKeysWithValues: dict.compactMap { k, v in
                TranslationEngine(rawValue: k).map { ($0, v) }
            })
        } else {
            cloudConfigs = [:]
        }
        overlayFontSize = savedNumber(K.overlayFontSize, in: 16...42, fallback: SubtitleDefaults.fontSize)
        overlayOpacity = savedNumber(K.overlayOpacity, in: 0...1, fallback: SubtitleDefaults.backgroundOpacity)
        subtitleTextColorRGB = (d.object(forKey: K.subtitleTextColorRGB) as? Int).flatMap {
            (0...0xFFFFFF).contains($0) ? $0 : nil
        }
        showOriginalText = d.object(forKey: K.showOriginalText) as? Bool ?? true
        subtitleTheme = SubtitleTheme(rawValue: d.string(forKey: K.subtitleTheme) ?? "") ?? .darkGlass
        subtitleFontStyle = SubtitleFontStyle(rawValue: d.string(forKey: K.subtitleFontStyle) ?? "") ?? .standard
        subtitleAlignment = SubtitleAlignment(rawValue: d.string(forKey: K.subtitleAlignment) ?? "") ?? .leading
        subtitleTextOrder = SubtitleTextOrder(rawValue: d.string(forKey: K.subtitleTextOrder) ?? "") ?? .originalAbove
        micSpeakerColor = SpeakerColorPreset(rawValue: d.string(forKey: K.micSpeakerColor) ?? "") ?? .blue
        systemSpeakerColor = SpeakerColorPreset(rawValue: d.string(forKey: K.systemSpeakerColor) ?? "") ?? .amber
        subtitleMaxVisible = max(1, min(6, d.object(forKey: K.subtitleMaxVisible) as? Int ?? 3))
        subtitleAutoHideSeconds = savedNumber(K.subtitleAutoHideSeconds, in: 3...30, fallback: 6)
        subtitlePinned = d.object(forKey: K.subtitlePinned) as? Bool ?? false
        danmakuSpeed = savedNumber(K.danmakuSpeed, in: 60...320, fallback: 140)
        danmakuLanes = max(2, min(10, d.object(forKey: K.danmakuLanes) as? Int ?? 6))
        overlayFrame = d.string(forKey: K.overlayFrame)
        overlayScreenID = (d.object(forKey: K.overlayScreenID) as? Int).flatMap(UInt32.init(exactly:))
        saveTranscripts = d.object(forKey: K.saveTranscripts) as? Bool ?? false
        quickTranslationStartMode = d.string(forKey: K.quickTranslationStartMode)
            .flatMap(QuickTranslationStartMode.init(rawValue:)) ?? .translation
        searchFolders = Set((d.stringArray(forKey: K.searchFolders) ?? []).compactMap(SearchFolder.init(rawValue:)))
        quickTranslationAutoImport = d.object(forKey: K.quickTranslationAutoImport) == nil
            || d.bool(forKey: K.quickTranslationAutoImport)
        showQuickTranslationIcon = d.object(forKey: K.showQuickTranslationIcon) == nil
            || d.bool(forKey: K.showQuickTranslationIcon)
        quickPanelAppearance = QuickPanelAppearance.load(d.data(forKey: K.quickPanelAppearance))
        let savedQuickEngine = d.string(forKey: K.quickTranslationEngine).flatMap(TranslationEngine.init(rawValue:))
        let legacyQuickEngine = d.bool(forKey: K.quickTranslationLocalOnly) ? .apple : savedRealtimeEngine
        let initialQuickEngine = QuickTextTranslation.provider(for: savedQuickEngine ?? legacyQuickEngine)
        quickTranslationEngine = initialQuickEngine
        if savedQuickEngine != initialQuickEngine {
            d.set(initialQuickEngine.rawValue, forKey: K.quickTranslationEngine)
        }
    }

    private enum K {
        static let micEnabled = "micEnabled"
        static let systemEnabled = "systemEnabled"
        static let liveLanguageScope = "liveLanguageScope"
        static let sharedSourceLanguage = "sharedSourceLanguage"
        static let sharedTargetLanguage = "sharedTargetLanguage"
        static let micLanguage = "micLanguage"
        static let systemLanguage = "systemLanguage"
        static let micTargetLanguage = "micTargetLanguage"
        static let systemTargetLanguage = "systemTargetLanguage"
        static let quickSourceLanguage = "quickSourceLanguage"
        static let quickTargetLanguage = "quickTargetLanguage"
        static let micSpeakerName = "micSpeakerName"
        static let systemSpeakerName = "systemSpeakerName"
        static let routeMode = "routeMode"
        static let displayMode = "displayMode"
        static let muteSystemOutputWhileRunning = "muteSystemOutputWhileRunning"
        static let echoSuppression = "echoSuppression"
        static let autoGainControl = "autoGainControl"
        static let automaticallyDetectSpeakers = "automaticallyDetectSpeakers"
        static let overlapTranslationEnabled = "overlapTranslationEnabled"
        static let micDeviceUID = "micDeviceUID"
        static let systemAudioAppBundleID = "systemAudioAppBundleID"
        static let translationEngine = "translationEngine"
        static let lastCloudTranslationEngine = "lastCloudTranslationEngine"
        static let hybridTranslation = "hybridTranslation"
        static let simultaneousMode = "simultaneousMode"
        static let cloudLivePreview = "cloudLivePreview"
        static let prefetchCloudFinal = "prefetchCloudFinal"
        static let fastPreviewModel = "fastPreviewModel"
        static let translationGlossary = "translationGlossary"
        static let quickTranslationStartMode = "quickTranslationStartMode"
        static let searchFolders = "searchFolders"
        static let quickTranslationAutoImport = "quickTranslationAutoImport"
        static let showQuickTranslationIcon = "showQuickTranslationIcon"
        static let quickPanelAppearance = "quickPanelAppearance.v1"
        static let quickTranslationLocalOnly = "quickTranslationLocalOnly"
        static let quickTranslationEngine = "quickTranslationEngine"
        static let lastQuickCloudTranslationEngine = "lastQuickCloudTranslationEngine"
        static let cloudConfigs = "cloudConfigs"
        static let overlayFontSize = "overlayFontSize"
        static let overlayOpacity = "overlayOpacity"
        static let subtitleTextColorRGB = "subtitleTextColorRGB"
        static let showOriginalText = "showOriginalText"
        static let subtitleTheme = "subtitleTheme"
        static let subtitleFontStyle = "subtitleFontStyle"
        static let subtitleAlignment = "subtitleAlignment"
        static let subtitleTextOrder = "subtitleTextOrder"
        static let micSpeakerColor = "micSpeakerColor"
        static let systemSpeakerColor = "systemSpeakerColor"
        static let subtitleMaxVisible = "subtitleMaxVisible"
        static let subtitleAutoHideSeconds = "subtitleAutoHideSeconds"
        static let subtitlePinned = "subtitlePinned"
        static let danmakuSpeed = "danmakuSpeed"
        static let danmakuLanes = "danmakuLanes"
        static let overlayFrame = "overlayFrame"
        static let overlayScreenID = "overlayScreenID"
        static let saveTranscripts = "saveTranscripts"
    }
}
