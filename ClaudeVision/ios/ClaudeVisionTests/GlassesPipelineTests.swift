import XCTest
import UIKit
import MWDATCore
import MWDATMockDevice
@testable import ClaudeVision

/// Runs on the iOS Simulator in CI with Meta's MockDeviceKit standing in for
/// real glasses — no hardware needed.
@MainActor
final class GlassesPipelineTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        try? Wearables.configure()
        UserDefaults.standard.set(true, forKey: SimulatedGlasses.enabledKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: SimulatedGlasses.enabledKey)
        UserDefaults.standard.removeObject(forKey: SimulatedGlasses.modelKey)
        await MockDeviceKit.shared.disable()
        try await super.tearDown()
    }

    // MARK: - Pure logic

    func testDisplayNamesCoverRayBanAndOakley() {
        XCTAssertEqual(RayBanManager.displayName(for: .rayBanMeta), "Ray-Ban Meta")
        XCTAssertEqual(RayBanManager.displayName(for: .oakleyMetaHSTN), "Oakley Meta HSTN")
        XCTAssertEqual(RayBanManager.displayName(for: .oakleyMetaVanguard), "Oakley Meta Vanguard")
        XCTAssertEqual(RayBanManager.displayName(for: .metaRayBanDisplay), "Meta Ray-Ban Display")
    }

    func testConnectionURLsKeepTokenOutAndUseTLSForTailscale() {
        var config = ClaudeConfig()
        config.channelToken = "secret-token"
        config.gatewayHost = "studio-mac.tail1234.ts.net"
        XCTAssertEqual(config.wsURL.absoluteString, "wss://studio-mac.tail1234.ts.net/ws")
        XCTAssertEqual(config.baseURL.absoluteString, "https://studio-mac.tail1234.ts.net")
        config.gatewayHost = "192.168.1.20"
        XCTAssertEqual(config.wsURL.absoluteString, "ws://192.168.1.20:18790/ws")
        XCTAssertFalse(config.wsURL.absoluteString.contains("secret-token"))
    }

    func testStreamFramesAreDownscaledTo640() {
        let big = UIGraphicsImageRenderer(size: CGSize(width: 1920, height: 1080)).image { ctx in
            UIColor.orange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        }
        let small = ClaudeBridge.downscale(big, maxEdge: 640)
        XCTAssertEqual(max(small.size.width, small.size.height), 640, accuracy: 1)
    }

    // MARK: - Glasses pipeline on simulated hardware

    func testSimulatedOakleyVanguardStreamsAndCapturesPhoto() async throws {
        try await runPipeline(model: .oakleyMetaVanguard, expected: .oakleyMetaVanguard)
    }

    func testSimulatedRayBanStreams() async throws {
        try await runPipeline(model: .rayBanMeta, expected: .rayBanMeta)
    }

    private func runPipeline(model: GlassesModel, expected: DeviceType) async throws {
        UserDefaults.standard.set(model.rawValue, forKey: SimulatedGlasses.modelKey)
        let manager = RayBanManager()
        manager.configure(frameInterval: 0.2, jpegQuality: 0.6)
        manager.startMonitoringRegistration()
        try manager.start()
        defer { manager.stop() }

        let deadline = Date().addingTimeInterval(45)
        while manager.latestFrame == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertNotNil(manager.latestFrame, "No frame from simulated \(model.rawValue). Status: \(manager.connectionStatus)")
        XCTAssertTrue(manager.isRunning)
        XCTAssertEqual(manager.glassesModel, expected)
        if let frame = manager.latestFrame {
            XCTAssertNotNil(UIImage(data: frame), "Frame is not a decodable JPEG")
        }

        let photo = await manager.capturePhoto()
        XCTAssertNotNil(photo, "capturePhoto returned nothing")
    }
}
