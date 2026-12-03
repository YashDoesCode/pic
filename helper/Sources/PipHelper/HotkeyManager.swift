import Carbon
import Foundation
import PipCore

enum ToggleHotkeyPreset: String, CaseIterable, Sendable {
    case optionX = "Option+X"
    case optionP = "Option+P"
    case optionShiftX = "Option+Shift+X"

    var keyCode: UInt32 {
        switch self {
        case .optionX, .optionShiftX: return UInt32(kVK_ANSI_X)
        case .optionP: return UInt32(kVK_ANSI_P)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optionX, .optionP: return UInt32(optionKey)
        case .optionShiftX: return UInt32(optionKey | shiftKey)
        }
    }
}

@MainActor
final class HotkeyManager {
    private var toggleHotKeyRef: EventHotKeyRef?
    private var pipActiveHotKeyRefs: [EventHotKeyRef] = []
    private var eventHandlerRef: EventHandlerRef?
    private var currentPreset: ToggleHotkeyPreset = .optionX

    var onAction: ((HotkeyAction) -> Void)?

    private static weak var sharedInstance: HotkeyManager?

    init() {
        Self.sharedInstance = self
        installHandler()
    }

    private func installHandler() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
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
            guard status == noErr else { return noErr }
            let id = hotKeyID.id
            Task { @MainActor in
                HotkeyManager.sharedInstance?.handleHotKey(id: id)
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, &eventHandlerRef)
    }

    func registerToggleHotkey(_ preset: ToggleHotkeyPreset) {
        if let existing = toggleHotKeyRef {
            UnregisterEventHotKey(existing)
            toggleHotKeyRef = nil
        }
        currentPreset = preset
        let hkID = EventHotKeyID(signature: 0x50495048, id: 1) // 'PIPH'
        var ref: EventHotKeyRef?
        RegisterEventHotKey(preset.keyCode, preset.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        toggleHotKeyRef = ref
    }

    func setPiPActiveHotkeysEnabled(_ enabled: Bool) {
        for ref in pipActiveHotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        pipActiveHotKeyRefs.removeAll()

        guard enabled else { return }

        let mods = UInt32(controlKey | optionKey)
        let bindings: [(UInt32, UInt32)] = [
            (2, UInt32(kVK_LeftArrow)),
            (3, UInt32(kVK_RightArrow)),
            (4, UInt32(kVK_Space)),
        ]
        for (id, keyCode) in bindings {
            let hkID = EventHotKeyID(signature: 0x50495048, id: id)
            var ref: EventHotKeyRef?
            if RegisterEventHotKey(keyCode, mods, hkID, GetApplicationEventTarget(), 0, &ref) == noErr, let ref {
                pipActiveHotKeyRefs.append(ref)
            }
        }
    }

    private func handleHotKey(id: UInt32) {
        switch id {
        case 1: onAction?(.toggle)
        case 2: onAction?(.seekBack)
        case 3: onAction?(.seekForward)
        case 4: onAction?(.playPause)
        default: break
        }
    }
}
