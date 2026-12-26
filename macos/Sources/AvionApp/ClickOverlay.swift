import AppKit
import SwiftUI

private enum CursorPalette {
    static let orbGradient = LinearGradient(
        colors: [Color(red: 0.62, green: 0.34, blue: 0.98), Color(red: 0.39, green: 0.16, blue: 0.86)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
    static let accent = Color(red: 0.72, green: 0.44, blue: 1.0)
    static let deepAccent = Color(red: 0.48, green: 0.22, blue: 0.92)
}

private func quadBezierPoint(t: CGFloat, start: CGPoint, control: CGPoint, end: CGPoint) -> CGPoint {
    let mt = 1 - t
    let x = mt * mt * start.x + 2 * mt * t * control.x + t * t * end.x
    let y = mt * mt * start.y + 2 * mt * t * control.y + t * t * end.y
    return CGPoint(x: x, y: y)
}

private func curvedControlPoint(from start: CGPoint, to end: CGPoint) -> CGPoint {
    let dx = end.x - start.x
    let dy = end.y - start.y
    let dist = max(1, hypot(dx, dy))
    let nx = -dy / dist
    let ny = dx / dist
    let bend = min(140, max(44, dist * 0.24))
    let midX = (start.x + end.x) / 2.0
    let midY = (start.y + end.y) / 2.0
    let sign: CGFloat = dx >= 0 ? -1 : 1
    return CGPoint(x: midX + nx * bend * sign, y: midY + ny * bend * sign)
}

private struct QuadBezierPositionModifier: ViewModifier, Animatable {
    var progress: CGFloat
    let start: CGPoint
    let control: CGPoint
    let end: CGPoint

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let clamped = min(1, max(0, progress))
        let pt = quadBezierPoint(t: clamped, start: start, control: control, end: end)
        return content.position(pt)
    }
}

private struct RippleView: View {
    @State private var expanded = false

