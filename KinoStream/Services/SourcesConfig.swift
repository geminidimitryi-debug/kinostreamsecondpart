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

/// Отдельный сайт для конкретного сериала или фильма (например, «Бесстыжие»)
struct TitleSiteOverride: Hashable, Sendable {
    let keywords: [String]       // По каким словам в названии срабатывает
    let excludedKeywords: [String] // Если в названии есть эти слова — правило не применяется
    let siteName: String         // Название источника в плеере
    let urlTemplate: String      // Шаблон URL с {season} и {episode}

    init(
        keywords: [String],
        excludedKeywords: [String] = [],
        siteName: String,
        urlTemplate: String
    ) {
        self.keywords = keywords
        self.excludedKeywords = excludedKeywords
        self.siteName = siteName
        self.urlTemplate = urlTemplate
    }
}

enum SourcesConfig {
    /// Бесплатный API-ключ v3 с themoviedb.org (необязательно).
    static let tmdbApiKey: String = ""

    /// Пользовательский access_token VK с правом video (необязательно — без него работает веб-поиск VK).
    static let vkAccessToken: String = ""

    /// Токен Kodik API (необязательно — если вставить, для всех аниме откроются сразу все озвучки: AniDub, AniLibria, Студийная Банда, Dream Cast и др.).
    static let kodikApiToken: String = ""

    /// Твой GitHub-репозиторий для приёма репортов из плеера (формат: "твой_логин/KinoStream").
    static let developerGithubRepo: String = ""

    /// GitHub Token с правом "Issues: Read and Write" для отправки репортов.
    static let developerGithubToken: String = ""

    // =========================================================================
    // 👇 ВСТРОЕННЫЕ РАБОЧИЕ ИСТОЧНИКИ ДЛЯ КОНКРЕТНЫХ СЕРИАЛОВ 👇
    // Ссылки уже прописаны в коде и работают сразу, без ручной настройки.
    // Пользователь при желании может заменить шаблон в Настройках.
    // =========================================================================

    /// «Бесстыжие»: страница серии сайта-обёртки, плеер внутри — datavex.
    static let defaultShamelessSiteTemplate = "https://shameless-series.ru/{season}-sezon-{episode}-seriya"

    /// «Декстер» (2006, Kinopoisk ID 277537): nextembed-плеер со всеми 9 сезонами.
    static let defaultDexterSiteTemplate = "https://api.nextembed.ws/embed/kp/277537?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Гарри Поттер» (HBO, 2026, Kinopoisk ID 4324441 / IMDB tt13918446).
    static let defaultHarryPotterHboSiteTemplate = "https://api.nextembed.ws/embed/kp/4324441?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Слово пацана. Кровь на асфальте» (Kinopoisk ID 5304403): nextembed-плеер, 1 сезон / 9 серий.
    static let defaultSlovoPatsanaSiteTemplate = "https://api.nextembed.ws/embed/kp/5304403?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Кухня» (Kinopoisk ID 687595): 6 сезонов по 20 серий.
    static let defaultKuhnyaSiteTemplate = "https://api.nextembed.ws/embed/kp/687595?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Кухня. Война за отель» (Kinopoisk ID 1291108).
    static let defaultKuhnyaHotelSiteTemplate = "https://api.nextembed.ws/embed/kp/1291108?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Отель Элеон» (Kinopoisk ID 988784).
    static let defaultHotelEleonSiteTemplate = "https://api.nextembed.ws/embed/kp/988784?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Обитель тьмы» (2018, Kinopoisk ID 1063128).
    static let defaultObitelTmySiteTemplate = "https://api.nextembed.ws/embed/kp/1063128?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Иллюзия обмана» (2013, Kinopoisk ID 522892) и «Иллюзия обмана 2» (2016, Kinopoisk ID 786958).
    static let defaultIllusion1SiteTemplate = "https://api.nextembed.ws/embed/kp/522892?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"
    static let defaultIllusion2SiteTemplate = "https://api.nextembed.ws/embed/kp/786958?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// Исключения, чтобы спин-оффы «Декстера» не открывали сериал 2006 года.
    static let dexterExcludedKeywords = [
        "первородный", "original sin", "new blood", "новая кровь", "воскрешение", "resurrection"
    ]

    static let titleSiteOverrides: [TitleSiteOverride] = [
        TitleSiteOverride(
            keywords: ["бесстыжие", "shameless"],
            siteName: "Сайт Бесстыжие",
            urlTemplate: defaultShamelessSiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["декстер", "dexter"],
            excludedKeywords: dexterExcludedKeywords,
            siteName: "Сайт Декстер",
            urlTemplate: defaultDexterSiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["гарри поттер", "harry potter"],
            excludedKeywords: [
                "2001", "2002", "2004", "2005", "2007", "2009", "2010", "2011",
                "тайная комната", "узник азкабана", "кубок огня", "орден феникса",
                "принц-полукровка", "дары смерти", "20 лет спустя", "возвращение в хогвартс",
                "chamber of secrets", "prisoner of azkaban", "goblet of fire",
                "order of the phoenix", "half-blood prince", "deathly hallows",
                "турнир факультетов", "wizards of baking"
            ],
            siteName: "Гарри Поттер HBO (онлайн)",
            urlTemplate: defaultHarryPotterHboSiteTemplate
        ),
        TitleSiteOverride(
            keywords: [
                "слово пацана", "кровь на асфальте", "слово мальчика",
                "the boy's word", "blood on the asphalt", "slovo patsana"
            ],
            siteName: "Слово пацана (онлайн)",
            urlTemplate: defaultSlovoPatsanaSiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["кухня. война за отель", "война за отель"],
            siteName: "Кухня: Война за отель (онлайн)",
            urlTemplate: defaultKuhnyaHotelSiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["кухня", "kuhnya"],
            excludedKeywords: ["война за отель", "последняя битва", "в париже", "адская", "дьявольская", "мама"],
            siteName: "Кухня (онлайн)",
            urlTemplate: defaultKuhnyaSiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["отель элеон", "hotel eleon"],
            siteName: "Отель Элеон (онлайн)",
            urlTemplate: defaultHotelEleonSiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["обитель тьмы"],
            siteName: "Обитель тьмы (онлайн)",
            urlTemplate: defaultObitelTmySiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["иллюзия обмана 2", "now you see me 2"],
            siteName: "Иллюзия обмана 2 (онлайн)",
            urlTemplate: defaultIllusion2SiteTemplate
        ),
        TitleSiteOverride(
            keywords: ["иллюзия обмана", "now you see me"],
            excludedKeywords: ["2", "3", "обзор", "трейлер"],
            siteName: "Иллюзия обмана (онлайн)",
            urlTemplate: defaultIllusion1SiteTemplate
        )
    ]

    /// Прямые .m3u8 / .mp4 потоки.
    static let directMovies: [DirectLegalMovie] = []
}
