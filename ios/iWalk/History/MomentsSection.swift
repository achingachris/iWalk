import AVKit
import CoreLocation
import ImageIO
import Photos
import PhotosUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import iWalkCore
import iWalkStore

/// What the Moments section is showing or doing. Owned by the walk page, because sheets and
/// pickers attached to a `Section` inside a `List` are copied onto every row and fight each other.
@MainActor @Observable
final class MomentsController {
    var pickerShown = false
    var pickerItems: [PhotosPickerItem] = []
    var cameraShown = false
    var recorderShown = false
    var noteShown = false
    var importing = false
    var viewing: WalkMedia?
    let suggestions = WalkPhotoSuggestions()

    func add(_ kind: WalkMedia.Kind, to session: SessionRecord, in context: ModelContext,
             file: String? = nil, text: String? = nil, at time: Date,
             coordinate: Coordinate? = nil, durationS: Double? = nil, sourceID: String? = nil) {
        guard file != nil || text != nil else { return }
        let item = WalkMedia(sessionId: session.id, kind: kind, fileName: file, text: text, capturedAt: time,
                             coordinate: coordinate ?? MediaStore.place(at: time, in: session.trackPoints),
                             durationS: durationS, sourceID: sourceID)
        context.insert(item)
        try? context.save()
    }

    func addCapture(_ result: CameraPicker.Result, to session: SessionRecord, in context: ModelContext) {
        switch result {
        case .photo(let data):
            add(.photo, to: session, in: context, file: try? MediaStore.save(data, ext: "jpg"), at: .now)
        case .video(let url):
            add(.video, to: session, in: context, file: try? MediaStore.importFile(at: url), at: .now)
        }
    }

    func importPicked(_ items: [PhotosPickerItem], to session: SessionRecord, in context: ModelContext) async {
        importing = true
        defer {
            importing = false
            pickerItems = []
        }
        for item in items {
            let asset = item.itemIdentifier.flatMap { id in
                PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject
            }
            if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
                guard let movie = try? await item.loadTransferable(type: MovieFile.self) else { continue }
                let duration = try? await AVURLAsset(url: movie.url).load(.duration).seconds
                add(.video, to: session, in: context, file: try? MediaStore.importFile(at: movie.url, move: true),
                    at: asset?.creationDate ?? session.start, coordinate: asset?.location.map(Coordinate.init),
                    durationS: duration, sourceID: item.itemIdentifier)
            } else if let data = try? await item.loadTransferable(type: Data.self) {
                let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                let exif = PhotoMetadata(data)
                add(.photo, to: session, in: context, file: try? MediaStore.save(data, ext: ext),
                    at: asset?.creationDate ?? exif.date ?? session.start,
                    coordinate: asset?.location.map(Coordinate.init) ?? exif.coordinate,
                    sourceID: item.itemIdentifier)
            }
        }
    }

    func addAsset(_ asset: PHAsset, to session: SessionRecord, in context: ModelContext) async {
        importing = true
        defer { importing = false }
        let coordinate = asset.location.map(Coordinate.init)
        let time = asset.creationDate ?? session.start
        if asset.mediaType == .video {
            guard let url = await WalkPhotoSuggestions.videoURL(for: asset) else { return }
            add(.video, to: session, in: context, file: try? MediaStore.importFile(at: url), at: time,
                coordinate: coordinate, durationS: asset.duration, sourceID: asset.localIdentifier)
        } else {
            guard let (data, ext) = await WalkPhotoSuggestions.imageData(for: asset) else { return }
            add(.photo, to: session, in: context, file: try? MediaStore.save(data, ext: ext), at: time,
                coordinate: coordinate, sourceID: asset.localIdentifier)
        }
        suggestions.remove(asset)
    }
}

extension View {
    /// The Moments sheets and pickers. Attach to the walk page's `List`, not to the section.
    func momentsPresentations(_ moments: MomentsController, session: SessionRecord, media: [WalkMedia]) -> some View {
        modifier(MomentsPresentations(moments: moments, session: session, media: media))
    }
}

private struct MomentsPresentations: ViewModifier {
    @Bindable var moments: MomentsController
    let session: SessionRecord
    let media: [WalkMedia]
    @Environment(\.modelContext) private var context

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $moments.pickerShown, selection: $moments.pickerItems, maxSelectionCount: 20,
                          matching: .any(of: [.images, .videos]), photoLibrary: .shared())
            .onChange(of: moments.pickerItems) { _, items in
                guard !items.isEmpty else { return }
                Task { await moments.importPicked(items, to: session, in: context) }
            }
            .fullScreenCover(isPresented: $moments.cameraShown) {
                CameraPicker { result in
                    moments.cameraShown = false
                    if let result { moments.addCapture(result, to: session, in: context) }
                }
                .ignoresSafeArea()
            }
            .sheet(isPresented: $moments.recorderShown) {
                VoiceNoteSheet { url, duration in
                    moments.add(.audio, to: session, in: context, file: try? MediaStore.importFile(at: url, move: true),
                                at: .now, durationS: duration)
                }
                .presentationDetents([.height(320), .large])
            }
            .sheet(isPresented: $moments.noteShown) {
                NoteEditor(text: "") { text in moments.add(.note, to: session, in: context, text: text, at: .now) }
            }
            .sheet(item: $moments.viewing) { MomentViewer(media: $0) }
            .task { await moments.suggestions.loadIfAllowed(for: session, excluding: Set(media.compactMap(\.sourceID))) }
    }
}

