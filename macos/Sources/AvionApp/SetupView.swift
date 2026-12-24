import ApplicationServices
import AppKit
import AVFoundation
import CoreGraphics
import Speech
import SwiftUI

enum SetupStepStatus: Equatable {
    case pending
    case running
    case done
    case skipped(String)
    case failed(String)
}

struct SetupStepItem: Identifiable {
    let id: String
    let title: String
    var status: SetupStepStatus = .pending
}

@MainActor
final class SetupController: ObservableObject {
    @Published var currentStage: Int = 0
    @Published var geminiKey: String = ""
    @Published var nvidiaKey: String = ""
    @Published var installNoca: Bool = true
    @Published var installKokoro: Bool = true
    @Published var isInstalling: Bool = false
    @Published var installFailed: Bool = false
    @Published var installFinished: Bool = false
    @Published var logOutput: String = ""
    @Published var showLogs: Bool = false
    @Published var errorMessage: String?

    @Published var steps: [SetupStepItem] = [
        SetupStepItem(id: "keychain", title: "Save API keys to macOS Keychain"),
        SetupStepItem(id: "homebrew", title: "Check Homebrew"),
        SetupStepItem(id: "core_deps", title: "Install Python 3.12, Colima & Docker CLI"),
        SetupStepItem(id: "backend_venv", title: "Set up Python backend environment"),
        SetupStepItem(id: "kokoro", title: "Download offline voice (Kokoro-82M)"),
        SetupStepItem(id: "noca_cli", title: "Install NOCA CLI"),
        SetupStepItem(id: "noca_stack", title: "Configure NOCA router & sandbox"),
        SetupStepItem(id: "health_check", title: "Finalize setup"),
    ]

    @Published var hasAccessibility: Bool = false
    @Published var hasScreenRecording: Bool = false
    @Published var hasMicrophone: Bool = false
    @Published var hasSpeech: Bool = false

    private var process: Process?

    init() {
        refreshPermissions()
    }

    var hasExistingKeys: Bool {
        keychainHas(service: "noca-gemini-api-key") || keychainHas(service: "noca-nvidia-api-key")
    }

    private func keychainHas(service: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = ["find-generic-password", "-s", service]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    private func resolveBootstrapScript() -> String? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("scripts/bootstrap.zsh").path,
           FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dev = "\(home)/avion/macos/scripts/bootstrap.zsh"
        if FileManager.default.fileExists(atPath: dev) {
            return dev
        }
        return nil
    }

    private func resolveBackendSource() -> String? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("backend").path,
           FileManager.default.fileExists(atPath: "\(bundled)/requirements.txt") {
            return bundled
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let dev = "\(home)/avion/backend"
        if FileManager.default.fileExists(atPath: "\(dev)/requirements.txt") {
            return dev
        }
        return nil
    }

