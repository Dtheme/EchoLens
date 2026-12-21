import AppKit
import Carbon
import Observation

/// Global shortcuts via Carbon, without Accessibility permission.
@MainActor
@Observable
final class HotkeyManager {
    static let shared = HotkeyManager()

    enum Action: UInt32, CaseIterable, Identifiable, Sendable {
        case startStopTranslation = 1
        case adjustSubtitleLayout = 2
        case cycleDisplayMode = 3
        case toggleSubtitleHistory = 4
        case quickTranslation = 5
        case regionQuickTranslation = 6
        case documentTranslation = 7
        case translationHistory = 8

        var id: Self { self }

        var title: String {
            switch self {
            case .startStopTranslation: L10n.tr("开始 / 停止翻译")
            case .adjustSubtitleLayout: L10n.tr("调整字幕条布局")
            case .cycleDisplayMode: L10n.tr("切换显示模式")
            case .toggleSubtitleHistory: L10n.tr("字幕历史回看")
            case .quickTranslation: L10n.tr("Echo 快译")
            case .regionQuickTranslation: L10n.tr("截屏翻译")
            case .documentTranslation: L10n.tr("文档翻译")
            case .translationHistory: L10n.tr("翻译记录")
            }
        }

        var detail: String {
            switch self {
            case .startStopTranslation: L10n.tr("快速切换实时识别与翻译")
            case .adjustSubtitleLayout: L10n.tr("调整字幕条的位置、宽度或高度")
            case .cycleDisplayMode: L10n.tr("在字幕条、弹幕与关闭之间切换")
            case .toggleSubtitleHistory: L10n.tr("打开或退出字幕条里的历史列表")
            case .quickTranslation: L10n.tr("在其他应用中唤出 Echo 快译")
            case .regionQuickTranslation: L10n.tr("框选或单击任意窗口画面并就地识别翻译")
            case .documentTranslation: L10n.tr("打开文档与字幕翻译工作台")
            case .translationHistory: L10n.tr("打开历史会话与字幕归档记录")
            }
        }

        var defaultShortcut: QuickTranslationShortcut {
            let keyCode: Int
            switch self {
            case .startStopTranslation: keyCode = kVK_ANSI_T
            case .adjustSubtitleLayout: keyCode = kVK_ANSI_L
            case .cycleDisplayMode:
                return QuickTranslationShortcut(keyCode: UInt32(kVK_ANSI_D), modifiers: UInt32(controlKey | shiftKey))
            case .toggleSubtitleHistory: keyCode = kVK_ANSI_P
            case .quickTranslation: return .standard
            case .regionQuickTranslation:
                return QuickTranslationShortcut(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(cmdKey | shiftKey))
            case .documentTranslation:
                return QuickTranslationShortcut(keyCode: UInt32(kVK_ANSI_F), modifiers: UInt32(controlKey | shiftKey))
            case .translationHistory:
                return QuickTranslationShortcut(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(controlKey | shiftKey))
            }
            return QuickTranslationShortcut(keyCode: UInt32(keyCode), modifiers: UInt32(optionKey | cmdKey))
        }

        fileprivate var preferenceKey: String {
            self == .quickTranslation ? "quickTranslationShortcut" : "globalShortcut.\(rawValue)"
        }
    }

    private struct Registration {
        let id: UInt32
        let ref: EventHotKeyRef
        let shortcut: QuickTranslationShortcut
    }

    private struct Recording {
        let id: UUID
        let isFocused: @MainActor () -> Bool
        let record: @MainActor (QuickTranslationShortcut) -> Void
    }

    private nonisolated static let signature: OSType = 0x4543_484F // 'ECHO'
    private static let shortcutEnabledKey = "quickTranslationShortcutEnabled"

    private let defaults: UserDefaults
    private let activatesHotKeys: Bool
    private var configuredShortcuts: [Action: QuickTranslationShortcut] = [:]
    private var registrations: [Action: Registration] = [:]
    private var registrationIssues: [Action: String] = [:]
    private(set) var quickTranslationEnabled: Bool

