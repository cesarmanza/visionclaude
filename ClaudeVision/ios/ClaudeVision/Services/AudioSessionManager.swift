import Foundation
import AVFoundation

class AudioSessionManager {
    static let shared = AudioSessionManager()

    private init() {
        setupNotifications()
    }

    /// Configure for voice chat with Bluetooth mic support (Meta Ray-Ban glasses)
    func configureForVoiceChat() throws {
        let session = AVAudioSession.sharedInstance()

        // Three setups:
        // • HFP (glasses mic over the Bluetooth hands-free link, phone-call audio
        //   both ways): only when glasses video is off, because HFP stalls the
        //   Bluetooth video.
        // • Glasses speakers (A2DP) with the mic from the video stream or the
        //   iPhone. Uses mode .default: in .voiceChat, replies stayed on the
        //   phone speaker.
        // • iPhone speaker.
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
        if Self.useHFP {
            mode = .voiceChat
            options = [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
        } else if Self.useGlassesSpeaker {
            mode = .default
            options = [.defaultToSpeaker, .allowBluetoothA2DP]
        } else {
            mode = .voiceChat
            options = [.defaultToSpeaker]
        }
        try session.setCategory(.playAndRecord, mode: mode, options: options)
        try session.setActive(true)

        // If Ray-Ban glasses are connected via Bluetooth, prefer their mic
        routeToBluetoothMicIfAvailable()
    }

    /// Settings → Meta Glasses → Glasses microphone (on by default).
    static let glassesMicKey = "useGlassesMic"
    static var useGlassesMic: Bool {
        UserDefaults.standard.object(forKey: glassesMicKey) as? Bool ?? true
    }
    /// Settings → Meta Glasses → Play replies through glasses (on by default).
    static let glassesSpeakerKey = "useGlassesSpeaker"
    static var useGlassesSpeaker: Bool {
        UserDefaults.standard.object(forKey: glassesSpeakerKey) as? Bool ?? true
    }
    /// Set by SessionViewModel when the camera source changes.
    static var glassesVideoActive = false
    private static var useHFP: Bool { useGlassesMic && !glassesVideoActive }

    /// Route audio input to Bluetooth mic (glasses) if available
    func routeToBluetoothMicIfAvailable() {
        let session = AVAudioSession.sharedInstance()
        guard Self.useHFP else {
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
               session.currentRoute.inputs.first?.portType != .builtInMic {
                try? session.setPreferredInput(builtIn)
                print("[Audio] Using iPhone mic for the audio session (glasses mic, if on, comes from the video stream)")
            }
            return
        }
        guard let availableInputs = session.availableInputs else {
            print("[Audio] No available inputs found")
            return
        }

        // Log all available inputs for debugging
        for input in availableInputs {
            print("[Audio] Available input: \(input.portName) type=\(input.portType.rawValue) uid=\(input.uid)")
        }

        // Log current route
        let currentRoute = session.currentRoute
        for input in currentRoute.inputs {
            print("[Audio] Current input route: \(input.portName) type=\(input.portType.rawValue)")
        }
        for output in currentRoute.outputs {
            print("[Audio] Current output route: \(output.portName) type=\(output.portType.rawValue)")
        }

        // Priority order: HFP first (best for mic), then any Bluetooth input
        let bluetoothTypes: [AVAudioSession.Port] = [.bluetoothHFP, .bluetoothA2DP, .bluetoothLE]
        for btType in bluetoothTypes {
            for input in availableInputs {
                if input.portType == btType {
                    do {
                        try session.setPreferredInput(input)
                        print("[Audio] ✅ Routed mic to Bluetooth: \(input.portName) (\(btType.rawValue))")
                        return
                    } catch {
                        print("[Audio] Failed to route to \(input.portName): \(error)")
                    }
                }
            }
        }

        // Also check for Ray-Ban by name as fallback
        for input in availableInputs {
            if input.portName.lowercased().contains("ray-ban") || input.portName.lowercased().contains("meta") {
                do {
                    try session.setPreferredInput(input)
                    print("[Audio] ✅ Routed mic to glasses by name: \(input.portName)")
                    return
                } catch {
                    print("[Audio] Failed to route to \(input.portName): \(error)")
                }
            }
        }

        print("[Audio] No Bluetooth mic found — using iPhone mic")
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )

        // Monitor audio route changes (glasses connect/disconnect)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }

    @objc private func handleRouteChange(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else {
            return
        }

        switch reason {
        case .newDeviceAvailable:
            // New Bluetooth device connected — try to route mic to it
            print("[Audio] New audio device connected")
            routeToBluetoothMicIfAvailable()
        case .oldDeviceUnavailable:
            print("[Audio] Audio device disconnected — falling back to iPhone mic")
        default:
            break
        }
    }

    @objc private func handleInterruption(notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else {
            return
        }

        switch type {
        case .began:
            NotificationCenter.default.post(name: .audioInterruptionBegan, object: nil)
        case .ended:
            if let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt {
                let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
                if options.contains(.shouldResume) {
                    try? configureForVoiceChat()
                    NotificationCenter.default.post(name: .audioInterruptionEnded, object: nil)
                }
            }
        @unknown default:
            break
        }
    }
}

extension Notification.Name {
    static let audioInterruptionBegan = Notification.Name("audioInterruptionBegan")
    static let audioInterruptionEnded = Notification.Name("audioInterruptionEnded")
}
