import AppKit
import SwiftUI

struct WindowDragHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}

private struct AvionSurfaceModifier: ViewModifier {
    let liquidGlass: Bool
    let isCompact: Bool

    func body(content: Content) -> some View {
        // Use a true semicircle Capsule when single-row so edges are perfectly uniform,
        // and RoundedRectangle with strokeBorder (never clipped) when expanded.
        let radius: CGFloat = isCompact ? 26 : 20
        let shape = RoundedRectangle(cornerRadius: radius, style: .circular)
        if liquidGlass {
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular.interactive(), in: shape)
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75)
                    )
                    .padding(1)
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .clipShape(shape)
                    .overlay(
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.30), Color.white.opacity(0.10)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.8
                        )
                    )
                    .padding(1)
            }
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .clipShape(shape)
                .overlay(
                    shape.strokeBorder(Color.primary.opacity(0.16), lineWidth: 0.8)
                )
                .padding(1)
        }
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
    @State private var showDiagnostics: Bool = false
    @State private var showSettings: Bool = false
    @State private var showQuickChips: Bool = false
    @State private var showOutputDrawer: Bool = false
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
        client.pendingReview != nil ||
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
        hasUrgentFeedback || (showOutputDrawer && (hasCollapsibleOutput || client.isRunning))
    }

    var body: some View {
        VStack(spacing: 0) {
            commandBar
                .padding(.horizontal, 16)
                .padding(.vertical, 11)

            if isDrawerExpanded {
                Divider().opacity(0.28)
                    .padding(.horizontal, 12)
                feedbackDrawer
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 12)
            } else if showQuickChips {
                Divider().opacity(0.22)
                    .padding(.horizontal, 12)
                quickChipsRow
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
            }
        }
        .frame(width: 580)
        .modifier(AvionSurfaceModifier(liquidGlass: useLiquidGlass, isCompact: !isDrawerExpanded && !showQuickChips))
        .animation(.spring(response: 0.28, dampingFraction: 0.86), value: isDrawerExpanded)
        .animation(.spring(response: 0.25, dampingFraction: 0.88), value: showQuickChips)
        .animation(.easeInOut(duration: 0.2), value: client.stepBadges.count)
        .onChange(of: client.resultSummary) { _, newValue in
            if !newValue.isEmpty { voice.speak(newValue) }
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
            Button("") { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
                .opacity(0)
                .frame(width: 0, height: 0)
        )
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionRefreshHealth"))) { _ in
            Task {
                await client.checkHealth()
                await client.loadRoutines()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("AvionPushToTalkDown"))) { _ in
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

    private var commandBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary.opacity(0.45))
                .frame(width: 14, height: 22)
                .overlay(WindowDragHandle())
                .help("Drag Avion anywhere")

            Button {
                showDiagnostics.toggle()
            } label: {
                StatusOrb(color: statusColor, isPulsing: client.isRunning || voice.continuousSession || voice.isPushToTalk)
            }
            .buttonStyle(.plain)
            .help("\(statusLabel) — click for diagnostics")
            .popover(isPresented: $showDiagnostics, arrowEdge: .bottom) {
                diagnosticsPopover
            }

            if let badge = modeBadgeStyle, (client.isRunning || !client.resultSummary.isEmpty) {
                Text(badge.text)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(badge.color.opacity(0.75), in: Capsule())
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
                        .foregroundStyle(.secondary.opacity(0.75))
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
                    .foregroundStyle(voice.isSpeaking ? .blue : (voice.speakReplies ? .primary.opacity(0.85) : .secondary.opacity(0.7)))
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
                    .foregroundStyle((voice.continuousSession || voice.isPushToTalk) ? .red : .secondary.opacity(0.85))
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
                if !isDrawerExpanded && !client.isRunning {
                    showQuickChips.toggle()
                    if showQuickChips {
                        Task { await client.loadRoutines() }
                    }
                } else {
                    showSettings.toggle()
                }
            } label: {
                Image(systemName: showQuickChips && !isDrawerExpanded && !client.isRunning ? "sparkles" : "gearshape")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary.opacity(0.85))
                    .frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Settings…") { showSettings = true }
            }
            .help("Quick routines & settings")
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
                .keyboardShortcut(.cancelAction)
                .help("Stop (Esc)")
            } else {
                Button {
                    runVisual()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 21))
                        .foregroundStyle(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.35) : Color.blue)
                }
                .buttonStyle(.plain)
                .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .help("Run (Return)")
            }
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
                            .foregroundStyle(badge.isError ? .red : (badge.isDone ? .green : .primary.opacity(0.85)))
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
                        .foregroundStyle(.primary.opacity(0.92))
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
                                .foregroundStyle(.secondary.opacity(0.75))
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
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
            Spacer(minLength: 4)
            Button {
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Open settings")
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
        .frame(width: 220)
    }

    private func runVisual() {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !client.isRunning else { return }
        prompt = ""
        showQuickChips = false
        Task { await client.runSmart(prompt: q) }
    }
}
