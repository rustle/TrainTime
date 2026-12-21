import SwiftUI

/// Re-evaluates its content as time passes, so ages keep up with the clock.
/// Content reads the time from the injected staleness policy.
struct FreshnessTicker<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        TimelineView(.periodic(from: Date(timeIntervalSinceReferenceDate: 0),
                               by: 30)) { _ in
            content()
        }
    }
}

/// Says that what's on screen is old, that a refresh failed, or both.
struct FreshnessNotice: View {
    /// Nil while the data is fresh.
    let age: DataAge?
    let refreshFailed: Bool
    /// Listed trains that couldn't be fetched and have nothing stored to
    /// show, so no row stands in for them.
    var missingTrainCount: Int = 0
    var body: some View {
        if refreshFailed || age != nil || missingTrainCount > 0 {
            Label {
                VStack(alignment: .leading,
                       spacing: 2) {
                    if refreshFailed {
                        Text("Couldn\u{2019}t refresh")
                            .fontWeight(.semibold)
                    }
                    if missingTrainCount == 1 {
                        Text("1 train couldn\u{2019}t be loaded")
                    } else if missingTrainCount > 1 {
                        Text("\(missingTrainCount) trains couldn\u{2019}t be loaded")
                    }
                    if let age {
                        Text(age.description)
                    }
                }
            } icon: {
                Image(systemName: refreshFailed || missingTrainCount > 0 ? "exclamationmark.arrow.circlepath" : "clock.arrow.circlepath")
            }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
        }
    }
}

/// Says that something the user asked for didn't happen.
struct FailureNotice: View {
    let text: LocalizedStringKey
    var body: some View {
        Label(text,
              systemImage: "exclamationmark.arrow.circlepath")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// The age under a single stale row.
struct TrainAgeLabel: View {
    let age: DataAge?
    var body: some View {
        if let age {
            // Not a Label. A list lines label icons up in a column of their
            // own, which indents the text and moves the row separator.
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath")
                    .accessibilityHidden(true)
                Text(age.description)
            }
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

#if DEBUG
#Preview {
    let now = Date.now
    let age = DataAge(fetchedAt: now.addingTimeInterval(-12 * 60),
                      now: now)
    List {
        FreshnessNotice(age: age,
                        refreshFailed: false)
        FreshnessNotice(age: age,
                        refreshFailed: true)
        FreshnessNotice(age: nil,
                        refreshFailed: true)
        FreshnessNotice(age: nil,
                        refreshFailed: false,
                        missingTrainCount: 3)
        TrainAgeLabel(age: age)
    }
}
#endif // DEBUG
