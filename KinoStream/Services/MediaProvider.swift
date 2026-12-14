import Foundation
import Observation

protocol MediaProvider: Sendable {
    var name: String { get }
    func featured() async throws -> [MediaSearchResult]
    func search(query: String) async throws -> [MediaSearchResult]
    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption]
}

enum HomeCategory: String, CaseIterable, Identifiable {
    case movies = "Фильмы"
    case series = "Сериалы"
    case anime = "Аниме"

    var id: String { rawValue }
}

struct MediaShelf: Identifiable, Hashable {
    let id: String
    let title: String
    let items: [MediaSearchResult]
}

@Observable
final class SearchAggregator {
    static let shared = SearchAggregator()

    var results: [MediaSearchResult] = []
    var featuredItems: [MediaSearchResult] = []
    var isSearching = false

    var movieShelves: [MediaShelf] = []
    var seriesShelves: [MediaShelf] = []
    var animeShelves: [MediaShelf] = []
    var loadingCategories: Set<HomeCategory> = []

    private var animeEpisodeCounts: [String: Int] = [:]

    private var tmdbKey: String {
        PlayerSettings.shared.effectiveTMDBKey
    }

    private var useTMDB: Bool {
        !tmdbKey.isEmpty
    }

    func shelves(for category: HomeCategory) -> [MediaShelf] {
        switch category {
        case .movies: return movieShelves
        case .series: return seriesShelves
        case .anime: return animeShelves
        }
    }

    func isLoading(_ category: HomeCategory) -> Bool {
        loadingCategories.contains(category)
    }

    @MainActor
    func reloadAllCategories() async {
        movieShelves = []
        seriesShelves = []
        animeShelves = []
        featuredItems = []
        await loadHomeCategory(.movies)
    }

    @MainActor
    func loadFeatured() async {
        await loadHomeCategory(.movies)
    }

    @MainActor
    func loadHomeCategory(_ category: HomeCategory) async {
        guard shelves(for: category).isEmpty, !loadingCategories.contains(category) else { return }
        loadingCategories.insert(category)

        switch category {
        case .movies:
            let loaded = await loadMovieShelves()
            movieShelves = loaded
            if featuredItems.isEmpty, let firstShelf = loaded.first {
                featuredItems = firstShelf.items
            }
        case .series:
            let loaded = await loadSeriesShelves()
            seriesShelves = loaded
        case .anime:
            let (loaded, epCounts) = await loadAnimeShelves()
            animeShelves = loaded
            for (k, v) in epCounts { animeEpisodeCounts[k] = v }
        }

        loadingCategories.remove(category)
    }

    // MARK: - Подборки по поджанрам

