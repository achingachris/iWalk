import EventKit
import EventKitUI
import SwiftData
import SwiftUI
import UserNotifications
import iWalkCore
import iWalkStore

// MARK: - Past walks

/// The weather during a walk, on its page: condition, temperature, feels like, humidity, wind
/// and rain. Loaded once (online) and kept.
struct WalkWeatherRow: View {
    let session: SessionRecord
    @Environment(NetworkMonitor.self) private var network
    @State private var hours: [WeatherService.Hour]?
    @State private var failed = false
    @ScaledMetric(relativeTo: .title) private var symbolWidth: CGFloat = 40

    var body: some View {
        Group {
            if let summary = hours.flatMap(WeatherSummary.init) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: summary.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.title)
                        .frame(width: symbolWidth)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(summary.condition.title) · \(summary.temperatureText)")
                            .font(.subheadline.weight(.semibold))
                        Text(details(summary))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            } else if failed || Self.tooRecent(session) {
                Label(Self.tooRecent(session) ? "Weather for this walk appears within a day."
                      : WeatherService.place(of: session) == nil ? "No location for this walk, so no weather."
                      : "Weather isn't available for this walk.", systemImage: "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Label(network.isOnline ? "Loading weather…" : "Weather loads when you're online.", systemImage: "cloud")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: network.isOnline) { await load() }
    }

    private func details(_ s: WeatherSummary) -> String {
        var parts: [String] = []
        if let feels = s.feelsLike { parts.append("Feels like \(Weather.temperature(feels))") }
        if let humidity = s.humidity { parts.append("\(Int(humidity.rounded()))% humidity") }
        if let wind = s.wind { parts.append("Wind \(Int(wind.rounded())) km/h") }
        parts.append(s.rain >= 0.1 ? String(format: "%.1f mm rain", s.rain) : "Dry")
        return parts.joined(separator: " · ")
    }

    /// The archive needs a few hours to catch up with a walk that just ended.
    static func tooRecent(_ session: SessionRecord) -> Bool {
        Date.now.timeIntervalSince(session.end) < 2 * 3600
    }

    private func load() async {
        if let cached = WeatherService.shared.cached(for: session) { hours = cached; return }
        guard network.isOnline, !Self.tooRecent(session) else { return }
        do {
            hours = try await WeatherService.shared.weather(for: session)
        } catch {
            failed = !(error is URLError)
        }
    }
}

/// Icon and temperature for a History row.
struct WalkWeatherBadge: View {
    let session: SessionRecord
    @Environment(NetworkMonitor.self) private var network
    @State private var summary: WeatherSummary?

    var body: some View {
        Group {
            if let summary {
                Label(Weather.temperature(summary.maxTemp), systemImage: summary.symbol)
                    .accessibilityLabel("\(summary.condition.title), \(Weather.temperature(summary.maxTemp))")
            } else {
                // An empty Group has no view to run the task on.
                Color.clear.frame(width: 0, height: 0)
            }
        }
        .task(id: network.isOnline) {
            if let cached = WeatherService.shared.cached(for: session) {
                summary = WeatherSummary(cached)
            } else if network.isOnline, !WalkWeatherRow.tooRecent(session),
                      let hours = try? await WeatherService.shared.weather(for: session) {
                summary = WeatherSummary(hours)
            }
        }
    }
}

// MARK: - Planning

/// What a forecast is for: a planned or saved route.
struct ForecastTarget: Identifiable {
    var id: String { "\(name)-\(start.latitude)-\(start.longitude)" }
    var name: String
    var activity: ActivityKind
    var start: Coordinate
    var distanceKm: Double
    var durationMin: Double
    /// The saved route, when there is one: only saved routes can be scheduled.
    var routeId: UUID? = nil
    /// For a route that isn't saved yet (in the planner): saves it and returns its ID, so it can
    /// be scheduled in the same step.
    var saveRoute: (() -> UUID?)? = nil
    /// The playlist chosen in the planner for a route that isn't saved yet.
    var playlist: PlaylistChoice? = nil
}

/// A one-line forecast for right now, that opens the full forecast.
struct ForecastButton: View {
    let target: ForecastTarget
    /// Just the weather symbol and temperature, for a row it shares with other buttons.
    var compact = false
    @Environment(NetworkMonitor.self) private var network
    @State private var now: WeatherService.Hour?
    @State private var showing = false

