import Charts
import MapKit
import SwiftUI
import iWalkCore

/// Everything the live screen shows, from a phone walk or one mirrored from the Watch.
struct LiveData {
    /// When the walk started: milestones already shown for it are remembered under this.
    var walkKey: Date?
    var activity: ActivityKind
    var title: String
    var doneKm: Double
    /// Along the route, from where you are to the end; nil without a route.
    var remainingKm: Double?
    var route: RouteDTO?
    var paceSecPerKm: Double?
    var averagePaceSecPerKm: Double?
    var heartRate: Double?
    /// The recorded track; empty for Watch walks, which keep theirs on the Watch.
    var track: [TrackPoint] = []
    var gpsAccuracyM: Double?
    var elapsed: (Date) -> TimeInterval

    var totalKm: Double? { route.map(\.distanceKm).flatMap { $0 > 0 ? $0 : nil } }

    var fraction: Double? {
        guard let remainingKm, let totalKm else { return nil }
        return min(max(1 - remainingKm / totalKm, 0), 1)
    }

    /// How far along the route, in km.
    var alongKm: Double? {
        guard let remainingKm, let totalKm else { return nil }
        return max(0, totalKm - remainingKm)
    }
}

/// Milestones already celebrated, per walk, so leaving and reopening the live screen, or GPS
/// jitter around a quarter mark, never shows one twice.
@MainActor
private enum Milestones {
    static var reached: [Date: Int] = [:]
}

/// The panel under the map during a walk: three pages (progress, terrain, pace) and live chips.
struct LiveDashboard: View {
    let data: LiveData

    @State private var page = Page.progress
    @State private var banner: String?
    @State private var cheer = 0
    @State private var reachedHere = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room for the pages; grows with the text size.
    @ScaledMetric(relativeTo: .title) private var pageHeight: CGFloat = 196
    @ScaledMetric(relativeTo: .headline) private var iconSize: CGFloat = 34

    enum Page: String, CaseIterable, Identifiable {
        case progress = "Progress", terrain = "Terrain", pace = "Pace"
        var id: Self { self }
        var icon: String {
            switch self {
            case .progress: "circle.dashed.inset.filled"
            case .terrain: "mountain.2.fill"
            case .pace: "speedometer"
            }
        }
    }

    private var pages: [Page] {
        Page.allCases.filter { $0 != .terrain || (data.route?.elevProfile?.count ?? 0) > 2 }
    }

    /// 0 to 4: which quarter of the route has been passed.
    private var quarter: Int { data.fraction.map { Int(($0 * 4).rounded(.down)) } ?? 0 }