    private func loadMovieShelves() async -> [MediaShelf] {
        if useTMDB {
            let specs: [(id: String, title: String, genreId: Int?)] = [
                ("m_pop", "Популярные фильмы", nil),
                ("m_action", "Боевики", 28),
                ("m_scifi", "Фантастика", 878),
                ("m_comedy", "Комедии", 35),
                ("m_thriller", "Триллеры", 53),
                ("m_drama", "Драмы", 18)
            ]
            let tmdbShelves = await fetchTMDBShelves(mediaType: "movie", specs: specs)
            if !tmdbShelves.isEmpty {
                return tmdbShelves
            }
        }

        let specs: [(id: String, title: String, query: String)] = [
            ("m_pop", "Популярные фильмы", "2024"),
            ("m_action", "Боевики", "боевик"),
            ("m_scifi", "Фантастика", "фантастика"),
            ("m_comedy", "Комедии", "комедия"),
            ("m_thriller", "Триллеры", "триллер"),
            ("m_drama", "Драмы", "драма")
        ]

        var shelves: [MediaShelf] = []
        for spec in specs {
            let items = (try? await ITunesCatalogClient.search(query: spec.query, limit: 15)) ?? []
            if !items.isEmpty {
                shelves.append(MediaShelf(id: spec.id, title: spec.title, items: items))
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return shelves
    }

    private func loadSeriesShelves() async -> [MediaShelf] {
        if useTMDB {
            let specs: [(id: String, title: String, genreId: Int?)] = [
                ("s_pop", "Популярные сериалы", nil),
                ("s_crime", "Криминал", 80),
                ("s_drama", "Драмы", 18),
                ("s_scifi", "Фантастика и фэнтези", 10765),
                ("s_comedy", "Комедии", 35),
                ("s_mystery", "Детективы", 9648)
            ]
            let tmdbShelves = await fetchTMDBShelves(mediaType: "tv", specs: specs)
            if !tmdbShelves.isEmpty {
                return tmdbShelves
            }
        }

        let allShows = (try? await TVMazeClient.fetchTopCatalog()) ?? []
        guard !allShows.isEmpty else { return [] }

        let specs: [(id: String, title: String, matchGenres: [String])] = [
            ("s_pop", "Популярные сериалы", []),
            ("s_crime", "Криминал и триллеры", ["криминал", "триллер"]),
            ("s_drama", "Драмы", ["драма"]),
            ("s_scifi", "Фантастика и фэнтези", ["фантастика", "фэнтези"]),
            ("s_comedy", "Комедии", ["комедия"]),
            ("s_action", "Боевики и приключения", ["боевик", "приключения"])
        ]

        var shelves: [MediaShelf] = []
        for spec in specs {
            let filtered: [MediaSearchResult]
            if spec.matchGenres.isEmpty {
                filtered = Array(allShows.prefix(15))
            } else {
                filtered = Array(allShows.filter { item in
                    spec.matchGenres.contains { item.genre.localizedCaseInsensitiveContains($0) }
                }.prefix(15))
            }
            if !filtered.isEmpty {
                shelves.append(MediaShelf(id: spec.id, title: spec.title, items: filtered))
            }
        }
        return shelves
    }

    private func loadAnimeShelves() async -> ([MediaShelf], [String: Int]) {
        let specs: [(id: String, title: String, genreId: Int?)] = [
            ("a_pop", "Популярное аниме", nil),
            ("a_action", "Экшен", 1),
            ("a_fantasy", "Фэнтези", 10),
            ("a_comedy", "Комедия", 4),
            ("a_drama", "Драма", 8),
            ("a_romance", "Романтика", 22)
        ]

        var ordered: [(Int, MediaShelf)] = []
        var counts: [String: Int] = [:]

        await withTaskGroup(of: (Int, MediaShelf?, [String: Int]).self) { group in
            for (idx, spec) in specs.enumerated() {
                group.addTask {
                    let (items, eps) = (try? await ShikimoriClient.fetchByGenre(genreId: spec.genreId)) ?? ([], [:])
                    guard !items.isEmpty else { return (idx, nil, eps) }
                    return (idx, MediaShelf(id: spec.id, title: spec.title, items: items), eps)
                }
            }
            for await (idx, shelf, eps) in group {
                for (k, v) in eps { counts[k] = v }
                if let shelf { ordered.append((idx, shelf)) }
            }
        }

        return (ordered.sorted { $0.0 < $1.0 }.map(\.1), counts)
    }

    private func fetchTMDBShelves(
        mediaType: String,
        specs: [(id: String, title: String, genreId: Int?)]
    ) async -> [MediaShelf] {
        let key = tmdbKey
        var ordered: [(Int, MediaShelf)] = []

        await withTaskGroup(of: (Int, MediaShelf?).self) { group in
            for (idx, spec) in specs.enumerated() {
                group.addTask {
                    let items = (try? await TMDBClient.discover(mediaType: mediaType, genreId: spec.genreId, apiKey: key)) ?? []
                    guard !items.isEmpty else { return (idx, nil) }
                    return (idx, MediaShelf(id: spec.id, title: spec.title, items: items))
                }
            }
            for await (idx, shelf) in group {
                if let shelf { ordered.append((idx, shelf)) }
            }
        }
        return ordered.sorted { $0.0 < $1.0 }.map(\.1)
    }

    // MARK: - Единый поиск

    @MainActor
    func searchAll(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            return
        }

        isSearching = true
        results = []

        var found: [MediaSearchResult] = SourcesConfig.directMovies
            .filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
            .map { $0.toMediaSearchResult() }

        let key = tmdbKey
        let hasTMDB = !key.isEmpty

        await withTaskGroup(of: ([MediaSearchResult], [String: Int]).self) { group in
            group.addTask {
                (try? await ShikimoriClient.search(query: trimmed)) ?? ([], [:])
            }

            if hasTMDB {
                group.addTask {
                    let tmdbItems = (try? await TMDBClient.search(query: trimmed, apiKey: key)) ?? []
                    if !tmdbItems.isEmpty {
                        return (tmdbItems, [:])
                    }
                    async let movies = (try? await ITunesCatalogClient.search(query: trimmed, limit: 20)) ?? []
                    async let shows = (try? await TVMazeClient.searchRussianFriendly(query: trimmed)) ?? []
                    return (await movies + shows, [:])
                }
            } else {
                group.addTask {
                    let items = (try? await TVMazeClient.searchRussianFriendly(query: trimmed)) ?? []
                    return (items, [:])
                }
                group.addTask {
                    let items = (try? await ITunesCatalogClient.search(query: trimmed, limit: 20)) ?? []
                    return (items, [:])
                }
            }

            for await (batch, epCounts) in group {
                found.append(contentsOf: batch)
                for (k, v) in epCounts { animeEpisodeCounts[k] = v }
            }
        }

        var seen = Set<String>()
        results = found.filter { seen.insert($0.normalizedKey).inserted }
        isSearching = false
    }

    @MainActor
    func fetchAllSources(for normalizedKey: String, title: String) async -> [MediaSearchResult] {
        []
    }

    @MainActor
    func fetchVoiceovers(for item: MediaSearchResult) async -> [VoiceoverOption] {
        if let direct = SourcesConfig.directMovies.first(where: { "direct_\($0.id)" == item.normalizedKey }),
           let url = URL(string: direct.streamURL) {
            return [
                VoiceoverOption(
                    id: "direct_\(direct.id)",
                    name: direct.voiceoverName,
                    seasons: [
                        SeasonOption(id: 1, episodes: [
                            EpisodeOption(
                                id: 1,
                                title: direct.title,
                                durationMinutes: 90,
                                streamURL: url,
                                isDirectStream: true,
                                previewURL: item.backdropURL ?? item.posterURL
                            )
                        ])
                    ]
                )
            ]
        }

        let rawSeasons = await loadSeasonsStructure(for: item)
        let isAnime = item.normalizedKey.hasPrefix("shiki_")
        let voiceoverNames = isAnime
            ? ["AniLibria (Нативный HLS)", "AniDub", "Студийная Банда", "Dream Cast", "JAM", "Субтитры"]
            : ["Дубляж", "Русская озвучка", "Субтитры", "Оригинал"]

        let placeholderURL = URL(string: "https://rutube.ru")!

        return voiceoverNames.map { voName in
            let seasons: [SeasonOption] = rawSeasons.map { seasonData in
                let episodes: [EpisodeOption] = seasonData.episodes.map { ep in
                    EpisodeOption(
                        id: ep.number,
                        title: ep.title,
                        durationMinutes: ep.duration,
                        streamURL: placeholderURL,
                        isDirectStream: false,
                        previewURL: ep.previewURL
                    )
                }
                return SeasonOption(id: seasonData.seasonNumber, episodes: episodes)
            }
            return VoiceoverOption(id: "auto_\(voName)", name: voName, seasons: seasons)
        }
    }

    private struct RawEpisodeInfo {
        let number: Int
        let title: String
        let duration: Int
        let previewURL: URL?
    }

    private struct RawSeasonData {
        let seasonNumber: Int
        let episodes: [RawEpisodeInfo]
    }

    private func loadSeasonsStructure(for item: MediaSearchResult) async -> [RawSeasonData] {
        let fallbackPreview = item.backdropURL ?? item.posterURL

        guard item.isSeries else {
            return [RawSeasonData(
                seasonNumber: 1,
                episodes: [RawEpisodeInfo(number: 1, title: item.title, duration: 110, previewURL: fallbackPreview)]
            )]
        }

        if item.normalizedKey.hasPrefix("shiki_") {
            let count = max(1, animeEpisodeCounts[item.normalizedKey] ?? 12)
            let eps = (1...count).map {
                RawEpisodeInfo(number: $0, title: "Серия \($0)", duration: 24, previewURL: fallbackPreview)
            }
            return [RawSeasonData(seasonNumber: 1, episodes: eps)]
        }

        if item.normalizedKey.hasPrefix("tmdb_tv_"), useTMDB,
           let tvId = Int(item.normalizedKey.replacingOccurrences(of: "tmdb_tv_", with: "")) {
            let detailed = (try? await TMDBClient.fetchSeasonsWithRussianEpisodes(tvId: tvId, apiKey: tmdbKey)) ?? []
            if !detailed.isEmpty {
                return detailed.map { s in
                    RawSeasonData(
                        seasonNumber: s.season,
                        episodes: s.episodes.map {
                            RawEpisodeInfo(number: $0.number, title: $0.title, duration: $0.duration, previewURL: $0.previewURL ?? fallbackPreview)
                        }
                    )
                }
            }
        }

        if item.normalizedKey.hasPrefix("tvmaze_"),
           let showId = Int(item.normalizedKey.replacingOccurrences(of: "tvmaze_", with: "")) {
            let grouped = (try? await TVMazeClient.fetchRussianEpisodes(showId: showId)) ?? []
            if !grouped.isEmpty {
                return grouped.map { s in
                    RawSeasonData(
                        seasonNumber: s.season,
                        episodes: s.episodes.map {
                            RawEpisodeInfo(number: $0.number, title: $0.title, duration: $0.duration, previewURL: $0.previewURL ?? fallbackPreview)
                        }
                    )
                }
            }
        }

        let fallback = (1...10).map {
            RawEpisodeInfo(number: $0, title: "Серия \($0)", duration: 45, previewURL: fallbackPreview)
        }
        return [RawSeasonData(seasonNumber: 1, episodes: fallback)]
    }
}

private extension DirectLegalMovie {
    func toMediaSearchResult() -> MediaSearchResult {
        MediaSearchResult(
            id: "direct_\(id)",
            normalizedKey: "direct_\(id)",
            providerName: "Фильмы",
            title: title,
            originalTitle: title,
            year: year,
            rating: rating,
            genre: genre,
            description: description,
            isSeries: false,
            posterURL: URL(string: posterURL),
            backdropURL: URL(string: posterURL),
            pageURL: URL(string: streamURL) ?? URL(string: "https://example.com")!
        )
    }
}

// MARK: - Автопереводчик на русский и словарь популярных сериалов

private actor TranslationCache {
    static let shared = TranslationCache()
    private var storage: [String: String] = [:]

    func get(_ key: String) -> String? { storage[key] }
    func set(_ key: String, value: String) { storage[key] = value }
}

private enum RussianTextHelper {
    static let genreMap: [String: String] = [
        "drama": "драма", "crime": "криминал", "comedy": "комедия",
        "science-fiction": "фантастика", "sci-fi": "фантастика", "fantasy": "фэнтези",
        "thriller": "триллер", "action": "боевик", "adventure": "приключения",
        "mystery": "детектив", "horror": "ужасы", "romance": "мелодрама",
        "supernatural": "мистика", "war": "военный", "history": "история",
        "family": "семейный", "anime": "аниме", "medical": "медицина",
        "legal": "юридический", "espionage": "шпионский", "music": "музыка", "western": "вестерн"
    ]

