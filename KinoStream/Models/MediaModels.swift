import Foundation

struct MediaSearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let normalizedKey: String
    let providerName: String
    let title: String
    let originalTitle: String
    let year: String
    let rating: Double
    let genre: String
    let description: String
    let isSeries: Bool
    let posterURL: URL?
    let backdropURL: URL?
    let pageURL: URL
}

struct VoiceoverOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let seasons: [SeasonOption]
}

struct SeasonOption: Identifiable, Hashable, Sendable {
    let id: Int
    let episodes: [EpisodeOption]
}

struct EpisodeOption: Identifiable, Hashable, Sendable {
    let id: Int
    let title: String
    let durationMinutes: Int
    let streamURL: URL
    let isDirectStream: Bool
    var previewURL: URL? = nil
}

struct VoiceoverStreamOption: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let streamURL: URL
    let isDirectStream: Bool
}

struct SeekCommand: Equatable {
    let id = UUID()
    let seconds: Double
}

struct PlaybackRequest: Identifiable, Hashable {
    let id = UUID()
    let media: MediaSearchResult
    let providerName: String
    let voiceoverName: String
    let season: Int
    let episode: Int
    let episodeTitle: String
    let streamURL: URL
    let isDirectStream: Bool
    let startTimeSeconds: Double
    let availableVoiceovers: [VoiceoverStreamOption]
    let allVoiceovers: [VoiceoverOption]

    var contentKey: String {
        media.isSeries
            ? "\(media.normalizedKey)_s\(season)_e\(episode)"
            : media.normalizedKey
    }
}