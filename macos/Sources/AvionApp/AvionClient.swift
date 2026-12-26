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
    @Published var resultCaption: String = ""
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
    @Published var stepBadges: [StepBadge] = []
    @Published var routines: [RoutineItem] = []
    @Published var activeMode: String = ""
    @Published var lastProvider: String = ""
    @Published var pendingReview: ReviewRequest?
    private var reviewContinuation: CheckedContinuation<Bool, Never>?

    func resolveReview(allow: Bool) {
        pendingReview = nil
        let cont = reviewContinuation
        reviewContinuation = nil
        cont?.resume(returning: allow)
    }

    private func requestReview(_ review: ReviewRequest) async -> Bool {
        pendingReview = review
        taskState = "review"
        return await withCheckedContinuation { cont in
            reviewContinuation = cont
        }
    }

    var isVisionReady: Bool {
        (health?.vision_direct == true) || (health?.ok == true)
    }

    var isBackendReachable: Bool {
        health != nil
    }

    private func addStepBadge(icon: String, label: String, detail: String? = nil, isError: Bool = false, isDone: Bool = false) {
        stepBadges.append(StepBadge(icon: icon, label: label, detail: detail, isError: isError, isDone: isDone))
        if stepBadges.count > 16 {
            stepBadges.removeFirst(stepBadges.count - 16)
        }
    }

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
        resultCaption = ""
        resultSummary = ""
        resultFacts.removeAll()
        toolOutputs.removeAll()
        logs.removeAll()
        stepBadges.removeAll()
        activeMode = "noca"
        lastProvider = "noca"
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
        ClickOverlay.dismissPointer()
        if taskState.hasPrefix("loop") || taskState.hasPrefix("step") || taskState == "review" {
            visualCancelled = true
            if pendingReview != nil {
                resolveReview(allow: false)
            }
            ActionExecutor.releaseAllInputs()
            appendLog("control", "Visual loop cancel requested (inputs released)")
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
        activeMode = "vision"
        stepBadges.removeAll()
        taskState = "vision"
        resultCaption = ""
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
                let caption = (obj["caption"] as? String) ?? ""
                let model = (obj["model"] as? String) ?? "noca/vision"
                let provider = (obj["provider"] as? String) ?? "vision"
                lastProvider = provider
                resultCaption = caption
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


    func loadRoutines() async {
        guard let url = URL(string: "\(baseURL)/routines") else { return }
        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let res = try JSONDecoder().decode(RoutinesResponse.self, from: data)
            routines = res.items
        } catch {
            // ignore silently on refresh
        }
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
                ClickOverlay.point(to: CGPoint(x: lx, y: ly), label: label)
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
        activeMode = "vision"
        lastProvider = ""
        stepBadges.removeAll()
        resultCaption = ""
        resultSummary = ""
        resultFacts = []
        toolOutputs = []
        groundTarget = nil
        captureError = nil
        var history: [String] = []

        // Session-scoped SCStream keeps frames hot in memory and stops automatically when done.
        let streamSession = ScreenStreamSession()
        var streamActive = false
        do {
            try await streamSession.start(maxWidth: 896, jpegQuality: 0.52, fps: 5)
            streamActive = true
        } catch {
            appendLog("screen", "SCStream unavailable, falling back to one-shot capture")
        }
        defer {
            ActionExecutor.releaseAllInputs()
            if streamActive {
                Task { await streamSession.stop() }
            }
        }

        for step in 1...maxSteps {
            if visualCancelled || Task.isCancelled {
                taskState = "stopped"
                appendLog("loop", "Cancelled at step \(step)")
                break
            }

            taskState = "step \(step)/\(maxSteps)"
            let capStart = CFAbsoluteTimeGetCurrent()
            let frame: CapturedFrame
            do {
                if streamActive {
                    frame = try await streamSession.latestFrame(waitUpTo: 0.8)
                } else {
                    frame = try await ScreenCaptureService.captureMainDisplay()
                }
                latestFrame = frame
            } catch {
                captureError = error.localizedDescription
                taskState = "failed"
                appendLog("error", "Capture failed: \(error.localizedDescription)")
                break
            }
            let capMs = Int((CFAbsoluteTimeGetCurrent() - capStart) * 1000)

            var req = URLRequest(url: url)
            AvionAuth.attach(to: &req)
            req.httpMethod = "POST"
            req.timeoutInterval = 22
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

            let llmStart = CFAbsoluteTimeGetCurrent()
            guard let (data, resp) = try? await URLSession.shared.data(for: req),
                  let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                taskState = "failed"
                appendLog("error", "Step \(step): vision/step request failed")
                break
            }
            let llmMs = Int((CFAbsoluteTimeGetCurrent() - llmStart) * 1000)
            let provider = (obj["provider"] as? String) ?? "vision"
            let thought = (obj["thought"] as? String) ?? ""
            lastProvider = provider
            let timing = "cap \(capMs)ms · llm \(llmMs)ms · \(provider)"
            appendLog("think", thought.isEmpty ? "S\(step) (\(timing))" : "S\(step) (\(timing)): \(thought)")
            addStepBadge(icon: "eye", label: "S\(step)", detail: "\(llmMs)ms")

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
                        if let review = SafetyGate.assessClick(label: label) {
                            let allowed = await requestReview(review)
                            if !allowed {
                                taskState = "stopped"
                                resultSummary = "Blocked: \(review.actionSummary)"
                                addStepBadge(icon: "hand.raised.fill", label: "Blocked", isError: true)
                                isRunning = false
                                return
                            }
                            taskState = "step \(step)/\(maxSteps)"
                        }
                        groundTarget = GroundTarget(label: label, xNorm: xn, yNorm: yn, logicalX: lx, logicalY: ly)
                        let pt = CGPoint(x: lx, y: ly)
                        let flight = ClickOverlay.moveVirtualCursor(to: pt, click: true, label: label)
                        try? await Task.sleep(nanoseconds: UInt64(flight * 1_000_000_000))
                        let orbPanel = AppDelegate.sharedPanel
                        let prevIgnore = orbPanel?.ignoresMouseEvents ?? false
                        orbPanel?.ignoresMouseEvents = true
                        try? await Task.sleep(nanoseconds: 15_000_000)
                        defer { orbPanel?.ignoresMouseEvents = prevIgnore }
                        try ActionExecutor.click(at: pt)
                        let note = "click '\(label)' at (\(Int(lx)), \(Int(ly)))"
                        history.append(note)
                        appendLog("click", "S\(step): \(note)")
                        addStepBadge(icon: "cursorarrow.click", label: label)
                    case "type":
                        let txt = (item["text"] as? String) ?? ""
                        let enter = (item["press_enter"] as? Bool) ?? false
                        if let review = SafetyGate.assessTypedText(txt) {
                            let allowed = await requestReview(review)
                            if !allowed {
                                taskState = "stopped"
                                resultSummary = "Blocked: \(review.actionSummary)"
                                addStepBadge(icon: "hand.raised.fill", label: "Blocked", isError: true)
                                isRunning = false
                                return
                            }
                            taskState = "step \(step)/\(maxSteps)"
                        }
                        try ActionExecutor.typeText(txt, pressEnter: enter)
                        let note = "type '\(txt)'\(enter ? " + Enter" : "")"
                        history.append(note)
                        appendLog("type", "S\(step): \(note)")
                        addStepBadge(icon: "keyboard", label: txt.count > 18 ? String(txt.prefix(18)) + "…" : txt)
                    case "hotkey":
                        let keys = (item["keys"] as? [String]) ?? []
                        if let review = SafetyGate.assessHotkey(keys) {
                            let allowed = await requestReview(review)
                            if !allowed {
                                taskState = "stopped"
                                resultSummary = "Blocked: \(review.actionSummary)"
                                addStepBadge(icon: "hand.raised.fill", label: "Blocked", isError: true)
                                isRunning = false
                                return
                            }
                            taskState = "step \(step)/\(maxSteps)"
                        }
                        try ActionExecutor.pressHotkey(keys)
                        let note = "hotkey \(keys.joined(separator: "+"))"
                        history.append(note)
                        appendLog("key", "S\(step): \(note)")
                        addStepBadge(icon: "command", label: keys.joined(separator: "+"))
                    case "scroll":
                        let dy = Int32((item["dy"] as? Double) ?? -250)
                        try ActionExecutor.scroll(dy: dy)
                        let note = "scroll dy=\(dy)"
                        history.append(note)
                        appendLog("scroll", "S\(step): \(note)")
                        addStepBadge(icon: "arrow.up.and.down", label: dy < 0 ? "Scroll ↓" : "Scroll ↑")
                    case "wait":
                        let secs = min(2.0, max(0.15, (item["seconds"] as? Double) ?? 0.35))
                        try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
                        history.append("wait \(secs)s")
                    case "done":
                        let summary = (item["summary"] as? String) ?? "Done."
                        let caption = (item["caption"] as? String) ?? ""
                        resultCaption = caption
                        resultSummary = summary
                        taskState = "completed"
                        appendLog("done", summary)
                        addStepBadge(icon: "checkmark", label: "Done", isDone: true)
                        isRunning = false
                        return
                    case "fail":
                        let reason = (item["reason"] as? String) ?? "Stopped."
                        resultSummary = reason
                        taskState = "failed"
                        appendLog("error", reason)
                        addStepBadge(icon: "exclamationmark.triangle", label: "Failed", isError: true)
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

            if streamActive {
                await streamSession.waitForChange(after: frame.frameHash, timeout: 0.70)
            } else {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }

        if taskState.hasPrefix("step") {
            taskState = "completed"
            appendLog("loop", "Reached max steps (\(maxSteps)).")
        }
        isRunning = false
    }


    private func extractPointTarget(from raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)^(?:where\s+(?:should|do|can)\s+i\s+click\s+(?:to\s+|for\s+|on\s+)?)"#,
            #"(?i)^(?:where\s+to\s+click\s+(?:to\s+|for\s+|on\s+)?)"#,
            #"(?i)^(?:where(?:'s|\s+is|\s+are)\s+(?:the\s+)?)"#,
            #"(?i)^(?:point\s+(?:me\s+)?(?:to|at)\s+(?:the\s+)?)"#,
            #"(?i)^(?:show\s+me\s+where\s+(?:to\s+click\s+(?:to\s+|for\s+)?|the\s+)?)"#,
            #"(?i)^(?:highlight|locate|find)\s+(?:the\s+)?"#,
        ]
        for pat in patterns {
            s = s.replacingOccurrences(of: pat, with: "", options: .regularExpression)
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " ?!.\"'"))
        return s.isEmpty ? raw : s
    }

    func pointToElement(prompt: String) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let targetHint = extractPointTarget(from: trimmed)
        ClickOverlay.dismissPointer()
        resultCaption = ""
        resultSummary = ""
        captureError = nil
        stepBadges.removeAll()
        activeMode = "vision"

        // 1) Try native macOS Accessibility first (<10ms, zero LLM).
        let t0 = CFAbsoluteTimeGetCurrent()
        if let match = AccessibilityService.findElement(matching: targetHint) {
            let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            ClickOverlay.point(to: match.center, label: match.label)
            activeMode = "fast"
            lastProvider = "ax-native"
            resultSummary = "Pointing to \(match.label)."
            taskState = "completed"
            addStepBadge(icon: "arrow.turn.down.right", label: match.label, detail: "\(ms)ms", isDone: true)
            appendLog("fast", "Pointed via AX to '\(match.label)' in \(ms)ms")
            return
        }

        // 2) Fall back to /vision/ground for web apps & canvases.
        isRunning = true
        taskState = "grounding"
        let frame: CapturedFrame
        do {
            frame = try await ScreenCaptureService.captureMainDisplay()
            latestFrame = frame
        } catch {
            captureError = error.localizedDescription
            taskState = "failed"
            isRunning = false
            return
        }

        guard let url = URL(string: "\(baseURL)/vision/ground") else {
            isRunning = false
            return
        }
        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "prompt": targetHint,
            "image_base64": frame.jpegData.base64EncodedString(),
            "model": "noca/vision",
            "logical_width": frame.logicalWidth,
            "logical_height": frame.logicalHeight,
            "pixel_width": frame.pixelWidth,
            "pixel_height": frame.pixelHeight,
        ]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let llmStart = CFAbsoluteTimeGetCurrent()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let llmMs = Int((CFAbsoluteTimeGetCurrent() - llmStart) * 1000)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                taskState = "failed"
                resultSummary = "Couldn't locate '\(targetHint)' on screen."
                isRunning = false
                return
            }
            let provider = (obj["provider"] as? String) ?? "vision"
            lastProvider = provider
            if (obj["found"] as? Bool) == true,
               let lx = obj["logical_x"] as? Double,
               let ly = obj["logical_y"] as? Double {
                let label = (obj["label"] as? String) ?? targetHint
                ClickOverlay.point(to: CGPoint(x: lx, y: ly), label: label)
                resultSummary = "Pointing to \(label)."
                taskState = "completed"
                addStepBadge(icon: "arrow.turn.down.right", label: label, detail: "\(llmMs)ms", isDone: true)
                appendLog("ground", "Pointed to '\(label)' at (\(Int(lx)), \(Int(ly))) via \(provider) in \(llmMs)ms")
            } else {
                taskState = "idle"
                resultSummary = "Couldn't spot '\(targetHint)' on screen."
            }
        } catch {
            taskState = "failed"
            captureError = error.localizedDescription
        }
        isRunning = false
    }

    private func handleSelectedText(instruction: String) async -> Bool {
        AppDelegate.yieldFocusToLastApp()
        try? await Task.sleep(nanoseconds: 40_000_000)
        let axSelected = AccessibilityService.selectedText()
        let sourceLabel: String
        let text: String
        if let axSelected, !axSelected.isEmpty {
            text = axSelected
            sourceLabel = "selection"
        } else if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !clip.isEmpty {
            text = clip
            sourceLabel = "clipboard"
        } else {
            return false
        }

        guard let url = URL(string: "\(baseURL)/text/ask") else { return false }
        isRunning = true
        activeMode = "fast"
        taskState = "thinking"
        resultCaption = ""
        resultSummary = ""
        stepBadges.removeAll()
        addStepBadge(icon: "doc.text", label: sourceLabel)

        var req = URLRequest(url: url)
        AvionAuth.attach(to: &req)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["prompt": instruction, "text": text])

        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
            guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                taskState = "failed"
                isRunning = false
                return true
            }
            let answer = (obj["answer"] as? String) ?? ""
            let caption = (obj["caption"] as? String) ?? ""
            lastProvider = (obj["provider"] as? String) ?? "gemini-direct"
            resultCaption = caption
            resultSummary = answer
            taskState = "completed"
            addStepBadge(icon: "sparkles", label: "Done", detail: "\(ms)ms", isDone: true)
            appendLog("fast", "Text action via \(sourceLabel) in \(ms)ms")
        } catch {
            taskState = "failed"
            captureError = error.localizedDescription
        }
        isRunning = false
        return true
    }

    private func handleWindowSnap(raw: String) -> Bool {
        let low = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        // Hide other apps
        if low == "hide others" || low == "hide everything else" || low == "focus window" {
            NSWorkspace.shared.hideOtherApplications()
            activeMode = "fast"
            lastProvider = "ax-native"
            resultSummary = "Hid other apps."
            taskState = "completed"
            stepBadges.removeAll()
            addStepBadge(icon: "eye.slash", label: "Focused", isDone: true)
            return true
        }

        let map: [(patterns: [String], layout: String)] = [
            (["snap left", "left half", "move left", "tile left", "window left"], "left"),
            (["snap right", "right half", "move right", "tile right", "window right"], "right"),
            (["snap top", "top half"], "top"),
            (["snap bottom", "bottom half"], "bottom"),
            (["center window", "snap center", "center this window"], "center"),
            (["maximize window", "maximize", "fill screen", "snap full", "make it bigger"], "max"),
            (["fullscreen", "full screen", "enter fullscreen"], "fullscreen"),
        ]
        for entry in map where entry.patterns.contains(low) {
            AppDelegate.yieldFocusToLastApp()
            if let msg = AccessibilityService.snapWindow(layout: entry.layout) {
                activeMode = "fast"
                lastProvider = "ax-native"
                resultSummary = msg
                taskState = "completed"
                stepBadges.removeAll()
                addStepBadge(icon: "rectangle.split.2x1", label: entry.layout.capitalized, isDone: true)
                return true
            }
        }

        // Pair snap: "safari left, vs code right" or "put safari left"
        let parts = low.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var didAny = false
        var msgs: [String] = []
        for part in parts {
            let tokens = part.replacingOccurrences(of: "put ", with: "").split(separator: " ").map(String.init)
            guard tokens.count >= 2, let last = tokens.last, ["left", "right", "top", "bottom", "center", "max", "fullscreen"].contains(last) else {
                continue
            }
            let appName = tokens.dropLast().joined(separator: " ")
            if let msg = AccessibilityService.snapWindow(layout: last, appName: appName) {
                msgs.append(msg)
                didAny = true
            }
        }
        if didAny {
            activeMode = "fast"
            lastProvider = "ax-native"
            resultSummary = msgs.joined(separator: " ")
            taskState = "completed"
            stepBadges.removeAll()
            addStepBadge(icon: "rectangle.split.2x1", label: "Tiled", isDone: true)
            return true
        }
        return false
    }

    func runSmart(prompt: String) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: "\(baseURL)/route") else { return }

        let lower = trimmed.lowercased()

        // 0) Instant native window snapping
        if handleWindowSnap(raw: trimmed) {
            return
        }

        // 0b) Instant selected-text / clipboard LLM actions (no screenshot needed)
        let textTriggers = [
            "explain this", "summarize this", "summary of this",
            "fix grammar", "proofread", "rewrite this",
            "translate this", "what does this mean", "tldr", "tl;dr",
        ]
        if textTriggers.contains(where: { lower.contains($0) }) {
            if await handleSelectedText(instruction: trimmed) {
                return
            }
        }

        // Visual pointer line for "where should i click / point to / show me where / where is"
        let pointTriggers = [
            "where should i click",
            "where do i click",
            "where to click",
            "where is ",
            "where's ",
            "point to ",
            "point at ",
            "show me where",
            "highlight ",
            "locate ",
        ]
        if pointTriggers.contains(where: { lower.contains($0) }) {
            await pointToElement(prompt: trimmed)
            return
        }

        // Fast native macOS Accessibility path for "click/press/tap <label>" (<10ms, zero LLM).
        let clickPrefixes = ["click ", "press ", "tap "]
        if let prefix = clickPrefixes.first(where: { lower.hasPrefix($0) }) {
            let targetLabel = String(trimmed.dropFirst(prefix.count))
                .trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
            if !targetLabel.isEmpty {
                AppDelegate.yieldFocusToLastApp()
                try? await Task.sleep(nanoseconds: 60_000_000)
                let t0 = CFAbsoluteTimeGetCurrent()
                if let match = AccessibilityService.findElement(matching: targetLabel) {
                    let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
                    if let review = SafetyGate.assessClick(label: match.label) {
                        let allowed = await requestReview(review)
                        if !allowed {
                            taskState = "stopped"
                            resultSummary = "Blocked: \(review.actionSummary)"
                            addStepBadge(icon: "hand.raised.fill", label: "Blocked", isError: true)
                            return
                        }
                    }
                    // Move Avion's separate glowing virtual cursor & try invisible AX press first (real mouse stays put!).
                    let flight = ClickOverlay.moveVirtualCursor(to: match.center, click: true, label: match.label)
                    try? await Task.sleep(nanoseconds: UInt64(flight * 1_000_000_000))
                    if AccessibilityService.pressElement(matching: targetLabel) != nil {
                        activeMode = "fast"
                        lastProvider = "ax-invisible"
                        stepBadges.removeAll()
                        resultSummary = "Pressed \(match.label)."
                        taskState = "completed"
                        addStepBadge(icon: "cursorarrow.click", label: match.label, detail: "\(ms)ms", isDone: true)
                        appendLog("fast", "AX pressed '\(match.label)' invisibly in \(ms)ms")
                        return
                    }
                    ClickOverlay.flash(at: match.center)
                    do {
                        let orbPanel = AppDelegate.sharedPanel
                        let prevIgnore = orbPanel?.ignoresMouseEvents ?? false
                        orbPanel?.ignoresMouseEvents = true
                        try? await Task.sleep(nanoseconds: 15_000_000)
                        defer { orbPanel?.ignoresMouseEvents = prevIgnore }
                        try ActionExecutor.click(at: match.center, restoreCursor: true)
                        activeMode = "fast"
                        lastProvider = "ax-native"
                        stepBadges.removeAll()
                        resultSummary = "Clicked \(match.label)."
                        taskState = "completed"
                        addStepBadge(icon: "cursorarrow.click", label: match.label, detail: "\(ms)ms", isDone: true)
                        appendLog("fast", "AX clicked '\(match.label)' in \(ms)ms")
                        return
                    } catch {
                        appendLog("error", "AX click failed: \(error.localizedDescription)")
                    }
                }
            }
        }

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
                activeMode = "fast"
                lastProvider = "local"
                stepBadges.removeAll()
                let summary = (obj["summary"] as? String) ?? "Done."
                resultSummary = summary
                addStepBadge(icon: "bolt.fill", label: "Instant", isDone: true)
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
