import MapKit
import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

/// Full-screen live view for either a phone-recorded walk or a mirrored Watch workout.
struct LiveWorkoutView: View {
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @Environment(NetworkMonitor.self) private var network

    private var isOffRoute: Bool { mirror.isActive ? mirror.isOffRoute : tracking.isOffRoute }

    var body: some View {
        Group {
            if mirror.isActive {
                MirroredView()
            } else {
                PhoneTrackingView()
            }
        }
        // Going off the planned route warns; getting back on it confirms.
        .sensoryFeedback(trigger: isOffRoute) { _, offRoute in offRoute ? .warning : .success }
    }
}

private struct PhoneTrackingView: View {
    @Environment(TrackingSession.self) private var tracking
    @Environment(NetworkMonitor.self) private var network
    @State private var plainBackground = false
    @State private var confirmingStop = false
    @AppStorage(MapLook.storageKey) private var mapLook: MapLook = .standard

    private var showsMap: Bool { !plainBackground && network.isOnline }

    private var data: LiveData {
        LiveData(walkKey: tracking.startedAt, activity: tracking.activity,
                 title: tracking.route?.name ?? tracking.activity.title,
                 doneKm: tracking.distanceKm, remainingKm: tracking.remainingKm, route: tracking.route,
                 paceSecPerKm: tracking.currentPaceSecPerKm ?? tracking.averagePaceSecPerKm,
                 averagePaceSecPerKm: tracking.averagePaceSecPerKm, heartRate: tracking.heartRate,
                 track: tracking.track.points, gpsAccuracyM: tracking.lastAccuracyM) { date in
            date.timeIntervalSince(tracking.startedAt ?? date)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if !showsMap, !plainBackground,
                   let saved = OfflineMaps.shared.map(covering: (tracking.route?.coords ?? [])
                       + (tracking.currentLocation.map { [$0] } ?? [])) {
                    OfflineMapView(entry: saved.entry, image: saved.image, route: tracking.route?.coords ?? [],
                                   routeColor: RouteStyle.original,
                                   track: tracking.track.points.map(\.coordinate),
                                   current: tracking.currentLocation)
                } else if !showsMap {
                    RouteShapeView(planned: tracking.route?.coords ?? [],
                                   track: tracking.track.points.map(\.coordinate),
                                   current: tracking.currentLocation)
                        .background(.background.secondary)
                } else {
                    Map(initialPosition: .userLocation(followsHeading: false, fallback: .automatic)) {
                        LiveRouteContent(route: tracking.route, alongKm: data.alongKm,
                                         track: tracking.track.points.map(\.coordinate),
                                         color: tracking.activity.liveColor)
                        UserAnnotation()
                    }
                    .mapStyle(mapLook.style)
                }
                if tracking.isOffRoute {
                    Banner(text: "Off route. More than 30 m from the planned path.",
                           systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                }
            }
            .overlay(alignment: .bottomLeading) {
                LiveCaptureBar(location: tracking.currentLocation).padding().padding(.bottom, 24)
            }
            // Bottom corner, so it never covers the off-route banner at the top.
            .overlay(alignment: .bottomTrailing) {
                HStack {
                    if showsMap { MapLookMenu() }
                    Button(plainBackground ? "Show map" : "Show route only",
                           systemImage: plainBackground ? "map" : "point.topleft.down.to.point.bottomright.curvepath") {
                        plainBackground.toggle()
                    }
                    .labelStyle(.iconOnly)
                    .glassButtonStyle()
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                }
                .glassGroup()
                .padding()
                .padding(.bottom, 24)
            }

            VStack(spacing: 12) {
                NowPlayingBar()
                LiveDashboard(data: data)
                if let error = tracking.lastError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                // Finishing saves the walk, so it isn't styled as destructive; Discard in the dialog is.
                Button {
                    confirmingStop = true
                } label: {
                    Label(tracking.state == .saving ? "Saving…" : "Finish", systemImage: "flag.checkered")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(tracking.activity.liveColor)
                .controlSize(.large)
                .disabled(tracking.state != .running)
                // On the button, so where the dialog shows as a popover (wide screens) it points here.
                .confirmationDialog("Finish this workout?", isPresented: $confirmingStop) {
                    Button("Save") { Task { await tracking.stop() } }
                    Button("Discard", role: .destructive) { tracking.discard() }
                    Button("Keep going", role: .cancel) {}
                }
            }
            .padding(.horizontal)
            .padding(.top, 18)
            .padding(.bottom, 8)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                    .fill(.background)
                    .shadow(color: .black.opacity(0.25), radius: 12, y: -4)
                    .ignoresSafeArea(edges: [.bottom, .horizontal])
            }
            .padding(.top, -28)
        }
    }
}

