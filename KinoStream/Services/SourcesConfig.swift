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

    /// «Декстер» (2006, Kinopoisk ID 277537): datavex-плеер со всеми 9 сезонами.
    static let defaultDexterSiteTemplate = "https://api.datavex.ws/embed/kp/277537?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    /// «Слово пацана. Кровь на асфальте» (Kinopoisk ID 5304403): datavex-плеер, 1 сезон / 9 серий.
    static let defaultSlovoPatsanaSiteTemplate = "https://api.datavex.ws/embed/kp/5304403?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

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
            keywords: [
                "слово пацана", "кровь на асфальте", "слово мальчика",
                "the boy's word", "blood on the asphalt", "slovo patsana"
            ],
            siteName: "Слово пацана (онлайн)",
            urlTemplate: defaultSlovoPatsanaSiteTemplate
        )
    ]

    /// Прямые .m3u8 / .mp4 потоки.
    static let directMovies: [DirectLegalMovie] = []
}
