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
