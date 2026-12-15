import ActivityKit
import SwiftUI
import WidgetKit
import iWalkCore

@main
struct iWalkWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RouteLiveActivity()
    }
}

/// Lock screen and Dynamic Island for a walk in progress. Drawn entirely from ContentState,
/// which the app updates locally every ~7 s; no network or push involved.
struct RouteLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RouteActivityAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.82))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let kind = context.attributes.activity
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    ActivityBadge(kind: kind, size: 36)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ElapsedText(start: state.startedAt)
                        .font(.title3.monospacedDigit().bold())
                        .foregroundStyle(kind.liveColor)
                        .frame(maxWidth: 90)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.routeName).font(.headline).lineLimit(1)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        ProgressSection(kind: kind, state: state)
                        StatsRow(kind: kind, state: state)
                    }
                    .padding(.top, 4)
                }
            } compactLeading: {
                if state.offRoute {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                } else {
                    Image(systemName: kind.systemImage).foregroundStyle(kind.liveColor)
                }
            } compactTrailing: {
                if let fraction = state.fraction {
                    HStack(spacing: 4) {
                        Text("\(Int(fraction * 100))%")
                            .font(.caption.bold().monospacedDigit())
                            .foregroundStyle(kind.liveColor)
                        MiniRing(fraction: fraction, color: kind.liveColor)
                            .frame(width: 16, height: 16)
                    }
                } else {
                    Text(Format.distance(km: state.distanceKm))
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(kind.liveColor)
                }
            } minimal: {
                MiniRing(fraction: state.fraction ?? state.distanceKm.truncatingRemainder(dividingBy: 1),
                         color: kind.liveColor)
                    .overlay {
                        Image(systemName: kind.systemImage).font(.system(size: 9, weight: .bold))
                    }
            }
            .keylineTint(kind.liveColor)
        }
    }
}

/// Kept under the Lock Screen's 160 pt height limit, so nothing gets squeezed against the edges.
private struct LockScreenView: View {
    let attributes: RouteActivityAttributes
    let state: RouteActivityAttributes.ContentState

    var body: some View {
        let kind = attributes.activity
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ActivityBadge(kind: kind, size: 32)
                VStack(alignment: .leading, spacing: 1) {
                    Text(attributes.routeName)
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text(state.fromWatch ? "LIVE · Apple Watch" : "LIVE")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 8)
                ElapsedText(start: state.startedAt)
                    .font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(kind.liveColor)
                    .frame(maxWidth: 110, alignment: .trailing)
            }
            ProgressSection(kind: kind, state: state)
            StatsRow(kind: kind, state: state)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background {
            kind.liveColor.opacity(0.16)
        }
    }
}

/// The activity's icon in a circle of its colours.
private struct ActivityBadge: View {
    let kind: ActivityKind
    let size: CGFloat

    var body: some View {
        Image(systemName: kind.systemImage)
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(kind.liveColor, in: Circle())
    }
}

/// % done and km left over a bar along the route, with the walker on it, lights at each quarter
/// and a flag at the end. On a walk without a route, progress through the current km.
private struct ProgressSection: View {
    let kind: ActivityKind
    let state: RouteActivityAttributes.ContentState

    var body: some View {
        let fraction = state.fraction
        let value = fraction ?? state.distanceKm.truncatingRemainder(dividingBy: 1)
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if state.offRoute {
                    Label("Off route", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.heavy))
                        .foregroundStyle(.red)
                } else if let fraction {
                    Text("\(Int(fraction * 100))%")
                        .font(.system(size: 18, weight: .heavy, design: .rounded).monospacedDigit())
                        .foregroundStyle(kind.liveColor)
                    Text("done").font(.caption.weight(.semibold)).foregroundStyle(.white.opacity(0.6))
                } else {
                    Text("Km \(Int(state.distanceKm) + 1)")
                        .font(.system(size: 18, weight: .heavy, design: .rounded))
                        .foregroundStyle(kind.liveColor)
                }
                Spacer()
                if let remaining = state.remainingKm {
                    Text(remaining < 0.05 ? "Almost there" : "\(Format.distance(km: remaining)) left")
                        .font(.subheadline.weight(.bold))
                } else {
                    Text("\(Int(((1 - value) * 1000).rounded())) m to next km")
                        .font(.subheadline.weight(.bold))
                }
            }
            JourneyBar(value: value, color: kind.liveColor, icon: kind.systemImage, quarters: fraction != nil)
                .frame(height: 22)
        }
    }
}

private struct JourneyBar: View {
    let value: Double
    let color: Color
    let icon: String
    let quarters: Bool

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let x = width * value
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15)).frame(height: 10)
                Capsule()
                    .fill(color)
                    .frame(width: max(10, x), height: 10)
                if quarters {
                    ForEach(1..<4, id: \.self) { q in
                        let reached = Double(q) / 4 <= value
                        Circle()
                            .fill(reached ? Color.white : Color.white.opacity(0.35))
                            .frame(width: 4, height: 4)
                            .offset(x: width * Double(q) / 4 - 2)
                    }
                }
                Image(systemName: "flag.checkered")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(value >= 1 ? Color.green : Color.white.opacity(0.6))
                    .offset(x: width - 12)
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(color))
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .offset(x: min(max(x - 11, 0), width - 22))
            }
            .frame(maxHeight: .infinity)
        }
    }
}

/// One line of pills: distance, pace, and heart rate or the estimated finish time.
private struct StatsRow: View {
    let kind: ActivityKind
    let state: RouteActivityAttributes.ContentState

    private var finish: Date? {
        guard let remaining = state.remainingKm, let pace = state.paceSecPerKm,
              pace.isFinite, pace > 0, pace < 3600 else { return nil }
        return Date.now.addingTimeInterval(remaining * pace)
    }

    var body: some View {
        HStack(spacing: 6) {
            Pill(icon: "figure.walk", tint: kind.liveColor) { Text(Format.distance(km: state.distanceKm)) }
            Pill(icon: "speedometer", tint: .teal) { Text(Format.pace(secondsPerKm: state.paceSecPerKm)) }
            if let hr = state.heartRate {
                Pill(icon: "heart.fill", tint: .pink) { Text("\(Int(hr)) bpm") }
            } else if let finish {
                Pill(icon: "flag.checkered", tint: .orange) { Text(finish, style: .time) }
            }
        }
    }

    private struct Pill<Value: View>: View {
        let icon: String
        let tint: Color
        @ViewBuilder let value: Value

        var body: some View {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(tint)
                value
                    .font(.footnote.monospacedDigit().bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(tint.opacity(0.24), in: Capsule())
        }
    }
}

private struct MiniRing: View {
    let fraction: Double
    let color: Color

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.2), lineWidth: 3)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(color,
                        style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

/// Counts up on its own between updates, so the clock stays live with no app work.
private struct ElapsedText: View {
    let start: Date

    var body: some View {
        Text(timerInterval: start...Date.distantFuture, countsDown: false)
            .multilineTextAlignment(.trailing)
    }
}