    static let knownSeriesRuByEn: [String: String] = [
        "breaking bad": "Во все тяжкие",
        "better call saul": "Лучше звоните Соулу",
        "shameless": "Бесстыжие",
        "game of thrones": "Игра престолов",
        "stranger things": "Очень странные дела",
        "the boys": "Пацаны",
        "peaky blinders": "Острые козырьки",
        "sherlock": "Шерлок",
        "dexter": "Декстер",
        "fargo": "Фарго",
        "house": "Доктор Хаус",
        "the walking dead": "Ходячие мертвецы",
        "prison break": "Побег",
        "lost": "Остаться в живых",
        "friends": "Друзья",
        "the office": "Офис",
        "supernatural": "Сверхъестественное",
        "true detective": "Настоящий детектив",
        "the sopranos": "Клан Сопрано",
        "the wire": "Прослушка",
        "rick and morty": "Рик и Морти",
        "vikings": "Викинги",
        "narcos": "Нарко",
        "black mirror": "Чёрное зеркало",
        "the witcher": "Ведьмак",
        "dark": "Тьма",
        "chernobyl": "Чернобыль",
        "the big bang theory": "Теория большого взрыва",
        "how i met your mother": "Как я встретил вашу маму",
        "mr. robot": "Мистер Робот",
        "gravity falls": "Гравити Фолз",
        "arrow": "Стрела",
        "the flash": "Флэш",
        "gotham": "Готэм",
        "hannibal": "Ганнибал",
        "sons of anarchy": "Сыны анархии",
        "silicon valley": "Кремниевая долина",
        "doctor who": "Доктор Кто",
        "suits": "Форс-мажоры",
        "the 100": "Сотня",
        "the blacklist": "Чёрный список",
        "the mentalist": "Менталист",
        "the vampire diaries": "Дневники вампира",
        "twin peaks": "Твин Пикс",
        "futurama": "Футурама",
        "south park": "Южный Парк",
        "the simpsons": "Симпсоны",
        "scrubs": "Клиника",
        "arcane": "Аркейн",
        "the last of us": "Одни из нас",
        "wednesday": "Уэнсдей",
        "fallout": "Фоллаут",
        "severance": "Разделение"
    ]

