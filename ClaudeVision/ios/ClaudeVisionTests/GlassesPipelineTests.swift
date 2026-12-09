import XCTest
import UIKit
@testable import ClaudeVision

/// Runs on the iOS Simulator in CI with Meta's MockDeviceKit standing in for
/// real glasses — no hardware needed. The tests drive the SDK only through
/// app code (SimulatedGlasses, RayBanManager) so there is exactly one copy of
/// the SDK in the process: the app's, configured at launch.
@MainActor
final class GlassesPipelineTests: XCTestCase {

    override func setUp() async throws {
        try await super.setUp()
        UserDefaults.standard.set(true, forKey: SimulatedGlasses.enabledKey)
    }

    override func tearDown() async throws {
        UserDefaults.standard.removeObject(forKey: SimulatedGlasses.enabledKey)
        UserDefaults.standard.removeObject(forKey: SimulatedGlasses.modelKey)
        SimulatedGlasses.disable()
        try await super.tearDown()
    }

    // MARK: - Pure logic

    func testSDKSupportsRayBanAndOakleyModels() {
        let names = RayBanManager.supportedModelNames
        for expected in ["Ray-Ban Meta", "Oakley Meta HSTN", "Oakley Meta Vanguard", "Meta Ray-Ban Display"] {
            XCTAssertTrue(names.contains(expected), "SDK device types missing \(expected): \(names)")
        }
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
        try await runPipeline(modelID: "oakleyMetaVanguard", expectedName: "Oakley Meta Vanguard")
    }

    func testSimulatedRayBanStreams() async throws {
        try await runPipeline(modelID: "rayBanMeta", expectedName: "Ray-Ban Meta")
    }

    private func runPipeline(modelID: String, expectedName: String) async throws {
        XCTAssertTrue(SimulatedGlasses.models.contains { $0.rawValue == modelID }, "unknown simulated model \(modelID)")
        UserDefaults.standard.set(modelID, forKey: SimulatedGlasses.modelKey)
        let manager = RayBanManager()
        manager.configure(frameInterval: 0.2, jpegQuality: 0.6)
        manager.startMonitoringRegistration()
        try manager.start()
        defer { manager.stop() }

        let deadline = Date().addingTimeInterval(45)
        while manager.latestFrame == nil, Date() < deadline {
            try await Task.sleep(nanoseconds: 250_000_000)
        }
        XCTAssertNotNil(manager.latestFrame, "No frame from simulated \(modelID). Status: \(manager.connectionStatus)")
        XCTAssertTrue(manager.isRunning)
        XCTAssertEqual(manager.glassesModelName, expectedName)
        if let frame = manager.latestFrame {
            XCTAssertNotNil(UIImage(data: frame), "Frame is not a decodable JPEG")
        }

        let photo = await manager.capturePhoto()
        XCTAssertNotNil(photo, "capturePhoto returned nothing")
    }
}