    @ObservationIgnored var onQuickTranslation: (@MainActor () -> Void)?
    @ObservationIgnored var onRegionQuickTranslation: (@MainActor () -> Void)?
    @ObservationIgnored var onDocumentTranslation: (@MainActor () -> Void)?
    @ObservationIgnored var onTranslationHistory: (@MainActor () -> Void)?
    @ObservationIgnored private var recording: Recording?
    @ObservationIgnored private var pressedIDs: Set<UInt32> = []
    @ObservationIgnored private var lastRegistrationID: UInt32 = 0
    @ObservationIgnored private var eventHandler: EventHandlerRef?

    init(defaults: UserDefaults = .standard, activatesHotKeys: Bool = true) {
        self.defaults = defaults
        self.activatesHotKeys = activatesHotKeys
        quickTranslationEnabled = defaults.object(forKey: Self.shortcutEnabledKey) == nil ||
            defaults.bool(forKey: Self.shortcutEnabledKey)
        for action in Action.allCases {
            guard let data = defaults.data(forKey: action.preferenceKey),
                  let shortcut = try? JSONDecoder().decode(QuickTranslationShortcut.self, from: data) else { continue }
            configuredShortcuts[action] = shortcut
        }
    }

    func shortcut(for action: Action) -> QuickTranslationShortcut {
        configuredShortcuts[action] ?? action.defaultShortcut
    }

    func activeShortcut(for action: Action) -> QuickTranslationShortcut? {
        guard let registration = registrations[action] else { return nil }
        return registration.shortcut
    }
    func registrationIssue(for action: Action) -> String? { registrationIssues[action] }

    var activeQuickTranslationShortcut: QuickTranslationShortcut? { activeShortcut(for: .quickTranslation) }

    func registerDefaults() {
        for action in Action.allCases where isEnabled(action) {
            let shortcut = shortcut(for: action)
            registrationIssues[action] = validationIssue(for: action, shortcut: shortcut) ?? activate(shortcut, for: action)
        }
    }

    func validationIssue(for action: Action, shortcut: QuickTranslationShortcut) -> String? {
        if let issue = shortcut.validationIssue { return issue }
        if let conflict = Action.allCases.first(where: { $0 != action && self.shortcut(for: $0) == shortcut }) {
            return L10n.tr("此组合已用于「%@」。", conflict.title)
        }
        if shortcut.isReservedBySystem { return L10n.tr("此组合已被 macOS 系统快捷键使用。") }
        return nil
    }

    func changeShortcut(for action: Action, to shortcut: QuickTranslationShortcut) -> String? {
        if let issue = shortcut.recordingValidationIssue ?? validationIssue(for: action, shortcut: shortcut) { return issue }
        return apply(shortcut, for: action)
    }

    func restoreDefaultShortcut(for action: Action) -> String? {
        let shortcut = action.defaultShortcut
        if let issue = validationIssue(for: action, shortcut: shortcut) { return issue }
        return apply(shortcut, for: action)
    }

    func setQuickTranslationEnabled(_ enabled: Bool) -> String? {
        if enabled {
            let shortcut = shortcut(for: .quickTranslation)
            if let issue = validationIssue(for: .quickTranslation, shortcut: shortcut) ?? activate(shortcut, for: .quickTranslation) {
                return issue
            }
        } else if let active = registrations[.quickTranslation] {
            guard UnregisterEventHotKey(active.ref) == noErr else { return L10n.tr("暂时无法关闭快捷键，请重试。") }
            registrations[.quickTranslation] = nil
            pressedIDs.remove(active.id)
        }
        quickTranslationEnabled = enabled
        registrationIssues[.quickTranslation] = nil
        defaults.set(enabled, forKey: Self.shortcutEnabledKey)
        return nil
    }