    static func translateGenres(_ genres: [String]?) -> String {
        guard let genres, !genres.isEmpty else { return "сериал" }
        return genres.map { genreMap[$0.lowercased()] ?? $0.lowercased() }.joined(separator: ", ")
    }

    static func hasCyrillic(_ text: String) -> Bool {
        text.range(of: "[А-Яа-яЁё]", options: .regularExpression) != nil
    }

    static func knownRussianTitle(for englishTitle: String) -> String? {
        knownSeriesRuByEn[englishTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    static func translateToRussian(_ text: String) async -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hasCyrillic(trimmed) else { return trimmed }

        if let known = knownRussianTitle(for: trimmed) { return known }

        let cacheKey = "ru:\(trimmed)"
        if let cached = await TranslationCache.shared.get(cacheKey) { return cached }

        let translated = await callTranslateAPI(text: trimmed, from: "en", to: "ru", maxChars: 450) ?? trimmed
        await TranslationCache.shared.set(cacheKey, value: translated)
        return translated
    }

    static func translateBatchToRussian(_ titles: [String]) async -> [String] {
        guard !titles.isEmpty else { return [] }
        let joined = titles.joined(separator: "\n")
        let cacheKey = "batch:\(joined)"

        if let cached = await TranslationCache.shared.get(cacheKey) {
            let parts = cached.components(separatedBy: "\n")
            if parts.count == titles.count { return parts }
        }

        if let translated = await callTranslateAPI(text: joined, from: "en", to: "ru", maxChars: 2500) {
            let parts = translated.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == titles.count {
                await TranslationCache.shared.set(cacheKey, value: parts.joined(separator: "\n"))
                return parts
            }
        }
        return titles
    }

    static func translateQueryToEnglish(_ query: String) async -> String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasCyrillic(trimmed) else { return trimmed }

        let lower = trimmed.lowercased()
        if let match = knownSeriesRuByEn.first(where: { $0.value.lowercased() == lower }) {
            return match.key
        }

        let cacheKey = "en:\(lower)"
        if let cached = await TranslationCache.shared.get(cacheKey) { return cached }

        let translated = await callTranslateAPI(text: trimmed, from: "ru", to: "en", maxChars: 200) ?? trimmed
        await TranslationCache.shared.set(cacheKey, value: translated)
        return translated
    }

