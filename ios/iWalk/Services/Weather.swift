import Foundation
import SwiftData
import iWalkCore
import iWalkStore

/// Weather from Open-Meteo (open-meteo.com): free, no key, forecasts for the next 7 days and
/// past weather back to 1940. WeatherKit would need a paid developer account.
///
/// Locations are rounded to about 1 km before they're sent, which is plenty for weather and
/// keeps exact routes private. Past weather for a walk never changes, so it's kept on disk;
/// forecasts are kept for 30 minutes.
@MainActor
final class WeatherService {
    static let shared = WeatherService()

    struct Hour: Codable, Hashable {
        var time: Date
        var temperature: Double
        var feelsLike: Double?
        var humidity: Double?
        /// mm in the hour.
        var precipitation: Double?
        /// 0–100; forecasts only.
        var precipitationChance: Double?
        var code: Int
        /// km/h.
        var wind: Double?
        var isDay: Bool
        var uvIndex: Double?

        var condition: WeatherCondition {
            let condition = WeatherCondition(code: code)
            // The model's code can say drizzle while the chance of rain is a few percent; a
            // rain icon over "3%" reads as a mistake, so show those hours as cloudy.
            if let chance = precipitationChance, chance < 20, condition == .drizzle || condition == .rain {
                return .cloudy
            }
            return condition
        }
    }

    enum WeatherError: LocalizedError {
        case noData
        var errorDescription: String? { "No weather data for this place and time." }
    }

    private var forecasts: [String: (fetched: Date, hours: [Hour])] = [:]
    private var pastCache: [UUID: [Hour]]
    private var pastInFlight: [UUID: Task<[Hour], Error>] = [:]
    /// History rows ask for many walks at once; a few requests at a time is polite to the API.
    private var running = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []

    private static var cacheURL: URL {
        URL.applicationSupportDirectory.appending(path: "WalkWeather.json")
    }

    private init() {
        let data = try? Data(contentsOf: Self.cacheURL)
        pastCache = data.flatMap { try? JSONDecoder().decode([UUID: [Hour]].self, from: $0) } ?? [:]
    }

    // MARK: Forecast

    /// Hourly forecast for the next 7 days, from the current hour.
    func forecast(at coordinate: Coordinate) async throws -> [Hour] {
        let key = Self.key(coordinate)
        if let cached = forecasts[key], Date.now.timeIntervalSince(cached.fetched) < 30 * 60 {
            return cached.hours
        }
        var url = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        url.queryItems = Self.place(coordinate) + [
            .init(name: "hourly", value: "temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,precipitation_probability,weather_code,wind_speed_10m,is_day,uv_index"),
            .init(name: "forecast_days", value: "7"),
            .init(name: "timeformat", value: "unixtime"),
        ]
        let hourStart = Calendar.current.dateInterval(of: .hour, for: .now)?.start ?? .now
        let hours = try await fetch(url.url!).filter { $0.time >= hourStart }
        guard !hours.isEmpty else { throw WeatherError.noData }
        forecasts[key] = (.now, hours)
        return hours
    }

    // MARK: Past walks

    /// Saved weather for a walk, without asking the server.
    func cached(for session: SessionRecord) -> [Hour]? { pastCache[session.id] }

    /// The hours a walk covered, from the hour it started to the hour it ended.
    func weather(for session: SessionRecord) async throws -> [Hour] {
        if let cached = pastCache[session.id] { return cached }
        if let task = pastInFlight[session.id] { return try await task.value }
        guard let coordinate = Self.place(of: session) else { throw WeatherError.noData }
        let id = session.id, start = session.start, end = session.end
        let task = Task { try await self.fetchPast(at: coordinate, start: start, end: end) }
        pastInFlight[id] = task
        defer { pastInFlight[id] = nil }
        let hours = try await task.value
        pastCache[id] = hours
        save()
        return hours
    }

