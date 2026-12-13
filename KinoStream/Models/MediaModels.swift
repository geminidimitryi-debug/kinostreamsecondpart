import Foundation

struct MediaSearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let normalizedKey: String      // Общий ключ для синхронизации прогресса между сайтами
    let providerName: String       // Название источника / сайта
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
    let name: String               // Например: "AlexFilm", "LostFilm", "Оригинал"
    let seasons: [SeasonOption]
}

struct SeasonOption: Identifiable, Hashable, Sendable {
    let id: Int                    // Номер сезона
    let episodes: [EpisodeOption]
}

struct EpisodeOption: Identifiable, Hashable, Sendable {
    let id: Int                    // Номер серии
    let title: String
    let durationMinutes: Int
    let streamURL: URL             // Прямой .m3u8/.mp4 или URL embed-плеера
    let isDirectStream: Bool       // true -> AVPlayer, false -> WKWebView + AdBlock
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

    var contentKey: String {
        media.isSeries
            ? "\(media.normalizedKey)_s\(season)_e\(episode)"
            : media.normalizedKey
    }
}