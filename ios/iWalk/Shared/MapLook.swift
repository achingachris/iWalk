import MapKit
import SwiftUI

/// The map styles the user can pick. One choice, saved in AppStorage, applies to every map in the app.
enum MapLook: String, CaseIterable, Identifiable {
    case standard, muted, satellite, hybrid

    static let storageKey = "mapLook"

    var id: Self { self }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .muted: "Muted"
        case .satellite: "Satellite"
        case .hybrid: "Hybrid"
        }
    }

    var systemImage: String {
        switch self {
        case .standard: "map"
        case .muted: "map.circle"
        case .satellite: "globe.europe.africa.fill"
        case .hybrid: "square.2.layers.3d"
        }
    }

    /// Standard styles use realistic elevation (3D terrain when tilted, which helps on hikes).
    /// Satellite and hybrid stay flat: with realistic elevation MapKit drapes route lines over the
    /// terrain, drawing them several times too thick and hiding the start and direction markers.
    var style: MapStyle {
        switch self {
        case .standard: .standard(elevation: .realistic)
        case .muted: .standard(elevation: .realistic, emphasis: .muted)
        case .satellite: .imagery(elevation: .flat)
        case .hybrid: .hybrid(elevation: .flat)
        }
    }

    /// The same look for `MKMapSnapshotter` (route thumbnails).
    var snapshotConfiguration: MKMapConfiguration {
        switch self {
        case .standard: MKStandardMapConfiguration()
        case .muted: MKStandardMapConfiguration(emphasisStyle: .muted)
        case .satellite: MKImageryMapConfiguration()
        case .hybrid: MKHybridMapConfiguration()
        }
    }
}

/// A floating button that opens a menu of map styles.
struct MapLookMenu: View {
    @AppStorage(MapLook.storageKey) private var look: MapLook = .standard

    var body: some View {
        Menu {
            Picker("Map style", selection: $look) {
                ForEach(MapLook.allCases) { option in
                    Label(option.title, systemImage: option.systemImage).tag(option)
                }
            }
        } label: {
            Label("Map style", systemImage: "square.3.layers.3d")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.button)
        .glassButtonStyle()
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .accessibilityValue(look.title)
    }
}
