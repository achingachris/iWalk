import MapKit
import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

/// Map images saved for offline use. Apple doesn't let apps use Apple Maps' own offline maps,
/// so while online iWalk snapshots the area around every route and walk, in the current map
/// style, and keeps it in Application Support. Offline, `OfflineMapView` draws the route, track
/// and live position on the saved image.
@MainActor @Observable
final class OfflineMaps {
    static let shared = OfflineMaps()
    static let enabledKey = "offlineMapsEnabled"

    /// One saved image: where it is on the map (Web Mercator map points), and its version.
    struct Entry: Codable {
        let key: String
        let minX, minY, width, height: Double
        let look: String
        /// For routes, `updatedAt`, so an edited route gets a new image.
        let version: Double

        var rect: MKMapRect { MKMapRect(x: minX, y: minY, width: width, height: height) }
    }

    enum State: Equatable {
        case idle
        case downloading(done: Int, total: Int)
        case stopped(String)
    }

    private(set) var entries: [String: Entry] = [:]
    private(set) var state: State = .idle
    private(set) var bytes: Int64 = 0
    private var running = false
    private let images = NSCache<NSString, UIImage>()

    private let directory = URL.applicationSupportDirectory.appending(path: "OfflineMaps", directoryHint: .isDirectory)

    private init() {
        loadIndex()
    }

    var count: Int { entries.count }

    // MARK: Lookup

    /// The smallest saved map that holds all of `coords`, with its image.
    func map(covering coords: [Coordinate]) -> (entry: Entry, image: UIImage)? {
        guard let needed = Self.boundingRect(coords) else { return nil }
        let best = entries.values
            .filter { $0.rect.contains(needed) }
            .min { $0.width * $0.height < $1.width * $1.height }
        guard let best, let image = image(for: best.key) else { return nil }
        return (best, image)
    }

    private func image(for key: String) -> UIImage? {
        if let image = images.object(forKey: key as NSString) { return image }
        guard let image = UIImage(contentsOfFile: directory.appending(path: key + ".jpg").path) else { return nil }
        images.setObject(image, forKey: key as NSString)
        return image
    }

    // MARK: Downloading

    /// Saves a map for every route and walk that doesn't have one yet. Walks inside an area that
    /// is already saved (usually their route's) are skipped. One image at a time.
    func downloadMissing(in context: ModelContext, look: MapLook) async {
        guard !running else { return }
        running = true
        defer { running = false }

        var jobs: [(key: String, rect: MKMapRect, version: Double)] = []
        let routes = (try? context.fetch(FetchDescriptor<RouteRecord>())) ?? []
        for route in routes {
            let key = "route-\(route.id.uuidString)"
            let version = route.updatedAt.timeIntervalSince1970
            if let saved = entries[key], saved.version == version { continue }
            if let rect = Self.boundingRect(route.coords) { jobs.append((key, Self.padded(rect), version)) }
        }
        let sessions = (try? context.fetch(FetchDescriptor<SessionRecord>())) ?? []
        let input = sessions.filter { entries["walk-\($0.id.uuidString)"] == nil }.map { ($0.id, $0.trackData) }
        let walkRects = await Task.detached(priority: .utility) {
            input.compactMap { id, data -> (UUID, MKMapRect)? in
                let points = (try? JSONCoding.decoder.decode([TrackPoint].self, from: data)) ?? []
                return Self.boundingRect(points.map(\.coordinate)).map { (id, $0) }
            }
        }.value
        var covered = entries.values.map(\.rect) + jobs.map(\.rect)
        for (id, rect) in walkRects where !covered.contains(where: { $0.contains(rect) }) {
            let area = Self.padded(rect)
            jobs.append(("walk-\(id.uuidString)", area, 0))
            covered.append(area)
        }

        guard !jobs.isEmpty else {
            state = .idle
            return
        }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (i, job) in jobs.enumerated() {
            if Task.isCancelled { break }
            state = .downloading(done: i, total: jobs.count)
            guard let saved = await Self.snapshot(job.rect, look: look) else {
                state = .stopped("Couldn't load the map. Check your connection and try again.")
                refreshSize()
                return
            }
            let entry = Entry(key: job.key, minX: saved.rect.minX, minY: saved.rect.minY,
                              width: saved.rect.width, height: saved.rect.height,
                              look: look.rawValue, version: job.version)
            do {
                try saved.jpeg.write(to: directory.appending(path: job.key + ".jpg"))
                try JSONEncoder().encode(entry).write(to: directory.appending(path: job.key + ".json"))
                images.removeObject(forKey: job.key as NSString)
                entries[job.key] = entry
            } catch {
                state = .stopped("Couldn't save the map: \(error.localizedDescription)")
                return
            }
        }
        state = .idle
        refreshSize()
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
        entries = [:]
        images.removeAllObjects()
        bytes = 0
        state = .idle
    }

