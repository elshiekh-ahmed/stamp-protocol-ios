import CoreHaptics
import SwiftUI

/// The moments that get their own vibration (see .claude/skills/game-feel). Views and stores name the moment; the
/// pattern lives here, so it can be retuned on a phone without touching the call sites. Bigger, rarer moments get
/// bigger patterns: a stamp < a full card < claiming the reward.
enum HapticEvent: CaseIterable {
    /// The punch hits the card: a light click, then a solid thunk.
    case stamp
    /// The card is full: three rising taps and a swell.
    case cardFull
    /// A free reward is claimed: the biggest pattern in the app.
    case rewardClaimed
    /// A reward is marked used at the counter: a two-hit rubber stamp.
    case rewardUsed
    /// A scan didn't count (already used, unreadable, offline): a soft double "nope".
    case scanFailed
    /// A cafe card is added or restored.
    case cardAdded
}

/// Plays the app's custom vibrations with Core Haptics. One owner per moment: only this service plays these
/// patterns, and the person can switch them off in You (the system has no global switch for Core Haptics).
/// On the Simulator and devices without haptics it does nothing.
@MainActor @Observable
final class HapticsService {
    static let enabledKey = "hapticsEnabled"

    private let defaults: UserDefaults
    private var engine: CHHapticEngine?
    private let supportsHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var isEnabled: Bool {
        defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    func fire(_ event: HapticEvent) {
        guard supportsHaptics, isEnabled else { return }
        do {
            let engine = try startedEngine()
            let player = try engine.makePlayer(with: CHHapticPattern(events: Self.events(for: event), parameters: []))
            try player.start(atTime: CHHapticTimeImmediate)
        } catch {
            // A missed vibration is never worth interrupting anyone for; the next one restarts the engine.
            self.engine = nil
        }
    }

    /// Stop on background; the next fire starts it again.
    func stop() {
        engine?.stop()
        engine = nil
    }

    private func startedEngine() throws -> CHHapticEngine {
        if let engine { return engine }
        let engine = try CHHapticEngine()
        engine.playsHapticsOnly = true
        engine.isAutoShutdownEnabled = true
        engine.stoppedHandler = { [weak self] _ in Task { @MainActor in self?.engine = nil } }
        engine.resetHandler = { [weak self] in Task { @MainActor in self?.engine = nil } }
        try engine.start()
        self.engine = engine
        return engine
    }

    // MARK: Patterns (starting points; tune on a phone, the Simulator plays no haptics)

    private static func tap(_ time: TimeInterval, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticTransient, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: time)
    }

    private static func hum(_ time: TimeInterval, _ duration: TimeInterval, _ intensity: Float, _ sharpness: Float) -> CHHapticEvent {
        CHHapticEvent(eventType: .hapticContinuous, parameters: [
            CHHapticEventParameter(parameterID: .hapticIntensity, value: intensity),
            CHHapticEventParameter(parameterID: .hapticSharpness, value: sharpness),
        ], relativeTime: time, duration: duration)
    }

    static func events(for event: HapticEvent) -> [CHHapticEvent] {
        switch event {
        case .stamp:
            [tap(0, 0.45, 0.9), tap(0.045, 1.0, 0.55), hum(0.05, 0.07, 0.45, 0.15)]
        case .cardFull:
            [tap(0, 0.5, 0.4), tap(0.11, 0.7, 0.5), tap(0.22, 1.0, 0.7), hum(0.26, 0.35, 0.55, 0.3)]
        case .rewardClaimed:
            [tap(0, 0.45, 0.4), tap(0.1, 0.6, 0.5), tap(0.2, 0.8, 0.6), tap(0.3, 1.0, 0.8),
             hum(0.34, 0.6, 0.7, 0.35), tap(1.0, 0.6, 1.0), tap(1.12, 0.8, 1.0)]
        case .rewardUsed:
            [tap(0, 0.9, 0.6), tap(0.13, 0.6, 0.3)]
        case .scanFailed:
            [tap(0, 0.55, 0.2), tap(0.12, 0.55, 0.2)]
        case .cardAdded:
            [tap(0, 0.65, 0.45), tap(0.08, 0.35, 0.6)]
        }
    }
}

/// The small press vibrations on buttons (SwiftUI's own) follow the same switch in You.
enum Haptic {
    @MainActor static var on: Bool {
        UserDefaults.standard.object(forKey: HapticsService.enabledKey) as? Bool ?? true
    }
}
