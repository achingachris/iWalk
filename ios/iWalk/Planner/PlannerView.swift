import MapKit
import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

struct PlannerView: View {
    @Environment(PlannerModel.self) private var model
    @Environment(NetworkMonitor.self) private var network
    @Environment(PhoneSync.self) private var sync
    @Environment(\.modelContext) private var context

    @State private var camera: MapCameraPosition = .region(
        MKCoordinateRegion(center: AppConfig.mombasa.clCoordinate,
                           span: MKCoordinateSpan(latitudeDelta: 0.06, longitudeDelta: 0.06)))
    @State private var showingSave = false
    @State private var routeName = ""
    @State private var saveError: String?
    @State private var locationManager = CLLocationManager()
    @Query(sort: \RouteRecord.updatedAt, order: .reverse) private var savedRoutes: [RouteRecord]
    @AppStorage("showSavedRoutes") private var showSaved = true
    @AppStorage(MapLook.storageKey) private var mapLook: MapLook = .standard
    @State private var selectedRouteID: UUID?
    @State private var heading: Double = 0
    /// The planner panel, or (minimized) a small pill beside the tab button.
    @State private var panelExpanded = false
    /// Measured (with its 8 pt bottom margin); starts at the pill's minimum so the map doesn't
    /// shift once it's measured.
    @State private var pillHeight: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct SavedLine {
        let record: RouteRecord
        let coords: [Coordinate]
        let color: Color
    }

    /// Saved routes other than the one being edited, decoded once per render.
    private var visibleSaved: [SavedLine] {
        guard showSaved else { return [] }
        // Colours come from all saved routes, so each keeps the same colour as in the Routes tab.
        let colors = RouteColors.assign(savedRoutes)
        return savedRoutes
            .filter { $0.id != model.editingRoute?.id }
            .map { SavedLine(record: $0, coords: $0.coords, color: RouteStyle.color(colors[$0.id] ?? 0)) }
    }

    /// Placing points or editing a route takes over the map, so no saved route is selected then.
    private var isPlanning: Bool { !model.waypoints.isEmpty || model.editingRoute != nil }

