import SwiftUI
import iWalkCore

/// Starts a walk, hike or run straight away, with no planned route. iWalk records the path, and
/// when it ends asks whether to save it as a route (SaveWalkSheet). With the Watch app installed,
/// it asks whether to record on the Watch (heart rate, and the iPhone shows it live) or the iPhone.
///
/// A plain button and a dialog rather than a Menu: a full-width Menu label inside the planner
/// panel's ViewThatFits sent layout into a loop that froze the app.
struct QuickStartButton: View {
    let activity: ActivityKind

    @Environment(AppServices.self) private var services
    @Environment(PhoneSync.self) private var sync
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @State private var startingOnWatch = false
    @State private var message: String?
    @State private var choosingDevice = false

    private var busy: Bool { tracking.state != .idle || mirror.isActive || startingOnWatch }
    private var title: String { "Start a \(activity.title.lowercased()) now" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                if sync.canStartOnWatch { choosingDevice = true } else { startOnPhone() }
            } label: {
                label
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(activity.liveColor)
            .disabled(busy)
            .accessibilityHint("Records your path without a planned route")
            .confirmationDialog(title, isPresented: $choosingDevice, titleVisibility: .visible) {
                Button("On Apple Watch", action: startOnWatch)
                Button("On iPhone", action: startOnPhone)
            } message: {
                Text("Wearing your Watch? Start there: it records heart rate and the iPhone shows it live.")
            }

            Text(message ?? "No plan needed. iWalk records your path, and asks afterwards whether to save it as a route.")
                .font(.footnote)
                .foregroundStyle(message == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)
        }
        .sensoryFeedback(.start, trigger: tracking.state) { _, new in new == .running }
    }

    private var label: some View {
        HStack {
            if startingOnWatch { ProgressView() }
            Label(startingOnWatch ? "Starting on Watch…" : title, systemImage: "play.fill")
        }
        .font(.headline)
        .frame(maxWidth: .infinity)
    }

    private func startOnPhone() {
        message = nil
        tracking.start(route: nil, activity: activity)
        message = tracking.lastError
    }

    private func startOnWatch() {
        message = nil
        startingOnWatch = true
        Task {
            message = await services.startOnWatch(activity: activity, route: nil)
            startingOnWatch = false
        }
    }
}
