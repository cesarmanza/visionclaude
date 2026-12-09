import Foundation
import Combine
import UIKit
import AudioToolbox

enum SessionState: String {
    case disconnected = "Disconnected"
    case idle = "Ready"
    case listening = "Listening"
    case thinking = "Thinking"
    case speaking = "Speaking"
}

@MainActor
class SessionViewModel: ObservableObject {
    @Published var state: SessionState = .disconnected
    @Published var transcript: [TranscriptMessage] = []
    @Published var currentTranscription: String = ""
    @Published var isConnected: Bool = false
    @Published var errorMessage: String?
    @Published var isProcessing: Bool = false
    @Published var connectionMode: ClaudeBridge.ConnectionMode = .channel

    @Published var config: ClaudeConfig {
        didSet {
            bridge.updateConfig(config)
            speechManager.configureElevenLabs(
                apiKey: config.elevenLabsAPIKey,
                voiceId: config.elevenLabsVoiceId
            )
            speechManager.setVoice(config.elevenLabsVoiceId)
            speechManager.setPauseThreshold(config.speechPauseThreshold)
            config.save()
        }
    }

    // Frame sources
    @Published var activeFrameSource: FrameSourceType = .iPhone {
        didSet { switchFrameSource() }
    }
    @Published var frameSourceStatus: FrameSourceStatus = .disconnected
    @Published var rayBanFrame: UIImage?

    // Mode system
    @Published var modeManager = ModeManager()

    // QR/Barcode toast
    @Published var codeToastMessage: String?
    @Published var codeToastDetectedCode: DetectedCode?

    let bridge: ClaudeBridge
    let speechManager = SpeechManager()
    let cameraManager = CameraManager()
    let rayBanManager = RayBanManager()
    private var cancellables = Set<AnyCancellable>()

    init(config: ClaudeConfig = ClaudeConfig.load()) {
        self.config = config
        self.bridge = ClaudeBridge(config: config)
        setupBindings()
        setupBridgeCallbacks()
        setupVideoStreaming()
        setupCodeDetection()
        rayBanManager.startMonitoringRegistration()
        speechManager.configureElevenLabs(
            apiKey: config.elevenLabsAPIKey,
            voiceId: config.elevenLabsVoiceId
        )

        // Forward Ray-Ban frames for SwiftUI reactivity
        rayBanManager.$latestImage
            .receive(on: RunLoop.main)
            .assign(to: &$rayBanFrame)

        // Forward Ray-Ban connection status
        rayBanManager.$connectionStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .rayBan else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        // Forward bridge connection state
        bridge.$isConnected
            .receive(on: RunLoop.main)
            .assign(to: &$isConnected)

        bridge.$mode
            .receive(on: RunLoop.main)
            .assign(to: &$connectionMode)

        // "Hey Meta, start VisionClaude" and the Start VisionClaude shortcut.
        StartRequests.shared.handler = { [weak self] source in
            self?.startHandsFree(from: source)
        }
    }

    // MARK: - Question Photos (glasses)

    /// Bluetooth video tops out around 504×896, but the glasses' camera takes
    /// far sharper photos. When you start talking with the glasses on, a photo
    /// is taken right away so it's usually ready when you finish the question.
    private var questionPhotoPending = false
    private var questionPhoto: Data?
    private var questionPhotoTakenAt: Date?

    // MARK: - Pictures on request

    /// Settings → "Only take pictures when asked" (on by default). Claude gets
    /// a picture only when your words ask for one ("take a picture", "what am
    /// I looking at", "read this", …); other questions go as text, and no live
    /// video is sent. Off: a picture goes with every question, plus the feed.
    static let picturesOnRequestKey = "picturesOnRequest"
    static var picturesOnRequest: Bool {
        UserDefaults.standard.object(forKey: picturesOnRequestKey) as? Bool ?? true
    }

    private static let pictureRequest = try! NSRegularExpression(
        pattern: #"\b(pic|pics|picture|pictures|photo|photos|snap|snapshot|camera|look|looking|see|seeing|watch|watching|view|viewing|check (this|that|it)|show you|read|scan|identify|what(['’]s| is) (this|that|it|here)|what does (it|this|that) say|in front of me)\b"#,
        options: [.caseInsensitive]
    )