    var body: some View {
        @Bindable var model = model
        let saved = visibleSaved
        let selected = isPlanning ? nil : saved.first { $0.record.id == selectedRouteID }
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                // Saved routes: solid lines with a white casing, each in its own colour (routes that
                // overlap never share one). When one is selected the others fade back and it's drawn
                // on top, with its ends and direction.
                ForEach(saved, id: \.record.id) { line in
                    if line.record.id != selected?.record.id {
                        RouteMapContent(coords: line.coords, color: line.color,
                                        emphasis: selected == nil ? .normal : .dimmed, showsEnds: false)
                    }
                }
                if let selected {
                    RouteMapContent(
                        coords: selected.coords, color: selected.color, emphasis: .selected,
                        directionMarks: RouteGeometry(selected.coords).directionMarks(
                            everyM: RouteStyle.chevronSpacingM(forLengthM: selected.record.distanceKm * 1000)),
                        mapHeading: heading)
                }
                ForEach(saved, id: \.record.id) { line in
                    if line.record.id != selected?.record.id, let start = line.coords.first {
                        Annotation("", coordinate: start.clCoordinate, anchor: .center) {
                            Button {
                                select(line)
                            } label: {
                                SavedRoutePin(activity: line.record.activity, color: line.color)
                                    .opacity(selected == nil ? 1 : 0.5)
                            }
                            .accessibilityLabel("Saved route \(line.record.name)")
                        }
                    }
                }
                if let planned = model.planned {
                    RouteLine(coords: planned.coords.map(\.clCoordinate), color: model.activity.liveColor)
                }
                ForEach(Array(model.waypoints.enumerated()), id: \.offset) { index, point in
                    Annotation("", coordinate: point.clCoordinate) {
                        WaypointHandle(index: index, isStart: index == 0, color: model.activity.liveColor)
                            .highPriorityGesture(
                                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                                    .onEnded { value in
                                        if let c = proxy.convert(value.location, from: .global) {
                                            model.move(at: index, to: Coordinate(c))
                                        }
                                    }
                            )
                            .contextMenu {
                                Button("Delete point", systemImage: "trash", role: .destructive) {
                                    model.remove(at: index)
                                }
                            }
                    }
                }
            }
            .mapStyle(mapLook.style)
            // Room below for the minimized pill, so MapKit keeps the Maps logo and Legal link
            // (which must stay visible) above it. Constant while the panel opens and closes:
            // changing the map's safe area makes MapKit slide and redraw the map (a white flash).
            .safeAreaPadding(.bottom, pillHeight + 12)
            .mapControls {
                MapUserLocationButton()
                MapPitchToggle()
                MapCompass()
                MapScaleView()
            }
            .onMapCameraChange { context in
                heading = context.camera.heading
            }
            .onTapGesture(coordinateSpace: .global) { point in
                // The first tap away from a selected route closes it; after that, taps add points.
                if selected != nil {
                    withAnimation(motion) { selectedRouteID = nil }
                } else if let c = proxy.convert(point, from: .global) {
                    model.add(Coordinate(c))
                }
            }
        }
        // Above the pill; with the panel open, in the top leading corner instead, since above the
        // panel it can run into MapKit's controls where the screen is short for the panel (iPhone Duo closed).
        .overlay(alignment: selected == nil && panelExpanded ? .topLeading : .bottomTrailing) {
            MapLookMenu()
                .padding()
                .padding(.bottom, selected == nil && !panelExpanded ? pillHeight : 0)
        }
        .safeAreaInset(edge: .top) {
            if !network.isOnline {
                Banner(text: "Planning needs internet. Saved routes still work.", systemImage: "wifi.slash")
            } else if let error = model.error {
                Banner(text: error, systemImage: "exclamationmark.triangle")
            } else if model.planned?.source == .apple {
                Banner(text: "Using Apple walking directions (no trails or elevation).", systemImage: "info.circle")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let selected {
                SavedRouteCard(route: selected.record, shape: RouteShapeKind.classify(selected.coords),
                               color: selected.color) {
                    withAnimation(motion) { selectedRouteID = nil }
                }
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        // The panel floats over the map rather than sitting in its safe area: changing the map's
        // safe area made MapKit slide the map up and redraw it (a white flash) on every open and close.
        .overlay(alignment: .bottom) {
            if selected == nil && panelExpanded {
                PlannerPanel(showingSave: $showingSave, routeName: $routeName, onCollapse: collapsePanel)
                    // At most 70% of the screen, so some map stays visible; taller content scrolls.
                    .containerRelativeFrame(.vertical, alignment: .bottom) { length, _ in length * 0.7 }
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        // Minimized: a pill just above the tab bar, so the map gets most of the screen.
        .overlay(alignment: .bottom) {
            if selected == nil && !panelExpanded {
                PlannerPill(showingSave: $showingSave, routeName: $routeName) {
                    withAnimation(motion) { panelExpanded = true }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { pillHeight = $0 }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.9, anchor: .bottom).combined(with: .opacity))
            }
        }
        .onAppear {
            if !model.waypoints.isEmpty || model.editingRoute != nil { panelExpanded = true }
        }
        .onChange(of: model.editingRoute?.id) { _, id in
            if id != nil { withAnimation(motion) { panelExpanded = true } }
        }
        .onAppear {
            if locationManager.authorizationStatus == .notDetermined {
                locationManager.requestWhenInUseAuthorization()
            }
        }
        .alert(model.editingRoute == nil ? "Save route" : "Update route", isPresented: $showingSave) {
            TextField("Name", text: $routeName)
            Button("Save") {
                do {
                    try model.save(name: routeName, context: context, sync: sync)
                } catch {
                    saveError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Could not save",
               isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } }),
               presenting: saveError) { _ in
            Button("OK") {}
        } message: { error in
            Text(error)
        }
    }

    /// No sliding or springing when Reduce Motion is on.
    private var motion: Animation? { reduceMotion ? nil : .snappy }

    private func collapsePanel() {
        withAnimation(motion) { panelExpanded = false }
    }

    /// Selects a saved route and frames it above the route card.
    private func select(_ line: SavedLine) {
        guard !isPlanning else { return }
        withAnimation(motion) {
            selectedRouteID = line.record.id
            if let rect = RouteStyle.fittedRect(line.coords, padding: 0.35) {
                camera = .rect(rect)
            }
        }
    }
}

/// The tappable marker at the start of each saved route on the Plan map.
private struct SavedRoutePin: View {
    let activity: ActivityKind
    let color: Color

    var body: some View {
        Image(systemName: activity.systemImage)
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(color))
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .contentShape(Circle().inset(by: -8))
    }
}

