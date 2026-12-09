import Foundation
import MWDATCore
import MWDATMockDevice

/// Simulated Meta glasses, built on Meta's MockDeviceKit.
///
/// Lets the whole glasses pipeline — registration, device session, camera
/// stream, hardware photo capture — run with no glasses: in the iOS Simulator,
/// in unit tests on CI, or on a phone before your glasses arrive. Turn it on in
/// Settings → Meta Glasses → Simulated glasses. It is on by default in the
/// Simulator, where real glasses can't connect.
@MainActor
enum SimulatedGlasses {
    nonisolated static let enabledKey = "simulatedGlasses"
    nonisolated static let modelKey = "simulatedGlassesModel"

    /// Models MockDeviceKit can simulate, in the order shown in Settings.
    nonisolated static let models: [(rawValue: String, name: String)] = [
        (GlassesModel.oakleyMetaVanguard.rawValue, "Oakley Meta Vanguard"),
        (GlassesModel.oakleyMetaHSTN.rawValue, "Oakley Meta HSTN"),
        (GlassesModel.rayBanMeta.rawValue, "Ray-Ban Meta"),
        (GlassesModel.metaRayBanDisplay.rawValue, "Meta Ray-Ban Display"),
    ]

    nonisolated static var defaultOn: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    /// Whether the user (or the Simulator default) wants simulated glasses.
    static var isRequested: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? defaultOn
    }

    static var requestedModel: GlassesModel {
        GlassesModel(rawValue: UserDefaults.standard.string(forKey: modelKey) ?? "") ?? .oakleyMetaVanguard
    }

    static var isActive: Bool { MockDeviceKit.shared.isEnabled }

    /// The simulated pair currently paired, if any.
    private(set) static var current: (any MockGlasses)?

    /// Says "Hey Meta, start VisionClaude" on the simulated glasses. Returns
    /// false when no voice-launch listener is connected to them yet.
    @discardableResult
    static func simulateVoiceLaunch() -> Bool {
        guard let voice = current?.services.voiceInvocation, voice.hasConnectedApps else { return false }
        return voice.simulateLaunchAppAction() != nil
    }

    /// Pairs a fresh simulated pair of glasses that is powered on, unfolded and
    /// being worn, streaming the bundled test feed (or the phone's back camera
    /// on a real device when no feed file is bundled).
    @discardableResult
    static func enable(model: GlassesModel) throws -> any MockGlasses {
        let kit = MockDeviceKit.shared
        if !kit.isEnabled {
            kit.enable(config: MockDeviceKitConfig(initiallyRegistered: true, initialPermissionsGranted: true))
        }
        for device in kit.pairedDevices {
            kit.unpairDevice(device)
        }
        let glasses = try kit.pairGlasses(model: model)
        current = glasses
        glasses.powerOn()
        glasses.unfold()
        glasses.don()

        let camera = glasses.services.camera
        // Test feed: HEVC (hvc1) like the glasses' own stream, 540×960 @ 30 fps.
        if let feed = Bundle.main.url(forResource: "SimulatedGlassesFeed", withExtension: "mp4") {
            camera.setCameraFeed(fileURL: feed)
            print("[SimulatedGlasses] Camera feed: \(feed.lastPathComponent)")
        } else {
            camera.setCameraFeed(cameraFacing: .back)
            print("[SimulatedGlasses] No bundled feed — using the phone's back camera")
        }
        if let photo = Bundle.main.url(forResource: "SimulatedGlassesPhoto", withExtension: "jpg") {
            camera.setCapturedImage(fileURL: photo)
            glasses.services.cameraCapture.setCapturedPhoto(fileURL: photo)
        }
        print("[SimulatedGlasses] Paired simulated \(model.rawValue)")
        return glasses
    }

    static func disable() {
        guard MockDeviceKit.shared.isEnabled else { return }
        MockDeviceKit.shared.disable()
        current = nil
        print("[SimulatedGlasses] Disabled")
    }
}
