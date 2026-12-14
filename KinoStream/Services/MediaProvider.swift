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

    private var kpKey: String { PlayerSettings.shared.effectiveKinopoiskKey }
    private var tmdbKey: String { PlayerSettings.shared.effectiveTMDBKey }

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

    // MARK: - Подборки фильмов (Kinopoisk -> TMDB -> RuTube Movies -> iTunes -> Встроенный каталог)

    private func loadMovieShelves() async -> [MediaShelf] {
        // 1. Kinopoisk Unofficial API (если введён ключ)
        if !kpKey.isEmpty {
            let specs: [(id: String, title: String, type: String)] = [
                ("kp_m_pop", "Популярные фильмы", "TOP_POPULAR_MOVIES"),
                ("kp_m_top", "Топ 250 фильмов", "TOP_250_MOVIES"),
                ("kp_m_fam", "Семейные", "FAMILY"),
                ("kp_m_com", "Комиксы и блокбастеры", "COMICS_THEME")
            ]
            var kpShelves: [MediaShelf] = []
            for spec in specs {
                let items = (try? await KinopoiskClient.fetchCollection(type: spec.type, apiKey: kpKey)) ?? []
                if !items.isEmpty {
                    kpShelves.append(MediaShelf(id: spec.id, title: spec.title, items: items))
                }
            }
            if !kpShelves.isEmpty { return kpShelves }
        }

        // 2. TMDB (если введён ключ и есть доступ)
        if !tmdbKey.isEmpty {
            let specs: [(id: String, title: String, genreId: Int?)] = [
                ("m_pop", "Популярные фильмы", nil),
                ("m_action", "Боевики", 28),
                ("m_scifi", "Фантастика", 878),
                ("m_comedy", "Комедии", 35),
                ("m_thriller", "Триллеры", 53)
            ]
            let tmdbShelves = await fetchTMDBShelves(mediaType: "movie", specs: specs)
            if !tmdbShelves.isEmpty { return tmdbShelves }
        }

        // 3. Безопасный каталог полнометражных фильмов с RuTube (без VPN и без ключей)
        let rtSpecs: [(id: String, title: String, query: String)] = [
            ("m_pop", "Популярные фильмы", "фильм полностью"),
            ("m_action", "Боевики", "боевик фильм"),
            ("m_scifi", "Фантастика", "фантастика фильм"),
            ("m_comedy", "Комедии", "комедия фильм"),
            ("m_thriller", "Триллеры и драмы", "триллер фильм")
        ]

        var rtShelves: [MediaShelf] = []
        await withTaskGroup(of: (Int, MediaShelf?).self) { group in
            for (idx, spec) in rtSpecs.enumerated() {
                group.addTask {
                    let items = await RuTubeMovieCatalogClient.searchMovies(query: spec.query, limit: 14)
                    guard !items.isEmpty else { return (idx, nil) }
                    return (idx, MediaShelf(id: spec.id, title: spec.title, items: items))
                }
            }
            var ordered: [(Int, MediaShelf)] = []
            for await (idx, shelf) in group {
                if let shelf { ordered.append((idx, shelf)) }
            }
            rtShelves = ordered.sorted { $0.0 < $1.0 }.map(\.1)
        }
        if !rtShelves.isEmpty { return rtShelves }

        // 4. Гарантированный резервный каталог (вкладка «Фильмы» никогда не будет пустой)
        return BuiltInMoviesCatalog.shelves()
    }

    // MARK: - Подборки сериалов

    private func loadSeriesShelves() async -> [MediaShelf] {
        if !kpKey.isEmpty {
            let specs: [(id: String, title: String, type: String)] = [
                ("kp_s_pop", "Популярные сериалы", "POPULAR_SERIES"),
                ("kp_s_top", "Топ 250 сериалов", "TOP_250_TV_SHOWS")
            ]
            var kpShelves: [MediaShelf] = []
            for spec in specs {
                let items = (try? await KinopoiskClient.fetchCollection(type: spec.type, apiKey: kpKey)) ?? []
                if !items.isEmpty {
                    kpShelves.append(MediaShelf(id: spec.id, title: spec.title, items: items))
                }
            }
            if !kpShelves.isEmpty { return kpShelves }
        }

        if !tmdbKey.isEmpty {
            let specs: [(id: String, title: String, genreId: Int?)] = [
                ("s_pop", "Популярные сериалы", nil),
                ("s_crime", "Криминал", 80),
                ("s_drama", "Драмы", 18),
                ("s_scifi", "Фантастика и фэнтези", 10765),
                ("s_comedy", "Комедии", 35)
            ]
            let tmdbShelves = await fetchTMDBShelves(mediaType: "tv", specs: specs)
            if !tmdbShelves.isEmpty { return tmdbShelves }
        }

        let allShows = (try? await TVMazeClient.fetchTopCatalog()) ?? []
        guard !allShows.isEmpty else { return [] }

        let specs: [(id: String, title: String, matchGenres: [String])] = [
            ("s_pop", "Популярные сериалы", []),
            ("s_crime", "Криминал и триллеры", ["криминал", "триллер"]),
            ("s_drama", "Драмы", ["драма"]),
            ("s_scifi", "Фантастика и фэнтези", ["фантастика", "фэнтези"]),
            ("s_comedy", "Комедии", ["комедия"])
        ]

        var shelves: [MediaShelf] = []
        for spec in specs {
            let filtered: [MediaSearchResult] = spec.matchGenres.isEmpty
                ? Array(allShows.prefix(15))
                : Array(allShows.filter { item in
                    spec.matchGenres.contains { item.genre.localizedCaseInsensitiveContains($0) }
                }.prefix(15))
            if !filtered.isEmpty {
                shelves.append(MediaShelf(id: spec.id, title: spec.title, items: filtered))
            }
        }
        return shelves
    }

    // MARK: - Подборки аниме (AniLibria API v1 — без VPN)

    private func loadAnimeShelves() async -> ([MediaShelf], [String: Int]) {
        let (allReleases, counts) = (try? await AniLibriaCatalogClient.fetchLatestAndPopular()) ?? ([], [:])
        guard !allReleases.isEmpty else { return ([], [:]) }

        let specs: [(id: String, title: String, matchGenres: [String])] = [
            ("a_pop", "Новое и популярное аниме", []),
            ("a_action", "Экшен и приключения", ["экшен", "приключения", "сёнэн"]),
            ("a_fantasy", "Фэнтези и исекай", ["фэнтези", "магия", "исэкай"]),
            ("a_comedy", "Комедия и повседневность", ["комедия", "повседневность"]),
            ("a_drama", "Драма и романтика", ["драма", "романтика"])
        ]

        var shelves: [MediaShelf] = []
        for spec in specs {
            let filtered: [MediaSearchResult] = spec.matchGenres.isEmpty
                ? Array(allReleases.prefix(16))
                : Array(allReleases.filter { item in
                    spec.matchGenres.contains { item.genre.localizedCaseInsensitiveContains($0) }
                }.prefix(16))
            if !filtered.isEmpty {
                shelves.append(MediaShelf(id: spec.id, title: spec.title, items: filtered))
            }
        }
        return (shelves, counts)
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

    // MARK: - Единый поиск (Фильмы + Сериалы + Аниме)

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

        // Локальный поиск по встроенным фильмам
        found.append(contentsOf: BuiltInMoviesCatalog.search(query: trimmed))

        let currentKPKey = kpKey
        let currentTMDBKey = tmdbKey

        await withTaskGroup(of: ([MediaSearchResult], [String: Int]).self) { group in
            // 1. Фильмы на RuTube (работает всегда без VPN)
            group.addTask {
                let items = await RuTubeMovieCatalogClient.searchMovies(query: "\(trimmed) фильм", limit: 15)
                return (items, [:])
            }

            // 2. Аниме через AniLibria (без VPN)
            group.addTask {
                (try? await AniLibriaCatalogClient.search(query: trimmed)) ?? ([], [:])
            }

            // 3. Фильмы и сериалы через Kinopoisk (если есть ключ)
            if !currentKPKey.isEmpty {
                group.addTask {
                    let items = (try? await KinopoiskClient.search(query: trimmed, apiKey: currentKPKey)) ?? []
                    return (items, [:])
                }
            }

            // 4. TMDB (если есть ключ)
            if !currentTMDBKey.isEmpty {
                group.addTask {
                    let items = (try? await TMDBClient.search(query: trimmed, apiKey: currentTMDBKey)) ?? []
                    return (items, [:])
                }
            }

            // 5. Сериалы через TVMaze (если нет Кинопоиска)
            if currentKPKey.isEmpty {
                group.addTask {
                    let items = (try? await TVMazeClient.searchRussianFriendly(query: trimmed)) ?? []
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
        let isAnime = item.normalizedKey.hasPrefix("anilibria_") || item.normalizedKey.hasPrefix("shiki_") || item.genre.lowercased().contains("аниме")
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
                        streamURL: ep.directURL ?? placeholderURL,
                        isDirectStream: ep.directURL != nil,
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
        var directURL: URL? = nil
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

        if item.normalizedKey.hasPrefix("anilibria_"),
           let releaseId = Int(item.normalizedKey.replacingOccurrences(of: "anilibria_", with: "")) {
            let eps = (try? await AniLibriaCatalogClient.fetchEpisodes(releaseId: releaseId)) ?? []
            if !eps.isEmpty {
                let mapped = eps.map {
                    RawEpisodeInfo(
                        number: $0.number,
                        title: $0.title,
                        duration: $0.duration,
                        previewURL: $0.previewURL ?? fallbackPreview,
                        directURL: $0.streamURL
                    )
                }
                return [RawSeasonData(seasonNumber: 1, episodes: mapped)]
            }
        }

        if item.normalizedKey.hasPrefix("tmdb_tv_"), !tmdbKey.isEmpty,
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

        let count = max(8, animeEpisodeCounts[item.normalizedKey] ?? 10)
        let fallback = (1...count).map {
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

// MARK: - Безопасный каталог фильмов RuTube (JSONSerialization — никогда не падает)

private enum RuTubeMovieCatalogClient {
    private static let junk = [
        "реакция", "обзор", "трейлер", "тизер", "нарезка", "моменты",
        "прохождение", "геймплей", "майнкрафт", "роблокс", "гта", "манга",
        "серия", "сезон", "выпуск", "шоу", "подкаст", "интервью", "стрим"
    ]

    static func searchMovies(query: String, limit: Int = 15) async -> [MediaSearchResult] {
        var components = URLComponents(string: "https://rutube.ru/api/search/video/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { return [] }

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else {
            return []
        }

        var items: [MediaSearchResult] = []
        for dict in results {
            guard let title = dict["title"] as? String, !title.isEmpty else { continue }
            let idStr: String
            if let s = dict["id"] as? String { idStr = s }
            else if let n = dict["id"] as? Int { idStr = "\(n)" }
            else { continue }

            let dur: Int
            if let d = dict["duration"] as? Int { dur = d }
            else if let d = dict["duration"] as? Double { dur = Int(d) }
            else { dur = 0 }

            // Только полнометражные фильмы (от 55 до 240 минут)
            guard dur >= 3300 && dur <= 14400 else { continue }

            let lower = title.lowercased()
            if junk.contains(where: { lower.contains($0) }) { continue }

            let embedStr = (dict["embed_url"] as? String) ?? "https://rutube.ru/play/embed/\(idStr)"
            guard let embedURL = URL(string: embedStr) else { continue }

            let thumbStr = dict["thumbnail_url"] as? String
            let thumbURL = thumbStr.flatMap { URL(string: $0) }
            let desc = (dict["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)

            items.append(
                MediaSearchResult(
                    id: "rtmovie_\(idStr)",
                    normalizedKey: "rtmovie_\(idStr)",
                    providerName: "Фильмы",
                    title: title,
                    originalTitle: title,
                    year: "\(dur / 60) мин",
                    rating: 7.5,
                    genre: "фильм",
                    description: (desc?.isEmpty == false) ? desc! : "Полнометражный фильм.",
                    isSeries: false,
                    posterURL: thumbURL,
                    backdropURL: thumbURL,
                    pageURL: embedURL
                )
            )
            if items.count >= limit { break }
        }

        return items
    }
}

// MARK: - Встроенный резервный каталог фильмов (на случай сбоя API)

private enum BuiltInMoviesCatalog {
    static let allMovies: [MediaSearchResult] = [
        make("m1", "Интерстеллар", "Interstellar", "2014", 8.6, "фантастика, драма", "Когда засуха приводит человечество к продовольственному кризису, коллектив исследователей отправляется сквозь червоточину в поисках нового дома."),
        make("m2", "Начало", "Inception", "2010", 8.7, "фантастика, триллер", "Кобб — талантливый вор, лучший в искусстве извлечения секретов из глубин подсознания во время сна."),
        make("m3", "Дюна", "Dune", "2021", 7.7, "фантастика, приключения", "Наследник знаменитого дома Атрейдесов отправляется на самую опасную планету во Вселенной — Арракис."),
        make("m4", "Бойцовский клуб", "Fight Club", "1999", 8.7, "триллер, драма", "Сотрудник страховой компании страдает от бессонницы и знакомится с харизматичным продавцом мыла Тайлером Дёрденом."),
        make("m5", "Джон Уик", "John Wick", "2014", 7.4, "боевик, триллер", "Бывший наёмный убийца возвращается в криминальный мир ради мести."),
        make("m6", "Джентльмены", "The Gentlemen", "2019", 8.5, "криминал, комедия, боевик", "Талантливый выпускник Оксфорда решает продать свою прибыльную империю в Лондоне."),
        make("m7", "1+1", "Intouchables", "2011", 8.8, "драма, комедия", "Пострадав в результате несчастного случая, богатый аристократ нанимает в помощники парня из пригорода."),
        make("m8", "Остров проклятых", "Shutter Island", "2009", 8.5, "триллер, детектив", "Два судебных пристава отправляются на остров в лечебницу для умалишённых преступников, чтобы расследовать исчезновение пациентки."),
        make("m9", "Матрица", "The Matrix", "1999", 8.5, "фантастика, боевик", "Хакер Нео узнаёт, что реальный мир — лишь компьютерная симуляция."),
        make("m10", "Волк с Уолл-стрит", "The Wolf of Wall Street", "2013", 8.0, "комедия, драма, криминал", "История стремительного взлёта и падения нью-йоркского брокера Джордана Белфорта."),
        make("m11", "Тёмный рыцарь", "The Dark Knight", "2008", 8.5, "боевик, триллер", "Бэтмен сталкивается с новым противником — гениальным и беспощадным Джокером."),
        make("m12", "Зелёная книга", "Green Book", "2018", 8.4, "драма, комедия", "Вышибала Тони Болтун становится водителем знаменитого пианиста в турне по югу США.")
    ]

    static func shelves() -> [MediaShelf] {
        [
            MediaShelf(id: "bi_pop", title: "Популярные фильмы", items: allMovies),
            MediaShelf(id: "bi_scifi", title: "Фантастика", items: allMovies.filter { $0.genre.contains("фантастика") }),
            MediaShelf(id: "bi_action", title: "Боевики и криминал", items: allMovies.filter { $0.genre.contains("боевик") || $0.genre.contains("криминал") }),
            MediaShelf(id: "bi_comedy", title: "Комедии и драмы", items: allMovies.filter { $0.genre.contains("комедия") || $0.genre.contains("драма") })
        ].filter { !$0.items.isEmpty }
    }

    static func search(query: String) -> [MediaSearchResult] {
        allMovies.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.originalTitle.localizedCaseInsensitiveContains(query)
        }
    }

    private static func make(_ id: String, _ title: String, _ orig: String, _ year: String, _ rating: Double, _ genre: String, _ desc: String) -> MediaSearchResult {
        MediaSearchResult(
            id: "builtin_\(id)",
            normalizedKey: "builtin_\(id)",
            providerName: "Фильмы",
            title: title,
            originalTitle: orig,
            year: year,
            rating: rating,
            genre: genre,
            description: desc,
            isSeries: false,
            posterURL: nil,
            backdropURL: nil,
            pageURL: URL(string: "https://rutube.ru")!
        )
    }
}

// MARK: - AniLibria API v1 (Аниме без VPN)

private enum AniLibriaCatalogClient {
    struct CatalogResponse: Decodable { let data: [Release]? }
    struct Release: Decodable {
        let id: Int
        let name: NameInfo?
        let year: Int?
        let description: String?
        let episodes_total: Int?
        let poster: PosterInfo?
        let genres: [GenreInfo]?
        let episodes: [EpisodeDTO]?

        struct NameInfo: Decodable { let main: String?; let english: String? }
        struct PosterInfo: Decodable {
            let src: String?
            let optimized: Optimized?
            struct Optimized: Decodable { let src: String? }
        }
        struct GenreInfo: Decodable { let name: String? }
        struct EpisodeDTO: Decodable {
            let ordinal: Double?
            let sort_order: Int?
            let name: String?
            let duration: Int?
            let hls_1080: String?
            let hls_720: String?
            let hls_480: String?
            let preview: PosterInfo?
        }
    }

    static func fetchLatestAndPopular() async throws -> ([MediaSearchResult], [String: Int]) {
        guard let url = URL(string: "https://anilibria.top/api/v1/anime/catalog/releases?limit=40&page=1") else {
            return ([], [:])
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let (data, _) = try await URLSession.shared.data(for: req)
        let decoded = try JSONDecoder().decode(CatalogResponse.self, from: data)
        return mapReleases(decoded.data ?? [])
    }

    static func search(query: String) async throws -> ([MediaSearchResult], [String: Int]) {
        var components = URLComponents(string: "https://anilibria.top/api/v1/app/search/releases")
        components?.queryItems = [URLQueryItem(name: "query", value: query)]
        guard let url = components?.url else { return ([], [:]) }

        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let (data, _) = try await URLSession.shared.data(for: req)
        let decoded = try JSONDecoder().decode([Release].self, from: data)
        return mapReleases(decoded)
    }

    static func fetchEpisodes(releaseId: Int) async throws -> [(number: Int, title: String, duration: Int, previewURL: URL?, streamURL: URL?)] {
        guard let url = URL(string: "https://anilibria.top/api/v1/anime/releases/\(releaseId)") else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        let (data, _) = try await URLSession.shared.data(for: req)
        let detail = try JSONDecoder().decode(Release.self, from: data)

        return (detail.episodes ?? []).enumerated().map { idx, ep in
            let num = ep.ordinal.map { Int($0) } ?? ep.sort_order ?? (idx + 1)
            let title = (ep.name?.isEmpty == false) ? ep.name! : "Серия \(num)"
            let mins = max(1, (ep.duration ?? 1440) / 60)
            let preview = buildImageURL(ep.preview?.optimized?.src ?? ep.preview?.src)
            let streamStr = ep.hls_1080 ?? ep.hls_720 ?? ep.hls_480
            let stream = streamStr.flatMap { URL(string: $0) }
            return (number: num, title: title, duration: mins, previewURL: preview, streamURL: stream)
        }
    }

    private static func mapReleases(_ releases: [Release]) -> ([MediaSearchResult], [String: Int]) {
        var items: [MediaSearchResult] = []
        var counts: [String: Int] = [:]

        for rel in releases {
            let key = "anilibria_\(rel.id)"
            let title = (rel.name?.main?.isEmpty == false) ? rel.name!.main! : (rel.name?.english ?? "Аниме")
            let orig = rel.name?.english ?? title
            let year = rel.year.map { "\($0)" } ?? "—"
            let epCount = rel.episodes_total ?? 12
            counts[key] = epCount

            let genreNames = (rel.genres ?? []).compactMap(\.name).map { $0.lowercased() }
            let genreStr = genreNames.isEmpty ? "аниме" : genreNames.joined(separator: ", ")
            let posterURL = buildImageURL(rel.poster?.optimized?.src ?? rel.poster?.src)

            items.append(MediaSearchResult(
                id: key,
                normalizedKey: key,
                providerName: "Аниме",
                title: title,
                originalTitle: orig,
                year: year,
                rating: 8.2,
                genre: genreStr,
                description: (rel.description?.isEmpty == false) ? rel.description! : "Аниме-сериал (\(epCount) серий).",
                isSeries: epCount != 1,
                posterURL: posterURL,
                backdropURL: posterURL,
                pageURL: URL(string: "https://anilibria.top")!
            ))
        }
        return (items, counts)
    }

    private static func buildImageURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http") { return URL(string: path) }
        return URL(string: "https://anilibria.top\(path)")
    }
}

// MARK: - Kinopoisk Unofficial API

private enum KinopoiskClient {
    struct CollectionResponse: Decodable { let items: [FilmV22]? }
    struct SearchResponse: Decodable { let films: [FilmV21]? }
    struct GenreDTO: Decodable { let genre: String? }

    struct FilmV22: Decodable {
        let kinopoiskId: Int
        let nameRu: String?
        let nameOriginal: String?
        let year: Int?
        let ratingKinopoisk: Double?
        let posterUrl: String?
        let posterUrlPreview: String?
        let type: String?
        let description: String?
        let genres: [GenreDTO]?
    }

    struct FilmV21: Decodable {
        let filmId: Int
        let nameRu: String?
        let nameEn: String?
        let year: String?
        let rating: String?
        let posterUrl: String?
        let posterUrlPreview: String?
        let type: String?
        let description: String?
        let genres: [GenreDTO]?
    }

    static func fetchCollection(type: String, apiKey: String) async throws -> [MediaSearchResult] {
        guard let url = URL(string: "https://kinopoiskapiunofficial.tech/api/v2.2/films/collections?type=\(type)&page=1") else {
            return []
        }
        var req = URLRequest(url: url)
        req.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10

        let (data, _) = try await URLSession.shared.data(for: req)
        let decoded = try JSONDecoder().decode(CollectionResponse.self, from: data)

        return (decoded.items ?? []).compactMap { film in
            let title = (film.nameRu?.isEmpty == false) ? film.nameRu! : (film.nameOriginal ?? "")
            guard !title.isEmpty else { return nil }
            let isSeries = (film.type == "TV_SERIES" || film.type == "MINI_SERIES" || film.type == "TV_SHOW")
            let poster = (film.posterUrl ?? film.posterUrlPreview).flatMap { URL(string: $0) }
            let genres = (film.genres ?? []).compactMap(\.genre).joined(separator: ", ")

            return MediaSearchResult(
                id: "kp_\(film.kinopoiskId)",
                normalizedKey: "kp_\(film.kinopoiskId)",
                providerName: isSeries ? "Сериалы" : "Фильмы",
                title: title,
                originalTitle: film.nameOriginal ?? title,
                year: film.year.map { "\($0)" } ?? "—",
                rating: film.ratingKinopoisk ?? 7.5,
                genre: genres.isEmpty ? (isSeries ? "сериал" : "фильм") : genres,
                description: (film.description?.isEmpty == false) ? film.description! : "Описание отсутствует.",
                isSeries: isSeries,
                posterURL: poster,
                backdropURL: poster,
                pageURL: URL(string: "https://rutube.ru")!
            )
        }
    }

    static func search(query: String, apiKey: String) async throws -> [MediaSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://kinopoiskapiunofficial.tech/api/v2.1/films/search-by-keyword?keyword=\(encoded)&page=1") else {
            return []
        }
        var req = URLRequest(url: url)
        req.setValue(apiKey, forHTTPHeaderField: "X-API-KEY")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.timeoutInterval = 10

        let (data, _) = try await URLSession.shared.data(for: req)
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)

        return (decoded.films ?? []).compactMap { film in
            let title = (film.nameRu?.isEmpty == false) ? film.nameRu! : (film.nameEn ?? "")
            guard !title.isEmpty else { return nil }
            let isSeries = (film.type == "TV_SERIES" || film.type == "MINI_SERIES" || film.type == "TV_SHOW")
            let poster = (film.posterUrl ?? film.posterUrlPreview).flatMap { URL(string: $0) }
            let genres = (film.genres ?? []).compactMap(\.genre).joined(separator: ", ")

            return MediaSearchResult(
                id: "kp_\(film.filmId)",
                normalizedKey: "kp_\(film.filmId)",
                providerName: isSeries ? "Сериалы" : "Фильмы",
                title: title,
                originalTitle: film.nameEn ?? title,
                year: (film.year?.isEmpty == false) ? film.year! : "—",
                rating: Double(film.rating ?? "") ?? 7.5,
                genre: genres.isEmpty ? (isSeries ? "сериал" : "фильм") : genres,
                description: (film.description?.isEmpty == false) ? film.description! : "Описание отсутствует.",
                isSeries: isSeries,
                posterURL: poster,
                backdropURL: poster,
                pageURL: URL(string: "https://rutube.ru")!
            )
        }
    }
}

// MARK: - Автопереводчик на русский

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
        "family": "семейный", "anime": "аниме"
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
        "house": "Доктор Хаус",
        "the walking dead": "Ходячие мертвецы",
        "friends": "Друзья",
        "the office": "Офис",
        "supernatural": "Сверхъестественное",
        "the sopranos": "Клан Сопрано",
        "rick and morty": "Рик и Морти",
        "vikings": "Викинги",
        "chernobyl": "Чернобыль",
        "arcane": "Аркейн",
        "the last of us": "Одни из нас",
        "wednesday": "Уэнсдей",
        "fallout": "Фоллаут"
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
        if let match = knownSeriesRuByEn.first(where: { $0.value.lowercased() == lower }) { return match.key }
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
              let sentences = root.first as? [Any] else { return nil }
        let joined = sentences.compactMap { ($0 as? [Any])?.first as? String }.joined()
        return joined.isEmpty ? nil : joined
    }
}

// MARK: - TVMaze API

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
            .prefix(40)

        return sorted.map { show in
            let ruTitle = RussianTextHelper.knownRussianTitle(for: show.name) ?? show.name
            let cleanSummary = (show.summary ?? "Описание отсутствует.")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let year = String((show.premiered ?? "").prefix(4))
            let hiRes = (show.image?.original ?? show.image?.medium).flatMap { URL(string: $0) }

            return MediaSearchResult(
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
            )
        }
    }

    static func searchRussianFriendly(query: String) async throws -> [MediaSearchResult] {
        let englishQuery = await RussianTextHelper.translateQueryToEnglish(query)
        guard let encoded = englishQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.tvmaze.com/search/shows?q=\(encoded)") else { return [] }

        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode([SearchEntry].self, from: data)

        var localized: [(Int, MediaSearchResult)] = []
        await withTaskGroup(of: (Int, MediaSearchResult).self) { group in
            for (idx, entry) in decoded.prefix(10).enumerated() {
                group.addTask {
                    let show = entry.show
                    let ruTitle = await RussianTextHelper.translateToRussian(show.name)
                    let cleanSummary = (show.summary ?? "").replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    let ruSummary = cleanSummary.isEmpty ? "Описание отсутствует." : await RussianTextHelper.translateToRussian(cleanSummary)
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
        var result: [(season: Int, episodes: [(number: Int, title: String, duration: Int, previewURL: URL?)])] = []

        await withTaskGroup(of: (Int, [(number: Int, title: String, duration: Int, previewURL: URL?)]).self) { group in
            for seasonNum in grouped.keys.sorted() {
                let rawEps = grouped[seasonNum] ?? []
                group.addTask {
                    let engNames = rawEps.enumerated().map { idx, ep in
                        ep.name.isEmpty ? "Episode \(ep.number ?? (idx + 1))" : ep.name
                    }
                    let ruNames = await RussianTextHelper.translateBatchToRussian(engNames)
                    let mapped = rawEps.enumerated().map { idx, ep in
                        let num = ep.number ?? (idx + 1)
                        let ruTitle = ruNames.indices.contains(idx) && !ruNames[idx].isEmpty ? ruNames[idx] : "Серия \(num)"
                        let preview = (ep.image?.original ?? ep.image?.medium).flatMap { URL(string: $0) }
                        return (number: num, title: ruTitle, duration: ep.runtime ?? 45, previewURL: preview)
                    }
                    return (seasonNum, mapped)
                }
            }
            for await pair in group { result.append((season: pair.0, episodes: pair.1)) }
        }
        return result.sorted { $0.season < $1.season }
    }
}

// MARK: - TMDB API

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
            for await pair in group { result.append((season: pair.0, episodes: pair.1)) }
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