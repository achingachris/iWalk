import SwiftData
import SwiftUI

struct SettingsView: View {
    @Environment(HealthImporter.self) private var importer
    @Environment(NetworkMonitor.self) private var network
    @AppStorage("healthSyncRange") private var range: HealthImporter.Range = .days30
    @AppStorage(Appearance.storageKey) private var appearance: Appearance = .system
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                    }
                    .adaptiveSegmentedPicker()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }

                Section {
                    Picker("Import from", selection: $range) {
                        ForEach(HealthImporter.Range.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .disabled(importer.isSyncing)

                    Button {
                        Task { await importer.sync(range: range) }
                    } label: {
                        Label(importer.isSyncing ? "Syncing…" : "Sync from Health", systemImage: "heart.text.square")
                    }
                    .disabled(importer.isSyncing)

                    status

                    LabeledContent("Last synced",
                                   value: importer.lastSync?.formatted(.relative(presentation: .named)) ?? "Never")
                } header: {
                    Text("Apple Health")
                } footer: {
                    Text("Imports walks, hikes and runs from Apple Watch, the iPhone, Fitness or other apps. Ones without a GPS route come in without a map. Workouts already in iWalk are skipped. An imported walk that follows a saved route is linked to it; to save any other as a route, open it in History and tap Save as route.")
                }

                OfflineMapsSection()

                SpotifySettingsSection()

                Section("Apple Watch") {
                    NavigationLink {
                        SyncDebugView()
                    } label: {
                        Label("Watch sync", systemImage: "applewatch.radiowaves.left.and.right")
                    }
                }

                Section("Health access") {
                    Text("If nothing imports, open the Health app, tap your profile, then Apps, then iWalk, and allow Workouts and Workout Routes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch importer.state {
        case .idle:
            EmptyView()
        case .syncing(let done, let total):
            if total > 0 {
                ProgressView(value: Double(done), total: Double(total)) {
                    Text("Checking \(done) of \(total) workouts")
                        .font(.footnote)
                }
            } else {
                Label("Reading workouts from Health…", systemImage: "hourglass")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case .finished(let summary):
            VStack(alignment: .leading, spacing: 4) {
                Label(summary.imported == 0
                      ? "No new workouts to import."
                      : "Imported \(summary.imported) \(summary.imported == 1 ? "workout" : "workouts") into History.",
                      systemImage: "checkmark.circle")
                    .foregroundStyle(summary.imported == 0 ? Color.secondary : Color.green)
                if summary.alreadyHere > 0 {
                    Text("\(summary.alreadyHere) already in iWalk.")
                }
                if summary.noRoute > 0 {
                    Text("\(summary.noRoute) of them had no GPS route, so they have no map.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}

/// Turn offline maps on, download now, see the space used, delete.
private struct OfflineMapsSection: View {
    @Environment(NetworkMonitor.self) private var network
    @Environment(\.modelContext) private var context
    @AppStorage(OfflineMaps.enabledKey) private var enabled = false
    @AppStorage(MapLook.storageKey) private var look: MapLook = .standard
    @State private var confirmingDelete = false
    private var maps: OfflineMaps { .shared }

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Label("Save maps for offline use", systemImage: "arrow.down.circle")
            }
            if enabled || maps.count > 0 {
                switch maps.state {
                case .downloading(let done, let total):
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Saving maps… \(done) of \(total)")
                        ProgressView(value: Double(done), total: Double(max(total, 1)))
                    }
                case .stopped(let message):
                    Text(message).font(.footnote).foregroundStyle(.red)
                case .idle:
                    EmptyView()
                }
                Button {
                    Task { await maps.downloadMissing(in: context, look: look) }
                } label: {
                    Label("Download now", systemImage: "icloud.and.arrow.down")
                }
                .disabled(!network.isOnline || isDownloading)
                LabeledContent("Saved", value: maps.count == 0 ? "None"
                               : "\(maps.count) maps · \(maps.bytes.formatted(.byteCount(style: .file)))")
                if maps.count > 0 {
                    Button("Delete saved maps", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                        .disabled(isDownloading)
                }
            }
        } header: {
            Text("Offline maps")
        } footer: {
            Text(footer)
        }
        .confirmationDialog("Delete \(maps.count) saved maps?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { maps.deleteAll() }
        } message: {
            Text("Routes and walks show a plain outline offline until the maps are saved again.")
        }
    }

    private var isDownloading: Bool {
        if case .downloading = maps.state { true } else { false }
    }

    private var footer: String {
        var text = "Apple Maps can't be downloaded inside other apps, so iWalk saves a map image around each route and walk, in your current map style. Offline, routes, walks and live walks use it."
        if enabled && network.isConstrained { text += " Low Data Mode is on, so new maps wait until you tap Download now." }
        else if enabled { text += " New routes and walks are saved automatically on Wi-Fi or mobile data." }
        return text
    }
}