    var body: some View {
        VStack(spacing: 12) {
            header
            TabView(selection: $page) {
                ForEach(pages) { p in
                    Group {
                        switch p {
                        case .progress: ProgressPage(data: data)
                        case .terrain: TerrainPage(data: data)
                        case .pace: PacePage(data: data)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .tag(p)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .frame(height: pageHeight)
            pagePicker
            chips
        }
        .overlay(alignment: .top) {
            if let banner {
                MilestoneBanner(text: banner, color: data.activity.liveColor)
                    .offset(y: 40)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .sensoryFeedback(.success, trigger: cheer)
        .onAppear {
            // Opening the screen part way through a walk shouldn't replay milestones already passed.
            if data.walkKey.flatMap({ Milestones.reached[$0] }) == nil {
                reachedHere = data.fraction == nil ? Int(data.doneKm) : quarter
                if let key = data.walkKey { Milestones.reached[key] = reachedHere }
            }
        }
        .onChange(of: quarter) { _, new in reach(new) }
        .onChange(of: Int(data.doneKm)) { _, new in
            // Free walks: a small cheer at each kilometre.
            guard data.fraction == nil, new > 0 else { return }
            reach(new, text: "\(new) km!")
        }
    }

    private func reach(_ step: Int, text: String? = nil) {
        let already = data.walkKey.flatMap { Milestones.reached[$0] } ?? reachedHere
        guard step > already else { return }
        reachedHere = step
        if let key = data.walkKey { Milestones.reached[key] = step }
        let message = text ?? ["", "A quarter done", "Halfway there!", "Three quarters done", "Route complete!"][min(step, 4)]
        cheer += 1
        withAnimation(reduceMotion ? .easeInOut : .spring(duration: 0.45, bounce: 0.4)) { banner = message }
        Task {
            try? await Task.sleep(for: .seconds(3.2))
            withAnimation(.easeOut) { if banner == message { banner = nil } }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: data.activity.systemImage)
                .font(.callout.bold())
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(data.activity.liveColor, in: Circle())
            Text(data.title).font(.headline).lineLimit(1)
            LivePill()
            Spacer(minLength: 0)
            if let accuracy = data.gpsAccuracyM { GPSBars(accuracyM: accuracy) }
        }
    }

    private var pagePicker: some View {
        Picker("Dashboard page", selection: $page.animation(reduceMotion ? nil : .snappy)) {
            ForEach(pages) { p in
                Label(p.rawValue, systemImage: p.icon).tag(p)
            }
        }
        .adaptiveSegmentedPicker()
    }

    private var chips: some View {
        HStack(spacing: 8) {
            LiveChip(title: "Distance", value: Format.distance(km: data.doneKm), icon: "figure.walk", tint: data.activity.liveColor)
            LiveChip(title: "Avg pace", value: Format.pace(secondsPerKm: data.averagePaceSecPerKm), icon: "gauge.with.needle", tint: .teal)
            HeartChip(bpm: data.heartRate)
        }
    }
}

// MARK: Pages

/// The ring with % done, the time, km left and the finish time, then the route as a bar.
private struct ProgressPage: View {
    let data: LiveData
    @ScaledMetric(relativeTo: .largeTitle) private var ringSize: CGFloat = 128

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 18) {
                ProgressRing(data: data).frame(width: min(ringSize, 180), height: min(ringSize, 180))
                VStack(alignment: .leading, spacing: 4) {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text(Format.duration(data.elapsed(ctx.date)))
                            .font(.system(.largeTitle, design: .rounded, weight: .bold).monospacedDigit())
                            .contentTransition(.numericText())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                    }
                    if let remaining = data.remainingKm {
                        Text(remaining < 0.05 ? "Almost there" : "\(Format.distance(km: remaining)) left")
                            .font(.title3.bold())
                            .foregroundStyle(data.activity.liveColor)
                        if let finish = finishTime(remaining) {
                            Label("Finish ≈ \(finish.formatted(date: .omitted, time: .shortened))", systemImage: "flag.checkered")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    } else {
                        let toNext = (1 - data.doneKm.truncatingRemainder(dividingBy: 1)) * 1000
                        Text("Km \(Int(data.doneKm) + 1)")
                            .font(.title3.bold())
                            .foregroundStyle(data.activity.liveColor)
                        Text("\(Int(toNext.rounded())) m to the next km")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            if let fraction = data.fraction, let total = data.totalKm {
                JourneyBar(fraction: fraction, totalKm: total, color: data.activity.liveColor, icon: data.activity.systemImage)
                    .frame(height: 40)   // a drawing, not text
            }
        }
    }

    private func finishTime(_ remainingKm: Double) -> Date? {
        guard let pace = data.paceSecPerKm ?? data.averagePaceSecPerKm, pace.isFinite, pace > 0, pace < 3600 else { return nil }
        return Date.now.addingTimeInterval(remainingKm * pace)
    }
}

/// The route's elevation, filled up to where you are, with the climb still to come.
private struct TerrainPage: View {
    let data: LiveData

    private struct Sample: Identifiable { let id: Int; let km: Double; let m: Double }

    var body: some View {
        let profile = data.route?.elevProfile ?? []
        let step = (data.route?.elevationIntervalM ?? 50) / 1000
        let samples = profile.enumerated().map { Sample(id: $0.offset, km: Double($0.offset) * step, m: $0.element) }
        let along = data.alongKm ?? 0
        let here = min(max(Int((along / step).rounded()), 0), max(profile.count - 1, 0))
        let ahead = profile.isEmpty ? [] : Array(profile[here...])
        let climbLeft = zip(ahead, ahead.dropFirst()).reduce(0) { $0 + max(0, $1.1 - $1.0) }
        let low = (profile.min() ?? 0) - 3, high = (profile.max() ?? 1) + 3
        let color = data.activity.liveColor

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(Int(climbLeft.rounded())) m").font(.title2.bold()).foregroundStyle(data.activity.liveColor)
                    Text("climb left").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if profile.indices.contains(here) {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(Int(profile[here].rounded())) m").font(.headline)
                        Text("here · top \(Int((profile.max() ?? 0).rounded())) m").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Chart {
                ForEach(samples) { s in
                    AreaMark(x: .value("km", s.km), yStart: .value("low", low), yEnd: .value("m", s.m), series: .value("part", "all"))
                        .foregroundStyle(Color.primary.opacity(0.08))
                        .interpolationMethod(.catmullRom)
                }
                ForEach(samples.prefix(here + 1)) { s in
                    AreaMark(x: .value("km", s.km), yStart: .value("low", low), yEnd: .value("m", s.m), series: .value("part", "done"))
                        .foregroundStyle(color.opacity(0.35))
                        .interpolationMethod(.catmullRom)
                }
                ForEach(samples) { s in
                    LineMark(x: .value("km", s.km), y: .value("m", s.m), series: .value("part", "line"))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2))
                        .interpolationMethod(.catmullRom)
                }
                if samples.indices.contains(here) {
                    RuleMark(x: .value("here", samples[here].km))
                        .foregroundStyle(Color.primary.opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    PointMark(x: .value("km", samples[here].km), y: .value("m", samples[here].m))
                        .symbol {
                            Circle().fill(.white).frame(width: 14, height: 14)
                                .overlay(Circle().fill(color).padding(3))
                        }
                }
            }
            .chartYScale(domain: low...high)
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { v in
                    AxisValueLabel { if let km = v.as(Double.self) { Text("\(km, specifier: "%.0f") km") } }
                }
            }
            .chartYAxis(.hidden)
        }
    }
}

/// Pace now against the walk's average, a minute-by-minute chart, and splits for each km.
private struct PacePage: View {
    let data: LiveData

    var body: some View {
        let minutes = LivePace.perMinute(data.track, last: 15)
        let splits = LivePace.splits(data.track)
        let average = data.averagePaceSecPerKm
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Format.pace(secondsPerKm: data.paceSecPerKm))
                        .font(.title2.bold().monospacedDigit())
                    Text("pace now").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let now = data.paceSecPerKm, let average, now.isFinite, average.isFinite {
                    let diff = now - average
                    let tint: Color = abs(diff) < 5 ? .gray : diff < 0 ? .green : .orange
                    Label(abs(diff) < 5 ? "On your average" : "\(Int(abs(diff))) s/km \(diff < 0 ? "faster" : "slower")",
                          systemImage: abs(diff) < 5 ? "equal.circle.fill" : diff < 0 ? "hare.fill" : "tortoise.fill")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .foregroundStyle(tint)
                        .background(tint.opacity(0.15), in: Capsule())
                }
            }
            if minutes.count >= 2 {
                Chart {
                    ForEach(minutes) { m in
                        BarMark(x: .value("min", m.index), y: .value("speed", m.speedKmh))
                            .foregroundStyle(paceColor(m.secPerKm, average: average))
                            .cornerRadius(3)
                    }
                    if let average, average > 0 {
                        RuleMark(y: .value("avg", 3600 / average))
                            .foregroundStyle(Color.primary.opacity(0.4))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("avg").font(.caption2).foregroundStyle(.secondary)
                            }
                    }
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 62)
            } else {
                Text(data.track.isEmpty ? "Pace by minute is shown for walks recorded on the phone."
                                        : "Your pace by minute shows here after a couple of minutes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            }
            if !splits.isEmpty {
                let fastest = splits.min()
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(splits.enumerated()), id: \.offset) { i, s in
                            let best = s == fastest && splits.count > 1
                            HStack(spacing: 4) {
                                if best { Image(systemName: "bolt.fill").foregroundStyle(.yellow) }
                                Text("Km \(i + 1)").foregroundStyle(.secondary)
                                Text(Format.duration(s)).monospacedDigit()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background((best ? Color.green : Color.primary).opacity(0.1), in: Capsule())
                        }
                    }
                }
                .defaultScrollAnchor(.trailing)
            }
        }
    }

    private func paceColor(_ secPerKm: Double, average: Double?) -> Color {
        guard let average, average > 0, secPerKm > 0 else { return .teal }
        let diff = secPerKm - average
        return abs(diff) < 10 ? .teal : diff < 0 ? .green : .orange
    }
}

