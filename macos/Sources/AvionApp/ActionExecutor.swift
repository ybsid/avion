import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation

enum ActionError: LocalizedError {
    case accessibilityDenied
    case eventCreationFailed
    case unsupportedKey(String)

    var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            return "Accessibility permission required for Avion. Enable it in System Settings → Privacy & Security → Accessibility."
        case .eventCreationFailed:
            return "Could not create CGEvent."
        case .unsupportedKey(let key):
            return "Unsupported key: \(key)"
        }
    }
}

enum ActionExecutor {
    static func isAccessibilityTrusted() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func click(at point: CGPoint, restoreCursor: Bool = true) throws {
        guard isAccessibilityTrusted() else { throw ActionError.accessibilityDenied }
        // Save the user's real hardware cursor so we can snap it right back in milliseconds.
        let savedCursor = CGEvent(source: nil)?.location
        Task { @MainActor in
            ClickOverlay.moveVirtualCursor(to: point, click: true)
        }
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) else {
            throw ActionError.eventCreationFailed
        }
        down.post(tap: .cghidEventTap)
        usleep(30_000)
        up.post(tap: .cghidEventTap)
        if restoreCursor, let saved = savedCursor {
            CGWarpMouseCursorPosition(saved)
        }
    }

    static func typeText(_ text: String, pressEnter: Bool = false) throws {
        guard isAccessibilityTrusted() else { throw ActionError.accessibilityDenied }
        let utf16 = Array(text.utf16)
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
            throw ActionError.eventCreationFailed
        }
        down.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        up.keyboardSetUnicodeString(stringLength: utf16.count, unicodeString: utf16)
        down.post(tap: .cghidEventTap)
        usleep(25_000)
        up.post(tap: .cghidEventTap)
        if pressEnter {
            usleep(60_000)
            try pressHotkey(["return"])
        }
    }

    static func pressHotkey(_ keys: [String]) throws {
        guard isAccessibilityTrusted() else { throw ActionError.accessibilityDenied }
        var flags: CGEventFlags = []
        var mainKey: CGKeyCode?
        for raw in keys {
            let k = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            switch k {
            case "cmd", "command", "super": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default:
                guard let code = keyCode(for: k) else { throw ActionError.unsupportedKey(k) }
                mainKey = code
            }
        }
        guard let key = mainKey,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else {
            throw ActionError.eventCreationFailed
        }
        down.flags = flags
        up.flags = flags
        down.post(tap: .cghidEventTap)
        usleep(40_000)
        up.post(tap: .cghidEventTap)
    }

    static func scroll(dy: Int32) throws {
        guard isAccessibilityTrusted() else { throw ActionError.accessibilityDenied }
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 1,
            wheel1: dy,
            wheel2: 0,
            wheel3: 0
        ) else {
            throw ActionError.eventCreationFailed
        }
        ev.post(tap: .cghidEventTap)
    }

    /// Explicitly releases modifier keys and left mouse button so aborts never leave inputs stuck.
    static func releaseAllInputs() {
        guard AXIsProcessTrusted() else { return }
        let modifiers: [Int] = [
            kVK_Command, kVK_RightCommand,
            kVK_Shift, kVK_RightShift,
            kVK_Option, kVK_RightOption,
            kVK_Control, kVK_RightControl,
        ]
        for code in modifiers {
            if let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: false) {
                up.flags = []
                up.post(tap: .cghidEventTap)
            }
        }
        if let loc = CGEvent(source: nil)?.location,
           let mouseUp = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: loc, mouseButton: .left) {
            mouseUp.post(tap: .cghidEventTap)
        }
    }

    private static func keyCode(for name: String) -> CGKeyCode? {
        let map: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D,
            "e": kVK_ANSI_E, "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H,
            "i": kVK_ANSI_I, "j": kVK_ANSI_J, "k": kVK_ANSI_K, "l": kVK_ANSI_L,
            "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O, "p": kVK_ANSI_P,
            "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X,
            "y": kVK_ANSI_Y, "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3,
            "4": kVK_ANSI_4, "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7,
            "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "return": kVK_Return, "enter": kVK_Return,
            "escape": kVK_Escape, "esc": kVK_Escape,
            "tab": kVK_Tab, "space": kVK_Space,
            "backspace": kVK_Delete, "delete": kVK_Delete,
            "left": kVK_LeftArrow, "right": kVK_RightArrow,
            "up": kVK_UpArrow, "down": kVK_DownArrow,
        ]
        return map[name].map { CGKeyCode($0) }
    }
}
