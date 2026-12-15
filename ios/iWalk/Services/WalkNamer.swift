import CoreLocation
import Foundation
import SwiftData
import iWalkCore
import iWalkStore

/// Unique, readable names for walks that arrive without one (imports from Apple Health), such as
/// "Evening walk in Old Town". Uses the time of day and the area where the walk started; adds the
/// weekday, then a number, when the name is already taken.
final class WalkNamer {
    static let shared = WalkNamer()

    private let geocoder = CLGeocoder()
    /// Area names by ~1 km grid cell, so a big import doesn't geocode the same area again and again.
    private var places: [String: String?] = [:]

    func name(activity: ActivityKind, start: Date, at coordinate: Coordinate?, taken: Set<String>) async -> String {
        let hour = Calendar.current.component(.hour, from: start)
        let time = switch hour {
        case 5..<12: "morning"
        case 12..<17: "afternoon"
        case 17..<21: "evening"
        default: "night"
        }
        let kind = activity.title.lowercased()
        let place = await coordinate.asyncFlatMap { await self.place(at: $0) }
        let suffix = place.map { " in \($0)" } ?? ""
        let weekday = start.formatted(.dateTime.weekday(.wide))

        let candidates = [
            "\(time.capitalized) \(kind)\(suffix)",
            "\(weekday) \(time) \(kind)\(suffix)",
        ]
        if let free = candidates.first(where: { !taken.contains($0) }) { return free }
        var n = 2
        while taken.contains("\(candidates[1]) \(n)") { n += 1 }
        return "\(candidates[1]) \(n)"
    }

    /// Names already used by walks and routes, which a new name must not repeat.
    static func takenNames(in context: ModelContext) -> Set<String> {
        let sessions = (try? context.fetch(FetchDescriptor<SessionRecord>())) ?? []
        let routes = (try? context.fetch(FetchDescriptor<RouteRecord>())) ?? []
        return Set(sessions.compactMap(\.name) + routes.map(\.name))
    }

    private func place(at coordinate: Coordinate) async -> String? {
        let key = String(format: "%.2f,%.2f", coordinate.latitude, coordinate.longitude)
        if let cached = places[key] { return cached }
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let placemark = try? await geocoder.reverseGeocodeLocation(location).first
        let name = placemark?.subLocality ?? placemark?.locality
        // Only remember answers; a failure (offline, rate limited) is tried again next time.
        if placemark != nil { places[key] = name }
        return name
    }
}

private extension Optional {
    func asyncFlatMap<U>(_ transform: (Wrapped) async -> U?) async -> U? {
        guard let self else { return nil }
        return await transform(self)
    }
}