/// Shown in place of the planner panel while a saved route is selected on the map.
private struct SavedRouteCard: View {
    let route: RouteRecord
    let shape: RouteShapeKind
    let color: Color
    let onClose: () -> Void

    @Environment(AppServices.self) private var services
    @Environment(PlannerModel.self) private var model
    @Environment(PhoneSync.self) private var sync
    @Environment(TrackingSession.self) private var tracking
    @Environment(MirroredWorkout.self) private var mirror
    @State private var message: String?
    @State private var startingOnWatch = false
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 40

    private var busy: Bool { tracking.state != .idle || mirror.isActive || startingOnWatch }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: route.activity.systemImage)
                    .font(.title3)
                    .foregroundStyle(.white)
                    .frame(width: iconSize, height: iconSize)
                    .background(Circle().fill(color))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(route.name).font(.headline).lineLimit(2)
                    RouteShapeBadge(kind: shape, color: color)
                }
                Spacer()
                Button("Close", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .tint(.secondary)
            }

            HStack {
                Stat(title: "Distance", value: Format.distance(km: route.distanceKm))
                Stat(title: "Time", value: Format.minutes(route.durationMin))
                Stat(title: "Climb", value: route.elevGainM.map { "\(Int($0.rounded())) m" } ?? "—")
            }

            if let message {
                Text(message).font(.footnote).foregroundStyle(.orange)
            }

            // Side by side when they fit, stacked at large text sizes.
            ViewThatFits(in: .horizontal) {
                HStack { actions }
                VStack(alignment: .leading) { actions }
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .labelStyle(.titleAndIcon)
            .tint(color)
            .disabled(busy)
        }
        .padding()
        .floatingGlass(in: RoundedRectangle(cornerRadius: 20), interactive: false)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var actions: some View {
        startButton
            .buttonStyle(.borderedProminent)
        Button("Details", systemImage: "info.circle") {
            services.routesPath = [route.id]
            services.selectedTab = .routes
        }
        Button("Edit", systemImage: "pencil") {
            model.load(route.dto, playlist: route.playlist)
            onClose()
        }
    }

    @ViewBuilder private var startButton: some View {
        if sync.canStartOnWatch {
            Menu {
                Button("On Apple Watch", systemImage: "applewatch") {
                    message = nil
                    startingOnWatch = true
                    Task {
                        message = await services.startOnWatch(activity: route.activity, route: route.dto)
                        startingOnWatch = false
                    }
                }
                Button("On iPhone", systemImage: "iphone") {
                    tracking.start(route: route.dto, activity: route.activity)
                }
            } label: {
                Label("Start", systemImage: "play.fill")
            }
        } else {
            Button("Start", systemImage: "play.fill") {
                tracking.start(route: route.dto, activity: route.activity)
            }
        }
    }
}

private struct WaypointHandle: View {
    let index: Int
    let isStart: Bool
    let color: Color

    var body: some View {
        Text("\(index + 1)")
            .font(.caption.bold())
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(Circle().fill(isStart ? Color.green : color))
            .overlay(Circle().stroke(.white, lineWidth: 2))
            .shadow(radius: 2)
            .contentShape(Circle().inset(by: -8))
            .accessibilityLabel("Waypoint \(index + 1)")
    }
}

private struct PlannerPanel: View {
    @Environment(PlannerModel.self) private var model
    @Environment(PhoneSync.self) private var sync
    @Environment(\.modelContext) private var context
    @Binding var showingSave: Bool
    @Binding var routeName: String
    let onCollapse: () -> Void
    @AppStorage("showSavedRoutes") private var showSaved = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 42
    @ScaledMetric(relativeTo: .caption) private var chartHeight: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var typeSize

