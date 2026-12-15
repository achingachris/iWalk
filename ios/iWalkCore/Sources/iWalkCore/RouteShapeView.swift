import SwiftUI

/// Draws a planned route and a recorded track (orange) on a plain background, with start and
/// finish markers. Used on the Watch (no tiles), for list placeholders, and on the iPhone when map
/// tiles are unavailable offline.
public struct RouteShapeView: View {
    public var planned: [Coordinate]
    public var track: [Coordinate]
    public var current: Coordinate?
    public var plannedColor: Color
    public var lineWidth: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    public init(planned: [Coordinate], track: [Coordinate] = [], current: Coordinate? = nil,
                plannedColor: Color = .gray, lineWidth: CGFloat = 4) {
        self.planned = planned
        self.track = track
        self.current = current
        self.plannedColor = plannedColor
        self.lineWidth = lineWidth
    }

    public var body: some View {
        Canvas { context, size in
            let all = planned + track + (current.map { [$0] } ?? [])
            guard let projection = Projection(points: all, size: size, padding: lineWidth * 4) else { return }

            func path(_ coords: [Coordinate]) -> Path {
                var p = Path()
                for (i, c) in coords.enumerated() {
                    let pt = projection.point(c)
                    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
                }
                return p
            }

            func circle(at c: Coordinate, radius r: CGFloat) -> Path {
                let pt = projection.point(c)
                return Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            }

            // The casing contrasts with the background: light outline in light mode, dark in dark.
            let casing: Color = colorScheme == .dark ? .black.opacity(0.6) : .white
            func line(_ coords: [Coordinate], _ color: Color) {
                let p = path(coords)
                context.stroke(p, with: .color(casing),
                               style: StrokeStyle(lineWidth: lineWidth + 3, lineCap: .round, lineJoin: .round))
                context.stroke(p, with: .color(color),
                               style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
            }

            if planned.count > 1 { line(planned, track.count > 1 ? plannedColor.opacity(0.7) : plannedColor) }
            if track.count > 1 { line(track, .orange) }

            // Ends of whichever line is the main one: the track when there is one.
            let main = track.count > 1 ? track : planned
            if let start = main.first, let end = main.last {
                let r = lineWidth * 1.6
                if Geo.distance(start, end) > 50 {
                    context.fill(circle(at: end, radius: r), with: .color(Color(white: 0.12)))
                    context.stroke(circle(at: end, radius: r), with: .color(.white), lineWidth: 1.5)
                }
                context.fill(circle(at: start, radius: r), with: .color(.green))
                context.stroke(circle(at: start, radius: r), with: .color(.white), lineWidth: 1.5)
            }
            if let current {
                let r = lineWidth * 2
                context.fill(circle(at: current, radius: r), with: .color(.blue))
                context.stroke(circle(at: current, radius: r), with: .color(.white), lineWidth: 2)
            }
        }
        .accessibilityLabel("Route outline")
    }

    /// Equirectangular projection fitted to the view, preserving aspect ratio.
    struct Projection {
        let minX: Double, maxY: Double, scale: Double, offset: CGPoint, cosLat: Double

        init?(points: [Coordinate], size: CGSize, padding: CGFloat) {
            guard let first = points.first, size.width > 0, size.height > 0 else { return nil }
            let lats = points.map(\.latitude)
            let midLat = ((lats.min() ?? first.latitude) + (lats.max() ?? first.latitude)) / 2
            let k = cos(midLat * .pi / 180)
            cosLat = k
            let xs = points.map { $0.longitude * k }
            let ys = lats
            minX = xs.min()!
            let maxX = xs.max()!
            let minY = ys.min()!
            maxY = ys.max()!
            let w = max(maxX - minX, 1e-6), h = max(maxY - minY, 1e-6)
            let availW = Double(size.width - padding * 2), availH = Double(size.height - padding * 2)
            scale = min(availW / w, availH / h)
            offset = CGPoint(x: padding + (availW - w * scale) / 2, y: padding + (availH - h * scale) / 2)
        }

        func point(_ c: Coordinate) -> CGPoint {
            CGPoint(x: offset.x + (c.longitude * cosLat - minX) * scale,
                    y: offset.y + (maxY - c.latitude) * scale)
        }
    }
}