/// Photos, videos, voice notes and notes on a walk: a grid, an Add menu, and photos from the
/// library taken during the walk, offered for adding with one tap. Rows only: the sheets live in
/// `momentsPresentations`.
struct MomentsSection: View {
    let session: SessionRecord
    let media: [WalkMedia]
    let thumbnails: [UUID: UIImage]
    let moments: MomentsController

    @Environment(\.modelContext) private var context

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 6)]

    var body: some View {
        Section {
            let visual = media.filter { $0.kind == .photo || $0.kind == .video }
            if !visual.isEmpty {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(visual) { item in
                        Button { moments.viewing = item } label: { tile(item) }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.kind == .video ? "Video" : "Photo")
                            .accessibilityValue(item.capturedAt.formatted(date: .omitted, time: .shortened))
                            .contextMenu { deleteButton(item) }
                    }
                }
                .padding(.vertical, 4)
            }
            ForEach(media.filter { $0.kind == .audio }) { item in
                VoiceNoteRow(media: item)
                    .contextMenu { deleteButton(item) }
            }
            ForEach(media.filter { $0.kind == .note }) { item in
                Button { moments.viewing = item } label: {
                    Label(item.text ?? "", systemImage: "note.text")
                        .lineLimit(3)
                }
                .tint(.primary)
                .contextMenu { deleteButton(item) }
            }
            suggestionStrip
            addMenu
        } header: {
            Text("Moments")
        } footer: {
            if media.isEmpty {
                Text("Add photos, videos, voice notes or notes. Photos appear on the map where you took them.")
            }
        }
    }

    // MARK: Pieces

    private func tile(_ item: WalkMedia) -> some View {
        Rectangle().fill(.fill.tertiary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image = thumbnails[item.id] {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    ProgressView()
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.kind == .video {
                    Label(item.durationS.map(Format.duration) ?? "", systemImage: "play.fill")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(5)
                        .shadow(radius: 2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }

    private func deleteButton(_ item: WalkMedia) -> some View {
        Button("Delete", systemImage: "trash", role: .destructive) {
            MediaStore.delete(item, in: context)
            try? context.save()
        }
    }

    private var addMenu: some View {
        Menu {
            Button("Photo or video from library", systemImage: "photo.on.rectangle") { moments.pickerShown = true }
            if CameraPicker.isAvailable {
                Button("Take photo or video", systemImage: "camera") { moments.cameraShown = true }
            }
            Button("Record voice note", systemImage: "mic") { moments.recorderShown = true }
            Button("Write a note", systemImage: "square.and.pencil") { moments.noteShown = true }
        } label: {
            HStack {
                Label(moments.importing ? "Adding…" : "Add a moment", systemImage: "plus.circle.fill")
                if moments.importing { Spacer(); ProgressView() }
            }
        }
        .disabled(moments.importing)
    }

    @ViewBuilder private var suggestionStrip: some View {
        switch moments.suggestions.state {
        case .unknown:
            Button("Find photos from this walk", systemImage: "sparkles") {
                Task {
                    await moments.suggestions.requestAndLoad(for: session,
                                                             excluding: Set(media.compactMap(\.sourceID)))
                }
            }
        case .denied, .none:
            EmptyView()
        case .found(let assets):
            VStack(alignment: .leading, spacing: 8) {
                Text("Taken during this walk. Tap to add.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(assets, id: \.localIdentifier) { asset in
                            Button { Task { await moments.addAsset(asset, to: session, in: context) } } label: {
                                SuggestionThumb(asset: asset)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(asset.mediaType == .video ? "Add video" : "Add photo")
                        }
                    }
                }
            }
            .padding(.vertical, 4)
        }
    }
}

extension Coordinate {
    init(_ location: CLLocation) {
        self.init(latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
    }
}

/// A video from the picker, copied to a temporary file.
struct MovieFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { SentTransferredFile($0.url) } importing: { received in
            let ext = received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension
            let copy = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: copy)
            return Self(url: copy)
        }
    }
}

/// Where and when a photo was taken, from its EXIF data.
struct PhotoMetadata {
    var date: Date?
    var coordinate: Coordinate?