    var body: some View {
        Button {
            showing = true
        } label: {
            if compact {
                HStack(spacing: 6) {
                    if let now {
                        Image(systemName: now.condition.symbol(isDay: now.isDay)).symbolRenderingMode(.multicolor)
                        Text(Weather.temperature(now.temperature)).monospacedDigit()
                    } else {
                        Image(systemName: "cloud.sun")
                    }
                    Image(systemName: "calendar.badge.clock").foregroundStyle(.tint)
                }
                .font(.subheadline.weight(.semibold))
                .contentShape(Rectangle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Weather and plan a time")
            } else {
            HStack(spacing: 8) {
                if let now {
                    Image(systemName: now.condition.symbol(isDay: now.isDay)).symbolRenderingMode(.multicolor)
                    Text("\(Weather.temperature(now.temperature)) now").monospacedDigit()
                } else {
                    Image(systemName: "cloud.sun")
                    Text(network.isOnline ? "Weather" : "Weather needs internet")
                }
                Spacer()
                Text("Plan a time").foregroundStyle(.tint)
                Image(systemName: "calendar.badge.clock").foregroundStyle(.tint)
            }
            .font(.subheadline)
            .contentShape(Rectangle())
            }
        }
        .forecastButtonStyle(compact: compact)
        .task(id: "\(target.id)-\(network.isOnline)") {
            guard network.isOnline else { return }
            now = try? await WeatherService.shared.forecast(at: target.start).first
        }
        .sheet(isPresented: $showing) { ForecastSheet(target: target) }
    }
}

private extension View {
    /// Compact: a standard bordered capsule, for a row of buttons. Full: plain, as a list row.
    @ViewBuilder func forecastButtonStyle(compact: Bool) -> some View {
        if compact {
            buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.large)
        } else {
            buttonStyle(.plain)
        }
    }
}

/// The forecast for a walk at a chosen time, the best times in the next three days, and a
/// reminder or calendar event for it.
struct ForecastSheet: View {
    let target: ForecastTarget
    /// A planned walk being changed: the sheet starts at its time and reminder and saves changes to it.
    let editing: PlannedWalk?
    @Environment(\.dismiss) private var dismiss
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.modelContext) private var context
    @Environment(AppServices.self) private var services
    @State private var hours: [WeatherService.Hour] = []
    @State private var scheduled: Date?
    @State private var error: String?
    @State private var start = ForecastSheet.nextHour()
    @State private var best: [Date] = []
    @State private var eventShown = false
    @State private var reminderMessage: String?
    @State private var remindBefore: Int
    /// The route to schedule: the target's, or the one saved when scheduling from the planner.
    @State private var routeID: UUID?
    /// The Spotify playlist for this walk; starts as the plan's or the route's.
    @State private var playlist: PlaylistChoice?
    @Environment(WalkMusic.self) private var music
    @Environment(PhoneSync.self) private var sync
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(target: ForecastTarget, editing: PlannedWalk? = nil) {
        self.target = target
        self.editing = editing
        _start = State(initialValue: editing?.start ?? ForecastSheet.nextHour())
        _remindBefore = State(initialValue: editing.map { $0.remindMinutes ?? 0 } ?? 30)
        _routeID = State(initialValue: target.routeId)
        _playlist = State(initialValue: editing?.playlist ?? target.playlist)
    }

    private var canSchedule: Bool { routeID != nil || target.saveRoute != nil }

    private var hasChanges: Bool {
        guard let editing else { return false }
        return editing.start != start || (editing.remindMinutes ?? 0) != remindBefore
            || editing.playlist?.uri != playlist?.uri
    }