    static func asksForPicture(_ text: String) -> Bool {
        pictureRequest.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private func prepareQuestionPhoto(for text: String) {
        guard activeFrameSource == .rayBan, !text.isEmpty, !questionPhotoPending,
              rayBanManager.frameCount > 0 else { return }
        // Pictures on request: start the photo as soon as you ask for one.
        if Self.picturesOnRequest && !Self.asksForPicture(text) { return }
        // A photo from an earlier, abandoned question is stale.
        if let taken = questionPhotoTakenAt, Date().timeIntervalSince(taken) < 15, questionPhoto != nil { return }
        startQuestionPhoto()
    }

    private func startQuestionPhoto() {
        questionPhoto = nil
        questionPhotoPending = true
        questionPhotoTakenAt = Date()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let photo = await self.rayBanManager.capturePhoto(timeout: 10, fallbackToFrame: false)
            self.questionPhoto = photo.flatMap { data in
                UIImage(data: data).flatMap { ClaudeBridge.downscale($0, maxEdge: 1600).jpegData(compressionQuality: 0.85) }
            }
            if self.questionPhoto != nil {
                AudioServicesPlaySystemSound(1108) // camera shutter
            }
            self.questionPhotoPending = false
        }
    }

    /// The glasses photo for this question. `startIfNeeded` takes one now if
    /// none is under way; waits up to `maxWait` for it, else nil (the caller
    /// then uses the latest video frame).
    private func takeQuestionPhoto(maxWait: TimeInterval, startIfNeeded: Bool) async -> Data? {
        if startIfNeeded, !questionPhotoPending, questionPhoto == nil, rayBanManager.isRunning {
            startQuestionPhoto()
        }
        let deadline = Date().addingTimeInterval(maxWait)
        while questionPhotoPending && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        let photo = questionPhoto
        questionPhoto = nil
        questionPhotoTakenAt = nil
        print(photo != nil ? "[Session] Using glasses photo for this question" : "[Session] No glasses photo ready")
        return photo
    }

    private func discardQuestionPhoto() {
        questionPhoto = nil
        questionPhotoTakenAt = nil
    }

    // MARK: - Hands-free Start

    private var handsFreeTask: Task<Void, Never>?

