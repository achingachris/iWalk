import MapKit
import SwiftUI
import UIKit
import iWalkCore

/// A static map image of a route for list cards. Never a live `Map` per row: snapshots are made
/// once, cached in memory and on disk, and redrawn only when the route, map style or appearance
/// changes. Until a snapshot exists (or offline) it shows the route outline instead.
struct RouteThumbnail: View {
    let id: UUID
    let updatedAt: Date
    let coords: [Coordinate]
    var colorIndex = 0

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @Environment(NetworkMonitor.self) private var network
    @AppStorage(MapLook.storageKey) private var look: MapLook = .standard
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            let request = RouteSnapshotCache.Request(
                id: id, updatedAt: updatedAt, coords: coords, size: geo.size, scale: displayScale,
                look: look, dark: colorScheme == .dark, colorIndex: colorIndex)
            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .transition(.opacity)
                } else {
                    RouteShapeView(planned: coords, plannedColor: RouteStyle.color(colorIndex), lineWidth: 3)
                        .padding(12)
                        .background(RouteStyle.color(colorIndex).opacity(0.08))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
            .task(id: "\(request.key)-\(network.isOnline)") {
                image = RouteSnapshotCache.shared.cached(request)
                guard image == nil, network.isOnline else { return }
                let made = await RouteSnapshotCache.shared.make(request)
                withAnimation(.easeOut(duration: 0.2)) { image = made }
            }
        }
        .accessibilityLabel("Map of the route")
    }
}

final class RouteSnapshotCache {
    static let shared = RouteSnapshotCache()

    struct Request {
        let id: UUID
        let updatedAt: Date
        let coords: [Coordinate]
        let size: CGSize
        let scale: CGFloat
        let look: MapLook
        let dark: Bool
        let colorIndex: Int

        var key: String {
            "\(id.uuidString)-\(Int(updatedAt.timeIntervalSince1970))-\(look.rawValue)-\(dark ? "d" : "l")-c\(colorIndex)-\(Int(size.width))x\(Int(size.height))@\(Int(scale))"
        }
    }

    private var memory: [String: UIImage] = [:]
    private let directory = URL.cachesDirectory.appending(path: "RouteSnapshots", directoryHint: .isDirectory)

    func cached(_ request: Request) -> UIImage? {
        if let image = memory[request.key] { return image }
        let file = directory.appending(path: request.key + ".png")
        guard let data = try? Data(contentsOf: file),
              let image = UIImage(data: data, scale: request.scale) else { return nil }
        memory[request.key] = image
        return image
    }

    /// Renders the map with the route drawn on top. Returns nil when MapKit can't load tiles
    /// (for example offline); failures aren't cached, so the next appearance tries again.
    func make(_ request: Request) async -> UIImage? {
        guard let image = await Self.render(request.coords, size: request.size, scale: request.scale,
                                            look: request.look, dark: request.dark,
                                            color: UIColor(RouteStyle.color(request.colorIndex))) else { return nil }
        memory[request.key] = image
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: directory.appending(path: request.key + ".png"))
        return image
    }

    /// A map image of `coords` with the line drawn on it, not cached. `lineScale` thickens the
    /// line and markers for large images (share cards).
    static func render(_ coords: [Coordinate], size: CGSize, scale: CGFloat, look: MapLook, dark: Bool,
                       color: UIColor, padding: Double = 0.18, lineScale: CGFloat = 1,
                       hidesPlaces: Bool = false) async -> UIImage? {
        guard coords.count > 1, size.width > 1, size.height > 1,
              let rect = RouteStyle.fittedRect(coords, padding: padding) else { return nil }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(rect)
        options.size = size
        let configuration = look.snapshotConfiguration
        if hidesPlaces, let standard = configuration as? MKStandardMapConfiguration {
            standard.pointOfInterestFilter = .excludingAll
        }
        options.preferredConfiguration = configuration
        options.traitCollection = UITraitCollection { traits in
            traits.displayScale = scale
            traits.userInterfaceStyle = dark ? .dark : .light
        }
        options.showsBuildings = false
        guard let snapshot = try? await MKMapSnapshotter(options: options).start() else { return nil }
        return draw(coords, color: color, on: snapshot, scale: scale, lineScale: lineScale)
    }

    private static func draw(_ coords: [Coordinate], color: UIColor, on snapshot: MKMapSnapshotter.Snapshot,
                             scale: CGFloat, lineScale: CGFloat = 1) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        return UIGraphicsImageRenderer(size: snapshot.image.size, format: format).image { ctx in
            snapshot.image.draw(at: .zero)
            let cg = ctx.cgContext
            let path = UIBezierPath()
            for (i, c) in coords.enumerated() {
                let p = snapshot.point(for: c.clCoordinate)
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            UIColor.white.withAlphaComponent(0.9).setStroke()
            path.lineWidth = 6.5 * lineScale
            path.stroke()
            color.setStroke()
            path.lineWidth = 3.5 * lineScale
            path.stroke()

            func dot(_ c: Coordinate, _ color: UIColor) {
                let p = snapshot.point(for: c.clCoordinate)
                let r: CGFloat = 5.5 * lineScale
                let circle = CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                cg.setFillColor(color.cgColor)
                cg.fillEllipse(in: circle)
                cg.setStrokeColor(UIColor.white.cgColor)
                cg.setLineWidth(2 * lineScale)
                cg.strokeEllipse(in: circle)
            }
            guard let start = coords.first, let end = coords.last else { return }
            if Geo.distance(start, end) > RouteStyle.sameSpotM { dot(end, UIColor(RouteStyle.finish)) }
            dot(start, UIColor(RouteStyle.start))
        }
    }
}
