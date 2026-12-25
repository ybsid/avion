import Foundation

struct ReviewRequest: Identifiable, Sendable {
    let id = UUID()
    let actionSummary: String
    let reason: String
}

/// Lightweight confirmation gate inspired by DeskDive's review gate.
/// Flags clearly destructive or irreversible desktop actions before CGEvent executes them.
enum SafetyGate {
    private static let riskyClickPhrases: [String] = [
        "empty trash",
        "delete permanently",
        "erase",
        "uninstall",
        "format",
        "factory reset",
        "buy now",
        "pay now",
        "place order",
        "purchase",
        "transfer",
        "sign out",
        "log out",
        "shut down",
        "restart",
    ]

    private static let riskyClickWords: Set<String> = [
        "delete",
        "remove",
        "send",
        "trash",
        "discard",
        "reset",
        "revoke",
    ]

    private static let riskyTypedPatterns: [String] = [
        "rm -rf",
        "sudo rm",
        "mkfs",
        "dd if=",
        "git push --force",
        "git push -f",
        "git reset --hard",
        "drop table",
        "drop database",
        "shutdown -h",
        "reboot",
    ]

    static func assessClick(label: String) -> ReviewRequest? {
        let low = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !low.isEmpty else { return nil }

        for phrase in riskyClickPhrases where low.contains(phrase) {
            return ReviewRequest(
                actionSummary: "Click \"\(label)\"",
                reason: "This looks like a destructive or irreversible action (\(phrase))."
            )
        }
        let tokens = low.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        for token in tokens where riskyClickWords.contains(token) {
            return ReviewRequest(
                actionSummary: "Click \"\(label)\"",
                reason: "Confirm before clicking a \"\(token)\" control."
            )
        }
        return nil
    }

    static func assessHotkey(_ keys: [String]) -> ReviewRequest? {
        let norm = Set(keys.map { $0.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) })
        let hasCmd = norm.contains("cmd") || norm.contains("command") || norm.contains("super")
        let hasOpt = norm.contains("opt") || norm.contains("option") || norm.contains("alt")
        let hasCtrl = norm.contains("ctrl") || norm.contains("control")
        let hasShift = norm.contains("shift")
        let hasDelete = norm.contains("delete") || norm.contains("backspace")

        if hasCmd && norm.contains("q") {
            return ReviewRequest(
                actionSummary: "Press \(keys.joined(separator: "+"))",
                reason: "This quits the active app and may discard unsaved work."
            )
        }
        if hasCmd && hasDelete {
            return ReviewRequest(
                actionSummary: "Press \(keys.joined(separator: "+"))",
                reason: hasShift
                    ? "This empties the Trash permanently."
                    : "This moves the selected item to Trash."
            )
        }
        if hasCmd && hasOpt && (norm.contains("esc") || norm.contains("escape")) {
            return ReviewRequest(
                actionSummary: "Press \(keys.joined(separator: "+"))",
                reason: "Opens Force Quit dialog."
            )
        }
        if hasCmd && hasCtrl && norm.contains("q") {
            return ReviewRequest(
                actionSummary: "Press \(keys.joined(separator: "+"))",
                reason: "Locks the screen."
            )
        }
        return nil
    }

    static func assessTypedText(_ text: String) -> ReviewRequest? {
        let low = text.lowercased()
        for pattern in riskyTypedPatterns where low.contains(pattern) {
            let preview = text.count > 48 ? String(text.prefix(48)) + "…" : text
            return ReviewRequest(
                actionSummary: "Type \"\(preview)\"",
                reason: "Contains potentially destructive command (\(pattern))."
            )
        }
        return nil
    }
}
