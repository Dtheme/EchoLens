import AppKit
import Carbon
import os

struct QuickTranslationShortcut: Codable, Equatable, Sendable {
    static let standard = Self(keyCode: UInt32(kVK_Space), modifiers: UInt32(optionKey))
    private static let supportedModifiers = UInt32(controlKey | optionKey | shiftKey | cmdKey)
    private static let legacyEditingKeys: Set<String> = ["A", "C", "Q", "V", "W", "X", "Z"]
    private static let additionalCommandKeys: Set<String> = ["F", "G", "H", "M", "N", "O", "P", "S", "T"]
    private static let modifierKeys: Set<Int> = [
        kVK_Command, kVK_RightCommand, kVK_Shift, kVK_RightShift, kVK_Option, kVK_RightOption,
        kVK_Control, kVK_RightControl, kVK_CapsLock, kVK_Function
    ]

    let keyCode: UInt32
    let modifiers: UInt32

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    init(event: NSEvent) {
        var modifiers: UInt32 = 0
        if event.modifierFlags.contains(.control) { modifiers |= UInt32(controlKey) }
        if event.modifierFlags.contains(.option) { modifiers |= UInt32(optionKey) }
        if event.modifierFlags.contains(.shift) { modifiers |= UInt32(shiftKey) }
        if event.modifierFlags.contains(.command) { modifiers |= UInt32(cmdKey) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: modifiers)
    }

    @MainActor var validationIssue: String? {
        guard modifiers != 0 else {
            return L10n.tr("请同时按下一个修饰键和一个普通键。")
        }
        guard modifiers & ~Self.supportedModifiers == 0, keyCode <= 0x7F,
              !Self.modifierKeys.contains(Int(keyCode)), let keyTitle else {
            return L10n.tr("无法使用这个按键，请换一个组合。")
        }
        if modifiers == UInt32(shiftKey), !Self.functionKeys.contains(Int(keyCode)) {
            return L10n.tr("单独使用 Shift 时，请搭配 F1 到 F20。")
        }
        if modifiers == UInt32(cmdKey), Self.legacyEditingKeys.contains(keyTitle) {
            return L10n.tr("此组合用于常见的应用操作，请换一个组合。")
        }
        return nil
    }

    @MainActor var recordingValidationIssue: String? {
        if let validationIssue { return validationIssue }
        guard modifiers.nonzeroBitCount <= 2 else {
            return L10n.tr("快捷键最多使用三键，请搭配一个或两个修饰键。")
        }
        if modifiers == UInt32(cmdKey), let keyTitle, Self.additionalCommandKeys.contains(keyTitle) {
            return L10n.tr("此组合用于常见的应用操作，请换一个组合。")
        }
        return nil
    }

    var modifierSymbols: String {
        let labels: [(Int, String)] = [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
        return labels.compactMap { modifiers & UInt32($0.0) == 0 ? nil : $0.1 }.joined()
    }

    @MainActor var display: String {
        let prefix = modifierSymbols
        let title = keyTitle ?? L10n.tr("键位 %@", String(keyCode))
        return prefix.isEmpty ? title : "\(prefix) \(title)"
    }

    @MainActor var compactDisplay: String { modifierSymbols + (keyTitle ?? L10n.tr("键位 %@", String(keyCode))) }

    @MainActor var keyCapLabels: [String] { modifierSymbols.map(String.init) + [keyTitle ?? L10n.tr("键位 %@", String(keyCode))] }

    private struct ReservedHotKey: Hashable, Sendable {
        let keyCode: UInt32
        let modifiers: UInt32
    }

    private struct HotKeyCache: Sendable {
        var keys: Set<ReservedHotKey> = []
        var expiresAt: ContinuousClock.Instant?
    }

    private static let reservedHotKeyCache = OSAllocatedUnfairLock(initialState: HotKeyCache())

    var isReservedBySystem: Bool {
        let now = ContinuousClock.now
        if let cached = Self.reservedHotKeyCache.withLock({ cache -> Set<ReservedHotKey>? in
            guard let expiresAt = cache.expiresAt, now < expiresAt else { return nil }
            return cache.keys
        }) {
            return cached.contains(ReservedHotKey(keyCode: keyCode, modifiers: modifiers))
        }
        let keys = Thread.isMainThread
            ? Self.readSystemHotKeys()
            : DispatchQueue.main.sync { Self.readSystemHotKeys() }
        Self.reservedHotKeyCache.withLock { cache in
            cache.keys = keys
            cache.expiresAt = ContinuousClock.now.advanced(by: .seconds(2))
        }
        return keys.contains(ReservedHotKey(keyCode: keyCode, modifiers: modifiers))
    }

    private static func readSystemHotKeys() -> Set<ReservedHotKey> {
        var shortcuts: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&shortcuts) == noErr,
              let entries = shortcuts?.takeRetainedValue() as? [[String: Any]] else { return [] }
        var keys = Set<ReservedHotKey>()
        for entry in entries {
            guard entry[kHISymbolicHotKeyEnabled] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode] as? UInt32,
                  let flags = entry[kHISymbolicHotKeyModifiers] as? UInt32 else { continue }
            keys.insert(ReservedHotKey(keyCode: code, modifiers: flags & supportedModifiers))
        }
        return keys
    }

    @MainActor private var keyTitle: String? {
        guard let virtualKey = UInt16(exactly: keyCode) else { return nil }
        if let specialKey = Self.specialKeys[Int(virtualKey)] { return specialKey }
        if let index = Self.functionKeys.firstIndex(of: Int(virtualKey)) { return "F\(index + 1)" }

        guard let inputSource = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(inputSource, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let layoutData = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var count = 0
        var characters = [UniChar](repeating: 0, count: 8)
        let status = UCKeyTranslate(layout, virtualKey, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeyState,
                                    characters.count, &count, &characters)
        guard status == noErr, count > 0 else { return nil }
        let title = String(decoding: characters.prefix(count), as: UTF16.self)
        guard title.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return title.uppercased()
    }

    private static let functionKeys = [
        kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
        kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Space: L10n.tr("空格"), kVK_Return: L10n.tr("回车"), kVK_Tab: "Tab", kVK_Escape: "Esc",
        kVK_Delete: L10n.tr("退格"), kVK_ForwardDelete: "Delete", kVK_Home: "Home", kVK_End: "End",
        kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_ANSI_KeypadEnter: L10n.tr("数字键盘回车"), kVK_ANSI_KeypadClear: L10n.tr("数字键盘清除")
    ]
}
