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
    let movieTemplate: String     // Подстановки: {query}, {original}, {year}, {voiceover}
    let seriesTemplate: String    // Подстановки: {query}, {original}, {year}, {season}, {episode}, {voiceover}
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
    /// Необязательно: вставь бесплатный API-ключ v3 с themoviedb.org,
    /// чтобы ВСЕ зарубежные сериалы искались на русском со всеми сезонами и сериями.
    static let tmdbApiKey: String = ""

    /// Сайты-источники. Приложение само подставит название, сезон, серию и выбранную озвучку.
    static let webSources: [WebSiteSource] = [
        WebSiteSource(
            id: "vkvideo",
            name: "VK Видео",
            categories: [.movie, .series, .anime],
            movieTemplate: "https://vkvideo.ru/?q={query}+{year}+{voiceover}",
            seriesTemplate: "https://vkvideo.ru/?q={query}+{season}+сезон+{episode}+серия+{voiceover}",
            voiceovers: ["Дубляж", "Русская озвучка", "Субтитры", "Оригинал"]
        ),
        WebSiteSource(
            id: "rutube",
            name: "RuTube",
            categories: [.movie, .series, .anime],
            movieTemplate: "https://rutube.ru/search/?query={query}+фильм+{voiceover}",
            seriesTemplate: "https://rutube.ru/search/?query={query}+{season}+сезон+{episode}+серия+{voiceover}",
            voiceovers: ["Русская озвучка", "Дубляж", "Субтитры"]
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
        // Пример добавления своего сайта для аниме или сериалов:
        // WebSiteSource(
        //     id: "my_anime_site",
        //     name: "Мой сайт Аниме",
        //     categories: [.anime],
        //     movieTemplate: "https://example.com/search?q={query}",
        //     seriesTemplate: "https://example.com/search?q={query}&s={season}&e={episode}&vo={voiceover}",
        //     voiceovers: ["Озвучка 1", "Озвучка 2", "Субтитры"]
        // )
    ]

    /// Прямые .m3u8 / .mp4 потоки (откроются в нативном AVPlayer)
    static let directMovies: [DirectLegalMovie] = []
}