import AVFoundation
import Foundation
import Speech

@MainActor
final class VoiceService: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isListening: Bool = false
    @Published var continuousSession: Bool = false
    @Published var isPushToTalk: Bool = false
    @Published var isSpeaking: Bool = false
    @Published var speakReplies: Bool {
        didSet {
            UserDefaults.standard.set(speakReplies, forKey: "avion.speakReplies")
        }
    }
    @Published var activeTTSEngine: String = ""
    @Published var voiceError: String?

    private let baseURL = "http://127.0.0.1:8765"
    private let synthesizer = AVSpeechSynthesizer()
    private var audioPlayer: AVAudioPlayer?
    private var ttsTask: Task<Void, Never>?
    private var pendingAudioQueue: [(data: Data, engine: String)] = []
    private var fetchGeneration: Int = 0

    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private let recognizer = SFSpeechRecognizer(locale: Locale.current)
    private var silenceTimer: Timer?
    private var lastTranscript: String = ""

    private var savedOnTranscript: (@MainActor (String) -> Void)?
    private var savedOnFinal: (@MainActor (String) -> Void)?

    override init() {
        if UserDefaults.standard.object(forKey: "avion.speakReplies") == nil {
            self.speakReplies = true
        } else {
            self.speakReplies = UserDefaults.standard.bool(forKey: "avion.speakReplies")
        }
        super.init()
    }

    func toggleListening(
        onTranscript: @escaping @MainActor (String) -> Void,
        onFinalCommand: (@MainActor (String) -> Void)? = nil
    ) async {
        savedOnTranscript = onTranscript
        savedOnFinal = onFinalCommand
        if continuousSession || isListening {
            continuousSession = false
            stopListening()
            return
        }
        continuousSession = true
        isPushToTalk = false
        await startSession()
    }

    func startPushToTalk(
        onTranscript: @escaping @MainActor (String) -> Void,
        onFinalCommand: (@MainActor (String) -> Void)? = nil
    ) async {
        savedOnTranscript = onTranscript
        savedOnFinal = onFinalCommand
        continuousSession = false
        isPushToTalk = true
        if isListening {
            stopListening()
        }
        await startSession()
    }

    func stopPushToTalk() {
        guard isPushToTalk else { return }
        isPushToTalk = false
        let final = lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let onFinal = savedOnFinal
        stopListening()
        if !final.isEmpty {
            onFinal?(final)
        }
    }

    func resumeIfContinuous() async {
        guard continuousSession, !isListening, !isSpeaking else { return }
        await startSession()
    }

    private func startSession() async {
        let onTranscript = savedOnTranscript ?? { _ in }
        let onFinalCommand = savedOnFinal
        stopSpeaking()
        voiceError = nil
        lastTranscript = ""

        let speechAllowed = await requestSpeechAuthorization()
        guard speechAllowed else {
            voiceError = "Speech recognition permission denied."
            return
        }

        let micAllowed = await requestMicAuthorization()
        guard micAllowed else {
            voiceError = "Microphone permission denied."
            return
        }

        guard let recognizer, recognizer.isAvailable else {
            voiceError = "Speech recognizer unavailable."
            return
        }

        do {
            recognitionTask?.cancel()
            recognitionTask = nil

            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            recognitionRequest = request

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            inputNode.removeTap(onBus: 0)
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
                self?.recognitionRequest?.append(buffer)
            }

            audioEngine.prepare()
            try audioEngine.start()
            isListening = true

            recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                if let result {
                    let text = result.bestTranscription.formattedString
                    Task { @MainActor in
                        guard let self else { return }
                        self.lastTranscript = text
                        onTranscript(text)
                        self.resetSilenceTimer(onFinalCommand: onFinalCommand)
                        if result.isFinal {
                            let final = self.lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                            self.stopListening()
                            if !final.isEmpty { onFinalCommand?(final) }
                        }
                    }
                }
                if error != nil {
                    Task { @MainActor in
                        self?.stopListening()
                        if self?.continuousSession == true && self?.isSpeaking == false {
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            await self?.resumeIfContinuous()
                        }
                    }
                }
            }
        } catch {
            stopListening()
            voiceError = "Mic error: \(error.localizedDescription)"
        }
    }

    private func resetSilenceTimer(onFinalCommand: (@MainActor (String) -> Void)?) {
        silenceTimer?.invalidate()
        guard !isPushToTalk, let onFinalCommand else { return }
        silenceTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                let final = self.lastTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
                self.stopListening()
                if !final.isEmpty {
                    onFinalCommand(final)
                }
            }
        }
    }

    func stopListening() {
        silenceTimer?.invalidate()
        silenceTimer = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
    }

    private func splitForFastStart(_ text: String) -> [String] {
        let capped = String(text.prefix(500))
        guard capped.count > 110 else { return [capped] }
        let terminators: Set<Character> = [".", "!", "?"]
        for idx in capped.indices {
            let offset = capped.distance(from: capped.startIndex, to: idx)
            if offset >= 25 && offset <= 150 && terminators.contains(capped[idx]) {
                let first = String(capped[...idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                let restIndex = capped.index(after: idx)
                let rest = restIndex < capped.endIndex
                    ? String(capped[restIndex...]).trimmingCharacters(in: .whitespacesAndNewlines)
                    : ""
                return rest.isEmpty ? [first] : [first, rest]
            }
        }
        return [capped]
    }

    private func fetchTTSAudio(for text: String) async -> (Data, String)? {
        guard let url = URL(string: "\(baseURL)/tts") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 20.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        AvionAuth.attach(to: &req)
        let body: [String: Any] = ["text": text, "engine": "auto"]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  !data.isEmpty else {
                return nil
            }
            let engine = http.value(forHTTPHeaderField: "X-TTS-Engine") ?? "neural"
            return (data, engine)
        } catch {
            return nil
        }
    }

    func speak(_ rawText: String) {
        let cleaned = rawText
            .replacingOccurrences(of: #"\s*\(obs-[a-f0-9]+\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "*", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard speakReplies, !cleaned.isEmpty else { return }

        stopSpeaking()
        if isListening {
            stopListening()
        }
        isSpeaking = true
        voiceError = nil

        let myGen = fetchGeneration
        let chunks = splitForFastStart(cleaned)

        ttsTask = Task { [weak self] in
            guard let self else { return }

            // Start fetching all chunks in parallel; play chunk 0 the instant it arrives.
            async let firstResult = self.fetchTTSAudio(for: chunks[0])
            let restTask: Task<(Data, String)?, Never>? = chunks.count > 1
                ? Task { await self.fetchTTSAudio(for: chunks[1]) }
                : nil

            guard let (firstData, firstEngine) = await firstResult else {
                restTask?.cancel()
                if !Task.isCancelled && self.fetchGeneration == myGen {
                    self.fallbackSystemSpeak(cleaned)
                }
                return
            }

            guard !Task.isCancelled && self.fetchGeneration == myGen else {
                restTask?.cancel()
                return
            }
            self.playChunk(data: firstData, engine: firstEngine)

            if let restTask, let (restData, restEngine) = await restTask.value {
                guard !Task.isCancelled && self.fetchGeneration == myGen else { return }
                if self.audioPlayer?.isPlaying == true {
                    self.pendingAudioQueue.append((restData, restEngine))
                } else {
                    self.playChunk(data: restData, engine: restEngine)
                }
            }
        }
    }

    private func playChunk(data: Data, engine: String) {
        activeTTSEngine = engine
        do {
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            player.prepareToPlay()
            audioPlayer = player
            isSpeaking = true
            if !player.play() {
                finishPlayback()
            }
        } catch {
            finishPlayback()
        }
    }

    private func finishPlayback() {
        audioPlayer = nil
        if !pendingAudioQueue.isEmpty {
            let next = pendingAudioQueue.removeFirst()
            playChunk(data: next.data, engine: next.engine)
            return
        }
        isSpeaking = false
        if continuousSession {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 250_000_000)
                await self?.resumeIfContinuous()
            }
        }
    }

    private func fallbackSystemSpeak(_ text: String) {
        activeTTSEngine = "system"
        let lang = Locale.current.language.languageCode?.identifier ?? "en"
        let pool = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(lang) }
        let voice = pool.first(where: { $0.quality == .premium })
            ?? pool.first(where: { $0.quality == .enhanced })
            ?? AVSpeechSynthesisVoice(language: Locale.current.identifier)
        let utterance = AVSpeechUtterance(string: String(text.prefix(350)))
        utterance.voice = voice
        utterance.rate = 0.50
        synthesizer.speak(utterance)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.finishPlayback()
        }
    }

    func stopSpeaking() {
        fetchGeneration += 1
        ttsTask?.cancel()
        ttsTask = nil
        pendingAudioQueue.removeAll()
        if let player = audioPlayer, player.isPlaying {
            player.stop()
        }
        audioPlayer = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    private func requestSpeechAuthorization() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }

    private func requestMicAuthorization() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
}
