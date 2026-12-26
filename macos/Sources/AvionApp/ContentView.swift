import AppKit
import SwiftUI

struct WindowDragHandle: NSViewRepresentable {
    var onTap: (() -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = DragView()
        view.onTap = onTap
        return view
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? DragView)?.onTap = onTap
    }

    private final class DragView: NSView {
        var onTap: (() -> Void)?
        private var downScreenPoint: NSPoint = .zero
        private var initialWindowOrigin: NSPoint = .zero
        private var didDrag: Bool = false

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            downScreenPoint = NSEvent.mouseLocation
            initialWindowOrigin = window.frame.origin
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window else { return }
            let cur = NSEvent.mouseLocation
            let dx = cur.x - downScreenPoint.x
            let dy = cur.y - downScreenPoint.y
            if !didDrag && hypot(dx, dy) >= 4 {
                didDrag = true
            }
            if didDrag {
                window.setFrameOrigin(NSPoint(
                    x: initialWindowOrigin.x + dx,
                    y: initialWindowOrigin.y + dy
                ))
            }
        }

        override func mouseUp(with event: NSEvent) {
            if !didDrag {
                onTap?()
            }
            didDrag = false
        }
    }
}

private struct FrostedBubbleModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let liquidGlass: Bool
    let cornerRadius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .circular)
        let strokeColor = colorScheme == .dark
            ? Color.white.opacity(0.18)
            : Color.black.opacity(0.08)

        if liquidGlass {
            if #available(macOS 26.0, *) {
                content
                    .background(
                        (colorScheme == .dark
                            ? Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.76)
                            : Color.white.opacity(0.84)),
                        in: shape
                    )
                    .glassEffect(.regular.interactive(), in: shape)
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(strokeColor, lineWidth: 0.75))
                    .padding(1)
            } else {
                content
                    .background(
                        (colorScheme == .dark
                            ? Color(red: 0.11, green: 0.12, blue: 0.15).opacity(0.88)
                            : Color.white.opacity(0.92)),
                        in: shape
                    )
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(strokeColor, lineWidth: 0.8))
                    .padding(1)
            }
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.8))
                .padding(1)
        }
    }
}

private enum AvionLayout {
    static let orbDiameter: CGFloat = 44
    static let orbRadius: CGFloat = 22
    static let barWidth: CGFloat = 580
    static let captionMaxWidth: CGFloat = 360
    static let captionSpacing: CGFloat = 8
    static let shadowPadding: CGFloat = 6
    static let orbWindowWidth: CGFloat = orbDiameter + shadowPadding * 2
    static let captionWindowWidth: CGFloat = orbDiameter + captionSpacing + captionMaxWidth + shadowPadding * 2
    static let barWindowWidth: CGFloat = barWidth + shadowPadding * 2
    static let reviewCardWidth: CGFloat = 290
    static let reviewWindowWidth: CGFloat = orbDiameter + captionSpacing + reviewCardWidth + shadowPadding * 2
    static let reviewWindowHeight: CGFloat = 122
}

private struct CompanionOrb: View {
    let isListening: Bool
    let isRunning: Bool
    let showSuccess: Bool
    let onTap: () -> Void

    @State private var pulse: Bool = false

