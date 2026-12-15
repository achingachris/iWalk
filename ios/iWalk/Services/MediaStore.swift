import AVFoundation
import ImageIO
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import iWalkCore
import iWalkStore

/// Files behind `WalkMedia`: photos, videos and voice notes in Application Support/Media.
enum MediaStore {
    static let directory: URL = {
        let url = URL.applicationSupportDirectory.appending(path: "Media", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    static func url(_ fileName: String) -> URL { directory.appending(path: fileName) }

    /// Stores `data` under a new name with extension `ext`; returns the file name.
    static func save(_ data: Data, ext: String) throws -> String {
        let name = "\(UUID().uuidString).\(ext)"
        try data.write(to: url(name), options: .atomic)
        return name
    }

    /// Copies (or moves, for temporary files) a file in; returns the file name.
    static func importFile(at source: URL, move: Bool = false) throws -> String {
        let ext = source.pathExtension.isEmpty ? "dat" : source.pathExtension.lowercased()
        let name = "\(UUID().uuidString).\(ext)"
        if move {
            try FileManager.default.moveItem(at: source, to: url(name))
        } else {
            try FileManager.default.copyItem(at: source, to: url(name))
        }
        return name
    }

    nonisolated(unsafe) private static let cache = NSCache<NSString, UIImage>()

    /// A photo, scaled down to at most `maxPixels` on its long side.
    static func image(named fileName: String, maxPixels: Int = 2000) -> UIImage? {
        let key = "\(fileName)@\(maxPixels)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let source = CGImageSourceCreateWithURL(url(fileName) as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        cache.setObject(image, forKey: key)
        return image
    }

    /// A small picture for the grid and map pins: the photo, or a video's first frame.
    static func thumbnail(for media: WalkMedia, maxPixels: Int = 400) async -> UIImage? {
        guard let fileName = media.fileName else { return nil }
        switch media.kind {
        case .photo:
            return image(named: fileName, maxPixels: maxPixels)
        case .video:
            let key = "\(fileName)@\(maxPixels)" as NSString
            if let hit = cache.object(forKey: key) { return hit }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url(fileName)))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
            guard let cg = try? await generator.image(at: .zero).image else { return nil }
            let image = UIImage(cgImage: cg)
            cache.setObject(image, forKey: key)
            return image
        case .audio, .note:
            return nil
        }
    }

    static func delete(_ media: WalkMedia, in context: ModelContext) {
        if let fileName = media.fileName { try? FileManager.default.removeItem(at: url(fileName)) }
        context.delete(media)
    }

    /// Links photos and notes taken during a live walk (saved before the walk itself existed)
    /// to the walk, by time.
    static func attachCaptures(to session: SessionRecord, in context: ModelContext) {
        let start = session.start.addingTimeInterval(-60), end = session.end.addingTimeInterval(60)
        let loose = (try? context.fetch(FetchDescriptor<WalkMedia>(predicate: #Predicate {
            $0.sessionId == nil && $0.capturedAt >= start && $0.capturedAt <= end
        }))) ?? []
        for media in loose { media.sessionId = session.id }
    }

    /// Where along the walk something was captured: its own location, otherwise the walk's
    /// position at that time.
    static func place(at time: Date, in track: [TrackPoint]) -> Coordinate? {
        guard !track.isEmpty else { return nil }
        let nearest = track.min { abs($0.timestamp.timeIntervalSince(time)) < abs($1.timestamp.timeIntervalSince(time)) }
        guard let nearest, abs(nearest.timestamp.timeIntervalSince(time)) < 15 * 60 else { return nil }
        return nearest.coordinate
    }
}

/// Records a voice note to an .m4a file, with a level for the meter.
@Observable
final class VoiceRecorder {
    private(set) var isRecording = false
    private(set) var level: Double = 0
    private(set) var elapsed: TimeInterval = 0
    private(set) var error: String?

    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var fileURL: URL?

    func start() async {
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Allow the microphone for iWalk in Settings to record voice notes."
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker, .mixWithOthers])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            recorder.record()
            self.recorder = recorder
            fileURL = url
            isRecording = true
            error = nil
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } catch {
            self.error = "Couldn't start recording: \(error.localizedDescription)"
        }
    }

    private func tick() {
        guard let recorder else { return }
        recorder.updateMeters()
        let db = recorder.averagePower(forChannel: 0)   // -160...0
        level = Double(max(0, min(1, (db + 50) / 50)))
        elapsed = recorder.currentTime
    }

    /// Stops and returns the recording's temporary file and length, or nil if nothing was recorded.
    func stop() -> (url: URL, duration: TimeInterval)? {
        timer?.invalidate()
        timer = nil
        let duration = recorder?.currentTime ?? 0
        recorder?.stop()
        recorder = nil
        isRecording = false
        level = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        guard let fileURL, duration > 0.5 else { return nil }
        return (fileURL, duration)
    }

    func cancel() {
        if let url = stop()?.url { try? FileManager.default.removeItem(at: url) }
    }
}

/// The camera, for a photo or a short video.
struct CameraPicker: UIViewControllerRepresentable {
    enum Result { case photo(Data), video(URL) }

    let onFinish: (Result?) -> Void

    static var isAvailable: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.mediaTypes = [UTType.image.identifier, UTType.movie.identifier]
        picker.videoQuality = .typeHigh
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onFinish: (Result?) -> Void
        init(onFinish: @escaping (Result?) -> Void) { self.onFinish = onFinish }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let url = info[.mediaURL] as? URL {
                onFinish(.video(url))
            } else if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.85) {
                onFinish(.photo(data))
            } else {
                onFinish(nil)
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { onFinish(nil) }
    }
}
