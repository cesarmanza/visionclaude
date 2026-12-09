import Foundation
import Combine
import UIKit
import AVFoundation
import MWDATCore
import MWDATCamera

/// Settings → Meta Glasses → Video quality.
enum GlassesVideoQuality: String, CaseIterable, Identifiable {
    case sharp, balanced, light

    static let key = "glassesVideoQuality"
    static var current: GlassesVideoQuality {
        GlassesVideoQuality(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .sharp
    }

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sharp: return "Sharp"
        case .balanced: return "Balanced"
        case .light: return "Light"
        }
    }
    var detail: String {
        switch self {
        case .sharp: return "720×1280, 7 fps: most detail for Claude"
        case .balanced: return "720×1280, 15 fps: smoother, softer if Bluetooth is busy"
        case .light: return "504×896, 15 fps: most reliable"
        }
    }
    var resolution: StreamingResolution {
        switch self {
        case .sharp, .balanced: return .high
        case .light: return .medium
        }
    }
    var frameRate: UInt {
        switch self {
        case .sharp: return 7
        case .balanced, .light: return 15
        }
    }
}

/// Camera source for any Meta AI glasses supported by the Wearables Device Access
/// Toolkit 1.x: Ray-Ban Meta (Gen 1/2), Oakley Meta HSTN, Oakley Meta Vanguard,
/// Meta Ray-Ban Display and newer models. One integration covers all of them —
/// the class keeps its historical name so the rest of the app is unchanged.
///
/// SDK 1.x lifecycle (per Meta's session-lifecycle guide):
///   createSession(deviceSelector:) → start() → wait for .started
///   → addCamera(config:) → camera.stream listeners → stream.start()
/// Teardown: camera.stop() then deviceSession.stop().
@MainActor
class RayBanManager: NSObject, ObservableObject, FrameSource {

    // MARK: - FrameSource Protocol

    @Published var latestFrame: Data?
    @Published var latestImage: UIImage?
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published var frameCount: Int = 0
    /// Diagnostics: frames the SDK delivered, and how many couldn't be decoded yet.
    @Published private(set) var framesReceived: Int = 0
    @Published private(set) var undecodedFrames: Int = 0
    @Published private(set) var streamStates: [String] = []

    let sourceType: FrameSourceType = .rayBan

    // MARK: - State

    @Published var glassesName: String = "Not Connected"
    @Published var glassesModel: DeviceType = .unknown
    /// Friendly model name ("Oakley Meta Vanguard"), independent of the user's custom device name.
    @Published var glassesModelName: String = ""
    @Published var hasActiveDevice: Bool = false
    @Published var registrationState: String = "unregistered"
    @Published var isRegistered: Bool = false

    // DAT SDK
    private var deviceSession: DeviceSession?
    private var camera: Camera?
    private var stream: MWDATCamera.Stream?
    private var deviceSelector: AutoDeviceSelector?
    private var stateToken: (any AnyListenerToken)?
    private var frameToken: (any AnyListenerToken)?
    private var errorToken: (any AnyListenerToken)?
    private var photoToken: (any AnyListenerToken)?
    private var audioToken: (any AnyListenerToken)?
    private var streamCarriesAudio = false
    private var deviceMonitorTask: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var registrationTask: Task<Void, Never>?
    private var photoContinuation: CheckedContinuation<Data?, Never>?
    private var photoStartedAt: Date?
    private let decoder = GlassesFrameDecoder()

    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.5
    private var lastCaptureTime: Date = .distantPast