    var body: some View {
        ZStack {
            Circle()
                .stroke(CursorPalette.accent.opacity(expanded ? 0.0 : 0.9), lineWidth: 2.8)
                .frame(width: 24, height: 24)
                .scaleEffect(expanded ? 2.6 : 0.8, anchor: .center)
            Circle()
                .fill(CursorPalette.accent.opacity(expanded ? 0.0 : 0.45))
                .frame(width: 14, height: 14)
                .scaleEffect(expanded ? 1.5 : 0.6, anchor: .center)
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
        curvedControlPoint(from: start, to: end)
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
            pointerPath()
                .trim(from: 0, to: progress)
                .stroke(
                    LinearGradient(
                        colors: [CursorPalette.deepAccent.opacity(0.75), CursorPalette.accent],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    style: StrokeStyle(lineWidth: 2.0, lineCap: .round)
                )

            ZStack {
                Circle()
                    .stroke(CursorPalette.accent.opacity(pulse ? 0.14 : 0.72), lineWidth: 1.8)
                    .frame(width: 30, height: 30)
                    .scaleEffect(pulse ? 1.55 : 1.0, anchor: .center)
                Circle()
                    .fill(CursorPalette.accent.opacity(0.10))
                    .frame(width: 26, height: 26)
                Circle()
                    .stroke(CursorPalette.accent.opacity(0.92), lineWidth: 2.0)
                    .frame(width: 26, height: 26)
            }
            .position(end)
            .opacity(progress > 0.72 ? 1 : 0)
            .scaleEffect(progress > 0.72 ? 1 : 0.65)

            if !label.isEmpty {
                Text(label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4.5)
                    .background(Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.86), in: Capsule())
                    .overlay(
                        Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.75)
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
    @Published var startPoint: CGPoint = CGPoint(x: 400, y: 400)
    @Published var controlPoint: CGPoint = CGPoint(x: 400, y: 400)
    @Published var endPoint: CGPoint = CGPoint(x: 400, y: 400)
    @Published var progress: CGFloat = 0.0
    @Published var trailTrimStart: CGFloat = 0.0
    @Published var trailOpacity: Double = 0.0
    @Published var isClicking: Bool = false
    @Published var visible: Bool = false
    @Published var tiltDegrees: Double = 0
    @Published var label: String = ""
}

private struct AvionCursorView: View {
    @ObservedObject var model: VirtualCursorModel
    let screenSize: CGSize

    private let orbSize: CGFloat = 30

    private var labelOnLeft: Bool {
        model.endPoint.x > screenSize.width - 190
    }

    private func flightPath() -> Path {
        var path = Path()
        path.move(to: model.startPoint)
        path.addQuadCurve(to: model.endPoint, control: model.controlPoint)
        return path
    }

    var body: some View {
        ZStack {
            if model.visible {
                // Full traced curved purple path behind the moving orb
                flightPath()
                    .trim(from: model.trailTrimStart, to: model.progress)
                    .stroke(
                        LinearGradient(
                            colors: [
                                CursorPalette.deepAccent.opacity(0.65),
                                CursorPalette.accent
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .opacity(model.trailOpacity)
                    .allowsHitTesting(false)

                ZStack {
                    if model.isClicking {
                        Circle()
                            .stroke(CursorPalette.accent.opacity(0.92), lineWidth: 2.5)
                            .frame(width: orbSize, height: orbSize)
                            .scaleEffect(1.55, anchor: .center)
                            .allowsHitTesting(false)
                    }

                    Circle()
                        .fill(CursorPalette.orbGradient)
                        .frame(width: orbSize, height: orbSize)
                        .scaleEffect(model.isClicking ? 0.84 : 1.0, anchor: .center)

                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: -0.5, y: 0.5)
                        .rotationEffect(.degrees(model.tiltDegrees))
                        .scaleEffect(model.isClicking ? 0.84 : 1.0, anchor: .center)

                    if !model.label.isEmpty && model.progress > 0.72 {
                        Text(model.label)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.86), in: Capsule())
                            .overlay(
                                Capsule().stroke(Color.white.opacity(0.18), lineWidth: 0.75)
                            )
                            .offset(x: labelOnLeft ? -74 : 74, y: 0)
                            .fixedSize(horizontal: true, vertical: false)
                            .transition(.opacity)
                    }
                }
                .modifier(
                    QuadBezierPositionModifier(
                        progress: model.progress,
                        start: model.startPoint,
                        control: model.controlPoint,
                        end: model.endPoint
                    )
                )
                .zIndex(1)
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
    private static var cursorSettleTask: Task<Void, Never>?
    private static var trailFadeTask: Task<Void, Never>?
    private static var flightLaunchTask: Task<Void, Never>?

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

    /// Draws an animated click-through curved pointer line from Avion's floating orb to a target point.
    static func point(to cgPoint: CGPoint, label: String, duration: TimeInterval = 4.5) {
        dismissPointer()
        guard let screen = NSScreen.main else { return }
        let frame = screen.frame
        let start = orbCenterPoint(screenHeight: frame.height, screenWidth: frame.width)

        let panel = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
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
        orderBehindOrb(panel)
        pointerWindow = panel

        pointerDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((duration + 0.08) * 1_000_000_000))
            if Task.isCancelled { return }
            dismissPointer()
        }
    }

    /// Flies Avion's purple paper-plane orb from the floating orb along a curved Bezier path, tracing a thin purple trail.
    /// Returns the total time (in seconds) until the orb reaches the target so callers can wait before clicking.
    @discardableResult
    static func moveVirtualCursor(to cgPoint: CGPoint, click: Bool = false, label: String = "") -> TimeInterval {
        guard let screen = NSScreen.main else { return 0 }
        let frame = screen.frame
        let start = orbCenterPoint(screenHeight: frame.height, screenWidth: frame.width)

        if cursorWindow == nil {
            let panel = NSPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
            let hosting = NSHostingController(rootView: AvionCursorView(model: cursorModel, screenSize: frame.size))
            hosting.view.wantsLayer = true
            hosting.view.layer?.backgroundColor = NSColor.clear.cgColor
            panel.contentViewController = hosting
            orderBehindOrb(panel)
            cursorWindow = panel
        } else if let existing = cursorWindow {
            orderBehindOrb(existing)
        }

        let control = curvedControlPoint(from: start, to: cgPoint)
        let dx = cgPoint.x - start.x
        let rawTilt: Double = abs(dx) > 16 ? Double(max(-28, min(28, dx * 0.08))) : 0

        cursorHideTask?.cancel()
        cursorSettleTask?.cancel()
        trailFadeTask?.cancel()
        flightLaunchTask?.cancel()

        // Step 1: Commit frame 0 at the floating orb with zero animation so SwiftUI never coalesces 0 -> 1.
        var resetTx = Transaction()
        resetTx.disablesAnimations = true
        withTransaction(resetTx) {
            cursorModel.startPoint = start
            cursorModel.controlPoint = control
            cursorModel.endPoint = cgPoint
            cursorModel.progress = 0.0
            cursorModel.trailTrimStart = 0.0
            cursorModel.trailOpacity = 1.0
            cursorModel.tiltDegrees = 0
            cursorModel.isClicking = false
            cursorModel.label = label.count > 26 ? String(label.prefix(25)) + "…" : label
            cursorModel.visible = true
        }

        let dist = hypot(cgPoint.x - start.x, cgPoint.y - start.y)
        let flightDuration = Double(min(0.68, max(0.38, dist / 1200.0)))
        let launchDelay: TimeInterval = 0.025

        // Step 2: Launch flight on the next display tick so the curved path actively traces behind the orb.
        flightLaunchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(launchDelay * 1_000_000_000))
            if Task.isCancelled { return }
            withAnimation(.timingCurve(0.25, 0.9, 0.35, 1.0, duration: flightDuration)) {
                cursorModel.progress = 1.0
                cursorModel.tiltDegrees = rawTilt
            }
        }

        cursorSettleTask = Task { @MainActor in
            let arriveDelay = UInt64((launchDelay + flightDuration * 0.92) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: arriveDelay)
            if Task.isCancelled { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.72)) {
                cursorModel.tiltDegrees = 0
            }
            if click {
                withAnimation(.easeOut(duration: 0.14)) {
                    cursorModel.isClicking = true
                }
                try? await Task.sleep(nanoseconds: 240_000_000)
                withAnimation(.easeOut(duration: 0.18)) {
                    cursorModel.isClicking = false
                }
            }
        }

        trailFadeTask = Task { @MainActor in
            let fadeWait = UInt64((launchDelay + flightDuration + 0.18) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: fadeWait)
            if Task.isCancelled { return }
            withAnimation(.easeOut(duration: 0.45)) {
                cursorModel.trailOpacity = 0.0
            }
        }

        cursorHideTask = Task { @MainActor in
            let hideWait = UInt64((launchDelay + flightDuration + 2.8) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: hideWait)
            if Task.isCancelled { return }
            withAnimation(.easeIn(duration: 0.25)) {
                cursorModel.visible = false
            }
        }

        return launchDelay + flightDuration
    }

    static func dismissPointer() {
        pointerDismissTask?.cancel()
        pointerDismissTask = nil
        if let win = pointerWindow {
            win.orderOut(nil)
            pointerWindow = nil
        }
    }

    private static func orderBehindOrb(_ panel: NSWindow) {
        if let orbPanel = AppDelegate.sharedPanel {
            panel.level = orbPanel.level
            panel.order(.below, relativeTo: orbPanel.windowNumber)
        } else {
            panel.level = .floating
            panel.orderFrontRegardless()
        }
    }

    private static func orbCenterPoint(screenHeight: CGFloat, screenWidth: CGFloat) -> CGPoint {
        if let panel = AppDelegate.sharedPanel {
            let inset: CGFloat = 28 // shadowPadding (6) + orbRadius (22)
            let centerX = AppDelegate.orbAlignedToTrailingEdge
                ? (panel.frame.maxX - inset)
                : (panel.frame.minX + inset)
            let centerY = screenHeight - (panel.frame.maxY - inset)
            return CGPoint(x: centerX, y: centerY)
        }
        return CGPoint(x: screenWidth / 2.0, y: 80)
    }
}