    func startInstall() {
        errorMessage = nil
        installFailed = false
        installFinished = false
        logOutput = ""
        for i in steps.indices {
            steps[i].status = .pending
        }

        let trimmedGemini = geminiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNvidia = nvidiaKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedGemini.isEmpty && trimmedNvidia.isEmpty && !hasExistingKeys {
            errorMessage = "Enter at least one API key (Google AI Studio or NVIDIA) to continue."
            return
        }

        guard let scriptPath = resolveBootstrapScript() else {
            errorMessage = "bootstrap.zsh not found inside Avion app bundle."
            return
        }

        currentStage = 1
        isInstalling = true

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
        proc.arguments = [scriptPath]

        var env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["DOCKER_HOST"] = "unix://\(home)/.colima/default/docker.sock"
        if !trimmedGemini.isEmpty { env["GEMINI_API_KEY"] = trimmedGemini }
        if !trimmedNvidia.isEmpty { env["NVIDIA_API_KEY"] = trimmedNvidia }
        env["SKIP_KOKORO"] = installKokoro ? "0" : "1"
        env["SKIP_NOCA"] = installNoca ? "0" : "1"
        if let backendSrc = resolveBackendSource() {
            env["AVION_BACKEND_SRC"] = backendSrc
        }
        proc.environment = env

        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        process = proc

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor [weak self] in
                self?.consumeOutput(chunk)
            }
        }

        proc.terminationHandler = { [weak self] finished in
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isInstalling = false
                self.process = nil
                if finished.terminationStatus == 0 {
                    self.installFinished = true
                    self.installFailed = false
                } else {
                    self.installFailed = true
                    self.showLogs = true
                }
            }
        }

        do {
            try proc.run()
        } catch {
            isInstalling = false
            installFailed = true
            errorMessage = "Could not launch bootstrap script: \(error.localizedDescription)"
        }
    }

    func cancelInstall() {
        if let proc = process, proc.isRunning {
            proc.terminate()
        }
        process = nil
        isInstalling = false
    }

    private func consumeOutput(_ chunk: String) {
        logOutput.append(chunk)
        if logOutput.count > 16000 {
            logOutput = String(logOutput.suffix(12000))
        }
        for rawLine in chunk.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            if line.hasPrefix("STEP:") {
                let parts = line.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= 3 else { continue }
                let id = parts[1]
                let state = parts[2]
                let detail = parts.count >= 4 ? parts[3] : ""
                guard let idx = steps.firstIndex(where: { $0.id == id }) else { continue }
                switch state {
                case "running": steps[idx].status = .running
                case "done": steps[idx].status = .done
                case "skipped": steps[idx].status = .skipped(detail)
                case "error": steps[idx].status = .failed(detail)
                default: break
                }
            }
        }
    }

    func refreshPermissions() {
        hasAccessibility = AXIsProcessTrusted()
        hasScreenRecording = CGPreflightScreenCaptureAccess()
        hasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        hasSpeech = SFSpeechRecognizer.authorizationStatus() == .authorized
    }

    func requestMicrophone() {
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
    }

    func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { [weak self] _ in
            Task { @MainActor in self?.refreshPermissions() }
        }
    }

    func requestAccessibility() {
        let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct SetupView: View {
    @StateObject private var controller = SetupController()
    let onComplete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(
                        LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                VStack(alignment: .leading, spacing: 2) {
                    Text("Welcome to Avion")
                        .font(.title2.bold())
                    Text(stageSubtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            Divider()

            Group {
                switch controller.currentStage {
                case 0: keysStage
                case 1: installStage
                case 2: permissionsStage
                default: readyStage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            Divider()

            footerBar
        }
        .padding(24)
        .frame(width: 540, height: 480)
    }

    private var stageSubtitle: String {
        switch controller.currentStage {
        case 0: return "Step 1 of 4 — Connect your API keys"
        case 1: return "Step 2 of 4 — Installing dependencies & NOCA"
        case 2: return "Step 3 of 4 — Grant macOS permissions"
        default: return "Step 4 of 4 — You're ready to fly"
        }
    }

    private var keysStage: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Keys are saved securely in your macOS Keychain — never written to disk.")
                .font(.caption)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Google AI Studio (Gemini) API Key").font(.callout.weight(.medium))
                    Spacer()
                    if let url = URL(string: "https://aistudio.google.com/apikey") {
                        Link("Get key ↗", destination: url).font(.caption)
                    }
                }
                SecureField(
                    controller.hasExistingKeys ? "Leave blank to keep saved Keychain key" : "AIza…",
                    text: $controller.geminiKey
                )
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("NVIDIA API Key").font(.callout.weight(.medium))
                    Spacer()
                    if let url = URL(string: "https://build.nvidia.com") {
                        Link("Get key ↗", destination: url).font(.caption)
                    }
                }
                SecureField(
                    controller.hasExistingKeys ? "Leave blank to keep saved Keychain key" : "nvapi-…",
                    text: $controller.nvidiaKey
                )
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("Install NOCA sandbox (Colima + Docker CLI + OpenShell)", isOn: $controller.installNoca)
                Toggle("Install offline neural voice (Kokoro-82M, ~354 MB)", isOn: $controller.installKokoro)
            }
            .font(.callout)
            .padding(.top, 4)

            if let err = controller.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var installStage: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(controller.steps) { step in
                HStack(spacing: 10) {
                    statusIcon(for: step.status)
                        .frame(width: 18)
                    Text(step.title)
                        .font(.callout)
                    Spacer()
                    statusLabel(for: step.status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            DisclosureGroup("Installer log", isExpanded: $controller.showLogs) {
                ScrollView {
                    Text(controller.logOutput.isEmpty ? "Waiting for output…" : controller.logOutput)
                        .font(.caption2.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 90)
                .padding(6)
                .background(Color.black.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(.top, 4)

            if let err = controller.errorMessage {
                Text(err).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private var permissionsStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enable these permissions so Avion can see your screen, click/type for you, and hear voice commands.")
                .font(.caption)
                .foregroundStyle(.secondary)

            permissionRow("Screen Recording", granted: controller.hasScreenRecording) {
                controller.requestScreenRecording()
            }
            permissionRow("Accessibility", granted: controller.hasAccessibility) {
                controller.requestAccessibility()
            }
            permissionRow("Microphone", granted: controller.hasMicrophone) {
                controller.requestMicrophone()
            }
            permissionRow("Speech Recognition", granted: controller.hasSpeech) {
                controller.requestSpeech()
            }

            Button("Refresh Status") {
                controller.refreshPermissions()
            }
            .controlSize(.small)
            .padding(.top, 4)
        }
        .onAppear { controller.refreshPermissions() }
    }

    private var readyStage: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Setup complete", systemImage: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)
            Text("Press ⌥ Space anywhere (or click the paperplane icon in your menu bar) to summon Avion.")
                .font(.callout)
            Text("You can re-run this setup wizard anytime from Menu Bar → Settings → Run Setup Wizard…")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var footerBar: some View {
        HStack {
            if controller.currentStage == 1 && controller.isInstalling {
                Button("Cancel") { controller.cancelInstall() }
            } else if controller.currentStage > 0 && controller.currentStage < 3 && !controller.isInstalling {
                Button("Back") { controller.currentStage -= 1 }
            }

            Spacer()

            switch controller.currentStage {
            case 0:
                Button("Install & Continue") {
                    controller.startInstall()
                }
                .buttonStyle(.borderedProminent)
            case 1:
                if controller.installFailed {
                    Button("Retry") { controller.startInstall() }
                        .buttonStyle(.borderedProminent)
                    Button("Skip to Permissions") { controller.currentStage = 2 }
                } else {
                    Button("Next") { controller.currentStage = 2 }
                        .buttonStyle(.borderedProminent)
                        .disabled(!controller.installFinished)
                }
            case 2:
                Button("Next") { controller.currentStage = 3 }
                    .buttonStyle(.borderedProminent)
            default:
                Button("Launch Avion") {
                    UserDefaults.standard.set(true, forKey: "avion.setupComplete")
                    onComplete()
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func statusIcon(for status: SetupStepStatus) -> some View {
        switch status {
        case .pending:
            Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 1.5).frame(width: 12, height: 12)
        case .running:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .skipped:
            Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        }
    }

    private func statusLabel(for status: SetupStepStatus) -> Text {
        switch status {
        case .pending: return Text("Waiting")
        case .running: return Text("Installing…")
        case .done: return Text("Done")
        case .skipped(let reason): return Text(reason.isEmpty ? "Skipped" : reason)
        case .failed(let reason): return Text(reason.isEmpty ? "Failed" : reason).foregroundStyle(.red)
        }
    }

    private func permissionRow(_ title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? .green : .orange)
            Text(title).font(.callout)
            Spacer()
            Button(granted ? "Granted" : "Open Settings…", action: action)
                .controlSize(.small)
                .disabled(granted)
        }
        .padding(.vertical, 4)
    }
}
