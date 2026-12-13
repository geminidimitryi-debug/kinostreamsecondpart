import Foundation

enum MediaCategory: String, Hashable, Sendable {
    case movie
    case series
    case anime
}

struct WebSiteSource: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let categories: Set<MediaCategory>
    let movieTemplate: String
    let seriesTemplate: String
    let voiceovers: [String]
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
    /// Необязательно: бесплатный API-ключ v3 с themoviedb.org для русского поиска по всем сериалам.
    static let tmdbApiKey: String = ""

    /// Необязательно: пользовательский access_token VK (с правом video),
    /// чтобы VK Видео тоже запускало плеер напрямую без страницы поиска.
    static let vkAccessToken: String = ""

    /// Источники. RuTube авто-запускает плеер сразу без ключей.
    static let webSources: [WebSiteSource] = [
        WebSiteSource(
            id: "rutube",
            name: "RuTube",
            categories: [.movie, .series, .anime],
            movieTemplate: "https://rutube.ru/search/?query={query}+фильм+{voiceover}",
            seriesTemplate: "https://rutube.ru/search/?query={query}+{season}+сезон+{episode}+серия+{voiceover}",
            voiceovers: ["Русская озвучка", "Дубляж", "Субтитры", "Оригинал"]
        ),
        WebSiteSource(
            id: "vkvideo",
            name: "VK Видео",
            categories: [.movie, .series, .anime],
            movieTemplate: "https://vkvideo.ru/?q={query}+{year}+{voiceover}",
            seriesTemplate: "https://vkvideo.ru/?q={query}+{season}+сезон+{episode}+серия+{voiceover}",
            voiceovers: ["Дубляж", "Русская озвучка", "Субтитры", "Оригинал"]
        ),
        WebSiteSource(
            id: "mosfilm",
            name: "Мосфильм",
            categories: [.movie],
            movieTemplate: "https://cinema.mosfilm.ru/films/?q={query}",
            seriesTemplate: "https://cinema.mosfilm.ru/films/?q={query}",
            voiceovers: ["Оригинал (HD)", "Реставрация 4K"]
        ),
        WebSiteSource(
            id: "culture_rf",
            name: "Культура.РФ",
            categories: [.movie],
            movieTemplate: "https://www.culture.ru/cinema/movies?query={query}",
            seriesTemplate: "https://www.culture.ru/cinema/movies?query={query}",
            voiceovers: ["Оригинал (РФ)"]
        )
    ]

    static let directMovies: [DirectLegalMovie] = []
}