/// Pace maths from the recorded track.
enum LivePace {
    struct Minute: Identifiable {
        let index: Int
        let secPerKm: Double
        var id: Int { index }
        var speedKmh: Double { secPerKm > 0 ? 3600 / secPerKm : 0 }
    }

    /// Pace in each of the last `last` whole minutes (0 for a minute standing still).
    static func perMinute(_ track: [TrackPoint], last: Int) -> [Minute] {
        guard let start = track.first?.timestamp, track.count > 1 else { return [] }
        var metres: [Int: Double] = [:]
        for (a, b) in zip(track, track.dropFirst()) {
            metres[Int(b.timestamp.timeIntervalSince(start) / 60), default: 0] += Geo.distance(a.coordinate, b.coordinate)
        }
        let current = Int(Date.now.timeIntervalSince(start) / 60)
        return (max(0, current - last)..<current).map { i in
            let m = metres[i] ?? 0
            return Minute(index: i, secPerKm: m > 5 ? 60 / (m / 1000) : 0)
        }
    }

    /// Time for each whole kilometre so far.
    static func splits(_ track: [TrackPoint]) -> [TimeInterval] {
        guard var last = track.first?.timestamp else { return [] }
        var total = 0.0, next = 1000.0
        var result: [TimeInterval] = []
        for (a, b) in zip(track, track.dropFirst()) {
            let step = Geo.distance(a.coordinate, b.coordinate)
            while step > 0, total + step >= next {
                let t = (next - total) / step
                let at = a.timestamp.addingTimeInterval(b.timestamp.timeIntervalSince(a.timestamp) * t)
                result.append(at.timeIntervalSince(last))
                last = at
                next += 1000
            }
            total += step
        }
        return result
    }
}

