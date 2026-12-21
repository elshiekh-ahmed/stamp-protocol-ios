#if JOEYY_DEV
import SwiftUI

/// A dev-only stage for the stamp animation: it punches a sample card once a second or so until it's full, waits,
/// and starts again. Open it with the launch arguments "-ui-testing -motion-lab" (Tools/motion-video.sh records it).
struct MotionLabView: View {
    @State private var stamps = 0
    private let place = Place.samples[0]
    /// A visit a week, ending today.
    private var sampleDates: [Date] {
        (0..<place.requiredPunches).map { Date.now.addingTimeInterval(Double($0 - place.requiredPunches + 1) * 7 * 86_400) }
    }

    var body: some View {
        VStack(spacing: 32) {
            PageTitle(text: "Stamp motion")
            PunchCard(place: place, stamps: stamps, stampDates: sampleDates, cardNumber: 2)
                .padding(.horizontal, 24)
            Text("\(stamps) of \(place.requiredPunches) stamps")
                .font(.system(.title2, design: .rounded).weight(.heavy))
                .contentTransition(.numericText(value: Double(stamps)))
                .animation(.snappy, value: stamps)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { AppBackground() }
        .task {
            // "-motion-start N" begins with N stamps already on the card, to reach the full card sooner.
            let arguments = ProcessInfo.processInfo.arguments
            if let index = arguments.firstIndex(of: "-motion-start"), index + 1 < arguments.count,
               let start = Int(arguments[index + 1]) {
                stamps = min(max(start, 0), place.requiredPunches - 1)
            }
            try? await Task.sleep(for: .seconds(1.5))
            while !Task.isCancelled {
                if stamps < place.requiredPunches {
                    stamps += 1
                    try? await Task.sleep(for: .seconds(stamps == place.requiredPunches ? 3.5 : 1.3))
                } else {
                    stamps = 0
                    try? await Task.sleep(for: .seconds(1.5))
                }
            }
        }
    }
}
#endif
