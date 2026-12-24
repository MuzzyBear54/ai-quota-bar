import AppKit
import Carbon.HIToolbox
import Foundation
import QuotaCore

/// System-wide hot key via Carbon's RegisterEventHotKey. This works while
/// another application is active and does not require Accessibility access.
@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    var onPress: (() -> Void)?
    private(set) var isRegistered = false
    private(set) var lastError: String?

    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let signature: OSType = 0x41494251 // 'AIBQ'

    private init() {}

    @discardableResult
    func apply(_ shortcut: ShortcutSetting) -> Bool {
        unregister()
        guard shortcut.isValid else { return false }
        guard installHandlerIfNeeded() else {
            lastError = "Could not install the global hot-key handler."
            return false
        }
        var hotKeyID = EventHotKeyID(signature: signature, id: 1)
        let status = RegisterEventHotKey(
            UInt32(shortcut.keyCode),
            Self.carbonModifiers(shortcut.modifiers),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
        guard status == noErr else {
            lastError = "That shortcut is already in use (error \(status))."
            hotKeyRef = nil
            return false
        }
        hotKeyID.id = 1
        isRegistered = true
        lastError = nil
        return true
    }

    func unregister() {
        if let hotKeyRef {
            UnregisterEventHotKey(hotKeyRef)
        }
        hotKeyRef = nil
        isRegistered = false
    }

    /// Called by the Carbon callback on the main queue.
    fileprivate func fire() {
        onPress?()
    }

    private func installHandlerIfNeeded() -> Bool {
        guard handlerRef == nil else { return true }
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let callback: EventHandlerUPP = { _, event, _ in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if status == noErr {
                DispatchQueue.main.async {
                    Task { @MainActor in
                        GlobalHotKey.shared.fire()
                    }
                }
            }
            return noErr
        }
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventType,
            nil,
            &handlerRef
        )
        return status == noErr
    }

    private static func carbonModifiers(_ modifiers: Set<ShortcutModifier>) -> UInt32 {
        var result: UInt32 = 0
        if modifiers.contains(.command) { result |= UInt32(cmdKey) }
        if modifiers.contains(.option) { result |= UInt32(optionKey) }
        if modifiers.contains(.control) { result |= UInt32(controlKey) }
        if modifiers.contains(.shift) { result |= UInt32(shiftKey) }
        return result
    }
}

// MARK: - Shortcut recording

/// Converts AppKit key events into a persisted shortcut value.
enum ShortcutTranslator {
    static func setting(from event: NSEvent) -> ShortcutSetting? {
        // Require at least one modifier so ordinary typing is never captured.
        var modifiers: Set<ShortcutModifier> = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        guard !modifiers.isEmpty else { return nil }
        let label = keyLabel(for: event)
        guard !label.isEmpty else { return nil }
        return ShortcutSetting(
            enabled: true,
            keyCode: event.keyCode,
            keyLabel: label,
            modifiers: modifiers
        )
    }

    static func keyLabel(for event: NSEvent) -> String {
        switch event.keyCode {
        case 36: return "Return"
        case 48: return "Tab"
        case 49: return "Space"
        case 51: return "Delete"
        case 53: return "Esc"
        case 123: return "←"
        case 124: return "→"
        case 125: return "↓"
        case 126: return "↑"
        default:
            let characters = event.charactersIgnoringModifiers?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !characters.isEmpty else { return "" }
            return String(characters.prefix(1)).uppercased()
        }
    }
}
