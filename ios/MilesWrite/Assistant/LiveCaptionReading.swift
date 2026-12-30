import SwiftUI

/// A read-only snapshot of the exact offered caption in one live visit.
/// It never grants recording, replay, request, or writing permission.
struct LiveCaptionReading: Identifiable, Equatable {
    static let previewLimit = 440
    let id = UUID()
    let scope: TutorCanvasShortcutScope
    let words: String

    static func isTruncated(_ words: String) -> Bool { words.count > previewLimit }
    static func preview(_ words: String) -> String { String(words.suffix(previewLimit)) }
}

struct LiveCaptionReadingContent: View {
    let words: String
    let phaseLabel: String
    let monitoring: Bool
    #if DEBUG && targetEnvironment(simulator)
    @State private var fixtureTextY: CGFloat? = nil
    private var reportsFixtureScroll: Bool {
        guard let fixture = OpeningUITestFixture.active, fixture.holdA else { return false }
        return ProcessInfo.processInfo.environment["MW_UI_LIVE_CAPTION_B"] == fixture.b.uuidString
    }
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Retain live microphone/lecture status even while reading an older
            // segment. Do not open the audio input or change its state here.
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: phaseLabel).font(.subheadline.weight(.semibold))
                    #if DEBUG && targetEnvironment(simulator)
                    .accessibilityIdentifier("live-caption-phase")
                    .accessibilityValue(Text(verbatim: reportsFixtureScroll
                        ? fixtureTextY.map { String(Int($0.rounded())) } ?? "pending" : ""))
                    #endif
                if monitoring {
                    Label(String(localized: "麦克风开启 · 说「等一下」可打断", table: "Assistant"), systemImage: "mic.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
            Divider()
            ScrollView {
                // This is the complete original local text, including its first
                // characters. SwiftUI text wraps and scales with Dynamic Type.
                Text(verbatim: words).font(.body)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().accessibilityIdentifier("live-full-caption-text")
                    #if DEBUG && targetEnvironment(simulator)
                    .onGeometryChange(for: CGFloat.self) { geometry in
                        geometry.frame(in: .named("live-caption-fixture-scroll")).minY
                    } action: { y in
                        if reportsFixtureScroll, y.isFinite { fixtureTextY = y }
                    }
                    #endif
            }.accessibilityIdentifier("live-full-caption-scroll")
            #if DEBUG && targetEnvironment(simulator)
            .coordinateSpace(name: "live-caption-fixture-scroll")
            #endif
        }
    }
}