    private var orbGradient: LinearGradient {
        if showSuccess {
            return LinearGradient(
                colors: [Color(red: 0.12, green: 0.78, blue: 0.45), Color(red: 0.06, green: 0.62, blue: 0.42)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        if isListening {
            return LinearGradient(
                colors: [Color(red: 1.0, green: 0.34, blue: 0.32), Color(red: 0.90, green: 0.18, blue: 0.36)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [Color(red: 0.62, green: 0.34, blue: 0.98), Color(red: 0.39, green: 0.16, blue: 0.86)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                if isListening || isRunning {
                    Circle()
                        .stroke(
                            isListening
                                ? Color.red.opacity(pulse ? 0.08 : 0.65)
                                : Color(red: 0.72, green: 0.44, blue: 1.0).opacity(pulse ? 0.10 : 0.85),
                            lineWidth: 2.5
                        )
                        .frame(width: AvionLayout.orbDiameter, height: AvionLayout.orbDiameter)
                        .scaleEffect(pulse ? 1.24 : 1.0, anchor: .center)
                        .allowsHitTesting(false)
                        .onAppear {
                            pulse = false
                            DispatchQueue.main.async {
                                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                                    pulse = true
                                }
                            }
                        }
                        .onDisappear {
                            var tx = Transaction()
                            tx.disablesAnimations = true
                            withTransaction(tx) {
                                pulse = false
                            }
                        }
                }

                Circle()
                    .fill(orbGradient)
                    .frame(width: AvionLayout.orbDiameter, height: AvionLayout.orbDiameter)

                if showSuccess {
                    Image(systemName: "checkmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                } else if isListening {
                    Image(systemName: "waveform")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .transition(.scale.combined(with: .opacity))
                } else {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .offset(x: -1, y: 1)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: AvionLayout.orbDiameter, height: AvionLayout.orbDiameter)
            .overlay(WindowDragHandle(onTap: onTap))
        }
        .frame(width: AvionLayout.orbDiameter, height: AvionLayout.orbDiameter)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: showSuccess)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: isListening)
        .animation(.spring(response: 0.34, dampingFraction: 0.78), value: isRunning)
    }
}

private struct StatusOrb: View {
    let color: Color
    let isPulsing: Bool
    @State private var pulse: Bool = false

    var body: some View {
        ZStack {
            if isPulsing {
                Circle()
                    .fill(color.opacity(0.28))
                    .frame(width: 16, height: 16)
                    .scaleEffect(pulse ? 1.25 : 0.75)
                    .opacity(pulse ? 0.15 : 0.75)
                    .animation(.easeInOut(duration: 0.95).repeatForever(autoreverses: true), value: pulse)
            }
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .shadow(color: color.opacity(0.55), radius: isPulsing ? 4 : 1.5)
        }
        .frame(width: 16, height: 16)
        .onAppear { pulse = isPulsing }
        .onChange(of: isPulsing) { _, active in pulse = active }
    }
}

struct ContentView: View {
    @StateObject private var client = AvionClient()
    @StateObject private var voice = VoiceService()
    @AppStorage("avion.liquidGlass") private var useLiquidGlass: Bool = true
    @AppStorage("avion.showDebugLogs") private var showDebugLogs: Bool = false

    @State private var prompt: String = ""
    @State private var replyText: String = ""
    @State private var isExpanded: Bool = false
    @State private var expandToLeft: Bool = false
    @State private var isPanelWide: Bool = false
    @State private var isCaptionWide: Bool = false
    @State private var isReviewWide: Bool = false
    @State private var panelShrinkTask: Task<Void, Never>?
    @State private var showDiagnostics: Bool = false
    @State private var showSettings: Bool = false
    @State private var showQuickChips: Bool = false
    @State private var showOutputDrawer: Bool = false
    @State private var showSuccessMorph: Bool = false
    @State private var completionTask: Task<Void, Never>?
    @FocusState private var isPromptFocused: Bool

    private var statusColor: Color {
        if voice.continuousSession || voice.isPushToTalk { return .red }
        if client.isRunning { return .blue }
        if client.health?.ok == true { return .green }
        if client.health?.vision_direct == true { return .teal }
        if client.health != nil { return .orange }
        return .red
    }

    private var statusLabel: String {
        if voice.isPushToTalk { return "Listening (release ⌃⌥Space to send)" }
        if voice.continuousSession { return "Listening" }
        if client.isRunning { return client.taskState }
        if client.health?.ok == true { return "All systems ready" }
        if client.health?.vision_direct == true { return "Direct Vision ready (NOCA offline)" }
        if client.health != nil { return "Backend online, NOCA degraded" }
        return "Backend offline"
    }

    private var modeBadgeStyle: (text: String, color: Color)? {
        switch client.activeMode {
        case "fast": return ("FAST", .green)
        case "vision": return ("VISION", .blue)
        case "noca": return ("NOCA", .purple)
        default: return nil
        }
    }

    private var hasUrgentFeedback: Bool {
        client.pendingPrompt != nil ||
        client.captureError != nil ||
        voice.voiceError != nil
    }

    private var hasCollapsibleOutput: Bool {
        !client.resultSummary.isEmpty ||
        !client.stepBadges.isEmpty ||
        client.groundTarget != nil ||
        (showDebugLogs && !client.logs.isEmpty)
    }

    private var isDrawerExpanded: Bool {
        hasUrgentFeedback || client.pendingReview != nil || (showOutputDrawer && (hasCollapsibleOutput || client.isRunning))
    }

    private var shortResultCaption: String {
        let direct = client.resultCaption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !direct.isEmpty {
            return direct
        }
        let maxLen = 44
        var normalized = client.resultSummary
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "^[•\\-*]+\\s*", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fillerPrefixes = [
            "^the\\s+(?:heading|title|name|answer|result|value)\\s+(?:of\\s+[^\\s]+\\s+)?(?:is|reads|says)\\s+",
            "^it\\s+(?:says|reads|is)\\s+",
            "^that\\s+(?:says|reads|is)\\s+",
            "^battery:\\s*"
        ]
        for pattern in fillerPrefixes {
            if let range = normalized.range(of: pattern, options: [.regularExpression, .caseInsensitive]) {
                let stripped = String(normalized[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !stripped.isEmpty {
                    normalized = stripped
                    break
                }
            }
        }
        if normalized.count <= maxLen { return normalized }
        if let endIdx = normalized.range(of: "[.!?](?=\\s|$)", options: .regularExpression)?.upperBound {
            let firstSentence = String(normalized[..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !firstSentence.isEmpty && firstSentence.count <= maxLen {
                return firstSentence
            }
        }
        let limit = maxLen - 1
        let prefix = String(normalized.prefix(limit + 1))
        let cut: String
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > 12 {
            cut = String(prefix[..<lastSpace])
        } else {
            cut = String(normalized.prefix(limit))
        }
        let trimmed = cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,:;-–—"))
        return trimmed + "…"
    }

    private var companionCaption: String? {
        if voice.isPushToTalk || voice.continuousSession {
            let live = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            return live.isEmpty ? "Listening…" : live
        }
        if showSuccessMorph && !client.resultSummary.isEmpty {
            return shortResultCaption
        }
        return nil
    }

    private var isBarOpen: Bool {
        isExpanded || hasUrgentFeedback
    }

    private var isReviewCardOpen: Bool {
        !isExpanded && client.pendingReview != nil
    }

    private func expandBar() {
        panelShrinkTask?.cancel()
        panelShrinkTask = nil

        if !isPanelWide, let panel = AppDelegate.sharedPanel,
           let screen = panel.screen ?? NSScreen.main {
            let vis = screen.visibleFrame
            let frame = panel.frame
            let orbMinX = ((isCaptionWide || isReviewWide) && expandToLeft) ? (frame.maxX - AvionLayout.orbWindowWidth) : frame.minX
            let orbMaxX = orbMinX + AvionLayout.orbWindowWidth
            let orbOriginY = frame.maxY - AvionLayout.orbWindowWidth
            let willClipRight = orbMinX + AvionLayout.barWindowWidth > vis.maxX - 4
            expandToLeft = willClipRight
            let targetX: CGFloat
            if willClipRight {
                targetX = max(vis.minX + 4, orbMaxX - AvionLayout.barWindowWidth)
            } else {
                targetX = max(vis.minX + 4, min(vis.maxX - AvionLayout.barWindowWidth - 4, orbMinX))
            }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                isCaptionWide = false
                isReviewWide = false
                isPanelWide = true
            }
            panel.setFrame(
                NSRect(
                    x: targetX,
                    y: orbOriginY,
                    width: AvionLayout.barWindowWidth,
                    height: AvionLayout.orbWindowWidth
                ),
                display: true
            )
        } else if !isPanelWide {
            expandToLeft = false
            isCaptionWide = false
            isReviewWide = false
            isPanelWide = true
        }

        withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
            isExpanded = true
        }
        isPromptFocused = true
        Task { await client.loadRoutines() }
    }

    private func syncReviewPanel(active: Bool) {
        if isBarOpen || isPanelWide { return }
        if active {
            panelShrinkTask?.cancel()
            panelShrinkTask = nil
            if !isReviewWide, let panel = AppDelegate.sharedPanel,
               let screen = panel.screen ?? NSScreen.main {
                let vis = screen.visibleFrame
                let frame = panel.frame
                let orbMinX = (isCaptionWide && expandToLeft) ? (frame.maxX - AvionLayout.orbWindowWidth) : frame.minX
                let orbMaxX = orbMinX + AvionLayout.orbWindowWidth
                let orbTopY = frame.maxY
                let willClipRight = orbMinX + AvionLayout.reviewWindowWidth > vis.maxX - 4
                expandToLeft = willClipRight
                let targetX: CGFloat
                if willClipRight {
                    targetX = max(vis.minX + 4, orbMaxX - AvionLayout.reviewWindowWidth)
                } else {
                    targetX = max(vis.minX + 4, min(vis.maxX - AvionLayout.reviewWindowWidth - 4, orbMinX))
                }
                let targetY = max(vis.minY + 4, orbTopY - AvionLayout.reviewWindowHeight)
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    isCaptionWide = false
                    isReviewWide = true
                }
                panel.setFrame(
                    NSRect(
                        x: targetX,
                        y: targetY,
                        width: AvionLayout.reviewWindowWidth,
                        height: AvionLayout.reviewWindowHeight
                    ),
                    display: true
                )
            } else if !isReviewWide {
                isCaptionWide = false
                isReviewWide = true
            }
        } else if isReviewWide {
            let wasLeft = expandToLeft
            panelShrinkTask?.cancel()
            panelShrinkTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 240_000_000)
                if Task.isCancelled || isBarOpen || isPanelWide || client.pendingReview != nil { return }
                if let panel = AppDelegate.sharedPanel {
                    let maxX = panel.frame.maxX
                    let maxY = panel.frame.maxY
                    let minX = panel.frame.minX
                    let vis = (panel.screen ?? NSScreen.main)?.visibleFrame
                    let targetX = wasLeft ? (maxX - AvionLayout.orbWindowWidth) : minX
                    let targetY = maxY - AvionLayout.orbWindowWidth
                    let clampedX = vis.map { min($0.maxX - AvionLayout.orbWindowWidth - 4, max($0.minX + 4, targetX)) } ?? targetX
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        isReviewWide = false
                    }
                    panel.setFrame(
                        NSRect(
                            x: clampedX,
                            y: targetY,
                            width: AvionLayout.orbWindowWidth,
                            height: AvionLayout.orbWindowWidth
                        ),
                        display: true
                    )
                } else {
                    isReviewWide = false
                }
            }
        }
    }

    private func syncCaptionPanel(hasCaption: Bool) {
        if isBarOpen || isPanelWide || isReviewWide { return }
        if hasCaption {
            panelShrinkTask?.cancel()
            panelShrinkTask = nil
            if !isCaptionWide, let panel = AppDelegate.sharedPanel,
               let screen = panel.screen ?? NSScreen.main {
                let vis = screen.visibleFrame
                let frame = panel.frame
                let willClipRight = frame.minX + AvionLayout.captionWindowWidth > vis.maxX - 4
                expandToLeft = willClipRight
                let targetX: CGFloat
                if willClipRight {
                    targetX = max(vis.minX + 4, frame.maxX - AvionLayout.captionWindowWidth)
                } else {
                    targetX = max(vis.minX + 4, min(vis.maxX - AvionLayout.captionWindowWidth - 4, frame.minX))
                }
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    isCaptionWide = true
                }
                panel.setFrame(
                    NSRect(
                        x: targetX,
                        y: frame.origin.y,
                        width: AvionLayout.captionWindowWidth,
                        height: AvionLayout.orbWindowWidth
                    ),
                    display: true
                )
            } else if !isCaptionWide {
                isCaptionWide = true
            }
        } else if isCaptionWide {
            let wasLeft = expandToLeft
            panelShrinkTask?.cancel()
            panelShrinkTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 320_000_000)
                if Task.isCancelled || isBarOpen || isPanelWide || companionCaption != nil { return }
                if let panel = AppDelegate.sharedPanel {
                    let maxX = panel.frame.maxX
                    let maxY = panel.frame.maxY
                    let minX = panel.frame.minX
                    let vis = (panel.screen ?? NSScreen.main)?.visibleFrame
                    let targetX = wasLeft ? (maxX - AvionLayout.orbWindowWidth) : minX
                    let targetY = maxY - AvionLayout.orbWindowWidth
                    let clampedX = vis.map { min($0.maxX - AvionLayout.orbWindowWidth - 4, max($0.minX + 4, targetX)) } ?? targetX
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        isCaptionWide = false
                    }
                    panel.setFrame(
                        NSRect(
                            x: clampedX,
                            y: targetY,
                            width: AvionLayout.orbWindowWidth,
                            height: AvionLayout.orbWindowWidth
                        ),
                        display: true
                    )
                } else {
                    isCaptionWide = false
                }
            }
        }
    }

    private func collapseBar() {
        panelShrinkTask?.cancel()
        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
            isExpanded = false
            showQuickChips = false
            showOutputDrawer = false
        }
        let wasLeft = expandToLeft
        panelShrinkTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 340_000_000)
            if Task.isCancelled || isBarOpen { return }
            if let panel = AppDelegate.sharedPanel {
                let maxX = panel.frame.maxX
                let maxY = panel.frame.maxY
                let minX = panel.frame.minX
                let vis = (panel.screen ?? NSScreen.main)?.visibleFrame
                let targetX = wasLeft ? (maxX - AvionLayout.orbWindowWidth) : minX
                let targetY = maxY - AvionLayout.orbWindowWidth
                let clampedX = vis.map { min($0.maxX - AvionLayout.orbWindowWidth - 4, max($0.minX + 4, targetX)) } ?? targetX
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    isPanelWide = false
                }
                panel.setFrame(
                    NSRect(
                        x: clampedX,
                        y: targetY,
                        width: AvionLayout.orbWindowWidth,
                        height: AvionLayout.orbWindowWidth
                    ),
                    display: true
                )
            } else {
                isPanelWide = false
            }
        }
    }

    var body: some View {
        let contentAlignment: Alignment = expandToLeft ? .trailing : .leading
        Group {
            if isBarOpen || isPanelWide {
                morphingBarShell
                    .frame(
                        width: isPanelWide ? AvionLayout.barWidth : nil,
                        alignment: contentAlignment
                    )
                    .padding(AvionLayout.shadowPadding)
            } else {
                companionBubble
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.84), value: companionCaption)
        .onChange(of: hasUrgentFeedback) { _, urgent in
            if urgent && !isPanelWide {
                expandBar()
            }
        }
        .onChange(of: companionCaption) { _, caption in
            syncCaptionPanel(hasCaption: caption != nil)
        }
        .onChange(of: client.pendingReview != nil) { _, active in
            syncReviewPanel(active: active)
        }
        .onChange(of: expandToLeft) { _, trailing in
            AppDelegate.orbAlignedToTrailingEdge = trailing
        }
        .onChange(of: client.resultSummary) { _, newValue in
            guard !newValue.isEmpty else { return }
            voice.speak(newValue)
            completionTask?.cancel()
            showSuccessMorph = true
            completionTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 2_600_000_000)
                if Task.isCancelled { return }
                showSuccessMorph = false
            }
        }
        .onChange(of: client.isRunning) { _, running in
            if !running && voice.continuousSession {
                Task {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                    await voice.resumeIfContinuous()
                }
            }
        }
        .background(
            Group {
                Button("") { NSApp.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
                Button("") {
                    if isExpanded {
                        collapseBar()
                    }
                }
                .keyboardShortcut(.escape, modifiers: [])
            }
            .opacity(0)
            .frame(width: 0, height: 0)
        )
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionRefreshHealth"))) { _ in
            Task {
                await client.checkHealth()
                await client.loadRoutines()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionToggleCommandBar"))) { _ in
            if isExpanded {
                collapseBar()
            } else {
                expandBar()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionExpandCommandBar"))) { _ in
            expandBar()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionPushToTalkDown"))) { _ in
            completionTask?.cancel()
            showSuccessMorph = false
            Task {
                await voice.startPushToTalk(
                    onTranscript: { text in prompt = text },
                    onFinalCommand: { command in
                        prompt = command
                        runVisual()
                    }
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionPushToTalkUp"))) { _ in
            voice.stopPushToTalk()
        }
        .task {
            await client.checkHealth()
            await client.loadRoutines()
            while !client.isBackendReachable {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { break }
                await client.checkHealth()
            }
            await client.loadRoutines()
        }
    }

    // MARK: - Phase 1 Companion Mode (Ambient Orb + Slide-Out Voice/Result Pill)

    private var companionBubble: some View {
        let listening = voice.isPushToTalk || voice.continuousSession
        let review = client.pendingReview
        let showReview = review != nil
        return HStack(alignment: showReview ? .top : .center, spacing: AvionLayout.captionSpacing) {
            if expandToLeft {
                if let review {
                    safetyGateCard(review, edge: .trailing)
                } else if let caption = companionCaption {
                    captionPill(caption, edge: .trailing, isListening: listening)
                }
            }

            CompanionOrb(
                isListening: listening,
                isRunning: client.isRunning,
                showSuccess: showSuccessMorph,
                onTap: { expandBar() }
            )
            .zIndex(1)
            .help("Click or press ⌥ Space to type · Hold ⌃⌥Space to speak")

            if !expandToLeft {
                if let review {
                    safetyGateCard(review, edge: .leading)
                } else if let caption = companionCaption {
                    captionPill(caption, edge: .leading, isListening: listening)
                }
            }
        }
        .frame(
            width: isReviewWide
                ? (AvionLayout.reviewWindowWidth - AvionLayout.shadowPadding * 2)
                : (isCaptionWide ? (AvionLayout.captionWindowWidth - AvionLayout.shadowPadding * 2) : nil),
            height: isReviewWide ? (AvionLayout.reviewWindowHeight - AvionLayout.shadowPadding * 2) : nil,
            alignment: showReview
                ? (expandToLeft ? .topTrailing : .topLeading)
                : (expandToLeft ? .trailing : .leading)
        )
        .padding(AvionLayout.shadowPadding)
    }

    private func safetyGateCard(_ review: ReviewRequest, edge: Edge) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text(review.actionSummary)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(review.reason)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Allow") {
                    client.resolveReview(allow: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.small)
                .keyboardShortcut(.defaultAction)

                Button("Cancel") {
                    client.resolveReview(allow: false)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: AvionLayout.reviewCardWidth, alignment: .leading)
        .modifier(FrostedBubbleModifier(liquidGlass: useLiquidGlass, cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .circular)
                .strokeBorder(Color.orange.opacity(0.32), lineWidth: 0.9)
                .padding(1)
        )
        .transition(
            .scale(scale: 0.92, anchor: edge == .trailing ? .topTrailing : .topLeading)
                .combined(with: .opacity)
        )
    }

    private func captionPill(_ caption: String, edge: Edge, isListening: Bool) -> some View {
        Text(caption)
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(isListening ? .head : .tail)
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .modifier(FrostedBubbleModifier(liquidGlass: useLiquidGlass, cornerRadius: AvionLayout.orbRadius))
            .transition(
                .scale(scale: 0.90, anchor: edge == .trailing ? .trailing : .leading)
                    .combined(with: .opacity)
            )
    }

    // MARK: - Expanded Typing Bar (Summoned by ⌥ Space or clicking the orb)

    private var morphingBarShell: some View {
        VStack(spacing: 0) {
            ZStack(alignment: expandToLeft ? .trailing : .leading) {
                commandBarControls
                    .frame(width: AvionLayout.barWidth - AvionLayout.orbDiameter - 23, height: AvionLayout.orbDiameter)
                    .padding(.leading, expandToLeft ? 14 : AvionLayout.orbDiameter + 9)
                    .padding(.trailing, expandToLeft ? AvionLayout.orbDiameter + 9 : 14)
                    .opacity(isBarOpen ? 1 : 0)
                    .allowsHitTesting(isBarOpen)

                barOrbAnchor
            }
            .frame(height: AvionLayout.orbDiameter)
            .frame(maxWidth: .infinity, alignment: expandToLeft ? .trailing : .leading)

            if isBarOpen && isDrawerExpanded {
                Divider().opacity(0.24)
                    .padding(.horizontal, 14)
                feedbackDrawer
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if isBarOpen && showQuickChips {
                Divider().opacity(0.20)
                    .padding(.horizontal, 14)
                quickChipsRow
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(
            width: isBarOpen ? AvionLayout.barWidth : AvionLayout.orbDiameter,
            alignment: expandToLeft ? .trailing : .leading
        )
        .modifier(FrostedBubbleModifier(
            liquidGlass: useLiquidGlass,
            cornerRadius: AvionLayout.orbRadius
        ))
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: isDrawerExpanded)
        .animation(.spring(response: 0.25, dampingFraction: 0.86), value: showQuickChips)
    }

    private var barOrbAnchor: some View {
        CompanionOrb(
            isListening: voice.isPushToTalk || voice.continuousSession,
            isRunning: client.isRunning,
            showSuccess: showSuccessMorph,
            onTap: {
                if isBarOpen {
                    showDiagnostics.toggle()
                } else {
                    expandBar()
                }
            }
        )
        .help(isBarOpen ? "\(statusLabel) — drag to move · click for diagnostics" : "Click or press ⌥ Space to type · Hold ⌃⌥Space to speak")
        .popover(isPresented: $showDiagnostics, arrowEdge: .bottom) {
            diagnosticsPopover
        }
    }

    private var commandBarControls: some View {
        HStack(spacing: 9) {

            if let badge = modeBadgeStyle, (client.isRunning || !client.resultSummary.isEmpty) {
                Text(badge.text)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(badge.color.opacity(0.82), in: Capsule())
            }

            TextField("Ask Avion or run a routine...", text: $prompt)
                .textFieldStyle(.plain)
                .font(.system(size: 15.5, weight: .regular))
                .focused($isPromptFocused)
                .onSubmit { runVisual() }

            if !prompt.isEmpty {
                Button {
                    prompt = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13.5))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear prompt")
            }

            Button {
                voice.speakReplies.toggle()
                if !voice.speakReplies { voice.stopSpeaking() }
            } label: {
                Image(systemName: voice.isSpeaking ? "waveform" : (voice.speakReplies ? "speaker.wave.2.fill" : "speaker.slash"))
                    .font(.system(size: 13.5))
                    .foregroundStyle(voice.isSpeaking ? .blue : (voice.speakReplies ? .primary : .secondary))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help(voice.speakReplies ? "Voice replies ON (click to mute)" : "Voice muted (click to enable)")

            Button {
                Task {
                    await voice.toggleListening(
                        onTranscript: { text in prompt = text },
                        onFinalCommand: { command in
                            prompt = command
                            runVisual()
                        }
                    )
                }
            } label: {
                Image(systemName: (voice.continuousSession || voice.isPushToTalk) ? "mic.fill" : "mic")
                    .font(.system(size: 14))
                    .foregroundStyle((voice.continuousSession || voice.isPushToTalk) ? .red : .secondary)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .help("Hands-free voice (or hold ⌃⌥Space to push-to-talk)")

            if hasCollapsibleOutput || client.isRunning {
                Button {
                    showOutputDrawer.toggle()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: showOutputDrawer ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(showOutputDrawer ? .primary : .secondary)
                            .frame(width: 22, height: 24)
                        if !showOutputDrawer && !client.resultSummary.isEmpty {
                            Circle()
                                .fill(Color.blue)
                                .frame(width: 5, height: 5)
                                .offset(x: -2, y: 4)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(showOutputDrawer ? "Hide output" : "Show output")
            }

            Button {
                showSettings.toggle()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .help("Settings")
            .popover(isPresented: $showSettings, arrowEdge: .bottom) {
                settingsPopover
            }

            if client.isRunning {
                Button {
                    voice.continuousSession = false
                    voice.stopListening()
                    Task { await client.stopTask() }
                } label: {
                    Image(systemName: "stop.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(.red)
                }
                .buttonStyle(.plain)
                .help("Stop")
            } else {
                Button {
                    runVisual()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.45) : Color.blue)
                }
                .buttonStyle(.plain)
                .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Run (Return)")
            }

            Button {
                collapseBar()
            } label: {
                Image(systemName: "minus.circle")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 24)
            }
            .buttonStyle(.plain)
            .help("Collapse to orb (Esc)")
        }
    }

    private var feedbackDrawer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let err = client.captureError ?? voice.voiceError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            }

            if showOutputDrawer && (!client.stepBadges.isEmpty || client.isRunning) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if client.isRunning {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(client.taskState)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .foregroundStyle(.blue)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(Color.blue.opacity(0.12), in: Capsule())
                        }
                        ForEach(client.stepBadges) { badge in
                            HStack(spacing: 4) {
                                Image(systemName: badge.icon)
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(badge.label)
                                    .font(.system(size: 10.5, weight: .medium))
                                    .lineLimit(1)
                                if let detail = badge.detail {
                                    Text(detail)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .foregroundStyle(badge.isError ? .red : (badge.isDone ? .green : .primary))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(
                                (badge.isError ? Color.red : (badge.isDone ? Color.green : Color.primary))
                                    .opacity(badge.isError || badge.isDone ? 0.13 : 0.065),
                                in: Capsule()
                            )
                        }
                    }
                }
            }

            if showOutputDrawer && !client.resultSummary.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Text(client.resultSummary)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 4) {
                        Button {
                            client.copyResultToClipboard()
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Copy result")

                        if !client.lastProvider.isEmpty {
                            Text(client.lastProvider.replacingOccurrences(of: "gemini-direct", with: "direct"))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let review = client.pendingReview {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.orange)
                        Text(review.actionSummary)
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                    }
                    Text(review.reason)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Allow") {
                            client.resolveReview(allow: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                        .keyboardShortcut(.defaultAction)

                        Button("Cancel") {
                            client.resolveReview(allow: false)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.orange.opacity(0.35), lineWidth: 0.8)
                )
            }

            if let pending = client.pendingPrompt {
                VStack(alignment: .leading, spacing: 6) {
                    Label(pending.question, systemImage: "questionmark.bubble")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    HStack(spacing: 6) {
                        TextField("Reply...", text: $replyText)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                        Button("Send") {
                            let ans = replyText
                            replyText = ""
                            Task { await client.respond(answer: ans) }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            }

            if showOutputDrawer, let target = client.groundTarget {
                HStack(spacing: 8) {
                    Label("\(target.label) (\(Int(target.logicalX)), \(Int(target.logicalY)))", systemImage: "scope")
                        .font(.caption.monospaced())
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Click") { client.executeGroundedClick() }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .controlSize(.small)
                }
            }

            if showOutputDrawer && showDebugLogs && !client.logs.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(client.logs.suffix(14)) { entry in
                            Text("\(entry.timestamp) [\(entry.kind)] \(entry.message)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(entry.kind == "error" ? .red : .secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 96)
                .padding(6)
                .background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var quickChipsRow: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(client.routines.prefix(6)) { routine in
                        quickChip(icon: "repeat", title: routine.name) {
                            prompt = routine.name
                            runVisual()
                        }
                    }
                    quickChip(icon: "battery.100", title: "battery") {
                        prompt = "battery"
                        runVisual()
                    }
                    quickChip(icon: "moon", title: "dark mode") {
                        prompt = "dark mode"
                        runVisual()
                    }
                    quickChip(icon: "list.bullet", title: "routines") {
                        prompt = "list routines"
                        runVisual()
                    }
                }
            }
        }
    }

    private func quickChip(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 9.5))
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.065), in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var diagnosticsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Avion Status")
                    .font(.headline)
                Spacer()
                Button("Refresh") {
                    Task {
                        await client.checkHealth()
                        await client.loadRoutines()
                    }
                }
                .controlSize(.small)
            }

            Divider()

            diagRow("Backend API (127.0.0.1:8765)", ok: client.isBackendReachable, detail: client.healthError)
            diagRow("Direct Gemini Vision", ok: client.health?.vision_direct == true, detail: client.health?.vision_direct == true ? "Bypassing NOCA router" : "No Keychain key")

            if let services = client.health?.services {
                Divider()
                ForEach(services.keys.sorted(), id: \.self) { key in
                    if let svc = services[key] {
                        diagRow("NOCA \(key)", ok: svc.ok, detail: svc.detail ?? svc.error)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 290)
    }

    private func diagRow(_ title: String, ok: Bool, detail: String?) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(ok ? .green : .red)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer()
        }
    }

    private var settingsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Quick Settings")
                .font(.headline)

            Toggle("Voice Replies", isOn: $voice.speakReplies)
            Toggle("Liquid Glass", isOn: $useLiquidGlass)
            Toggle("Show Quick Chips", isOn: $showQuickChips)
            Toggle("Show Debug Logs", isOn: $showDebugLogs)

            Divider()

            Button("Ask About Screen") {
                showSettings = false
                let q = prompt
                Task { await client.askAboutScreen(prompt: q) }
            }
            .buttonStyle(.plain)

            Button("Run in NOCA Sandbox") {
                showSettings = false
                let q = prompt
                Task { await client.startTask(query: q, approveTools: true) }
            }
            .buttonStyle(.plain)
            .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Button("Clear Active NOCA Tasks") {
                showSettings = false
                Task { await client.clearActiveTasks() }
            }
            .buttonStyle(.plain)

            Divider()

            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text("⌥ Space toggle")
                    Spacer()
                    Text("⌘Q quit")
                }
                Text("Hold ⌃⌥Space push-to-talk")
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 225)
    }

    private func runVisual() {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !client.isRunning else { return }
        prompt = ""
        showQuickChips = false
        if !showOutputDrawer {
            collapseBar()
        }
        Task { await client.runSmart(prompt: q) }
    }
}