    private static func callTranslateAPI(text: String, from: String, to: String, maxChars: Int) async -> String? {
        var components = URLComponents(string: "https://translate.googleapis.com/translate_a/single")
        components?.queryItems = [
            URLQueryItem(name: "client", value: "gtx"),
            URLQueryItem(name: "sl", value: from),
            URLQueryItem(name: "tl", value: to),
            URLQueryItem(name: "dt", value: "t"),
            URLQueryItem(name: "q", value: String(text.prefix(maxChars)))
        ]
        guard let url = components?.url else { return nil }

        var req = URLRequest(url: url)
        req.timeoutInterval = 5

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else {
            return nil
        }

        let joined = sentences.compactMap { ($0 as? [Any])?.first as? String }.joined()
        return joined.isEmpty ? nil : joined
    }
}

// MARK: - Shikimori API (Аниме на русском)

private enum ShikimoriClient {
    struct AnimeItem: Decodable {
        let id: Int
        let name: String
        let russian: String?
        let score: String?
        let episodes: Int?
        let episodes_aired: Int?
        let aired_on: String?
        let kind: String?
        let image: ImageInfo?
        struct ImageInfo: Decodable { let original: String?; let preview: String? }
    }

    static func fetchByGenre(genreId: Int?) async throws -> ([MediaSearchResult], [String: Int]) {
        var urlStr = "https://shikimori.one/api/animes?limit=15&order=popularity&status=released"
        if let genreId { urlStr += "&genre=\(genreId)" }
        guard let url = URL(string: urlStr) else { return ([], [:]) }
        return try await fetch(url: url)
    }

    static func search(query: String) async throws -> ([MediaSearchResult], [String: Int]) {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://shikimori.one/api/animes?search=\(encoded)&limit=15&order=popularity") else {
            return ([], [:])
        }
        return try await fetch(url: url)
    }

    private static func fetch(url: URL) async throws -> ([MediaSearchResult], [String: Int]) {
        var req = URLRequest(url: url)
        req.setValue("KinoStreamApp/1.0", forHTTPHeaderField: "User-Agent")

        let (data, _) = try await URLSession.shared.data(for: req)
        let decoded = try JSONDecoder().decode([AnimeItem].self, from: data)

        var results: [MediaSearchResult] = []
        var episodeCounts: [String: Int] = [:]

        for anime in decoded {
            let key = "shiki_\(anime.id)"
            let title = (anime.russian?.isEmpty == false) ? anime.russian! : anime.name
            let year = String((anime.aired_on ?? "").prefix(4))
            let rating = Double(anime.score ?? "") ?? 7.5
            let epCount = max(anime.episodes ?? 0, anime.episodes_aired ?? 0)
            let isSeries = (anime.kind != "movie") && (epCount != 1)

            if epCount > 0 { episodeCounts[key] = epCount }
            let poster = anime.image?.original.flatMap { URL(string: "https://shikimori.one\($0)") }

            results.append(MediaSearchResult(
                id: key,
                normalizedKey: key,
                providerName: "Аниме",
                title: title,
                originalTitle: anime.name,
                year: year.isEmpty ? "—" : year,
                rating: rating,
                genre: "аниме",
                description: "\(title) (\(anime.name)). Эпизодов: \(epCount > 0 ? "\(epCount)" : "выходит").",
                isSeries: isSeries,
                posterURL: poster,
                backdropURL: poster,
                pageURL: URL(string: "https://shikimori.one/animes/\(anime.id)")!
            ))
        }
        return (results, episodeCounts)
    }
}