// MARK: Pieces

private struct ProgressRing: View {
    let data: LiveData
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let value = data.fraction ?? data.doneKm.truncatingRemainder(dividingBy: 1)
        let color = data.activity.liveColor
        GeometryReader { geo in
            let radius = min(geo.size.width, geo.size.height) / 2
            ZStack {
                Circle().stroke(Color.primary.opacity(0.07), lineWidth: 16)
                Circle()
                    .trim(from: 0, to: max(value, 0.002))
                    .stroke(color,
                            style: StrokeStyle(lineWidth: 16, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(reduceMotion ? nil : .spring(duration: 0.9), value: value)
                if data.fraction != nil {
                    // Quarter marks, lit once passed.
                    ForEach(1..<4, id: \.self) { q in
                        Capsule()
                            .fill(Double(q) / 4 <= value ? Color.white : Color.primary.opacity(0.3))
                            .frame(width: 3, height: 9)
                            .offset(y: -radius)
                            .rotationEffect(.degrees(Double(q) * 90))
                    }
                }
                VStack(spacing: -2) {
                    if let fraction = data.fraction {
                        Text("\(Int((fraction * 100).rounded(.down)))%")
                            .font(.system(.title, design: .rounded, weight: .heavy).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .snappy, value: Int(fraction * 100))
                        Text("done").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    } else {
                        Text(String(format: "%.2f", data.doneKm))
                            .font(.system(.title2, design: .rounded, weight: .heavy).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        Text("km").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .padding(8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(data.fraction.map { "\(Int($0 * 100)) percent of the route done" } ?? "\(Format.distance(km: data.doneKm)) walked")
    }
}

/// The route as a bar: filled up to where you are, a tick per km, lights at each quarter, the
/// walker at your spot and a flag at the end.
private struct JourneyBar: View {
    let fraction: Double
    let totalKm: Double
    let color: Color
    let icon: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let x = width * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08)).frame(height: 12)
                Capsule().fill(color)
                    .frame(width: max(12, x), height: 12)
                    .animation(reduceMotion ? nil : .spring(duration: 0.9), value: fraction)
                let step = totalKm > 20 ? 5.0 : 1.0
                ForEach(Array(stride(from: step, to: totalKm, by: step)), id: \.self) { km in
                    Capsule()
                        .fill(km / totalKm <= fraction ? Color.white.opacity(0.85) : Color.secondary.opacity(0.5))
                        .frame(width: 2, height: 6)
                        .offset(x: width * km / totalKm - 1)
                }
                ForEach(1..<4, id: \.self) { q in
                    let reached = Double(q) / 4 <= fraction
                    Circle()
                        .fill(reached ? Color.yellow : Color.secondary.opacity(0.4))
                        .frame(width: 7, height: 7)
                        .offset(x: width * Double(q) / 4 - 3.5, y: 14)
                }
                Image(systemName: "flag.checkered")
                    .font(.caption.bold())
                    .foregroundStyle(fraction >= 1 ? Color.green : Color.secondary)
                    .offset(x: width - 12, y: -17)
                Image(systemName: icon)
                    .font(.caption.bold())
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(color))
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .offset(x: min(max(x - 14, 0), width - 28))
                    .animation(reduceMotion ? nil : .spring(duration: 0.9), value: fraction)
            }
            .frame(maxHeight: .infinity)
        }
        .accessibilityHidden(true)
    }
}

private struct LivePill: View {
    @State private var on = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(.red).frame(width: 7, height: 7).opacity(on ? 1 : 0.3)
            Text("LIVE").font(.caption2.weight(.heavy)).foregroundStyle(.red)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.red.opacity(0.12), in: Capsule())
        .onAppear {
            // A steady dot with Reduce Motion on.
            if reduceMotion { on = true } else { withAnimation(.easeInOut(duration: 0.8).repeatForever()) { on = true } }
        }
    }
}

