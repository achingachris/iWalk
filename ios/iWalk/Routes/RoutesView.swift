import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

struct RoutesView: View {
    @Query(sort: \RouteRecord.updatedAt, order: .reverse) private var routes: [RouteRecord]
    @Environment(\.modelContext) private var context
    @Environment(PhoneSync.self) private var sync
    @Environment(AppServices.self) private var services
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @State private var startingOnWatch = false
    @State private var startMessage: String?

    var body: some View {
        @Bindable var services = services
        NavigationStack(path: $services.routesPath) {
            List {
                if let startMessage {
                    Text(startMessage).font(.footnote).foregroundStyle(.orange)
                }
                let colors = RouteColors.assign(routes)
                ForEach(routes) { route in
                    // The hidden link keeps the card full width (no disclosure chevron).
                    ZStack {
                        NavigationLink(value: route.id) { EmptyView() }.opacity(0)
                        RouteCard(route: route, colorIndex: colors[route.id] ?? 0)
                    }
                }
                .onDelete(perform: delete)
            }
            .listRowSpacing(14)
            .overlay {
                if routes.isEmpty {
                    ContentUnavailableView("No saved routes", systemImage: "map",
                                           description: Text("Plan a route while online, or tap Start for a walk without one. When you finish, iWalk asks whether to save it as a route."))
                }
            }
            .navigationTitle("Routes")
            .settingsToolbarButton()
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    startMenu
                }
            }
            .navigationDestination(for: UUID.self) { id in
                if let route = routes.first(where: { $0.id == id }) {
                    RouteDetailView(route: route)
                }
            }
        }
    }

    /// Start a walk, hike or run without a planned route. When it ends, iWalk asks whether to
    /// save the path as a route (SaveWalkSheet).
    private var startMenu: some View {
        Menu {
            if sync.canStartOnWatch {
                Section("On Apple Watch") {
                    ForEach(ActivityKind.allCases) { kind in
                        Button(kind.title, systemImage: kind.systemImage) {
                            startMessage = nil
                            startingOnWatch = true
                            Task {
                                startMessage = await services.startOnWatch(activity: kind, route: nil)
                                startingOnWatch = false
                            }
                        }
                    }
                }
            }
            Section("On iPhone") {
                ForEach(ActivityKind.allCases) { kind in
                    Button(kind.title, systemImage: kind.systemImage) {
                        startMessage = nil
                        tracking.start(route: nil, activity: kind)
                    }
                }
            }
        } label: {
            if startingOnWatch {
                ProgressView()
            } else {
                Label("Start", systemImage: "play.fill")
            }
        }
        .disabled(tracking.state != .idle || mirror.isActive || startingOnWatch)
        .accessibilityLabel("Start a workout without a route")
    }

    private func delete(at offsets: IndexSet) {
        for i in offsets { context.delete(routes[i]) }
        try? context.save()
        sync.routesChanged()
    }
}

/// A saved route as a card: map thumbnail first, then name, shape and stats.
private struct RouteCard: View {
    let route: RouteRecord
    let colorIndex: Int
    @ScaledMetric(relativeTo: .headline) private var iconWidth: CGFloat = 22

