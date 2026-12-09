import Foundation

struct ClaudeConfig: Codable {
    var gatewayHost: String = "your-mac.local"
    var gatewayPort: Int = 18790
    var videoFrameInterval: TimeInterval = 1.0
    var videoJPEGQuality: Double = 0.85
    var speechPauseThreshold: TimeInterval = 1.5
    var elevenLabsAPIKey: String = ""
    var elevenLabsVoiceId: String = "21m00Tcm4TlvDq8ikWAM" // Rachel (default)
    var channelToken: String = ""

    /// Tailscale Serve hostnames (*.ts.net) get real HTTPS certificates on port 443,
    /// so the app switches to https/wss automatically for them.
    var usesTLS: Bool { gatewayHost.lowercased().hasSuffix(".ts.net") }

    var baseURL: URL {
        var comps = URLComponents()
        comps.scheme = usesTLS ? "https" : "http"
        comps.host = gatewayHost.isEmpty ? "localhost" : gatewayHost
        if !usesTLS { comps.port = gatewayPort }
        return comps.url ?? URL(string: "http://localhost:18790")!
    }

    /// The token travels only in the Authorization header (never in the URL,
    /// where proxies and logs can capture it).
    var wsURL: URL {
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.scheme = usesTLS ? "wss" : "ws"
        comps.path = "/ws"
        return comps.url!
    }

    var chatURL: URL { baseURL.appendingPathComponent("chat") }
    var healthURL: URL { baseURL.appendingPathComponent("health") }
    var toolsURL: URL { baseURL.appendingPathComponent("tools") }

    // MARK: - Persistence

    private static let storageKey = "ClaudeConfig"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    static func load() -> ClaudeConfig {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let config = try? JSONDecoder().decode(ClaudeConfig.self, from: data) else {
            return ClaudeConfig()
        }
        return config
    }
}
