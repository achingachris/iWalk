import HealthKit
import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

/// iWalk sessions (phone and Watch) plus other Health workouts, without duplicates.
struct HistoryView: View {
    @Query(sort: \SessionRecord.start, order: .reverse) private var sessions: [SessionRecord]
    @Environment(AppServices.self) private var services
    @Environment(RouteReviewer.self) private var reviewer
    @Environment(HealthImporter.self) private var importer
    @State private var healthWorkouts: [HKWorkout] = []
    @AppStorage("historyFavoritesOnly") private var favoritesOnly = false
    @State private var savingID: UUID?
    @State private var message: String?
    @State private var sharing: SessionRecord?

    private var otherWorkouts: [HKWorkout] {
        let known = Set(sessions.compactMap(\.healthKitUUID))
        return healthWorkouts.filter { !known.contains($0.uuid) }
    }

    private var shown: [SessionRecord] {
        favoritesOnly ? sessions.filter(\.isFavorite) : sessions
    }

    private var showsHealthSection: Bool { !favoritesOnly && !otherWorkouts.isEmpty }

    private var emptyMessage: String {
        favoritesOnly ? "Tap the heart on a walk to add it here." : "Walks you record or import from Health appear here."
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if shown.isEmpty, showsHealthSection {
                        Text(emptyMessage).foregroundStyle(.secondary)
                    }
                    ForEach(shown) { s in
                        NavigationLink {
                            SessionDetailView(session: s)
                        } label: {
                            SessionRow(session: s, isSaving: savingID == s.id)
                        }
                        .swipeActions(edge: .leading) {
                            Button(s.isFavorite ? "Unfavourite" : "Favourite",
                                   systemImage: s.isFavorite ? "heart.slash" : "heart") { s.isFavorite.toggle() }
                                .tint(.pink)
                        }
                        .swipeActions(edge: .trailing) {
                            if s.routeReview != .created, s.hasMap {
                                Button("Save as route", systemImage: "plus.square.on.square") { save(s) }
                                    .tint(RouteStyle.saved)
                            }
                        }
                        .contextMenu {
                            Button(s.isFavorite ? "Remove from favourites" : "Add to favourites",
                                   systemImage: s.isFavorite ? "heart.slash" : "heart") { s.isFavorite.toggle() }
                            if s.routeReview != .created, s.hasMap {
                                Button("Save as route", systemImage: "plus.square.on.square") { save(s) }
                            }
                            Button("Share", systemImage: "square.and.arrow.up") { sharing = s }
                        }
                    }
                } header: {
                    Text(favoritesOnly ? "Favourites" : "Walks")
                }
                if showsHealthSection {
                    Section {
                        ForEach(otherWorkouts, id: \.uuid) { w in
                            HealthOnlyRow(workout: w)
                        }
                    } header: {
                        Text("In Health, not synced yet")
                    } footer: {
                        Text("Sync from Health in Settings brings these into iWalk. Ones without a GPS route come in without a map.")
                    }
                }
            }
            .overlay {
                if shown.isEmpty, !showsHealthSection {
                    ContentUnavailableView(favoritesOnly ? "No favourites yet" : "No walks yet",
                                           systemImage: favoritesOnly ? "heart" : "figure.walk",
                                           description: Text(emptyMessage))
                }
            }
            .navigationTitle("History")
            .settingsToolbarButton()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Picker("Show", selection: $favoritesOnly) {
                        Label("All walks", systemImage: "list.bullet").tag(false)
                        Label("Favourites", systemImage: "heart.fill").tag(true)
                    }
                    .pickerStyle(.menu)
                }
            }
            .refreshable { await loadWorkouts() }
            .task {
                await loadWorkouts()
                await importer.refillMissingTracks()   // Health copies whose GPS route came late
            }
            .alert("Save as route", isPresented: Binding(get: { message != nil },
                                                         set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: {
                Text(message ?? "")
            }
            .sheet(item: $sharing) { ShareWalkSheet(session: $0) }
        }
    }

    private func save(_ session: SessionRecord) {
        guard savingID == nil else { return }
        savingID = session.id
        Task {
            do {
                let route = try await reviewer.saveAsRoute(session)
                message = "Saved as “\(route.name)”. You'll find it in Routes."
            } catch {
                message = error.localizedDescription
            }
            savingID = nil
        }
    }

    private func loadWorkouts() async {
        let types: [HKWorkoutActivityType] = [.walking, .hiking, .running]
        let predicate = NSCompoundPredicate(orPredicateWithSubpredicates: types.map { HKQuery.predicateForWorkouts(with: $0) })
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.endDate, order: .reverse)],
            limit: 50
        )
        do {
            healthWorkouts = try await descriptor.result(for: services.health)
        } catch {
            healthWorkouts = []
        }
    }
}

