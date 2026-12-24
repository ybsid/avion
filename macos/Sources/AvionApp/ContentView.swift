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

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        if liquidGlass {
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular.interactive(), in: shape)
            } else {
                content
                    .background(.ultraThinMaterial, in: shape)
                    .clipShape(shape)
                    .overlay(
                        shape.stroke(
                            LinearGradient(
                                colors: [Color.white.opacity(0.32), Color.white.opacity(0.08)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 0.9
                        )
                    )
            }
        } else {
            content
                .background(Color(nsColor: .windowBackgroundColor), in: shape)
                .clipShape(shape)
                .overlay(
                    shape.stroke(Color.primary.opacity(0.14), lineWidth: 0.8)
                )
        }
    }
}

struct ContentView: View {
    @StateObject private var client = AvionClient()
    @StateObject private var voice = VoiceService()
    @AppStorage("avion.liquidGlass") private var useLiquidGlass: Bool = true
    @State private var prompt: String = ""
    @State private var replyText: String = ""
    @State private var showDetails: Bool = false

    private var hasFeedback: Bool {
        !client.resultSummary.isEmpty ||
        client.pendingPrompt != nil ||
        client.captureError != nil ||
        voice.voiceError != nil ||
        client.groundTarget != nil
    }

    var body: some View {
        VStack(spacing: 10) {
            // Compact floating command pill
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary.opacity(0.6))
                    .frame(width: 16, height: 22)
                    .overlay(WindowDragHandle())
                    .help("Drag Avion anywhere")

                Circle()
                    .fill(client.isRunning ? Color.orange : (client.health?.ok == true ? Color.green : Color.red))
                    .frame(width: 8, height: 8)
                    .help(client.taskState)

                TextField("Ask Avion or say a command...", text: $prompt)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16, weight: .regular))
                    .onSubmit {
                        runVisual()
                    }

                if !prompt.isEmpty {
                    Button {
                        prompt = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                    .help("Clear prompt")
                }

                Button {
                    voice.speakReplies.toggle()
                    if !voice.speakReplies {
                        voice.stopSpeaking()
                    }
                } label: {
                    Image(systemName: voice.isSpeaking ? "waveform" : (voice.speakReplies ? "speaker.wave.2.fill" : "speaker.slash"))
                        .font(.system(size: 14))
                        .foregroundStyle(voice.isSpeaking ? .blue : (voice.speakReplies ? .primary : .secondary))
                }
                .buttonStyle(.plain)
                .help(voice.speakReplies ? "Natural voice ON (click to mute)" : "Voice muted (click to enable)")

                Button {
                    Task {
                        await voice.toggleListening(
                            onTranscript: { text in
                                prompt = text
                            },
                            onFinalCommand: { command in
                                prompt = command
                                runVisual()
                            }
                        )
                    }
                } label: {
                    Image(systemName: voice.continuousSession ? "mic.fill" : "mic")
                        .font(.system(size: 15))
                        .foregroundStyle(voice.continuousSession ? .red : .secondary)
                }
                .buttonStyle(.plain)
                .help("Live voice → Auto-Act (stops after 1.2s pause)")

                if client.isRunning {
                    Button {
                        voice.continuousSession = false
                        voice.stopListening()
                        Task { await client.stopTask() }
                    } label: {
                        Image(systemName: "stop.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                } else {
                    Button {
                        runVisual()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(.blue)
                    }
                    .buttonStyle(.plain)
                    .disabled(prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Auto-Act visually (Return)")
                }

                Button {
                    showDetails.toggle()
                } label: {
                    Image(systemName: showDetails ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Toggle details")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            if hasFeedback || client.isRunning || showDetails {
                Divider().opacity(0.35)

                VStack(alignment: .leading, spacing: 8) {
                    if let err = client.captureError ?? voice.voiceError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    if client.isRunning {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(client.logs.last?.message ?? client.taskState)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    if !client.resultSummary.isEmpty {
                        HStack(alignment: .top) {
                            Text(client.resultSummary)
                                .font(.callout)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button { client.copyResultToClipboard() } label: {
                                Image(systemName: "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.borderless)
                        }
                    }

                    if let pending = client.pendingPrompt {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(pending.question).font(.caption).foregroundStyle(.orange)
                            HStack {
                                TextField("Reply...", text: $replyText)
                                    .textFieldStyle(.roundedBorder)
                                Button("Send") {
                                    let ans = replyText
                                    replyText = ""
                                    Task { await client.respond(answer: ans) }
                                }
                            }
                        }
                    }

                    if let target = client.groundTarget {
                        HStack {
                            Label("\(target.label) (\(Int(target.logicalX)), \(Int(target.logicalY)))", systemImage: "scope")
                                .font(.caption.monospaced())
                                .foregroundStyle(.red)
                            Spacer()
                            Button("Click") { client.executeGroundedClick() }
                                .buttonStyle(.borderedProminent)
                                .tint(.red)
                                .controlSize(.small)
                        }
                    }

                    if showDetails {
                        HStack(spacing: 8) {
                            Button("Ask Screen") {
                                let q = prompt
                                Task { await client.askAboutScreen(prompt: q) }
                            }
                            .controlSize(.small)
                            Button("Terminal/Browser") {
                                let q = prompt
                                Task { await client.startTask(query: q, approveTools: true) }
                            }
                            .controlSize(.small)
                            Button("Clear Active") {
                                Task { await client.clearActiveTasks() }
                            }
                            .controlSize(.small)
                            Toggle("Speak", isOn: $voice.speakReplies)
                                .font(.caption)
                            Toggle("Glass", isOn: $useLiquidGlass)
                                .font(.caption)
                            Spacer()
                            Text("⌥ Space")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }

                        if !client.logs.isEmpty {
                            ScrollView {
                                LazyVStack(alignment: .leading, spacing: 2) {
                                    ForEach(client.logs.suffix(12)) { entry in
                                        Text("\(entry.timestamp) [\(entry.kind)] \(entry.message)")
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(entry.kind == "error" ? .red : .secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .frame(maxHeight: 110)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
            }
        }
        .frame(width: 580)
        .modifier(AvionSurfaceModifier(liquidGlass: useLiquidGlass))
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
            Task { await client.checkHealth() }
        }
        .task {
            await client.checkHealth()
            while client.health?.ok != true {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if Task.isCancelled { break }
                await client.checkHealth()
            }
        }
    }

    private func runVisual() {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !client.isRunning else { return }
        prompt = ""
        Task { await client.runSmart(prompt: q) }
    }
}