// MARK: - TVMaze API (HD-обложки original + превью и русские названия серий)

private enum TVMazeClient {
    struct SearchEntry: Decodable { let show: Show }
    struct Show: Decodable {
        let id: Int
        let name: String
        let premiered: String?
        let genres: [String]?
        let summary: String?
        let rating: Rating?
        let image: ImageInfo?
        struct Rating: Decodable { let average: Double? }
        struct ImageInfo: Decodable { let medium: String?; let original: String? }
    }
    struct EpisodeDTO: Decodable {
        let season: Int
        let number: Int?
        let name: String
        let runtime: Int?
        let image: Show.ImageInfo?
    }

    static func fetchTopCatalog() async throws -> [MediaSearchResult] {
        guard let url = URL(string: "https://api.tvmaze.com/shows?page=0") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode([Show].self, from: data)

        let sorted = decoded
            .filter { ($0.rating?.average ?? 0) >= 7.5 && ($0.image?.original != nil || $0.image?.medium != nil) }
            .sorted { lhs, rhs in
                let lKnown = RussianTextHelper.knownRussianTitle(for: lhs.name) != nil
                let rKnown = RussianTextHelper.knownRussianTitle(for: rhs.name) != nil
                if lKnown != rKnown { return lKnown }
                return (lhs.rating?.average ?? 0) > (rhs.rating?.average ?? 0)
            }
            .prefix(50)

        var mapped: [MediaSearchResult] = []
        for show in sorted {
            let ruTitle = RussianTextHelper.knownRussianTitle(for: show.name) ?? show.name
            let cleanSummary = (show.summary ?? "Описание отсутствует.")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let year = String((show.premiered ?? "").prefix(4))
            let hiRes = (show.image?.original ?? show.image?.medium).flatMap { URL(string: $0) }

            mapped.append(MediaSearchResult(
                id: "tvmaze_\(show.id)",
                normalizedKey: "tvmaze_\(show.id)",
                providerName: "Сериалы",
                title: ruTitle,
                originalTitle: show.name,
                year: year.isEmpty ? "—" : year,
                rating: show.rating?.average ?? 7.8,
                genre: RussianTextHelper.translateGenres(show.genres),
                description: cleanSummary,
                isSeries: true,
                posterURL: hiRes,
                backdropURL: hiRes,
                pageURL: URL(string: "https://www.tvmaze.com/shows/\(show.id)")!
            ))
        }
        return mapped
    }

    static func searchRussianFriendly(query: String) async throws -> [MediaSearchResult] {
        let englishQuery = await RussianTextHelper.translateQueryToEnglish(query)
        guard let encoded = englishQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.tvmaze.com/search/shows?q=\(encoded)") else { return [] }

        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode([SearchEntry].self, from: data)
        let topEntries = Array(decoded.prefix(10))

        var localized: [(Int, MediaSearchResult)] = []
        await withTaskGroup(of: (Int, MediaSearchResult).self) { group in
            for (idx, entry) in topEntries.enumerated() {
                group.addTask {
                    let show = entry.show
                    let ruTitle = await RussianTextHelper.translateToRussian(show.name)
                    let cleanSummary = (show.summary ?? "")
                        .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    let ruSummary = cleanSummary.isEmpty
                        ? "Описание отсутствует."
                        : await RussianTextHelper.translateToRussian(cleanSummary)
                    let year = String((show.premiered ?? "").prefix(4))
                    let hiRes = (show.image?.original ?? show.image?.medium).flatMap { URL(string: $0) }

                    let result = MediaSearchResult(
                        id: "tvmaze_\(show.id)",
                        normalizedKey: "tvmaze_\(show.id)",
                        providerName: "Сериалы",
                        title: ruTitle,
                        originalTitle: show.name,
                        year: year.isEmpty ? "—" : year,
                        rating: show.rating?.average ?? 7.4,
                        genre: RussianTextHelper.translateGenres(show.genres),
                        description: ruSummary,
                        isSeries: true,
                        posterURL: hiRes,
                        backdropURL: hiRes,
                        pageURL: URL(string: "https://www.tvmaze.com/shows/\(show.id)")!
                    )
                    return (idx, result)
                }
            }
            for await pair in group { localized.append(pair) }
        }
        return localized.sorted { $0.0 < $1.0 }.map(\.1)
    }

