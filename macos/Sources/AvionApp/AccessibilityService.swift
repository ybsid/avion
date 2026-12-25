import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

struct AXMatch: Sendable {
    let label: String
    let role: String
    let center: CGPoint
}

/// Fast native macOS Accessibility lookup for buttons, menus, tabs, links, and fields.
/// Resolves exact screen coordinates in milliseconds with zero LLM or screenshot overhead.
enum AccessibilityService {
    private static let interactiveRoles: Set<String> = [
        kAXButtonRole,
        kAXMenuItemRole,
        kAXMenuBarItemRole,
        "AXLink",
        "AXTabButton",
        kAXRadioButtonRole,
        kAXCheckBoxRole,
        kAXTextFieldRole,
        "AXSearchField",
        kAXPopUpButtonRole,
        "AXToolbarButton",
    ]

    static func findElement(
        matching rawQuery: String,
        maxDepth: Int = 7,
        maxNodes: Int = 350
    ) -> AXMatch? {
        guard AXIsProcessTrusted() else { return nil }
        return findElementPair(matching: rawQuery, maxDepth: maxDepth, maxNodes: maxNodes)?.0
    }

    /// Presses a native macOS control directly via AXUIElementPerformAction without moving the user's hardware mouse.
    static func pressElement(matching rawQuery: String) -> AXMatch? {
        guard AXIsProcessTrusted(),
              let (match, element) = findElementPair(matching: rawQuery) else {
            return nil
        }
        let err = AXUIElementPerformAction(element, kAXPressAction as CFString)
        return err == .success ? match : nil
    }

