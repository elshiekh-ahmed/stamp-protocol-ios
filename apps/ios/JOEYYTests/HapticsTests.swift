import CoreHaptics
import XCTest
@testable import JOEYY

@MainActor
final class HapticsTests: XCTestCase {
    func testEveryPatternIsValid() throws {
        for event in HapticEvent.allCases {
            XCTAssertNoThrow(try CHHapticPattern(events: HapticsService.events(for: event), parameters: []), "\(event)")
        }
    }

    /// Rarer moments get bigger patterns (game-feel's rarity gradient): stamp < full card < claimed reward.
    func testRarerMomentsFeelBigger() {
        func size(_ event: HapticEvent) -> Double {
            HapticsService.events(for: event).reduce(0) { total, event in
                let intensity = event.eventParameters.first { $0.parameterID == .hapticIntensity }?.value ?? 0
                return total + Double(intensity) * max(event.duration, 0.05)
            }
        }
        XCTAssertLessThan(size(.stamp), size(.cardFull))
        XCTAssertLessThan(size(.cardFull), size(.rewardClaimed))
        XCTAssertLessThan(size(.scanFailed), size(.stamp))
    }

    func testTheSwitchInYouTurnsVibrationsOff() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "HapticsTests"))
        defaults.removePersistentDomain(forName: "HapticsTests")
        let haptics = HapticsService(defaults: defaults)
        XCTAssertTrue(haptics.isEnabled, "On unless switched off")
        defaults.set(false, forKey: HapticsService.enabledKey)
        XCTAssertFalse(haptics.isEnabled)
        haptics.fire(.rewardClaimed) // Must be a silent no-op, never a crash.
    }
}
