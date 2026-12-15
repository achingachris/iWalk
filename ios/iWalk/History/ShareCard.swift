import SwiftData
import SwiftUI
import iWalkCore
import iWalkStore

extension SessionRecord {
    /// Climb from the recorded GPS altitudes, nil when the walk has none.
    var climbM: Double? {
        let altitudes = trackPoints.compactMap(\.altitude)
        guard altitudes.count >= 5 else { return nil }
        return ElevationMath.gain(altitudes, window: 7, threshold: 4)
    }

    /// Average pace in seconds per km.
    var paceSecondsPerKm: Double? {
        guard distanceKm >= 0.05 else { return nil }
        return end.timeIntervalSince(start) / distanceKm
    }
}

/// Share a walk as a picture for Instagram, WhatsApp, X and the rest (through the share sheet),
/// or as a GPX file.
struct ShareWalkSheet: View {
    let session: SessionRecord

    enum CardFormat: String, CaseIterable, Identifiable {
        case post, story
        var id: Self { self }
        var title: String { self == .post ? "Post" : "Story" }
        /// Card size in points; rendered at 3× (1080 px wide).
        var size: CGSize { self == .post ? CGSize(width: 360, height: 450) : CGSize(width: 360, height: 640) }
        var mapHeight: CGFloat { self == .post ? 290 : 420 }
    }

    @Environment(\.dismiss) private var dismiss
    @Query private var media: [WalkMedia]
    @State private var format: CardFormat = .post
    @State private var mapImages: [CardFormat: UIImage] = [:]
    @State private var photo: UIImage?
    @State private var photos: [UIImage] = []
    @State private var rendered: UIImage?
    @State private var gpxURL: URL?
    @ScaledMetric private var choiceSize: CGFloat = 64

    init(session: SessionRecord) {
        self.session = session
        let id = session.id
        _media = Query(filter: #Predicate<WalkMedia> { $0.sessionId == id && $0.kindRaw == "photo" },
                       sort: \.capturedAt)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    Picker("Format", selection: $format) {
                        ForEach(CardFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .adaptiveSegmentedPicker()

                    card
                        .frame(width: format.size.width, height: format.size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 18))
                        .shadow(color: .black.opacity(0.2), radius: 12, y: 6)
                        .scaleEffect(format == .story ? 0.82 : 0.95)
                        .frame(height: format.size.height * (format == .story ? 0.82 : 0.95))

                    if !photos.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Background").font(.subheadline.bold())
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    backgroundChoice(nil)
                                    ForEach(photos.indices, id: \.self) { backgroundChoice(photos[$0]) }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding()
            }
            .navigationTitle("Share walk")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let gpxURL {
                        ShareLink(item: gpxURL) { Label("GPX file", systemImage: "doc") }
                    }
                    Spacer()
                    if let rendered {
                        ShareLink(item: Image(uiImage: rendered),
                                  preview: SharePreview(session.title, image: Image(uiImage: rendered))) {
                            Label("Share picture", systemImage: "square.and.arrow.up")
                                .font(.headline)
                        }
                        .buttonStyle(.borderedProminent)
                    } else {
                        ProgressView()
                    }
                }
            }
            .task(id: format) { await loadMap() }
            .task(id: RenderKey(format: format, hasMap: mapImages[format] != nil, photo: photo.map(ObjectIdentifier.init))) {
                render()
            }
            .task {
                photos = media.compactMap { m in m.fileName.flatMap { MediaStore.image(named: $0) } }
                gpxURL = writeGPX()
            }
        }
    }

    private struct RenderKey: Equatable {
        let format: CardFormat
        let hasMap: Bool
        let photo: ObjectIdentifier?
    }

    private func backgroundChoice(_ image: UIImage?) -> some View {
        Button { photo = image } label: {
            ZStack {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Rectangle().fill(.background.secondary)
                    Image(systemName: "map").foregroundStyle(.secondary)
                }
            }
            .frame(width: choiceSize, height: choiceSize)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(photo === image ? Color.accentColor : .clear, lineWidth: 3)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(image == nil ? "Map background" : "Photo background")
        .accessibilityAddTraits(photo === image ? .isSelected : [])
    }

    private var card: some View {
        ShareCardView(session: session, format: format, map: mapImages[format], photo: photo)
    }

    private func loadMap() async {
        guard mapImages[format] == nil else { return }
        let coords = Geo.thin(session.trackPoints.map(\.coordinate), minSpacingM: 5)
        let size = CGSize(width: format.size.width, height: format.mapHeight)
        mapImages[format] = await RouteSnapshotCache.render(coords, size: size, scale: 3, look: .muted, dark: true,
                                                            color: UIColor(RouteStyle.walked), padding: 0.25,
                                                            lineScale: 1.2, hidesPlaces: true)
    }

    private func render() {
        let renderer = ImageRenderer(content: card.frame(width: format.size.width, height: format.size.height))
        renderer.scale = 3
        rendered = renderer.uiImage
    }

    private func writeGPX() -> URL? {
        let safe = session.title.replacingOccurrences(of: "/", with: "-")
        let url = FileManager.default.temporaryDirectory.appending(path: "\(safe).gpx")
        let gpx = GPX.document(name: session.title, activity: session.activity, track: session.trackPoints)
        return (try? gpx.write(to: url, atomically: true, encoding: .utf8)) == nil ? nil : url
    }
}

/// The picture itself: map (or a photo) with the walk's name and stats.
struct ShareCardView: View {
    let session: SessionRecord
    let format: ShareWalkSheet.CardFormat
    let map: UIImage?
    let photo: UIImage?

    var body: some View {
        ZStack(alignment: .bottom) {
            Color(white: 0.08)
            VStack(spacing: 0) {
                background
                    .frame(width: format.size.width, height: photo == nil ? format.mapHeight : format.size.height)
                    .clipped()
                if photo == nil { Spacer(minLength: 0) }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.9)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: format.size.height * 0.55)
            details
                .padding(22)
        }
        .frame(width: format.size.width, height: format.size.height)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private var background: some View {
        if let photo {
            Image(uiImage: photo).resizable().scaledToFill()
        } else if let map {
            Image(uiImage: map).resizable().scaledToFill()
                .mask(LinearGradient(stops: [.init(color: .black, location: 0.7), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
        } else {
            RouteShapeView(planned: [], track: session.trackPoints.map(\.coordinate), current: nil)
                .padding(30)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(session.title)
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                Text(session.start.formatted(date: .complete, time: .shortened))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.7))
            }
            HStack(alignment: .top, spacing: 0) {
                stat("Distance", Format.distance(km: session.distanceKm))
                stat("Time", Format.duration(session.end.timeIntervalSince(session.start)))
                stat("Pace", Format.pace(secondsPerKm: session.paceSecondsPerKm).replacingOccurrences(of: " /km", with: ""))
                if let climb = session.climbM {
                    stat("Climb", "\(Int(climb.rounded())) m")
                }
            }
            HStack(spacing: 6) {
                Image(systemName: session.activity.systemImage)
                Text("iWalk").font(.system(size: 14, weight: .heavy, design: .rounded))
            }
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(RouteStyle.walked)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            Text(value)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
