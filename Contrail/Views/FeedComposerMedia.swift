import SwiftUI

// The composer's photo controls (FlightFeedView.swift, FeedComposer): the switch that lets a photo's location go with
// it, and the upload's progress bar.

enum FeedComposerText {
    /// The footer under the photo, saying what leaves the phone.
    static func photoFooter(sharesLocation: Bool) -> String {
        if sharesLocation {
            return String(localized: "Contrail sends a smaller copy without camera details. Where it was taken goes with it, to about 10 metres, and anyone on the feed can see it.")
        }
        return String(localized: "Contrail sends a smaller copy without the photo's location or camera details.")
    }
}

/// Off unless the person turns it on, for each photo.
struct FeedLocationToggle: View {
    @ObservedObject var upload: FeedUploadModel

    var body: some View {
        Toggle(isOn: binding) {
            Label(String(localized: "Share where it was taken"), systemImage: "location")
        }
        .disabled(upload.isPreparing)
        .accessibilityIdentifier("feed.composer.location")
    }

    private var binding: Binding<Bool> {
        Binding(
            get: { upload.shareLocation },
            set: { on in Task { await upload.setShareLocation(on) } }
        )
    }
}

/// The post's progress while its photo goes up.
struct FeedUploadProgressRow: View {
    var progress: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(String(localized: "Uploading the photo…"))
                    .font(.subheadline)
                Spacer(minLength: 8)
                Text(progress.formatted(.percent.precision(.fractionLength(0))))
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(Theme.muted)
            }
            ProgressView(value: min(1, max(0, progress)))
                .tint(Theme.sky)
                .animation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion), value: progress)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(String(localized: "Uploading the photo…")))
        .accessibilityValue(Text(progress.formatted(.percent.precision(.fractionLength(0)))))
        .accessibilityIdentifier("feed.composer.progress")
    }
}