    /// Reads currently highlighted text in the frontmost external app via Accessibility.
    static func selectedText() -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let targetApp = NSWorkspace.shared.frontmostApplication,
              targetApp.processIdentifier != ownPID else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
        if let focused = copyElement(appElement, attribute: kAXFocusedUIElementAttribute),
           let text = copyString(focused, attribute: kAXSelectedTextAttribute),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return text
        }
        return nil
    }

    /// Snaps the focused window (or a named app's front window) using native AX position/size APIs.
    static func snapWindow(layout: String, appName: String? = nil) -> String? {
        guard AXIsProcessTrusted(), let screen = NSScreen.main else { return nil }
        let vis = screen.visibleFrame
        let full = screen.frame

        let targetApp: NSRunningApplication?
        if let appName, !appName.isEmpty {
            let low = appName.lowercased()
            if let existing = NSWorkspace.shared.runningApplications.first(where: {
                ($0.localizedName?.lowercased() == low) ||
                ($0.localizedName?.lowercased().contains(low) == true)
            }) {
                existing.activate(options: [])
                targetApp = existing
            } else {
                targetApp = nil
            }
        } else {
            let ownPID = ProcessInfo.processInfo.processIdentifier
            targetApp = NSWorkspace.shared.frontmostApplication?.processIdentifier == ownPID
                ? nil
                : NSWorkspace.shared.frontmostApplication
        }

        guard let app = targetApp else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        guard let win = copyElement(appEl, attribute: kAXFocusedWindowAttribute)
                ?? copyElement(appEl, attribute: kAXMainWindowAttribute) else {
            return nil
        }

        // Convert AppKit bottom-left visibleFrame to AX top-left coords
        let topOffset = full.height - vis.maxY
        let targetRect: CGRect
        switch layout {
        case "left":
            targetRect = CGRect(x: vis.minX, y: topOffset, width: vis.width / 2.0, height: vis.height)
        case "right":
            targetRect = CGRect(x: vis.minX + vis.width / 2.0, y: topOffset, width: vis.width / 2.0, height: vis.height)
        case "top":
            targetRect = CGRect(x: vis.minX, y: topOffset, width: vis.width, height: vis.height / 2.0)
        case "bottom":
            targetRect = CGRect(x: vis.minX, y: topOffset + vis.height / 2.0, width: vis.width, height: vis.height / 2.0)
        case "center":
            let w = vis.width * 0.72
            let h = vis.height * 0.78
            targetRect = CGRect(x: vis.minX + (vis.width - w) / 2.0, y: topOffset + (vis.height - h) / 2.0, width: w, height: h)
        case "max":
            targetRect = CGRect(x: vis.minX, y: topOffset, width: vis.width, height: vis.height)
        case "fullscreen":
            let flag: CFTypeRef = kCFBooleanTrue
            let err = AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, flag)
            return err == .success ? "Toggled fullscreen for \(app.localizedName ?? "window")." : nil
        default:
            return nil
        }

        var origin = targetRect.origin
        var size = targetRect.size
        if let posVal = AXValueCreate(.cgPoint, &origin) {
            AXUIElementSetAttributeValue(win, kAXPositionAttribute as CFString, posVal)
        }
        if let sizeVal = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(win, kAXSizeAttribute as CFString, sizeVal)
        }
        return "Snapped \(app.localizedName ?? "window") \(layout)."
    }

    private static func findElementPair(
        matching rawQuery: String,
        maxDepth: Int = 7,
        maxNodes: Int = 350
    ) -> (AXMatch, AXUIElement)? {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return nil }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let targetApp = NSWorkspace.shared.frontmostApplication,
              targetApp.processIdentifier != ownPID else {
            return nil
        }

        let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)
        var roots: [AXUIElement] = []

        if let focusedWin = copyElement(appElement, attribute: kAXFocusedWindowAttribute) {
            roots.append(focusedWin)
        }
        if let menuBar = copyElement(appElement, attribute: kAXMenuBarAttribute) {
            roots.append(menuBar)
        }
        if roots.isEmpty, let mainWin = copyElement(appElement, attribute: kAXMainWindowAttribute) {
            roots.append(mainWin)
        }
        guard !roots.isEmpty else { return nil }

        var queue: [(AXUIElement, Int)] = roots.map { ($0, 0) }
        var visited = 0
        var partialMatch: (AXMatch, AXUIElement)?

        while !queue.isEmpty && visited < maxNodes {
            let (el, depth) = queue.removeFirst()
            visited += 1

            let role = copyString(el, attribute: kAXRoleAttribute) ?? ""
            if interactiveRoles.contains(role) {
                let candidates = [
                    copyString(el, attribute: kAXTitleAttribute),
                    copyString(el, attribute: kAXDescriptionAttribute),
                    copyString(el, attribute: kAXValueAttribute),
                ].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

                for label in candidates {
                    let low = label.lowercased()
                    if low == query {
                        if let center = elementCenter(el) {
                            return (AXMatch(label: label, role: role, center: center), el)
                        }
                    } else if partialMatch == nil && (low.contains(query) || query.contains(low)) && low.count <= 80 {
                        if let center = elementCenter(el) {
                            partialMatch = (AXMatch(label: label, role: role, center: center), el)
                        }
                    }
                }
            }

            if depth < maxDepth {
                let children = copyElementArray(el, attribute: kAXChildrenAttribute)
                for child in children {
                    queue.append((child, depth + 1))
                }
            }
        }

        return partialMatch
    }

    private static func copyElement(_ element: AXUIElement, attribute: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return (value as! AXUIElement)
    }

    private static func copyElementArray(_ element: AXUIElement, attribute: String) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success,
              let array = value as? [AXUIElement] else {
            return []
        }
        return array
    }

    private static func copyString(_ element: AXUIElement, attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private static func elementCenter(_ element: AXUIElement) -> CGPoint? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef,
              CFGetTypeID(posVal) == AXValueGetTypeID(),
              CFGetTypeID(sizeVal) == AXValueGetTypeID() else {
            return nil
        }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &origin),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &size),
              size.width > 1,
              size.height > 1 else {
            return nil
        }
        return CGPoint(x: origin.x + size.width / 2.0, y: origin.y + size.height / 2.0)
    }
}
