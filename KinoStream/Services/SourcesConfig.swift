import Foundation

struct SiteLink: Sendable {
    let name: String
    let url: String
    var voiceovers: [String] = ["Русская озвучка", "Дубляж", "Субтитры", "Оригинал"]
}

enum SourcesConfig {
    // =========================================================================
    // 👇 1. ВСТАВЬ СЮДА ССЫЛКИ НА САЙТЫ С ЛЕГАЛЬНЫМИ ФИЛЬМАМИ И СЕРИАЛАМИ 👇
    // Подсказка: если вставить {query} в ссылку поиска, приложение само впишет название.
    // Если оставить просто адрес сайта (https://site.ru), оно откроет его сразу.
    // =========================================================================
    static let movieAndSeriesSites: [SiteLink] = [
        SiteLink(
            name: "Мосфильм",
            url: "https://cinema.mosfilm.ru/films/?q={query}",
            voiceovers: ["Оригинал (HD)", "Реставрация 4K"]
        ),
        SiteLink(
            name: "Культура.РФ",
            url: "https://www.culture.ru/cinema/movies?query={query}",
            voiceovers: ["Оригинал (РФ)"]
        ),
        SiteLink(
            name: "RuTube",
            url: "https://rutube.ru/search/?query={query}",
            voiceovers: ["Русская озвучка", "Дубляж", "Субтитры"]
        ),
        SiteLink(
            name: "VK Видео",
            url: "https://vkvideo.ru/?q={query}",
            voiceovers: ["Дубляж", "Русская озвучка", "Оригинал"]
        )
        // Пример — просто раскомментируй и вставь свой легальный сайт:
        // ,SiteLink(
        //     name: "Мой сайт фильмов",
        //     url: "https://example.ru/search?q={query}"
        // )
    ]

    // =========================================================================
    // 👇 2. ВСТАВЬ СЮДА ССЫЛКИ НА САЙТЫ С ЛЕГАЛЬНЫМ АНИМЕ 👇
    // =========================================================================
    static let animeSites: [SiteLink] = [
        SiteLink(
            name: "Сериалы Фильмы kinogo",
            url: " https://go4.kinogo.cc/search/?query={query}+{season}+сезон+{episode}+серия",
            voiceovers: ["Русская озвучка", "Субтитры", "Оригинал"]
        ),
        SiteLink(
            name: "АнимеВост",
            url: " https://animevost.org/?q={query}+{season}+сезон+{episode}+серия",
            voiceovers: ["Русская озвучка", "Субтитры", "Оригинал"]
        )
        // Пример — просто раскомментируй и вставь свой легальный сайт аниме:
        // ,SiteLink(
        //     name: "Мой сайт аниме",
        //     url: "https://example-anime.ru/search?q={query}"
        // )
    ]

    // =========================================================================
    // Ниже ничего менять не нужно — это служебный код для работы приложения
    // =========================================================================
    static let tmdbApiKey: String = ""
    static let vkAccessToken: String = ""
    static let remoteCatalogURL: String = ""
    static let directMovies: [DirectLegalMovie] = []

    static var webSources: [WebSiteSource] {
        var result: [WebSiteSource] = []

        for (index, site) in movieAndSeriesSites.enumerated() {
            let cleanURL = normalizeURL(site.url)
            result.append(
                WebSiteSource(
                    id: "movie_\(index)",
                    name: site.name,
                    categories: [.movie, .series],
                    movieTemplate: cleanURL,
                    seriesTemplate: cleanURL,
                    voiceovers: site.voiceovers
                )
            )
        }

        for (index, site) in animeSites.enumerated() {
            let cleanURL = normalizeURL(site.url)
            result.append(
                WebSiteSource(
                    id: "anime_\(index)",
                    name: site.name,
                    categories: [.anime],
                    movieTemplate: cleanURL,
                    seriesTemplate: cleanURL,
                    voiceovers: site.voiceovers
                )
            )
        }

        return result
    }

    private static func normalizeURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
            return trimmed
        }
        return "https://\(trimmed)"
    }
}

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