    func beginShortcutRecording(
        when isFocused: @escaping @MainActor () -> Bool,
        record: @escaping @MainActor (QuickTranslationShortcut) -> Void
    ) -> UUID {
        let id = UUID()
        recording = Recording(id: id, isFocused: isFocused, record: record)
        return id
    }

    func endShortcutRecording(_ id: UUID) {
        if recording?.id == id { recording = nil }
    }

    private func isEnabled(_ action: Action) -> Bool { action != .quickTranslation || quickTranslationEnabled }

    private func apply(_ shortcut: QuickTranslationShortcut, for action: Action) -> String? {
        guard let data = try? JSONEncoder().encode(shortcut) else { return L10n.tr("暂时无法保存快捷键，请重试。") }
        if isEnabled(action), let issue = activate(shortcut, for: action) { return issue }
        configuredShortcuts[action] = shortcut
        registrationIssues[action] = nil
        defaults.set(data, forKey: action.preferenceKey)
        return nil
    }

    private func activate(_ shortcut: QuickTranslationShortcut, for action: Action) -> String? {
        guard activatesHotKeys else { return nil }
        let previous = registrations[action]
        if let previous, previous.shortcut == shortcut { return nil }
        guard installHandlerIfNeeded() else { return L10n.tr("暂时无法启用全局快捷键。") }

        lastRegistrationID &+= 1
        let id = lastRegistrationID
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, hotKeyID,
                                         GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
        guard status == noErr, let ref else {
            return status == eventHotKeyExistsErr
                ? L10n.tr("此组合已被其他应用使用。")
                : L10n.tr("无法注册此组合，请换一个快捷键。")
        }
        if let previous {
            guard UnregisterEventHotKey(previous.ref) == noErr else {
                UnregisterEventHotKey(ref)
                return L10n.tr("暂时无法更换快捷键，请重试。")
            }
            pressedIDs.remove(previous.id)
        }
        registrations[action] = Registration(id: id, ref: ref, shortcut: shortcut)
        return nil
    }

    private func installHandlerIfNeeded() -> Bool {
        if eventHandler != nil { return true }
        var events = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let callback: EventHandlerUPP = { _, event, _ -> OSStatus in
            guard let event else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                           EventParamType(typeEventHotKeyID), nil,
                                           MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
            guard status == noErr, hotKeyID.signature == HotkeyManager.signature else {
                return OSStatus(eventNotHandledErr)
            }
            let id = hotKeyID.id
            let isPress = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            if Thread.isMainThread {
                MainActor.assumeIsolated { HotkeyManager.shared.handleHotKey(id: id, isPress: isPress) }
            } else {
                DispatchQueue.main.async { HotkeyManager.shared.handleHotKey(id: id, isPress: isPress) }
            }
            return noErr
        }
        let status = InstallEventHandler(GetApplicationEventTarget(), callback, events.count, &events, nil, &eventHandler)
        return status == noErr
    }

    private func handleHotKey(id: UInt32, isPress: Bool) {
        guard isPress else {
            pressedIDs.remove(id)
            return
        }
        guard let (action, registration) = registrations.first(where: { $0.value.id == id }),
              pressedIDs.insert(id).inserted else { return }
        if let recording, NSApp.isActive, recording.isFocused() {
            recording.record(registration.shortcut)
            return
        }

        switch action {
        case .startStopTranslation:
            SessionController.shared.toggle()
        case .adjustSubtitleLayout:
            OverlayController.shared.toggleLayoutEditing()
        case .cycleDisplayMode:
            let modes = DisplayMode.allCases
            guard let index = modes.firstIndex(of: AppState.shared.displayMode) else { return }
            AppState.shared.displayMode = modes[(index + 1) % modes.count]
        case .toggleSubtitleHistory:
            OverlayController.shared.toggleInteractive()
        case .quickTranslation:
            onQuickTranslation?()
        case .regionQuickTranslation:
            onRegionQuickTranslation?()
        case .documentTranslation:
            onDocumentTranslation?()
        case .translationHistory:
            onTranslationHistory?()
        }
    }
}