extension SessionSource {
    var title: String {
        switch self {
        case .phone: "iPhone"
        case .watch: "Apple Watch"
        case .health: "Health"
        }
    }

    var systemImage: String {
        switch self {
        case .phone: "iphone"
        case .watch: "applewatch"
        case .health: "heart.text.square"
        }
    }
}

extension SessionRecord {
    /// The walk's own name, or the route it followed, or its activity.
    var title: String { name ?? routeName ?? activity.title }
}

private struct SessionRow: View {
    @Bindable var session: SessionRecord
    var isSaving = false
    @ScaledMetric(relativeTo: .title2) private var iconWidth: CGFloat = 36

    var body: some View {
        AdaptiveStack(spacing: 12) {
            Image(systemName: session.activity.systemImage).font(.title2).frame(width: iconWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.title).font(.headline)
                Text("\(session.start.formatted(date: .abbreviated, time: .shortened)) · \(Format.distance(km: session.distanceKm)) · \(Format.duration(session.end.timeIntervalSince(session.start)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                AdaptiveStack(spacing: 10) {
                    Label(session.source.title, systemImage: session.source.systemImage)
                    if !session.hasMap {
                        Label("No map", systemImage: "map")
                    }
                    WalkWeatherBadge(session: session)
                    if let mood = session.musicMood {
                        Label(mood, systemImage: "music.note")
                            .lineLimit(1)
                            .accessibilityLabel("Music Mood: \(mood)")
                    }
                    if session.name != nil, let route = session.routeName, route != session.title {
                        Label(route, systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .labelStyle(CompactLabel())
                if isSaving {
                    Label("Saving as a route…", systemImage: "hourglass")
                        .font(.caption.bold())
                        .foregroundStyle(RouteStyle.saved)
                } else if session.routeReview == .pending {
                    Label("Different path from the route. Review", systemImage: "arrow.triangle.branch")
                        .font(.caption.bold())
                        .foregroundStyle(.orange)
                } else if session.routeReview == .awaitingSave {
                    Label("Save as a route?", systemImage: "plus.square.on.square")
                        .font(.caption.bold())
                        .foregroundStyle(RouteStyle.saved)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            FavoriteButton(isFavorite: $session.isFavorite)
        }
    }
}

/// A Label with a tight icon gap (List's default reserves a wide icon column).
struct CompactLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon
            configuration.title
        }
    }
}

/// The heart: favourites a walk. Its own tap target, separate from the row's link.
struct FavoriteButton: View {
    @Binding var isFavorite: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .spring(duration: 0.3)) { isFavorite.toggle() }
        } label: {
            Image(systemName: isFavorite ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(isFavorite ? Color.pink : Color.secondary)
                .symbolEffect(.bounce, value: isFavorite)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .sensoryFeedback(.impact(weight: .light), trigger: isFavorite)
        .accessibilityLabel(isFavorite ? "Remove from favourites" : "Add to favourites")
    }
}

/// In place of the map, on a walk with no GPS route.
private struct NoMapNote: View {
    let source: SessionSource

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("No map for this walk").font(.subheadline.weight(.semibold))
                Text(source == .health
                     ? "It's in Health without a GPS route, for example a walk with location off or on a treadmill."
                     : "No location was recorded during it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "map").foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
    }
}

extension SessionRecord {
    /// Has a GPS track. Checked on the stored bytes, so History rows don't decode every track
    /// (a walk without one stores an empty list, "[]").
    var hasMap: Bool { trackData.count > 2 }
}

private struct HealthOnlyRow: View {
    let workout: HKWorkout
    @ScaledMetric(relativeTo: .title2) private var iconWidth: CGFloat = 36