/// GPS quality as signal bars.
private struct GPSBars: View {
    let accuracyM: Double

    var body: some View {
        let bars = accuracyM <= 8 ? 4 : accuracyM <= 15 ? 3 : accuracyM <= 30 ? 2 : 1
        let color: Color = bars >= 3 ? .green : bars == 2 ? .yellow : .red
        HStack(alignment: .bottom, spacing: 2) {
            Image(systemName: "location.fill").font(.caption2).foregroundStyle(color)
            ForEach(1...4, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(i <= bars ? color : Color.secondary.opacity(0.3))
                    .frame(width: 3, height: CGFloat(3 + i * 3))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("GPS accurate to \(Int(accuracyM)) metres")
    }
}

private struct LiveChip: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: icon)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .labelStyle(CompactLabel())
            Text(value)
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// Heart rate with a heart that beats at your rate and a colour for the effort.
private struct HeartChip: View {
    let bpm: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var zone: (name: String, color: Color) {
        guard let bpm else { return ("Heart", .pink) }
        switch bpm {
        case ..<100: return ("Easy", .blue)
        case ..<125: return ("Light", .teal)
        case ..<145: return ("Steady", .green)
        case ..<165: return ("Hard", .orange)
        default: return ("Max", .red)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: "heart.fill")
                    .symbolEffect(.bounce, options: .repeat(.continuous).speed(max(0.5, (bpm ?? 60) / 60)), isActive: bpm != nil && !reduceMotion)
                Text(bpm == nil ? "Heart" : zone.name)
            }
            .font(.caption2.weight(.semibold))
            .foregroundStyle(zone.color)
            Text(bpm.map { "\(Int($0)) bpm" } ?? "—")
                .font(.headline.monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(zone.color.opacity(0.13), in: RoundedRectangle(cornerRadius: 14))
    }
}

/// The milestone message, with a burst of sparks.
private struct MilestoneBanner: View {
    let text: String
    let color: Color
    @State private var burst = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            ForEach(0..<(reduceMotion ? 0 : 14), id: \.self) { i in
                let angle = Double(i) / 14 * 2 * .pi
                Image(systemName: i.isMultiple(of: 2) ? "sparkle" : "circle.fill")
                    .font(.system(size: i.isMultiple(of: 2) ? 14 : 6))
                    .foregroundStyle(color)
                    .offset(x: burst ? cos(angle) * 150 : 0, y: burst ? sin(angle) * 60 : 0)
                    .opacity(burst ? 0 : 1)
            }
            Label(text, systemImage: "star.fill")
                .font(.headline)
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(color, in: Capsule())
        }
        .onAppear { withAnimation(.easeOut(duration: 1.1)) { burst = true } }
        .allowsHitTesting(false)
    }
}

