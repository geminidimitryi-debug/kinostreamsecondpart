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
    /// Бесплатный API-ключ v3 с themoviedb.org (необязательно).
    static let tmdbApiKey: String = ""

    /// Пользовательский access_token VK с правом video (необязательно).
    static let vkAccessToken: String = ""

    /// Твой GitHub-репозиторий для приёма репортов из плеера (формат: "твой_логин/KinoStream").
    static let developerGithubRepo: String = ""

    /// GitHub Fine-grained Token с правом "Issues: Read and Write" для отправки репортов.
    static let developerGithubToken: String = ""

    /// Прямые .m3u8 / .mp4 потоки.
    static let directMovies: [DirectLegalMovie] = []
}