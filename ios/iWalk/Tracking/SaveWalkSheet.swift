import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

/// Asked after a walk, hike or run started without a route (on the iPhone or the Watch): save the
/// path you took as a route, so you can follow it again, or not. Either way the walk stays in
/// History, which still offers Save as route later.
struct SaveWalkSheet: View {
    let session: SessionRecord

    @Environment(RouteReviewer.self) private var reviewer
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var saving = false
    @State private var error: String?
    @FocusState private var nameFocused: Bool

    private var track: [Coordinate] { session.trackPoints.map(\.coordinate) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    RouteMap(route: track, routeColor: session.activity.liveColor)
                        .frame(height: 240)
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Map of the path you took")
                }
                Section {
                    LabeledContent("Distance", value: Format.distance(km: session.distanceKm))
                    LabeledContent("Time", value: Format.duration(session.end.timeIntervalSince(session.start)))
                }
                Section {
                    TextField("Route name", text: $name)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(save)
                } header: {
                    Text("Name")
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(.red)
                    } else {
                        Text(network.isOnline
                             ? "iWalk matches your path to the map, with elevation, and adds it to Routes and your Watch."
                             : "You're offline, so iWalk saves the track you recorded as it is.")
                    }
                }
            }
            .navigationTitle("Save as a route?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Not now") {
                        reviewer.declineSave(session)
                        dismiss()
                    }
                    .disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save", action: save)
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .interactiveDismissDisabled(saving)
            .sensoryFeedback(.success, trigger: session.routeReview == .created)
        }
        .task {
            if name.isEmpty { name = await reviewer.suggestedRouteName(for: session) }
        }
    }

    private func save() {
        guard !saving else { return }
        nameFocused = false
        saving = true
        error = nil
        Task {
            do {
                _ = try await reviewer.saveAsRoute(session, name: name)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
            saving = false
        }
    }
}
