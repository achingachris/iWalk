import MapKit
import SwiftUI
import iWalkCore

/// A photo, video, voice note or note placed on a walk's map.
struct MomentPin: Identifiable {
    let id: UUID
    let coordinate: Coordinate
    let systemImage: String
    var thumbnail: UIImage?
}

/// A map fitted to a route, in the shared route style. With a `track`, the route is drawn as the
/// reference line and the walked track goes on top. Falls back to a plain outline when offline.
struct RouteMap: View {
    let route: [Coordinate]
    var routeColor: Color = RouteStyle.saved
    var track: [Coordinate] = []
    /// Metres along `route` to mark, for example from scrubbing the elevation chart.
    var highlightM: Double?
    var moments: [MomentPin] = []
    var onMoment: ((UUID) -> Void)?

    @Environment(NetworkMonitor.self) private var network
    @AppStorage(MapLook.storageKey) private var mapLook: MapLook = .standard
    @State private var position: MapCameraPosition
    @State private var heading: Double = 0

    private let geometry: RouteGeometry
    private let marks: [RoutePosition]

    init(route: [Coordinate], routeColor: Color = RouteStyle.saved, track: [Coordinate] = [], highlightM: Double? = nil,
         moments: [MomentPin] = [], onMoment: ((UUID) -> Void)? = nil) {
        self.moments = moments
        self.onMoment = onMoment
        self.route = route
        self.routeColor = routeColor
        self.track = track
        self.highlightM = highlightM
        let geometry = RouteGeometry(route)
        self.geometry = geometry
        // Chevrons only on a route shown alone; with a track on top they'd be noise.
        self.marks = track.isEmpty
            ? geometry.directionMarks(everyM: RouteStyle.chevronSpacingM(forLengthM: geometry.totalLengthM))
            : []
        _position = State(initialValue: RouteStyle.fittedRect(route + track).map { .rect($0) } ?? .automatic)
    }

    private var highlight: Coordinate? {
        highlightM.flatMap { geometry.position(atM: $0)?.coordinate }
    }

    var body: some View {
        if network.isOnline {
            Map(position: $position) {
                if route.count > 1 {
                    RouteMapContent(coords: route, color: routeColor, showsEnds: track.isEmpty,
                                    directionMarks: marks, mapHeading: heading)
                }
                if track.count > 1 {
                    RouteMapContent(coords: track, color: RouteStyle.walked)
                }
                ForEach(moments) { moment in
                    Annotation("", coordinate: moment.coordinate.clCoordinate, anchor: .bottom) {
                        Button { onMoment?(moment.id) } label: {
                            MomentPinView(moment: moment)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if let highlight {
                    Annotation("", coordinate: highlight.clCoordinate, anchor: .center) {
                        Circle()
                            .fill(.white)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(routeColor, lineWidth: 4))
                            .shadow(radius: 2)
                    }
                }
            }
            .mapStyle(mapLook.style)
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange { context in
                heading = context.camera.heading
            }
            .overlay(alignment: .bottomTrailing) {
                MapLookMenu().padding(10)
            }
        } else if let saved = OfflineMaps.shared.map(covering: route + track) {
            OfflineMapView(entry: saved.entry, image: saved.image, route: route, routeColor: routeColor,
                           track: track, current: highlight)
        } else {
            RouteShapeView(planned: route, track: track, current: highlight, plannedColor: routeColor)
                .background(Color(.secondarySystemBackground))
        }
    }
}

/// A round photo (or an icon for voice notes and notes) on a small stem.
struct MomentPinView: View {
    let moment: MomentPin
    @ScaledMetric(relativeTo: .subheadline) private var size: CGFloat = 38

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle().fill(.white)
                if let thumbnail = moment.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .clipShape(Circle())
                        .padding(2.5)
                } else {
                    Image(systemName: moment.systemImage)
                        .font(.subheadline.bold())
                        .foregroundStyle(RouteStyle.walked)
                }
            }
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            Triangle().fill(.white).frame(width: 10, height: 6)
        }
        // At least 44 pt to tap, whatever the pin's drawn size.
        .frame(minWidth: 44, minHeight: 44, alignment: .bottom)
        .contentShape(Rectangle())
        .accessibilityLabel("Moment")
    }

    private nonisolated struct Triangle: Shape {
        func path(in rect: CGRect) -> Path {
            Path { p in
                p.move(to: CGPoint(x: rect.minX, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
                p.closeSubpath()
            }
        }
    }
}
