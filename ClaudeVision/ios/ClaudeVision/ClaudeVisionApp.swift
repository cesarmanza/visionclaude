import AppIntents
import SwiftUI
import MWDATCore

@main
struct ClaudeVisionApp: App {
    init() {
        WearablesSDK.configure()
        // Listen for "Hey Meta, start VisionClaude" from the first moment, so a
        // voice launch that cold-starts the app is caught before any UI exists.
        VoiceLaunch.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .preferredColorScheme(.dark)
                .onOpenURL { url in
                    // Handle Meta AI callback after registration/permission
                    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                          components.queryItems?.contains(where: { $0.name == "metaWearablesAction" }) == true
                    else {
                        return // Not a DAT SDK callback
                    }

                    print("[App] Received DAT SDK callback: \(url)")
                    guard WearablesSDK.isConfigured else { return }
                    Task {
                        do {
                            _ = try await Wearables.shared.handleUrl(url)
                            print("[App] DAT SDK URL handled successfully")
                        } catch {
                            print("[App] DAT SDK URL error: \(error)")
                        }
                    }
                }
        }
    }
}

// MARK: - "Start VisionClaude" shortcut (Siri, Action Button, Shortcuts app)

/// Starts a hands-free session: connects to Claude on the Mac, starts the
/// glasses camera, says "VisionClaude is on" and starts listening. Works with
/// "Hey Siri, start VisionClaude", the iPhone Action Button (Settings → Action
/// Button → Shortcut → VisionClaude) and the Shortcuts app. Needs no Meta setup.
struct StartVisionClaudeIntent: AppIntent {
    static let title: LocalizedStringResource = "Start VisionClaude"
    static let description = IntentDescription(
        "Connects to Claude on your Mac, starts your glasses camera and starts listening."
    )
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        StartRequests.shared.request(.shortcut)
        return .result()
    }
}

struct VisionClaudeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartVisionClaudeIntent(),
            phrases: [
                "Start \(.applicationName)",
                "Turn on \(.applicationName)",
            ],
            shortTitle: "Start VisionClaude",
            systemImageName: "eyeglasses"
        )
    }
}
