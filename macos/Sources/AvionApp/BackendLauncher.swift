import Foundation

@MainActor
final class BackendLauncher {
    private var uvicornProcess: Process?
    private let home = FileManager.default.homeDirectoryForCurrentUser.path

    private var appSupportDir: String {
        "\(home)/Library/Application Support/Avion"
    }

    private var logsDir: String {
        "\(home)/Library/Logs/Avion"
    }

    private var backendDir: String {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("backend").path,
           FileManager.default.fileExists(atPath: "\(bundled)/app/main.py") {
            return bundled
        }
        return "\(home)/avion/backend"
    }

    private var uvicornBinary: String {
        let bundledVenv = "\(appSupportDir)/backend-venv/bin/uvicorn"
        if FileManager.default.isExecutableFile(atPath: bundledVenv) {
            return bundledVenv
        }
        return "\(home)/avion/backend/.venv/bin/uvicorn"
    }

    private var startNocaScript: String? {
        let local = "\(home)/.local/bin/start-noca.zsh"
        if FileManager.default.fileExists(atPath: local) {
            return local
        }
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("scripts/start-noca.zsh").path,
           FileManager.default.fileExists(atPath: bundled) {
            return bundled
        }
        return nil
    }

    func ensureRunning() async {
        ensureDirectories()

        if await isHealthy() {
            notifyHealthRefresh()
            startNocaIfNeeded()
            return
        }

        killExistingUvicorn()
        try? await Task.sleep(nanoseconds: 250_000_000)

        startUvicorn()
        startNocaIfNeeded()

        for _ in 0..<40 {
            try? await Task.sleep(nanoseconds: 400_000_000)
            if await isHealthy() {
                notifyHealthRefresh()
                return
            }
        }
        notifyHealthRefresh()
    }

    func restart() async {
        stop()
        killExistingUvicorn()
        try? await Task.sleep(nanoseconds: 400_000_000)
        await ensureRunning()
    }

    func stop() {
        if let proc = uvicornProcess, proc.isRunning {
            proc.terminate()
        }
        uvicornProcess = nil
    }

    private func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: appSupportDir, withIntermediateDirectories: true)
        try? fm.createDirectory(atPath: logsDir, withIntermediateDirectories: true)
    }

    private func notifyHealthRefresh() {
        NotificationCenter.default.post(name: NSNotification.Name("AvionRefreshHealth"), object: nil)
    }

    private func killExistingUvicorn() {
        let pkill = Process()
        pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        pkill.arguments = ["-f", "uvicorn app.main:app"]
        pkill.standardOutput = FileHandle.nullDevice
        pkill.standardError = FileHandle.nullDevice
        try? pkill.run()
        pkill.waitUntilExit()
    }

    private func startNocaIfNeeded() {
        guard let script = startNocaScript else { return }
        let homeCopy = home
        let logPath = "\(logsDir)/avion-noca.log"
        Task.detached {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = [script]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = "\(homeCopy)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(env["PATH"] ?? "/usr/bin:/bin")"
            env["DOCKER_HOST"] = "unix://\(homeCopy)/.colima/default/docker.sock"
            proc.environment = env
            FileManager.default.createFile(atPath: logPath, contents: nil)
            if let fh = try? FileHandle(forWritingTo: URL(fileURLWithPath: logPath)) {
                proc.standardOutput = fh
                proc.standardError = fh
            }
            try? proc.run()
            proc.waitUntilExit()
            await MainActor.run {
                NotificationCenter.default.post(name: NSNotification.Name("AvionRefreshHealth"), object: nil)
            }
        }
    }

    private func startUvicorn() {
        let uvicornBin = uvicornBinary
        guard FileManager.default.isExecutableFile(atPath: uvicornBin) else { return }

        let proc = Process()
        proc.currentDirectoryURL = URL(fileURLWithPath: backendDir)
        proc.executableURL = URL(fileURLWithPath: uvicornBin)
        proc.arguments = ["app.main:app", "--host", "127.0.0.1", "--port", "8765"]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:\(env["PATH"] ?? "/usr/bin:/bin")"
        env["DOCKER_HOST"] = "unix://\(home)/.colima/default/docker.sock"
        env["AVION_DATA_DIR"] = appSupportDir
        env["AVION_API_TOKEN"] = AvionAuth.token
        proc.environment = env

        let logURL = URL(fileURLWithPath: "\(logsDir)/avion-backend.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        if let fh = try? FileHandle(forWritingTo: logURL) {
            proc.standardOutput = fh
            proc.standardError = fh
        }
        try? proc.run()
        uvicornProcess = proc
    }

    private func isHealthy() async -> Bool {
        guard let url = URL(string: "http://127.0.0.1:8765/health") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.0
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { return false }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let ok = obj["ok"] as? Bool {
                return ok
            }
            return true
        } catch {
            return false
        }
    }
}