    // MARK: - Configuration

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.5) {
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    /// Display names for every glasses model this SDK version knows about.
    static var supportedModelNames: [String] { DeviceType.allCases.map(displayName(for:)) }

    static func displayName(for type: DeviceType) -> String {
        switch type {
        case .rayBanMeta: return "Ray-Ban Meta"
        case .oakleyMetaHSTN: return "Oakley Meta HSTN"
        case .oakleyMetaVanguard: return "Oakley Meta Vanguard"
        case .metaRayBanDisplay: return "Meta Ray-Ban Display"
        case .rayBanMetaOptics: return "Ray-Ban Meta Optics"
        case .metaGlasses: return "Meta Glasses"
        case .unknown: return "Meta Glasses"
        @unknown default: return "Meta Glasses"
        }
    }

    // MARK: - Registration (MUST complete before streaming)

    func startMonitoringRegistration() {
        guard WearablesSDK.isConfigured else {
            connectionStatus = .error("Meta glasses SDK unavailable: \(WearablesSDK.configureError ?? "not configured")")
            return
        }
        let wearables = Wearables.shared
        registrationTask = Task { @MainActor in
            for await state in wearables.registrationStateStream() {
                self.applyRegistration(state)
            }
        }
        applyRegistration(wearables.registrationState)
    }

    private func applyRegistration(_ state: RegistrationState) {
        switch state {
        case .registered:
            registrationState = "registered"
            isRegistered = true
        case .registering:
            registrationState = "registering"
        case .available, .unavailable:
            registrationState = "unregistered"
            isRegistered = false
        @unknown default:
            break
        }
    }

    func register() async {
        guard !isRegistered, WearablesSDK.isConfigured else { return }
        do {
            print("[Glasses] Starting registration with Meta AI...")
            connectionStatus = .connecting
            try await Wearables.shared.startRegistration()
        } catch {
            print("[Glasses] Registration error: \(error)")
            connectionStatus = .error("Registration failed: \(error.localizedDescription)")
        }
    }

    // MARK: - FrameSource Implementation

    func start() throws {
        guard !isRunning, sessionTask == nil else { return }

        guard WearablesSDK.isConfigured else {
            connectionStatus = .error("Meta glasses SDK unavailable: \(WearablesSDK.configureError ?? "not configured")")
            return
        }

        // Simulated glasses (Meta MockDeviceKit): Simulator default, or Settings toggle.
        if SimulatedGlasses.isRequested {
            do {
                try SimulatedGlasses.enable(model: SimulatedGlasses.requestedModel)
            } catch {
                connectionStatus = .error("Simulated glasses failed: \(error.localizedDescription)")
                return
            }
        } else if SimulatedGlasses.isActive {
            SimulatedGlasses.disable()
        }

        applyRegistration(Wearables.shared.registrationState)
        guard isRegistered else {
            connectionStatus = .error("Tap 'Connect Glasses' in Settings to register with Meta AI first")
            Task { await register() }
            return
        }

        connectionStatus = .connecting
        endSession()                       // drop anything left from an earlier attempt
        deviceMonitorTask?.cancel()
        let wearables = Wearables.shared
        let selector = AutoDeviceSelector(wearables: wearables)
        self.deviceSelector = selector

        // Show which glasses are active (Ray-Ban, Oakley HSTN, Oakley Vanguard, …)
        deviceMonitorTask = Task { @MainActor in
            for await deviceId in selector.activeDeviceStream() {
                self.hasActiveDevice = deviceId != nil
                if let deviceId, let device = wearables.deviceForIdentifier(deviceId) {
                    self.glassesModel = device.deviceType()
                    self.glassesModelName = Self.displayName(for: self.glassesModel)
                    let name = device.name
                    self.glassesName = name.isEmpty ? Self.displayName(for: self.glassesModel) : name
                } else {
                    self.glassesName = "No Device"
                }
            }
        }

        sessionTask = Task { @MainActor in
            defer { self.sessionTask = nil }
            // 1. Give the SDK up to 5 s to see the glasses (a freshly paired
            //    simulated pair takes about a second), then create the session.
            for _ in 0..<50 where selector.activeDevice == nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            // 2. Device session → wait until started
            var created: DeviceSession?
            for attempt in 1...2 {
                do {
                    created = try wearables.createSession(deviceSelector: selector)
                    break
                } catch DeviceSessionError.sessionAlreadyExists where attempt == 1 {
                    // A session from an earlier attempt is still open: release it and retry once.
                    print("[Glasses] Session already exists — releasing it and retrying")
                    self.endSession()
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    self.fail("Could not create glasses session: \(error.localizedDescription). " +
                              "Close other apps using the glasses camera, then tap Glasses again.")
                    return
                }
            }
            guard let session = created else {
                self.fail("Glasses are busy in another session. Close the Meta AI camera view, then tap Glasses again.")
                return
            }
            self.deviceSession = session
            let states = session.stateStream()
            do {
                try session.start()
            } catch DeviceSessionError.datAppOnTheGlassesUpdateRequired {
                self.fail("Update the glasses app in Meta AI, then try again.")
                try? await wearables.openDATGlassesAppUpdate()
                return
            } catch {
                self.fail("Glasses session failed: \(error.localizedDescription)")
                return
            }
            var started = false
            for await state in states {
                if state == .started { started = true; break }
                if state == .stopped { break }
            }
            guard started, !Task.isCancelled else {
                self.fail("Glasses not available. Unfold them, put them on, and check that Developer Mode is on in Meta AI.")
                return
            }

            // 3. Camera permission, once the session is up (Meta's documented order).
            //    Opens the Meta AI app only if it hasn't been granted yet.
            do {
                if try await wearables.checkPermissionStatus(.camera) != .granted {
                    guard try await wearables.requestPermission(.camera) == .granted else {
                        self.fail("Camera permission denied. Grant it in the Meta AI app.")
                        return
                    }
                }
            } catch {
                print("[Glasses] Permission check failed: \(error.localizedDescription) — trying anyway (Developer Mode)")
            }

            // 4. Camera capability. HEVC keeps streaming while the app is in the
            //    background (raw pauses). Over Bluetooth the bandwidth is fixed, so
            //    fewer frames per second means more detail in each one; the SDK
            //    lowers the resolution itself if the link can't keep up.
            // 3b. Glasses microphone: its audio rides inside this stream (Meta's
            //     experimental audio streaming), which doesn't stall the video the
            //     way the separate Bluetooth hands-free link does.
            var withAudio = false
            if AudioSessionManager.useGlassesMic {
                do {
                    var status = try await wearables.checkPermissionStatus(.microphone)
                    if status != .granted {
                        status = try await wearables.requestPermission(.microphone)
                    }
                    withAudio = status == .granted
                    if !withAudio { print("[Glasses] Glasses mic permission not granted — using the iPhone mic") }
                } catch {
                    // Developer Mode can refuse the check yet allow the stream: try it.
                    print("[Glasses] Mic permission check failed: \(error.localizedDescription) — trying glasses audio anyway")
                    withAudio = true
                }
            }
            self.streamCarriesAudio = withAudio

            let quality = GlassesVideoQuality.current
            print("[Glasses] Requesting \(quality.label): \(quality.detail)\(withAudio ? " + glasses mic audio (16 kHz)" : "")")
            let config = StreamConfiguration(
                videoCodec: .hvc1,
                audioCodec: withAudio ? .pcm(sampleRate: .rate16000, numberOfChannels: 1) : nil,
                resolution: quality.resolution,
                frameRate: quality.frameRate
            )
            let camera: Camera?
            do {
                camera = try session.addCamera(config: config)
            } catch {
                self.fail("Camera unavailable: \(error.localizedDescription)")
                return
            }
            guard let camera else {
                self.fail("Camera unavailable on these glasses.")
                return
            }
            self.camera = camera
            self.attach(stream: camera.stream)
            camera.stream.start()
        }
    }

    private func attach(stream: MWDATCamera.Stream) {
        self.stream = stream

        stateToken = stream.statePublisher.listen { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.streamStates.append("\(state)")
                print("[Glasses] Stream state: \(state)")
                switch state {
                case .streaming:
                    self.isRunning = true
                    self.connectionStatus = .connected
                case .stopped:
                    self.isRunning = false
                    self.connectionStatus = .disconnected
                case .waitingForDevice, .starting, .stopping, .paused:
                    self.connectionStatus = .connecting
                @unknown default:
                    break
                }
            }
        }

        let decoder = self.decoder
        frameToken = stream.videoFramePublisher.listen { [weak self] frame in
            // Decode off the main thread; every HEVC frame must pass through the
            // decoder (inter-frame dependencies), even ones we don't keep.
            let image = decoder.image(from: frame.sampleBuffer)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.framesReceived += 1
                guard let image else {
                    self.undecodedFrames += 1
                    return
                }
                self.latestImage = image
                self.frameCount += 1
                if self.frameCount == 1 || self.frameCount % 150 == 0 {
                    print("[Glasses] Frames: \(self.frameCount) shown, \(self.framesReceived) received, \(Int(image.size.width))×\(Int(image.size.height))")
                }
                let now = Date()
                if now.timeIntervalSince(self.lastCaptureTime) >= self.frameInterval {
                    self.lastCaptureTime = now
                    self.latestFrame = image.jpegData(compressionQuality: self.jpegQuality)
                }
            }
        }

        if streamCarriesAudio {
            // Registered before stream.start(), as Meta requires.
            audioToken = stream.audioFramePublisher.listen { frame in
                SpeechAudioFeed.shared.appendGlasses(frame.pcmBuffer)
            }
        }

        photoToken = stream.photoDataPublisher.listen { [weak self] photo in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard let cont = self.photoContinuation else {
                    // Arrived after its caller gave up: log how long it really took.
                    if let started = self.photoStartedAt {
                        print("[Glasses] Photo arrived late: \(photo.data.count / 1024) KB after \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
                    }
                    return
                }
                self.photoContinuation = nil
                cont.resume(returning: photo.data)
            }
        }

        errorToken = stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                print("[Glasses] Stream error: \(error)")
                if error == .audioStreamingError {
                    // Audio only: keep the video, fall back to the iPhone mic.
                    SpeechAudioFeed.shared.glassesAudioStopped()
                    return
                }
                self.connectionStatus = .error(error.localizedDescription)
                if let cont = self.photoContinuation {
                    self.photoContinuation = nil
                    cont.resume(returning: nil)
                }
            }
        }
    }

    /// Full-resolution still from the glasses camera: for Claude's `look`, and
    /// for questions (see SessionViewModel.prepareQuestionPhoto). Returns the
    /// latest video frame instead if no photo arrives within `timeout` and
    /// `fallbackToFrame` is set, otherwise nil.
    func capturePhoto(timeout: TimeInterval = 2.5, fallbackToFrame: Bool = true) async -> Data? {
        guard let stream, isRunning, photoContinuation == nil else {
            return fallbackToFrame ? latestFrame : nil
        }
        let started = Date()
        photoStartedAt = started
        let photo: Data? = await withCheckedContinuation { (cont: CheckedContinuation<Data?, Never>) in
            photoContinuation = cont
            if !stream.capturePhoto(format: .jpeg) {
                photoContinuation = nil
                cont.resume(returning: nil)
                return
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard let self, let pending = self.photoContinuation else { return }
                self.photoContinuation = nil
                pending.resume(returning: nil)
            }
        }
        if let photo {
            print("[Glasses] Photo: \(photo.count / 1024) KB in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
            return photo
        }
        print("[Glasses] No photo within \(timeout) s — using \(fallbackToFrame ? "the latest video frame" : "nothing")")
        return fallbackToFrame ? latestFrame : nil
    }

    /// Releases the camera and device session (camera first, then session).
    /// Called on stop and on every failed start, so a half-open session from a
    /// failed attempt can never block the next one ("session already exists").
    private func endSession() {
        audioToken = nil        // Meta: cancel the audio listener before stopping Camera
        SpeechAudioFeed.shared.glassesAudioStopped()
        camera?.stop()          // cascades to the stream
        deviceSession?.stop()   // then the parent session
        stateToken = nil
        frameToken = nil
        errorToken = nil
        photoToken = nil
        camera = nil
        stream = nil
        deviceSession = nil
    }

    /// Fails a start attempt: releases what was opened and shows the reason.
    private func fail(_ message: String) {
        endSession()
        isRunning = false
        connectionStatus = .error(message)
    }

    func stop() {
        sessionTask?.cancel()
        sessionTask = nil
        endSession()
        if let cont = photoContinuation { photoContinuation = nil; cont.resume(returning: nil) }
        deviceMonitorTask?.cancel()
        deviceMonitorTask = nil
        deviceSelector = nil
        isRunning = false
        connectionStatus = .disconnected
        latestFrame = nil
        latestImage = nil
        glassesName = "Not Connected"
        glassesModelName = ""
        hasActiveDevice = false
        framesReceived = 0
        undecodedFrames = 0
        streamStates = []
    }

    func consumeFrame() -> Data? {
        return latestFrame
    }

    func cleanup() {
        stop()
        registrationTask?.cancel()
        registrationTask = nil
    }
}