    static func fetchRussianEpisodes(showId: Int) async throws -> [(season: Int, episodes: [(number: Int, title: String, duration: Int, previewURL: URL?)])] {
        guard let url = URL(string: "https://api.tvmaze.com/shows/\(showId)/episodes") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode([EpisodeDTO].self, from: data)

        let grouped = Dictionary(grouping: decoded) { $0.season }
        let sortedSeasons = grouped.keys.sorted()

        var result: [(season: Int, episodes: [(number: Int, title: String, duration: Int, previewURL: URL?)])] = []

        await withTaskGroup(of: (Int, [(number: Int, title: String, duration: Int, previewURL: URL?)]).self) { group in
            for seasonNum in sortedSeasons {
                let rawEps = grouped[seasonNum] ?? []
                group.addTask {
                    let engNames = rawEps.enumerated().map { idx, ep in
                        ep.name.isEmpty ? "Episode \(ep.number ?? (idx + 1))" : ep.name
                    }
                    let ruNames = await RussianTextHelper.translateBatchToRussian(engNames)

                    let mapped = rawEps.enumerated().map { idx, ep in
                        let num = ep.number ?? (idx + 1)
                        let ruTitle = ruNames.indices.contains(idx) && !ruNames[idx].isEmpty
                            ? ruNames[idx]
                            : "Серия \(num)"
                        let preview = (ep.image?.original ?? ep.image?.medium).flatMap { URL(string: $0) }
                        return (number: num, title: ruTitle, duration: ep.runtime ?? 45, previewURL: preview)
                    }
                    return (seasonNum, mapped)
                }
            }
            for await pair in group {
                result.append((season: pair.0, episodes: pair.1))
            }
        }

        return result.sorted { $0.season < $1.season }
    }
}

// MARK: - iTunes API (HD-обложки 1000x1000, регион KZ с русским каталогом + откат на US)

private enum ITunesCatalogClient {
    struct Response: Decodable { let results: [Item] }
    struct Item: Decodable {
        let trackId: Int?
        let collectionId: Int?
        let trackName: String?
        let collectionName: String?
        let artworkUrl100: String?
        let releaseDate: String?
        let primaryGenreName: String?
        let longDescription: String?
        let shortDescription: String?
    }

    static func search(query: String, limit: Int = 20) async throws -> [MediaSearchResult] {
        let kzResults = await fetch(term: query, country: "kz", limit: limit)
        if !kzResults.isEmpty { return kzResults }

        let usResults = await fetch(term: query, country: "us", limit: limit)
        if !usResults.isEmpty { return usResults }

        if RussianTextHelper.hasCyrillic(query) {
            let engQuery = await RussianTextHelper.translateQueryToEnglish(query)
            if engQuery.lowercased() != query.lowercased() {
                return await fetch(term: engQuery, country: "us", limit: limit)
            }
        }
        return []
    }

    private static func fetch(term: String, country: String, limit: Int) async -> [MediaSearchResult] {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "lang", value: "ru_ru"),
            URLQueryItem(name: "media", value: "movie"),
            URLQueryItem(name: "entity", value: "movie"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        guard let url = components?.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue("KinoStreamApp/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return []
        }

        return decoded.results.compactMap { item in
            guard let title = item.trackName ?? item.collectionName else { return nil }
            let rawId = item.trackId ?? item.collectionId ?? title.hashValue
            let year = String((item.releaseDate ?? "").prefix(4))
            let hiResPoster = item.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "1000x1000bb")

            return MediaSearchResult(
                id: "itunes_\(rawId)",
                normalizedKey: "itunes_\(rawId)",
                providerName: "Фильмы",
                title: title,
                originalTitle: title,
                year: year.isEmpty ? "—" : year,
                rating: 7.6,
                genre: (item.primaryGenreName ?? "кино").lowercased(),
                description: item.longDescription ?? item.shortDescription ?? "Описание отсутствует.",
                isSeries: false,
                posterURL: hiResPoster.flatMap { URL(string: $0) },
                backdropURL: hiResPoster.flatMap { URL(string: $0) },
                pageURL: URL(string: "https://rutube.ru")!
            )
        }
    }
}

// MARK: - TMDB API (HD-обложки w780/w1280 + русские названия и превью still_path серий)