private struct MirroredView: View {
    @Environment(MirroredWorkout.self) private var mirror
    @Environment(NetworkMonitor.self) private var network
    @AppStorage(MapLook.storageKey) private var mapLook: MapLook = .standard
    @Query private var routes: [RouteRecord]

    private var current: Coordinate? {
        guard let lat = mirror.latest?.latitude, let lon = mirror.latest?.longitude else { return nil }
        return Coordinate(latitude: lat, longitude: lon)
    }

    private var route: RouteDTO? {
        mirror.latest?.routeId.flatMap { id in routes.first { $0.id == id }?.dto }
    }

    private var data: LiveData {
        LiveData(walkKey: mirror.startedAt, activity: mirror.activity,
                 title: mirror.latest?.routeName ?? mirror.activity.title,
                 doneKm: mirror.distanceKm, remainingKm: mirror.latest?.remainingKm, route: route,
                 paceSecPerKm: mirror.paceSecPerKm, averagePaceSecPerKm: mirror.paceSecPerKm,
                 heartRate: mirror.heartRate) { _ in mirror.elapsed }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                if network.isOnline {
                    Map(initialPosition: .automatic) {
                        LiveRouteContent(route: route, alongKm: data.alongKm, track: [], color: mirror.activity.liveColor)
                        if let current {
                            Annotation("", coordinate: current.clCoordinate) { WalkerDot(color: mirror.activity.liveColor) }
                                .annotationTitles(.hidden)
                        }
                    }
                    .mapStyle(mapLook.style)
                } else if let route, let saved = OfflineMaps.shared.map(covering: route.coords + (current.map { [$0] } ?? [])) {
                    OfflineMapView(entry: saved.entry, image: saved.image, route: route.coords,
                                   routeColor: RouteStyle.original, current: current)
                } else {
                    RouteShapeView(planned: route?.coords ?? [], current: current)
                        .background(.background.secondary)
                }
                VStack(spacing: 8) {
                    Label(mirror.isConnected ? "Recording on Apple Watch" : "Watch out of range. Still recording on the Watch.",
                          systemImage: "applewatch")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(mirror.isConnected ? Color.primary : Color.orange)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .floatingGlass(in: Capsule(), interactive: false)
                    if mirror.latest?.offRoute == true {
                        Banner(text: "Off route", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                }
                .padding(.top, 8)
            }
            .overlay(alignment: .bottomLeading) {
                LiveCaptureBar(location: current).padding().padding(.bottom, 24)
            }

            VStack(spacing: 10) {
                NowPlayingBar()
                LiveDashboard(data: data)
                MirrorControls()
            }
            .padding(.horizontal)
            .padding(.top, 18)
            .padding(.bottom, 8)
            .background {
                UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28)
                    .fill(.background)
                    .shadow(color: .black.opacity(0.25), radius: 12, y: -4)
                    .ignoresSafeArea(edges: [.bottom, .horizontal])
            }
            .padding(.top, -28)
        }
    }
}

/// Pause, resume and end a Watch workout from the iPhone. Out of range, the live view can be
/// closed instead; the walk syncs here once the Watch ends it.
private struct MirrorControls: View {
    @Environment(MirroredWorkout.self) private var mirror
    @State private var message: String?
    @State private var confirmingEnd = false
    @State private var sending = false

    var body: some View {
        VStack(spacing: 6) {
            if mirror.isConnected {
                HStack(spacing: 10) {
                    Button {
                        send(mirror.isPaused ? .resume : .pause)
                    } label: {
                        Label(mirror.isPaused ? "Resume" : "Pause", systemImage: mirror.isPaused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .tint(mirror.isPaused ? .green : .yellow)
                    Button(role: .destructive) {
                        confirmingEnd = true
                    } label: {
                        Label("End", systemImage: "xmark")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .confirmationDialog("End the workout on your Watch?", isPresented: $confirmingEnd, titleVisibility: .visible) {
                        Button("End Workout", role: .destructive) { send(.end) }
                    }
                }
                .controlSize(.large)
                .disabled(sending)
            } else {
                Button("Close Live View", systemImage: "xmark.circle") { mirror.closeLiveView() }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                Text("The Watch keeps recording. The walk shows up here when it ends.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.orange)
            }
        }
        .sensoryFeedback(.selection, trigger: mirror.isPaused)
    }

    private func send(_ command: MirrorCommand) {
        sending = true
        Task {
            message = await mirror.send(command)
            sending = false
        }
    }
}
