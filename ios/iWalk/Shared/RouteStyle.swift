import MapKit
import SwiftUI
import iWalkCore

/// One visual language for routes on every map in the app.
enum RouteStyle {
    /// A saved route's default colour (the first in the palette).
    static let saved = palette[0]

    /// Colours for saved routes, chosen to stay distinct from each other on light, dark and
    /// satellite maps, and from the planned (blue), walked (orange) and start (green) colours.
    static let palette: [Color] = [
        Color(red: 0.56, green: 0.27, blue: 0.93),  // purple
        Color(red: 0.88, green: 0.20, blue: 0.55),  // magenta
        Color(red: 0.06, green: 0.62, blue: 0.55),  // teal
        Color(red: 0.75, green: 0.22, blue: 0.17),  // crimson
        Color(red: 0.60, green: 0.39, blue: 0.14),  // brown
        Color(red: 0.29, green: 0.31, blue: 0.85),  // indigo
    ]

    static func color(_ index: Int) -> Color { palette[index % palette.count] }
    /// The route being planned.
    static let planned = Color.blue
    /// The path actually walked.
    static let walked = Color.orange
    /// A reference route in comparisons (the saved route under a walked track).
    static let original = Color.gray
    static let start = Color.green
    static let finish = Color(white: 0.12)

    static let lineWidth: CGFloat = 5
    static let casingExtra: CGFloat = 3
    /// Start and end closer than this count as one spot (a loop).
    static let sameSpotM = 50.0

    enum Emphasis { case normal, selected, dimmed }

    static func stroke(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    /// A map rect around the coordinates, padded so the route doesn't touch the edges.
    static func fittedRect(_ coords: [Coordinate], padding: Double = 0.2, minimumM: Double = 400) -> MKMapRect? {
        guard let first = coords.first else { return nil }
        var minX = Double.greatestFiniteMagnitude, minY = minX, maxX = -minX, maxY = -minX
        for c in coords {
            let p = MKMapPoint(c.clCoordinate)
            minX = min(minX, p.x); maxX = max(maxX, p.x)
            minY = min(minY, p.y); maxY = max(maxY, p.y)
        }
        let minSide = minimumM * MKMapPointsPerMeterAtLatitude(first.latitude)
        let w = max(maxX - minX, minSide), h = max(maxY - minY, minSide)
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        let pw = w * (1 + padding * 2), ph = h * (1 + padding * 2)
        return MKMapRect(x: cx - pw / 2, y: cy - ph / 2, width: pw, height: ph)
    }

    /// Chevron spacing that gives roughly 6–12 chevrons on a route.
    static func chevronSpacingM(forLengthM length: Double) -> Double {
        min(max(length / 9, 120), 1500)
    }
}

/// A route line: a white casing under a solid line, so it reads on any map style.
struct RouteLine: MapContent {
    let coords: [CLLocationCoordinate2D]
    var color: Color = RouteStyle.saved
    var width: CGFloat = RouteStyle.lineWidth
    var opacity: Double = 1

    var body: some MapContent {
        MapPolyline(coordinates: coords)
            .stroke(.white.opacity(0.9 * opacity), style: RouteStyle.stroke(width + RouteStyle.casingExtra))
        MapPolyline(coordinates: coords)
            .stroke(color.opacity(opacity), style: RouteStyle.stroke(width))
    }
}

/// A full route: line, start and finish markers, and optional direction chevrons.
struct RouteMapContent: MapContent {
    let coords: [Coordinate]
    var color: Color = RouteStyle.saved
    var emphasis: RouteStyle.Emphasis = .normal
    var showsEnds = true
    /// Chevron positions, from `RouteGeometry.directionMarks(everyM:)`. Empty for none.
    var directionMarks: [RoutePosition] = []
    /// Camera heading, so chevrons stay aligned when the map is rotated.
    var mapHeading: Double = 0

    private var width: CGFloat {
        switch emphasis {
        case .normal: RouteStyle.lineWidth
        case .selected: RouteStyle.lineWidth + 2
        case .dimmed: RouteStyle.lineWidth - 1
        }
    }

    private var opacity: Double { emphasis == .dimmed ? 0.35 : 1 }

    var body: some MapContent {
        RouteLine(coords: coords.map(\.clCoordinate), color: color, width: width, opacity: opacity)
        ForEach(Array(directionMarks.enumerated()), id: \.offset) { _, mark in
            Annotation("", coordinate: mark.coordinate.clCoordinate, anchor: .center) {
                DirectionChevron(color: color, angle: mark.bearing - mapHeading)
            }
        }
        if showsEnds, let start = coords.first, let end = coords.last {
            if Geo.distance(start, end) <= RouteStyle.sameSpotM {
                Annotation("", coordinate: start.clCoordinate, anchor: .center) {
                    EndMarker(kind: .startFinish)
                }
            } else {
                Annotation("", coordinate: end.clCoordinate, anchor: .center) {
                    EndMarker(kind: .finish)
                }
                Annotation("", coordinate: start.clCoordinate, anchor: .center) {
                    EndMarker(kind: .start)
                }
            }
        }
    }
}

struct DirectionChevron: View {
    let color: Color
    /// Degrees clockwise from screen-up.
    let angle: Double

    var body: some View {
        Image(systemName: "chevron.up")
            .font(.system(size: 9, weight: .black))
            .foregroundStyle(.white)
            .frame(width: 17, height: 17)
            .background(Circle().fill(color))
            .overlay(Circle().stroke(.white, lineWidth: 1.5))
            .rotationEffect(.degrees(angle))
            .accessibilityHidden(true)
    }
}

struct EndMarker: View {
    enum Kind { case start, finish, startFinish }
    let kind: Kind

    var body: some View {
        ZStack {
            Circle().fill(kind == .finish ? RouteStyle.finish : RouteStyle.start)
            Image(systemName: kind == .finish ? "flag.checkered" : "play.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.white)
        }
        .frame(width: 24, height: 24)
        .overlay(Circle().stroke(.white, lineWidth: 2))
        .overlay(alignment: .bottomTrailing) {
            if kind == .startFinish {
                Image(systemName: "flag.checkered")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 13, height: 13)
                    .background(Circle().fill(RouteStyle.finish))
                    .overlay(Circle().stroke(.white, lineWidth: 1.5))
                    .offset(x: 5, y: 5)
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        .accessibilityLabel(kind == .start ? "Start" : kind == .finish ? "Finish" : "Start and finish")
    }
}

/// A small capsule saying whether the route is a loop, out and back, or one way.
struct RouteShapeBadge: View {
    let kind: RouteShapeKind
    var color: Color = RouteStyle.saved

    var body: some View {
        // Not a Label: inside a List, Label reserves a wide icon column.
        HStack(spacing: 4) {
            Image(systemName: kind.systemImage)
            Text(kind.title)
        }
        .font(.caption.weight(.semibold))
        .lineLimit(1)
        .fixedSize()
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .foregroundStyle(color)
            .background(color.opacity(0.12), in: Capsule())
    }
}

/// A legend chip for maps that show more than one line.
struct LegendChip: View {
    let color: Color
    let title: String

    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 18, height: 5)
                .overlay(Capsule().stroke(.white, lineWidth: 1))
            Text(title)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
