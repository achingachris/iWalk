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
                // nil keeps the system's own Lock Screen material, which follows light and dark.
                .activityBackgroundTint(nil)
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .frame(maxWidth: 90, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.attributes.routeName)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    // The expanded island is shorter than the Lock Screen, so the headline is smaller.
                    VStack(spacing: 6) {
                        ProgressSection(kind: kind, state: state, headline: .headline)
                        StatsRow(kind: kind, state: state)
                    }
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                }
            } compactLeading: {
                if state.offRoute {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
                } else {
                    Image(systemName: kind.systemImage).foregroundStyle(kind.liveColor)
                }
            } compactTrailing: {
                Group {
                    if let fraction = state.fraction {
                        HStack(spacing: 4) {
                            Text("\(Int(fraction * 100))%")
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            RouteRing(value: fraction, color: kind.liveColor)
                                .frame(width: 16, height: 16)
                        }
                    } else {
                        Text(Format.distance(km: state.distanceKm))
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                }
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(kind.liveColor)
            } minimal: {
                RouteRing(value: state.fraction ?? state.distanceKm.truncatingRemainder(dividingBy: 1),
                          color: kind.liveColor)
                    .overlay {
                        // Fixed: the minimal presentation is a fixed-size circle.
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
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                ElapsedText(start: state.startedAt)
                    .font(.title.bold().monospacedDigit())
                    .fontDesign(.rounded)
                    .foregroundStyle(kind.liveColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .frame(maxWidth: 110, alignment: .trailing)
            }
            ProgressSection(kind: kind, state: state, headline: .title3)
            StatsRow(kind: kind, state: state)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        // The Lock Screen gives an activity at most 160 pt, so the largest sizes would clip.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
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
    let headline: Font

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
                        .font(headline.weight(.heavy).monospacedDigit())
                        .fontDesign(.rounded)
                        .foregroundStyle(kind.liveColor)
                    Text("done")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                } else {
                    Text("Km \(Int(state.distanceKm) + 1)")
                        .font(headline.weight(.heavy).monospacedDigit())
                        .fontDesign(.rounded)
                        .foregroundStyle(kind.liveColor)
                }
                Spacer(minLength: 8)
                Group {
                    if let remaining = state.remainingKm {
                        Text(remaining < 0.05 ? "Almost there" : "\(Format.distance(km: remaining)) left")
                    } else {
                        Text("\(Int(((1 - value) * 1000).rounded())) m to next km")
                    }
                }
                .font(.subheadline.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            }
            .lineLimit(1)
            JourneyBar(value: value, color: kind.liveColor, icon: kind.systemImage, quarters: fraction != nil)
                .frame(height: 22)
        }
    }
}

/// A system progress bar with the route's markers laid over it: the walker, a light at each
/// quarter and a flag at the end. The markers keep fixed sizes so they line up with the bar.
private struct JourneyBar: View {
    let value: Double
    let color: Color
    let icon: String
    let quarters: Bool

    var body: some View {
        ProgressView(value: value)
            .progressViewStyle(.linear)
            .tint(color)
            .overlay {
                GeometryReader { geo in
                    let width = geo.size.width
                    let x = width * value
                    ZStack(alignment: .leading) {
                        Color.clear
                        if quarters {
                            ForEach(1..<4, id: \.self) { q in
                                let reached = Double(q) / 4 <= value
                                Circle()
                                    .fill(reached ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                                    .frame(width: 4, height: 4)
                                    .offset(x: width * Double(q) / 4 - 2)
                            }
                        }
                        Image(systemName: "flag.checkered")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(value >= 1 ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .offset(x: width - 12)
                        Image(systemName: icon)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(color, in: Circle())
                            .overlay(Circle().stroke(.background, lineWidth: 2))
                            .offset(x: min(max(x - 11, 0), width - 22))
                    }
                }
                .frame(height: 22)
            }
            .accessibilityLabel("Route progress")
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
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                value
                    .font(.footnote.monospacedDigit().bold())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .background(.fill.tertiary, in: Capsule())
        }
    }
}

/// A system circular progress view in the route's colour, for the compact and minimal island.
private struct RouteRing: View {
    let value: Double
    let color: Color

    var body: some View {
        ProgressView(value: min(max(value, 0), 1))
            .progressViewStyle(.circular)
            .tint(color)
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