    init(_ data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return }
        if let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any],
           var lat = gps[kCGImagePropertyGPSLatitude] as? Double,
           var lon = gps[kCGImagePropertyGPSLongitude] as? Double {
            if (gps[kCGImagePropertyGPSLatitudeRef] as? String) == "S" { lat = -lat }
            if (gps[kCGImagePropertyGPSLongitudeRef] as? String) == "W" { lon = -lon }
            coordinate = Coordinate(latitude: lat, longitude: lon)
        }
        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any],
           let text = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
            let f = DateFormatter()
            f.dateFormat = "yyyy:MM:dd HH:mm:ss"
            date = f.date(from: text)
        }
    }
}

/// Library photos and videos taken between a walk's start and end.
@Observable
final class WalkPhotoSuggestions {
    enum State {
        case unknown              // not asked for library access yet
        case denied
        case none
        case found([PHAsset])
    }

    private(set) var state: State = .none

    func loadIfAllowed(for session: SessionRecord, excluding: Set<String>) async {
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized, .limited: load(for: session, excluding: excluding)
        case .notDetermined: state = .unknown
        default: state = .denied
        }
    }

    func requestAndLoad(for session: SessionRecord, excluding: Set<String>) async {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        if status == .authorized || status == .limited {
            load(for: session, excluding: excluding)
        } else {
            state = .denied
        }
    }

    private func load(for session: SessionRecord, excluding: Set<String>) {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate <= %@",
                                        session.start.addingTimeInterval(-300) as NSDate,
                                        session.end.addingTimeInterval(300) as NSDate)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        var found: [PHAsset] = []
        PHAsset.fetchAssets(with: options).enumerateObjects { asset, _, _ in
            if (asset.mediaType == .image || asset.mediaType == .video), !excluding.contains(asset.localIdentifier) {
                found.append(asset)
            }
        }
        state = found.isEmpty ? .none : .found(found)
    }

    func remove(_ asset: PHAsset) {
        guard case .found(let assets) = state else { return }
        let rest = assets.filter { $0.localIdentifier != asset.localIdentifier }
        state = rest.isEmpty ? .none : .found(rest)
    }

    static func imageData(for asset: PHAsset) async -> (Data, String)? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, type, _, _ in
                let ext = type.flatMap { UTType($0)?.preferredFilenameExtension } ?? "jpg"
                continuation.resume(returning: data.map { ($0, ext) })
            }
        }
    }

    static func videoURL(for asset: PHAsset) async -> URL? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.isNetworkAccessAllowed = true
            options.version = .current
            PHImageManager.default().requestAVAsset(forVideo: asset, options: options) { avAsset, _, _ in
                continuation.resume(returning: (avAsset as? AVURLAsset)?.url)
            }
        }
    }
}

private struct SuggestionThumb: View {
    let asset: PHAsset
    @State private var image: UIImage?
    @ScaledMetric private var size: CGFloat = 72

    var body: some View {
        ZStack {
            Rectangle().fill(.fill.tertiary)
            if let image { Image(uiImage: image).resizable().scaledToFill() }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topTrailing) {
            Image(systemName: "plus.circle.fill")
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .padding(3)
        }
        .task {
            let options = PHImageRequestOptions()
            options.deliveryMode = .opportunistic
            options.isNetworkAccessAllowed = true
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 200, height: 200),
                                                  contentMode: .aspectFill, options: options) { result, _ in
                if let result { image = result }
            }
        }
    }
}

/// A voice note with play and pause.
struct VoiceNoteRow: View {
    let media: WalkMedia
    @State private var player: AVAudioPlayer?
    @State private var playing = false