// MARK: Map

/// The route on the live map: done in the activity's colours, the rest dotted, a marker at each
/// km (filled once passed) and a flag at the finish.
struct LiveRouteContent: MapContent {
    let route: RouteDTO?
    let alongKm: Double?
    let track: [Coordinate]
    let color: Color

    var body: some MapContent {
        if let route, route.coords.count > 1 {
            let geometry = RouteGeometry(route.coords)
            let along = min((alongKm ?? 0) * 1000, geometry.totalLengthM)
            let parts = geometry.split(atAlongM: along)
            let kms = Array(stride(from: 1000.0, to: geometry.totalLengthM, by: geometry.totalLengthM > 20_000 ? 5000 : 1000))
            MapPolyline(coordinates: parts.ahead.map(\.clCoordinate))
                .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 8, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: parts.ahead.map(\.clCoordinate))
                .stroke(Color.gray, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: [1, 9]))
            MapPolyline(coordinates: parts.done.map(\.clCoordinate))
                .stroke(.white, style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: parts.done.map(\.clCoordinate))
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            ForEach(kms, id: \.self) { m in
                Annotation("", coordinate: (geometry.point(atAlongM: m) ?? route.coords[0]).clCoordinate) {
                    KmMarker(km: Int(m / 1000), passed: m <= along, color: color)
                }
                .annotationTitles(.hidden)
            }
            Annotation("Finish", coordinate: route.coords[route.coords.count - 1].clCoordinate) {
                Image(systemName: "flag.checkered")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(RouteStyle.finish))
                    .overlay(Circle().stroke(.white, lineWidth: 2))
            }
            .annotationTitles(.hidden)
        } else {
            MapPolyline(coordinates: track.map(\.clCoordinate))
                .stroke(.white, style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: track.map(\.clCoordinate))
                .stroke(color, style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
        }
    }
}

private struct KmMarker: View {
    let km: Int
    let passed: Bool
    let color: Color

    var body: some View {
        Text("\(km)")
            .font(.system(size: 10, weight: .heavy, design: .rounded))
            .foregroundStyle(passed ? Color.white : Color.secondary)
            .frame(width: 20, height: 20)
            .background(Circle().fill(passed ? AnyShapeStyle(color) : AnyShapeStyle(.background)))
            .overlay(Circle().stroke(passed ? Color.white : Color.gray.opacity(0.6), lineWidth: 1.5))
    }
}

/// A pulsing dot for the walker on a map without the system's own location (Watch walks).
struct WalkerDot: View {
    let color: Color
    @State private var pulse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(color.opacity(0.3)).frame(width: 44, height: 44).scaleEffect(pulse ? 1 : 0.4).opacity(pulse ? 0 : 1)
            Circle().fill(.white).frame(width: 20, height: 20)
            Circle().fill(color).frame(width: 14, height: 14)
        }
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) { pulse = true }
        }
    }
}