    var body: some View {
        let coords = route.coords
        let color = RouteStyle.color(colorIndex)
        VStack(alignment: .leading, spacing: 10) {
            RouteThumbnail(id: route.id, updatedAt: route.updatedAt, coords: coords, colorIndex: colorIndex)
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
            AdaptiveStack(spacing: 8) {
                Image(systemName: route.activity.systemImage)
                    .foregroundStyle(color)
                    .frame(width: iconWidth)
                Text(route.name)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                RouteShapeBadge(kind: RouteShapeKind.classify(coords), color: color)
            }
            Text([Format.distance(km: route.distanceKm), Format.minutes(route.durationMin),
                  route.elevGainM.map { "↑ \(Int($0.rounded())) m" }].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

struct RouteDetailView: View {
    let route: RouteRecord
    /// All routes, to give this one the same colour it has on the map and in the list.
    @Query private var allRoutes: [RouteRecord]
    @Environment(\.modelContext) private var context
    @Environment(PhoneSync.self) private var sync
    @Environment(AppServices.self) private var services
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @Environment(WalkMusic.self) private var music

    @State private var renaming = false
    @State private var newName = ""
    @State private var gpxURL: URL?
    @State private var watchStart: WatchStartState = .idle
    /// Where the elevation chart is being scrubbed, in km. Marks the same spot on the map.
    @State private var selectedKm: Double?

    enum WatchStartState: Equatable { case idle, starting, failed(String) }

    private var busy: Bool {
        tracking.state != .idle || mirror.isActive || watchStart == .starting
    }

    /// Launches the Watch app into this route's workout. The Watch records it (so it lands in
    /// Fitness with heart rate) and mirrors it back; the phone does not record ("one recorder").
    private func startOnWatch(_ route: RouteDTO) async {
        watchStart = .starting
        if let message = await services.startOnWatch(activity: route.activity, route: route) {
            watchStart = .failed(message)
        } else {
            watchStart = .idle
        }
    }

    var body: some View {
        let dto = route.dto
        let color = RouteStyle.color(RouteColors.index(of: route.id, in: allRoutes))
        List {
            // Map, stats and elevation share one card, so the map stays in view while the chart
            // is scrubbed.
            Section {
                RouteMap(route: dto.coords, routeColor: color, highlightM: selectedKm.map { $0 * 1000 })
                    .frame(height: 280)
                    .listRowInsets(EdgeInsets())
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Label(dto.activity.title, systemImage: dto.activity.systemImage)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(color)
                        RouteShapeBadge(kind: RouteShapeKind.classify(dto.coords), color: color)
                    }
                    HStack {
                        Stat(title: "Distance", value: Format.distance(km: dto.distanceKm))
                        Stat(title: "Time", value: Format.minutes(dto.durationMin))
                        Stat(title: "Climb", value: dto.elevGainM.map { "\(Int($0.rounded())) m" } ?? "—")
                    }
                    if let elevation = dto.elevProfile, let interval = dto.elevationIntervalM {
                        ElevationChart(elevation: elevation, intervalM: interval, selectedKm: $selectedKm, color: color)
                            .frame(height: 120)
                            .padding(.top, 4)
                    }
                }
                .padding(.vertical, 2)
            } footer: {
                if dto.elevProfile != nil {
                    Text("Drag along the elevation chart to see each spot on the map.")
                }
            }

            if let start = dto.coords.first {
                Section {
                    ForecastButton(target: ForecastTarget(name: route.name, activity: dto.activity, start: start,
                                                          distanceKm: dto.distanceKm, durationMin: dto.durationMin,
                                                          routeId: route.id))
                } header: {
                    Text("Weather")
                } footer: {
                    Text("See the forecast, find the best time, and schedule it with a countdown, or add it to Calendar or Reminders.")
                }
            }

            if music.spotify.isConfigured {
                Section {
                    PlaylistRow(playlist: Binding(get: { route.playlist }, set: { choice in
                        route.playlist = choice
                        try? context.save()
                    }))
                } header: {
                    Text("Music")
                } footer: {
                    Text("Starts in Spotify when you start this route, on the iPhone or the Watch.")
                }
            }

            Section {
                Button("Edit in planner", systemImage: "pencil") {
                    services.planner.load(dto, playlist: route.playlist)
                    services.selectedTab = .plan
                }
                Button("Rename", systemImage: "character.cursor.ibeam") {
                    newName = route.name
                    renaming = true
                }
                if let gpxURL {
                    ShareLink(item: gpxURL) {
                        Label("Export GPX", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                Text(sync.canStartOnWatch
                     ? "Both start buttons save a \(dto.activity.title.lowercased()) workout with its route to Health and Fitness. Wearing your Watch? Start there: it records heart rate and the phone shows it live."
                     : "Starting saves a \(dto.activity.title.lowercased()) workout with its route to Health and Fitness.")
            }
        }
        .safeAreaInset(edge: .bottom) {
            startBar(dto).tint(color)
        }
        .navigationTitle(route.name)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: route.updatedAt) { gpxURL = writeGPX(dto) }
        .alert("Rename route", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") {
                guard !newName.isEmpty else { return }
                route.name = newName
                route.updatedAt = .now
                try? context.save()
                sync.routesChanged()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// The main actions, always in reach at the bottom of the screen.
    private func startBar(_ dto: RouteDTO) -> some View {
        VStack(spacing: 8) {
            if case .failed(let message) = watchStart {
                Text(message).font(.footnote).foregroundStyle(.orange)
            }
            if mirror.isActive {
                Text("A Watch workout is running. The Watch records; the phone shows it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { startButtons(dto) }
                VStack(spacing: 8) { startButtons(dto) }
            }
            .controlSize(.large)
            .disabled(busy)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder private func startButtons(_ dto: RouteDTO) -> some View {
        if sync.canStartOnWatch {
            Button {
                Task { await startOnWatch(dto) }
            } label: {
                Label(watchStart == .starting ? "Starting…" : "Start on Watch", systemImage: "applewatch")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            Button {
                startOnPhone(dto)
            } label: {
                Label("Start on iPhone", systemImage: "iphone")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        } else {
            Button {
                startOnPhone(dto)
            } label: {
                Label("Start \(dto.activity.title.lowercased())", systemImage: "play.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func startOnPhone(_ dto: RouteDTO) {
        watchStart = .idle
        tracking.start(route: dto, activity: dto.activity)
    }

    private func writeGPX(_ dto: RouteDTO) -> URL? {
        let safe = dto.name.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appending(path: "\(safe).gpx")
        do {
            try GPX.document(for: dto).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }
}