    private var color: Color { model.activity.liveColor }
    private var hasPoints: Bool { !model.waypoints.isEmpty }

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }.scrollBounceBehavior(.basedOnSize)
        }
        .floatingGlass(in: RoundedRectangle(cornerRadius: 26), interactive: false)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .animation(reduceMotion ? nil : .snappy, value: model.planned == nil)
        .animation(reduceMotion ? nil : .snappy, value: hasPoints)
        // Swipe down to minimize. Off at accessibility text sizes, where the panel may scroll
        // instead; the chevron button still minimizes it.
        .simultaneousGesture(collapseDrag, including: typeSize.isAccessibilitySize ? .subviews : .all)
    }

    private var collapseDrag: some Gesture {
        DragGesture(minimumDistance: 20).onEnded { value in
            // Down, and mostly down, so scrubbing the elevation chart doesn't minimize it.
            if value.translation.height > 50, value.translation.height > abs(value.translation.width) * 2 {
                onCollapse()
            }
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            activityPicker
            options

            if let planned = model.planned {
                PlanStats(planned: planned, color: color)
                if let elevation = planned.elevation, let interval = planned.elevationIntervalM {
                    ElevationChart(elevation: elevation, intervalM: interval, color: color, compact: true)
                        .frame(height: chartHeight)
                }
                AdaptiveStack(spacing: 10) {
                    if let start = planned.coords.first {
                        let name = model.editingRoute?.name ?? model.suggestedName
                        ForecastButton(target: ForecastTarget(
                            name: name, activity: model.activity,
                            start: start, distanceKm: planned.distanceKm, durationMin: planned.durationMin,
                            routeId: model.editingRoute?.id,
                            // A new route is saved when it's scheduled, so it can show in Planned.
                            saveRoute: model.editingRoute == nil ? { [model, context, sync] in
                                (try? model.save(name: name, context: context, sync: sync))?.id
                            } : nil,
                            playlist: model.playlist), compact: true)
                            .tint(color)
                    }
                    saveButton
                }
            } else if !hasPoints {
                hint
                // Or skip planning: record the path and decide afterwards whether it's a route.
                if model.editingRoute == nil {
                    QuickStartButton(activity: model.activity)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
    }

    // MARK: Header: what you're planning, and how far along

    private var header: some View {
        VStack(spacing: 6) {
            AdaptiveStack(spacing: 12) {
                // Decorative; at accessibility text sizes the room goes to the text.
                if !typeSize.isAccessibilitySize {
                    Image(systemName: model.activity.systemImage)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: iconSize, height: iconSize)
                        .background(color, in: Circle())
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(2)
                    HStack(spacing: 6) {
                        if model.isPlanning { ProgressView().controlSize(.mini) }
                        Text(subtitle).lineLimit(2)
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    if hasPoints {
                        CircleIconButton(systemImage: "arrow.uturn.backward", label: "Undo last point") {
                            model.undo()
                        }
                        CircleIconButton(systemImage: "trash", label: "Clear route", tint: .red) {
                            model.clear()
                        }
                    } else if model.editingRoute != nil {
                        CircleIconButton(systemImage: "xmark", label: "Stop editing") { model.clear() }
                    }
                    // Swiping the panel down does the same.
                    CircleIconButton(systemImage: "chevron.down", label: "Minimize planner", action: onCollapse)
                }
            }
        }
    }

    private var title: String {
        if let editing = model.editingRoute { return "Editing \(editing.name)" }
        return "Plan a \(model.activity.title.lowercased())"
    }

    private var subtitle: String {
        if model.isPlanning { return "Finding the best path…" }
        switch model.waypoints.count {
        case 0: return "Tap the map to set your start"
        case 1: return "Now tap the next point"
        default:
            let points = "\(model.waypoints.count) points"
            return model.isLoop ? "\(points) · back to the start" : points
        }
    }

    // MARK: Activity and options

    private var activityPicker: some View {
        @Bindable var model = model
        return Picker("Activity", selection: $model.activity) {
            ForEach(ActivityKind.allCases) { kind in
                Text(kind.title).tag(kind)
            }
        }
        .adaptiveSegmentedPicker()
        .sensoryFeedback(.selection, trigger: model.activity)
    }

    private var options: some View {
        @Bindable var model = model
        return AdaptiveStack(spacing: 8) {
            Toggle(isOn: $model.isLoop) {
                Label("Loop", systemImage: "arrow.triangle.2.circlepath")
            }
            .accessibilityHint("Ends the route where it started")
            Toggle(isOn: $showSaved) {
                Label("My routes", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
            .accessibilityLabel("Show saved routes")
            PlaylistButton(playlist: $model.playlist)
        }
        .toggleStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.large)
        .tint(color)
        .sensoryFeedback(.selection, trigger: model.isLoop)
        .sensoryFeedback(.selection, trigger: showSaved)
    }

    // MARK: Empty state and saving

    private var hint: some View {
        AdaptiveStack(spacing: 12) {
            Image(systemName: "hand.tap.fill")
                .font(.title3)
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text("Drop points along the way you want to go. iWalk finds paths between them; drag a point to move it, or long-press it to delete.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(.secondary.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
        )
    }

    private var saveButton: some View {
        Button {
            routeName = model.suggestedName
            showingSave = true
        } label: {
            Label(model.editingRoute == nil ? "Save route" : "Update route",
                  systemImage: model.editingRoute == nil ? "square.and.arrow.down.fill" : "checkmark")
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .tint(color)
        .disabled(!model.canSave)
    }
}

/// Distance, time and climb of the planned route, as three tinted tiles.
private struct PlanStats: View {
    let planned: PlannedRoute
    let color: Color

    var body: some View {
        AdaptiveStack(spacing: 8) {
            tile("Distance", Format.distance(km: planned.distanceKm), "ruler")
            tile("Time", Format.minutes(planned.durationMin), "clock")
            tile("Climb", planned.elevGainM.map { "\(Int($0.rounded())) m" } ?? "—", "arrow.up.right")
        }
    }

    private func tile(_ title: String, _ value: String, _ icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption.weight(.medium))
                .foregroundStyle(color)
                .labelStyle(.titleAndIcon)
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

/// A small round icon button for the panel header.
private struct CircleIconButton: View {
    let systemImage: String
    let label: String
    var tint: Color = .primary
    let action: () -> Void

    var body: some View {
        Button(label, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .controlSize(.large)
            .tint(tint)
    }
}

/// The minimized planner: what's planned so far, a Save button once there's a route, and a tap
/// to open the full panel.
private struct PlannerPill: View {
    @Environment(PlannerModel.self) private var model
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 40
    @Binding var showingSave: Bool
    @Binding var routeName: String
    let onExpand: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onExpand) {
                HStack(spacing: 10) {
                    Image(systemName: model.activity.systemImage)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: iconSize, height: iconSize)
                        .background(model.activity.liveColor, in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(.subheadline.weight(.semibold))
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                    if model.isPlanning {
                        ProgressView().controlSize(.small)
                    } else if !model.canSave {
                        Image(systemName: "chevron.up")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show planner. \(title). \(subtitle)")

            if model.canSave {
                Button(model.editingRoute == nil ? "Save route" : "Update route",
                       systemImage: "square.and.arrow.down") {
                    routeName = model.suggestedName
                    showingSave = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .tint(model.activity.liveColor)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, model.canSave ? 8 : 16)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .floatingGlass(in: Capsule())
    }

    private var title: String {
        if let planned = model.planned {
            return "\(Format.distance(km: planned.distanceKm)) · \(Format.minutes(planned.durationMin))"
        }
        if model.isPlanning { return "Planning…" }
        return "Plan a \(model.activity.title.lowercased())"
    }

    private var subtitle: String {
        if model.waypoints.isEmpty { return "Tap the map to add points" }
        let points = model.waypoints.count == 1 ? "1 point" : "\(model.waypoints.count) points"
        return model.isLoop ? "\(points) · Loop" : points
    }
}

struct Stat: View {
    let title: String
    let value: String

    var body: some View {
        VStack(spacing: 2) {
            Text(value).font(.headline.monospacedDigit())
                .minimumScaleFactor(0.8)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct Banner: View {
    let text: String
    let systemImage: String

    var body: some View {
        Label(text, systemImage: systemImage)
            .font(.footnote)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .floatingGlass(in: Capsule(), interactive: false)
            .padding(.top, 4)
    }
}
