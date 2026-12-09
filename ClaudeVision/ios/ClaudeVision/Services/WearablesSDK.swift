import Foundation
import MWDATCore

/// Configures Meta's Wearables SDK once and remembers whether it worked.
///
/// `Wearables.shared` traps (fatalError) if it's touched before a successful
/// `Wearables.configure()`. Everything in the app checks `isConfigured` first,
/// so a configuration problem shows up as an error in Settings instead of a crash.
@MainActor
enum WearablesSDK {
    private(set) static var isConfigured = false
    private(set) static var configureError: String?

    static func configure() {
        guard !isConfigured else { return }
        do {
            try Wearables.configure()
            isConfigured = true
            configureError = nil
            print("[App] DAT SDK configured")
        } catch WearablesError.alreadyConfigured {
            isConfigured = true
        } catch {
            configureError = "\(error) — \(error.localizedDescription)"
            print("[App] DAT SDK configuration failed: \(configureError ?? "")")
        }
    }
}

// MARK: - Hands-free start

/// Something asked for a hands-free session: "Hey Meta, start VisionClaude",
/// the Siri / Action Button shortcut, or the simulated launch in Settings.
/// A request is held until the session screen takes it, so one that arrives
/// during a cold launch, before any UI exists, isn't lost.
@MainActor
final class StartRequests {
    static let shared = StartRequests()

    enum Source: String {
        case heyMeta = "Hey Meta"
        case shortcut = "Shortcut"
    }

    private var pending: Source?
    var handler: (@MainActor (Source) -> Void)? {
        didSet { deliver() }
    }

    func request(_ source: Source) {
        pending = source
        deliver()
    }

    private func deliver() {
        guard let source = pending, let handler else { return }
        pending = nil
        handler(source)
    }
}

/// "Hey Meta, start VisionClaude".
///
/// Meta AI opens (or brings forward) the app and sends a launch request on a
/// `VoiceInvocationsStream`. Meta AI waits for an answer and tells the wearer
/// the app isn't responding without one, so each request is answered the
/// moment it arrives, and then the hands-free session starts.
///
/// Meta AI routes launches only to a registered app, so the stream opens once
/// registration lands, follows whichever glasses are connected, and reopens
/// with backoff if it drops. Meta AI only knows the phrase once the app is set
/// up for Voice Invocation in the Wearables Developer Center (README → Hands-free start);
/// with Developer Mode alone the stream opens but no launch ever arrives.
@MainActor
final class VoiceLaunch: ObservableObject {
    static let shared = VoiceLaunch()

    @Published private(set) var status = "Off"
    @Published private(set) var isListening = false

    private var stream: VoiceInvocationsStream?
    private var invocationToken: (any AnyListenerToken)?
    private var errorToken: (any AnyListenerToken)?
    private var linkTokens: [any AnyListenerToken] = []
    private var listeningOn: DeviceIdentifier?
    private var runTask: Task<Void, Never>?
    private var reopenTask: Task<Void, Never>?
    private var reopenDelay: UInt64 = VoiceLaunch.minDelay

    private static let minDelay: UInt64 = 500_000_000
    private static let maxDelay: UInt64 = 30_000_000_000

    /// Call once at launch. Safe to call again.
    func start() {
        guard WearablesSDK.isConfigured, runTask == nil else { return }
        status = "Waiting for registration"
        runTask = Task { @MainActor in
            await Self.awaitRegistered()
            self.openStream()
            // Follow the glasses roster: at a cold launch it is usually empty
            // and the pair appears a moment later.
            for await _ in Wearables.shared.devicesStream() {
                self.watchLinks()
                self.ensureListening()
            }
        }
    }

    private func openStream() {
        guard stream == nil else { return }
        do {
            let newStream = try VoiceInvocationsStream(wearables: Wearables.shared)
            invocationToken = newStream.invocationsPublisher.listen { invocation in
                Task { @MainActor in await VoiceLaunch.shared.answer(invocation) }
            }
            errorToken = newStream.errorPublisher.listen { error in
                Task { @MainActor in VoiceLaunch.shared.dropped("\(error)") }
            }
            stream = newStream
            status = "Waiting for glasses"
            ensureListening()
        } catch {
            dropped("\(error)")
        }
    }

    /// Listens on the best pair: connected and worn, else connected, else any.
    private func ensureListening() {
        guard let stream else { return }
        let devices = Wearables.shared.devices.compactMap { Wearables.shared.deviceForIdentifier($0) }
        let connected = devices.filter { $0.linkState == .connected }
        let best = connected.first(where: { $0.donState == .donned }) ?? connected.first ?? devices.first
        guard let target = best?.identifier,
              target != listeningOn else { return }
        if listeningOn != nil { stream.stop() }
        listeningOn = nil
        isListening = false
        do {
            try stream.start(deviceIdentifier: target)
            listeningOn = target
            isListening = true
            reopenDelay = Self.minDelay
            status = "Listening for “Hey Meta, start VisionClaude”"
            print("[VoiceLaunch] Listening on \(target)")
        } catch {
            // The next roster or link change asks again.
            status = "Waiting for glasses"
            print("[VoiceLaunch] Not listening yet: \(error)")
        }
    }

    /// A pair is often listed a beat before its link is up, so every link
    /// change asks again.
    private func watchLinks() {
        linkTokens = Wearables.shared.devices.compactMap { Wearables.shared.deviceForIdentifier($0) }.map { device in
            device.addLinkStateListener { _ in
                Task { @MainActor in VoiceLaunch.shared.ensureListening() }
            }
        }
    }

    private func answer(_ invocation: any VoiceInvocation) async {
        guard let launch = invocation as? LaunchApp else {
            print("[VoiceLaunch] Ignored \(invocation)")
            return
        }
        // Answer first: Meta AI is waiting on this, not on our startup.
        let delivered = await launch.responseHandle.sendSuccess(actionOutput: nil)
        print("[VoiceLaunch] “Hey Meta, start VisionClaude” — answered: \(delivered)")
        StartRequests.shared.request(.heyMeta)
    }

    /// The channel dropped: tear it down and reopen with backoff, so a launch
    /// spoken later still lands.
    private func dropped(_ reason: String) {
        print("[VoiceLaunch] Channel dropped: \(reason)")
        if listeningOn != nil { stream?.stop() }
        stream = nil
        invocationToken = nil
        errorToken = nil
        listeningOn = nil
        isListening = false
        status = "Reconnecting"
        guard reopenTask == nil else { return }
        let delay = reopenDelay
        reopenDelay = min(reopenDelay * 2, Self.maxDelay)
        reopenTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delay)
            await Self.awaitRegistered()
            self.reopenTask = nil
            self.openStream()
        }
    }

    private static func awaitRegistered() async {
        if case .registered = Wearables.shared.registrationState { return }
        for await state in Wearables.shared.registrationStateStream() {
            if case .registered = state { return }
        }
    }
}