    /// Where a walk was: its track, or for a walk without one, the route it followed.
    static func place(of session: SessionRecord) -> Coordinate? {
        if session.hasMap, let first = session.trackPoints.first { return first.coordinate }
        guard let id = session.routeId,
              let route = try? session.modelContext?.fetch(FetchDescriptor<RouteRecord>(predicate: #Predicate { $0.id == id })).first
        else { return nil }
        return route.coords.first
    }

    private func fetchPast(at coordinate: Coordinate, start: Date, end: Date) async throws -> [Hour] {
        await acquire()
        defer { release() }
        // Recent days come from the forecast archive (high resolution, no delay); older ones
        // from the ERA5 reanalysis, which runs about 5 days behind.
        let recent = start > Calendar.current.date(byAdding: .year, value: -3, to: .now)!
        var url = URLComponents(string: recent
                                ? "https://historical-forecast-api.open-meteo.com/v1/forecast"
                                : "https://archive-api.open-meteo.com/v1/archive")!
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        day.timeZone = TimeZone(identifier: "GMT")
        day.locale = Locale(identifier: "en_US_POSIX")
        url.queryItems = Self.place(coordinate) + [
            .init(name: "hourly", value: "temperature_2m,apparent_temperature,relative_humidity_2m,precipitation,weather_code,wind_speed_10m,is_day"),
            .init(name: "start_date", value: day.string(from: start)),
            .init(name: "end_date", value: day.string(from: end)),
            .init(name: "timeformat", value: "unixtime"),
        ]
        let first = start.addingTimeInterval(-3599), last = end
        let hours = try await fetch(url.url!).filter { $0.time > first && $0.time <= last }
        guard !hours.isEmpty else { throw WeatherError.noData }
        return hours
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(pastCache) else { return }
        try? data.write(to: Self.cacheURL, options: .atomic)
    }

    private func acquire() async {
        if running < 3 { running += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty { running -= 1 } else { waiting.removeFirst().resume() }
    }

    // MARK: Request

    private static func key(_ c: Coordinate) -> String { String(format: "%.2f,%.2f", c.latitude, c.longitude) }

    private static func place(_ c: Coordinate) -> [URLQueryItem] {
        [.init(name: "latitude", value: String(format: "%.2f", c.latitude)),
         .init(name: "longitude", value: String(format: "%.2f", c.longitude)),
         .init(name: "wind_speed_unit", value: "kmh"),
         .init(name: "timezone", value: "GMT")]
    }

    private struct Response: Decodable {
        struct Hourly: Decodable {
            var time: [TimeInterval]
            var temperature_2m: [Double?]
            var apparent_temperature: [Double?]?
            var relative_humidity_2m: [Double?]?
            var precipitation: [Double?]?
            var precipitation_probability: [Double?]?
            var weather_code: [Int?]?
            var wind_speed_10m: [Double?]?
            var is_day: [Int?]?
            var uv_index: [Double?]?
        }
        var hourly: Hourly
    }

    private func fetch(_ url: URL) async throws -> [Hour] {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw WeatherError.noData }
        let h = try JSONDecoder().decode(Response.self, from: data).hourly
        func at<T>(_ list: [T?]?, _ i: Int) -> T? { list.flatMap { i < $0.count ? $0[i] : nil } }
        return h.time.indices.compactMap { i in
            guard let temperature = at(h.temperature_2m, i) else { return nil }
            return Hour(time: Date(timeIntervalSince1970: h.time[i]), temperature: temperature,
                        feelsLike: at(h.apparent_temperature, i), humidity: at(h.relative_humidity_2m, i),
                        precipitation: at(h.precipitation, i), precipitationChance: at(h.precipitation_probability, i),
                        code: at(h.weather_code, i) ?? 0, wind: at(h.wind_speed_10m, i),
                        isDay: (at(h.is_day, i) ?? 1) == 1, uvIndex: at(h.uv_index, i))
        }
    }
}

/// WMO weather codes, as Open-Meteo reports them.
enum WeatherCondition: Equatable {
    case clear, partlyCloudy, cloudy, fog, drizzle, rain, heavyRain, snow, thunderstorm

    init(code: Int) {
        self = switch code {
        case 0: .clear
        case 1, 2: .partlyCloudy
        case 3: .cloudy
        case 45, 48: .fog
        case 51...57: .drizzle
        case 61, 63, 66, 80, 81: .rain
        case 65, 67, 82: .heavyRain
        case 71...77, 85, 86: .snow
        case 95...99: .thunderstorm
        default: .cloudy
        }
    }

    var title: String {
        switch self {
        case .clear: "Clear"
        case .partlyCloudy: "Partly cloudy"
        case .cloudy: "Cloudy"
        case .fog: "Fog"
        case .drizzle: "Drizzle"
        case .rain: "Rain"
        case .heavyRain: "Heavy rain"
        case .snow: "Snow"
        case .thunderstorm: "Thunderstorm"
        }
    }

    func symbol(isDay: Bool) -> String {
        switch self {
        case .clear: isDay ? "sun.max.fill" : "moon.stars.fill"
        case .partlyCloudy: isDay ? "cloud.sun.fill" : "cloud.moon.fill"
        case .cloudy: "cloud.fill"
        case .fog: "cloud.fog.fill"
        case .drizzle: "cloud.drizzle.fill"
        case .rain: "cloud.rain.fill"
        case .heavyRain: "cloud.heavyrain.fill"
        case .snow: "cloud.snow.fill"
        case .thunderstorm: "cloud.bolt.rain.fill"
        }
    }

    /// Wetter or wilder is worse; used to pick the condition that best describes a few hours.
    var severity: Int {
        switch self {
        case .clear: 0
        case .partlyCloudy: 1
        case .cloudy: 2
        case .fog: 3
        case .drizzle: 4
        case .rain: 5
        case .snow: 6
        case .heavyRain: 7
        case .thunderstorm: 8
        }
    }
}

/// A few hours of weather summed up: for a past walk, or the window of a planned one.
struct WeatherSummary {
    let hours: [WeatherService.Hour]

    init?(_ hours: [WeatherService.Hour]) {
        guard !hours.isEmpty else { return nil }
        self.hours = hours
    }

    /// The worst condition, if it lasted (a single wet hour in a long dry walk still counts).
    var main: WeatherService.Hour { hours.max { $0.condition.severity < $1.condition.severity }! }
    var condition: WeatherCondition { main.condition }
    var symbol: String { condition.symbol(isDay: hours[hours.count / 2].isDay) }
    var minTemp: Double { hours.map(\.temperature).min()! }
    var maxTemp: Double { hours.map(\.temperature).max()! }
    var feelsLike: Double? { hours.compactMap(\.feelsLike).max() }
    var humidity: Double? { average(hours.compactMap(\.humidity)) }
    var wind: Double? { hours.compactMap(\.wind).max() }
    var rain: Double { hours.compactMap(\.precipitation).reduce(0, +) }
    var rainChance: Double? { hours.compactMap(\.precipitationChance).max() }
    var uv: Double? { hours.compactMap(\.uvIndex).max() }

    var temperatureText: String {
        let low = Weather.temperature(minTemp), high = Weather.temperature(maxTemp)
        return low == high ? high : "\(low)–\(high)"
    }

    /// One line of advice for planning.
    var advice: (text: String, symbol: String, warning: Bool) {
        if condition == .thunderstorm { return ("Thunderstorms forecast. Pick another time.", "cloud.bolt.fill", true) }
        if let chance = rainChance, chance >= 60 { return ("Rain likely (\(Int(chance))%). Take a jacket.", "umbrella.fill", true) }
        if let feels = feelsLike, feels >= 32 {
            let daytime = hours.contains(where: \.isDay)
            return ("Hot: feels like \(Weather.temperature(feels)). Take water\(daytime ? " and go early or late" : "").",
                    "thermometer.sun.fill", true)
        }
        if let uv, uv >= 8 { return ("Very high UV (\(Int(uv.rounded()))). Sunscreen and a hat.", "sun.max.trianglebadge.exclamationmark.fill", true) }
        if let wind, wind >= 40 { return ("Strong wind, up to \(Int(wind)) km/h.", "wind", true) }
        if minTemp <= 3 { return ("Cold: \(Weather.temperature(minTemp)). Dress warmly.", "thermometer.snowflake", true) }
        if let chance = rainChance, chance >= 30 { return ("Some chance of rain (\(Int(chance))%).", "cloud.drizzle.fill", false) }
        if let uv, uv >= 6 { return ("High UV (\(Int(uv.rounded()))). Sunscreen recommended.", "sun.max.fill", false) }
        return ("Good conditions for a walk.", "checkmark.circle.fill", false)
    }

    private func average(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }
}

enum Weather {
    /// In the user's unit (°C or °F), rounded.
    static func temperature(_ celsius: Double) -> String {
        Measurement(value: celsius, unit: UnitTemperature.celsius)
            .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }

    /// Open-Meteo's data is CC BY 4.0: it must be credited where it's shown.
    static let credit = "Weather data by Open-Meteo.com"

    /// Hours a walk of `minutes` starting at `start` covers.
    static func window(_ hours: [WeatherService.Hour], start: Date, minutes: Double) -> [WeatherService.Hour] {
        let from = start.addingTimeInterval(-3599), to = start.addingTimeInterval(max(minutes, 30) * 60)
        return hours.filter { $0.time > from && $0.time < to }
    }

    /// The best start times in the coming days: daylight, dry, not too hot, not windy. Returns
    /// up to `count` starts, at least 3 hours apart, soonest first among equals.
    static func bestStarts(_ hours: [WeatherService.Hour], minutes: Double, count: Int = 3) -> [Date] {
        let now = Date.now
        var scored: [(Date, Double)] = []
        for hour in hours where hour.time > now && hour.time < now.addingTimeInterval(3 * 86400) {
            let window = window(hours, start: hour.time, minutes: minutes)
            guard !window.isEmpty, window.allSatisfy(\.isDay) else { continue }
            var score = 0.0
            for h in window {
                score += (h.precipitationChance ?? 0) / 10
                score += Double(h.condition.severity >= 4 ? h.condition.severity * 2 : 0)
                let feels = h.feelsLike ?? h.temperature
                score += max(0, feels - 26) * 1.5 + max(0, 10 - feels)
                score += max(0, (h.wind ?? 0) - 25) / 3
                score += max(0, (h.uvIndex ?? 0) - 6)
            }
            scored.append((hour.time, score / Double(window.count)))
        }
        var picked: [Date] = []
        for (time, _) in scored.sorted(by: { $0.1 < $1.1 || ($0.1 == $1.1 && $0.0 < $1.0) }) {
            guard !picked.contains(where: { abs($0.timeIntervalSince(time)) < 3 * 3600 }) else { continue }
            picked.append(time)
            if picked.count == count { break }
        }
        return picked.sorted()
    }
}