private enum TMDBClient {
    struct SearchResponse: Decodable { let results: [Item] }
    struct Item: Decodable {
        let id: Int
        let media_type: String?
        let title: String?
        let name: String?
        let original_title: String?
        let original_name: String?
        let overview: String?
        let poster_path: String?
        let backdrop_path: String?
        let vote_average: Double?
        let release_date: String?
        let first_air_date: String?
    }
    struct TVDetails: Decodable {
        let seasons: [SeasonInfo]?
        struct SeasonInfo: Decodable { let season_number: Int; let episode_count: Int }
    }
    struct SeasonDetails: Decodable {
        let episodes: [EpisodeInfo]?
        struct EpisodeInfo: Decodable {
            let episode_number: Int
            let name: String?
            let runtime: Int?
            let still_path: String?
        }
    }

    static func discover(mediaType: String, genreId: Int?, apiKey: String) async throws -> [MediaSearchResult] {
        var urlStr = "https://api.themoviedb.org/3/discover/\(mediaType)?api_key=\(apiKey)&language=ru-RU&sort_by=popularity.desc&vote_count.gte=100"
        if let genreId { urlStr += "&with_genres=\(genreId)" }
        guard let url = URL(string: urlStr) else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        return mapItems(decoded.results, forcedType: mediaType)
    }

    static func search(query: String, apiKey: String) async throws -> [MediaSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.themoviedb.org/3/search/multi?api_key=\(apiKey)&language=ru-RU&query=\(encoded)") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        return mapItems(decoded.results, forcedType: nil)
    }

    static func fetchSeasonsWithRussianEpisodes(tvId: Int, apiKey: String) async throws -> [(season: Int, episodes: [(number: Int, title: String, duration: Int, previewURL: URL?)])] {
        guard let tvURL = URL(string: "https://api.themoviedb.org/3/tv/\(tvId)?api_key=\(apiKey)&language=ru-RU") else { return [] }
        let (tvData, _) = try await URLSession.shared.data(from: tvURL)
        let tvDecoded = try JSONDecoder().decode(TVDetails.self, from: tvData)

        let validSeasons = (tvDecoded.seasons ?? []).filter { $0.season_number > 0 && $0.episode_count > 0 }
        var result: [(season: Int, episodes: [(number: Int, title: String, duration: Int, previewURL: URL?)])] = []

        await withTaskGroup(of: (Int, [(number: Int, title: String, duration: Int, previewURL: URL?)]).self) { group in
            for season in validSeasons {
                group.addTask {
                    let sNum = season.season_number
                    guard let sURL = URL(string: "https://api.themoviedb.org/3/tv/\(tvId)/season/\(sNum)?api_key=\(apiKey)&language=ru-RU"),
                          let (sData, _) = try? await URLSession.shared.data(from: sURL),
                          let sDecoded = try? JSONDecoder().decode(SeasonDetails.self, from: sData),
                          let eps = sDecoded.episodes, !eps.isEmpty else {
                        let fallback: [(number: Int, title: String, duration: Int, previewURL: URL?)] =
                            (1...season.episode_count).map { ($0, "Серия \($0)", 45, nil) }
                        return (sNum, fallback)
                    }
                    let mapped = eps.map { ep in
                        let name = (ep.name?.isEmpty == false) ? ep.name! : "Серия \(ep.episode_number)"
                        let preview = ep.still_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") }
                        return (number: ep.episode_number, title: name, duration: ep.runtime ?? 45, previewURL: preview)
                    }
                    return (sNum, mapped)
                }
            }
            for await pair in group {
                result.append((season: pair.0, episodes: pair.1))
            }
        }
        return result.sorted { $0.season < $1.season }
    }

    private static func mapItems(_ items: [Item], forcedType: String?) -> [MediaSearchResult] {
        items.compactMap { item in
            let type = forcedType ?? item.media_type ?? (item.title != nil ? "movie" : "tv")
            guard type == "movie" || type == "tv" else { return nil }
            let title = item.title ?? item.name ?? ""
            guard !title.isEmpty else { return nil }

            let isSeries = (type == "tv")
            let dateStr = item.release_date ?? item.first_air_date ?? ""
            let year = String(dateStr.prefix(4))

            return MediaSearchResult(
                id: "tmdb_\(type)_\(item.id)",
                normalizedKey: "tmdb_\(type)_\(item.id)",
                providerName: isSeries ? "Сериалы" : "Фильмы",
                title: title,
                originalTitle: item.original_title ?? item.original_name ?? title,
                year: year.isEmpty ? "—" : year,
                rating: item.vote_average ?? 7.0,
                genre: isSeries ? "сериал" : "фильм",
                description: (item.overview?.isEmpty == false) ? item.overview! : "Описание отсутствует.",
                isSeries: isSeries,
                posterURL: item.poster_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") },
                backdropURL: item.backdrop_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w1280\($0)") },
                pageURL: URL(string: "https://rutube.ru")!
            )
        }
    }
}