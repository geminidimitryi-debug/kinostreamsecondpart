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
    // =========================================================================
    // 👇 1. СЮДА ДОБАВЛЯЙ СВОИ ЛЕГАЛЬНЫЕ САЙТЫ (ФИЛЬМЫ, СЕРИАЛЫ, АНИМЕ) 👇
    // Чтобы активировать блок: убери символы // в начале нужных строк.
    // Если добавляешь несколько сайтов — ставь запятую между SiteParserRule(...).
    // =========================================================================
    static let customSites: [SiteParserRule] = [
        
         SiteParserRule(
             id: "legal_movies_1",
             name: "kino",
             categories: [.movie, .series],
             baseURL: "https://gidonline.eu",
             featuredURL: "https://gidonline.eu/serial",
             searchURLTemplate: "https://gidonline.eu/index.php?do=search",
             searchPostBody: nil,
             cardSelector: "adiv.shortstory",
             titleSelector: "h2.title",
             linkSelector: "a",
             posterSelector: "img",
             posterAttribute: "src",
             yearSelector: "nil",
             descriptionSelector: nil,
             episodeSelector: nil,
             defaultVoiceovers: ["Дубляж", "Оригинал"]
         ),

        // --- ПРИМЕР 2: Сайт с поиском вида index.php?do=search (POST-запрос) ---
        // SiteParserRule(
        //     id: "legal_anime_1",
        //     name: "Название сайта 2",
        //     categories: [.anime],
        //     baseURL: "https://example-anime.com",
        //     featuredURL: "https://example-anime.com",
        //     searchURLTemplate: "https://example-anime.com/index.php?do=search",
        //     searchPostBody: "do=search&subaction=search&story={query}",
        //     cardSelector: "div.shortstory",
        //     titleSelector: "h2.title",
        //     linkSelector: "a",
        //     posterSelector: "img",
        //     posterAttribute: "data-src",
        //     yearSelector: nil,
        //     descriptionSelector: nil,
        //     episodeSelector: "a.episode-link",
        //     defaultVoiceovers: ["Русская озвучка", "Субтитры", "Оригинал"]
        // )
    ]

    // =========================================================================
    // 👇 2. ПРЯМЫЕ ССЫЛКИ НА ПОТОКИ (.m3u8 / .mp4) ДЛЯ НАТИВНОГО APPLE-ПЛЕЕРА 👇
    // Открываются сразу в CustomApplePlayerView со сменой скорости и качества.
    // =========================================================================
    static let directMovies: [DirectLegalMovie] = [
        // DirectLegalMovie(
        //     id: "movie_1",
        //     title: "Название фильма",
        //     year: "2024",
        //     rating: 8.2,
        //     genre: "фантастика",
        //     description: "Описание фильма.",
        //     posterURL: "https://example.com/poster.jpg",
        //     streamURL: "https://example.com/video/master.m3u8",
        //     voiceoverName: "Дубляж"
        // )
    ]

    // =========================================================================
    // 👇 3. ОПЦИОНАЛЬНЫЕ ВНЕШНИЕ КАТАЛОГИ И КЛЮЧИ (МОЖНО ОСТАВИТЬ ПУСТЫМИ) 👇
    // =========================================================================

    /// Ссылка на внешний JSON-файл со списком фильмов, сериалов и прямых .m3u8/.mp4 потоков
    static let remoteCatalogURL: String = ""

    /// Бесплатный API-ключ v3 с themoviedb.org (если понадобится каталог TMDB)
    static let tmdbApiKey: String = ""

    /// Служебное поле (не удалять, используется для совместимости при сборке)
    static let vkAccessToken: String = ""
}