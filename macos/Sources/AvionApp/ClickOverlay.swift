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

private struct PointerOverlayView: View {
    let start: CGPoint
    let end: CGPoint
    let label: String
    let screenSize: CGSize
    let duration: TimeInterval

    @State private var progress: CGFloat = 0.0
    @State private var pulse: Bool = false
    @State private var opacity: Double = 1.0

    private var controlPoint: CGPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        if abs(dy) >= abs(dx) {
            return CGPoint(x: start.x + dx * 0.25, y: start.y + dy * 0.55)
        } else {
            return CGPoint(x: start.x + dx * 0.55, y: start.y + dy * 0.2)
        }
    }

    private func pointerPath() -> Path {
        var path = Path()
        path.move(to: start)
        path.addQuadCurve(to: end, control: controlPoint)
        return path
    }

    private var labelPosition: CGPoint {
        let yOffset: CGFloat = end.y > 70 ? -34 : 34
        let clampedX = min(max(end.x, 90), max(90, screenSize.width - 90))
        let clampedY = min(max(end.y + yOffset, 28), max(28, screenSize.height - 28))
        return CGPoint(x: clampedX, y: clampedY)
    }

    var body: some View {
        ZStack {
            // Soft outer glow
            pointerPath()
                .trim(from: 0, to: progress)
                .stroke(
                    Color.cyan.opacity(0.32),
                    style: StrokeStyle(lineWidth: 7, lineCap: .round)
                )

            // Crisp animated curved line
            pointerPath()
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: [Color.blue.opacity(0.95), Color.cyan],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 2.8, lineCap: .round)
                )

            // Start anchor dot on the floating pill
            Circle()
                .fill(Color.blue)
                .frame(width: 8, height: 8)
                .position(start)
                .opacity(progress > 0.01 ? 1 : 0)

            // Target pulsing ring + center dot
            ZStack {
                Circle()
                    .stroke(Color.cyan.opacity(pulse ? 0.15 : 0.85), lineWidth: 2.5)
                    .frame(width: pulse ? 54 : 26, height: pulse ? 54 : 26)
                Circle()
                    .fill(Color.cyan.opacity(0.2))
                    .frame(width: 24, height: 24)
                Circle()
                    .fill(Color.cyan)
                    .frame(width: 8, height: 8)
            }
            .position(end)
            .opacity(progress > 0.72 ? 1 : 0)
            .scaleEffect(progress > 0.72 ? 1 : 0.4)

            // Floating target label pill
            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.78), in: Capsule())
                    .overlay(
                        Capsule().stroke(Color.cyan.opacity(0.7), lineWidth: 1)
                    )
                    .position(labelPosition)
                    .opacity(progress > 0.78 ? 1 : 0)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height)
        .opacity(opacity)
        .onAppear {
            withAnimation(.easeOut(duration: 0.36)) {
                progress = 1.0
            }
            withAnimation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true)) {
                pulse = true
            }
            Task { @MainActor in
                let fadeDelay = max(0.6, duration - 0.35)
                try? await Task.sleep(nanoseconds: UInt64(fadeDelay * 1_000_000_000))
                withAnimation(.easeIn(duration: 0.32)) {
                    opacity = 0.0
                }
            }
        }
    }
}


private final class VirtualCursorModel: ObservableObject {
    @Published var position: CGPoint = CGPoint(x: 400, y: 400)
    @Published var isClicking: Bool = false
    @Published var visible: Bool = false
}

private struct AvionCursorView: View {
    @ObservedObject var model: VirtualCursorModel
    let screenSize: CGSize

    var body: some View {
        ZStack {
            if model.visible {
                ZStack(alignment: .topLeading) {
                    if model.isClicking {
                        Circle()
                            .stroke(Color.cyan.opacity(0.9), lineWidth: 2.5)
                            .frame(width: 34, height: 34)
                            .offset(x: -17, y: -17)
                    }
                    // Distinct Avion cursor: glowing cyan/indigo pointer with tiny wing dot
                    Image(systemName: "cursorarrow")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.cyan, Color.blue],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: Color.cyan.opacity(0.85), radius: 5, x: 0, y: 1)
                        .overlay(
                            Image(systemName: "cursorarrow")
                                .font(.system(size: 22, weight: .regular))
                                .foregroundStyle(.white.opacity(0.9))
                                .scaleEffect(0.76)
                        )
                        .scaleEffect(model.isClicking ? 0.86 : 1.0)
                        .offset(x: -4, y: -3)

                    Text("AVION")
                        .font(.system(size: 8, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1.5)
                        .background(Color.blue.opacity(0.92), in: Capsule())
                        .offset(x: 13, y: 16)
                }
                .position(model.position)
                .transition(.opacity)
            }
        }
        .frame(width: screenSize.width, height: screenSize.height)
    }
}

