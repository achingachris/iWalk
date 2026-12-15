import Charts
import SwiftUI

/// Elevation profile: metres against distance in km. Drag along it to pick a spot; the caller can
/// mark the same spot on a map through `selectedKm`.
struct ElevationChart: View {
    let elevation: [Double]
    let intervalM: Double
    var selectedKm: Binding<Double?> = .constant(nil)
    var color: Color = RouteStyle.saved

    private var points: [(km: Double, m: Double)] {
        elevation.enumerated().map { (Double($0.offset) * intervalM / 1000, $0.element) }
    }

    private var totalKm: Double { Double(max(elevation.count - 1, 1)) * intervalM / 1000 }

    /// Elevation at `km`, from the nearest sample.
    private func metres(at km: Double) -> Double? {
        guard !elevation.isEmpty else { return nil }
        let i = Int((km * 1000 / intervalM).rounded())
        return elevation[min(max(i, 0), elevation.count - 1)]
    }

    var body: some View {
        let lo = (elevation.min() ?? 0) - 5
        let hi = (elevation.max() ?? 0) + 5
        Chart {
            ForEach(points, id: \.km) { p in
                AreaMark(x: .value("km", p.km), yStart: .value("Base", lo), yEnd: .value("m", p.m))
                    .foregroundStyle(.linearGradient(colors: [color.opacity(0.35), color.opacity(0.05)],
                                                     startPoint: .top, endPoint: .bottom))
                LineMark(x: .value("km", p.km), y: .value("m", p.m))
                    .foregroundStyle(color)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineJoin: .round))
            }
            if let km = selectedKm.wrappedValue, let m = metres(at: km) {
                RuleMark(x: .value("Selected", km))
                    .foregroundStyle(Color.gray.opacity(0.5))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        // Solid colours: materials render black inside chart annotations.
                        Text("\(km, format: .number.precision(.fractionLength(2))) km · \(Int(m.rounded())) m")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(color, in: Capsule())
                    }
                PointMark(x: .value("km", km), y: .value("m", m))
                    .foregroundStyle(color)
                    .symbolSize(60)
            }
        }
        .chartXScale(domain: 0...totalKm)
        .chartYScale(domain: lo...hi)
        // Keep the last spot when the finger lifts (the chart sets nil), so it can be studied on
        // the map; clamp to the route.
        .chartXSelection(value: Binding(
            get: { selectedKm.wrappedValue },
            set: { if let km = $0 { selectedKm.wrappedValue = min(max(km, 0), totalKm) } }))
        .chartXAxisLabel("km")
        .chartYAxisLabel("m")
    }
}