    /// Everything a voice launch needs, with no taps: connect to Claude on the
    /// Mac, start the glasses camera, say so through the glasses, then listen.
    /// Once running it keeps going with the phone locked in a pocket.
    func startHandsFree(from source: StartRequests.Source) {
        handsFreeTask?.cancel()
        handsFreeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            print("[Session] Hands-free start (\(source.rawValue))")

            // 1. Claude on the Mac. The launch screen may already be connecting.
            if !(await self.waitUntil(seconds: 3, { self.isConnected })) {
                await self.connect()
                guard await self.waitUntil(seconds: 10, { self.isConnected }) else {
                    self.announce("I can't reach Claude on your Mac. Make sure VisionClaude is running there.")
                    return
                }
            }
            if Task.isCancelled { return }

            // 2. The glasses camera (setting the source restarts it).
            if self.activeFrameSource != .rayBan || !self.frameSourceStatus.isConnected {
                self.activeFrameSource = .rayBan
            }
            let glassesUp = await self.waitUntil(seconds: 15, { self.frameSourceStatus.isConnected })
            if Task.isCancelled { return }

            // 3. Say so, then listen.
            self.announce(glassesUp
                ? "VisionClaude is on."
                : "VisionClaude is on, but I can't see through your glasses yet.")
        }
    }

    /// Speaks a short status line, then goes back to listening.
    private func announce(_ text: String) {
        speechManager.stopListening()
        transcript.append(TranscriptMessage(role: .assistant, text: text))
        state = .speaking
        speechManager.speak(text)
        observeSpeechCompletion()
    }

    private func waitUntil(seconds: Double, _ condition: @escaping () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() >= deadline || Task.isCancelled { return condition() }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        return true
    }

    // MARK: - Bridge Callbacks

    private func setupBridgeCallbacks() {
        // When Claude replies via the channel
        bridge.onReply = { [weak self] text, audioUrl in
            Task { @MainActor [weak self] in
                guard let self else { return }

                self.transcript.append(TranscriptMessage(role: .assistant, text: text))
                self.isProcessing = false

                if let audioUrl, let url = URL(string: audioUrl) {
                    // Play TTS audio from channel server
                    self.state = .speaking
                    self.speechManager.playRemoteAudio(url: url) { [weak self] in
                        Task { @MainActor in
                            guard let self, self.isConnected, self.state == .speaking else { return }
                            self.startListening()
                        }
                    }
                } else {
                    // Fallback to local TTS
                    self.state = .speaking
                    self.speechManager.speak(text)
                    self.observeSpeechCompletion()
                }
            }
        }

        bridge.onStatus = { [weak self] status in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if status == "connected" {
                    self.state = .idle
                    self.errorMessage = nil
                    try? AudioSessionManager.shared.configureForVoiceChat()
                    self.startActiveFrameSource()
                }
            }
        }

        // Claude called `look`: answer with a fresh full-resolution still.
        bridge.onCaptureRequest = { [weak self] id in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch self.activeFrameSource {
                case .rayBan:
                    // Answer before the Mac's 2.5 s capture timeout: photo if ready, else the latest frame.
                    let photo = await self.rayBanManager.capturePhoto(timeout: 2.0)
                    self.bridge.sendCaptureResult(id: id, image: photo, source: "rayban")
                case .iPhone:
                    self.bridge.sendCaptureResult(id: id, image: self.cameraManager.latestFrame, source: "iphone")
                }
            }
        }

        bridge.onDisconnect = { [weak self] in
            Task { @MainActor in
                self?.state = .disconnected
            }
        }
    }

    // MARK: - Live Video Stream

    /// Forward the active camera's frames (≈1 per `videoFrameInterval`) to the
    /// Mac as a low-res live feed. The server does scene-change detection, so
    /// Claude only ever looks at frames that matter. Toggle in Settings.
    private func setupVideoStreaming() {
        Publishers.Merge(
            cameraManager.$latestFrame.compactMap { $0 }.map { ($0, FrameSourceType.iPhone) },
            rayBanManager.$latestFrame.compactMap { $0 }.map { ($0, FrameSourceType.rayBan) }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] frame, kind in
            guard let self,
                  UserDefaults.standard.object(forKey: "streamVideo") as? Bool ?? true,
                  !Self.picturesOnRequest,
                  self.isConnected,
                  self.bridge.mode == .channel,
                  kind == self.activeFrameSource else { return }
            self.bridge.streamFrame(frame, source: kind == .rayBan ? "rayban" : "iphone")
        }
        .store(in: &cancellables)
    }

    // MARK: - QR/Barcode Detection

    private func setupCodeDetection() {
        cameraManager.$lastDetectedCode
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] code in
                guard let self else { return }
                self.handleDetectedCode(code)
            }
            .store(in: &cancellables)
    }

    private func handleDetectedCode(_ code: DetectedCode) {
        if modeManager.activeMode.id == "qr_scanner" {
            // In QR Scanner mode: automatically send to Claude
            let message = "I scanned a \(code.type) code: \(code.value). What is this?"
            Task { await self.sendText(message) }
        } else {
            // In other modes: show a toast notification
            codeToastDetectedCode = code
            codeToastMessage = "\(code.type): \(code.value)"
            // Auto-dismiss toast after 5 seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) { [weak self] in
                if self?.codeToastDetectedCode?.timestamp == code.timestamp {
                    self?.codeToastMessage = nil
                    self?.codeToastDetectedCode = nil
                }
            }
        }
    }

    func sendCodeToChat(_ code: DetectedCode) {
        codeToastMessage = nil
        codeToastDetectedCode = nil
        let message = "I scanned a \(code.type) code: \(code.value). What is this?"
        Task { await self.sendText(message) }
    }

    func copyCodeToClipboard(_ code: DetectedCode) {
        UIPasteboard.general.string = code.value
        codeToastMessage = "Copied!"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.codeToastMessage = nil
            self?.codeToastDetectedCode = nil
        }
    }

    // MARK: - Connection

    func connect() async {
        errorMessage = nil

        // Try channel mode first (WebSocket -> Claude Code session)
        bridge.mode = .channel
        bridge.connectWebSocket()

        // Also check health endpoint for status
        do {
            let health = try await bridge.checkHealth()
            if health.status == "ok" {
                print("[Session] Channel server health OK")
            }
        } catch {
            print("[Session] Health check failed (channel may still connect via WS): \(error.localizedDescription)")
        }
    }

    func disconnect() {
        handsFreeTask?.cancel()
        speechManager.shutdown()
        speechManager.stopSpeaking()
        cameraManager.stop()
        rayBanManager.stop()
        bridge.disconnect()
        frameSourceStatus = .disconnected
        state = .disconnected
    }

    func connectGlasses() async {
        await rayBanManager.register()
    }

    // MARK: - Frame Source

    private func switchFrameSource() {
        cameraManager.stop()
        rayBanManager.stop()
        AudioSessionManager.glassesVideoActive = activeFrameSource == .rayBan

        if activeFrameSource == .rayBan {
            // Reconfigure audio session for Bluetooth, then route mic
            try? AudioSessionManager.shared.configureForVoiceChat()
            // Retry mic routing after DAT SDK has had time to set up streaming
            // The SDK may reset the audio route when it starts
            for delay in [0.5, 1.5, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    AudioSessionManager.shared.routeToBluetoothMicIfAvailable()
                }
            }
            if isConnected && !speechManager.isListening {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
                    self?.startListening()
                }
            }
        }
        startActiveFrameSource()
    }

    private func startActiveFrameSource() {
        do {
            switch activeFrameSource {
            case .iPhone:
                cameraManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
                try cameraManager.start()
                frameSourceStatus = .connected
            case .rayBan:
                rayBanManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
                try rayBanManager.start()
            }
            errorMessage = nil
        } catch {
            frameSourceStatus = .error(error.localizedDescription)
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Interrupt

    func interruptSpeaking() {
        speechManager.stopSpeaking()
        print("[Session] Speaking interrupted by user — resuming listening")
        // Brief delay for audio session to settle after stopping playback
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startListening()
        }
    }

    // MARK: - Voice

    func toggleListening() {
        if speechManager.isListening {
            speechManager.stopListening()
            state = .idle
        } else {
            startListening()
        }
    }

    func startListening() {
        if speechManager.isSpeaking {
            speechManager.stopSpeaking()
        }
        do {
            try speechManager.startListening()
            state = .listening
            errorMessage = nil
        } catch {
            errorMessage = "Mic: \(error.localizedDescription)"
        }
    }

    private func setupBindings() {
        speechManager.$transcribedText
            .receive(on: RunLoop.main)
            .assign(to: &$currentTranscription)

        speechManager.$transcribedText
            .receive(on: RunLoop.main)
            .sink { [weak self] text in self?.prepareQuestionPhoto(for: text) }
            .store(in: &cancellables)

        speechManager.onSpeechPause = { [weak self] text in
            Task { @MainActor in
                await self?.handleUserSpeech(text)
            }
        }

        speechManager.setPauseThreshold(config.speechPauseThreshold)

        NotificationCenter.default.publisher(for: .audioInterruptionBegan)
            .sink { [weak self] _ in
                self?.speechManager.stopListening()
                self?.speechManager.stopSpeaking()
                self?.state = .idle
            }
            .store(in: &cancellables)
    }

    // MARK: - Send Message

    func sendText(_ text: String) async {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        await handleUserSpeech(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func handleUserSpeech(_ text: String) async {
        guard !isProcessing else { return }
        isProcessing = true

        transcript.append(TranscriptMessage(role: .user, text: text))
        currentTranscription = ""
        state = .thinking
        errorMessage = nil

        // Prepend mode system prompt as context
        let modeContext = modeManager.activeMode.systemPrompt
        let fullText = "[Mode: \(modeManager.activeMode.name)] \(modeContext)\n\nUser: \(text)"

        // A picture only when asked for (or always, if that setting is off)
        let wantsPicture = !Self.picturesOnRequest || Self.asksForPicture(text)
        var image: Data?
        let source: String
        switch activeFrameSource {
        case .iPhone:
            image = wantsPicture ? cameraManager.consumeFrame() : nil
            source = "iphone"
        case .rayBan:
            if wantsPicture {
                let onRequest = Self.picturesOnRequest
                if let photo = await takeQuestionPhoto(maxWait: onRequest ? 8 : 1.5, startIfNeeded: onRequest) {
                    image = photo
                } else {
                    image = rayBanManager.consumeFrame()
                }
            } else {
                discardQuestionPhoto()
            }
            source = "rayban"
        }

        // No picture: tell Claude it can take one itself (Mac mode has `look`).
        let messageText = (image == nil && activeFrameSource == .rayBan && bridge.mode == .channel)
            ? fullText + "\n\n[No picture attached. If you need to see what I'm looking at, use the look tool.]"
            : fullText

        if bridge.mode == .channel {
            // Channel mode: send via WebSocket or HTTP upload
            if let imageData = image, imageData.count > 100_000 {
                // Large images: use HTTP multipart (avoids base64 bloat)
                do {
                    try await bridge.uploadImage(text: messageText, image: imageData, source: source)
                } catch {
                    print("[Session] Upload error, falling back to WS: \(error)")
                    bridge.sendMessage(text: messageText, image: imageData, source: source)
                }
            } else {
                // Small images or text-only: send via WebSocket
                bridge.sendMessage(text: messageText, image: image, source: source)
            }
            print("[Session] Sent to channel: \"\(text)\" with \(image != nil ? "image" : "no image") [mode: \(modeManager.activeMode.name)]")
            // Reply comes back via onReply callback — don't set isProcessing = false here

        } else {
            // Gateway mode: REST fallback
            do {
                let response = try await bridge.chatREST(text: messageText, images: image.map { [$0] } ?? [])
                transcript.append(TranscriptMessage(
                    role: .assistant,
                    text: response.text,
                    toolCalls: response.tool_calls
                ))
                state = .speaking
                speechManager.speak(response.text)
                observeSpeechCompletion()
            } catch {
                errorMessage = error.localizedDescription
                state = .idle
            }
            isProcessing = false
        }
    }

    private func observeSpeechCompletion() {
        speechManager.$isSpeaking
            .dropFirst()
            .filter { !$0 }
            .first()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isConnected, self.state == .speaking else { return }
                self.startListening()
            }
            .store(in: &cancellables)
    }

    func resetConversation() async {
        transcript.removeAll()
        bridge.resetConversation()
        errorMessage = nil
    }
}
