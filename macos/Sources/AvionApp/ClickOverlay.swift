import AppKit
import SwiftUI

private struct RippleView: View {
    @State private var expanded = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.cyan.opacity(expanded ? 0.0 : 0.9), lineWidth: 3)
                .frame(width: expanded ? 64 : 18, height: expanded ? 64 : 18)
            Circle()
                .fill(Color.cyan.opacity(expanded ? 0.0 : 0.55))
                .frame(width: expanded ? 18 : 8, height: expanded ? 18 : 8)
        }
        .frame(width: 72, height: 72)
        .onAppear {
            withAnimation(.easeOut(duration: 0.42)) {
                expanded = true
            }
        }
    }
}

@MainActor
enum ClickOverlay {
    private static var activeWindows: [NSWindow] = []

    /// Shows a brief click-through ripple directly on the desktop at top-left CGEvent coords.
    static func flash(at cgPoint: CGPoint) {
        guard let screen = NSScreen.main else { return }
        let size: CGFloat = 72
        let screenHeight = screen.frame.height
        let origin = NSPoint(
            x: cgPoint.x - size / 2.0,
            y: (screenHeight - cgPoint.y) - size / 2.0
        )

        let panel = NSPanel(
            contentRect: NSRect(origin: origin, size: NSSize(width: size, height: size)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        let hosting = NSHostingController(rootView: RippleView())
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hosting
        panel.orderFrontRegardless()
        activeWindows.append(panel)

        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 460_000_000)
            panel.orderOut(nil)
            activeWindows.removeAll { $0 === panel }
        }
    }
}
