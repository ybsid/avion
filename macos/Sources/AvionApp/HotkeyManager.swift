import AppKit
import Carbon.HIToolbox
import Foundation

@MainActor
final class HotkeyManager {
    private var toggleHotKeyRef: EventHotKeyRef?
    private var pttHotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var toggleCallback: (() -> Void)?
    private var pttPressCallback: (() -> Void)?
    private var pttReleaseCallback: (() -> Void)?
    private var isPTTHeld: Bool = false

    private let signature: OSType = 0x4156_494E // "AVIN"

    private func ensureHandlerInstalled() {
        guard handlerRef == nil else { return }
        var eventTypes = [
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyPressed)
            ),
            EventTypeSpec(
                eventClass: OSType(kEventClassKeyboard),
                eventKind: UInt32(kEventHotKeyReleased)
            ),
        ]

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData in
                guard let event, let userData else { return noErr }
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
                let kind = GetEventKind(event)
                let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                let id = hotKeyID.id
                Task { @MainActor in
                    manager.handleEvent(id: id, kind: kind)
                }
                return noErr
            },
            eventTypes.count,
            &eventTypes,
            selfPtr,
            &handlerRef
        )
    }

    private func handleEvent(id: UInt32, kind: UInt32) {
        if id == 1, kind == UInt32(kEventHotKeyPressed) {
            toggleCallback?()
        } else if id == 2 {
            if kind == UInt32(kEventHotKeyPressed) {
                guard !isPTTHeld else { return }
                isPTTHeld = true
                pttPressCallback?()
            } else if kind == UInt32(kEventHotKeyReleased) {
                guard isPTTHeld else { return }
                isPTTHeld = false
                pttReleaseCallback?()
            }
        }
    }

    func registerOptionSpace(onTrigger: @escaping () -> Void) {
        ensureHandlerInstalled()
        toggleCallback = onTrigger
        let hotKeyID = EventHotKeyID(signature: signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &toggleHotKeyRef
        )
    }

    /// Global push-to-talk hotkey: hold Control+Option+Space to speak, release to mute & run.
    func registerPushToTalk(
        onPress: @escaping () -> Void,
        onRelease: @escaping () -> Void
    ) {
        ensureHandlerInstalled()
        pttPressCallback = onPress
        pttReleaseCallback = onRelease
        let hotKeyID = EventHotKeyID(signature: signature, id: 2)
        RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(controlKey | optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &pttHotKeyRef
        )
    }
}
