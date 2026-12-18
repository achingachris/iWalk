import Foundation
import iWalkCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Sums up a walk's music as a mood in a few words ("Upbeat and sunny"), with one sentence about it.
/// Uses Apple's on-device model where there is one (iOS 26 and later, Apple Intelligence on), and
/// otherwise reads the mood from the artists' genres.
enum MusicMood {
    struct Result {
        var mood: String
        var note: String?
    }

    static func describe(_ plays: [MusicPlay], genres: [String], activity: ActivityKind,
                         minutes: Double) async -> Result {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *), let result = await OnDeviceMood.describe(plays, genres: genres, activity: activity,
                                                                             minutes: minutes) {
            return result
        }
        #endif
        return fromGenres(plays, genres: genres)
    }

    /// Genre words, strongest first, and the mood each one points to.
    private static let moods: [(mood: String, words: [String])] = [
        ("Hyped", ["hip hop", "rap", "trap", "drill", "grime", "phonk"]),
        ("Driven", ["rock", "metal", "punk", "grunge", "hardcore"]),
        ("Upbeat", ["afrobeat", "afropop", "amapiano", "dance", "house", "edm", "techno", "disco", "dancehall",
                    "reggaeton", "pop", "gengetone", "bongo", "electro", "funk", "soca", "kpop", "k-pop"]),
        ("Smooth", ["r&b", "soul", "neo soul", "jazz", "bossa", "lounge"]),
        ("Uplifted", ["gospel", "worship", "christian"]),
        ("Laid-back", ["reggae", "lo-fi", "lofi", "chill", "indie", "acoustic", "folk", "benga", "taarab", "country"]),
        ("Calm", ["ambient", "classical", "piano", "sleep", "meditation", "new age", "instrumental"]),
    ]

    static func fromGenres(_ plays: [MusicPlay], genres: [String]) -> Result {
        var scores: [String: Int] = [:]
        for genre in genres.map({ $0.lowercased() }) {
            if let match = moods.first(where: { entry in entry.words.contains { genre.contains($0) } }) {
                scores[match.mood, default: 0] += 1
            }
        }
        let ranked = scores.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
        let note = WalkMusicSummary(plays: plays, note: nil, genres: genres).topArtist.map { "Mostly \($0)." }
        guard let first = ranked.first else {
            return Result(mood: plays.count > 1 ? "Eclectic" : "Focused", note: note)
        }
        // Two moods close together read as a mix, such as "Upbeat and smooth".
        if ranked.count > 1, ranked[1].value * 2 >= first.value {
            return Result(mood: "\(first.key) and \(ranked[1].key.lowercased())", note: note)
        }
        return Result(mood: first.key, note: note)
    }
}

#if canImport(FoundationModels)
@available(iOS 26.0, *)
private enum OnDeviceMood {
    @Generable
    struct Answer {
        @Guide(description: "The mood of the music in one to three words, title case, such as Upbeat, Calm and Focused, Nostalgic, Hyped")
        var mood: String
        @Guide(description: "One short, friendly sentence about the music on this walk, under 20 words, naming a genre or an artist")
        var note: String
    }

    static func describe(_ plays: [MusicPlay], genres: [String], activity: ActivityKind, minutes: Double) async -> MusicMood.Result? {
        guard case .available = SystemLanguageModel.default.availability, !plays.isEmpty else { return nil }
        let songs = plays.prefix(40).map { "- \($0.title) by \($0.artistLine)" }.joined(separator: "\n")
        let genreLine = genres.isEmpty ? "unknown" : genres.prefix(8).joined(separator: ", ")
        let prompt = """
        Someone listened to these songs on a \(Int(minutes.rounded()))-minute \(activity.title.lowercased()):
        \(songs)
        Main genres: \(genreLine)
        Describe the mood of this music.
        """
        let session = LanguageModelSession(instructions: """
            You describe the mood of music someone listened to while exercising. Base it on the songs, \
            artists and genres you are given. Never invent songs or artists.
            """)
        do {
            let answer = try await session.respond(to: prompt, generating: Answer.self).content
            let mood = answer.mood.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard !mood.isEmpty, mood.count <= 40 else { return nil }
            return MusicMood.Result(mood: mood, note: answer.note.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch {
            return nil
        }
    }
}
#endif