    var body: some View {
        let activity = ActivityKind(workoutActivityType: workout.workoutActivityType)
        let km = workout.statistics(for: HKQuantityType(.distanceWalkingRunning))?
            .sumQuantity()?.doubleValue(for: .meterUnit(with: .kilo)) ?? 0
        AdaptiveStack(spacing: 12) {
            Image(systemName: activity.systemImage).font(.title2).frame(width: iconWidth)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(activity.title).font(.headline)
                Text("\(workout.startDate.formatted(date: .abbreviated, time: .shortened)) · \(Format.distance(km: km)) · \(Format.duration(workout.duration))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct SessionDetailView: View {
    @Bindable var session: SessionRecord
    @State private var snapped: [Coordinate]?
    @State private var savingRoute = false
    @State private var saveError: String?
    @State private var sharing = false
    @Query private var media: [WalkMedia]
    @State private var thumbnails: [UUID: UIImage] = [:]
    @State private var moments = MomentsController()

    init(session: SessionRecord) {
        self.session = session
        let id = session.id
        _media = Query(filter: #Predicate<WalkMedia> { $0.sessionId == id }, sort: \.capturedAt)
    }

    private var pins: [MomentPin] {
        media.compactMap { item in
            item.coordinate.map {
                MomentPin(id: item.id, coordinate: $0,
                          systemImage: item.kind == .audio ? "mic.fill" : item.kind == .note ? "note.text" : "photo",
                          thumbnail: thumbnails[item.id])
            }
        }
    }
    @State private var snapping = false
    @State private var snapError: String?
    @Environment(NetworkMonitor.self) private var network
    @Environment(AppServices.self) private var services
    @Environment(RouteReviewer.self) private var reviewer
    @Environment(\.modelContext) private var context
    @Query private var routes: [RouteRecord]

    /// Heart rate and energy often reach Health after the walk ends (a Watch syncing its readings,
    /// the iPhone's own energy estimate), so fill the gaps whenever the session is opened.
    private func fillVitalsFromHealth() async {
        guard session.avgHR == nil || session.activeEnergyKcal == nil else { return }
        let vitals = await HealthVitals.read(from: services.health, start: session.start, end: session.end)
        guard vitals.avgHR != nil || vitals.activeEnergyKcal != nil else { return }
        session.avgHR = session.avgHR ?? vitals.avgHR
        session.activeEnergyKcal = session.activeEnergyKcal ?? vitals.activeEnergyKcal
        try? context.save()
    }

    var body: some View {
        let track = session.trackPoints.map(\.coordinate)
        let planned = routes.first { $0.id == session.routeId }?.coords ?? []
        List {
            Section {
                if track.count < 2 && planned.isEmpty {
                    NoMapNote(source: session.source)
                } else {
                    RouteMap(route: snapped ?? planned, routeColor: RouteStyle.original, track: track,
                             moments: pins, onMoment: { id in moments.viewing = media.first { $0.id == id } })
                        .frame(height: 300)
                        .listRowInsets(EdgeInsets())
                    HStack(spacing: 16) {
                        if !(snapped ?? planned).isEmpty {
                            LegendChip(color: RouteStyle.original, title: snapped == nil ? "Saved route" : "Matched to paths")
                        }
                        if track.count >= 2 { LegendChip(color: RouteStyle.walked, title: "You walked") }
                    }
                }
                HStack {
                    Stat(title: "Distance", value: Format.distance(km: session.distanceKm))
                    Stat(title: "Time", value: Format.duration(session.end.timeIntervalSince(session.start)))
                    Stat(title: "Avg HR", value: session.avgHR.map { "\(Int($0))" } ?? "—")
                    Stat(title: "Calories", value: session.activeEnergyKcal.map { "\(Int($0.rounded()))" } ?? "—")
                }
                WalkWeatherRow(session: session)
            }
            SessionMusicSection(session: session)
            MomentsSection(session: session, media: media, thumbnails: thumbnails, moments: moments)
            RouteReviewSection(session: session, original: planned, track: track)
            saveAsRouteSection
            if session.routeId == nil, track.count >= 2, let valhalla = AppConfig.makeValhalla() {
                Section {
                    Button(snapping ? "Snapping…" : "Snap track to paths", systemImage: "point.topleft.down.to.point.bottomright.curvepath") {
                        snapping = true
                        Task {
                            do {
                                snapped = try await valhalla.snap(track: track, activity: session.activity).coords
                            } catch {
                                snapError = error.localizedDescription
                            }
                            snapping = false
                        }
                    }
                    .disabled(!network.isOnline || snapping || track.count < 2)
                } footer: {
                    Text(snapError ?? "Online only. Shows the recorded track matched to OpenStreetMap paths in grey.")
                }
            }
        }
        .navigationTitle(session.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                FavoriteButton(isFavorite: $session.isFavorite)
                Button("Share", systemImage: "square.and.arrow.up") { sharing = true }
            }
        }
        .sheet(isPresented: $sharing) { ShareWalkSheet(session: session) }
        .momentsPresentations(moments, session: session, media: media)
        .task(id: media.map(\.id)) {
            for item in media where thumbnails[item.id] == nil {
                if let image = await MediaStore.thumbnail(for: item) { thumbnails[item.id] = image }
            }
        }
        .task { await fillVitalsFromHealth() }
    }

    /// Any walk can become a route, unless it already is one or hasn't been checked against the
    /// saved routes yet (a walk recorded without a route, just finished).
    @ViewBuilder private var saveAsRouteSection: some View {
        let unchecked = session.source != .health && session.routeId == nil && session.routeReview == nil
        if session.routeReview != .created, !unchecked,
           Geo.length(of: session.trackPoints.map(\.coordinate)) >= RouteReviewer.minimumNewRouteM {
            Section {
                Button {
                    savingRoute = true
                    Task {
                        do {
                            _ = try await reviewer.saveAsRoute(session)
                            saveError = nil
                        } catch {
                            saveError = error.localizedDescription
                        }
                        savingRoute = false
                    }
                } label: {
                    HStack {
                        Label(savingRoute ? "Saving…" : "Save as route", systemImage: "plus.square.on.square")
                        if savingRoute { Spacer(); ProgressView() }
                    }
                }
                .disabled(savingRoute)
            } footer: {
                if let saveError {
                    Text(saveError).foregroundStyle(.red)
                } else {
                    Text("Makes a route from this walk, named “\(session.name ?? session.routeName.map { "\($0) (walked)" } ?? "after the date")”, matched to paths when online. Outside the routing server's area the recorded track is used as it is.")
                }
            }
        } else if session.routeReview == .created, let id = session.routeId {
            Section {
                Button {
                    services.routesPath = [id]
                    services.selectedTab = .routes
                } label: {
                    Label("Saved as a route: “\(session.routeName ?? "")”", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
            }
        }
    }
}

/// Shown on a walk that followed a saved route: whether it matched, and when it didn't,
/// the walked path (snapped to OSM paths) with a choice to update the route.
private struct RouteReviewSection: View {
    let session: SessionRecord
    let original: [Coordinate]
    let track: [Coordinate]
    @Environment(RouteReviewer.self) private var reviewer
    @Environment(NetworkMonitor.self) private var network
    @State private var confirmingUpdate = false

    var body: some View {
        if session.routeId != nil {
            switch session.routeReview {
            case .created, .awaitingSave:
                EmptyView()
            case .pending:
                if let proposal = session.routeProposal { pendingSection(proposal) }
            case .applied:
                Section { Label("Route updated from this walk", systemImage: "checkmark.circle").foregroundStyle(.green) }
            case .matched:
                Section { Label("You followed the saved route", systemImage: "checkmark.circle").foregroundStyle(.secondary) }
            case .dismissed:
                EmptyView()
            case nil:
                if !original.isEmpty,
                   RouteComparison.compare(track: track, planned: RouteGeometry(original)).differs {
                    Section {
                        Label(network.isOnline ? "Checking the path you walked…" : "You took a different path. iWalk will match it to the map and offer to update the route when you're online.",
                              systemImage: "arrow.triangle.branch")
                            .font(.subheadline)
                        if let error = reviewer.lastError { Text(error).font(.caption).foregroundStyle(.red) }
                    }
                }
            }
        }
    }

    private func pendingSection(_ proposal: RouteDTO) -> some View {
        Section {
            RouteMap(route: original, routeColor: RouteStyle.original, track: proposal.coords)
                .frame(height: 260)
                .listRowInsets(EdgeInsets())
            HStack(spacing: 16) {
                LegendChip(color: RouteStyle.original, title: "Saved route")
                LegendChip(color: RouteStyle.walked, title: "Path you walked")
            }
            HStack {
                Stat(title: "Saved route", value: Format.distance(km: Geo.length(of: original) / 1000))
                Stat(title: "Walked path", value: Format.distance(km: proposal.distanceKm))
                Stat(title: "Climb", value: proposal.elevGainM.map { "\(Int($0.rounded())) m" } ?? "—")
            }
            Button("Update “\(proposal.name)”", systemImage: "arrow.triangle.2.circlepath") { confirmingUpdate = true }
            Button("Save as new route", systemImage: "plus.square.on.square") { reviewer.decide(.saveAsNewRoute, for: session) }
            Button("Keep original route", systemImage: "xmark", role: .cancel) { reviewer.decide(.keepOriginal, for: session) }
        } header: {
            Text("You took a different path")
        } footer: {
            Text("The walked path is matched to OpenStreetMap paths. Updating replaces the saved route on your iPhone and Watch.")
        }
        .confirmationDialog("Replace “\(proposal.name)” with the path you walked?", isPresented: $confirmingUpdate, titleVisibility: .visible) {
            Button("Update route") { reviewer.decide(.updateRoute, for: session) }
            Button("Cancel", role: .cancel) {}
        }
    }
}
