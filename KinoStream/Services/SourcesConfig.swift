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
    let siteName: String         // Название источника в плеере
    let urlTemplate: String      // Шаблон URL с {season} и {episode}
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
    // 👇 ОТДЕЛЬНЫЕ САЙТЫ ДЛЯ КОНКРЕТНЫХ СЕРИАЛОВ (НАПРИМЕР, БЕССТЫЖИЕ) 👇
    // Вставь рабочий адрес сайта для «Бесстыжих» вместо пустой строки
    // (либо просто впиши его прямо на iPhone в Настройках -> Сайт для «Бесстыжих»).
    // Пример: "https://твой-сайт.ru/{season}-sezon/{episode}-seriya.html"
    // =========================================================================
    static let titleSiteOverrides: [TitleSiteOverride] = [
        TitleSiteOverride(
            keywords: ["бесстыжие", "shameless"],
            siteName: "Сайт Бесстыжие",
            urlTemplate: ""
        )
    ]

    /// Прямые .m3u8 / .mp4 потоки.
    static let directMovies: [DirectLegalMovie] = []
}