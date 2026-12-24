import Foundation
import SwiftUI

@MainActor
final class AvionClient: ObservableObject {
    @Published var baseURL: String = "http://127.0.0.1:8765"
    @Published var health: HealthResponse?
    @Published var healthError: String?

    @Published var currentTaskID: String?
    @Published var taskState: String = "idle"
    @Published var isRunning: Bool = false
    @Published var pendingPrompt: PendingPrompt?
    @Published var resultSummary: String = ""
    @Published var resultFacts: [String] = []
    @Published var toolOutputs: [String] = []
    @Published var latestFrame: CapturedFrame?
    @Published var groundTarget: GroundTarget?
    @Published var captureError: String?
    @Published var isCapturing: Bool = false
    @Published var isClearing: Bool = false
    private var visualCancelled: Bool = false
    @Published var historyItems: [HistoryItem] = []
    @Published var logs: [LogEntry] = []

    private var wsTask: URLSessionWebSocketTask?
    private var receiveLoopTask: Task<Void, Never>?

    private var timeStamp: String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: Date())
    }

    private func appendLog(_ kind: String, _ message: String) {
        logs.append(LogEntry(timestamp: timeStamp, kind: kind, message: message))
        if logs.count > 200 {
            logs.removeFirst(logs.count - 200)
        }
    }

    func checkHealth() async {
        guard let url = URL(string: "\(baseURL)/health") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            health = try JSONDecoder().decode(HealthResponse.self, from: data)
            healthError = nil
        } catch {
            health = nil
            healthError = error.localizedDescription
        }
    }

    func startTask(query: String, approveTools: Bool) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "\(baseURL)/tasks") else { return }

        disconnectWebSocket()
        pendingPrompt = nil
        resultSummary = ""
        resultFacts.removeAll()
        toolOutputs.removeAll()
        logs.removeAll()
        taskState = "starting"
        isRunning = true

        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["query": trimmed, "approve_tools": approveTools]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? "request failed"
                taskState = "failed"
                isRunning = false
                appendLog("error", text)
                return
            }
            let started = try JSONDecoder().decode(StartTaskResponse.self, from: data)
            currentTaskID = started.task_id
            appendLog("task", "Started \(started.task_id)")
            connectWebSocket(taskID: started.task_id)
        } catch {
            taskState = "failed"
            isRunning = false
            appendLog("error", error.localizedDescription)
        }
    }

    func stopTask() async {
        if taskState.hasPrefix("loop") {
            visualCancelled = true
            appendLog("control", "Visual loop cancel requested")
            return
        }
        guard let taskID = currentTaskID,
              let url = URL(string: "\(baseURL)/tasks/\(taskID)/stop") else { return }
        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        appendLog("control", "Stop requested for \(taskID)")
        do {
            _ = try await URLSession.shared.data(for: req)
        } catch {
            appendLog("error", "Stop failed: \(error.localizedDescription)")
        }
    }

    func respond(answer: String) async {
        guard let taskID = currentTaskID,
              let prompt = pendingPrompt,
              let url = URL(string: "\(baseURL)/tasks/\(taskID)/respond") else { return }
        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body = ["request_id": prompt.id, "answer": answer]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            _ = try await URLSession.shared.data(for: req)
            appendLog("reply", answer)
            pendingPrompt = nil
        } catch {
            appendLog("error", "Reply failed: \(error.localizedDescription)")
        }
    }

    private func connectWebSocket(taskID: String) {
        let wsURLString = AvionAuth.appendTokenQuery(
            to: baseURL
                .replacingOccurrences(of: "http://", with: "ws://")
                .replacingOccurrences(of: "https://", with: "wss://")
                + "/ws/tasks/\(taskID)"
        )
        guard let url = URL(string: wsURLString) else { return }

        let task = URLSession.shared.webSocketTask(with: url)
        wsTask = task
        task.resume()

        receiveLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await task.receive()
                    guard let self else { break }
                    if case .string(let text) = msg {
                        self.handleWSMessage(text)
                    }
                } catch {
                    if !Task.isCancelled {
                        await MainActor.run {
                            self?.isRunning = false
                            self?.appendLog("ws", "Disconnected")
                        }
                    }
                    break
                }
            }
        }
    }

    private func handleWSMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "status":
            guard let payload = obj["data"] as? [String: Any] else { return }
            let state = (payload["state"] as? String) ?? (payload["status"] as? String) ?? "running"
            taskState = state
            if let reqs = payload["requests"] as? [[String: Any]] {
                if let pending = reqs.first(where: { ($0["status"] as? String) == "pending" }),
                   let id = pending["id"] as? String,
                   let p = pending["payload"] as? [String: Any],
                   let q = p["question"] as? String {
                    pendingPrompt = PendingPrompt(id: id, question: q)
                } else {
                    pendingPrompt = nil
                }
            }
            if let steps = payload["steps"] as? [[String: Any]] {
                var facts: [String] = []
                var outputs: [String] = []
                var summaries: [String] = []
                for step in steps {
                    if let out = step["output"] as? [String: Any] {
                        if let c = out["conclusion"] as? String, !c.isEmpty {
                            summaries.append(c)
                        }
                        if let f = out["facts"] as? [String] {
                            for item in f {
                                let cleaned = cleanFact(item)
                                if !cleaned.isEmpty && !facts.contains(cleaned) {
                                    facts.append(cleaned)
                                }
                            }
                        }
                    }
                    if let obs = step["observations"] as? [[String: Any]] {
                        for item in obs {
                            if let res = item["result"] as? [String: Any],
                               let raw = res["output"] as? String,
                               !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                                if !outputs.contains(trimmedRaw) {
                                    outputs.append(trimmedRaw)
                                }
                            }
                        }
                    }
                }
                if !summaries.isEmpty {
                    resultSummary = summaries.joined(separator: "\n\n")
                }
                resultFacts = facts
                toolOutputs = outputs
            }
            if let final = payload["final"] as? [String: Any],
               let conclusion = final["conclusion"] as? String {
                if resultSummary.isEmpty {
                    resultSummary = conclusion
                }
                appendLog("final", conclusion)
            }
        case "event":
            guard let ev = obj["data"] as? [String: Any],
                  let d = ev["data"] as? [String: Any] else { return }
            let eventName = (d["event"] as? String) ?? (ev["kind"] as? String) ?? "event"
            let tool = (d["tool"] as? String).map { " [\($0)]" } ?? ""
            let phase = (d["phase"] as? String).map { "\($0): " } ?? ""
            appendLog("event", "\(phase)\(eventName)\(tool)")
        case "done":
            let state = (obj["state"] as? String) ?? "done"
            taskState = state
            isRunning = false
            appendLog("done", "Finished (\(state))")
            disconnectWebSocket()
            Task { await loadHistory() }
        case "error":
            appendLog("error", (obj["message"] as? String) ?? "unknown error")
        default:
            break
        }
    }


    func captureScreen() async {
        isCapturing = true
        captureError = nil
        defer { isCapturing = false }
        do {
            let frame = try await ScreenCaptureService.captureMainDisplay()
            latestFrame = frame
            appendLog("screen", "Captured \(frame.pixelWidth)×\(frame.pixelHeight) (\(frame.sizeKB) KB) from \(Int(frame.logicalWidth))×\(Int(frame.logicalHeight))")
        } catch {
            captureError = error.localizedDescription
            appendLog("error", "Capture failed: \(error.localizedDescription)")
        }
    }


    func askAboutScreen(prompt: String) async {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let question = q.isEmpty ? "Briefly describe what is visible on this macOS screen." : q

        isCapturing = true
        captureError = nil
        if latestFrame == nil {
            do {
                let frame = try await ScreenCaptureService.captureMainDisplay()
                latestFrame = frame
                appendLog("screen", "Captured \(frame.pixelWidth)×\(frame.pixelHeight) (\(frame.sizeKB) KB)")
            } catch {
                isCapturing = false
                captureError = error.localizedDescription
                appendLog("error", "Capture failed: \(error.localizedDescription)")
                return
            }
        }
        isCapturing = false

        guard let frame = latestFrame,
              let url = URL(string: "\(baseURL)/vision/ask") else { return }

        isRunning = true
        taskState = "vision"
        resultSummary = ""
        resultFacts = []
        toolOutputs = []
        appendLog("vision", "Sending \(frame.pixelWidth)×\(frame.pixelHeight) frame to noca/vision...")

        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "prompt": question,
            "image_base64": frame.jpegData.base64EncodedString(),
            "model": "noca/vision",
            "logical_width": frame.logicalWidth,
            "logical_height": frame.logicalHeight,
            "pixel_width": frame.pixelWidth,
            "pixel_height": frame.pixelHeight,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? "vision request failed"
                taskState = "failed"
                isRunning = false
                appendLog("error", text)
                return
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let answer = (obj["answer"] as? String) ?? "(empty response)"
                let model = (obj["model"] as? String) ?? "noca/general"
                resultSummary = answer
                taskState = "completed"
                appendLog("vision", "Response from \(model)")
                await loadHistory()
            }
        } catch {
            taskState = "failed"
            appendLog("error", "Vision failed: \(error.localizedDescription)")
        }
        isRunning = false
    }


    func loadHistory() async {
        guard let url = URL(string: "\(baseURL)/history?limit=20") else { return }
        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let res = try JSONDecoder().decode(HistoryResponse.self, from: data)
            historyItems = res.items
        } catch {
            // ignore silently on refresh
        }
    }

    func clearActiveTasks() async {
        guard let url = URL(string: "\(baseURL)/tasks/clear-active") else { return }
        isClearing = true
        defer { isClearing = false }
        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let stopped = obj["stopped"] as? [String] {
                if stopped.isEmpty {
                    appendLog("control", "No active tasks to clear")
                } else {
                    appendLog("control", "Stopped: \(stopped.joined(separator: ", "))")
                    disconnectWebSocket()
                    isRunning = false
                    pendingPrompt = nil
                    taskState = "stopped"
                }
            }
            await loadHistory()
        } catch {
            appendLog("error", "Clear failed: \(error.localizedDescription)")
        }
    }

    private func cleanFact(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"\s*\(obs-[a-f0-9]+\)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func copyResultToClipboard() {
        var parts: [String] = []
        if !resultSummary.isEmpty { parts.append(resultSummary) }
        if !resultFacts.isEmpty { parts.append(resultFacts.map { "• \($0)" }.joined(separator: "\n")) }
        if !toolOutputs.isEmpty { parts.append(toolOutputs.joined(separator: "\n\n")) }
        let combined = parts.joined(separator: "\n\n")
        guard !combined.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(combined, forType: .string)
        appendLog("ui", "Copied result to clipboard")
    }


    func groundTarget(prompt: String) async {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            appendLog("error", "Enter a UI element name in the prompt box first.")
            return
        }

        isCapturing = true
        captureError = nil
        groundTarget = nil
        if latestFrame == nil {
            do {
                let frame = try await ScreenCaptureService.captureMainDisplay()
                latestFrame = frame
            } catch {
                isCapturing = false
                captureError = error.localizedDescription
                appendLog("error", "Capture failed: \(error.localizedDescription)")
                return
            }
        }
        isCapturing = false

        guard let frame = latestFrame,
              let url = URL(string: "\(baseURL)/vision/ground") else { return }

        isRunning = true
        taskState = "grounding"
        appendLog("ground", "Locating '\(q)' via noca/vision...")

        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "prompt": q,
            "image_base64": frame.jpegData.base64EncodedString(),
            "model": "noca/vision",
            "logical_width": frame.logicalWidth,
            "logical_height": frame.logicalHeight,
            "pixel_width": frame.pixelWidth,
            "pixel_height": frame.pixelHeight,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let text = String(data: data, encoding: .utf8) ?? "grounding failed"
                taskState = "failed"
                appendLog("error", text)
                isRunning = false
                return
            }
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               (obj["found"] as? Bool) == true,
               let xNorm = obj["x_norm"] as? Double,
               let yNorm = obj["y_norm"] as? Double,
               let lx = obj["logical_x"] as? Double,
               let ly = obj["logical_y"] as? Double {
                let label = (obj["label"] as? String) ?? q
                groundTarget = GroundTarget(
                    label: label,
                    xNorm: xNorm,
                    yNorm: yNorm,
                    logicalX: lx,
                    logicalY: ly
                )
                taskState = "grounded"
                appendLog("ground", "Found '\(label)' at (\(Int(lx)), \(Int(ly))) pt")
            } else {
                taskState = "idle"
                appendLog("ground", "Target not found on screen")
            }
        } catch {
            taskState = "failed"
            appendLog("error", "Ground failed: \(error.localizedDescription)")
        }
        isRunning = false
    }

    func executeGroundedClick() {
        guard let target = groundTarget else { return }
        do {
            let pt = CGPoint(x: target.logicalX, y: target.logicalY)
            ClickOverlay.flash(at: pt)
            try ActionExecutor.click(at: pt)
            appendLog("click", "Clicked '\(target.label)' at (\(Int(target.logicalX)), \(Int(target.logicalY)))")
            groundTarget = nil
            taskState = "clicked"
        } catch {
            captureError = error.localizedDescription
            appendLog("error", error.localizedDescription)
        }
    }


    func runVisualLoop(goal: String, maxSteps: Int = 8) async {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "\(baseURL)/vision/step") else { return }

        // Release keyboard focus so CGEvent hotkeys/typing hit the target app, not Avion's TextField.
        AppDelegate.yieldFocusToLastApp()
        try? await Task.sleep(nanoseconds: 120_000_000)

        visualCancelled = false
        isRunning = true
        resultSummary = ""
        resultFacts = []
        toolOutputs = []
        groundTarget = nil
        captureError = nil
        var history: [String] = []

        for step in 1...maxSteps {
            if visualCancelled || Task.isCancelled {
                taskState = "stopped"
                appendLog("loop", "Cancelled at step \(step)")
                break
            }

            taskState = "step \(step)/\(maxSteps)"
            let frame: CapturedFrame
            do {
                frame = try await ScreenCaptureService.captureMainDisplay()
                latestFrame = frame
            } catch {
                captureError = error.localizedDescription
                taskState = "failed"
                appendLog("error", "Capture failed: \(error.localizedDescription)")
                break
            }

            var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: Any] = [
                "goal": trimmed,
                "image_base64": frame.jpegData.base64EncodedString(),
                "history": history,
                "model": "noca/vision",
                "logical_width": frame.logicalWidth,
                "logical_height": frame.logicalHeight,
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)

            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                taskState = "failed"
                appendLog("error", "Step \(step): vision/step request failed")
                break
            }

            let thought = (obj["thought"] as? String) ?? ""
            if !thought.isEmpty {
                appendLog("think", "S\(step): \(thought)")
            }

            let actions: [[String: Any]]
            if let batch = obj["actions"] as? [[String: Any]], !batch.isEmpty {
                actions = batch
            } else if obj["action"] is String {
                actions = [obj]
            } else {
                taskState = "failed"
                appendLog("error", "Step \(step): empty action batch")
                break
            }

            for item in actions {
                if visualCancelled || Task.isCancelled {
                    taskState = "stopped"
                    appendLog("loop", "Cancelled mid-batch")
                    isRunning = false
                    return
                }
                guard let action = item["action"] as? String else { continue }
                do {
                    switch action {
                    case "click":
                        let lx = (item["logical_x"] as? Double) ?? 0
                        let ly = (item["logical_y"] as? Double) ?? 0
                        let xn = (item["x_norm"] as? Double) ?? 0
                        let yn = (item["y_norm"] as? Double) ?? 0
                        let label = (item["label"] as? String) ?? "target"
                        groundTarget = GroundTarget(label: label, xNorm: xn, yNorm: yn, logicalX: lx, logicalY: ly)
                        let pt = CGPoint(x: lx, y: ly)
                        ClickOverlay.flash(at: pt)
                        try ActionExecutor.click(at: pt)
                        let note = "click '\(label)' at (\(Int(lx)), \(Int(ly)))"
                        history.append(note)
                        appendLog("click", "S\(step): \(note)")
                    case "type":
                        let txt = (item["text"] as? String) ?? ""
                        let enter = (item["press_enter"] as? Bool) ?? false
                        try ActionExecutor.typeText(txt, pressEnter: enter)
                        let note = "type '\(txt)'\(enter ? " + Enter" : "")"
                        history.append(note)
                        appendLog("type", "S\(step): \(note)")
                    case "hotkey":
                        let keys = (item["keys"] as? [String]) ?? []
                        try ActionExecutor.pressHotkey(keys)
                        let note = "hotkey \(keys.joined(separator: "+"))"
                        history.append(note)
                        appendLog("key", "S\(step): \(note)")
                    case "scroll":
                        let dy = Int32((item["dy"] as? Double) ?? -250)
                        try ActionExecutor.scroll(dy: dy)
                        let note = "scroll dy=\(dy)"
                        history.append(note)
                        appendLog("scroll", "S\(step): \(note)")
                    case "wait":
                        let secs = min(2.0, max(0.15, (item["seconds"] as? Double) ?? 0.35))
                        try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
                        history.append("wait \(secs)s")
                    case "done":
                        let summary = (item["summary"] as? String) ?? "Done."
                        resultSummary = summary
                        taskState = "completed"
                        appendLog("done", summary)
                        isRunning = false
                        return
                    case "fail":
                        let reason = (item["reason"] as? String) ?? "Stopped."
                        resultSummary = reason
                        taskState = "failed"
                        appendLog("error", reason)
                        isRunning = false
                        return
                    default:
                        continue
                    }
                } catch {
                    captureError = error.localizedDescription
                    taskState = "failed"
                    appendLog("error", error.localizedDescription)
                    isRunning = false
                    return
                }
                if action != "wait" {
                    try? await Task.sleep(nanoseconds: 40_000_000)
                }
            }

            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        if taskState.hasPrefix("step") {
            taskState = "completed"
            appendLog("loop", "Reached max steps (\(maxSteps)).")
        }
        isRunning = false
    }


    func runSmart(prompt: String) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "\(baseURL)/route") else { return }

        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["prompt": trimmed])

        if let (data, resp) = try? await URLSession.shared.data(for: req),
           let http = resp as? HTTPURLResponse,
           (200...299).contains(http.statusCode),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let mode = obj["mode"] as? String {
            switch mode {
            case "instant":
                let summary = (obj["summary"] as? String) ?? "Done."
                resultSummary = summary
                resultFacts = []
                toolOutputs = []
                taskState = "completed"
                appendLog("fast", summary)
                return
            case "noca":
                let q = (obj["query"] as? String) ?? trimmed
                await startTask(query: q, approveTools: true)
                return
            default:
                let q = (obj["query"] as? String) ?? trimmed
                await runVisualLoop(goal: q)
                return
            }
        }
        await runVisualLoop(goal: trimmed)
    }

    func disconnectWebSocket() {
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
    }
}