    var body: some View {
        Button {
            toggle()
        } label: {
            HStack {
                Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(RouteStyle.walked)
                VStack(alignment: .leading) {
                    Text("Voice note").foregroundStyle(.primary)
                    Text("\(media.capturedAt.formatted(date: .omitted, time: .shortened)) · \(Format.duration(media.durationS ?? 0))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onDisappear { player?.stop() }
    }

    private func toggle() {
        if playing {
            player?.pause()
            playing = false
            return
        }
        if player == nil, let name = media.fileName {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            player = try? AVAudioPlayer(contentsOf: MediaStore.url(name))
        }
        player?.play()
        playing = player != nil
        if let duration = player.map({ $0.duration - $0.currentTime }) {
            Task {
                try? await Task.sleep(for: .seconds(duration))
                if player?.isPlaying == false { playing = false }
            }
        }
    }
}

/// Records a voice note: a big button, a level meter and the time.
struct VoiceNoteSheet: View {
    let onSave: (URL, TimeInterval) -> Void
    @State private var recorder = VoiceRecorder()
    @Environment(\.dismiss) private var dismiss
    @ScaledMetric(relativeTo: .largeTitle) private var recordButtonSize: CGFloat = 64

    var body: some View {
        VStack(spacing: 22) {
            Text(recorder.isRecording ? "Recording" : "Voice note").font(.headline)
            Text(Format.duration(recorder.elapsed))
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .monospacedDigit()
            Capsule()
                .fill(.fill.tertiary)
                .frame(height: 8)
                .overlay(alignment: .leading) {
                    GeometryReader { g in
                        Capsule().fill(RouteStyle.walked).frame(width: g.size.width * recorder.level)
                    }
                }
                .padding(.horizontal, 40)
            Button {
                if recorder.isRecording {
                    if let result = recorder.stop() { onSave(result.url, result.duration) }
                    dismiss()
                } else {
                    Task { await recorder.start() }
                }
            } label: {
                Image(systemName: recorder.isRecording ? "stop.circle.fill" : "record.circle")
                    .font(.system(size: recordButtonSize))
                    .foregroundStyle(.red)
            }
            .accessibilityLabel(recorder.isRecording ? "Stop and save" : "Start recording")
            if let error = recorder.error {
                Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }
        }
        .padding()
        .onDisappear { if recorder.isRecording { recorder.cancel() } }
    }
}

/// Writes or edits a text note.
struct NoteEditor: View {
    @State var text: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .focused($focused)
                .padding(.horizontal)
                .navigationTitle("Note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty { onSave(trimmed) }
                            dismiss()
                        }
                    }
                }
                .onAppear { focused = true }
        }
    }
}

/// A photo, video or note, full screen.
struct MomentViewer: View {
    let media: WalkMedia
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @State private var editing = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                switch media.kind {
                case .photo:
                    if let name = media.fileName, let image = MediaStore.image(named: name, maxPixels: 3000) {
                        Image(uiImage: image).resizable().scaledToFit()
                    }
                case .video:
                    if let name = media.fileName {
                        VideoPlayer(player: AVPlayer(url: MediaStore.url(name)))
                    }
                case .note:
                    ScrollView {
                        Text(media.text ?? "")
                            .font(.title3)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                case .audio:
                    VoiceNoteRow(media: media).padding()
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItemGroup(placement: .primaryAction) {
                    if media.kind == .note {
                        Button("Edit", systemImage: "pencil") { editing = true }
                    }
                    if let name = media.fileName {
                        ShareLink(item: MediaStore.url(name))
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        MediaStore.delete(media, in: context)
                        try? context.save()
                        dismiss()
                    }
                }
            }
            .legacyVisibleNavigationBar()
            .toolbarColorScheme(.dark, for: .navigationBar)
            .navigationTitle(media.capturedAt.formatted(date: .abbreviated, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $editing) {
                NoteEditor(text: media.text ?? "") { media.text = $0; try? context.save() }
            }
        }
    }
}

/// Camera and voice-note buttons for the live walk screen. What's captured is saved straight
/// away with the current location, and joins the walk when the walk is saved.
struct LiveCaptureBar: View {
    let location: Coordinate?
    @Environment(\.modelContext) private var context
    @State private var cameraShown = false
    @State private var recorderShown = false
    @State private var saved = 0

    var body: some View {
        HStack(spacing: 10) {
            if CameraPicker.isAvailable {
                captureButton("Photo or video", systemImage: "camera.fill") { cameraShown = true }
            }
            captureButton("Voice note", systemImage: "mic.fill") { recorderShown = true }
            if saved > 0 {
                Label("\(saved)", systemImage: "checkmark.circle.fill")
                    .font(.caption.bold())
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .floatingGlass(in: Capsule(), interactive: false)
                    .accessibilityLabel("\(saved) moments saved")
            }
        }
        .glassGroup()
        .fullScreenCover(isPresented: $cameraShown) {
            CameraPicker { result in
                cameraShown = false
                switch result {
                case .photo(let data): save(.photo, file: try? MediaStore.save(data, ext: "jpg"))
                case .video(let url): save(.video, file: try? MediaStore.importFile(at: url))
                case nil: break
                }
            }
            .ignoresSafeArea()
        }
        .sheet(isPresented: $recorderShown) {
            VoiceNoteSheet { url, duration in
                save(.audio, file: try? MediaStore.importFile(at: url, move: true), durationS: duration)
            }
            .presentationDetents([.height(320), .large])
        }
    }

    private func captureButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .frame(minWidth: 44, minHeight: 44)
            .glassButtonStyle()
            .buttonBorderShape(.circle)
            .controlSize(.large)
    }

    private func save(_ kind: WalkMedia.Kind, file: String?, durationS: Double? = nil) {
        guard let file else { return }
        context.insert(WalkMedia(sessionId: nil, kind: kind, fileName: file, capturedAt: .now,
                                 coordinate: location, durationS: durationS))
        try? context.save()
        saved += 1
    }
}