@MainActor
enum ClickOverlay {
    private static var activeWindows: [NSWindow] = []
    private static var pointerWindow: NSWindow?
    private static var pointerDismissTask: Task<Void, Never>?
    private static var cursorWindow: NSWindow?
    private static let cursorModel = VirtualCursorModel()
    private static var cursorHideTask: Task<Void, Never>?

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

    /// Draws an animated click-through curved pointer line from Avion's floating pill to a target point.
    static func point(to cgPoint: CGPoint, label: String, duration: TimeInterval = 4.5) {
        dismissPointer()
        guard let screen = NSScreen.main else { return }
        let frame = screen.frame
        let start = pillAnchorPoint(toward: cgPoint, screenHeight: frame.height, screenWidth: frame.width)

        let panel = NSPanel(
            contentRect: frame,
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

        let root = PointerOverlayView(
            start: start,
            end: cgPoint,
            label: label,
            screenSize: frame.size,
            duration: duration
        )
        let hosting = NSHostingController(rootView: root)
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hosting
        panel.orderFrontRegardless()
        pointerWindow = panel

        pointerDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((duration + 0.08) * 1_000_000_000))
            if Task.isCancelled { return }
            dismissPointer()
        }
    }


    /// Moves Avion's own distinct glowing virtual cursor without moving the user's real pointer.
    static func moveVirtualCursor(to cgPoint: CGPoint, click: Bool = false) {
        guard let screen = NSScreen.main else { return }
        if cursorWindow == nil {
            let panel = NSPanel(
                contentRect: screen.frame,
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
            let hosting = NSHostingController(rootView: AvionCursorView(model: cursorModel, screenSize: screen.frame.size))
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
            panel.contentViewController = hosting
            panel.orderFrontRegardless()
            cursorWindow = panel
            cursorModel.position = cgPoint
        }

        cursorHideTask?.cancel()
        withAnimation(.easeOut(duration: 0.22)) {
            cursorModel.visible = true
            cursorModel.position = cgPoint
        }
        if click {
            withAnimation(.easeOut(duration: 0.12)) {
                cursorModel.isClicking = true
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 220_000_000)
                withAnimation(.easeOut(duration: 0.16)) {
                    cursorModel.isClicking = false
                }
            }
        }
        cursorHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if Task.isCancelled { return }
            withAnimation(.easeIn(duration: 0.28)) {
                cursorModel.visible = false
            }
        }
    }

    static func dismissPointer() {
        pointerDismissTask?.cancel()
        pointerDismissTask = nil
        if let win = pointerWindow {
            win.orderOut(nil)
            pointerWindow = nil
        }
    }

    private static func pillAnchorPoint(toward target: CGPoint, screenHeight: CGFloat, screenWidth: CGFloat) -> CGPoint {
        let candidate = NSApp.windows.first { win in
            win.isVisible &&
            win !== pointerWindow &&
            !activeWindows.contains(where: { $0 === win }) &&
            win.frame.width > 120 &&
            win.frame.height > 30
        }
        guard let pill = candidate else {
            return CGPoint(x: screenWidth / 2.0, y: 80)
        }
        // Convert AppKit bottom-left frame to SwiftUI top-left coords
        let topY = screenHeight - pill.frame.maxY
        let bottomY = screenHeight - pill.frame.minY
        let centerX = pill.frame.midX
        let centerY = (topY + bottomY) / 2.0

        if target.y > bottomY + 12 {
            return CGPoint(x: centerX, y: bottomY)
        } else if target.y < topY - 12 {
            return CGPoint(x: centerX, y: topY)
        } else if target.x >= centerX {
            return CGPoint(x: pill.frame.maxX, y: centerY)
        } else {
            return CGPoint(x: pill.frame.minX, y: centerY)
        }
    }
}