    // MARK: Files

    private func loadIndex() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let entry = try? JSONDecoder().decode(Entry.self, from: data) {
                entries[entry.key] = entry
            }
        }
        refreshSize()
    }

    private func refreshSize() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        bytes = files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    // MARK: Geometry and snapshots

    nonisolated static func boundingRect(_ coords: [Coordinate]) -> MKMapRect? {
        guard !coords.isEmpty else { return nil }
        let points = coords.map { MKMapPoint($0.clCoordinate) }
        let minX = points.map(\.x).min()!, maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!, maxY = points.map(\.y).max()!
        return MKMapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// 30% on every side, at least 1.5 km across, and no thinner than 1:2.
    nonisolated static func padded(_ rect: MKMapRect) -> MKMapRect {
        let perMetre = MKMapPointsPerMeterAtLatitude(rect.origin.coordinate.latitude)
        var width = max(rect.width * 1.6, 1500 * perMetre)
        var height = max(rect.height * 1.6, 1500 * perMetre)
        width = max(width, height / 2)
        height = max(height, width / 2)
        return MKMapRect(x: rect.midX - width / 2, y: rect.midY - height / 2, width: width, height: height)
    }

    /// About 2000 px on the long side. Returns the area the image really covers.
    private static func snapshot(_ rect: MKMapRect, look: MapLook) async -> (jpeg: Data, rect: MKMapRect)? {
        let longSide: CGFloat = 1000
        let size = rect.width >= rect.height
            ? CGSize(width: longSide, height: (longSide * rect.height / rect.width).rounded())
            : CGSize(width: (longSide * rect.width / rect.height).rounded(), height: longSide)
        let options = MKMapSnapshotter.Options()
        options.mapRect = rect
        options.size = size
        options.preferredConfiguration = look.snapshotConfiguration
        options.traitCollection = UITraitCollection { traits in
            traits.displayScale = 2
            traits.userInterfaceStyle = .light
        }
        guard let snapshot = try? await MKMapSnapshotter(options: options).start(),
              let jpeg = snapshot.image.jpegData(compressionQuality: 0.7) else { return nil }
        // MapKit may widen the area to fit the size; measure what it drew from two corners.
        let a = MKMapPoint(x: rect.minX, y: rect.minY), b = MKMapPoint(x: rect.maxX, y: rect.maxY)
        let pa = snapshot.point(for: a.coordinate), pb = snapshot.point(for: b.coordinate)
        guard pb.x - pa.x > 1, pb.y - pa.y > 1 else { return (jpeg, rect) }
        let perPointX = (b.x - a.x) / (pb.x - pa.x), perPointY = (b.y - a.y) / (pb.y - pa.y)
        let covered = MKMapRect(x: a.x - pa.x * perPointX, y: a.y - pa.y * perPointY,
                                width: size.width * perPointX, height: size.height * perPointY)
        return (jpeg, covered)
    }
}