    var body: some View {
        NavigationStack {
            List {
                if hours.isEmpty {
                    Section {
                        if let error {
                            Label(error, systemImage: "wifi.slash").foregroundStyle(.secondary)
                        } else {
                            HStack { ProgressView(); Text("Loading forecast…").foregroundStyle(.secondary) }
                        }
                    }
                    // A planned walk can be moved without the forecast (offline).
                    if editing != nil, error != nil {
                        Section("Your \(target.activity.title.lowercased())") {
                            DatePicker("Start", selection: $start, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                        }
                    }
                } else {
                    if !best.isEmpty {
                        Section {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(best, id: \.self) { time in
                                        BestTimeChip(time: time, hours: Weather.window(hours, start: time, minutes: target.durationMin),
                                                     selected: Calendar.current.isDate(time, equalTo: start, toGranularity: .hour)) {
                                            withAnimation(reduceMotion ? nil : .snappy) { start = time }
                                        }
                                    }
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                        } header: {
                            Text("Best times")
                        } footer: {
                            Text("In daylight over the next 3 days: driest, with the most comfortable temperature, wind and UV.")
                        }
                    }
                    Section("Your \(target.activity.title.lowercased())") {
                        DatePicker("Start", selection: $start, in: Date.now...(hours.last?.time ?? .now),
                                   displayedComponents: [.date, .hourAndMinute])
                        if let summary = WeatherSummary(Weather.window(hours, start: start, minutes: target.durationMin)) {
                            summaryView(summary)
                        } else {
                            Text("No forecast for that time yet. Forecasts reach 7 days ahead.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Section("That day, hour by hour") {
                        HourStrip(hours: hours.filter { Calendar.current.isDate($0.time, inSameDayAs: start) },
                                  start: start, durationMin: target.durationMin) { time in
                            withAnimation(reduceMotion ? nil : .snappy) { start = time }
                        }
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                    }
                }
                if music.spotify.isConfigured && (canSchedule || editing != nil) {
                    Section {
                        PlaylistRow(playlist: $playlist)
                    } header: {
                        Text("Music")
                    } footer: {
                        Text("Starts in Spotify when this \(target.activity.title.lowercased()) starts, on the iPhone or the Watch.")
                    }
                }
                Section {
                    Picker("Remind me", selection: $remindBefore) {
                        Text("At start").tag(0)
                        Text("15 min before").tag(15)
                        Text("30 min before").tag(30)
                        Text("1 hour before").tag(60)
                        Text("2 hours before").tag(120)
                    }
                    if editing == nil, canSchedule {
                        Button {
                            Task { await schedule() }
                        } label: {
                            Label(scheduled == start ? "Scheduled"
                                  : routeID == nil ? "Save route and schedule" : "Schedule in iWalk",
                                  systemImage: scheduled == start ? "checkmark.circle.fill" : "calendar.badge.clock")
                        }
                        .disabled(scheduled == start)
                        if scheduled != nil {
                            Button("Show in Planned", systemImage: "arrow.right.circle") {
                                services.selectedTab = .planned
                                dismiss()
                            }
                        }
                    }
                    Button("Add to Calendar", systemImage: "calendar.badge.plus") { eventShown = true }
                    Button("Add a Reminder", systemImage: "checklist") { Task { await addReminder() } }
                } header: {
                    Text("Remember it")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        if let reminderMessage { Text(reminderMessage).foregroundStyle(.primary) }
                        Text(!canSchedule
                             ? "Save the route to schedule it in iWalk. The event or reminder includes the route, its distance and time, and the forecast. \(Weather.credit)."
                             : editing != nil
                             ? "Done saves your changes and moves the countdown and the notification. Events and reminders you added before aren't changed. \(Weather.credit)."
                             : routeID == nil
                             ? "Scheduling saves the route as “\(target.name)”, then adds a countdown to the Planned tab and a notification before it starts. The event or reminder includes the route, its distance and time, and the forecast. \(Weather.credit)."
                             : "Scheduling adds a countdown to the Planned tab and a notification before it starts. The event or reminder includes the route, its distance and time, and the forecast. \(Weather.credit).")
                    }
                }
            }
            .navigationTitle(editing == nil ? target.name : "Change \(target.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let editing {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { saveChanges(to: editing) }
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .task(id: network.isOnline) { await load() }
            // Edits are saved with Done; a swipe down mustn't drop them silently.
            .interactiveDismissDisabled(hasChanges)
            .onAppear {
                // A new plan starts with the route's playlist.
                guard editing == nil, playlist == nil, let routeID else { return }
                playlist = try? context.fetch(FetchDescriptor<RouteRecord>(predicate: #Predicate { $0.id == routeID }))
                    .first?.playlist
            }
            .sheet(isPresented: $eventShown) {
                EventEditor(event: makeEvent()).ignoresSafeArea()
            }
        }
    }

    @ViewBuilder private func summaryView(_ s: WeatherSummary) -> some View {
        HStack(spacing: 14) {
            Image(systemName: s.symbol).symbolRenderingMode(.multicolor).font(.largeTitle)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.condition.title).font(.headline)
                Text(s.temperatureText + (s.feelsLike.map { " · feels like \(Weather.temperature($0))" } ?? ""))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        HStack {
            Stat(title: "Rain", value: s.rainChance.map { "\(Int($0))%" } ?? "—")
            Stat(title: "Wind", value: s.wind.map { "\(Int($0.rounded())) km/h" } ?? "—")
            Stat(title: "UV", value: s.uv.map { "\(Int($0.rounded()))" } ?? "—")
            Stat(title: "Humidity", value: s.humidity.map { "\(Int($0.rounded()))%" } ?? "—")
        }
        let advice = s.advice
        Label(advice.text, systemImage: advice.symbol)
            .font(.subheadline)
            .foregroundStyle(advice.warning ? .orange : .green)
    }

    private func load() async {
        guard hours.isEmpty else { return }
        guard network.isOnline else {
            error = "The forecast needs internet."
            return
        }
        do {
            hours = try await WeatherService.shared.forecast(at: target.start)
            error = nil
            best = Weather.bestStarts(hours, minutes: target.durationMin)
            // A better default than the next hour; a planned walk keeps its own time.
            if editing == nil, let first = best.first { start = first }
        } catch {
            self.error = "Couldn't load the forecast. \(error.localizedDescription)"
        }
    }

    private static func nextHour() -> Date {
        let hour = Calendar.current.dateInterval(of: .hour, for: .now)?.start ?? .now
        return hour.addingTimeInterval(3600)
    }

    // MARK: Calendar and Reminders

    private var notes: String {
        var lines = ["\(target.activity.title) · \(Format.distance(km: target.distanceKm)) · about \(Format.minutes(target.durationMin))"]
        if let s = WeatherSummary(Weather.window(hours, start: start, minutes: target.durationMin)) {
            lines.append("Forecast: \(s.condition.title), \(s.temperatureText)"
                         + (s.rainChance.map { ", \(Int($0))% chance of rain" } ?? ""))
            lines.append(s.advice.text)
        }
        lines.append("Open iWalk → Routes to start it.")
        return lines.joined(separator: "\n")
    }

    private var location: EKStructuredLocation {
        let place = EKStructuredLocation(title: "\(target.name) start")
        place.geoLocation = CLLocation(latitude: target.start.latitude, longitude: target.start.longitude)
        return place
    }

    private func makeEvent() -> EKEvent {
        let event = EKEvent(eventStore: Self.store)
        event.title = "\(target.activity.title): \(target.name)"
        event.startDate = start
        event.endDate = start.addingTimeInterval(max(target.durationMin, 15) * 60)
        event.notes = notes
        event.structuredLocation = location
        event.addAlarm(EKAlarm(relativeOffset: -Double(remindBefore) * 60))
        return event
    }

    /// Saves the walk to the Planned tab, with a notification before it. A route from the planner
    /// that isn't saved yet is saved first.
    private func schedule() async {
        if routeID == nil { routeID = target.saveRoute?() }
        guard let routeID else {
            reminderMessage = "Couldn't save the route, so it isn't scheduled. Save it from the planner and try again."
            return
        }
        let plan = PlannedWalk(routeId: routeID, routeName: target.name, activity: target.activity, start: start,
                               durationMin: target.durationMin, distanceKm: target.distanceKm,
                               startCoordinate: target.start, remindMinutes: remindBefore)
        plan.playlist = playlist
        context.insert(plan)
        try? context.save()
        sync.routesChanged()   // the Watch shows planned walks too
        scheduled = start
        let forecast = WeatherSummary(Weather.window(hours, start: start, minutes: target.durationMin))
        let allowed = await PlanNotifications.schedule(plan, forecast: forecast)
        reminderMessage = "Scheduled for \(start.formatted(date: .abbreviated, time: .shortened))."
            + (allowed ? "" : " Notifications are off for iWalk, so there's no alert; turn them on in Settings.")
    }

    /// Saves the new time, reminder and playlist (Done), and moves the notification with them.
    private func saveChanges(to plan: PlannedWalk) {
        if hasChanges {
            plan.start = start
            plan.remindMinutes = remindBefore
            plan.playlist = playlist
            try? context.save()
            sync.routesChanged()
            let forecast = WeatherSummary(Weather.window(hours, start: start, minutes: target.durationMin))
            Task { await PlanNotifications.schedule(plan, forecast: forecast) }
        }
        dismiss()
    }

    private func addReminder() async {
        do {
            guard try await Self.store.requestFullAccessToReminders() else {
                reminderMessage = "iWalk can't add reminders. Allow it in Settings → Privacy & Security → Reminders."
                return
            }
            let reminder = EKReminder(eventStore: Self.store)
            reminder.title = "\(target.activity.title): \(target.name)"
            reminder.notes = notes
            reminder.calendar = Self.store.defaultCalendarForNewReminders()
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .timeZone], from: start)
            let alarm = EKAlarm(absoluteDate: start.addingTimeInterval(-Double(remindBefore) * 60))
            reminder.addAlarm(alarm)
            try Self.store.save(reminder, commit: true)
            reminderMessage = "Added to Reminders for \(start.formatted(date: .abbreviated, time: .shortened))."
        } catch {
            reminderMessage = "Couldn't add the reminder. \(error.localizedDescription)"
        }
    }

    static let store = EKEventStore()
}

private struct BestTimeChip: View {
    let time: Date
    let hours: [WeatherService.Hour]
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(time.formatted(.dateTime.weekday(.abbreviated).hour().minute()))
                    .font(.subheadline.weight(.semibold))
                if let s = WeatherSummary(hours) {
                    Label(s.temperatureText, systemImage: s.symbol)
                        .symbolRenderingMode(.multicolor)
                        .font(.caption)
                    Text(s.rainChance.map { "\(Int($0))% rain" } ?? s.condition.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(minWidth: 110, alignment: .leading)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                if selected { RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor, lineWidth: 1.5) }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The day's hours; the walk's hours are highlighted, and a tap starts the walk at that hour.
private struct HourStrip: View {
    let hours: [WeatherService.Hour]
    let start: Date
    let durationMin: Double
    let onPick: (Date) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption) private var columnWidth: CGFloat = 46
    @ScaledMetric(relativeTo: .body) private var symbolHeight: CGFloat = 22

    var body: some View {
        let window = Set(Weather.window(hours, start: start, minutes: durationMin).map(\.time))
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(hours, id: \.time) { hour in
                        Button { onPick(hour.time) } label: {
                            VStack(spacing: 5) {
                                Text(hour.time.formatted(.dateTime.hour()))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Image(systemName: hour.condition.symbol(isDay: hour.isDay))
                                    .symbolRenderingMode(.multicolor)
                                    .frame(height: symbolHeight)
                                Text(Weather.temperature(hour.temperature))
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                Text(hour.precipitationChance.map { "\(Int($0))%" } ?? " ")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.blue)
                            }
                            .frame(minWidth: columnWidth, minHeight: 44)
                            .padding(.vertical, 6)
                            .background(window.contains(hour.time) ? Color.accentColor.opacity(0.18) : .clear,
                                        in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(RoundedRectangle(cornerRadius: 10))
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(window.contains(hour.time) ? .isSelected : [])
                        .accessibilityHint("Starts the walk at this hour")
                        .id(hour.time)
                    }
                }
            }
            .onAppear { scroll(proxy, animated: false) }
            .onChange(of: start) { scroll(proxy, animated: true) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, animated: Bool) {
        guard let first = hours.first(where: { $0.time >= start.addingTimeInterval(-3599) }) else { return }
        if animated && !reduceMotion {
            withAnimation { proxy.scrollTo(first.time, anchor: .leading) }
        } else {
            proxy.scrollTo(first.time, anchor: .leading)
        }
    }
}

/// The system's event editor, prefilled. It runs outside the app, so iWalk needs no calendar
/// access: the person saves the event themselves.
private struct EventEditor: UIViewControllerRepresentable {
    let event: EKEvent
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> EKEventEditViewController {
        let editor = EKEventEditViewController()
        editor.eventStore = ForecastSheet.store
        editor.event = event
        editor.editViewDelegate = context.coordinator
        return editor
    }

    func updateUIViewController(_ controller: EKEventEditViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(dismiss: dismiss) }

    final class Coordinator: NSObject, EKEventEditViewDelegate {
        let dismiss: DismissAction
        init(dismiss: DismissAction) { self.dismiss = dismiss }

        func eventEditViewController(_ controller: EKEventEditViewController, didCompleteWith action: EKEventEditViewAction) {
            dismiss()
        }
    }
}

/// The alert before a planned walk.
enum PlanNotifications {
    static func identifier(_ id: UUID) -> String { "plan-\(id.uuidString)" }

    /// Returns false when notifications aren't allowed.
    @discardableResult
    static func schedule(_ plan: PlannedWalk, forecast: WeatherSummary?) async -> Bool {
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return false }
        cancel(plan.id)
        guard let minutes = plan.remindMinutes else { return true }
        let fireDate = plan.start.addingTimeInterval(-Double(minutes) * 60)
        guard fireDate > .now else { return true }
        let content = UNMutableNotificationContent()
        content.title = minutes == 0 ? "Time for \(plan.routeName)" : "\(plan.routeName) in \(Format.minutes(Double(minutes)))"
        var body = "\(plan.activity.title) · \(Format.distance(km: plan.distanceKm)) · about \(Format.minutes(plan.durationMin))."
        if let forecast { body += " Forecast: \(forecast.condition.title.lowercased()), \(forecast.temperatureText)." }
        content.body = body
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(
            dateMatching: Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate),
            repeats: false)
        try? await center.add(UNNotificationRequest(identifier: identifier(plan.id), content: content, trigger: trigger))
        return true
    }

    static func cancel(_ id: UUID) {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier(id)])
    }
}
