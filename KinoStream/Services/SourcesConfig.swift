import Foundation

enum MediaCategory: String, Hashable, Sendable {
    case movie
    case series
    case anime
}

struct DirectLegalMovie: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let year: String
    let rating: Double
    let genre: String
    let description: String
    let posterURL: String
    let streamURL: String
    let voiceoverName: String
}

enum SourcesConfig {
    /// Бесплатный API-ключ v3 с themoviedb.org — нужен, чтобы названия и описания
    /// зарубежных сериалов и всех серий были на русском.
    static let tmdbApiKey: String = ""

    /// Пользовательский access_token VK (с правом video) — если вставить,
    /// автоподбор будет искать и на VK Видео, и на RuTube. Без него работает RuTube.
    static let vkAccessToken: String = ""

    /// Прямые .m3u8 / .mp4 потоки (открываются в CustomApplePlayerView).
    static let directMovies: [DirectLegalMovie] = []
}