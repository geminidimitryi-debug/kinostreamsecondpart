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
    private var searchGeneration = 0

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

    // MARK: - Подборки фильмов (Топ-25 «Лучшие фильмы» + жанры с прямыми HD-постерами)

    private func loadMovieShelves() async -> [MediaShelf] {
        // 1. Kinopoisk Unofficial API (если введён ключ)
        if !kpKey.isEmpty {
            let specs: [(id: String, title: String, type: String)] = [
                ("kp_m_top", "Лучшие фильмы", "TOP_250_MOVIES"),
                ("kp_m_pop", "Популярные фильмы", "TOP_POPULAR_MOVIES"),
                ("kp_m_com", "Комиксы и блокбастеры", "COMICS_THEME"),
                ("kp_m_fam", "Семейные", "FAMILY")
            ]
            var kpShelves: [MediaShelf] = []
            for spec in specs {
                let items = (try? await KinopoiskClient.fetchCollection(type: spec.type, apiKey: kpKey)) ?? []
                if !items.isEmpty {
                    kpShelves.append(MediaShelf(id: spec.id, title: spec.title, items: items))
                }
            }
            if !kpShelves.isEmpty {
                return mergeShelves(primary: kpShelves, extra: BuiltInMoviesCatalog.russianCollectionShelves + BuiltInMoviesCatalog.cartoonShelves)
            }
        }

        // 2. TMDB (если введён ключ и есть доступ)
        if !tmdbKey.isEmpty {
            let specs: [(id: String, title: String, genreId: Int?)] = [
                ("m_top", "Лучшие фильмы", nil),
                ("m_scifi", "Фантастика", 878),
                ("m_action", "Боевики", 28),
                ("m_comedy", "Комедии", 35),
                ("m_thriller", "Триллеры и драмы", 53)
            ]
            let tmdbShelves = await fetchTMDBShelves(mediaType: "movie", specs: specs)
            if !tmdbShelves.isEmpty {
                return mergeShelves(primary: tmdbShelves, extra: BuiltInMoviesCatalog.russianCollectionShelves + BuiltInMoviesCatalog.cartoonShelves)
            }
        }

        // 3. Кураторский каталог реальных популярных фильмов (Топ-25 + жанры) с готовыми HD-постерами
        return BuiltInMoviesCatalog.shelves(from: BuiltInMoviesCatalog.allMovies)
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

        // Только проверенный встроенный каталог: у каждого сериала есть точный Kinopoisk ID,
        // поэтому любой сериал с главного экрана гарантированно открывается через прямой HLS-источник.
        let builtIn = BuiltInSeriesCatalog.shelves()
        if !builtIn.isEmpty { return builtIn }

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

    // MARK: - Подборки аниме («Лучшие аниме» + «Спортивные аниме» + жанры через AniLibria без VPN)

    private func loadAnimeShelves() async -> ([MediaShelf], [String: Int]) {
        let bestAnimeQueries = [
            "Атака титанов",
            "Стальной алхимик",
            "Охотник х Охотник",
            "Магическая битва",
            "Клинок, рассекающий демонов",
            "Человек-бензопила",
            "Блич",
            "Код Гиас",
            "Врата Штейна",
            "Токийский гуль",
            "Ванпанчмен",
            "Невероятные приключения ДжоДжо",
            "Провожающая в последний путь Фрирен",
            "Поднятие уровня в одиночку",
            "Сага о Винланде",
            "Моб Психо 100",
            "Доктор Стоун",
            "Реинкарнация безработного",
            "Вайолет Эвергарден"
        ]

        let sportsAnimeQueries = [
            "Волейбол",
            "Синяя тюрьма",
            "Баскетбол Куроко",
            "Первый шаг",
            "Ао Аси",
            "Бег по ветру",
            "Юрий на льду",
            "На скейте в бесконечность",
            "Пинг-понг",
            "Медалистка"
        ]

        async let bestTask = AniLibriaCatalogClient.fetchCurated(queries: bestAnimeQueries)
        async let sportsTask = AniLibriaCatalogClient.fetchCurated(queries: sportsAnimeQueries)
        async let latestTask = (try? await AniLibriaCatalogClient.fetchLatestAndPopular()) ?? ([], [:])

        let (bestItemsRaw, bestCounts) = await bestTask
        let (sportsItemsRaw, sportsCounts) = await sportsTask
        let (latestItems, latestCounts) = await latestTask

        var counts: [String: Int] = BuiltInAnimeCatalog.episodeCounts
        for (k, v) in latestCounts { counts[k] = v }
        for (k, v) in sportsCounts { counts[k] = v }
        for (k, v) in bestCounts { counts[k] = v }

        var seenBest = Set<String>()
        let bestItems = ([BuiltInAnimeCatalog.deathNoteItem] + bestItemsRaw + BuiltInAnimeCatalog.extraCuratedItems)
            .filter { seenBest.insert($0.normalizedKey).inserted }

        var seenSports = Set<String>()
        let sportsItems = (sportsItemsRaw + BuiltInAnimeCatalog.extraCuratedItems.filter { $0.genre.contains("спорт") })
            .filter { seenSports.insert($0.normalizedKey).inserted }

        let combinedPool = bestItems + latestItems
        var seenAll = Set<String>()
        let uniquePool = combinedPool.filter { seenAll.insert($0.normalizedKey).inserted }

        var shelves: [MediaShelf] = []

        if !bestItems.isEmpty {
            shelves.append(MediaShelf(id: "a_best", title: "Лучшие аниме", items: bestItems))
        }
        if !sportsItems.isEmpty {
            shelves.append(MediaShelf(id: "a_sports", title: "Спортивные аниме", items: sportsItems))
        }

        let genreSpecs: [(id: String, title: String, matchGenres: [String])] = [
            ("a_action", "Экшен и приключения", ["экшен", "приключения", "сёнэн"]),
            ("a_fantasy", "Фэнтези и исекай", ["фэнтези", "магия", "исэкай"]),
            ("a_comedy", "Комедия и романтика", ["комедия", "повседневность", "романтика"]),
            ("a_new", "Свежие релизы", [])
        ]

        for spec in genreSpecs {
            let filtered: [MediaSearchResult] = spec.matchGenres.isEmpty
                ? Array(latestItems.prefix(16))
                : Array(uniquePool.filter { item in
                    spec.matchGenres.contains { item.genre.localizedCaseInsensitiveContains($0) }
                }.prefix(16))
            if !filtered.isEmpty {
                shelves.append(MediaShelf(id: spec.id, title: spec.title, items: filtered))
            }
        }

        if shelves.isEmpty {
            return (BuiltInAnimeCatalog.shelves(), BuiltInAnimeCatalog.episodeCounts)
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

    // MARK: - Дедупликация поиска и подборок

    private func normalizedTitleKey(_ value: String) -> String {
        let lowered = value.lowercased().replacingOccurrences(of: "ё", with: "е")
        let cleaned = lowered.unicodeScalars.map { scalar -> String in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
        }.joined()
        return cleaned.split(separator: " ").joined(separator: " ")
    }

    private func titleIdentityKeys(for item: MediaSearchResult) -> [String] {
        let year = item.year.trimmingCharacters(in: .whitespacesAndNewlines)
        var variants = Set<String>()
        for raw in [item.title, item.originalTitle] {
            let norm = normalizedTitleKey(raw)
            if !norm.isEmpty { variants.insert(norm) }
        }
        return variants.map { "\($0)|\(year)" }
    }

    /// Убирает дубли: одинаковый normalizedKey или одинаковое название (рус./ориг.) с тем же годом.
    /// Порядок сохраняется, поэтому встроенный каталог (идёт первым) имеет приоритет над iTunes/TVMaze.
    private func dedupeSearchResults(_ items: [MediaSearchResult]) -> [MediaSearchResult] {
        var seenKeys = Set<String>()
        var seenTitleYear = Set<String>()
        var output: [MediaSearchResult] = []
        for item in items {
            if isBlockedDeathNoteMovie(item) { continue }
            guard seenKeys.insert(item.normalizedKey).inserted else { continue }
            let keys = titleIdentityKeys(for: item)
            if keys.contains(where: { seenTitleYear.contains($0) }) { continue }
            for key in keys { seenTitleYear.insert(key) }
            output.append(item)
        }
        return output
    }

    /// Добавляет к основным подборкам встроенные, не повторяя уже показанные тайтлы.
    private func mergeShelves(primary: [MediaShelf], extra: [MediaShelf]) -> [MediaShelf] {
        var seenKeys = Set<String>()
        var seenTitleYear = Set<String>()
        func register(_ item: MediaSearchResult) {
            seenKeys.insert(item.normalizedKey)
            for key in titleIdentityKeys(for: item) { seenTitleYear.insert(key) }
        }
        for shelf in primary {
            for item in shelf.items { register(item) }
        }
        var merged = primary
        for shelf in extra {
            let filtered = shelf.items.filter { item in
                if seenKeys.contains(item.normalizedKey) { return false }
                if titleIdentityKeys(for: item).contains(where: { seenTitleYear.contains($0) }) { return false }
                return true
            }
            guard !filtered.isEmpty else { continue }
            for item in filtered { register(item) }
            merged.append(MediaShelf(id: shelf.id, title: shelf.title, items: filtered))
        }
        return merged
    }

    // MARK: - Единый поиск (с живыми подсказками, короткими названиями и без ИИ-слопа)

    @MainActor
    func searchAll(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            isSearching = false
            return
        }

        searchGeneration += 1
        let currentGen = searchGeneration
        isSearching = true

        let expanded = SearchQueryHelper.expand(trimmed)
        let primaryQuery = expanded.primary
        let allTerms = expanded.allSearchTerms

        // 1. Мгновенные подсказки из уже загруженных подборок и встроенного каталога
        var instantLocal: [MediaSearchResult] = []
        let localPool = SourcesConfig.directMovies.map { $0.toMediaSearchResult() }
            + movieShelves.flatMap(\.items)
            + BuiltInMoviesCatalog.allMovies
            + BuiltInSeriesCatalog.allSeries
            + BuiltInAnimeCatalog.allAnime
            + seriesShelves.flatMap(\.items)
            + animeShelves.flatMap(\.items)

        for item in localPool {
            if !isBlockedDeathNoteMovie(item) && SearchQueryHelper.matchesLocal(item: item, terms: allTerms) {
                instantLocal.append(item)
            }
        }

        let uniqueInstant = dedupeSearchResults(instantLocal)
        results = uniqueInstant

        var found = uniqueInstant
        let currentKPKey = kpKey
        let currentTMDBKey = tmdbKey

        await withTaskGroup(of: ([MediaSearchResult], [String: Int]).self) { group in
            // 1. Аниме через AniLibria
            for term in expanded.animeTerms {
                group.addTask {
                    (try? await AniLibriaCatalogClient.search(query: term)) ?? ([], [:])
                }
            }

            // 2. Официальные фильмы через iTunes (с чёткими постерами, без ИИ-слопа)
            group.addTask {
                let items = await MoviePosterResolver.searchMovies(query: primaryQuery, limit: 15)
                return (items, [:])
            }

            // 3. Кинопоиск (если есть ключ)
            if !currentKPKey.isEmpty {
                group.addTask {
                    let items = (try? await KinopoiskClient.search(query: primaryQuery, apiKey: currentKPKey)) ?? []
                    return (items, [:])
                }
            }

            // 4. TMDB (если есть ключ)
            if !currentTMDBKey.isEmpty {
                group.addTask {
                    let items = (try? await TMDBClient.search(query: primaryQuery, apiKey: currentTMDBKey)) ?? []
                    return (items, [:])
                }
            }

            // 5. Сериалы через TVMaze
            if currentKPKey.isEmpty {
                group.addTask {
                    let items = (try? await TVMazeClient.searchRussianFriendly(query: primaryQuery)) ?? []
                    return (items, [:])
                }
            }

            for await (batch, epCounts) in group {
                if Task.isCancelled { break }
                found.append(contentsOf: batch.filter { !isBlockedDeathNoteMovie($0) })
                for (k, v) in epCounts { animeEpisodeCounts[k] = v }
            }
        }

        guard currentGen == searchGeneration, !Task.isCancelled else { return }

        results = dedupeSearchResults(found)
        isSearching = false
    }

    private func isBlockedDeathNoteMovie(_ item: MediaSearchResult) -> Bool {
        let text = "\(item.title) \(item.originalTitle)".lowercased().replacingOccurrences(of: "ё", with: "е")
        guard text.contains("тетрадь смерти") || text.contains("death note") else { return false }
        return !item.isSeries || item.normalizedKey == "anilibria_5158"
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
        let isAnime = item.normalizedKey.hasPrefix("anilibria_") || item.normalizedKey.hasPrefix("shiki_") || item.normalizedKey.hasPrefix("builtin_a") || item.genre.lowercased().contains("аниме")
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

        if let seasonEpCounts = BuiltInSeriesCatalog.seasonsFor(item.normalizedKey) {
            return seasonEpCounts.enumerated().map { idx, epCount in
                let eps = (1...epCount).map { epNum in
                    RawEpisodeInfo(number: epNum, title: "Серия \(epNum)", duration: 45, previewURL: fallbackPreview)
                }
                return RawSeasonData(seasonNumber: idx + 1, episodes: eps)
            }
        }

        if let seasonEpCounts = BuiltInAnimeCatalog.seasonsFor(item.normalizedKey) {
            return seasonEpCounts.enumerated().map { idx, epCount in
                let eps = (1...epCount).map { epNum in
                    RawEpisodeInfo(number: epNum, title: "Серия \(epNum)", duration: 24, previewURL: fallbackPreview)
                }
                return RawSeasonData(seasonNumber: idx + 1, episodes: eps)
            }
        }

        let count = max(8, animeEpisodeCounts[item.normalizedKey] ?? BuiltInAnimeCatalog.episodeCounts[item.normalizedKey] ?? 10)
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

// MARK: - Поиск официальных фильмов через iTunes API

private enum MoviePosterResolver {
    struct ITunesResponse: Decodable { let results: [ITunesItem] }
    struct ITunesItem: Decodable {
        let trackId: Int?
        let trackName: String?
        let artworkUrl100: String?
        let releaseDate: String?
        let primaryGenreName: String?
        let longDescription: String?
        let shortDescription: String?
    }

    static func searchMovies(query: String, limit: Int = 15) async -> [MediaSearchResult] {
        let engTerm = RussianTextHelper.hasCyrillic(query)
            ? await RussianTextHelper.translateQueryToEnglish(query)
            : query

        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: engTerm),
            URLQueryItem(name: "country", value: "us"),
            URLQueryItem(name: "media", value: "movie"),
            URLQueryItem(name: "entity", value: "movie"),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        guard let url = components?.url else { return [] }

        var req = URLRequest(url: url)
        req.timeoutInterval = 8

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let decoded = try? JSONDecoder().decode(ITunesResponse.self, from: data) else {
            return []
        }

        var mapped: [(Int, MediaSearchResult)] = []
        await withTaskGroup(of: (Int, MediaSearchResult?).self) { group in
            for (idx, item) in decoded.results.prefix(limit).enumerated() {
                group.addTask {
                    guard let origTitle = item.trackName, !origTitle.isEmpty else { return (idx, nil) }
                    let ruTitle = await RussianTextHelper.translateToRussian(origTitle)
                    let rawDesc = item.longDescription ?? item.shortDescription ?? ""
                    let ruDesc = rawDesc.isEmpty ? "Описание отсутствует." : await RussianTextHelper.translateToRussian(rawDesc)
                    let year = String((item.releaseDate ?? "").prefix(4))
                    let hiRes = item.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "1200x1200bb")
                    let poster = hiRes.flatMap { URL(string: $0) }
                    let rawId = item.trackId ?? origTitle.hashValue

                    let res = MediaSearchResult(
                        id: "itunes_\(rawId)",
                        normalizedKey: "itunes_\(rawId)",
                        providerName: "Фильмы",
                        title: ruTitle,
                        originalTitle: origTitle,
                        year: year.isEmpty ? "—" : year,
                        rating: 7.6,
                        genre: RussianTextHelper.translateGenres(item.primaryGenreName.map { [$0] }),
                        description: ruDesc,
                        isSeries: false,
                        posterURL: poster,
                        backdropURL: poster,
                        pageURL: URL(string: "https://rutube.ru")!
                    )
                    return (idx, res)
                }
            }
            for await (idx, res) in group {
                if let res { mapped.append((idx, res)) }
            }
        }
        return mapped.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

// MARK: - Кураторский каталог реальных фильмов (Топ-25 «Лучшие фильмы» + жанры с прямыми HD-постерами)

private enum BuiltInMoviesCatalog {
    private static let foreignMovies: [MediaSearchResult] = [
        // Топ-25 культовых фильмов (рубрика «Лучшие фильмы»)
        make("m1", 258687, "Интерстеллар", "Interstellar", "2014", 8.6, "фантастика, драма", "Когда засуха приводит человечество к продовольственному кризису, коллектив исследователей отправляется сквозь червоточину в поисках нового дома."),
        make("m2", 447301, "Начало", "Inception", "2010", 8.7, "фантастика, триллер", "Кобб — талантливый вор, лучший в искусстве извлечения секретов из глубин подсознания во время сна."),
        make("m3", 326, "Побег из Шоушенка", "The Shawshank Redemption", "1994", 9.1, "драма", "Бухгалтер Энди Дюфрейн обвинён в убийстве и приговорён к пожизненному заключению в тюрьме Шоушенк."),
        make("m4", 435, "Зелёная миля", "The Green Mile", "1999", 9.1, "драма, фэнтези", "Пол Эджкомб — начальник блока смертников в тюрьме «Холодная гора», куда однажды привозят загадочного великана Джона Коффи."),
        make("m5", 448, "Форрест Гамп", "Forrest Gump", "1994", 8.9, "драма, комедия", "Сидя на автобусной остановке, простодушный Форрест Гамп рассказывает случайным встречным историю своей удивительной жизни."),
        make("m6", 535341, "1+1", "The Intouchables", "2011", 8.8, "драма, комедия", "Пострадав в результате несчастного случая, богатый аристократ Филипп нанимает в помощники парня из пригорода Дрисса."),
        make("m7", 361, "Бойцовский клуб", "Fight Club", "1999", 8.7, "триллер, драма", "Сотрудник страховой компании страдает от бессонницы и знакомится с харизматичным продавцом мыла Тайлером Дёрденом."),
        make("m8", 111543, "Тёмный рыцарь", "The Dark Knight", "2008", 8.5, "боевик, триллер, криминал", "Бэтмен сталкивается с новым противником — гениальным и беспощадным Джокером, погружающим Готэм в хаос."),
        make("m9", 342, "Криминальное чтиво", "Pulp Fiction", "1994", 8.7, "криминал, триллер", "Переплетение нескольких историй о гангстерах, боксёре и незадачливых грабителях в Лос-Анджелесе."),
        make("m10", 301, "Матрица", "The Matrix", "1999", 8.5, "фантастика, боевик", "Хакер Нео узнаёт, что привычный мир — лишь компьютерная симуляция, созданная машинами."),
        make("m11", 3498, "Властелин колец: Возвращение короля", "The Lord of the Rings: The Return of the King", "2003", 8.7, "фэнтези, приключения", "Последняя битва за Средиземье и финальный путь Фродо к Роковой горе."),
        make("m12", 1143242, "Джентльмены", "The Gentlemen", "2019", 8.5, "криминал, комедия, боевик", "Талантливый выпускник Оксфорда решает продать свою прибыльную империю в Лондоне, что запускает цепочку интриг."),
        make("m13", 462682, "Волк с Уолл-стрит", "The Wolf of Wall Street", "2013", 8.0, "комедия, драма, криминал", "История стремительного взлёта и падения нью-йоркского брокера Джордана Белфорта."),
        make("m14", 397667, "Остров проклятых", "Shutter Island", "2009", 8.5, "триллер, детектив", "Два судебных пристава отправляются на остров в лечебницу для умалишённых преступников, чтобы расследовать исчезновение пациентки."),
        make("m15", 409424, "Дюна", "Dune", "2021", 7.7, "фантастика, приключения", "Наследник дома Атрейдесов Пол отправляется на самую опасную планету во Вселенной — Арракис."),
        make("m16", 1108577, "Зелёная книга", "Green Book", "2018", 8.4, "драма, комедия", "Вышибала Тони Болтун становится водителем знаменитого пианиста Дона Ширли в турне по югу США."),
        make("m17", 476, "Назад в будущее", "Back to the Future", "1985", 8.6, "фантастика, комедия", "Подросток Марти с помощью машины времени, сооружённой его другом-профессором, попадает из 80-х в 1955 год."),
        make("m18", 389, "Леон", "Léon: The Professional", "1994", 8.7, "боевик, триллер, драма", "Профессиональный киллер Леон берёт под свою защиту 12-летнюю соседку Матильду, чью семью убили коррумпированные копы."),
        make("m19", 474, "Гладиатор", "Gladiator", "2000", 8.6, "боевик, драма", "Преданный римский полководец Максимус становится гладиатором, чтобы отомстить новому императору."),
        make("m20", 195334, "Престиж", "The Prestige", "2006", 8.5, "триллер, фантастика, детектив", "Два лондонских фокусника-иллюзиониста вступают в опасное соперничество ради создания идеального трюка."),
        make("m21", 81314, "Отступники", "The Departed", "2006", 8.5, "криминал, триллер", "Два лучших выпускника полицейской академии оказываются по разные стороны баррикад: один — агент под прикрытием, другой — крот мафии."),
        make("m22", 526, "Большой куш", "Snatch", "2000", 8.5, "криминал, комедия, боевик", "Френки Четыре Пальца должен переправить краденый алмаз из Англии в США, но вместо этого попадает в эпицентр разборок."),
        make("m23", 1043758, "Паразиты", "Parasite", "2019", 8.0, "триллер, драма, комедия", "Бедная семья постепенно устраивается работать в роскошный дом богатых бизнесменов, скрывая своё родство."),
        make("m24", 324, "Поймай меня, если сможешь", "Catch Me If You Can", "2002", 8.5, "криминал, комедия, драма", "История юного гениального афериста Фрэнка Абигнейла и агента ФБР, идущего по его следу."),
        make("m25", 329, "Список Шиндлера", "Schindler's List", "1993", 8.8, "драма", "Реальная история немецкого промышленника Оскара Шиндлера, спасшего более тысячи жизней во время Второй мировой войны."),

        // Дополнительные хиты для жанровых подборок
        make("m26", 762738, "Джон Уик", "John Wick", "2014", 7.4, "боевик, триллер", "Бывший наёмный убийца возвращается в криминальный мир ради мести."),
        make("m27", 462360, "Дэдпул", "Deadpool", "2016", 7.6, "боевик, комедия, фантастика", "Уэйд Уилсон — наёмник, который после секретного эксперимента обретает способность к регенерации и чувство чёрного юмора."),
        make("m28", 843650, "Мстители: Финал", "Avengers: Endgame", "2019", 7.9, "фантастика, боевик", "Оставшиеся в живых Мстители разрабатывают дерзкий план, чтобы вернуть половину Вселенной."),
        make("m29", 1309570, "Человек-паук: Нет пути домой", "Spider-Man: No Way Home", "2021", 7.9, "фантастика, боевик", "Жизнь Питера Паркера меняется, когда весь мир узнаёт, кто скрывается под маской Человека-паука."),
        make("m30", 589290, "Бегущий по лезвию 2049", "Blade Runner 2049", "2017", 7.8, "фантастика, триллер", "Офицер полиции Кей раскрывает тайну, способную погрузить остатки человеческого общества в хаос."),
        make("m31", 841700, "Марсианин", "The Martian", "2015", 7.8, "фантастика, драма", "Астронавт Марк Уотни остаётся один на Марсе и вынужден применить всю свою изобретательность, чтобы выжить."),
        make("m32", 426004, "Мальчишник в Вегасе", "The Hangover", "2009", 7.9, "комедия", "После бурной вечеринки в Лас-Вегасе друзья просыпаются в разгромленном номере и пытаются найти пропавшего жениха."),
        make("m33", 8124, "Один дома", "Home Alone", "1990", 8.3, "комедия", "Забытый родителями на Рождество восьмилетний Кевин защищает свой дом от двух незадачливых грабителей."),
        make("m34", 1188529, "Достать ножи", "Knives Out", "2019", 8.1, "детектив, комедия, триллер", "Знаменитый детектив Бенуа Блан расследует загадочную смерть автора криминальных романов в кругу его эксцентричной семьи."),
        make("m35", 377, "Семь", "Se7en", "1995", 8.3, "триллер, детектив, криминал", "Два детектива идут по следу изобретательного убийцы, наказывающего жертв за семь смертных грехов."),
        make("m36", 4664634, "Оппенгеймер", "Oppenheimer", "2023", 8.1, "драма, триллер", "История жизни физика-теоретика Роберта Оппенгеймера, возглавлявшего разработки ядерного оружия."),
        make("m37", 1048334, "Джокер", "Joker", "2019", 8.0, "триллер, драма, криминал", "Комик-неудачник Артур Флек сталкивается с жестокостью Готэма и постепенно превращается в символ хаоса."),
        make("m38", 328, "Властелин колец: Братство Кольца", "The Lord of the Rings: The Fellowship of the Ring", "2001", 8.6, "фэнтези, приключения, драма", "Сказания о Средиземье — это хроника Великой войны за Кольцо, длившейся не одну тысячу лет. Тот, кто владел Кольцом, получал неограниченную власть, но был обязан служить злу. Тихая деревня, где живут хоббиты."),
        make("m39", 312, "Властелин колец: Две крепости", "The Lord of the Rings: The Two Towers", "2002", 8.6, "фэнтези, приключения, драма", "Братство распалось, но Кольцо Всевластья должно быть уничтожено. Фродо и Сэм вынуждены довериться Голлуму, который взялся провести их к вратам Мордора. Громадная армия Сарумана приближается: члены братства и их союзники готовы принять бой."),
        make("m40", 278522, "Хоббит: Нежданное путешествие", "The Hobbit: An Unexpected Journey", "2012", 8.1, "фэнтези, приключения, боевик", "Хоббит Бильбо Бэггинс пускается в грандиозный поход, целью которого является отвоевание утраченного королевства гномов Эребор у дракона Смауга. Совершенно неожиданно с хоббитом налаживает контакт волшебник Гэндальф Серый."),
        make("m41", 408876, "Хоббит: Пустошь Смауга", "The Hobbit: The Desolation of Smaug", "2013", 8.0, "фэнтези, приключения, боевик", "Продолжение путешествия хоббита Бильбо Бэггинса, волшебника Гэндальфа и 13 отважных гномов. Их компания должна добраться до Одинокой горы."),
        make("m42", 694633, "Хоббит: Битва пяти воинств", "The Hobbit: The Battle of the Five Armies", "2014", 7.9, "фэнтези, приключения, боевик", "Когда отряд из тринадцати гномов нанимал хоббита Бильбо Бэгинса в качестве взломщика и четырнадцатого, «счастливого», участника похода к Одинокой горе, Бильбо полагал, что его приключения закончатся, когда он выполнит свою задачу - найдет сокровище…"),
        make("m43", 689, "Гарри Поттер и философский камень", "Harry Potter and the Sorcerer's Stone", "2001", 8.3, "фэнтези, приключения, семейный", "Жизнь десятилетнего Гарри Поттера нельзя назвать сладкой: родители умерли, едва ему исполнился год, а от дяди и тёти, взявших сироту на воспитание, достаются лишь тычки да подзатыльники. Но в одиннадцатый день рождения Гарри всё меняется."),
        make("m44", 688, "Гарри Поттер и Тайная комната", "Harry Potter and the Chamber of Secrets", "2002", 8.2, "фэнтези, приключения, семейный", "Гарри Поттер переходит на второй курс Школы чародейства и волшебства Хогвартс. Эльф Добби предупреждает Гарри об опасности, которая поджидает его там, и просит больше не возвращаться в школу."),
        make("m45", 322, "Гарри Поттер и узник Азкабана", "Harry Potter and the Prisoner of Azkaban", "2004", 8.3, "фэнтези, приключения, семейный", "Гарри, Рон и Гермиона возвращаются на третий курс школы чародейства и волшебства Хогвартс. На этот раз они должны раскрыть тайну узника, сбежавшего из тюрьмы Азкабан, чье пребывание на воле создает для Гарри смертельную опасность."),
        make("m46", 8408, "Гарри Поттер и Кубок огня", "Harry Potter and the Goblet of Fire", "2005", 8.0, "фэнтези, приключения, семейный", "Гарри Поттер, Рон и Гермиона возвращаются на четвёртый курс школы чародейства и волшебства Хогвартс."),
        make("m47", 48356, "Гарри Поттер и Орден Феникса", "Harry Potter and the Order of the Phoenix", "2007", 7.9, "фэнтези, приключения, семейный", "Гарри проводит свой пятый год в школе Хогвартс и обнаруживает, что многие из членов волшебного сообщества отрицают факт недавнего состязания юного волшебника с воплощением вселенского зла Волдемортом."),
        make("m48", 89515, "Гарри Поттер и Принц-полукровка", "Harry Potter and the Half-Blood Prince", "2009", 7.9, "фэнтези, приключения, семейный", "Теперь не только мир волшебников, но и мир маглов ощущает на себе всевозрастающую силу Волан-де-Морта, а Хогвартс уже никак не назовешь надежным убежищем."),
        make("m49", 276762, "Гарри Поттер и Дары Смерти. Часть 1", "Harry Potter and the Deathly Hallows - Part 1", "2010", 7.9, "фэнтези, приключения, семейный", "Гарри Поттера ждёт самое страшное испытание в жизни — смертельная схватка с Волан-де-Мортом. Друзья и враги Гарри предстают в совершенно неожиданном свете. Граница между добром и злом становится всё призрачнее."),
        make("m50", 407636, "Гарри Поттер и Дары Смерти. Часть 2", "Harry Potter and the Deathly Hallows - Part 2", "2011", 8.2, "фэнтези, детектив, приключения", "Битва между добрыми и злыми силами мира волшебников перерастает во всеобщую войну. Ставки ещё никогда не были так высоки, а поиск убежища — столь сложен. И, быть может, именно Гарри Поттеру придется пожертвовать всем в финальном сражении с Волан-де-Мортом."),
        make("m51", 6695, "Звёздные войны. Эпизод I: Скрытая угроза", "Star Wars: Episode I - The Phantom Menace", "1999", 7.9, "фантастика, фэнтези, боевик", "Мирная и процветающая планета Набу. Торговая федерация, не желая платить налоги, вступает в прямой конфликт с королевой Амидалой, правящей на планете, что приводит к войне."),
        make("m52", 844, "Звёздные войны. Эпизод II: Атака клонов", "Star Wars: Episode II - Attack of the Clones", "2002", 8.0, "фантастика, боевик, фэнтези", "Действие разворачивается через 10 лет после событий, описанных в первом эпизоде знаменитой саги. Республика все глубже погружается в пучину противоречий и хаоса."),
        make("m53", 5619, "Звёздные войны. Эпизод III: Месть ситхов", "Star Wars: Episode III - Revenge of the Sith", "2005", 8.1, "фантастика, боевик, фэнтези", "Идёт третий год Войн клонов. Галактическая Республика, некогда бывшая спокойным и гармоничным государством, превратилась в поле битвы между армиями клонов, возглавляемых канцлером Палпатином, и армадами дроидов, которых ведёт граф Дуку, тёмный лорд…"),
        make("m54", 333, "Звёздные войны. Эпизод IV: Новая надежда", "Star Wars", "1977", 8.1, "фантастика, боевик, фэнтези", "Татуин. Планета-пустыня. Уже постаревший рыцарь Джедай Оби Ван Кеноби спасает молодого Люка Скайуокера, когда тот пытается отыскать пропавшего дроида. С этого момента Люк осознает свое истинное назначение: он один из рыцарей Джедай."),
        make("m55", 338, "Звёздные войны. Эпизод V: Империя наносит ответный удар", "Star Wars: Episode V - The Empire Strikes Back", "1980", 8.1, "фантастика, боевик, фэнтези", "Борьба за Галактику обостряется в пятом эпизоде космической саги. Войска Императора начинают массированную атаку на повстанцев и их союзников."),
        make("m56", 447, "Звёздные войны. Эпизод VI: Возвращение джедая", "Star Wars: Episode VI - Return of the Jedi", "1983", 8.2, "фантастика, боевик, фэнтези", "В шестом эпизоде «Звездных войн» Дарт Вейдер создает вторую «Звезду Смерти». Он объединяет все силы зла, чтобы с помощью этого смертоносного оружия нанести последний сокрушительный удар по повстанцам и их союзникам."),
        make("m57", 714888, "Звёздные войны: Пробуждение силы", "Star Wars: Episode VII - The Force Awakens", "2015", 7.1, "фантастика, боевик, приключения", "Через тридцать лет после гибели Дарта Вейдера и Императора галактика по-прежнему в опасности."),
        make("m58", 840152, "Изгой-один. Звёздные войны: Истории", "Rogue One", "2016", 7.3, "фантастика, боевик, приключения", "Сопротивление собирает отряд для выполнения особой миссии - надо выкрасть чертежи самого совершенного и смертоносного оружия Империи."),
        make("m59", 718223, "Звёздные войны: Последние джедаи", "Star Wars: Episode VIII - The Last Jedi", "2017", 6.6, "фантастика, фэнтези, боевик", "Новая история о противостоянии света и тьмы, добра и зла начинается после гибели Хана Соло. В Галактике, где Первый Орден и Сопротивление яростно сражаются друг с другом в войне, героиня Рей пробудила в себе Силу."),
        make("m60", 841277, "Хан Соло. Звёздные войны: Истории", "Solo: A Star Wars Story", "2018", 6.9, "фантастика, боевик, приключения", "Фильм расскажет о похождениях юного космического сорвиголовы Хана Соло и его верного напарника Чубакки и о том, как они стали самыми быстрыми пилотами и самыми хитрыми контрабандистами далёкой Галактики."),
        make("m61", 718222, "Звёздные войны: Скайуокер. Восход", "Star Wars: Episode IX - The Rise of Skywalker", "2019", 6.1, "фантастика, фэнтези, боевик", "Фильм завершает невероятную историю семьи Скайуокеров, длящуюся уже более сорока лет, и обещает дать ответы на все загадки из предыдущих серий."),
        make("m62", 2213, "Титаник", "Titanic", "1997", 8.4, "мелодрама, триллер, драма", "Апрель 1912 года. В первом и последнем плавании шикарного «Титаника» встречаются двое. Пассажир нижней палубы Джек выиграл билет в карты, а богатая наследница Роза отправляется в Америку, чтобы выйти замуж по расчёту."),
        make("m63", 251733, "Аватар", "Avatar", "2009", 8.0, "фантастика, боевик, драма", "Бывший морпех Джейк Салли прикован к инвалидному креслу. Несмотря на немощное тело, Джейк в душе по-прежнему остается воином."),
        make("m64", 505898, "Аватар: Путь воды", "Avatar 2", "2022", 7.7, "фантастика, фэнтези, боевик", "После принятия образа аватара солдат Джейк Салли становится предводителем народа на'ви и берет на себя миссию по защите новых друзей от корыстных бизнесменов с Земли. Теперь ему есть за кого бороться — с Джейком его прекрасная возлюбленная Нейтири."),
        make("m65", 507, "Терминатор", "The Terminator", "1984", 8.0, "фантастика, боевик, триллер", "История противостояния солдата Кайла Риза и киборга-терминатора, прибывших в 1984 год из пост-апокалиптического будущего, где миром правят машины-убийцы, а человечество находится на грани вымирания."),
        make("m66", 444, "Терминатор 2: Судный день", "Terminator 2: Judgment Day", "1991", 8.4, "фантастика, боевик, триллер", "Прошло более десяти лет с тех пор, как киборг из 2029 года пытался уничтожить Сару Коннор — женщину, чей будущий сын выиграет войну человечества против машин."),
        make("m67", 319, "Терминатор 3: Восстание машин", "Terminator 3: Rise of the Machines", "2003", 6.8, "фантастика, боевик", "Прошло десять лет с тех пор, как Джон Коннор помог предотвратить Судный День и спасти человечество от массового уничтожения. Теперь ему 25, Коннор не живет «как все» - у него нет дома, нет кредитных карт, нет сотового телефона и никакой работы."),
        make("m68", 160932, "Терминатор: Да придёт спаситель", "Terminator Salvation", "2009", 6.8, "фантастика, боевик, приключения", "2018 год. В мире наступила война с машинами. Джон Коннор — человек, чья судьба — возглавить Сопротивление электронному мозгу Скайнет и армии Терминаторов."),
        make("m69", 436225, "Терминатор: Генезис", "Terminator Genisys", "2015", 6.4, "фантастика, боевик, триллер", "Когда Джон Коннор, лидер сопротивления, посылает сержанта Кайла Риза назад в 1984 год, чтобы защитить Сару Коннор и спасти будущее, неожиданный поворот событий создает разлом во времени."),
        make("m70", 1025082, "Терминатор: Тёмные судьбы", "Terminator: Dark Fate", "2019", 5.8, "фантастика, боевик, приключения", "Мексика. Милая девушка Даниэла Рамос, а для друзей просто Дани, вместе с братом приходит с утра работать на завод, но там выясняется, что их вскоре заменят автоматикой."),
        make("m71", 299, "Матрица: Перезагрузка", "The Matrix Reloaded", "2003", 7.7, "фантастика, боевик", "Борцы за свободу Нео, Тринити и Морфеус продолжают руководить восстанием людей против армии машин. Они вынуждены использовать не только арсенал превосходного оружия, но и свои выдающиеся навыки."),
        make("m72", 316, "Матрица: Революция", "The Matrix Revolutions", "2003", 7.6, "фантастика, боевик", "Пока армия машин пытается уничтожить Зион, его жители из последних сил держат оборону."),
        make("m73", 1294123, "Матрица: Воскрешение", "The Matrix Resurrections", "2021", 5.7, "фантастика, боевик", "Геймдизайнер Томас Андерсон сделал себе имя работой над трилогией игр «Матрица». Хотя окружающий мир периодически даёт сбои и обнажает свою истинную сущность, бывший Нео исправно посещает психотерапевта, принимает пилюли и практически убедил себя, что…"),
        make("m74", 4374, "Пираты Карибского моря: Проклятие Чёрной жемчужины", "Pirates of the Caribbean: The Curse of the Black Pearl", "2003", 8.4, "фэнтези, боевик, приключения", "Жизнь харизматичного авантюриста, капитана Джека Воробья, полная увлекательных приключений, резко меняется, когда его заклятый враг капитан Барбосса похищает корабль Джека Черную Жемчужину, а затем нападает на Порт Ройал и крадет прекрасную дочь…"),
        make("m75", 63991, "Пираты Карибского моря: Сундук мертвеца", "Pirates of the Caribbean: Dead Man's Chest", "2006", 8.2, "фэнтези, боевик, приключения", "Вновь оказавшись в ирреальном мире, лихой капитан Джек Воробей неожиданно узнает, что является должником легендарного капитана «Летучего Голландца» Дэйви Джонса."),
        make("m76", 102124, "Пираты Карибского моря: На краю света", "Pirates of the Caribbean: At World's End", "2007", 8.1, "приключения, боевик, фэнтези", "Новые приключения Джека Воробья и его друзей Уилла Тернера и Элизабет Суонн. На этот раз Уиллу и Элизабет придется объединиться с самим Капитаном Барбоссой для того, чтобы отправиться на край света и спасти своего друга — Джека."),
        make("m77", 427076, "Пираты Карибского моря: На странных берегах", "Pirates of the Caribbean: On Stranger Tides", "2011", 7.3, "приключения, боевик, фэнтези", "Капитану Джеку Воробью предстоит столкнуться с женщиной из своего прошлого Анжеликой. Она вынуждает его взойти на корабль «Месть Королевы Анны», которым управляет коварный злодей Черная Борода."),
        make("m78", 575180, "Пираты Карибского моря: Мертвецы не рассказывают сказки", "Pirates of the Caribbean: Dead Men Tell No Tales", "2017", 6.7, "фэнтези, боевик, комедия", "Исчерпавший свою удачу капитан Джек Воробей обнаруживает, что за ним охотится его старый неприятель, ужасный капитан Салазар и его мертвецы. Они только что сбежали из Дьявольского треугольника и намерены уничтожить всех пиратов, включая Джека."),
        make("m79", 7121, "Парк Юрского периода", "Jurassic Park 1", "1993", 7.8, "фантастика, боевик", "Экспансивный богач и профессор уговаривает двух палеонтологов приехать на остров у побережья Коста-Рики, где он устроил парк Юрского периода."),
        make("m80", 1060, "Парк Юрского периода 2: Затерянный мир", "Jurassic Park 2 - The Lost World", "1997", 7.0, "фантастика, боевик, приключения", "События этого фильма разворачиваются через четыре года после того, что произошло в «Парке Юрского периода». На близлежащем острове динозавры выжили и адаптировались к дикой природе."),
        make("m81", 2982, "Парк Юрского периода III", "Jurassic Park III", "2001", 6.7, "фантастика, боевик, триллер", "Палеонтолог Алан Грант принимает предложение состоятельного предпринимателя совершить обзорную экскурсию на самолёте над печально знаменитым островом Сорна."),
        make("m82", 594554, "Мир Юрского периода", "Jurassic World", "2015", 6.9, "фантастика, приключения, боевик", "Тысячи людей спешат увидеть Мир Юрского периода, но безопасное на первый взгляд развлечение может обернуться угрозой для жизни."),
        make("m83", 924311, "Мир Юрского периода 2", "Jurassic World: Fallen Kingdom", "2018", 6.3, "фантастика, боевик, приключения", "На острове Нублар, где не так давно располагался парк развлечений с динозаврами, правит бал дикая природа, но внезапно пробудившийся вулкан угрожает стереть динозавров с лица земли."),
        make("m84", 1115098, "Мир Юрского периода: Господство", "Jurassic World Dominion", "2022", 5.8, "фантастика, боевик, триллер", "После уничтожения острова Нублар динозавры вырвались на свободу и заполнили планету. Людям удается поддерживать хрупкое равновесие, определяющее мирное сосуществование на Земле."),
        make("m85", 666, "Форсаж", "The Fast and the Furious", "2001", 7.8, "боевик, триллер, криминал", "Его зовут Брайан, и он — фанат турбин и нитроускорителей. Он пытается попасть в автобанду легендарного Доминика Торетто, чемпиона опасных и незаконных уличных гонок."),
        make("m86", 323, "Двойной форсаж", "2 Fast 2 Furious", "2003", 7.2, "боевик, триллер, криминал", "Бывший полицейский Брайан О`Коннер с напарником Романом Пирсом собирается перевезти крупную сумму грязных денег известного мафиози Картера Верона."),
        make("m87", 106079, "Форсаж: Токийский дрифт", "The Fast and the Furious: Tokyo Drift", "2006", 6.9, "боевик, криминал, мелодрама", "Старшеклассник Шон Босуэлл только и делает, что попадает в неприятности. После очередной выходки — импровизированных гонок и аварии — парню уже светит тюрьма, тогда мать решает отправить его к отцу в Японию."),
        make("m88", 395978, "Форсаж 4", "Fast & Furious", "2009", 6.9, "криминал, боевик, триллер", "Когда кривая дорожка заставляет скрывающегося от правосудия Дома Торетто вернуться в Лос-Анджелес, вражда с агентом Брайаном О’Коннером вспыхивает с новой силой."),
        make("m89", 496943, "Форсаж 5", "Fast Five", "2011", 7.6, "боевик, триллер, криминал", "Бывший полицейский Брайан О`Коннер вместе с бывалым лихачом Домиником Торетто совсем немного увлеклись жизнью вне закона."),
        make("m90", 594736, "Форсаж 6", "Furious 6", "2013", 7.0, "боевик, триллер, драма", "После того как Доминик и Брайн побывали в Рио, где они ограбили и свергли империю вора в законе, их команда получила 100 миллионов, и наши герои оказались разбросаны по всему миру. Но их привычка вечно жить в бегах не даёт им покоя."),
        make("m91", 754481, "Форсаж 7", "Fast & Furious 7", "2015", 7.0, "боевик, криминал, приключения", "Они покорили Токио и Рио, Лос-Анджелес и Лондон. Но мир больше не играет по их правилам. Зной арабских пустынь, неприлично высокие небоскребы, миллионы долларов на колесах и очень, очень знаменитый злодей. Скорость не знает границ."),
        make("m92", 894027, "Форсаж 8", "The Fate of the Furious", "2017", 6.3, "боевик, криминал, приключения", "Гавана, Берлин, Нью-Йорк — для самой крутой команды в мире нет ничего невозможного, пока они вместе. Но когда на их пути оказывается красотка и по совместительству королева киберпреступности Сайфер, дороги друзей расходятся."),
        make("m93", 964318, "Форсаж 9", "F9", "2021", 5.7, "боевик, криминал, приключения", "Доминик Торетто ведет спокойную жизнь в глуши вместе с Летти и сыном Брайаном, но опасность всегда где-то рядом. Команде приходится снова собраться, чтобы спасти Мистера Никто после крушения самолёта, на котором перевозили пойманную хакершу Сайфер."),
        make("m94", 959062, "Форсаж 10", "Fast X", "2023", 6.0, "боевик, криминал", "10 лет назад по заданию Агентства Доминик и Брайан ограбили бразильского политика, бизнесмена и по совместительству наркобарона Эрнана Рейеса, который пустился за ними в погоню и погиб."),
        make("m95", 263531, "Мстители", "The Avengers", "2012", 7.9, "фантастика, боевик, фэнтези", "Локи возвращается, и в этот раз он не один. Земля оказывается на грани порабощения, и только лучшие из лучших могут спасти человечество. Глава международной организации Щ. И. Т. Ник Фьюри собирает выдающихся защитников справедливости и добра."),
        make("m96", 679830, "Мстители: Эра Альтрона", "Avengers: Age of Ultron", "2015", 7.3, "фантастика, боевик, приключения", "Человечество на грани уничтожения. На этот раз людям угрожает Альтрон — искусственный интеллект, ранее созданный для того, чтобы защищать Землю от любых угроз. Однако, главной угрозой он посчитал человечество. Международная организация Щ.И.Т."),
        make("m97", 843649, "Мстители: Война бесконечности", "Avengers: Infinity War", "2018", 8.1, "фантастика, боевик, приключения", "Пока Мстители и их союзники продолжают защищать мир от различных опасностей, с которыми не смог бы справиться один супергерой, новая угроза возникает из космоса: Танос."),
        make("m98", 61237, "Железный человек", "Iron Man", "2008", 8.0, "фантастика, боевик, приключения", "Миллиардер-изобретатель Тони Старк попадает в плен к Афганским террористам, которые пытаются заставить его создать оружие массового поражения. В тайне от своих захватчиков Старк конструирует высокотехнологичную киберброню, которая помогает ему сбежать."),
        make("m99", 411924, "Железный человек 2", "Iron Man 2", "2010", 7.5, "фантастика, боевик, приключения", "Прошло полгода с тех пор, как мир узнал, что миллиардер-изобретатель Тони Старк является обладателем уникальной кибер-брони Железного человека."),
        make("m100", 462762, "Железный человек 3", "Iron Man Three", "2013", 7.4, "фантастика, боевик, приключения", "Когда мир Старка рушится на его глазах по вине неизвестных противников, Тони жаждет найти виновных и свести с ними счеты."),
        make("m101", 258941, "Тор", "Thor", "2011", 7.1, "фантастика, боевик, фэнтези", "Эпическое приключение происходит как на нашей планете Земля, так и в королевстве богов Асгарде. В центре истории - Могучий Тор, сильный, но высокомерный воин, чьи безрассудные поступки возрождают древнюю войну в Асгарде."),
        make("m102", 595938, "Тор 2: Царство тьмы", "Thor: The Dark World", "2013", 7.2, "фантастика, фэнтези, боевик", "Могучему Тору предстоит вновь сразиться за восстановление порядка в галактике, встретившись лицом к лицу с древней инопланетной расой, ведомой злодеем Малекитом, который жаждет установить в девяти мирах власть тьмы."),
        make("m103", 822709, "Тор: Рагнарёк", "Thor: Ragnarok", "2017", 7.7, "фантастика, фэнтези, боевик", "Вернувшись в Асгард в поисках таинственного врага, ведущего охоту на Камни Бесконечности, Тор обнаруживает, что действия его брата Локи, захватившего трон Асгарда, привели к приближению наиболее страшного события - Рагнарёка."),
        make("m104", 1282688, "Тор: Любовь и гром", "Thor: Love and Thunder", "2022", 6.0, "фантастика, фэнтези, боевик", "Джейн Фостер берет на себя обязанности Бога-громовержца и становится обладательницей молота Мьёльнира."),
        make("m105", 160946, "Первый мститель", "Captain America: The First Avenger", "2011", 6.7, "фантастика, боевик, приключения", "Стив Роджерс добровольно соглашается принять участие в эксперименте, который превратит его в суперсолдата, известного как Первый мститель."),
        make("m106", 676266, "Первый мститель: Другая война", "Captain America: The Winter Soldier", "2014", 7.3, "фантастика, боевик, триллер", "После беспрецедентных событий, впервые собравших вместе команду Мстителей, Стив Роджерс, известный также как Капитан Америка, оседает в Вашингтоне и пытается приспособиться к жизни в современном мире."),
        make("m107", 822708, "Капитан Америка: Противостояние", "Captain America: Civil War", "2016", 7.4, "фантастика, боевик", "Фильм «Капитан Америка: Противостояние» (2016)."),
        make("m108", 4443920, "Капитан Америка: Новый мир", "Captain America: Brave New World", "2025", 5.3, "фантастика, боевик", "Новый президент США Таддеус Росс поручает Сэму Уилсону — новому Капитану Америке — пресечь контрабанду в Мексике, и среди нелегальных товаров оказывается адамантий — редкий металл, который был добыт из тела целестиала в Индийском океане."),
        make("m109", 409600, "Доктор Стрэндж", "Doctor Strange", "2016", 7.5, "фантастика, фэнтези, боевик", "Страшная автокатастрофа поставила крест на карьере успешного нейрохирурга Доктора Стрэнджа. Отчаявшись, он отправляется в путешествие в поисках исцеления и открывает в себе невероятные способности к трансформации пространства и времени."),
        make("m110", 1219909, "Доктор Стрэндж: В мультивселенной безумия", "Doctor Strange 2", "2022", 6.5, "фэнтези, боевик, приключения", "Доктор Стрэндж при помощи Вонга спасает от гигантского осьминога девушку-подростка по имени Америка Чавес, которая при сильном испуге может открывать порталы в параллельные вселенные."),
        make("m111", 689066, "Стражи Галактики", "Guardians of the Galaxy", "2014", 7.9, "фантастика, боевик, приключения", "Отважному путешественнику Питеру Квиллу попадает в руки таинственный артефакт, принадлежащий могущественному и безжалостному злодею Ронану, строящему коварные планы по захвату Вселенной."),
        make("m112", 841263, "Стражи Галактики. Часть 2", "Guardians of the Galaxy Vol. 2", "2017", 7.8, "фантастика, боевик, приключения", "Все в сборе: землянин Питер Квилл (Звездный Лорд), молчаливый громила Дракс, зеленокожая наемница Гамора, живое дерево Грут и говорящий енот."),
        make("m113", 1044280, "Стражи Галактики. Часть 3", "Guardians of the Galaxy Volume 3", "2023", 8.1, "фантастика, боевик, комедия", "Едва Стражи Галактики обосновываются на Забвении, на них нападает Адам Уорлок, обладающее сверхспособностями существо, созданное своей «матерью» и Верховной Жрицей суверенов Аишей."),
        make("m114", 195496, "Человек-муравей", "Ant-Man", "2015", 7.1, "фантастика, боевик, комедия", "Вооружившись удивительной способностью уменьшаться в размере, но обладать при этом большой силой, мошенник Скотт Лэнг должен стать героем и помочь своему наставнику доктору Хэнку Пиму сохранить в тайне существование костюма Человека-муравья от угроз…"),
        make("m115", 935940, "Человек-муравей и Оса", "Ant-Man and the Wasp", "2018", 7.0, "фантастика, боевик, комедия", "Скотт Лэнг, известный также как Человек-муравей, уже заслужил право оказаться в команде Мстителей."),
        make("m116", 1318868, "Человек-муравей и Оса: Квантомания", "Ant-Man and the Wasp: Quantumania", "2023", 6.0, "боевик, триллер, фэнтези", "«Челове́к-мураве́й и Оса́: Квантома́ния» — американский супергеройский фильм, основанный на персонажах Marvel Comics Скотте Лэнге / Человеке-муравье и Хоуп ван Дайн / Осе, созданный компанией Marvel Studios и распространяемый Walt Disney Studios Motion…"),
        make("m117", 623250, "Чёрная Пантера", "Black Panther", "2018", 6.7, "фантастика, боевик, приключения", "С первого взгляда можно решить, что Ваканда - обычная территория дикой Африки, но это не так. Здесь, в недрах пустынных земель, скрываются залежи уникального металла, способного поглощать вибрацию."),
        make("m118", 1199773, "Чёрная Пантера: Ваканда навеки", "Black Panther: Wakanda Forever", "2022", 6.2, "фантастика, боевик, драма", "После смерти короля Т`Чаллы королева Рамонда, Шури, М`Баку, Окойе и Накия сражаются, чтобы защитить Ваканду от мировых держав."),
        make("m119", 843859, "Капитан Марвел", "Captain Marvel", "2019", 6.5, "фантастика, боевик, приключения", "После столкновения с враждующими инопланетными расами пилот военно-воздушных сил Кэрол Дэнверс обретает суперсилу и становится неуязвимой. Ей предстоит совладать со своими новыми способностями, чтобы противостоять могущественному врагу."),
        make("m120", 1287544, "Капитан Марвел 2", "Captain Marvel 2", "2023", 5.2, "фантастика, боевик, приключения", "Расследуя возникновение аномалии точки перехода, Кэрол Дэнверс и Моника Рамбо независимо друг от друга одновременно касаются её и тем самым спутывают свои силы с Камалой Хан."),
        make("m121", 690593, "Человек-паук: Возвращение домой", "Spider-Man: Homecoming", "2017", 7.2, "фантастика, боевик, приключения", "После встречи с командой Мстителей Питер Паркер возвращается домой и пытается жить обычной жизнью под опекой тёти Мэй. Но теперь за Питером приглядывает кое-кто ещё. Тони Старк видел Человека-паука в деле и должен стать его наставником."),
        make("m122", 1008445, "Человек-паук: Вдали от дома", "Spider-Man: Far from Home", "2019", 7.4, "фантастика, фэнтези, боевик", "Питер Паркер вместе с одноклассниками отправляется на летние каникулы в Европу. Однако отдохнуть приятелям вряд ли удастся — по прибытии в Венецию группа попадет в эпицентр сражения."),
        make("m123", 463634, "Веном", "Venom", "2018", 7.0, "фантастика, боевик, ужасы", "Что, если в один прекрасный день в тебя вселится симбиот, который наделит тебя сверхчеловеческими способностями? Вот только Веном — симбиот совсем недобрый, и договориться с ним невозможно. А нужно ли договариваться?"),
        make("m124", 1227967, "Веном 2", "Venom: Let There Be Carnage", "2021", 6.2, "фантастика, боевик, ужасы", "Более чем через год после того как в него вселился инопланетный симбиот Веном, журналист Эдди Брок пытается приспособиться к новой жизни с суперспособностями и постоянным желанием Венома откусывать людям головы."),
        make("m125", 4766559, "Веном: Последний танец", "Venom: The Last Dance", "2024", 6.6, "фантастика, боевик, ужасы", "Приспособившись к совместному существованию, Эдди и Веном стали друзьями и вместе сражаются со злодеями. Но теперь за Эдди охотятся военные, а за Веномом — его инопланетные сородичи, угрожающие всему живому."),
        make("m126", 47237, "Бэтмен: Начало", "Batman Begins", "2005", 7.9, "боевик, фантастика, приключения", "В детстве юный наследник огромного состояния Брюс Уэйн оказался свидетелем убийства своих родителей, и тогда он решил бороться с преступностью. Спустя годы он отправляется в путешествие по миру, чтобы найти способ восстановить справедливость."),
        make("m127", 437410, "Тёмный рыцарь: Возрождение легенды", "The Dark Knight Rises", "2012", 8.2, "фантастика, боевик, триллер", "Восемь лет назад Бэтмен растворился в ночи, превратившись из героя в беглеца. Приняв на себя вину за смерть прокурора Харви Дента, он пожертвовал всем. Вместе с комиссаром Гордоном они решили, что так будет лучше для всех."),
        make("m128", 590286, "Бэтмен", "The Batman", "2022", 7.2, "детектив, криминал, драма", "После двух лет поисков правосудия на улицах Готэма Бэтмен становится для горожан олицетворением беспощадного возмездия."),
        make("m129", 770631, "Бэтмен против Супермена: На заре справедливости", "Batman v Superman: Dawn of Justice", "2016", 6.8, "фантастика, боевик, фэнтези", "Опасаясь, что действия богоподобного супергероя так и останутся бесконтрольными, грозный и могущественный страж Готэм Сити бросает вызов самому почитаемому в наши дни спасителю Метрополиса, в то время как весь остальной мир решает, какой герой ему…"),
        make("m130", 468522, "Отряд самоубийц", "Suicide Squad", "2016", 6.1, "фантастика, боевик, фэнтези", "Правительство решает дать команде суперзлодеев шанс на искупление. Подвох в том, что их отправляют на выполнение миссии, где они, вероятнее всего, погибнут."),
        make("m131", 1008477, "Отряд самоубийц: Миссия навылет", "Suicide Squad 2", "2021", 6.7, "боевик, фантастика, комедия", "Отобрав наиболее перспективных заключенных из тюрьмы, в которой содержатся не только самые опасные преступники, но и люди со сверхспособностями, и даже не люди, правительственный агент отправляет их на самоубийственное задание в одну латиноамериканскую…"),
        make("m132", 102383, "Чудо-женщина", "Wonder Woman", "2017", 6.8, "фантастика, боевик, военный", "Перед тем как стать Чудо-женщиной, она была Дианой — принцессой амазонок, обученной быть непобедимой воительницей."),
        make("m133", 1046969, "Чудо-женщина: 1984", "Wonder Woman 1984", "2020", 6.1, "фэнтези, боевик, приключения", "1984 год. Диана всё ещё грустит по погибшему Стиву, борется с мелким криминалом и работает в музее Смитсоновского института. Однажды она знакомится с новой коллегой Барбарой, специалисткой широкого профиля, которой поручено изучить новые артефакты."),
        make("m134", 424994, "Лига справедливости", "Justice League", "2017", 6.1, "фантастика, боевик, фэнтези", "Вдохновившись самопожертвованием Супермена, Брюс Уэйн вновь обретает веру в человечество. Он заручается поддержкой новой союзницы Дианы Принс, чтобы сразиться с еще более могущественным противником."),
        make("m135", 252667, "Человек из стали", "Man of Steel", "2013", 6.9, "фантастика, боевик, приключения", "Кларк Кент (Кал-Эл) - молодой человек, который чувствует себя чужаком из-за своей невероятной силы. Много лет назад он был отправлен на Землю с развитой планеты Криптон, и теперь задается вопросом: зачем?"),
        make("m136", 470178, "Аквамен", "Aquaman", "2018", 6.8, "фэнтези, боевик, приключения", "История получеловека-полуатланта Артура Карри, которому предстоит выяснить, достоин ли он быть тем, кем ему суждено по рождению — царём подводного мира."),
        make("m137", 1234997, "Аквамен и потерянное царство", "Aquaman and the Lost Kingdom", "2023", 6.2, "фантастика, фэнтези, боевик", "Пока Аквамен пытается совмещать отцовство и работу царём подводного мира, Дэвид Кейн вынашивает план мести."),
        make("m138", 840372, "Шазам!", "Shazam!", "2019", 6.7, "фэнтези, боевик, комедия", "Благодаря древнему волшебнику 14-летний парень превращается во вполне себе взрослого супергероя Шазама. В душе он остается ребенком, поэтому ведёт себя соответствующе и оттягивается на полную катушку. А умеет ли он летать?"),
        make("m139", 195483, "Флэш", "The Flash", "2023", 6.4, "фантастика, фэнтези, боевик", "Барри Аллен использует свою суперскорость, чтобы изменить прошлое, но его попытка спасти свою семью создает мир без супергероев."),
        make("m140", 1328346, "Джокер: Безумие на двоих", "Joker: Folie à Deux", "2024", 5.7, "драма, музыка, криминал", "Находясь на принудительном лечении в больнице Аркхем, несостоявшийся комик Артур Флек встречает любовь всей своей жизни — Харли Квинн."),
        make("m141", 522892, "Иллюзия обмана", "Now You See Me", "2013", 7.8, "криминал, триллер, детектив", "Команда лучших иллюзионистов мира проворачивает дерзкие ограбления прямо во время своих шоу, играя в кошки-мышки с агентами ФБР."),
        make("m142", 786958, "Иллюзия обмана 2", "Now You See Me 2", "2016", 6.9, "боевик, триллер, комедия", "«Четыре всадника», команда лучших иллюзионистов мира, возвращается в дело спустя год после побега от ФБР. Им предстоит спасти свою репутацию и вывести на чистую воду жестокого руководителя технологической корпорации."),
        make("m143", 1063128, "Обитель тьмы", "Heilstätten", "2018", 5.2, "ужасы", "Пять молодых блогеров проникают на территорию старой больницы, чтобы снять лучший ролик для своего канала. Казалось, что здание заброшено, но очень быстро они понимают, что не одни в этом страшном месте."),
        make("m144", 1236063, "Довод", "Tenet", "2020", 7.5, "фантастика, боевик", "После теракта в киевском оперном театре агент ЦРУ объединяется с британской разведкой, чтобы противостоять русскому олигарху, который сколотил состояние на торговле оружием."),
        make("m145", 403, "Бегущий по лезвию", "Blade Runner", "1982", 7.7, "фантастика, драма, детектив", "Ноябрь 2019 года. Бывший охотник на андроидов Рик Декард восстановлен в полиции Лос-Анджелеса для поиска возглавляемой Роем Батти группы репликантов, совершившей побег из космической колонии на Землю."),
        make("m146", 2656, "Пятый элемент", "The Fifth Element", "1997", 8.2, "фантастика, боевик, комедия", "2257 год. Бывший секретный агент Корбен Даллас работает таксистом, ест в одном и том же ресторане и не ждёт перемен от жизни. Всё меняется, когда в его такси падает инопланетянка Лилу — единственное существо, способное спасти человечество."),
        make("m147", 14349, "Такси", "Taxi", "1998", 8.0, "боевик, комедия, криминал", "Таксист Даниэль помешан на быстрой езде. Как ураган проносится он по извилистым улицам Марселя на мощном ревущем «Пежо», пугая прохожих и приводя в ужас пассажиров."),
        make("m148", 854, "Такси 2", "Taxi 2", "2000", 7.8, "боевик, комедия, криминал", "Во Францию прибывает министр обороны Японии. Цель его визита - ознакомиться с французским опытом борьбы с терроризмом и подписать «контракт века» о взаимном сотрудничестве."),
        make("m149", 14339, "Такси 3", "Taxi 3", "2003", 7.2, "боевик, комедия, криминал", "В канун Рождества банда Санта-Клаусов совершает ограбления банков в Марселе. Ловить преступников предстоит таксисту Даниелю и полицейскому Эмильену. Но те вытворяют такое, что вреда от них может быть больше, чем от самих грабителей."),
        make("m150", 258478, "Такси 4", "Taxi 4", "2007", 6.8, "боевик, комедия, криминал", "Преступника № 1 транспортируют из Бельгии в Конго через Марсель. Всего несколько часов самый опасный человек в мире, упрятанный в скафандр и железную клетку, должен пробыть в полицейском участке комиссара Жибера, а охранять преступника доверили Эмильену."),
        make("m151", 341, "Амели", "Le Fabuleux destin d'Amélie Poulain", "2001", 8.0, "мелодрама, комедия", "Как полет крошечной мухи может вызвать где-то далеко мощный ураган, так и странные и, на первый взгляд, непонятные поступки тихой одинокой девушки, живущей в мире своих фантазий, могут навсегда изменить жизнь совершенно разных людей, подарив им счастье и…"),
        make("m152", 522, "Карты, деньги, два ствола", "Lock, Stock and Two Smoking Barrels", "1998", 8.6, "боевик, комедия, криминал", "Четверо приятелей накопили по 25 тысяч фунтов, чтобы один из них мог сыграть в карты с опытным шулером и матерым преступником, известным по кличке Гарри Топор."),
        make("m153", 515, "На игле", "Trainspotting", "1995", 8.0, "драма, криминал", "История четырёх друзей-наркоманов в Эдинбурге 1990-х годов. Кто-то из них пытается завязать, а кто-то озабочен только тем, как достать очередную дозу."),
        make("m154", 744776, "T2 Трейнспоттинг", "T2 Trainspotting", "2017", 7.3, "драма, комедия, криминал", "Прошло 20 лет. Рентон возвращается в единственное место, которое может считать своим домом. Они все его ждали: Кочерыжка, Кайфолом и Бегби. А вместе с ними другие старые знакомые: месть и страх, ненависть и любовь, дружба, сожаление и надежда."),
        make("m155", 527, "День сурка", "Groundhog Day", "1993", 8.1, "фэнтези, драма, мелодрама", "Телевизионный комментатор Фил Коннорс каждый год приезжает в маленький городок в штате Пенсильвания на празднование Дня сурка. Но на этот раз веселье рискует зайти слишком далеко. Время сыграло с ним злую шутку: оно взяло да и остановилось."),
        make("m156", 5502, "Назад в будущее 2", "Back to the Future Part II", "1989", 8.3, "фантастика, приключения, боевик", "Продолжение фантастической истории о приключениях американского подростка во времени. На этот раз с помощью модернизированной Доком машины времени Марти из 80-х попадает в будущее. Дети Марти в беде, и их надо выручать. Приходится повозиться со злодеем..."),
        make("m157", 7103, "Назад в будущее 3", "Back to the Future Part III", "1990", 8.2, "фантастика, комедия, приключения", "Несмотря на просьбы Дока не навещать его в XIX веке, Марти вновь хочет вмешаться в ход событий и на машине времени уносится в 1885 год, навстречу Дикому Западу."),
        make("m158", 339, "Индиана Джонс: В поисках утраченного ковчега", "Raiders of the Lost Ark", "1981", 8.0, "приключения, боевик, комедия", "Известный археолог и специалист по оккультным наукам доктор Джонс получает опасное задание от правительства США. Он должен отправиться на поиски уникальной реликвии — священного Ковчега."),
        make("m159", 472, "Индиана Джонс и последний крестовый поход", "Indiana Jones and the Last Crusade", "1989", 8.1, "приключения, боевик, комедия", "На этот раз бесстрашный Индиана разыскивает самую таинственную реликвию в истории человечества — Святой Грааль. В этом археологу помогает его отец, профессор Джонс старший."),
        make("m160", 38904, "Индиана Джонс и Королевство хрустального черепа", "Indiana Jones and the Kingdom of the Crystal Skull", "2008", 6.8, "фантастика, боевик, триллер", "1957 год, разгар холодной войны. Советские солдаты, возглавляемые агентом Ириной Спалько, похищают Мэрион Рэйвенвуд — давнюю возлюбленную Индианы Джонса, ставя профессора перед выбором: бездействие и смерть Мэрион или помощь советской разведке в поисках…"),
        make("m161", 468846, "Индиана Джонс и колесо судьбы", "Indiana Jones and the Dial of Destiny", "2023", 6.4, "фантастика, боевик, приключения", "Неувядающий авантюрист и пытливый археолог-исследователь по-прежнему в седле. На этот раз ему придётся столкнуться с непростой задачей, которую решить на раз-два вряд ли получится."),
        make("m162", 471, "Крепкий орешек", "Die Hard", "1988", 8.0, "боевик, триллер, криминал", "В суперсовременном небоскребе Лос-Анджелеса полицейский Джон Макклейн ведет смертельную схватку с бандой политических террористов, взявших в заложники два десятка человек, в число которых попадает и его жена."),
        make("m163", 7374, "Крепкий орешек 2", "Die Hard 2", "1990", 7.8, "боевик", "В канун Рождества группа террористов захватила международный аэропорт и теперь удерживает тысячи путешествующих в качестве заложников. Террористы - банда отступников из первоклассно вооруженных коммандос, возглавляемых одержимым жестокостью офицером."),
        make("m164", 8162, "Крепкий орешек 3: Возмездие", "Die Hard with a Vengeance", "1995", 7.7, "боевик, криминал", "Террорист Саймон устраивает взрыв в центре Нью-Йорка. Он не требует денег и не выдвигает политических требований. Он лишь хочет сыграть в игру, участником которой должен стать временно отстранённый полицейский Джон Макклейн, иначе прогремит следующий взрыв."),
        make("m165", 9544, "Крепкий орешек 4.0", "Live Free or Die Hard", "2007", 7.3, "боевик", "После ссоры с дочерью, с которой у него сложные отношения, полицейский Джон Макклейн отправляется забрать хакера Мэтта Фаррела, чтобы доставить его в отдел киберпреступлений ФБР."),
        make("m166", 500617, "Хороший день, чтобы умереть", "A Good Day to Die Hard", "2013", 4.9, "боевик, триллер", "Джон МакКлейн прибывает в Москву, чтобы вызволить из тюрьмы своего непредсказуемого сына, но холодная голова и железные мускулы вязнут в паутине российской действительности."),
        make("m167", 6462, "Рокки", "Rocky", "1976", 8.0, "драма, спорт", "Филадельфия. Рокки Бальбоа — молодой боксёр, который живёт в захудалой квартирке и еле сводит концы с концами, занимаясь выбиванием долгов для своего босса Тони Гаццо и периодически участвуя в боях."),
        make("m168", 7275, "Рокки 2", "Rocky II", "1979", 7.8, "драма, спорт", "После тяжёлого боя с Аполло Кридом Рокки Бальбоа залечивает раны. Он решает бросить спорт и начать новую спокойную жизнь. Однако призовые деньги быстро растаяли, а с новой работой у Рокки не складывается."),
        make("m169", 7272, "Рокки 3", "Rocky III", "1982", 7.4, "драма, спорт", "Одержав победу над Аполло Кридом, Рокки Бальбоа купается в лучах славы. Его окружает роскошь и престиж. Он с легкостью разделывается со всеми претендентами на его чемпионский пояс."),
        make("m170", 7271, "Рокки 4", "Rocky IV", "1985", 7.1, "драма, спорт", "Счастливую семейную жизнь Рокки Бальбоа обрывает трагедия. Его друг и тренер Аполло Крид соглашается принять участие в показательном поединке с чемпионом мира среди боксёров-любителей Иваном Драго, капитаном Советской Армии."),
        make("m171", 195273, "Рокки Бальбоа", "Rocky Balboa", "2006", 7.4, "драма, спорт", "Рокки отошел от дел, занявшись ресторанным бизнесом. Он всё ещё тяжело переживает смерть своей жены Эдриан."),
        make("m172", 782932, "Крид: Наследие Рокки", "Creed", "2015", 7.1, "боевик, драма, спорт", "В центре внимания сын Аполло Крида – первого серьезного соперника Рокки Бальбоа на ринге, впоследствии ставшего лучшим другом героя."),
        make("m173", 1043955, "Крид 2", "Creed II", "2018", 6.7, "боевик, драма, спорт", "Жизнь Адониса Крида превратилась в череду компромиссов. Пока он разрывается между долгом и тренировками к следующему большому бою, судьба готовит ему новую невыполнимую миссию."),
        make("m174", 1332213, "Крид 3", "Creed 3", "2023", 6.3, "боевик, драма, спорт", "На свободу после длительного тюремного заключения выходит друг детства Крида и бывший вундеркинд бокса Дэмиан «Дама» Андерсон, который горит желанием доказать, что заслуживает своего шанса на ринге."),
        make("m175", 4087, "Рэмбо: Первая кровь", "First Blood", "1982", 7.9, "боевик", "Ветеран войны во Вьетнаме Джон Рэмбо путешествует по стране, навещая боевых товарищей. В небольшом городке его арестовывает «за бродяжничество» шериф Тисл, который считает, что таким, как Рэмбо, здесь не место."),
        make("m176", 6352, "Рэмбо: Первая кровь 2", "Rambo: First Blood Part II", "1985", 6.8, "боевик, триллер, приключения", "Джон Рэмбо отбывает наказание в тюрьме строгого режима. Он смирился со своей участью, но несмотря на свое положение, он продолжает чтить основные заповеди военного братства: верить напарнику, прикрывать его спину, отдать свою жизнь за него и свою страну."),
        make("m177", 8168, "Рэмбо III", "Rambo III", "1988", 5.8, "боевик, триллер, приключения", "Ветеран вьетнамской войны Джон Рэмбо, уставший от своих военных и гражданских подвигов, поселяется в буддистском монастыре. Однако долго пребывать в мире ему не приходится."),
        make("m178", 104952, "Рэмбо IV", "Rambo", "2008", 6.9, "боевик", "Джон Рэмбо ведёт уединённый образ жизни в небольшой деревушке в Таиланде. Уставший от войны и кровопролития, избегая проблем, он живёт мирной жизнью, занимаясь отловом и продажей змей."),
        make("m179", 841738, "Рэмбо: Последняя кровь", "Rambo: Last Blood", "2019", 6.3, "боевик, триллер, криминал", "Он хранил секреты всю жизнь, но пришло время взглянуть в глаза прошлому. В последний раз собраться и стать безжалостной машиной для убийства. Рэмбо снова встанет на смертельно опасный путь – путь мести, который ему придется пройти до конца."),
        make("m180", 325, "Крёстный отец", "The Godfather", "1972", 8.7, "драма, криминал", "Криминальная сага, повествующая о нью-йоркской сицилийской мафиозной семье Корлеоне. Фильм охватывает период 1945-1955 годов. Глава семьи, Дон Вито Корлеоне, выдаёт замуж свою дочь. В это время со Второй мировой войны возвращается его любимый сын Майкл."),
        make("m181", 327, "Крёстный отец 2", "The Godfather: Part II", "1974", 8.5, "драма, криминал", "Для дона Корлеоне и его сына не существует моральных преград на пути к достижению целей. Они превращают мафию, построенную по патриархальным сицилийским законам, в весьма прагматичную, жесткую корпорацию, плавно интегрируя её в большой бизнес Америки."),
        make("m182", 4500, "Крёстный отец 3", "The Godfather: Part III", "1990", 7.9, "криминал, драма, триллер", "Через 20 лет Майкл Корлеоне решает заняться легальным бизнесом. Однако противодействие внутри клана заставляет его вспомнить об испытанных кровавых методах общения с противником."),
        make("m183", 4695, "Лицо со шрамом", "Scarface", "1983", 8.2, "драма, криминал, боевик", "Весной 1980 года был открыт порт Мэйриэл Харбор, и тысячи кубинских беженцев ринулись в Соединенные Штаты на поиски Американской Мечты. Один из них нашел ее на залитых солнцем улицах Майами."),
        make("m184", 469, "Однажды в Америке", "Once Upon a Time in America", "1984", 8.3, "драма, криминал", "В бурные двадцатые годы, когда Америка веселилась под звуки джаза, и каждый бродяга мечтал стать миллионером, в трущобах Нью-Йорка встретились несколько отчаянных парней."),
        make("m185", 349, "Хороший, плохой, злой", "Il buono, il brutto, il cattivo", "1966", 8.5, "боевик, криминал", "Разгар Гражданской войны, Дикий Запад. По воле судьбы трое мужчин вынуждены объединить усилия в поисках украденного золота. Но совместная работа — не самое подходящее занятие для таких отъявленных бандитов."),
        make("m186", 586397, "Джанго освобождённый", "Django Unchained", "2012", 8.3, "боевик, драма, комедия", "Шульц — эксцентричный охотник за головами, который выслеживает и отстреливает самых опасных преступников. Он освобождает раба по имени Джанго, поскольку тот может помочь ему в поисках трёх бандитов."),
        make("m187", 394, "Бешеные псы", "Reservoir Dogs", "1991", 8.1, "криминал, драма, триллер", "Это должно было стать идеальным преступлением. Задумав ограбить ювелирный магазин, криминальный босс Джо Кэбот собрал вместе шестерых опытных и совершенно незнакомых друг с другом преступников."),
        make("m188", 2717, "Убить Билла. Фильм 1", "Kill Bill: Vol. 1", "2003", 7.7, "боевик, триллер, криминал", "В беременную наёмную убийцу по кличке Чёрная Мамба во время бракосочетания стреляет человек по имени Билл. Но голова у женщины оказалась крепкой — пролежав четыре года в коме, бывшая невеста приходит в себя. Она горит желанием найти предателей."),
        make("m189", 47015, "Убить Билла. Фильм 2", "Kill Bill: Vol. 2", "2004", 7.7, "боевик, триллер, криминал", "Убив двух человек из банды, Невеста лишь наполовину приблизилась к цели. Теперь на очереди Бад и Элли Драйвер. Еще два опасных шага перед последней схваткой, в которой она должна убить Билла."),
        make("m190", 273064, "Доказательство смерти", "Death Proof", "2007", 7.1, "боевик, триллер, криминал", "Три чирлидерши решают развлечься и отправляются в местную забегаловку. Они даже не подозревают, что на этот раз их ждет особый интерес со стороны мужчин. Каскадер Майк украдкой наблюдает за ними из своего автомобиля."),
        make("m191", 961715, "Дэдпул 2", "Deadpool 2", "2018", 7.4, "фантастика, боевик, комедия", "Единственный и неповторимый болтливый наемник вернулся! Ещё более масштабный, ещё более разрушительный и даже ещё более голозадый чем прежде!"),
        make("m192", 1008444, "Дэдпул и Росомаха", "Deadpool & Wolverine", "2024", 7.4, "фантастика, боевик, комедия", "Уэйд Уилсон попадает в организацию «Управление временными изменениями», что вынуждает его вернуться к своему альтер-эго Дэдпулу и изменить историю с помощью Росомахи."),
        make("m193", 81288, "Трансформеры", "Transformers", "2007", 7.6, "фантастика, боевик", "В течение многих столетий две расы роботов-инопланетян — Автоботы и Десептиконы — вели войну, ставкой в которой была судьба Вселенной. И вот война докатилась до Земли."),
        make("m194", 373391, "Трансформеры: Месть падших", "Transformers: Revenge of the Fallen", "2009", 7.1, "фантастика, боевик, приключения", "Прошло два года с тех пор, как юный Сэм Уитвикки спас Вселенную, предотвратив глобальную битву между враждующими воинственными расами инопланетных роботов."),
        make("m195", 452899, "Трансформеры 3: Тёмная сторона Луны", "Transformers: Dark of the Moon", "2011", 6.9, "фантастика, боевик, приключения", "Американское правительство долго скрывало тайну первой высадки человека на Луну. Оказывается, 20 июля 1969 года совершив посадку на Луне, американские астронавты обнаружили разбившийся корабль автоботов и останки роботов."),
        make("m196", 651857, "Трансформеры: Эпоха истребления", "Transformers: Age of Extinction", "2014", 6.1, "фантастика, боевик, приключения", "Автоботы и десептиконы оставили человечество собирать планету по кусочкам. Между тем группа могущественных бизнесменов и гениальных ученых пытается извлечь уроки из ошибок прошлого и улучшить технологии до такой степени, чтобы выйти за пределы…"),
        make("m197", 811609, "Трансформеры: Последний рыцарь", "Transformers: The Last Knight", "2017", 5.8, "фантастика, боевик, приключения", "Оптимус Прайм исчез. Люди ведут войну с Трансформерами. Ключ к нашему будущему погребен в тайнах прошлого, в скрытой истории Трансформеров на Земле… Миссия по спасению мира ложится на плечи разношерстной компании, состоящей из Кейда Йегера, Бамблби…"),
        make("m198", 952241, "Бамблби", "Bumblebee", "2018", 6.7, "фантастика, боевик, приключения", "1987 год. Скрываясь от преследования, Бамблби прибывает на Землю, где тут же сталкивается с военными."),
        make("m199", 937438, "Трансформеры: Восхождение Звероботов", "Transformers: Rise of the Beasts", "2023", 5.5, "фантастика, боевик, приключения", "1994 год. Стажер музея Елена Уоллес и бывший военный эксперт по электронике Ной Диас оказываются втянуты в древний конфликт, связанный с максималами и террорконами."),
        make("m200", 3961, "Миссия невыполнима", "Mission: Impossible", "1996", 7.5, "боевик, триллер, приключения", "Агент ЦРУ Итан Хант оказался в положении подозреваемого в предательстве «крота», из-за которого погибли несколько членов его команды, включая руководителя группы Джима Фелпса. В живых осталась еще только коллега Ханта - жена Фелпса агент Клэр."),
        make("m201", 3447, "Миссия невыполнима 2", "Mission: Impossible II", "2000", 6.8, "боевик, триллер, приключения", "Если мир внезапно оказывается перед лицом ужасной катастрофы, есть лишь один человек, который может исправить это ужасное положение. Его имя Итан Хант, он прирожденный специалист по разрешению самых неразрешимых ситуаций."),
        make("m202", 9552, "Миссия невыполнима 3", "Mission: Impossible III", "2006", 7.0, "боевик, триллер, приключения", "Суперагент Итан Хант решил расстаться с оперативной работой и заняться подготовкой курсантов. Он даже решил жениться на привлекательной, ни о чём не ведающей Джулии."),
        make("m203", 472362, "Миссия невыполнима: Протокол Фантом", "Mission: Impossible - Ghost Protocol", "2011", 7.3, "боевик, триллер, приключения", "Специальный агент отряда «Миссия невыполнима» Итан Хант и его коллеги несправедливо обвинены в причастности к взрыву Кремля."),
        make("m204", 678549, "Миссия невыполнима: Племя изгоев", "Mission: Impossible - Rogue Nation", "2015", 7.1, "боевик, триллер, приключения", "Когда ОМН распускают, и Итан Хант остается не у дел, его команда неожиданно сталкивается с разветвленной международной сетью высокопрофессиональных спецагентов — Синдикатом."),
        make("m205", 926540, "Миссия невыполнима: Последствия", "Mission: Impossible - Fallout", "2018", 7.3, "боевик, триллер, приключения", "После того, как агент ЦРУ Итан Хант поймал Соломона Лейна, его последователи, называющие себя «Апостолы» пытаются совершить ядерную катастрофу, заполучив украденный плутоний."),
        make("m206", 1229684, "Миссия невыполнима: Смертельная расплата. Часть 1", "Mission: Impossible VII", "2023", 7.1, "боевик, триллер, приключения", "Итан Хант и его команда противостоят системе искусственного интеллекта Entity, которая вышла из-под контроля и стала угрозой человечества."),
        make("m207", 1229683, "Миссия невыполнима: Финальная расплата", "Mission: Impossible - The Final Reckoning", "2025", 6.9, "боевик, триллер, приключения", "Искусственный интеллект Entity готовится уничтожить человечество, постепенно перехватывая контроль над ядерными арсеналами мировых держав."),
        make("m208", 885658, "Джон Уик 2", "John Wick: Chapter Two", "2017", 7.2, "боевик, триллер, криминал", "Когда бывший коллега Джона решает взять под свой контроль таинственную гильдию убийц, Уик вынужден выйти из отставки. Ведомый кровавой клятвой Джон отправляется в Рим, где ему придется сразиться с одними из самых опасных киллеров в мире."),
        make("m209", 1009536, "Джон Уик 3", "John Wick: Chapter 3 - Parabellum", "2019", 7.1, "боевик, триллер, криминал", "Суперкиллер Джон Уик после нарушения кодекса тайной гильдии ассасинов получает статус изгоя — экскомьюникадо. За его голову назначена цена в 14 миллионов долларов, и армия самых жестоких профессиональных убийц со всего мира открывает на него кровавую охоту."),
        make("m210", 1267348, "Джон Уик 4", "John Wick: Chapter 4", "2023", 7.6, "боевик, триллер, криминал", "Оставляя за собой горы трупов, Джон Уик продолжает скрываться от всевозможных наёмных убийц, и теперь охоту на него возглавляет молодой и честолюбивый член Правления по имени Маркиз."),
        make("m211", 4540126, "Дюна: Часть вторая", "Dune: Part Two", "2024", 8.2, "фантастика, боевик, драма", "Герцог Пол Атрейдес присоединяется к фрименам, чтобы стать Муад Дибом, одновременно пытаясь остановить наступление войны."),
        make("m212", 478052, "Барби", "Barbie: The Movie", "2023", 6.6, "комедия, приключения, фэнтези", "Самая обыкновенная стереотипная Барби живёт в великолепном розовом Барбиленде, и каждый её день идеален."),
        make("m213", 1343908, "Достать ножи: Стеклянная луковица", "Knives Out 2", "2022", 6.8, "детектив, комедия, криминал", "Май 2020 года. Сидящим на карантине губернаторше, учёному, бывшей модели и стримеру приходят ящики-головоломки с приглашениями от их общего друга, технологического миллиардера Майлза Брона, посетить особняк на частном греческом острове и принять участие…"),
        make("m214", 468466, "Гравитация", "Gravity", "2013", 7.4, "фантастика, триллер, драма", "Доктор Райан Стоун, блестящий специалист в области медицинского инжиниринга, отправляется в свою первую космическую миссию под командованием ветерана астронавтики Мэтта Ковальски, для которого этот полет - последний перед отставкой."),
        make("m215", 517988, "Время", "In Time", "2011", 7.3, "фантастика, мелодрама, боевик", "Недалёкое будущее. Человечество перестало стареть после 25 лет, а время стало единственной валютой. Теперь богачи могут жить вечно, а простые люди, чтобы не умереть, вынуждены каждый день бороться за существование, продлевая жизненный цикл."),
        make("m216", 724703, "Виноваты звёзды", "The Fault in Our Stars", "2014", 7.8, "драма, мелодрама", "Хэйзел больна раком. Несмотря на то, что болезнь временно отступила, девушка не чувствует ни капли радости. Она ходит в группу поддержки, где однажды знакомится с Огастусом Уотерсом и моментально влюбляется в него."),
        make("m217", 841081, "Ла-Ла Ленд", "La La Land", "2016", 8.0, "музыка, драма, мелодрама", "Однажды старлетка, которая между прослушиваниями подаёт кофе состоявшимся кинозвёздам, и фанатичный джазовый музыкант, вынужденный подрабатывать в заштатных барах, встречаются и влюбляются. Но пришедший к влюблённым успех начинает подтачивать их отношения."),
        make("m218", 463724, "Великий Гэтсби", "The Great Gatsby", "2013", 7.9, "драма, мелодрама", "Весной 1922 года, в эпоху разлагающейся морали, блистательного джаза и «королей контрабандного алкоголя», Ник Каррауэй приезжает из Среднего Запада в Нью-Йорк."),
        make("m219", 722827, "Бёрдмэн", "Birdman or (The Unexpected Virtue of Ignorance)", "2014", 7.7, "драма, комедия", "В центре сюжета бывший актер, некогда сыгравший роль популярного супергероя Бёрдмэна, и теперь, переступая через свое эго, он решает принять участие в новой бродвейской постановке с целью вернуть себе былую славу, блеск и величие."),
        make("m220", 522941, "Выживший", "The Revenant", "2015", 7.9, "приключения, боевик, драма", "Охотник Хью Гласс серьезно ранен на неизведанных просторах американского Дикого Запада. Товарищ Хью по отряду покорителей новых земель Джон Фицжеральд предательски оставляет его умирать в одиночестве."),
        make("m221", 635772, "Игра в имитацию", "The Imitation Game", "2014", 7.8, "биография, военный, драма", "Английский математик и логик Алан Тьюринг пытается взломать код немецкой шифровальной машины Enigma во время Второй мировой войны."),
        make("m222", 683999, "Отель «Гранд Будапешт»", "The Grand Budapest Hotel", "2014", 8.0, "комедия, приключения, детектив", "Фильм рассказывает об увлекательных приключениях легендарного консьержа Густава и его юного друга, портье Зеро Мустафы."),
        make("m223", 819101, "Омерзительная восьмёрка", "The Hateful Eight", "2015", 8.0, "боевик, криминал, триллер", "США после Гражданской войны. Легендарный охотник за головами Джон Рут по кличке Вешатель конвоирует заключенную. По пути к ним прибиваются еще несколько путешественников."),
        make("m224", 1047883, "Однажды в Голливуде", "Once Upon a Time in...  Hollywood", "2019", 7.7, "драма, комедия", "1969 год, золотой век Голливуда уже закончился. Известный актёр Рик Далтон и его дублер Клифф Бут пытаются найти свое место в стремительно меняющемся мире киноиндустрии."),
        make("m225", 9691, "Бесславные ублюдки", "Inglourious Basterds", "2009", 8.1, "боевик, драма, комедия", "Вторая мировая война. В оккупированной немцами Франции группа американских солдат-евреев наводит страх на нацистов, жестоко убивая и скальпируя солдат."),
        make("m226", 355, "Пианист", "The Pianist", "2002", 8.5, "драма, военный, биография", "Фильм снят по автобиографии Владислава Шпильмана, одного из лучших пианистов Польши 30-х годов прошлого века. Главный герой фильма — Владек — занимается искусством до тех пор, пока территорию Польши не занимают нацисты."),
        make("m227", 381, "Жизнь прекрасна", "La vita è bella", "1997", 8.6, "военный, комедия, драма", "Во время Второй мировой войны из Италии в концлагерь были отправлены евреи - отец с маленьким сыном. Жена-итальянка добровольно последовала за ними."),
        make("m228", 3442, "Троя", "Troy", "2004", 8.1, "боевик, история, драма", "1193 год до нашей эры. Парис украл прекрасную Елену, жену царя Спарты Менелая. За честь Менелая вступается его брат — царь Микен Агамемнон. Его армия под предводительством Ахиллеса подходит к Трое и берёт город в осаду."),
        make("m229", 2602, "Царство небесное", "Kingdom of Heaven", "2005", 7.7, "боевик, драма, военный", "Франция, XII век. Молодой кузнец Бэлиан вынужден бежать со своей родины. Он присоединяется к отряду крестоносцев, во главе которого стоит его отец. В одной из битв тот получает тяжёлое ранение и перед смертью посвящает сына в рыцари."),
        make("m230", 81924, "300 спартанцев", "300 спартанцев", "2006", 7.7, "боевик, драма", "Рассказ о кровопролитной битве при Фермопилах в 480 году до н. э., в которой триста отважных спартанцев во главе с царем Леонидом преградили путь многотысячной армии персидского царя Ксеркса."),
        make("m231", 345, "Молчание ягнят", "The Silence of the Lambs", "1991", 8.3, "триллер, детектив, криминал", "Психопат похищает и убивает молодых женщин по всему Среднему Западу. ФБР, уверенное, что все преступления совершены одним и тем же человеком, поручает агенту Клариссе Старлинг встретиться с заключенным-маньяком Ганнибалом Лектером, который мог бы помочь…"),
        make("m232", 409, "Сияние", "The Shining", "1980", 7.8, "триллер, драма, ужасы", "Джек Торренс с женой и сыном приезжает в элегантный отдалённый отель, чтобы работать смотрителем во время мертвого сезона. Торренс здесь раньше никогда не бывал. Или это не совсем так? Ответ лежит во мраке, сотканном из преступного кошмара."),
        make("m233", 344, "Психо", "Psycho", "1960", 8.1, "триллер, ужасы, детектив", "Мэрион Крэйн недовольна романом с разведенным мужчиной, который уделяет ей внимание только наездами. Поэтому девушка крадет на работе крупную сумму и в спешке бежит из города."),
        make("m234", 430, "Шрек", "Shrek", "2001", 8.2, "мультфильм, фэнтези, мелодрама", "Жил да был в сказочном государстве большой зеленый великан по имени Шрэк. Жил он в гордом одиночестве в лесу, на болоте, которое считал своим."),
        make("m235", 2360, "Король Лев", "The Lion King", "1994", 8.8, "мультфильм, музыка, фэнтези", "У величественного Короля-Льва Муфасы рождается наследник по имени Симба. Уже в детстве любознательный малыш становится жертвой интриг своего завистливого дяди Шрама, мечтающего о власти."),
        make("m236", 279102, "ВАЛЛ·И", "WALL·E", "2008", 8.4, "мультфильм, фантастика, приключения", "Робот ВАЛЛ·И из года в год прилежно трудится на опустевшей Земле, очищая нашу планету от гор мусора, которые оставили после себя улетевшие в космос люди."),
        make("m237", 89514, "Рататуй", "Ratatouille", "2007", 8.1, "мультфильм, приключения, комедия", "Крыс Реми обладает уникальным вкусом. Он готов рисковать собственной жизнью, чтобы посмотреть любимое кулинарное шоу и раздобыть какую-нибудь приправку или просто свежий продукт."),
        make("m238", 679486, "Тайна Коко", "Coco", "2017", 8.7, "мультфильм, фэнтези, комедия", "12-летний Мигель живёт в мексиканской деревушке в семье сапожников и тайно мечтает стать музыкантом. Тайно, потому что в его семье музыка считается проклятием."),
        make("m239", 645118, "Головоломка", "Inside Out", "2015", 8.1, "мультфильм, семейный, комедия", "В голове у обычной 11-летней школьницы Райли живут пять базовых эмоций: Радость, Грусть, Страх, Гнев и Отвращение. Каждый день они помогают девочке справляться с проблемами, руководя всеми её поступками."),
        make("m240", 458, "Корпорация монстров", "Monsters, Inc.", "2001", 8.1, "мультфильм, фэнтези, комедия", "Склизкий гад в сливном бачке, мохнатый зверь, похожий на чудовище из «Аленького цветочка», гигантские мокрицы под кроватью — все они существуют на самом деле. Все, что им нужно — пугать детей, потому что из детских криков они получают электричество."),
        make("m241", 370, "Унесённые призраками", "Sen to Chihiro no kamikakushi", "2001", 8.6, "мультфильм, фэнтези, приключения", "Тихиро с мамой и папой переезжает в новый дом. Заблудившись по дороге, они оказываются в странном пустынном городе, где их ждет великолепный пир."),
        make("m242", 49684, "Ходячий замок", "Howl no Ugoku Shiro", "2004", 8.3, "мультфильм, фэнтези, мелодрама", "Злая ведьма заточила 18-летнюю Софи в тело старухи. Девушка-бабушка бежит из города куда глаза глядят и встречает удивительный дом на ножках, где знакомится с могущественным волшебником Хаулом и демоном Кальцифером."),
        make("m243", 6006, "Мадагаскар", "Madagascar", "2005", 7.8, "мультфильм, комедия, приключения", "Неунывающие обитатели зоопарка Нью-Йорка — лев Алекс, зебра Марти, жираф Мелман и бегемотиха Глория — оказываются на свободе и попадают на далёкий остров, где им предстоит научиться выживать в дикой природе."),
        make("m244", 707, "Ледниковый период", "Ice Age", "2002", 8.0, "мультфильм, комедия, приключения", "Чтобы избежать холода, приближающегося из-за наступления ледникового периода, животные мигрируют на юг. Однако одинокий, угрюмый мамонт Манфред и бесшабашный ленивец Сид решают остаться. Случайно эта парочка наталкивается на человеческого детёныша."),
        make("m245", 103734, "Кунг-фу Панда", "Kung Fu Panda", "2008", 7.8, "мультфильм, фэнтези, боевик", "Спасение Долины Мира и всех ее обитателей от непобедимого и безжалостного мастера Тай Лунга должно лечь на плечи Воина Дракона, Избранного среди лучших из лучших, коим становится… неуклюжий, ленивый и вечно голодный панда По."),
        make("m246", 280172, "Как приручить дракона", "How to Train Your Dragon", "2010", 8.2, "мультфильм, фэнтези, приключения", "Подростку Иккингу не слишком близки традиции его героического племени, много лет ведущего войну с драконами. Парень неожиданно заводит дружбу с драконом Беззубиком, который поможет ему и другим викингам увидеть мир с совершенно другой стороны."),
        make("m247", 401177, "Сумерки", "Twilight", "2008", 6.8, "фэнтези, драма, мелодрама", "Семнадцатилетняя Белла Свон переезжает к отцу в небольшой и пасмурный городок Форкс. Она без памяти влюбляется в загадочного и скрытного одноклассника, но позже узнает, что он происходит из семьи вампиров."),
        make("m248", 749540, "Kingsman: Секретная служба", "Kingsman: The Secret Service", "2015", 7.7, "боевик, комедия, приключения", "Эггси прошел службу в морской пехоте и имеет высокий интеллект. Он мог бы добиться многого, но выбрал другой путь и стал мелким преступником. Однажды он знакомится с Гарри Хартом, которому его отец когда-то спас жизнь."),
        make("m249", 1091, "Люди в чёрном", "Men in Black", "1997", 8.0, "фантастика, боевик, комедия", "Они - самый большой секрет Земли. Они работают на неофициальное правительственное агентство, регулирующее деятельность инопланетян на Земле. Они - это лучшая, последняя и единственная линия защиты Земли от отбросов вселенной."),
        make("m250", 420923, "Шерлок Холмс", "Sherlock Holmes", "2009", 8.1, "боевик, приключения, триллер", "Величайший в истории сыщик Шерлок Холмс вместе со своим верным соратником Ватсоном вступают в схватку, требующую нешуточной физической и умственной подготовки, ведь их враг представляет угрозу для всего Лондона."),
        make("m251", 695609, "Джуманджи: Зов джунглей", "Jumanji: Welcome to the Jungle", "2017", 6.9, "фэнтези, боевик, комедия", "Четверо подростков оказываются внутри игры Джуманджи. Их ждет схватка с носорогами, черными мамбами, а на каждом шагу будет подстерегать бесконечная череда ловушек и головоломок."),
        make("m252", 5492, "Вечное сияние чистого разума", "Eternal Sunshine of the Spotless Mind", "2004", 8.0, "мелодрама, фантастика, драма", "Застенчивый и меланхоличный Джоэл живёт ничем не примечательной серой и унылой жизнью. Но однажды вместо привычного рабочего маршрута молодой человек вдруг садится на электричку в другом направлении и устремляется к морю."),
        make("m253", 530, "Игры разума", "A Beautiful Mind", "2001", 8.5, "биография, драма, мелодрама", "От всемирной известности до греховных глубин — все это познал на своей шкуре Джон Форбс Нэш-младший."),
        make("m254", 351, "Красота по-американски", "American Beauty", "1999", 8.0, "драма", "Лестер Бернэм переживает кризис среднего возраста. Его не уважают и не ценят на работе, а от счастливой семьи осталась лишь видимость."),
        make("m255", 350, "Славные парни", "Goodfellas", "1990", 8.1, "драма, криминал, биография", "История о Генри Хилле — начинающем гангстере, занимающемся грабежами вместе с подельниками Джими Конвеем и Томми Де Вито, которые с легкостью убивают любого, кто встаёт у них на пути."),
        make("m256", 2494, "Казино", "Casino", "1995", 8.1, "драма, криминал", "Никто не может сравниться с Сэмом Ротстином. Никто не умеет зарабатывать деньги, как он. Никто не умеет работать так самоотверженно и аккуратно, как трудяга Сэм. За свои неоспоримые достоинства Ротстин получил кличку Ас."),
        make("m257", 386, "Чужой", "Alien", "1979", 8.1, "ужасы, фантастика, триллер", "В далеком будущем возвращающийся на Землю грузовой космический корабль перехватывает исходящий с неизвестной планеты сигнал. Экипаж, в соответствии с основными инструкциями, обязан найти и исследовать источник сигнала."),
        make("m258", 406, "Чужие", "Aliens", "1986", 8.1, "ужасы, фантастика, боевик", "Чужой – совершенный организм. Идеальная машина для убийства, чье физическое превосходство сочетается с его феноменальной жаждой уничтожения. Офицер Элен Рипли и команда космического корабля Ностромо один раз уже встретилась с такой тварью."),
        make("m259", 8366, "Нечто", "The Thing", "1982", 7.9, "ужасы, фантастика", "Команде ученых американской исследовательской станции в Антарктике предстоит столкнуться с необъяснимым кошмаром. Отрезанные от остального мира полярники вступают в схватку с инопланетной тварью, способной принимать обличье земных существ."),
        make("m260", 725190, "Одержимость", "Whiplash", "2013", 8.4, "драма, музыка", "Эндрю мечтает стать великим. Казалось бы, вот-вот его мечта осуществится. Юношу замечает настоящий гений, дирижер лучшего в стране оркестра."),
        make("m261", 276598, "Драйв", "Drive", "2011", 7.2, "криминал, драма, триллер", "Великолепный водитель – при свете дня он выполняет каскадерские трюки на съёмочных площадках Голливуда, а по ночам ведет рискованную игру. Но один опасный контракт – и за его жизнь назначена награда."),
        make("m262", 575613, "Бегущий в лабиринте", "The Maze Runner", "2014", 6.8, "фантастика, триллер, приключения", "Главный герой — подросток Томас, который просыпается в лифте, но ничего не помнит, кроме своего имени. Он оказывается среди других подростков, научившихся выживать в замкнутом пространстве. Раз в 30 дней прибывает новый мальчик."),
        make("m263", 468581, "Голодные игры", "The Hunger Games", "2012", 7.3, "фантастика, боевик, триллер", "Будущее. Деспотичное государство ежегодно устраивает показательные игры на выживание, за которыми в прямом эфире следит весь мир. В этот раз участвовать будут юная Китнисс и тайно влюбленный в нее Пит."),
        make("m264", 760326, "Люси", "Lucy", "2014", 6.8, "боевик, фантастика", "Еще вчера она была просто сексапильной блондинкой, а сегодня — самое опасное и смертоносное создание на планете со сверхъестественными способностями и интеллектом."),
        make("m265", 462606, "Области тьмы", "Limitless", "2011", 8.0, "триллер, драма, фантастика", "Нью-йоркский писатель Эдди, желая преодолеть чёрную полосу в жизни, принимает засекреченный препарат под названием NZT. Таблетка выводит мозг парня на работу в нереальной мощности."),
        make("m266", 692861, "Исчезнувшая", "Gone Girl", "2014", 8.0, "триллер, драма, детектив", "Всё было готово для празднования пятилетия супружеской жизни, когда вдруг необъяснимо пропала виновница торжества."),
        make("m267", 104938, "В погоне за счастьем", "The Pursuit of Happyness", "2006", 8.3, "драма, биография", "Крис Гарднер – отец-одиночка. Воспитывая пятилетнего сына, Крис изо всех сил старается сделать так, чтобы ребенок рос счастливым. Работая продавцом, он не может оплатить квартиру, и их выселяют."),
        make("m268", 81555, "Загадочная история Бенджамина Баттона", "The Curious Case of Benjamin Button", "2008", 8.1, "драма, фэнтези", "Фильм о мужчине, который родился в возрасте 80 лет, а затем… начал молодеть. Этот человек, как и каждый из нас, не мог остановить время."),
        make("m269", 505851, "Грань будущего", "Edge of Tomorrow", "2014", 7.9, "фантастика, боевик, приключения", "В недалёком будущем раса инопланетян вторгается на Землю. Никакая армия человечества не может им противостоять. Майор Уильям Кейдж умирает в бою, но случается невероятное — он оказывается во временной петле."),
        make("m270", 470179, "Обливион", "Red Riding Hood", "2011", 6.1, "ужасы, фэнтези, триллер", "Валери — девочке в красном плаще — предстоит раскрыть, кто же в её родной деревушке является оборотнем."),
        make("m271", 546915, "Тихоокеанский рубеж", "Pacific Rim", "2013", 7.0, "фантастика, боевик, приключения", "Когда из морских глубин поднялись легионы чудовищ, известных как кайдзю, началась война, которой суждено было забрать миллионы жизней и свести «человеческие ресурсы» почти к нулю всего за несколько лет."),
        make("m272", 261636, "Война миров Z", "World War Z", "2013", 7.0, "ужасы, фантастика, боевик", "Бывший сотрудник ООН Джерри Лэйн оказывается в эпицентре эпидемии неизвестного вируса, который за считанные секунды превращает людей в зомби."),
        make("m273", 902939, "Малыш на драйве", "Baby Driver", "2017", 7.2, "боевик, драма, криминал", "Молодой парень по прозвищу Малыш обожает стильную музыку, быструю езду и адреналин в крови. Вся его жизнь — это сплошные погони и перестрелки, ведь он работает водителем, который помогает бандитам скрыться с места преступления."),
        make("m274", 602373, "Голодные игры: И вспыхнет пламя", "The Hunger Games: Catching Fire", "2013", 7.5, "фантастика, боевик, триллер", "Сумев выжить на безжалостных Голодных играх, Китнисс Эвердин и Пит Мелларк возвращаются домой. Но теперь они в еще большей опасности, так как своим отказом играть по правилам на Арене бросили вызов Капитолию."),
        make("m275", 161066, "Мадагаскар 2", "Madagascar: Escape 2 Africa", "2008", 7.6, "мультфильм, комедия, приключения", "Полная опасностей жизнь на Мадагаскаре не оправдала ожиданий привыкших к комфорту Нью-Йоркского зоопарка животных - льва Алекса, зебры Марти, жирафа Мелмана и бегемотихи Глории - и друзья решают сбежать с острова."),
        make("m276", 422792, "Мадагаскар 3", "Madagascar 3: Europe's Most Wanted", "2012", 7.4, "мультфильм, комедия, приключения", "Лев Алекс, зебра Марти, гиппопотамиха Глория и жираф Мелман, а также король Джулиан, Морис, Морт и Пингвины все еще пытаются вернуться в Нью-Йорк. На этот раз их путь пройдет через Европу, где они откроют свой цирк."),
        make("m277", 86204, "Ледниковый период 2: Глобальное потепление", "Ice Age: The Meltdown", "2006", 7.6, "мультфильм, комедия, приключения", "Саблезубый тигр Диего, мамонт Манфред, грызун Скрэт и ленивец Сид дожили до глобального потепления. С одной стороны, это круто - ледяная пустыня превратилась в настоящий аквапарк, где можно принимать теплые ванны и резвиться под сенью струй."),
        make("m278", 392930, "Ледниковый период 3: Эра динозавров", "Ice Age: Dawn of the Dinosaurs", "2009", 7.6, "мультфильм, комедия, приключения", "К событиям «Ледникового периода 3» жизнь главных героев мультфильма потерпела некоторые изменения."),
        make("m279", 427878, "Кунг-фу Панда 2", "Kung Fu Panda 2", "2011", 7.4, "мультфильм, фэнтези, боевик", "Панда По наконец-то исполнит свою мечту, станет Воином Дракона и со своими друзьями и мастерами кунг-фу — Неистовой Пятеркой — защитит Великую Долину от страшного злодея и его легиона..."),
        make("m280", 692865, "Кунг-фу Панда 3", "Kung Fu Panda 3", "2016", 7.3, "мультфильм, фэнтези, боевик", "Воссоединившись со своим давно потерянным отцом, По отправляется в тайный рай для панд, где его ожидает встреча с множеством веселых сородичей. Однако вскоре злодей Кай начинает зачистку - он уничтожает кунг-фу мастеров по всему Китаю."),
        make("m281", 512883, "Как приручить дракона 2", "How to Train Your Dragon 2", "2014", 8.0, "мультфильм, фэнтези, комедия", "С момента примирения викингов и драконов прошло пять лет. Пока Астрид, Сморкала и остальные ребята проводят время, соревнуясь друг с другом в популярных на острове драконьих гонках, Иккинг и Беззубик путешествуют по небу, составляя карту неизвестных…"),
        make("m282", 706655, "Как приручить дракона 3", "How to Train Your Dragon: The Hidden World", "2019", 7.8, "мультфильм, фэнтези, боевик", "Когда-то викинги жили в гармонии с драконами. В те времена они делили радость, горе… и последние штаны. Казалось, что так будет всегда, но появление загадочной Дневной Фурии изменило жизнь острова."),
        make("m283", 5102255, "Головоломка 2", "Inside Out 2", "2024", 7.7, "мультфильм, комедия, семейный", "Райли уже подросток, и штаб-квартира в её мозгу подвергается капитальному ремонту, чтобы дать место новым эмоциям. Радость, Грусть, Гнев, Страх и Отвращение никак не ожидали появления Тревожности, Зависти, Смущения и Скуки."),
        make("m284", 482, "История игрушек", "Toy Story", "1995", 8.0, "мультфильм, фэнтези, комедия", "Игрушки Энди начинают жить своей жизнью, как только он выходит из комнаты. В день рождения мальчика царит паника — все боятся появления новой игрушки, которая перетянет внимание на себя. И только любимчик Энди, ковбой Вуди, ни о чем не переживает."),
        make("m285", 7908, "В поисках Немо", "Finding Nemo", "2003", 7.9, "мультфильм, комедия, приключения", "Рыба-клоун Марлин после трагической гибели жены в одиночку растит своего единственного сына Немо. Однажды любопытный Немо, чтобы доказать, что он уже взрослый, плывет в открытый океан и попадает в неприятности. Марлин отправляется на поиски сына."),
        make("m286", 38903, "Суперсемейка", "The Incredibles", "2004", 7.6, "мультфильм, фантастика, семейный", "История семьи супергероев, члены которой уже отошли от больших дел и предпочитают жить непримечательной жизнью обычных землян. Они обладают сверхъестественными способностями и относительно легко справлялись с мировым злом."),
        make("m287", 325381, "Вверх", "Up", "2009", 8.0, "мультфильм, драма, комедия", "78-летний ворчун Карл Фредриксен считает, что жизнь обходит его стороной. Чтобы сдержать обещание, данное своей почившей жене, он решает осуществить свою мечту о великом приключении, привязав тысячи воздушных шариков к своему дому и улетев в дебри Южной…"),
        make("m288", 775276, "Зверополис", "Zootopia", "2016", 8.3, "мультфильм, комедия, детектив", "Добро пожаловать в Зверополис – современный город, населенный самыми разными животными, от огромных слонов до крошечных мышек."),
        make("m289", 840821, "Кот в сапогах 2: Последнее желание", "Puss in Boots 2: Nine Lives & 40 Thieves", "2022", 8.1, "мультфильм, комедия, приключения", "Промотав восемь жизней из девяти и до смерти испугавшись пришедшего за ним волка-охотника за головами, Кот в сапогах внимает совету врача и заселяется в дом местной кошатницы."),
        make("m290", 920265, "Человек-паук: Через вселенные", "Spider-Man: Into the Spider-Verse", "2018", 8.2, "мультфильм, фантастика, фэнтези", "Мы всё знаем о Питере Паркере. Он спас город, влюбился, а потом спасал город снова и снова… Но все это – в нашем измерении. А что если в результате работы гигантского коллайдера откроется окно из одного измерения в другое?"),
        make("m291", 441, "Принцесса Мононоке", "Mononoke-hime", "1997", 8.3, "мультфильм, фэнтези, боевик", "Убив вепря, юный принц Аситака навлек на себя смертельное проклятие. Старая знахарка предсказала, что только он сам способен изменить свою судьбу, и отважный воин отправился в опасное путешествие."),
        make("m292", 8221, "Мой сосед Тоторо", "Tonari no Totoro", "1988", 8.3, "мультфильм, фэнтези, приключения", "Сестры Сацуки и Мэй переезжают вместе с папой в деревенский дом. Однажды девочки обнаруживают, что по соседству с ними живут лесные духи — хранители леса во главе со своим могущественным и добрым повелителем Тоторо."),
        make("m293", 958722, "Твоё имя", "Kimi no na wa.", "2016", 8.4, "мультфильм, фэнтези, драма", "Токийский парень Таки и провинциальная девушка Мицуха обнаруживают, что между ними существует странная связь. Во сне они меняются телами и проживают жизни друг друга. Но однажды эта способность исчезает так же внезапно, как появилась."),
        make("m294", 1219417, "Дитя погоды", "Tenki no ko", "2019", 8.1, "мультфильм, мелодрама, фэнтези", "16-летний Ходака Морисима убегает из дома в Токио, где у него сразу кончаются деньги. Мало того, что без документов он не может найти работу, так ещё на улице идёт бесконечный дождь, и небо постоянно затянуто тучами."),
        make("m295", 474953, "Шерлок Холмс: Игра теней", "Sherlock Holmes: A Game of Shadows", "2011", 7.9, "боевик, приключения, триллер", "1891 год. В Вене и Страсбурге проходит серия терактов, организованных анархистами или националистами, а по всей Европе происходят таинственные убийства."),
        make("m296", 6379, "Люди в черном 2", "Men in Black II", "2002", 7.3, "фантастика, боевик, комедия", "Много лет назад лучший агент организации «Люди в черном» Кей получил задание особой важности. Ему поручили надёжно спрятать таинственный космический артефакт «Светоч». Проходит 25 лет и на Землю прилетает уничтожительница миров Серлина."),
        make("m297", 455773, "Люди в черном 3", "Men in Black 3", "2012", 7.3, "фантастика, боевик, комедия", "Агент Джей узнает, что никакого защитного галактического щита, способного отразить иноземный удар, не существует. Агент Кей не построил его, потому что был убит в 1969 году."),
        make("m298", 4404, "Побег из Нью-Йорка", "Escape from New York", "1981", 6.9, "фантастика, боевик, приключения", "1997 год. Весь остров Манхэттен - одна большая тюрьма строгого режима. Много лет идет Третья мировая война. Президент захвачен группой революционеров и посажен в тюрьму."),
        make("m299", 5167, "Эффект бабочки", "The Butterfly Effect", "2003", 8.2, "фантастика, триллер, драма", "Эван перенял от своего отца-психопата, ныне запертого в доме для умалишённых, странную болезнь — он не помнит некоторых эпизодов своей жизни, причем в эти моменты происходили довольно странные, а то и ужасные события."),
        make("m300", 410, "Донни Дарко", "Donnie Darko", "2001", 7.6, "фантастика, триллер, драма", "Донни Дарко — обычный старшеклассник, живет с родителями и двумя сестрами. Однажды он встречает человека в костюме кролика, который сообщает парню, что через 28 дней, 6 часов, 42 минуты и 12 секунд наступит конец света."),
        make("m301", 367, "Реквием по мечте", "Requiem for a Dream", "2000", 8.0, "драма", "Каждый стремится к своей заветной мечте. Сара Голдфарб мечтала сняться в известном телешоу, ее сын Гарольд с другом Тайроном — сказочно разбогатеть, подруга Гарольда Мэрион грезила о собственном модном магазине, но на их пути были всевозможные…"),
        make("m302", 391, "Заводной апельсин", "A Clockwork Orange", "1971", 7.9, "фантастика, криминал", "Безжалостный лидер банды подростков, совершающей убийства и изнасилования, попадает в тюрьму и подвергается специальной обработке по подавлению подсознательного стремления к насилию."),
        make("m303", 358, "Таксист", "Taxi Driver", "1976", 7.7, "триллер, драма, криминал", "Тусклый свет слепых фонарей, скелеты фабричных труб, задыхающихся в собственном дыму. Вавилонские башни небоскребов, все это — ад Нового времени, Нью-Йорк."),
        make("m304", 195434, "Старикам тут не место", "No Country for Old Men", "2007", 7.8, "триллер, драма, криминал", "Обычный работяга обнаруживает в пустыне гору трупов, набитый героином грузовик и соблазнительную сумму в два миллиона долларов наличными."),
        make("m305", 196604, "Нефть", "There Will Be Blood", "2007", 7.9, "драма", "Начало XX века. Предприниматель Дэниэл Плэйнвью ищет золото и серебро, а находит нефть. За несколько лет он становится преуспевающим нефтяником, разработавшим уже несколько скважин. Однажды он узнает про новое месторождение."),
        make("m306", 427198, "Социальная сеть", "The Social Network", "2010", 7.7, "драма, биография", "Октябрьский вечер 2003 года. Студента Гарварда Марка Цукерберга бросает его девушка. Раздосадованный Марк, подогретый алкоголем, решает отомстить и публикует злобный и оскорбительный пост в адрес бывшей подруги. Но этого парню показалось мало."),
        make("m307", 8151, "Интервью с вампиром", "Interview with the Vampire: The Vampire Chronicles", "1994", 7.9, "драма, ужасы, фэнтези", "К падкому на сенсации журналисту Маллою приходит вампир Луи, чтобы поведать историю своей жизни. В 1791 году молодой Луи, потеряв жену и ребенка, хочет умереть, но встреча с вампиром Лестатом открывает ему вечную жизнь."),
        make("m308", 10851, "Побег из Алькатраса", "Escape from Alcatraz", "1979", 7.6, "триллер, драма, криминал", "Сан-Франциско, январь 1960 года. В тюрьму-остров строгого режима Алькатрас переводят рецидивиста Фрэнка Морриса, который ранее сбегал из нескольких тюрем."),
        make("m309", 4541, "Шоу Трумана", "The Truman Show", "1998", 8.3, "драма, комедия", "Страховой агент Труман Бербэнк живёт в маленьком прибрежном городке. У него есть любящая жена и лучший друг, а каждый его день похож на предыдущий."),
        make("m310", 588, "Американский психопат", "American Psycho", "2000", 7.2, "драма, криминал, триллер", "Днем он ничем не отличается от окружающих, и в толпе вы не обратите на него внимания. Но ночью этот благовидный гражданин превращается в изощренного убийцу."),
        make("m311", 395, "Шестое чувство", "The Sixth Sense", "1999", 8.2, "детектив, фэнтези, фантастика", "Детский психиатр Малкольм Кроу сталкивается со странным случаем: девятилетнего Коула посещают страшные видения — призраки умерших. Как врач Малкольм бессилен помочь, но как человек он пытается найти ключ к ужасному миру Коула."),
        make("m312", 335, "Помни", "Memento", "2000", 7.9, "триллер, детектив, драма", "Леонард Шелби изысканно и дорого одет, ездит на новеньком «Ягуаре», но останавливается в дешевых мотелях. Он всеми силами пытается найти убийцу жены."),
        make("m313", 363, "Секреты Лос-Анджелеса", "L.A. Confidential", "1997", 7.9, "детектив, криминал, драма", "Бад Уайт и Эд Эксли работают в полиции Лос-Анджелеса. Они настолько разные, что порой ненавидят друг друга. Но их объединяет общее дело — расследование массового убийства. Оба пришли в полицию, чтобы бороться со злом, и оба — по личным причинам."),
        make("m314", 571, "Схватка", "Heat", "1995", 8.1, "боевик, драма, криминал", "Нил МакКоли - один из лучших преступников Лос-Анджелеса. Ему противостоит лучший детектив Винсент Ханна. Две сильнейшие команды сходятся друг против друга в смертельной схватке."),
        make("m315", 586584, "Семь психопатов", "Seven Psychopaths", "2012", 7.3, "комедия, криминал", "Непутевый писатель потерял вдохновение и никак не может справиться с новым сценарием. Волей случая он оказывается втянутым в похищение собаки, затеянное его эксцентричными дружками."),
        make("m316", 276295, "Залечь на дно в Брюгге", "In Bruges", "2007", 7.8, "комедия, криминал, триллер", "После того, как наемные убийцы Рэй и Кен запороли в Лондоне важное задание, их злобный шеф Гарри приказывает им отправиться в Брюгге и не высовываться."),
        make("m317", 944098, "Три билборда на границе Эббинга, Миссури", "Three Billboards Outside Ebbing, Missouri", "2017", 8.1, "драма, криминал", "Спустя несколько месяцев после убийства дочери Милдред Хейс преступники так и не найдены. Отчаявшаяся женщина решается на смелый шаг - арендует на въезде в город три билборда и оставляет на них послание главе полиции Уильяму Уиллоуби."),
        make("m318", 582101, "Дивергент", "Divergent", "2014", 6.8, "фантастика, детектив, боевик", "В антиутопическом Чикаго будущего общество разделено на пять фракций: «Эрудиция», «Дружелюбие», «Искренность», «Отречение» и «Бесстрашие». Каждый житель, достигший 16 лет, должен пройти тест, чтобы определить, к какой фракции он принадлежит."),
        make("m319", 453406, "Безумный Макс: Дорога ярости", "Mad Max: Fury Road", "2015", 7.8, "боевик, фантастика", "Преследуемый призраками прошлого Макс уверен, что лучший способ выжить — скитаться в одиночестве. Но он попадает в плен и вынужденно присоединяется к бунтарям, бегущим через пустыню от тирании Несмертного Джо."),
        make("m320", 1388409, "Фуриоса: Хроники Безумного Макса", "Furiosa: A Mad Max Saga", "2024", 7.1, "фантастика, боевик, драма", "Маленькую Фуриосу похищают из благодатных Зелёных Земель и в качестве доказательства существования этого оазиса привозят главарю банды байкеров Дементусу, а тот на глазах у девочки жестоко убивает пришедшую ей на помощь мать."),
        make("m321", 807682, "Логан", "Logan", "2017", 7.7, "фантастика, боевик, триллер", "В недалеком будущем уставший от жизни Логан заботится о больном профессоре Икс, который прячется неподалеку от мексиканской границы. Но Логан больше не сможет скрывать свое прошлое, когда встретится с юным мутантом, которого преследуют темные силы."),
        make("m322", 597687, "Люди Икс: Дни минувшего будущего", "X-Men: Days of Future Past", "2014", 7.7, "фантастика, боевик, триллер", "В недалёком будущем мутанты близки к истреблению роботами-охотниками на мутантов Стражами. Единственная надежда для мутантов выжить - предотвратить череду роковых событий, приведших к появлению Стражей."),
        make("m323", 462358, "Люди Икс: Первый класс", "X-Men: First Class", "2011", 7.7, "фантастика, боевик", "Фильм расскажет о том, как сформировались профессор Ксавьер и Магнито, о процессе основания школы профессора для детей-мутантов и, наконец, о том, что же произошло между двумя закадычными друзьями и почему они расстались."),
        make("m324", 462754, "Росомаха: Бессмертный", "The Wolverine", "2013", 6.5, "фантастика, боевик", "Новая глава приключений Росомахи развернётся в Японии, где Логану предстоит выяснить, что острее - когти Росомахи или меч Серебряного Самурая."),
        make("m325", 88173, "Алита: Боевой ангел", "Alita: Battle Angel", "2019", 7.2, "фантастика, боевик, приключения", "300 лет после Великой войны, XXVI век. Доктор Идо находит останки женщины-киборга. После починки киборг ничего не помнит, но обнаруживает, что в состоянии пользоваться боевыми приемами. Начинаются поиски утерянных воспоминаний."),
        make("m326", 538225, "Первому игроку приготовиться", "Ready Player One", "2018", 7.4, "фантастика, боевик, приключения", "2045 год. Мир погружается в хаос, и люди ищут спасения в виртуальной вселенной игры OASIS. Её создатель, гениальный и эксцентричный Джеймс Холлидей, оставляет завещание: его колоссальное состояние получит игрок, первым обнаруживший в игре цифровое…"),
        make("m475", 456, "Унесённые ветром", "Gone with the Wind", "1939", 8.5, "мелодрама, история, драма, военный", "Могучие ветры Гражданской войны в один миг уносят беззаботную юность южанки Скарлетт О`Хара, когда привычный шум балов сменяется грохотом канонад на подступах к родному дому. Для молодой женщины, вынужденной бороться за новую жизнь на разоренной земле,..."),
        make("m476", 81297, "Малышка на миллион", "Million Dollar Baby", "2004", 8.2, "драма, спорт", "Тренеру по боксу Фрэнку Данну так и не удалось воспитать чемпиона. Он владеет спортивным залом в Лос-Анджелесе, где всё ещё проводит тренировки. Дочь не отвечает на его письма, а его лучший боец подписал контракт с другим менеджером. Неожиданно в жизни..."),
        make("m477", 519, "Человек дождя", "Rain Man", "1988", 8.2, "драма", "Грубоватому и эгоистичному молодому человеку Чарли в наследство от отца достались лишь розовые кусты да «Бьюик» 1949 года, а львиная доля наследства уходит его брату-аутисту Раймонду. Задавшись целью отобрать «свою долю», Чарли похищает старшего брата. Но..."),
        make("m478", 485311, "Король говорит!", "The King's Speech", "2010", 8.1, "драма, биография, история", "1936 год. После того как его брат отрёкся от престола, герцог Йоркский соглашается на трон. Измученный сильным заиканием и сомнениями в собственных способностях руководить страной, Георг VI обращается за помощью к логопеду по имени Лайонел Лог."),
        make("m479", 408410, "Гран Торино", "Gran Torino", "2008", 8.1, "драма", "Вышедший на пенсию автомеханик Уолт Ковальски проводит дни, починяя что-то по дому, попивая пиво и раз в месяц заходя к парикмахеру. И хотя последним желанием его недавно почившей жены было совершение им исповеди, Уолту – ожесточившемуся ветерану Корейской..."),
        make("m480", 84014, "…А в душе я танцую", "Inside I'm Dancing", "2004", 8.1, "драма, комедия, мелодрама", "Майклу 24 года, и почти всю свою жизнь он провел в доме для инвалидов, куда попал с церебральным параличом. Он знакомится с новым пациентом клиники — Рори О’Ши, которого приковала к инвалидной коляске мышечная атрофия. Как и Майкл, он практически не может..."),
        make("m481", 424, "Новый кинотеатр «Парадизо»", "Nuovo Cinema Paradiso", "1988", 8.1, "драма, мелодрама", "Это рассказ о счастливых днях, когда итальянское кино еще не знало о том, что такое «кризис итальянского кинематографа». В центре разделенной как бы на три части картины - сицилийский мальчишка Сальваторе."),
        make("m482", 464, "Человек-слон", "The Elephant Man", "1980", 8.1, "драма, биография", "Доктор Тривз находит Джона Меррика в шоу уродцев. Внешность его настолько ужасающая, что ему приходится носить просторное одеяние, чтобы никто не увидел его пугающих наростов по всему телу. Забрав Меррика в больницу после очередного избиения хозяином,..."),
        make("m483", 354, "Апокалипсис сегодня", "Apocalypse Now", "1979", 8.1, "военный, драма, история, боевик", "Во время Вьетнамской войны капитан Уиллард отправляется вверх по реке в Камбоджу со спецзаданием: найти и убить сумасшедшего полковника Курца, создавшего в отдалённом районе нечто вроде собственного культа. По пути капитан становится свидетелем безумия и..."),
        make("m484", 439, "Город бога", "Cidade de Deus", "2002", 8.0, "драма, криминал", "Город Бога — самая опасная фавела Рио-де-Жанейро, и именно здесь растут трое детей: Ракета, Малыш Фишка и Бенни. Поначалу они только наблюдают, как другие подростки грабят мотели и мелкие лавки, но круговорот насилия затягивает и их. Фишка — теперь Малыш..."),
        make("m485", 5012, "Гаттака", "Gattaca", "1997", 8.0, "фантастика, драма, мелодрама, детектив", "В мире будущего многие люди генетически запрограммированы не иметь болезней и слабостей, а те, кто были рождены естественным способом, подвергаются притеснениям и оказываются лишены лучших возможностей. Винсент Фриман — молодой человек, который получил при..."),
        make("m486", 513, "Ганди", "Gandhi", "1982", 8.0, "драма, биография, история", "В 1869 году, когда Ганди родился, его страна ещё была украшением Британской империи и одной из драгоценностей королевы Виктории. 30 января 1948 года, в день его убийства, Индия была свободной. Это стало плодом его трудов, трудов долгой титанической жизни."),
        make("m487", 508, "Земляничная поляна", "Smultronstället", "1957", 8.0, "драма", "78-летний профессор из Стокгольма вспоминает и пересматривает разочарования своей долгой жизни. Вместе с женой сына он едет на машине на вручение почётной премии, посещая по пути места, где прошла его молодость, встречая разных людей и старых знакомых,..."),
        make("m488", 726838, "Кролик Джоджо", "Jojo Rabbit", "2019", 7.9, "комедия, военный, история, драма", "Гитлеровская Германия. У немного стеснительного 10-летнего Йоханнеса Бетслера, члена Гитлерюгенда и большого поклонника официального курса, есть лучший друг — воображаемый Адольф Гитлер. Хоть мальчик сам ещё никак не научится завязывать шнурки, он..."),
        make("m489", 195524, "Я – легенда", "I Am Legend", "2007", 7.9, "ужасы, драма, боевик", "Неизвестный вирус унёс жизни половины населения земного шара, а остальную половину превратил в вампиров. Единственный уцелевший человек с иммунитетом к заболеванию ночами держит осаду упырей, а днем пытается найти противоядие и докопаться до причин эпидемии."),
        make("m490", 309, "Эквилибриум", "Equilibrium", "2002", 7.9, "фантастика, боевик, триллер, драма", "В будущем люди лишены возможности выражать эмоции. Это цена, которую человечество платит за устранение из своей жизни войны. Теперь книги, искусство и музыка находятся вне закона, а любое чувство — преступление, наказуемое смертью. Для приведения в жизнь..."),
        make("m491", 488, "Сука-любовь", "Amores perros", "2000", 7.9, "триллер, драма, криминал", "Мехико-Сити, фатальная авария. Сталкиваются три жизни, раскрывая предательскую сторону человеческой природы. Будоражащая и волнующая история об искуплении и об уязвимости и сложности человеческой жизни."),
        make("m492", 501, "Три цвета: Красный", "Trois couleurs : Rouge", "1994", 7.9, "драма, мелодрама, детектив", "Красивая девушка-модель выясняет, что её новый знакомый, судья на пенсии, очень любит вторгаться в личную жизнь других людей."),
        make("m493", 834394, "В центре внимания", "Spotlight", "2015", 7.7, "драма, криминал, биография", "История журналистского расследования одного из самых громких в истории США секс-скандалов. Корреспонденты бостонской газеты разоблачают случаи педофилии, в которых обвиняются представители католической церкви."),
        make("m494", 581, "8 миля", "8 Mile", "2002", 7.7, "драма, музыка", "Детройт, 1995 год. Блестящая и многообещающая политика индустриального развития города терпит крах и приводит к хаосу и неразберихе, что в результате выливается в один из самых серьезных в американской истории конфликтов между белым и цветным населением...."),
        make("m495", 6678, "Монти Пайтон в Голливуде", "Monty Python Live at the Hollywood Bowl", "1982", 7.7, "документальный, мюзикл, комедия", "Многое из лучших программ Монти Пайтон вошли в голливудское выступление, а также скетчи, шутки, розыгрыши, живое исполнение песен и интермедии, которых не было на ВВС. Но это не простые выдержки, а «живое» выступление перед огромной аудиторией, которая..."),
        make("m496", 520, "Телесеть", "Network", "1976", 7.7, "драма", "Популярный ведущий теленовостей Говард Бил выгорел, и во время прямого эфира у него случился нервный срыв. Но публичное бесчинство подняло его и без того высокий рейтинг, и теперь Говард превращается в пешку безжалостного начальства, которое вынуждает его..."),
        make("m497", 718811, "Прибытие", "Arrival", "2016", 7.6, "фантастика, драма", "Неожиданное появление неопознанных летающих объектов в разных точках планеты повергает мир в трепет. Намерения пришельцев не ясны — вооружённые силы всего мира приведены в полную боевую готовность, а лучшие умы человечества пытаются понять, как..."),
        make("m498", 497027, "Я видел дьявола", "Akmareul boattda", "2010", 7.6, "триллер, боевик, криминал", "Маньяк жестоко убил и расчленил дочь полицейского чиновника в отставке. Девушка была невестой специального агента Ким Су-хёна, и он этого просто так не оставит. Су-хён проверяет всех стоящих на учёте извращенцев, быстро находит нужного, но не спешит тащить..."),
        make("m499", 580, "8 женщин", "8 femmes", "2001", 7.6, "мюзикл, криминал, детектив, драма, комедия", "Занесённая снегом французская глубинка. В поместье собирается семья для встречи Рождества. Но праздник не состоится. Хозяин дома убит. 8 женщин, близких хозяину дома, начинают расследование. Каждая из них под подозрением. У каждой есть мотив для убийства...."),
        make("m500", 631, "Авансцена", "Center Stage", "2000", 7.6, "драма, мелодрама, музыка", "Танец — вот смысл их жизни. Молодые и амбициозные, будущие звезды хореографии готовы на все ради успеха. Не щадя своих сил, они взлетают на олимп славы. На сцене они — боги, но в обычной жизни — простые смертные со своими достоинствами и недостатками. И..."),
        make("m501", 7142, "Дон Жуан де Марко", "Don Juan DeMarco", "1995", 7.6, "драма, мелодрама, комедия", "История взаимоотношений стареющего врача-психиатра и его молодого пациента, который искренне считает себя Дон Жуаном."),
        make("m502", 521, "Носферату, симфония ужаса", "Nosferatu, eine Symphonie des Grauens", "1922", 7.6, "ужасы, фэнтези", "1838 год. Молодой служащий Хуттер отправляется из Германии в карпатские леса в замок зловещего графа Орлока, решившего перебраться в город. Хуттер выясняет, что Орлок — вампир, и от его заражающего укуса парня спасает лишь супруга Эллен."),
        make("m503", 840884, "Шпионский мост", "Bridge of Spies", "2015", 7.5, "триллер, драма, военный, история", "Действие фильма происходит на фоне серии реальных исторических событий и рассказывает о бруклинском адвокате Джеймсе Доноване, который оказывается в эпицентре холодной войны, когда ЦРУ отправляет его на практически невозможное задание – договориться об..."),
        make("m504", 585, "Али", "Ali", "2001", 7.5, "драма, биография, спорт", "Мохаммед Али является великим героем Америки, кумиром всего мира, и в то же время, одной из самых недооцененных персон XX века. Борясь за гражданские права в родной стране в сложные, бурные годы, когда громкие политические и социальные события коренным..."),
        make("m505", 567, "Французский связной", "The French Connection", "1971", 7.5, "криминал, боевик, триллер, драма", "Нью-йоркские полицейские Джимми Дойл по прозвищу Попай и Бадди Руссо по кличке Хмурый пытаются выследить банду преступников, занимающихся контрабандой наркотиков из Франции."),
        make("m506", 1199100, "Главный герой", "Free Guy", "2021", 7.4, "фантастика, боевик, комедия, мелодрама", "Парень по имени Парень счастлив. Он живет в лучшем в мире городе Городе, работает на лучшей в мире работе в Банке и дружит с охранником по имени Приятель. И его совершенно не волнует, что Банк грабят по нескольку раз на дню, а улицы Города напоминают зону..."),
        make("m507", 462305, "Ирландец", "The Irishman", "2019", 7.4, "криминал, драма, биография", "В доме престарелых сильно пожилой мужчина по имени Фрэнк Ширан вспоминает свою жизнь. В 1950-е он работал простым водителем грузовика, совсем не хотел быть гангстером и думал, что маляры — это те, кто красят дома, когда случайно познакомился с криминальным..."),
        make("m508", 972777, "Темные времена", "Darkest Hour", "2017", 7.4, "драма, военный", "История о первом и решающем шаге Уинстона Черчилля на посту премьер-министра Великобритании, получившего власть при чрезвычайных обстоятельствах. Успехи нацистской армии взбудоражили британское сообщество, но вопреки давлению и страху других политиков..."),
        make("m509", 501333, "Игра на понижение", "The Big Short", "2015", 7.4, "драма, комедия, биография, история", "2005 год. Изучая данные ипотек по стране, чудаковатый финансовый гений и управляющий хедж-фонда Scion Capital Майкл Бьюрри обращает внимание на одну деталь и приходит к выводу, что американский рынок ипотечных кредитов может скоро лопнуть. В связи с этим..."),
        make("m510", 740644, "Ярость", "Fury", "2014", 7.4, "военный, боевик, драма, история", "Апрель 1945 года. Войска союзников ведут ожесточённые бои с немцами на их территории. В очередном сражении из танкового подразделения американцев уцелел лишь экипаж сержанта Дона Колльера, при этом потеряв в бою помощника мехвода. Получив в качестве замены..."),
        make("m511", 427122, "Добро пожаловать в Zомбилэнд", "Zombieland", "2009", 7.4, "ужасы, комедия, боевик", "После нашествия зомби в США небольшая группа выживших скитается по стране от побережья к побережью, сражаясь с живыми мертвецами. Они решают остановиться в парке развлечений, надеясь, что там будут в безопасности."),
        make("m512", 812, "Час пик 2", "Rush Hour 2", "2001", 7.4, "боевик, триллер, комедия, криминал", "Полицейские Ли и Картер прибывают в Гонконг по следам преступников, замышляющих похищение китайских сокровищ и их продажу в США. По мере того как детективы всё больше и больше запутываются в преступном заговоре, поездка от Гонконга до Лос-Анджелеса и..."),
        make("m513", 2610, "Белый шквал", "White Squall", "1995", 7.4, "драма, приключения", "На грани между Жизнью и Смертью рождается мужской характер. Осенью 1960 года парусная бригантина «Альбатрос» под руководством капитана Кристофера Шелдона ушла в кругосветное плавание. Оно могло бы стать чуть ли не круизом, если бы проходило при тихой..."),
        make("m514", 1219149, "Шан-Чи и легенда десяти колец", "Shang-Chi and the Legend of the Ten Rings", "2021", 7.3, "фэнтези, боевик, комедия, приключения, фантастика", "Много сотен лет назад амбициозный воин Сюй Вэньу завладел волшебным боевым артефактом — десятью кольцами, с помощью которых он победил всех врагов и создал тайную организацию. На протяжении веков он собирал армию и тайно вмешивался в ход мировой истории,..."),
        make("m515", 582, "Мой мальчик", "About a Boy", "2002", 7.3, "драма, мелодрама, комедия", "Возраст Уилла Фримана уже приближается к сорока годам, а он довольно успешно смог избежать в своей жизни обязательств перед кем бы то ни было. Этот состоятельный англичанин никогда не был женат, у него нет детей, у него даже никогда не было постоянной..."),
        make("m516", 583, "О Шмидте", "About Schmidt", "2002", 7.3, "драма", "66-летний сотрудник страховой компании Уоррен Шмидт выходит на пенсию. Пытаясь привыкнуть к новому статусу, он начинает переосмысливать прожитую жизнь. После внезапной смерти жены Уоррен решает навестить дочь, живущую в другом штате, накануне её свадьбы с..."),
        make("m517", 4739, "Тёмный город", "Dark City", "1998", 7.3, "фантастика, фэнтези, триллер, детектив", "Убийцу, не помнящего своего имени и прошлого, преследует полицейский инспектор Фрэнк Бастед. Его ищет жена Эмма, за ним охотятся чужаки, а он по обрывкам воспоминаний пытается разобраться, что происходит."),
        make("m518", 1238506, "Земля кочевников", "Nomadland", "2020", 7.2, "драма", "После закрытия завода по производству гипсокартона в январе 2011 года 60-летняя женщина Ферн остаётся без работы и средств к существованию. Погрузив свой небогатый скарб в фургон, Ферн становится современным кочевником — одной из людей, путешествующих из..."),
        make("m519", 496849, "Малефисента", "Maleficent", "2014", 7.2, "фэнтези, семейный, мелодрама, приключения", "Юная волшебница Малефисента вела уединенную жизнь в зачарованном лесу, окруженная сказочными существами, но однажды все изменилось… В её мир вторглись люди, которые принесли с собой разрушение и хаос, и Малефисенте пришлось встать на защиту своих..."),
        make("m520", 431148, "Девушка из Дании", "The Danish Girl", "2015", 7.0, "биография, драма", "1920-е годы, Копенгаген. Иллюстратор и художник Герда Вегенер просит своего мужа Эйнара Вегенера попозировать в качестве женской модели. Портреты приобретают популярность и Герда продолжает писать картины со своим мужем в качестве женщины. Эйнару нравится..."),
        make("m521", 584, "Адаптация", "Adaptation.", "2002", 7.0, "драма, комедия", "Взявшись за адаптацию книги журналистки Сьюзен Орлеан «Похититель орхидей», знаменитый сценарист Чарли Кауфман оказывается в душевном и творческом тупике. Странные чувства, овладевшие им, мешают ему работать. Но однажды Чарли решает описать в сценарии всё..."),
        make("m522", 6468, "Тёмный кристалл", "The Dark Crystal", "1982", 7.0, "фэнтези, приключения, семейный", "Веками в волшебной стране, которую населял народ гелфлингов, царил мир и покой. Но однажды произошла страшная беда: был поврежден Темный кристалл, магический камень, управляющий законами Вселенной. Из-за этого нарушилось равновесие хаоса и порядка, а..."),
        make("m523", 576, "28 дней", "28 Days", "2000", 6.9, "драма, комедия", "Избалованная славой и деньгами писательница Гвен Каммингс решила, что ей можно всё: расстроить свадьбу сестры, напившись до полусмерти, угнать лимузин, разнести вдребезги соседский дом. Но реабилитационный центр для хронических алкоголиков, по мнению..."),
        make("m524", 566, "Можешь рассчитывать на меня", "You Can Count on Me", "2000", 6.8, "драма", "С матерью-одиночкой Сэмми случилось сразу очень много событий. Ее восьмилетний сын Руди начал представлять себе своего отца, которого он не видел, в образе героя. Сама Сэмми возобновляет отношения с одним из предыдущих бойфрендов. На работе у Сэмми новый..."),
        make("m525", 579, "Шестой день", "The 6th Day", "2000", 6.8, "фантастика, боевик, триллер, детектив", "В начале третьего тысячелетия самым суровым законом стал «закон Шестого дня». Он запрещал клонирование людей и создание искусственных копий человека. Но огромная подпольная империя вопреки запрету выращивает человечество нового будущего, сотни управляемых..."),
        make("m526", 2816, "Удар по воротам", "Slap Shot", "1977", 6.8, "драма, комедия, спорт", "Седовласый Реджи Данлоп - тренер и капитан второразрядной хоккейной команды. Времена побед остались позади, поражение следует за поражением, и команда Реджи гордо занимает последнее место в самой низшей лиге. Чтобы реанимировать интерес болельщиков, в..."),
        make("m527", 997647, "Супермен", "Superman", "2025", 6.7, "фантастика, боевик, драма", "Кларк Кент, родившийся на планете Криптон, но выросший в простой американской семье, считает своим долгом служение человечеству в качестве Супермена. Он предотвращает вторжение сил Боравии в соседнюю страну, чем навлекает на себя гнев Лекса Лютора, который..."),
        make("m528", 843479, "Фантастические твари: Преступления Грин-де-Вальда", "Fantastic Beasts: The Crimes of Grindelwald", "2018", 6.7, "фэнтези, приключения, семейный", "Могущественный тёмный волшебник Геллерт Грин-де-Вальд пойман в Штатах, но не собирается молча сидеть в темнице и устраивает грандиозный побег. Теперь ничто не помешает ему добиться своей цели — установить превосходство волшебников над всеми немагическими..."),
        make("m529", 723988, "Алиса в Зазеркалье", "Alice Through the Looking Glass", "2016", 6.7, "фэнтези, детектив, приключения, семейный", "На этот раз главной героине предстоит отправиться в путешествие во времени, полное неожиданностей и ярких открытий, чтобы спасти своего друга, Безумного Шляпника."),
        make("m530", 711, "В спальне", "In the Bedroom", "2001", 6.7, "драма, криминал", "Студент приезжает на каникулы домой и влюбляется в женщину, которая намного старше его. Однако то, что начинается, как обычный летний роман, вскоре перерастает в трагедию."),
        make("m531", 77438, "Гавань", "Haven", "2004", 6.6, "драма, криминал", "Спокойному существованию жителей Каймановых островов пришел конец, когда там поселились богатые бизнесмены и их избалованные отпрыски, купающиеся в роскоши и привилегиях жизни без налогов. Местное население не могло остаться равнодушным ко всему..."),
        make("m532", 685, "Гамлет", "Hamlet", "2000", 6.6, "триллер, драма, мелодрама", "Действие этого фильма, снятого по мотивам бессмертной драмы Шекспира, разворачивается в современном Нью-Йорке. Гамлет предстает в роли режиссера, которому после смерти отца с трудом удается справиться с управлением компанией «Датская корпорация». После..."),
        make("m533", 6882, "Ничего общего", "Nothing in Common", "1986", 6.3, "драма, мелодрама, комедия", "Дэвид работает в одном из самых известных рекламных агентств Чикаго и успешно продвигается по служебной лестнице. У него получается все, за что бы он ни брался. Он не испытывает недостатка в женском внимании. Но в один прекрасный момент телефонный звонок..."),
        make("m534", 603, "Парикмахерская", "Barbershop", "2002", 6.2, "драма, комедия", "В фильме рассказана история о том, как молодой человек Кэлвин, получивший в наследство от отца парикмахерскую вскоре продает ее местному богачу, который хочет превратить ее в стрип-клуб. Позже поняв, что парикмахерская была для людей не только местом для..."),
        make("m535", 695548, "Чужой: Завет", "Alien: Covenant", "2017", 6.1, "ужасы, фантастика", "Во время обследования удаленной планеты, расположенной на другой стороне галактики, экипаж колониального корабля «Завет» обнаруживает, что то, что они изначально приняли за неизведанный рай, на самом деле - тёмный и опасный мир. Его единственный житель -..."),
        make("m536", 420224, "Сумерки. Сага. Новолуние", "The Twilight Saga: New Moon", "2009", 6.0, "фэнтези, драма, мелодрама, приключения", "Влюбиться в вампира - страшно и романтично. Но потерять любимого, решившего ценой разрыва спасти свою девушку от роли пешки в вечном противостоянии кланов «ночных охотников», - это просто невыносимо. Белла Свон мучительно переживает исчезновение Эдварда и...")
    ]

    // Популярное российское кино (все постеры проверены: kinopoiskapiunofficial.tech/images/posters/kp/<id>.jpg)
    private static let russianMovies: [MediaSearchResult] = [
        make("ru1", 41519, "Брат", "Brother", "1997", 8.0, "криминал, драма, боевик", "Вернувшись с Чечни, Данила Багров приезжает в Петербург и оказывается в мире наёмных убийц, где находит своё место."),
        make("ru2", 41520, "Брат 2", "Brother 2", "2000", 7.6, "боевик, криминал, драма", "Данила Багров отправляется в Америку по просьбе друга и сталкивается с русской мафией и американским шоу-бизнесом."),
        make("ru3", 259251, "Груз 200", "Cargo 200", "2007", 7.1, "криминал, драма, триллер", "Ленинград 1984 года: исчезновение девушки вскрывает мрачную изнанку позднесоветского общества."),
        make("ru4", 57166, "Бумер", "Bimmer", "2003", 7.6, "криминал, драма", "Четверо друзей угоняют BMW и пускаются в бега после случайного убийства."),
        make("ru5", 84830, "Жмурки", "Dead Man's Bluff", "2005", 7.4, "криминал, комедия", "В лихие девяностые два незадачливых бандита получают заказ на похищение конкурента, и всё идёт не по плану."),
        make("ru6", 42576, "Игла", "The Needle", "1988", 7.5, "драма, криминал, музыка", "Моряк Моро возвращается в Алма-Ату, чтобы выбить долг у наркодилеров и спасти свою бывшую девушку."),
        make("ru7", 43545, "Асса", "Assa", "1987", 7.6, "драма, мелодрама, музыка", "История любви наивной девушки и обаятельного гангстера на фоне заката советской эпохи."),
        make("ru8", 398099, "Морфий", "Morphine", "2008", 7.4, "драма, триллер", "Земский врач Сергей Поляков избавляет пациентов от боли, но сам всё глубже погружается в морфиновую зависимость."),
        make("ru9", 7650, "Про уродов и людей", "Of Freaks and Men", "1998", 7.5, "драма, комедия, история", "Жёсткая фарсовая притча о фотографе, который шантажирует провинциальную семью фотографиями."),
        make("ru10", 41431, "Война", "War", "2002", 7.8, "боевик, драма, военный", "Чеченский плен и попытка вернуться к мирной жизни глазами двух героев с разными судьбами."),
        make("ru11", 500358, "Кочегар", "The Stoker", "2010", 7.1, "драма, криминал", "Отставной офицер работает кочегаром в котельной, пока в его прошлое не возвращаются старые долги."),
        make("ru12", 41010, "Антикиллер", "Antikiller", "2002", 7.1, "боевик, криминал", "Бывший оперативник по прозвищу Лис выходит из тюрьмы и вступает в войну с криминальными авторитетами."),
        make("ru13", 257337, "Остров", "The Island", "2006", 7.9, "драма", "Монах-отшельник, мучимый грехом прошлого, обретает дар исцеления и ищет прощения."),
        make("ru15", 705356, "Левиафан", "Leviathan", "2014", 7.5, "драма, криминал", "В провинциальном городе простой механик пытается противостоять коррумпированному мэру и теряет всё."),
        make("ru16", 808639, "Дурак", "The Fool", "2014", 7.6, "драма", "Сантехник Дмитрий обнаруживает, что обрушающийся дом вот-вот рухнет, и пытается спасти жильцов."),
        make("ru17", 675498, "Майор", "The Major", "2013", 7.1, "драма, криминал", "Майор полиции пытается замять случайное убийство, но ситуация выходит из-под контроля."),
        make("ru18", 839818, "Экипаж", "The Crew", "2016", 7.2, "драма, боевик", "Молодой лётчик попадает в экипаж опытного командира и вместе с ним переживает аварию и спасательную операцию."),
        make("ru19", 930878, "Т-34", "T-34", "2018", 7.6, "военный, боевик, драма", "Танкист Николай Ивушкин бежит из фашистского плена на захваченном Т-34."),
        make("ru21", 601564, "Легенда №17", "Legend No. 17", "2013", 7.8, "драма, спорт, биография", "История легендарного хоккеиста Валерия Харламова и его тренера Анатолия Тарасова."),
        make("ru22", 1183582, "Холоп", "The Slave", "2019", 7.0, "комедия", "Избалованный мажор Гриша попадает в инсценировку крепостного права и учится ценить труд и людей."),
        make("ru23", 976642, "Последний богатырь", "The Last Warrior", "2017", 7.0, "фэнтези, приключения, комедия", "Иван случайно попадает в сказочный Белогорье и должен стать настоящим богатырём, чтобы спасти новый мир."),
        make("ru24", 4370148, "Чебурашка", "Cheburashka", "2023", 7.3, "комедия, семейный, фэнтези", "Необычный зверёк Чебурашка находит друзей в приморском городке и помогает одинокому Гене."),
        make("ru25", 4448519, "Вызов", "The Challenge", "2023", 8.0, "драма", "Хирург отправляется на МКС, чтобы за считанные часы провести сложнейшую операцию космонавту."),
        make("ru26", 893506, "Салют-7", "Salyut-7", "2017", 7.5, "драма, приключения, триллер", "Советские космонавты отправляются на орбиту, чтобы вернуть к жизни потерявшую связь станцию «Салют-7»."),
        make("ru27", 885316, "Время первых", "The Age of Pioneers", "2017", 7.6, "приключения, триллер, история", "Алексей Леонов выходит в открытый космос первым в истории и оказывается на грани гибели."),
        make("ru28", 84674, "9 рота", "9th Company", "2005", 7.7, "боевик, драма, военный", "Молодые новобранцы проходят через учебку и попадают на войну в Афганистане."),
        make("ru29", 79850, "Ночной дозор", "Night Watch", "2004", 7.3, "фэнтези, боевик, триллер", "Борьба Светлых и Тёмных сил веками идёт в Москве, а судьба перемирия зависит от обычного программиста."),
        make("ru30", 79925, "Дневной дозор", "Day Watch", "2005", 6.8, "фэнтези, боевик, приключения", "Антон Городецкий ищет способ вернуть возлюбленную и предотвратить войну двух Дозоров."),
        make("ru31", 40775, "Турецкий гамбит", "The Turkish Gambit", "2005", 7.2, "боевик, детектив, история", "Во время русско-турецкой войны скромный чиновник Эраст Фандорин раскрывает шпионский заговор."),
        make("ru32", 94111, "Статский советник", "The State Counsellor", "2005", 7.1, "драма, криминал, детектив", "Эраст Фандорин расследует убийство высокопоставленного чиновника и выходит на след революционной организации."),
        make("ru33", 900052, "Лёд", "Ice", "2018", 7.2, "драма, мелодрама, спорт", "После травмы фигуристка Надя возвращается на лёд и встречает простого хоккеиста, способного вернуть ей веру в себя."),
        make("ru34", 1326397, "Батя", "Batya", "2021", 7.3, "комедия, драма", "Взрослый сын вместе с семьёй отправляется в путешествие с суровым отцом, чтобы наконец понять друг друга."),
        make("ru35", 41360, "Звезда", "The Star", "2002", 7.8, "военный, драма", "Разведгруппа лейтенанта Травкина отправляется в немецкий тыл и ценой жизни добывает важные сведения."),
        make("ru36", 1225587, "Серебряные коньки", "Silver Skates", "2020", 7.5, "драма, мелодрама, приключения", "В Петербурге начала XX века курьер Алёша и дворянская дочь Алиса находят любовь вопреки сословным преградам."),
        make("ru37", 653696, "Географ глобус пропил", "The Geographer Drank His Globe Away", "2013", 7.3, "драма", "Учитель географии Виктор Служкин пытается найти общий язык с трудными подростками и разобраться в себе."),
        make("ru38", 7967, "Кукушка", "The Cuckoo", "2002", 7.7, "драма, комедия, военный", "На финском хуторе встречаются саамская женщина, финский снайпер и русский капитан, и война отступает перед человечностью."),
        make("ru39", 7653, "Особенности национальной охоты", "Peculiarities of the National Hunt", "1995", 7.7, "комедия", "Столичный культуролог отправляется на охоту с колоритными русскими егерями и познаёт все её «особенности»."),
        make("ru40", 41133, "ДМБ", "DMB", "2000", 7.4, "комедия", "Абсурдная и смешная история о призывниках, их службе в армии и демобилизации."),
        make("ru41", 252063, "Питер FM", "Peter FM", "2006", 7.0, "мелодрама, комедия", "Радиоведущая и архитектор постоянно пересекаются в Петербурге, но не знают, что их голоса уже связали их в эфире."),
        make("ru42", 417840, "Каникулы строгого режима", "High Security Vacation", "2009", 7.2, "комедия, приключения", "Двое заключённых сбегают из колонии и устраиваются вожатыми в детский лагерь."),
        make("ru43", 843784, "Самый лучший день", "The Best Day Ever", "2015", 6.8, "комедия, мелодрама", "Сотрудник ГИБДД внезапно оказывается между свадьбой с невестой и встречей с популярной певицей."),
        make("ru44", 1115471, "Мастер и Маргарита", "The Master and Margarita", "2024", 7.3, "драма, фэнтези, детектив", "Новая экранизация романа Булгакова о Мастере, Маргарите, Воланде и его свите в Москве 1930-х."),
        make("ru45", 40783, "Трудно быть богом", "Hard to Be a God", "2013", 6.8, "фантастика, драма", "Учёный Руми Маэстро наблюдает за жизнью средневекового Арканара, но не имеет права вмешиваться."),
        make("ru46", 104893, "Generation П", "Generation P", "2011", 6.9, "фантастика, драма, комедия", "Копирайтер Вавилен Татарский становится творцом виртуальной реальности, формирующей сознание целого поколения."),
        make("ru47", 840817, "Движение вверх", "Three Seconds", "2017", 7.7, "спорт, драма", "Есть победы, которые меняют ход истории. Победы духа, победы страны, победы всего мира. Таким триумфом стали легендарные «три секунды» - выигрыш сборной СССР по баскетболу на роковой мюнхенской Олимпиаде 1972 г."),
        make("ru48", 468196, "Сталинград", "Сталинград", "2013", 5.8, "военный, драма, боевик", "1942-й год. Сталинград. Советские войска планируют контрнаступление на немецкие части, занявшие правый берег Волги. Наступление сорвано."),
        make("ru49", 436263, "Брестская крепость", "Брестская крепость", "2010", 8.2, "военный, боевик, драма", "История о героической обороне Брестской крепости, которая приняла на себя первый удар немецко-фашистских захватчиков 22 июня 1941 года."),
        make("ru50", 764465, "28 панфиловцев", "Panfilov's Twenty Eight", "2016", 7.7, "военный, драма, история", "Осенью 1941-го года немецкие части, стоявшие возле Волоколамска, отделяло от Москвы каких-нибудь два часа по шоссе. Однако, на этом шоссе стояла 316-я стрелковая дивизия под командованием генерала И.В.Панфилова."),
        make("ru51", 742026, "Битва за Севастополь", "Битва за Севастополь", "2015", 7.7, "военный, биография, драма", "Любовь под нескончаемым огнем противника, дружба с Элеонорой Рузвельт, выступление на конференции, повлиявшее на исход Второй мировой войны, желание жить и страх потерять любимого человека - справится ли со всем этим хрупкая женщина?"),
        make("ru52", 905031, "Собибор", "Собибор", "2018", 6.6, "военный, драма, история", "В октябре 1943 года заключённые лагеря Собибор во главе с лейтенантом Красной армии Александром Печерским поднимают восстание — единственное успешное восстание в нацистском лагере смерти."),
        make("ru53", 5047468, "Холоп 2", "Serf 2", "2023", 7.2, "комедия", "Гриша, бывший мажор, побывавший холопом и ставший человеком, после путешествия в «прошлое» чутко реагирует на любую несправедливость. И, конечно, не может пройти мимо беспредела, который творит наглая и избалованная Катя."),
        make("ru54", 1249172, "Последний богатырь: Корень зла", "The Last Warrior: Root of Evil", "2020", 7.5, "фэнтези, комедия, приключения", "Во второй части зрители узнают об истоках древнего зла, с которым героям пришлось столкнуться в первом фильме, увидят новые уголки сказочного Белогорья, и станут свидетелями захватывающих схваток с участием былинных богатырей."),
        make("ru55", 1272246, "Последний богатырь: Посланник тьмы", "The Last Warrior 3", "2021", 7.2, "фэнтези, комедия, приключения", "Иван наконец обрел силушку богатырскую, злой чародей Роголеб повержен, и теперь все Белогорье готовится к пиру на весь мир: Иван и Василиса собираются праздновать свадьбу, решая типичные для почти любой пары молодоженов проблемы."),
        make("ru56", 1227963, "Лёд 2", "Ice 2", "2020", 7.7, "спорт, музыка, мелодрама", "Фигуристка Надя и хоккеист Саша поженились и теперь мечтают о ребенке. Правда, цена, которую им придется заплатить за эту мечту, будет невообразимо высока."),
        make("ru57", 5275429, "Лёд 3", "Лёд 3", "2024", 8.2, "спорт, музыка, мелодрама", "Надя выросла и стала фигуристкой. Она мечтает о «Кубке льда», как когда-то мечтала ее мама. Горин возражает против спортивной карьеры дочери — он оберегает ее от любых трудностей."),
        make("ru58", 4959134, "По щучьему велению", "По щучьему велению", "2023", 7.7, "фэнтези, приключения, семейный", "Если ты идешь на рыбалку — будь готов к тому, что вытянешь рыбу своей мечты, волшебную Щуку, которая может исполнить три любых твоих желания. Только Емеля спустил два желания на ветер, а третье решил приберечь."),
        make("ru59", 1346358, "Летучий корабль", "Летучий корабль", "2024", 5.9, "фэнтези, мелодрама, приключения", "Царь собирается выдать свою дочь Забаву за красавца Поля, единственного наследника богача Полкана. Вот только царевна хочет выйти замуж по любви."),
        make("ru60", 5047464, "Бременские музыканты", "Бременские музыканты", "2023", 7.3, "приключения, семейный, фэнтези", "Трубадур и его друзья-самозванцы — Пес, Кошка, Осел и самовлюбленный Петух — объединились, чтобы совершить подвиг. Прежде всего они должны рассмешить дочь Короля, но встреча с Принцессой грозит опасным приключением."),
        make("ru61", 1334852, "Сто лет тому вперёд", "Guest from the Future", "2022", 7.6, "фантастика, приключения, семейный", "Они живут в разных мирах. Коля Герасимов — в Москве 2024 года, Алиса Селезнёва — на сто лет позже. Коля — обычный старшеклассник, ему нет дела до будущего."),
        make("ru62", 5230101, "Огниво", "Огниво", "2024", 7.6, "фэнтези, приключения, семейный", "В сказочном царстве солдат по дороге домой случайно находит волшебное огниво и освобождает запертую в нем маленькую девочку Дашу, которую похитил и заколдовал злой Лиходей. Чтобы развеять его чары, солдату придется отправиться в опасное путешествие."),
        make("ru63", 5230098, "Финист. Первый богатырь", "Финист. Первый богатырь", "2025", 7.5, "приключения, фэнтези, семейный", "Финист Ясный Сокол — самый удалой богатырь Белогорья, самый сильный, самый ловкий и самый красивый. Все остальные богатыри на него равняются, дети хотят быть на него похожими, а девушки — просто заглядываются."),
        make("ru64", 840261, "Кухня. Последняя битва", "Kitchen. The Last Battle", "2017", 6.4, "комедия", "Раньше Ивана интересовали только шифровальные коды и хакерские программы, но всё меняется, когда он встречает красотку-француженку Анну со взрывным характером и русскими корнями."),
        make("ru65", 993591, "Завод", "Zavod", "2018", 7.2, "криминал, драма, триллер", "Фильм «Завод» (2018)."),
        make("ru66", 222809, "12", "12", "2007", 7.7, "триллер, драма, криминал", "12 присяжных должны решить, виновен ли 18-летний юноша, обвиняемый в убийстве своего отчима — офицера Российской армии, воевавшего в Чечне."),
        make("ru67", 256503, "Живой", "Живой", "2006", 7.1, "драма, детектив, военный", "Кир – вернувшийся с чеченской войны солдат. Там, на войне он оставил полноги, и всех своих друзей-сослуживцев. Они спасли его ценой собственных жизней. Здесь Кира ждет мать и любимая девушка."),
        make("ru68", 468102, "О чём говорят мужчины", "О чём говорят мужчины", "2010", 7.9, "комедия", "О чем говорят мужчины? Конечно, о женщинах. Нет, еще о работе, о деньгах, о машинах, о футболе,… но в основном, все-таки, о женщинах."),
        make("ru69", 502733, "О чём ещё говорят мужчины", "О чём ещё говорят мужчины", "2011", 6.9, "мелодрама, комедия", "Леша, Слава и Камиль в трудную минуту приходят на помощь своему другу Саше. Накануне Нового года он умудрился вступить в конфликт с одной женщиной, и теперь четверо друзей заперлись в офисе рекламного агентства, которым руководит Саша, пытаясь придумать…"),
        make("ru70", 309408, "День выборов", "День выборов", "2007", 7.9, "комедия", "Руководитель одной из самых рейтинговых радиостанций страны получает заказ от загадочного клиента. Необходимо «раскрутить» на региональных выборах своего кандидата, отобрать голоса у конкурентов и тем самым повлиять на избрание нового губернатора."),
        make("ru71", 402979, "День радио", "День радио", "2008", 7.7, "комедия", "Один день из жизни модной московской радиостанции. Не самый лучший день — рушатся все планы, все валится из рук… И именно в тот момент, когда на станции в прямом эфире вот-вот должен начаться «живой» марафон, а популярные российские рок-группы придут в…"),
        make("ru72", 493768, "Ёлки", "Ёлки", "2010", 6.9, "комедия", "Новогодние события происходят в 11 городах: Калининграде, Казани, Перми, Уфе, Бавлах, Екатеринбурге, Красноярске, Якутске, Новосибирске, Санкт-Петербурге и Москве."),
        make("ru73", 718558, "Горько!", "Bitterly!", "2013", 5.3, "комедия", "Прогрессивные и талантливые Наташа и Рома мечтают о европейской свадьбе на берегу моря... но у Наташиного отчима заготовлен другой сценарий."),
        make("ru74", 842037, "Я худею", "Я худею", "2018", 6.9, "комедия", "В жизни Ани есть две главные любви – её парень Женя и еда. Из-за еды они и расстаются: Жене совсем не нравится, как Аня стала выглядеть. Аня не готова просто сдаться."),
        make("ru75", 1234848, "Текст", "Текст", "2019", 6.9, "драма, триллер", "Илья Горюнов семь лет отсидел в тюрьме по ложному обвинению в распространении наркотиков. Теперь он выходит на свободу движимый лишь одним желанием — отомстить тому мажору Петру, который подбросил ему наркотики и поломал жизнь."),
        make("ru76", 1142206, "Пальма", "Пальма", "2020", 8.4, "семейный, приключения", "Овчарка по кличке Пальма вынужденно расстается с хозяином: тот улетает за границу, а верную собаку не берут на рейс и оставляют прямо на летном поле. Пальма прячется в аэропорту и каждый день встречает самолеты в надежде, что хозяин вернулся."),
        make("ru77", 1346361, "Пророк. История Александра Пушкина", "The Prophet. The Story of Alexander Pushkin", "2025", 7.1, "драма", "Пушкин молод, дерзок и любим публикой: он — звезда любого бала, поклонники носят его на руках, а девушки мечтают о его внимании. Но ни высокие покровители, ни верные друзья, ни известность не могут отвести от него злой рок — ссылки, дуэли, безденежье."),
        make("m734", 41267, "Котенок", "Котенок", "1996", 8.3, "приключения, семейный", "Девочке на птичьем рынке купили котенка, и он стал любимцем в семье музыканта. Но случайно Тиграша, так его назвали, выпал из окна и попал на брезентовую крышу «Газели». В результате путешествия по предновогодней Москве Тиграша уехал далеко от своего дома...."),
        make("m735", 41475, "Барышня-крестьянка", "Барышня-крестьянка", "1995", 8.3, "драма, мелодрама", "В соседское имение приезжает молодой барин. Лиза хочет познакомиться с красавцем, но их отцы не общаются, давно затаив обиду друг на друга. Девушка, зная о том, что молодой барин любит по утрам объезжать лес, переодевается в крестьянское платье и рано..."),
        make("m736", 1000443, "Балканский рубеж", "Балканский рубеж", "2019", 8.2, "боевик, военный, драма, история", "Югославия. 1999 год. Российская спецгруппа получает приказ взять под контроль аэродром Слатина в Косово и удерживать его до прихода подкрепления. Но этот стратегический объект крайне важен албанскому полевому командиру и натовским генералам. Группа..."),
        make("m737", 41591, "Маленькая принцесса", "Маленькая принцесса", "1997", 8.2, "семейный", "Капитан Кру привозит свою любимую дочь Сару, которую он называет «маленькой принцессой», в один из лучших и самых дорогих пансионов, чтобы она получила хорошее образование. Сам он вынужден на время уехать. Добрая девочка сразу нашла в пансионе хороших..."),
        make("m738", 41239, "Благословите женщину", "Благословите женщину", "2003", 8.1, "драма", "Её звали Вера, а его – Александр Иванович Ларичев. Она - белокурая красавица, он – командир Красной Армии, орденоносец. Ей нет еще и восемнадцати, а ему уже за тридцать. Она пока не знает, что такое любовь, а он уже успел развестись. Четко и быстро,..."),
        make("m739", 41242, "Классик", "Классик", "1998", 8.1, "боевик, криминал", "Действующие «асы» бильярда из разных городов России решили сообща сделать подарок своим учителям, доживающим свои дни в богадельнях. Они решили собрать деньги и поселить своих бывших бильярдных наставников в приличном поместье - особняке с участком, с..."),
        make("m740", 40804, "Ты у меня одна", "Ты у меня одна", "1993", 8.1, "драма", "Бывший боксер Евгений Тимошин теперь женат и работает инженером в большом конструкторском бюро, с трудом зарабатывая на жизнь. Однажды на предприятие приезжает представитель из США, которому для проектной работы требуются двое сотрудников. Евгений..."),
        make("m741", 1209777, "Уроки фарси", "Persian Lessons", "2020", 8.0, "драма, военный, история", "1942 год, оккупированная Европа. Оказавшись в концлагере, бельгиец еврейского происхождения Жиль Кремье выдает себя за перса — для него это единственная возможность остаться в живых. Довольные таким редким уловом немецкие солдаты приводят Жиля к..."),
        make("m742", 41442, "Ворошиловский стрелок", "Ворошиловский стрелок", "1999", 8.0, "драма, криминал", "Пенсионер, железнодорожник в отставке, скромно живёт со своей внучкой Катей. В соседнем доме постоянно собираются трое молодых бездельников, чувствующие себя безнаказанными хозяевами жизни. Однажды они хитростью заманили Катю к себе, где изнасиловали...."),
        make("m743", 7651, "Вор", "Вор", "1997", 8.0, "драма, криминал", "Осенью 1952 года шестилетний Санька и его молодая мама знакомятся в поезде с красавцем-военным по имени Толян. Катя влюбляется в Толяна, и все вместе они начинают жить одной семьей. Но на поверку этот бравый и обаятельный офицер оказывается вовсе не..."),
        make("m744", 80740, "Папа", "Папа", "2004", 7.9, "драма", "1920-е. Всё, чем живет Абрам Шварц из городка Тульчин — его талантливый 12-летний сын Давид, который играет на скрипке. В один из дней после конфликта с отцом Давид уезжает в Москву. Спустя 10 лет он становится лучшим студентом Московской консерватории и..."),
        make("m745", 47040, "Возвращение", "Возвращение", "2003", 7.9, "драма", "В жизни двух братьев неожиданно возникает отец, знакомый им только по фотографии десятилетней давности. Появление странного и чужого для них человека переворачивает жизнь мальчиков, когда отец вырывает ребят из привычной жизни в тихом родном городе и..."),
        make("m746", 41465, "Бабуся", "Бабуся", "2003", 7.9, "драма", "Бабуся — так ласково звали ее внуки, для которых она была главным человеком на свете. Прошли годы. Внуки выросли, обзавелись семьями. Бабушка продала свой дом и вырученные деньги отдала внукам, а сама осталась жить с дочерью и зятем в полученной ими..."),
        make("m747", 21290, "Восток-Запад", "Est - Ouest", "1999", 7.9, "драма, мелодрама, приключения, история", "Фильм о семье советского репатрианта Алексея Головина, который после войны вернулся в СССР с женой-француженкой. Это было суровое время. Но какой страстной была любовь разлученных, и как безоглядно они жертвовали собой ради любимых."),
        make("m748", 16445, "Сибирский цирюльник", "Сибирский цирюльник", "1998", 7.9, "драма, мелодрама, комедия, история", "Годы правления Александра III. «Сибирский цирюльник» - паровая самоходная лесопилка, заказ на производство которой пытается получить в российских государственных органах американский авантюрист Маккрэкен. Для своей поддержки он вызывает в Москву Джейн, чья..."),
        make("m749", 41439, "Волшебный портрет", "Волшебный портрет", "1997", 7.9, "фэнтези, мелодрама, семейный", "Иван находит в своей деревне портрет прекрасной китаянки Сяо Цин. Сраженный её красотой парень влюбляется, да так сильно, что портрет оживает. Тем временем в деревню приезжает злой колдун, тоже весьма неравнодушный к красоте Сяо Цин. Колдун крадет портрет,..."),
        make("m750", 94818, "Ты есть...", "Ты есть...", "1993", 7.9, "драма", "Ситуация, в которой оказалась героиня фильма Анна, стара как мир. Единственный сын после смерти мужа стал смыслом ее существования. Но однажды он приводит в дом симпатичную девушку Иру, а утром сообщает матери, что они поженились. Анну переполняют ревность..."),
        make("m751", 41109, "Сёстры", "Сёстры", "2001", 7.8, "драма, криминал", "Дина и Света ненавидят друг друга, хотя в них течет одна кровь. Вышедший на свободу отец Дины оказывается в тяжёлой ситуации. Бандиты собираются похитить его ребёнка, и он вынужден прятать обеих девочек. Но убежище оказывается ненадёжным, и детям..."),
        make("m752", 42689, "Сны о России", "Сны о России", "1992", 7.6, "драма, история", "Потерпев кораблекрушение у берегов Сибири, японский капитан с шестнадцатью матросами пускаются в удивительные приключения, полные переживаний, любви, отчаянья и чудес длиною в девять лет."),
        make("m753", 77349, "Старухи", "Старухи", "2003", 7.3, "драма", "В далеком, богом забытом селе живут несколько старух. Несмотря на нищету тихой деревеньки, они не жалуются на жизнь, не унывают и умирать не собираются. Внезапно в деревню приезжает на постоянное жительство семья узбеков. Приезжие заводят хозяйство и..."),
        make("m754", 40732, "Русский ковчег", "Русский ковчег", "2002", 7.2, "фэнтези, драма, детектив, история", "Человек – наш современник, неожиданно оказывается в Эрмитаже начала 1700 годов, не имея ни малейшего представления о том, как он туда попал. Осматривая залы, он встречает иностранца, в котором угадывает черты известного французского дипломата и..."),
        make("m755", 41083, "Спартак и Калашников", "Спартак и Калашников", "2002", 7.2, "драма, мелодрама, приключения, семейный", "История невероятных приключений 13-летнего воспитанника детдома Шурки Калашникова и овчарки по имени Спартак. Друзья бродяжничают, и их дружба неоднократно подвергается испытаниям на преданность и верность. Судьба заносит их то к «новым русским», то к..."),
        make("m756", 41101, "Свадьба", "Свадьба", "2000", 7.2, "драма, комедия", "Таня возвращается из Москвы в родной город Липки. Все вокруг ей знакомо с детства: дома и их жители, подруги и простой парень Миша, любящий ее еще со школы. На танцах, хлебнув водки для храбрости, Таня пообещала Мише подбросить монетку и, если выпадет..."),
        make("m757", 41076, "Сочинение ко дню победы", "Сочинение ко дню победы", "1998", 7.2, "драма, комедия", "Они не виделись двадцать пять лет - геройский экипаж истребителя, трое фронтовых друзей. Жизнь у каждого сложилась по-разному: один - убежденный коммунист, не пропускающий ни одного «красного» митинга, другой - преуспевающий вице-председатель небедного..."),
        make("m758", 41043, "Северное сияние", "Северное сияние", "2001", 7.1, "драма, мелодрама", "Неполная семья. Дом без мужчины. Дочь без отца. Двадцать лет ожидания, полные детской чистой любви к человеку, которого она никогда не видела. Желание понять причину безразличия отца к ней становится навязчивым. Она решается найти его во что бы то ни..."),
        make("m759", 470841, "Сатисфакция", "Сатисфакция", "2010", 7.0, "драма", "Главный герой Александр, крупный бизнесмен и влиятельный человек в своем городе, после напряженного рабочего дня везет своего друга и помощника Дмитрия в ресторан. Но к удивлению Дмитрия, там их не ждут ни деловые партнеры, ни друзья - в помещении вообще..."),
        make("m760", 687647, "Колоски", "Aftermath", "2012", 6.9, "драма, триллер, военный", "Колоски (2012) — драма, триллер, военный."),
        make("m761", 460255, "Жила-была одна баба", "Once Upon a Time There Lived a Simple Woman", "2011", 6.9, "драма, военный", "Российская историческая драма 2011 года режиссёра андрея смирнова."),
        make("m762", 439733, "Фауст", "Faust (2011 film)", "2011", 6.9, "драма, фэнтези", "Фауст (2011) — драма, фэнтези."),
        make("m763", 501958, "Елена", "Elena", "2011", 6.9, "драма, триллер, криминал", "Российский фильм 2011 года."),
        make("m764", 522036, "Высоцкий. Спасибо, что живой", "Vysotsky. Thank You For Being Alive", "2011", 6.9, "драма, биография", "Российский фильм режиссёра петра буслова."),
        make("m765", 394371, "Фантом", "The Darkest Hour", "2011", 6.9, "боевик, ужасы, триллер, фантастика", "Фантом (2011) — боевик, ужасы, триллер, фантастика."),
        make("m766", 103299, "Утомлённые солнцем 2: Предстояние", "Burnt by the Sun 2：Escape", "2010", 6.9, "драма, военный", "Российский художественный фильм 2010 года режиссёра никиты михалкова."),
        make("m767", 439906, "Чёрная Молния", "Black Lightning", "2009", 6.9, "боевик, фэнтези, фантастика", "Российский супергеройский фильм."),
        make("m768", 276379, "Последнее воскресение", "The Last Station", "2009", 6.9, "драма, биография", "Фильм майкла хоффмана 2009 года."),
        make("m769", 432763, "Концерт", "Le Concert", "2009", 6.9, "комедия, драма", "Российский художственный фильм 2009 года режиссёра раду михайляну."),
        make("m770", 280938, "Адмиралъ", "The Admiral", "2008", 6.9, "приключения, драма, мелодрама, военный", "Российский биографический фильм 2008 года режиссёра андрея кравчука."),
        make("m771", 146489, "Тюльпан", "Tulpan", "2008", 6.9, "комедия, драма", "Тюльпан (2008) — комедия, драма."),
        make("m772", 260315, "Мы из будущего", "Black Hunters", "2008", 6.9, "боевик, приключения, фэнтези, драма", "Фантастический фильм 2008 года о путешествии во времени."),
        make("m773", 259876, "Особо опасен", "Wanted", "2008", 6.9, "боевик", "Американский боевик."),
        make("m774", 395684, "Александр. Невская битва", "Alexander", "2008", 6.9, "боевик, приключения, военный, история", "Российский художественный фильм 2008 года режиссёра игоря каленова."),
        make("m775", 225011, "Изгнание", "The Banishment", "2007", 6.9, "драма, мелодрама", "Российский художественный фильм 2007 года режиссёра андрея звягинцева."),
        make("m776", 84675, "Монгол", "Mongol", "2007", 6.9, "драма, военный, история, биография", "Кинофильм сергея бодрова-старшего, 2007."),
        make("m777", 50812, "Похищение", "Captivity", "2007", 6.9, "драма, ужасы, триллер, детектив", "Фильм 2007 года."),
        make("m778", 105013, "Бой с тенью 2: Реванш", "Shadowboxing 2: Revenge", "2007", 6.9, "боевик, драма, криминал", "Фильм антона мегердичева 2007 года."),
        make("m779", 81371, "Волкодав из рода Серых Псов", "Wolfhound", "2006", 6.9, "приключения, боевик, фэнтези", "Российский художественный фильм режиссёра николая лебедева, снятый в 2006 году."),
        make("m780", 160937, "Персона нон грата", "Persona non grata", "2005", 6.9, "драма", "Персона нон грата (2005) — драма."),
        make("m781", 80774, "Водитель для Веры", "A Driver for Vera", "2004", 6.9, "драма", "Кинофильм 2004 года."),
        make("m782", 102413, "Птеродактиль", "Pterodactyl", "2004", 6.9, "боевик, приключения, фантастика, ужасы", "Птеродактиль (2004) — боевик, приключения, фантастика, ужасы."),
        make("m783", 41252, "Коктебель", "Roads to Koktebel", "2003", 6.9, "приключения, драма, мелодрама", "Российский художественный фильм режиссёров бориса хлебникова и алексея попогребского 2003 года."),
        make("m784", 390377, "Анатомия «Тату»", "Anatomy of t.A.T.u.", "2003", 6.9, "документальный", "Российский документальный фильм."),
        make("m785", 722, "К-19", "K-19: The Widowmaker", "2002", 6.9, "драма, триллер, история", "Американская историческая драма 2002 года режиссёра кэтрин бигелоу."),
        make("m786", 52408, "Побег из Гулага", "As Far as My Feet Will Carry Me", "2001", 6.9, "приключения, драма, военный", "Фильм 2001 года."),
        make("m787", 41084, "Старые клячи", "Old Hags", "2000", 6.9, "драма", "Российский художественный фильм 2000 года, снятый эльдаром рязановым."),
        make("m788", 40704, "Романовы. Венценосная семья", "The Romanovs: An Imperial Family", "2000", 6.9, "драма, история, биография", "Российский художественный фильм (2000 год)."),
        make("m789", 41299, "Лунный папа", "Luna Papa", "1999", 6.9, "драма", "Фильм бахтиёра худойназарова."),
        make("m790", 41625, "Молох", "Moloch", "1999", 6.9, "драма, биография", "Молох (1999) — драма, биография."),
        make("m791", 41087, "Страна глухих", "The Country of Deaf", "1998", 6.9, "драма", "Фильм валерия тодоровского."),
        make("m792", 40777, "Три истории", "Three Stories", "1997", 6.9, "драма", "Фильм киры муратовой."),
        make("m793", 7652, "Кавказский пленник", "Prisoner of the Mountains", "1996", 6.9, "драма, военный", "Художественный фильм."),
        make("m794", 40848, "Утомлённые солнцем", "Burnt by the Sun", "1994", 6.9, "военный, драма", "Российско-французский фильм 1994 года режиссёра никиты михалкова."),
        make("m795", 5629, "Полицейская академия 7: Миссия в Москве", "Police Academy: Mission to Moscow", "1994", 6.9, "комедия, криминал", "Американская кинокомедия 1994 года режиссёра алана меттера."),
        make("m796", 18313, "Предсказание", "The Prophecy", "1993", 6.9, "триллер, мелодрама, детектив", "Предсказание (1993) — триллер, мелодрама, детектив."),
        make("m797", 41042, "Серые волки", "The Gray Wolves", "1993", 6.9, "боевик, история, биография", "Российский художественный фильм 1993 года режиссёра игоря гостева."),
        make("m798", 40833, "Бесконечность", "Infinitas", "1992", 6.9, "драма", "Бесконечность (1992) — драма."),
        make("m799", 41300, "Луна-парк", "Luna Park", "1992", 6.9, "драма", "Фильм 1992 года российского режиссёра павла лунгина."),
        make("m800", 17636, "Орландо", "Orlando", "1992", 6.9, "фэнтези, драма", "Фильм салли поттер (1992)."),
        make("m801", 41074, "Сны", "Сны", "1993", 6.8, "комедия, история", "Аристократка XIX века Графиня Призорова живет в Москве. Она богата и молода, но с некоторых пор ей стали сниться очень странные сны. Будто она не графиня, а уборщица Маша Степанова, работает в Москве, в 1993 году, в столовой № 9. Она лимитчица из глубинки..."),
        make("m802", 5453060, "Казнить нельзя помиловать", "Mercy", "2026", 6.7, "детектив, триллер, боевик, фантастика", "Ближайшее будущее, Лос-Анджелес. Для борьбы с высоким уровнем преступности правительство начинает использовать судебную ИИ-систему «Милосердие», которая определяет, виновен ли подозреваемый, и сама приводит приговор в исполнение. Через два года в кресле..."),
        make("m803", 395372, "Духless", "Духless", "2011", 6.7, "драма", "Главный герой фильма - 29-летний топ-менеджер крупного международного банка по имени Макс. Он уверен, что жизнь удалась, ведь у него есть то, о чём многие не могут даже и мечтать: дорогая машина, пентхаус и вечеринки. Свою жизнь Максим тратит на..."),
        make("m804", 5223, "Анна Каренина", "Anna Karenina", "1997", 6.7, "драма, мелодрама", "Красивая молодая женщина из дворянской семьи, чья жизнь была одинокой и пустой, несмотря на жизнь в роскоши с мужем и сыном. Решительный молодой офицер с высоким дворянским титулом и страстным сердцем. Их история началась с тайной влюблённости, о которой,..."),
        make("m805", 1162604, "Спутник", "Спутник", "2020", 6.3, "фантастика, ужасы, драма", "СССР, 1983 год. На Землю возвращается космический аппарат, но от людей скрывают, что из двух космонавтов живым можно считать только одного. Что произошло на борту, остается загадкой, но факты указывают на то, что космонавты столкнулись с новой формой..."),
        make("m806", 51198, "Зимняя жара", "25 degrés en hiver", "2004", 6.3, "драма, комедия", "Бельгия. Брюссель. Зима. На одном конце города - девушка Соня из Украины мечется в поисках любимого. Он уехал в Бельгию и пропал. На другом конце города непутевый интеллигентный папаша Мигель опять опаздывает на работу. Его маленькая дочь Лаура скучает по...")

    ]

    // Золотая коллекция советского кино
    private static let sovietMovies: [MediaSearchResult] = [
        make("ru101", 77331, "Ирония судьбы, или С лёгким паром!", "The Irony of Fate", "1975", 8.2, "комедия, мелодрама, драма", "Перепутав адреса, москвич Женя Лукашин попадает в ленинградскую квартиру Нади и накануне Нового года встречает свою судьбу."),
        make("ru102", 43869, "Служебный роман", "Office Romance", "1977", 8.2, "мелодрама, комедия", "Неуклюжий сотрудник статистического учреждения неожиданно влюбляется в собственную строгую начальницу."),
        make("ru103", 46708, "Москва слезам не верит", "Moscow Does Not Believe in Tears", "1979", 8.2, "мелодрама, драма, комедия", "Три подруги приезжают в Москву в 1950-е, и спустя двадцать лет каждая приходит к своему счастью."),
        make("ru104", 46066, "Белое солнце пустыни", "White Sun of the Desert", "1970", 8.2, "боевик, комедия, приключения, военный", "Красноармеец Фёдор Сухов защищает гарем от бандита Абдуллы в среднеазиатской пустыне."),
        make("ru105", 44386, "Джентльмены удачи", "Gentlemen of Fortune", "1971", 8.3, "комедия, криминал", "Доброго воспитателя детсада отправляют в колонию под видом опасного рецидивиста."),
        make("ru106", 42664, "Иван Васильевич меняет профессию", "Ivan Vasilievich Changes Profession", "1973", 8.3, "комедия, фантастика, приключения", "Изобретатель Тимофеев переносит Ивана Грозного в современную Москву, а управдома Шпака — в XVI век."),
        make("ru107", 46225, "Бриллиантовая рука", "The Diamond Arm", "1968", 8.4, "комедия, криминал, приключения", "Скромный Семён Семёнович Горбунков случайно становится курьером контрабандистов с гипсом на руке."),
        make("ru108", 44745, "Кавказская пленница, или Новые приключения Шурика", "Kidnapping, Caucasian Style", "1966", 8.2, "комедия, приключения", "Студент Шурик помогает вырваться из плена кавказской красавице Нине, похищенной собственным женихом."),
        make("ru109", 42782, "Операция «Ы» и другие приключения Шурика", "Operation Y and Other Shurik's Adventures", "1965", 8.3, "комедия, криминал", "Три новеллы о студенте Шурике: он готовится к экзаменам, охраняет склад и воспитывает хулигана."),
        make("ru110", 46789, "12 стульев", "The Twelve Chairs", "1971", 8.0, "комедия, приключения, криминал", "Великий комбинатор Остап Бендер ищет бриллианты, спрятанные в одном из двенадцати стульев мадам Петуховой."),
        make("ru111", 77335, "Собачье сердце", "Heart of a Dog", "1988", 8.1, "драма, комедия, фантастика", "Профессор Преображенский пересаживает собаке Шарику человеческий гипофиз, и результат превосходит все ожидания."),
        make("ru112", 43970, "Сталкер", "Stalker", "1979", 8.1, "фантастика, драма, детектив", "Проводник ведёт двоих путников в Зону к комнате, где исполняются самые сокровенные желания."),
        make("ru113", 43911, "Солярис", "Solaris", "1972", 7.9, "фантастика, драма, детектив", "Психолог Крис Кельвин прибывает на станцию у планеты Солярис, где память обретает плоть."),
        make("ru114", 8385, "Андрей Рублёв", "Andrei Rublev", "1966", 8.1, "драма, история", "История иконописца Андрея Рублёва на фоне жестоких и трагических событий Руси XV века."),
        make("ru115", 45275, "Зеркало", "Mirror", "1975", 7.9, "драма, биография", "Поэтическая исповедь режиссёра, сплетающая воспоминания детства, войну и образ матери."),
        make("ru116", 46089, "Берегись автомобиля", "Beware of the Car", "1966", 8.1, "комедия, криминал, мелодрама", "Скромный страховой агент по ночам угоняет автомобили у спекулянтов, чтобы вернуть их государству."),
        make("ru117", 44027, "Судьба человека", "Fate of a Man", "1959", 8.4, "драма, военный", "Война отнимает у Андрея Соколова семью, но не способность сострадать и оставаться человеком."),
        make("ru118", 7724, "Летят журавли", "The Cranes Are Flying", "1957", 8.3, "драма, мелодрама, военный", "Вероника теряет на войне любимого и проходит через предательство, потерю и надежду."),
        make("ru119", 43395, "А зори здесь тихие", "The Dawns Here Are Quiet", "1972", 8.1, "драма, военный", "Старшина и пятеро молодых зенитчиц вступают в неравный бой с диверсантами."),
        make("ru120", 45146, "Любовь и голуби", "Love and Pigeons", "1984", 8.1, "комедия, мелодрама", "Василий Кузякин уезжает на курорт, где его настигает курортный роман, а дома ждёт жена и голуби."),
        make("ru121", 77203, "Покровские ворота", "Pokrovskie Gates", "1982", 8.3, "комедия, мелодрама, музыка", "Атмосферная история об обитателях коммунальной квартиры в Москве 1950-х."),
        make("ru122", 44811, "Кин-дза-дза!", "Kin-dza-dza!", "1986", 8.2, "фантастика, комедия, приключения", "Два землянина случайно переносятся на пустынную планету Плюк с чуждыми порядками и языком."),
        make("ru123", 45524, "Чучело", "Scarecrow", "1983", 7.9, "драма", "Новая ученица Лена Бероева становится изгоем в классе после того, как берёт на себя чужую вину."),
        make("ru124", 45028, "Курьер", "Courier", "1986", 7.8, "драма, комедия", "Странный московский юноша Иван работает курьером и пытается найти своё место в жизни."),
        make("ru125", 42736, "Офицеры", "Ofitsery", "1971", 8.5, "драма, военный", "Судьбы двух друзей — Алексея Трофимова и Ивана Вараввы — прослеживаются на протяжении нескольких десятилетий: от боёв Гражданской войны до Великой Отечественной."),
        make("ru126", 42571, "Иди и смотри", "Иди и смотри", "1985", 8.4, "драма, военный, история", "1943 год, Великая Отечественная война. Подросток Флёра, откопав карабин среди обрывков колючей проволоки, ржавых пулемётных лент и простреленных касок, отправляется в лес к партизанам."),
        make("ru127", 44691, "Калина красная", "Red Guelderbush", "1973", 8.3, "драма", "Вор-рецидивист Егор Прокудин по прозвищу Горе выходит на свободу после очередной отсидки. Он едет в деревню Ясное к Любе Байкаловой, с которой переписывался, отбывая наказание."),
        make("ru128", 46063, "Белорусский вокзал", "Белорусский вокзал", "1971", 8.4, "драма", "Герои фильма расстались на Белорусском вокзале летом 1945-го. Спустя четверть века они встречаются на похоронах боевого товарища. В их душах с новой силой оживает пережитое."),
        make("ru129", 44467, "Гараж", "Гараж", "1979", 8.1, "драма, комедия", "На заседании гаражного кооператива предстоит выбрать четырех «крайних», которые должны сами отказаться от будущего собственного гаража. Но выбора, в общем-то, и нет — правление кооператива уже составило список сокращаемых, который собранию надо лишь утвердить."),
        make("ru130", 42799, "Осенний марафон", "Осенний марафон", "1979", 8.1, "драма, мелодрама, комедия", "У талантливого педагога и переводчика Бузыкина нерешительный характер. Он не может оставить жену и уйти к любимой женщине, не может отказать эксплуатирующей его талант сокурснице, терпит посещения доморощенного философа-алкаша, а когда, наконец, решается…"),
        make("ru131", 77282, "Обыкновенное чудо", "Обыкновенное чудо", "1978", 8.3, "музыка, фэнтези, мелодрама", "Пришло время – волшебник женился, остепенился, занялся хозяйством. Но однажды, встретив в лесу медведя, все-таки не вытерпел: взял и превратил его в прекрасного юношу, поставив условие, что тот снова станет медведем, если его поцелует принцесса."),
        make("ru132", 77283, "Тот самый Мюнхгаузен", "Тот самый Мюнхгаузен", "1979", 8.4, "фэнтези, драма, комедия", "Комическая фантазия о жизни, любви и смерти знаменитого барона Мюнхгаузена, жившего в XVIII веке и ставшего героем многих веселых книг и преданий, опирается на персонажей и эпизоды знаменитого романа Р."),
        make("ru133", 25108, "В бой идут одни старики", "Only Old Men Are Going to Battle", "1974", 8.7, "военный, драма, комедия", "Эта эскадрилья стала «поющей» - так капитан Титаренко подбирал себе новичков. Его «старикам» было не больше двадцати, но «желторотиков», пополнение из летных училищ ускоренного выпуска, в бой все равно, по возможности, не пускали."),
        make("ru134", 45748, "Весна на Заречной улице", "Spring on Zarechnaya Street", "1956", 8.2, "драма, мелодрама", "Лучший сталевар завода Саша Савченко не привык к отказам женщин. Решив по-быстрому покорить молодую учительницу Татьяну Левченко из школы рабочей молодёжи, он неожиданно получает отказ."),
        make("ru135", 44720, "Карнавальная ночь", "Carnival in Moscow", "1956", 8.2, "комедия, музыка, мелодрама", "Команда молодых работников клуба готовится к встрече Нового года. Они задумывают провести интересный и веселый праздник, но, на беду ребят, их берется контролировать директор клуба Огурцов — бюрократ, буквоед и чинуша."),
        make("ru136", 43104, "Полосатый рейс", "Полосатый рейс", "1961", 8.1, "комедия, семейный, приключения", "На советский теплоход погрузили опасный груз — тигров и львов, а сопровождать приставили буфетчика. Во время плавания маленькая обезьянка, подаренная покупателю, открывает клетки. Хищники выходят на свободу, вся команда в ужасе разбегается."),
        make("ru137", 43977, "Старики-разбойники", "Старики-разбойники", "1971", 8.0, "драма, комедия, криминал", "Следователя прокуратуры Мячикова, достигшего пенсионного возраста, пытаются насильно «уйти» с работы, так как на его место есть кандидат, присланный «сверху»."),
        make("ru138", 46421, "Невероятные приключения итальянцев в России", "A Mad, Mad, Mad Adventure in Russia", "1973", 8.1, "комедия, приключения, криминал", "В одной из римских больниц скончалась русская эмигрантка. Старая дама, некогда эмигрировавшая из России, поведала своей внучке Ольге, что все ее огромное состояние спрятано в Ленинграде «под львом»."),
        make("ru139", 45389, "Золотой телёнок", "If I Had a Million Rubles", "1968", 8.3, "комедия", "Великий комбинатор Остап Бендер с детства мечтает о Рио-де-Жанейро. Ему известно множество способов «сравнительно честного отъема денег у граждан», но где же в Советской России найти гражданина, обладающего хотя бы полумиллионом рублей?"),
        make("ru140", 77265, "Приключения Шерлока Холмса и доктора Ватсона: Знакомство", "Sherlock Holmes and Dr. Watson: Bloody inscription", "1979", 8.5, "криминал, детектив", "В первой серии мы оказываемся свидетелями знакомства Шерлока Холмса с доктором Ватсоном. Во второй — Шерлок Холмс раскроет тайну «кровавой надписи» и выследит загадочного неуловимого убийцу."),
        make("ru141", 43602, "Самая обаятельная и привлекательная", "Самая обаятельная и привлекательная", "1985", 8.3, "мелодрама, комедия", "У инженера Нади Клюевой максимум общественной и минимум личной жизни. Всё меняется, когда она случайно встречает в автобусе свою старую знакомую, бывшую одноклассницу Сусанну, ныне работающую социологом на заводе бытовых кондиционеров."),
        make("ru142", 79450, "Чародеи", "Чародеи", "1982", 8.0, "фантастика, мелодрама, комедия", "Новогодняя сказка о том, что настоящая любовь может творить чудеса. В институте «НУИНУ» (научный универсальный институт необыкновенных услуг) кипит бурная работа по изготовлению волшебной палочки."),
        make("m635", 45686, "Вдовы", "Вдовы", "1976", 8.8, "драма", "Под старость две вдовы Александра Матвеевна и Елизавета Егоровна зажили в одном доме. Сблизило их не только одиночество, но и общая забота — могила двух неизвестных солдат, за которой они ухаживают более 30 лет. Внезапно районное начальство решает из «их»..."),
        make("m636", 42454, "Евдокия", "Евдокия", "1961", 8.7, "драма", "В небольшом провинциальном городке живут рабочий по имени Евдоким и его жена — Евдокия. Своих детей у них нет, они воспитывают приемных. Их жизнь может показаться на первый взгляд незамысловатой, обыденной — однако на самом деле она полна сильных страстей,..."),
        make("m637", 42201, "Там, на неведомых дорожках...", "Там, на неведомых дорожках...", "1982", 8.5, "фэнтези, семейный", "Школьник Митя, приехав на каникулы в деревню, попадает в волшебную страну, где вместе с героями любимых книжек вступает в борьбу со всеми сказочными злодеями: Кащеем Бессмертным, Соловьем-Разбойником. И даже Лихо Одноглазое удалось одолеть смельчакам!"),
        make("m638", 45660, "Вам и не снилось...", "Вам и не снилось...", "1980", 8.3, "драма, мелодрама", "Школьники Роман и Катя тянутся друг к другу со всей безоглядностью первой любви. Мать Кати очень счастлива во втором браке и в озарении этого счастья хорошо понимает дочь. Роман находит поддержку у отца, давно и безответно любящего Катину маму. Но рядом..."),
        make("m639", 45314, "Жестокий романс", "Жестокий романс", "1984", 8.2, "драма, мелодрама", "1877 год, городок Бряхимов на берегу Волги. Дворянка уважаемой фамилии обеднела после смерти мужа, поэтому делает всё, чтобы выдать красавицу-дочь Ларису за богатого."),
        make("m640", 43423, "Афоня", "Афоня", "1975", 8.2, "драма, мелодрама, комедия", "Слесарь-сантехник ЖЭКа Афанасий Борщев, которого жильцы запросто зовут Афоня, — человек открытой и доброй души. Живет он, правда, бездумно и легко, но, может быть, именно потому бывает ему порой тоскливо. Тогда он наведывается в местную пивную, где есть у..."),
        make("m641", 45413, "Звезда пленительного счастья", "Звезда пленительного счастья", "1975", 8.2, "драма, мелодрама, история", "После подавления восстания на Сенатской площади события развивались трагически: пятеро декабристов казнены, большинство отправлены в Сибирь. И вслед за ними, сквозь мороз и лишения, поехали их жёны."),
        make("m642", 46047, "Бег", "Бег", "1970", 8.2, "драма, военный, история", "Двадцатый год. Гражданская война близится к завершению. После вторжения Красной Армии в Крым начинается исход всех, кто искал спасения от «окаянных дней» революции. В этом страшном течении оказываются рядом самые разные люди - беззащитная Серафима..."),
        make("m643", 45311, "Женя, Женечка и «Катюша»", "Женя, Женечка и «Катюша»", "1967", 8.2, "мелодрама, комедия, военный", "Солдат Женя Колышкин - хрупкий интеллигент с Арбата - сплошное недоразумение в военных буднях. Отправившись в предновогоднюю ночь за посылкой, он натыкается на немецкий блиндаж. Ему удается спастись, но гауптвахта неизбежна. Незавидную участь Жени..."),
        make("m644", 43811, "Сказка о потерянном времени", "Сказка о потерянном времени", "1964", 8.2, "фэнтези, комедия, семейный", "Четверо злых волшебников решили вернуть себе молодость. Но для этого им было необходимо найти людей, бесцельно растрачивающих свое время. Удача улыбнулась им в лице четверых безалаберных школьников. Из-за колдовства школьники постарели, а волшебники..."),
        make("m645", 45174, "За двумя зайцами", "За двумя зайцами", "1961", 8.2, "мюзикл, комедия", "Жил-был молодой бездельник по фамилии Голохвастый. Он держал в Киеве цирюльню, пребывающую в плачевном состоянии, но большую часть времени проводил в кутежах и карточных играх. Проигравшись по крупному, Голохвастый решил поправить дела женитьбой…"),
        make("m646", 95204, "Дружок", "Дружок", "1958", 8.2, "комедия, семейный, детский", "Веселые дачные приключения восьмилетних друзей — Миши и Коли, а также их лохматого приятеля — верного и терпеливого Дружка."),
        make("m647", 43998, "Сто дней после детства", "Сто дней после детства", "1975", 8.1, "драма, мелодрама", "Это лето в пионерском лагере запомнится Мите Лопухину надолго. Оно стало последним летом детства. Оно одарило Митю дружбой с прекрасным человеком, который открыл подростку смысл и величие искусства. А главное - он узнал радость и горечь первой любви."),
        make("m648", 46711, "Москва — Кассиопея", "Москва — Кассиопея", "1973", 8.1, "фантастика, комедия, приключения, семейный", "Виктор Середа, школьный авторитет во всем, что касается точных наук, рассказывает о проекте полета к созвездию Кассиопеи на космическом корабле «Заря». Собственно, ничего бы не произошло, если бы вдруг не появилась некая загадочная личность,..."),
        make("m649", 45256, "Здравствуй и прощай", "Здравствуй и прощай", "1972", 8.1, "мелодрама, комедия", "Трогательная история любви молодой женщины, которую с тремя детьми бросил муж, а сам уехал в город искать «смысл жизни» и пропал в поисках лучшей доли, и участкового милиционера, человека положительного во всех отношениях. Он сумел растопить сердце женщины..."),
        make("m650", 45352, "Зигзаг удачи", "Зигзаг удачи", "1968", 8.1, "комедия", "Молодой фотограф Володя Орешников выигрывает 10000 рублей. Товарищи по работе, не долго думая, организовывают общественный суд. Дело в том, что 20 рублей на покупку облигации Орешников тайком взял из кассы взаимопомощи, председателем которой он был."),
        make("m651", 45833, "Волшебная лампа Аладдина", "Волшебная лампа Аладдина", "1967", 8.1, "фэнтези, мелодрама, приключения", "Злой колдун-магрибинец взывает к звездам, чтобы те поведали ему имя человека, что найдет волшебную лампу, способную творить чудеса. Звезды ответили: «Это Аладдин». В Багдаде живет дочь султана, красавица Будур. Всякий, кто посмеет взглянуть на нее, будет..."),
        make("m652", 42398, "Я шагаю по Москве", "Я шагаю по Москве", "1963", 8.1, "мелодрама, комедия", "Володя живёт и работает в Сибири, а в Москве он проездом. В метро он знакомится с Колей — задорным парнем, который возвращается с ночной смены. Володя собирается остановиться у своих друзей, но не знает точно, где находится нужный переулок, и Коля..."),
        make("m653", 42667, "Иваново детство", "Иваново детство", "1962", 8.1, "драма, военный, история", "Детство 12-летнего Ивана закончилось в тот день, когда у него на глазах немцы расстреляли мать и сестренку. Отец мальчика погиб на фронте. Оставшись сиротой, Иван уходит в воинскую часть и становится разведчиком."),
        make("m654", 43471, "Алешкина любовь", "Алешкина любовь", "1960", 8.1, "драма, мелодрама, комедия", "Робкий парень, геолог-буровик, любит красивую и задорную стрелочницу Зинку. Преданная и безоглядная любовь Алешки постепенно пробуждает у нее ответное чувство, что заставляет окружающих другими глазами посмотреть на неприметного паренька."),
        make("m655", 7661, "Покаяние", "Покаяние", "1984", 8.0, "драма, комедия", "Действие развивается, будто вне времени, без строгого указания на тридцатые годы XX-го века. В образе диктатора Варлама Аравидзе можно узнать черты и Гитлера, и Муссолини, и Сталина, и Берии. Три поколения одной семьи расплачиваются за грехи отцов...."),
        make("m656", 79577, "Зеленый фургон", "Зеленый фургон", "1983", 8.0, "драма, приключения", "Послереволюционная Одесса. Мальчик-гимназист, мечтающий о карьере Шерлока Холмса, поступает в органы правопорядка и быстро взрослеет, сталкиваясь в жестоким цинизмом преступников и с примерами смелости и самопожертвования своих товарищей."),
        make("m657", 43451, "Александр Маленький", "Александр Маленький", "1981", 8.0, "драма, военный", "В мае 1945 года на освобожденной территории Германии в течение двух дней советские солдаты проводят операцию по спасению детей в небольшом городке Бланкенгайме от нападения группы вервольфовцев. Вместе с сотрудницей газеты Тессой Генцер они окажут помощь в..."),
        make("m658", 46237, "Будьте моим мужем", "Будьте моим мужем", "1981", 8.0, "драма, мелодрама, комедия", "Детский врач Виктор отправляется в отпуск на южный курорт. Там он знакомится с красивой, но своеобразной Натальей и её сыном Ильёй. Женщина просит Виктора помочь ей получить комнату для ночлега. Для этого мужчине надо притвориться ее мужем."),
        make("m659", 45185, "За спичками", "За спичками", "1980", 8.0, "комедия, приключения, история", "В доме Ихалайнена кончились спички и невозможно развести огонь для приготовления столь любимого финнами кофе. Потом случайная встреча с приятелем, и как следствие того, нарушение данного десять лет назад зарока не брать в рот спиртного. Затем неожиданное..."),
        make("m660", 46770, "Мертвый сезон", "Мертвый сезон", "1968", 8.0, "детектив, драма", "В аэропорту одной из европейских стран убит связной между немецким военным преступником доктором Хаасом и западногерманской разведкой. В кармане убитого обнаружена шифровка о закупке сырья для массового производства газа Эр-Эйч — нового психо-химического..."),
        make("m661", 42455, "Евгений Онегин", "Евгений Онегин", "1958", 8.0, "драма, музыка", "Фильм-опера по одноименному роману в стихах А.С.Пушкина и опере П.И.Чайковского. Болезнь дядюшки вынуждает дворянина Евгения Онегина покинуть Петербург и отправиться к одру больного..."),
        make("m662", 45321, "Жила-была девочка", "Жила-была девочка", "1944", 8.0, "драма, военный", "История двух маленьких блокадниц в осажденном Ленинграде — 7-летней Настеньки и 5-летней Катеньки. Голод, холод, путешествия через вымерзший город к Неве с санками за водой, смерть матери, ранение — все это выпало на долю детей, перенесших наравне со..."),
        make("m663", 45771, "Вий", "Вий", "1967", 7.9, "ужасы, фэнтези, драма", "Студент-философ Хома Брут должен провести в деревенской церкви три ночи у гроба умершей панночки. Парень будет читать молитвы над телом покойницы, но в деревне ходят слухи, что она была ведьмой."),
        make("m664", 46022, "Балтийское небо", "Балтийское небо", "1960", 7.9, "драма, военный, история", "Одна из суровых страниц Великой Отечественной войны - героическая оборона Ленинграда. В эскадрилью истребителей прибывает новый летчик - майор Лунин. Рассказ о суровых буднях защитников Ленинграда, полных героики и трагизма; о тяжелой доле жителей города,..."),
        make("m665", 43540, "Аршин Мал Алан", "Аршин Мал Алан", "1945", 7.9, "мюзикл, комедия", "Баку начала ХХ века. Молодой купец решает жениться и, вопреки закону отцов, пытается увидеть свою будущую спутницу жизни до свадьбы..."),
        make("m666", 45435, "Чапаев", "Чапаев", "1934", 7.9, "биография, военный, драма, история", "Василий Иванович Чапаев, командир 25-ой дивизии Красной армии, готовится к решающему сражению с отборными частями каппелевцев, возглавляемых полковником Бороздиным. Партия присылает ему на помощь Дмитрия Фурманова — молодого, но образованного и умного..."),
        make("m667", 481, "Броненосец «Потемкин»", "Броненосец «Потемкин»", "1925", 7.9, "триллер, драма, история", "Российская империя, июнь 1905 года. Матросы Черноморского флота, служащие на броненосце «Князь Потемкин-Таврический», отказываются от борща с испорченным мясом. Бунтовщиков приговаривают к расстрелу, но команда корабля под предводительством матроса..."),
        make("m668", 43422, "Афганский излом", "Afghan Breakdown", "1991", 7.2, "военный", "Афганский излом (1991) — военный."),
        make("m669", 25097, "Анна Карамазофф", "Anna Karamazoff", "1991", 7.2, "драма", "Фильм режиссёра рустама хамдамова 1991 года."),
        make("m670", 46558, "Мать", "Mother", "1990", 7.2, "драма", "Советский художественный фильм 1990."),
        make("m671", 45224, "Замри — умри — воскресни!", "Freeze Die Come to Life", "1990", 7.2, "драма", "Советский художественный полнометражный чёрно-белый драматический фильм 1989 года."),
        make("m672", 45599, "В городе Сочи тёмные ночи", "How Dark the Nights Are on the Black Sea", "1989", 7.2, "драма", "В городе Сочи тёмные ночи (1989) — драма."),
        make("m673", 45244, "Завтра была война", "Tomorrow Was the War", "1987", 7.2, "драма", "Советский фильм."),
        make("m674", 44919, "Координаты смерти", "Coordinates of Death", "1986", 7.2, "драма, военный", "Координаты смерти (1986) — драма, военный."),
        make("m675", 45966, "Выйти замуж за капитана", "To Marry a Captain", "1985", 7.2, "драма", "Советский художественный фильм 1985 года, снятый режиссёром виталием мельниковым."),
        make("m676", 44406, "Фавориты луны", "Favorites of the Moon", "1984", 7.2, "драма", "Фавориты луны (1984) — драма."),
        make("m677", 43315, "Прощание", "Farewell", "1983", 7.2, "драма", "Советский художественный фильм 1983 года режиссёров элема климова и ларисы шепитько."),
        make("m678", 43858, "Случай в квадрате 36-80", "Incident at Map Grid 36-80", "1982", 7.2, "боевик, триллер", "Советский фильм 1982 года."),
        make("m679", 43428, "Агония", "Agony", "1981", 7.2, "история, биография", "Фильм элема климова."),
        make("m680", 45488, "Через тернии к звёздам", "Per Aspera Ad Astra", "1981", 7.2, "приключения, фантастика", "Научно-фантастический фильм ричарда викторова 1980 года по сценарию кира булычёва."),
        make("m681", 45054, "Ледяная внучка", "Granddaughter of Ice", "1980", 7.2, "фэнтези, мюзикл", "Ледяная внучка (1980) — фэнтези, мюзикл."),
        make("m682", 45294, "Жена ушла", "The Wife Has Left", "1980", 7.2, "драма", "Советский художественный фильм 1979 года."),
        make("m683", 44646, "Отель «У погибшего альпиниста»", "Dead Mountaineer's Hotel", "1979", 7.2, "драма, фантастика", "Отель «У погибшего альпиниста» (1979) — драма, фантастика."),
        make("m684", 45299, "Женитьба", "Marriage", "1978", 7.2, "комедия", "Женитьба (1978) — комедия."),
        make("m685", 432652, "Степанова памятка", "Stepan's Remembrance", "1977", 7.2, "фэнтези", "Советский фильм-сказка 1976 года режиссёра константина ершова."),
        make("m686", 25085, "Табор уходит в небо", "Queen of the Gypsies", "1976", 7.2, "драма, мелодрама, мюзикл", "Советский драматический фильм 1976 года."),
        make("m687", 46490, "Мама", "Ma-ma", "1976", 7.2, "фэнтези, семейный, мюзикл", "Фильм элизабеты бостан (1976)."),
        make("m688", 46354, "Древо желания", "The Wishing Tree", "1976", 7.2, "драма", "Советский художественный фильм-притча, снятый режиссёром тенгизом абуладзе."),
        make("m689", 45271, "Земля Санникова", "The Sannikov Land", "1973", 7.2, "приключения", "Советский художественный полнометражный приключенческий фильм."),
        make("m690", 45918, "Всадник без головы", "The Headless Horseman", "1973", 7.2, "приключения, мелодрама, вестерн", "Всадник без головы (1973) — приключения, мелодрама, вестерн."),
        make("m691", 68470, "Эоломея", "Eolomea", "1972", 7.2, "драма, фантастика", "Художественный фильм германа чохе."),
        make("m692", 45046, "Лаутары", "Lăutarii", "1972", 7.2, "драма", "Лаутары (1972) — драма."),
        make("m693", 42147, "Руслан и Людмила", "Ruslan and Ludmila", "1972", 7.2, "фэнтези, мелодрама", "Двухсерийный фильм александра птушко (1972)."),
        make("m694", 392586, "Червона рута", "Chervona Ruta", "1971", 7.2, "мелодрама, мюзикл", "Фильм 1971 года."),
        make("m695", 44924, "Король Лир", "King Lear", "1970", 7.2, "драма", "Советский фильм."),
        make("m696", 585295, "Я помню тебя, учитель", "Bizim Cäbish Müällim", "1969", 7.2, "драма, военный", "Фильм гасана сеидбейли."),
        make("m697", 44074, "Сюжет для небольшого рассказа", "Subject for a Short Story", "1969", 7.2, "драма, биография", "Советско-французский биографический фильм сергея юткевича 1969 года о жизни антона чехова, создании пьесы «чайка» и его отношениях с ликой мизиновой."),
        make("m698", 467915, "Последняя ночь детства", "The Last Night of Childhood", "1968", 7.2, "комедия, драма, криминал", "Последняя ночь детства (1968) — комедия, драма, криминал."),
        make("m699", 437339, "Солярис", "Solaris", "1968", 7.2, "драма, фантастика", "Советский телеспектакль в двух сериях 1968 года."),
        make("m700", 43788, "Сильные духом", "Strong with Spirit", "1967", 7.2, "приключения, биография, военный", "Сильные духом (1967) — приключения, биография, военный."),
        make("m701", 44934, "Короткие встречи", "Brief Encounters", "1967", 7.2, "мелодрама", "Короткие встречи (1967) — мелодрама."),
        make("m702", 44086, "Дайте жалобную книгу", "Give me a complaints book", "1965", 7.2, "комедия", "Советский художественный фильм 1965 года."),
        make("m703", 46660, "Застава Ильича", "I Am Twenty", "1965", 7.2, "драма", "Фильм марлена хуциева."),
        make("m704", 314254, "Родник для жаждущих", "A Spring for the Thirsty", "1965", 7.2, "драма", "Советский украинский фильм 1965 года."),
        make("m705", 44218, "Отец солдата", "Father of a Soldier", "1964", 7.2, "драма, военный", "Советский чёрно-белый художественный фильм."),
        make("m706", 44480, "Где ты, моя Зульфия?", "Yor-yor", "1964", 7.2, "комедия, мюзикл", "Где ты, моя Зульфия? (1964) — комедия, мюзикл."),
        make("m707", 45338, "Живёт такой парень", "There Is Such a Lad", "1964", 7.2, "драма", "Фильм  василия шукшина (1964)."),
        make("m708", 44929, "Королевство кривых зеркал", "Kingdom of Crooked Mirrors", "1963", 7.2, "фэнтези", "Фильм александра роу."),
        make("m709", 43128, "Порожний рейс", "A Trip Without a Load", "1963", 7.2, "драма", "Советский художественный фильм 1962 года режиссёра владимира венгерова."),
        make("m710", 45369, "Знакомьтесь, Балуев!", "Meet Baluyev!", "1963", 7.2, "драма", "Знакомьтесь, Балуев! (1963) — драма."),
        make("m711", 43368, "Пять дней, пять ночей", "Five Days, Five Nights", "1961", 7.2, "история, военный", "Пять дней, пять ночей (1961) — история, военный."),
        make("m712", 45513, "Чистое небо", "Clear Skies", "1961", 7.2, "драма, мелодрама, военный", "Фильм 1961 года."),
        make("m713", 44094, "Дама с собачкой", "The Lady with the Dog", "1960", 7.2, "драма, мелодрама", "Советский фильм 1960 года по одноимённому рассказу а. п. чехова."),
        make("m714", 43822, "Чужие дети", "Other People's Children", "1959", 7.2, "драма", "Чужие дети (1959) — драма."),
        make("m715", 26274, "Убийцы", "The Killers", "1956", 7.2, "триллер", "Советская короткометражная экранизация одноимённого рассказа американского писателя эрнеста хемингуэя."),
        make("m716", 44492, "Герои Шипки", "Heroes of Shipka", "1955", 7.2, "драма, история, военный", "Фильм 1954 года."),
        make("m717", 7345, "Садко", "Sadko", "1953", 7.2, "приключения, фэнтези", "Советский художественный фильм 1952 года режиссёра александра птушко."),
        make("m718", 45017, "Кубанские казаки", "Cossacks of the Kuban", "1950", 7.2, "комедия, мюзикл", "Фильм 1950 года."),
        make("m719", 43408, "Адмирал Нахимов", "Admiral Nachimow", "1947", 7.2, "драма, биография, история, военный", "Фильм 1946 года."),
        make("m720", 46158, "Богдан Хмельницкий", "Bogdan Jmelnitski", "1941", 7.2, "история", "Богдан Хмельницкий (1941) — история."),
        make("m721", 8387, "Александр Невский", "Alexander Nevsky", "1938", 7.2, "драма, биография, история, военный", "Фильм сергея эйзенштейна и дмитрия васильева (1938)."),
        make("m722", 45298, "Женитьба", "Marriage", "1937", 7.2, "комедия", "Женитьба (1937) — комедия."),
        make("m723", 42468, "Юность Максима", "The Youth of Maxim", "1935", 7.2, "драма, история, военный", "Фильм 1934 года."),
        make("m724", 43386, "Пышка", "Boule de Suif", "1934", 7.2, "драма", "Фильм 1934 года."),
        make("m725", 42758, "Окраина", "The Patriots", "1933", 7.2, "драма, военный", "Советский фильм режиссёра бориса барнета, 1933 год."),
        make("m726", 132649, "Да здравствует Мексика!", "¡Que viva México!", "1932", 7.2, "драма", "Неоконченный фильм сергея эйзенштейна."),
        make("m727", 44658, "Соль Сванетии", "Salt for Svaneti", "1930", 7.2, "документальный", "Соль Сванетии (1930) — документальный."),
        make("m728", 43021, "По закону", "Po Zakonu", "1926", 7.2, "боевик, драма, криминал", "Фильм 1926 года."),
        make("m729", 43752, "Шинель", "The Overcoat", "1926", 7.2, "драма", "Шинель (1926) — драма."),
        make("m730", 43965, "Стачка", "Strike", "1925", 7.2, "драма", "Фильм 1925 года."),
        make("m731", 43415, "Аэлита", "Aelita", "1924", 7.2, "драма, фэнтези, фантастика", "Фильм якова протазанова (1924, ссср)."),
        make("m732", 42646, "История одной бильярдной команды", "История одной бильярдной команды", "1988", 6.4, "драма", "Действие этой притчи происходит в обусловленном месте условного государства, куда попадает ссыльный Пачо. Герой делает все для того, чтобы уберечь еще целомудренное население от тлетворного влияния общества потребления."),
        make("m733", 45953, "Вторая весна", "Вторая весна", "1980", 6.4, "драма", "Два неразлучных друга ушли на фронт и там поклялись, что если один из них погибнет, а другой уцелеет, то оставшийся в живых продолжит дело погибшего. Так главным делом жизни Нестерова становятся поиски месторождения ценной глины, начатые его другом еще до...")

    ]

    private static let cartoonMovies: [MediaSearchResult] = [
        make("m295", 551, "Белоснежка и семь гномов", "Snow White and the Seven Dwarfs", "1937", 8.0, "мультфильм, семейный, приключения", "«Белоснежка и семь гномов» — любимый многими мультфильм 1937 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m296", 8220, "Пиноккио", "Pinocchio", "1940", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Пиноккио» (1940) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m297", 536, "Фантазия", "Fantasia", "1940", 8.0, "мультфильм, семейный, приключения", "«Фантазия» (1940) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m298", 8225, "Дамбо", "Dumbo", "1941", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Дамбо» (1941) — мультфильм для всей семьи."),
        make("m299", 8154, "Бэмби", "Bambi", "1942", 8.0, "мультфильм, семейный, приключения", "«Бэмби» (1942) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m300", 8231, "Золушка", "Cinderella", "1950", 8.0, "мультфильм, семейный, приключения", "«Золушка» — любимый многими мультфильм 1950 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m301", 19504, "Алиса в Стране чудес", "Alice in Wonderland", "1951", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Алиса в Стране чудес» (1951) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m302", 8238, "Питер Пэн", "Peter Pan", "1953", 8.0, "мультфильм, семейный, приключения", "«Питер Пэн» (1953) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m303", 8227, "Леди и Бродяга", "Lady and the Tramp", "1955", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Леди и Бродяга» (1955) — мультфильм для всей семьи."),
        make("m304", 8232, "Спящая красавица", "Sleeping Beauty", "1959", 8.0, "мультфильм, семейный, приключения", "«Спящая красавица» (1959) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m305", 8129, "101 далматинец", "One Hundred and One Dalmatians", "1961", 8.0, "мультфильм, семейный, приключения", "«101 далматинец» — любимый многими мультфильм 1961 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m306", 19382, "Меч в камне", "The Sword in the Stone", "1963", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Меч в камне» (1963) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m307", 8133, "Книга джунглей", "The Jungle Book", "1967", 8.0, "мультфильм, семейный, приключения", "«Книга джунглей» (1967) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m308", 26656, "Коты-аристократы", "The Aristocats", "1970", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Коты-аристократы» (1970) — мультфильм для всей семьи."),
        make("m309", 17579, "Робин Гуд", "Robin Hood", "1973", 8.0, "мультфильм, семейный, приключения", "«Робин Гуд» (1973) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m310", 34299, "Спасатели", "The Rescuers", "1977", 8.0, "мультфильм, семейный, приключения", "«Спасатели» — любимый многими мультфильм 1977 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m311", 19117, "Великий мышиный сыщик", "The Great Mouse Detective", "1986", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Великий мышиный сыщик» (1986) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m312", 4687, "Оливер и компания", "Oliver & Company", "1988", 8.0, "мультфильм, семейный, приключения", "«Оливер и компания» (1988) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m313", 8147, "Русалочка", "The Little Mermaid", "1989", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Русалочка» (1989) — мультфильм для всей семьи."),
        make("m314", 15564, "Спасатели в Австралии", "The Rescuers Down Under", "1990", 8.0, "мультфильм, семейный, приключения", "«Спасатели в Австралии» (1990) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m315", 540, "Красавица и Чудовище", "Beauty and the Beast", "1991", 8.0, "мультфильм, семейный, приключения", "«Красавица и Чудовище» — любимый многими мультфильм 1991 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m316", 2361, "Аладдин", "Aladdin", "1992", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Аладдин» (1992) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m317", 2421, "Горбун из Нотр-Дама", "The Hunchback of Notre Dame", "1996", 8.0, "мультфильм, семейный, приключения", "«Горбун из Нотр-Дама» (1996) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m318", 2357, "Геркулес", "Hercules", "1997", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Геркулес» (1997) — мультфильм для всей семьи."),
        make("m319", 2356, "Приключения Флика", "A Bug's Life", "1998", 8.0, "мультфильм, семейный, приключения", "«Приключения Флика» (1998) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m320", 2260, "Тарзан", "Tarzan", "1999", 8.0, "мультфильм, семейный, приключения", "«Тарзан» — любимый многими мультфильм 1999 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m321", 405, "История игрушек 2", "Toy Story 2", "1999", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «История игрушек 2» (1999) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m322", 652, "Динозавр", "Dinosaur", "2000", 8.0, "мультфильм, семейный, приключения", "«Динозавр» (2000) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m323", 658, "Похождения императора", "The Emperor's New Groove", "2000", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Похождения императора» (2000) — мультфильм для всей семьи."),
        make("m324", 597, "Атлантида: Затерянный мир", "Atlantis: The Lost Empire", "2001", 7.5, "мультфильм, семейный, приключения", "«Атлантида: Затерянный мир» (2001) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m325", 864, "Планета сокровищ", "Treasure Planet", "2002", 7.5, "мультфильм, семейный, приключения", "«Планета сокровищ» — любимый многими мультфильм 2002 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m326", 70953, "Цыплёнок Цыпа", "Chicken Little", "2005", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Цыплёнок Цыпа» (2005) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m327", 61249, "Тачки", "Cars", "2006", 7.5, "мультфильм, семейный, приключения", "«Тачки» (2006) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m328", 70955, "Вольт", "Bolt", "2008", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Вольт» (2008) — мультфильм для всей семьи."),
        make("m329", 279728, "Принцесса и лягушка", "The Princess and the Frog", "2009", 7.5, "мультфильм, семейный, приключения", "«Принцесса и лягушка» (2009) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m330", 258328, "История игрушек: Большой побег", "Toy Story 3", "2010", 7.5, "мультфильм, семейный, приключения", "«История игрушек: Большой побег» — любимый многими мультфильм 2010 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m331", 84049, "Рапунцель: Запутанная история", "Tangled", "2010", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Рапунцель: Запутанная история» (2010) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m332", 409013, "Тачки 2", "Cars 2", "2011", 7.5, "мультфильм, семейный, приключения", "«Тачки 2» (2011) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m333", 409118, "Храбрая сердцем", "Brave", "2012", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Храбрая сердцем» (2012) — мультфильм для всей семьи."),
        make("m334", 468904, "Университет монстров", "Monsters University", "2013", 7.5, "мультфильм, семейный, приключения", "«Университет монстров» (2013) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m335", 493208, "Холодное сердце", "Frozen", "2013", 7.5, "мультфильм, семейный, приключения", "«Холодное сердце» — любимый многими мультфильм 2013 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m336", 592300, "Самолёты", "Planes", "2013", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Самолёты» (2013) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m337", 693126, "Город героев", "Big Hero 6", "2014", 7.5, "мультфильм, семейный, приключения", "«Город героев» (2014) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m338", 692957, "В поисках Дори", "Finding Dory", "2016", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «В поисках Дори» (2016) — мультфильм для всей семьи."),
        make("m339", 837530, "Моана", "Moana", "2016", 7.5, "мультфильм, семейный, приключения", "«Моана» (2016) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m340", 839646, "Тачки 3", "Cars 3", "2017", 7.5, "мультфильм, семейный, приключения", "«Тачки 3» — любимый многими мультфильм 2017 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m341", 839650, "Суперсемейка 2", "Incredibles 2", "2018", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Суперсемейка 2» (2018) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m342", 988782, "Ральф против интернета", "Ralph Breaks the Internet", "2018", 7.5, "мультфильм, семейный, приключения", "«Ральф против интернета» (2018) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m343", 846824, "История игрушек 4", "Toy Story 4", "2019", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «История игрушек 4» (2019) — мультфильм для всей семьи."),
        make("m344", 903831, "Холодное сердце 2", "Frozen II", "2019", 7.5, "мультфильм, семейный, приключения", "«Холодное сердце 2» (2019) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m345", 1395801, "Лука", "Luca", "2021", 7.5, "мультфильм, семейный, приключения", "«Лука» — любимый многими мультфильм 2021 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m346", 775278, "Энканто", "Encanto", "2021", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Энканто» (2021) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m347", 1015471, "Райя и последний дракон", "Raya and the Last Dragon", "2021", 7.5, "мультфильм, семейный, приключения", "«Райя и последний дракон» (2021) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m348", 1238292, "Я краснею", "Turning Red", "2022", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Я краснею» (2022) — мультфильм для всей семьи."),
        make("m349", 4324228, "Моана 2", "Moana 2", "2024", 7.5, "мультфильм, семейный, приключения", "«Моана 2» (2024) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m350", 5273, "Шрек 2", "Shrek 2", "2004", 7.5, "мультфильм, семейный, приключения", "«Шрек 2» — любимый многими мультфильм 2004 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m351", 84020, "Шрек Третий", "Shrek the Third", "2007", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Шрек Третий» (2007) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m352", 271806, "Шрек навсегда", "Shrek Forever After", "2010", 7.5, "мультфильм, семейный, приключения", "«Шрек навсегда» (2010) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m353", 102146, "Кот в сапогах", "Puss in Boots", "2011", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Кот в сапогах» (2011) — мультфильм для всей семьи."),
        make("m354", 405608, "Мегамозг", "Megamind", "2010", 7.5, "мультфильм, семейный, приключения", "«Мегамозг» (2010) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m355", 426053, "Ранго", "Rango", "2011", 7.5, "мультфильм, семейный, приключения", "«Ранго» — любимый многими мультфильм 2011 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m356", 581651, "Турбо", "Turbo", "2013", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Турбо» (2013) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m357", 198116, "Семейка Крудс", "The Croods", "2013", 7.5, "мультфильм, семейный, приключения", "«Семейка Крудс» (2013) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m358", 758178, "Семейка Крудс 2: Новоселье", "The Croods: A New Age", "2020", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Семейка Крудс 2: Новоселье» (2020) — мультфильм для всей семьи."),
        make("m359", 842567, "Босс-молокосос", "The Boss Baby", "2017", 7.5, "мультфильм, семейный, приключения", "«Босс-молокосос» (2017) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m360", 689774, "Тролли", "Trolls", "2016", 7.5, "мультфильм, семейный, приключения", "«Тролли» — любимый многими мультфильм 2016 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m361", 1040592, "Тролли. Мировой тур", "Trolls World Tour", "2020", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Тролли. Мировой тур» (2020) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m362", 432724, "Гадкий я", "Despicable Me", "2010", 7.5, "мультфильм, семейный, приключения", "«Гадкий я» (2010) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m363", 550910, "Гадкий я 2", "Despicable Me 2", "2013", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Гадкий я 2» (2013) — мультфильм для всей семьи."),
        make("m364", 820599, "Гадкий я 3", "Despicable Me 3", "2017", 7.5, "мультфильм, семейный, приключения", "«Гадкий я 3» (2017) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m365", 694051, "Миньоны", "Minions", "2015", 7.5, "мультфильм, семейный, приключения", "«Миньоны» — любимый многими мультфильм 2015 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m366", 1009513, "Миньоны: Грювитация", "Minions: The Rise of Gru", "2022", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Миньоны: Грювитация» (2022) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m367", 1073122, "Гадкий я 4", "Despicable Me 4", "2024", 7.5, "мультфильм, семейный, приключения", "«Гадкий я 4» (2024) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m368", 743088, "Тайная жизнь домашних животных", "The Secret Life of Pets", "2016", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Тайная жизнь домашних животных» (2016) — мультфильм для всей семьи."),
        make("m369", 995974, "Тайная жизнь домашних животных 2", "The Secret Life of Pets 2", "2019", 7.5, "мультфильм, семейный, приключения", "«Тайная жизнь домашних животных 2» (2019) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m370", 821008, "Зверопой", "Sing", "2016", 7.5, "мультфильм, семейный, приключения", "«Зверопой» — любимый многими мультфильм 2016 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m371", 1111005, "Братья Супер Марио в кино", "The Super Mario Bros. Movie", "2023", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Братья Супер Марио в кино» (2023) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m372", 522180, "Ледниковый период 4: Континентальный дрейф", "Ice Age: Continental Drift", "2012", 7.5, "мультфильм, семейный, приключения", "«Ледниковый период 4: Континентальный дрейф» (2012) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m373", 818145, "Ледниковый период 5: Столкновение неизбежно", "Ice Age: Collision Course", "2016", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Ледниковый период 5: Столкновение неизбежно» (2016) — мультфильм для всей семьи."),
        make("m374", 465674, "Рио", "Rio", "2011", 7.5, "мультфильм, семейный, приключения", "«Рио» (2011) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m375", 677437, "Рио 2", "Rio 2", "2014", 7.5, "мультфильм, семейный, приключения", "«Рио 2» — любимый многими мультфильм 2014 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m376", 818144, "Фердинанд", "Ferdinand", "2017", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Фердинанд» (2017) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m377", 463868, "Эпик", "Epic", "2013", 7.5, "мультфильм, семейный, приключения", "«Эпик» (2013) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m378", 160908, "Хортон", "Horton Hears a Who!", "2008", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Хортон» (2008) — мультфильм для всей семьи."),
        make("m379", 40666, "Роботы", "Robots", "2005", 7.5, "мультфильм, семейный, приключения", "«Роботы» (2005) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m380", 49166, "Коралина в Стране Кошмаров", "Coraline", "2009", 7.5, "мультфильм, семейный, приключения", "«Коралина в Стране Кошмаров» — любимый многими мультфильм 2009 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m381", 280173, "Монстры против пришельцев", "Monsters vs. Aliens", "2009", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Монстры против пришельцев» (2009) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m382", 1219177, "Человек-паук: Паутина вселенных", "Spider-Man: Across the Spider-Verse", "2023", 7.5, "мультфильм, семейный, приключения", "«Человек-паук: Паутина вселенных» (2023) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m383", 7097, "Балто", "Balto", "1995", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Балто» (1995) — мультфильм для всей семьи."),
        make("m384", 7107, "Земля до начала времён", "The Land Before Time", "1988", 8.0, "мультфильм, семейный, приключения", "«Земля до начала времён» (1988) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m385", 2513, "Анастасия", "Anastasia", "1997", 8.0, "мультфильм, семейный, приключения", "«Анастасия» — любимый многими мультфильм 1997 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m386", 3469, "Принц Египта", "The Prince of Egypt", "1998", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Принц Египта» (1998) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m387", 806, "Дорога на Эльдорадо", "The Road to El Dorado", "2000", 8.0, "мультфильм, семейный, приключения", "«Дорога на Эльдорадо» (2000) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m388", 839, "Спирит: Душа прерий", "Spirit: Stallion of the Cimarron", "2002", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Спирит: Душа прерий» (2002) — мультфильм для всей семьи."),
        make("m389", 46483, "Ну, погоди!", "Ну, погоди!", "1969", 8.0, "мультфильм, семейный, приключения", "«Ну, погоди!» (1969) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m390", 45779, "Винни-Пух", "Винни-Пух", "1969", 8.0, "мультфильм, семейный, приключения", "«Винни-Пух» — любимый многими мультфильм 1969 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m391", 45781, "Винни-Пух идёт в гости", "Винни-Пух идёт в гости", "1971", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Винни-Пух идёт в гости» (1971) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m392", 45780, "Винни-Пух и день забот", "Винни-Пух и день забот", "1972", 8.0, "мультфильм, семейный, приключения", "«Винни-Пух и день забот» (1972) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m393", 251884, "Малыш и Карлсон", "Малыш и Карлсон", "1968", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Малыш и Карлсон» (1968) — мультфильм для всей семьи."),
        make("m394", 44718, "Карлсон вернулся", "Карлсон вернулся", "1970", 8.0, "мультфильм, семейный, приключения", "«Карлсон вернулся» (1970) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m395", 46223, "Бременские музыканты", "Бременские музыканты", "1969", 8.0, "мультфильм, семейный, приключения", "«Бременские музыканты» — любимый многими мультфильм 1969 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m396", 43009, "По следам бременских музыкантов", "По следам бременских музыкантов", "1973", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «По следам бременских музыкантов» (1973) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m397", 45086, "Летучий корабль", "Летучий корабль", "1979", 8.0, "мультфильм, семейный, приключения", "«Летучий корабль» (1979) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m398", 45864, "Вовка в Тридевятом царстве", "Вовка в Тридевятом царстве", "1965", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Вовка в Тридевятом царстве» (1965) — мультфильм для всей семьи."),
        make("m399", 45376, "Золотая антилопа", "Золотая антилопа", "1954", 8.0, "мультфильм, семейный, приключения", "«Золотая антилопа» (1954) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m400", 29818, "Снежная королева", "Снежная королева", "1957", 8.0, "мультфильм, семейный, приключения", "«Снежная королева» — любимый многими мультфильм 1957 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m401", 46788, "Двенадцать месяцев", "Двенадцать месяцев", "1956", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Двенадцать месяцев» (1956) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m402", 278377, "Аленький цветочек", "Аленький цветочек", "1952", 8.0, "мультфильм, семейный, приключения", "«Аленький цветочек» (1952) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m403", 44111, "Дед Мороз и серый волк", "Дед Мороз и серый волк", "1978", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Дед Мороз и серый волк» (1978) — мультфильм для всей семьи."),
        make("m404", 438262, "Умка", "Умка", "1969", 8.0, "мультфильм, семейный, приключения", "«Умка» (1969) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m405", 42326, "Трое из Простоквашино", "Трое из Простоквашино", "1978", 8.0, "мультфильм, семейный, приключения", "«Трое из Простоквашино» — любимый многими мультфильм 1978 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m406", 256551, "Каникулы в Простоквашино", "Каникулы в Простоквашино", "1980", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Каникулы в Простоквашино» (1980) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m407", 256566, "Зима в Простоквашино", "Зима в Простоквашино", "1984", 8.0, "мультфильм, семейный, приключения", "«Зима в Простоквашино» (1984) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m408", 44985, "Крокодил Гена", "Крокодил Гена", "1969", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Крокодил Гена» (1969) — мультфильм для всей семьи."),
        make("m409", 395343, "Крошка Енот", "Крошка Енот", "1974", 8.0, "мультфильм, семейный, приключения", "«Крошка Енот» (1974) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m410", 391129, "Мама для мамонтёнка", "Мама для мамонтёнка", "1981", 8.0, "мультфильм, семейный, приключения", "«Мама для мамонтёнка» — любимый многими мультфильм 1981 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m411", 428813, "По дороге с облаками", "По дороге с облаками", "1984", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «По дороге с облаками» (1984) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m412", 42172, "Тайна третьей планеты", "Тайна третьей планеты", "1981", 8.0, "мультфильм, семейный, приключения", "«Тайна третьей планеты» (1981) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m413", 573759, "Остров сокровищ", "Остров сокровищ", "1988", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Остров сокровищ» (1988) — мультфильм для всей семьи."),
        make("m414", 417755, "Следствие ведут Колобки", "Следствие ведут Колобки", "1987", 8.0, "мультфильм, семейный, приключения", "«Следствие ведут Колобки» (1987) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m415", 42866, "Падал прошлогодний снег", "Падал прошлогодний снег", "1983", 8.0, "мультфильм, семейный, приключения", "«Падал прошлогодний снег» — любимый многими мультфильм 1983 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m416", 42991, "Пластилиновая ворона", "Пластилиновая ворона", "1981", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Пластилиновая ворона» (1981) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m417", 42461, "Ёжик в тумане", "Ёжик в тумане", "1975", 8.0, "мультфильм, семейный, приключения", "«Ёжик в тумане» (1975) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m418", 43816, "Сказка сказок", "Сказка сказок", "1979", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Сказка сказок» (1979) — мультфильм для всей семьи."),
        make("m419", 260352, "Царевна-лягушка", "Царевна-лягушка", "1954", 8.0, "мультфильм, семейный, приключения", "«Царевна-лягушка» (1954) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m420", 44916, "Конёк-Горбунок", "Конёк-Горбунок", "1947", 8.0, "мультфильм, семейный, приключения", "«Конёк-Горбунок» — любимый многими мультфильм 1947 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m421", 43814, "Сказка о царе Салтане", "Сказка о царе Салтане", "1984", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Сказка о царе Салтане» (1984) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m422", 438329, "Сказка о рыбаке и рыбке", "Сказка о рыбаке и рыбке", "1950", 8.0, "мультфильм, семейный, приключения", "«Сказка о рыбаке и рыбке» (1950) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m423", 260006, "Сказка о мёртвой царевне и о семи богатырях", "Сказка о мёртвой царевне", "1951", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Сказка о мёртвой царевне и о семи богатырях» (1951) — мультфильм для всей семьи."),
        make("m424", 43888, "Снегурочка", "Снегурочка", "1952", 8.0, "мультфильм, семейный, приключения", "«Снегурочка» (1952) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m425", 44380, "Дюймовочка", "Дюймовочка", "1964", 8.0, "мультфильм, семейный, приключения", "«Дюймовочка» — любимый многими мультфильм 1964 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m426", 42094, "Рикки-Тикки-Тави", "Рикки-Тикки-Тави", "1965", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Рикки-Тикки-Тави» (1965) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m427", 45665, "Варвара-краса, длинная коса", "Варвара-краса, длинная коса", "1969", 8.0, "мультфильм, семейный, приключения", "«Варвара-краса, длинная коса» (1969) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m428", 260347, "Чиполлино", "Чиполлино", "1961", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Чиполлино» (1961) — мультфильм для всей семьи."),
        make("m429", 44245, "Доктор Айболит", "Доктор Айболит", "1985", 8.0, "мультфильм, семейный, приключения", "«Доктор Айболит» (1985) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m430", 45834, "Волшебное кольцо", "Волшебное кольцо", "1979", 8.0, "мультфильм, семейный, приключения", "«Волшебное кольцо» — любимый многими мультфильм 1979 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m431", 391177, "Бобик в гостях у Барбоса", "Бобик в гостях у Барбоса", "1977", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Бобик в гостях у Барбоса» (1977) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m432", 440086, "Сказка о попе и о работнике его Балде", "Сказка о попе и о работнике его Балде", "1973", 8.0, "мультфильм, семейный, приключения", "«Сказка о попе и о работнике его Балде» (1973) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m433", 440001, "Серебряное копытце", "Серебряное копытце", "1977", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Серебряное копытце» (1977) — мультфильм для всей семьи."),
        make("m434", 46614, "Мешок яблок", "Мешок яблок", "1974", 8.0, "мультфильм, семейный, приключения", "«Мешок яблок» (1974) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m435", 257964, "Как Львёнок и Черепаха пели песню", "Как Львёнок и Черепаха пели песню", "1974", 8.0, "мультфильм, семейный, приключения", "«Как Львёнок и Черепаха пели песню» — любимый многими мультфильм 1974 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m436", 258034, "Серая Шейка", "Серая Шейка", "1948", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Серая Шейка» (1948) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m437", 260116, "Мойдодыр", "Мойдодыр", "1954", 8.0, "мультфильм, семейный, приключения", "«Мойдодыр» (1954) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m438", 43815, "Сказка о золотом петушке", "Сказка о золотом петушке", "1967", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Сказка о золотом петушке» (1967) — мультфильм для всей семьи."),
        make("m439", 464832, "Василиса Прекрасная", "Василиса Прекрасная", "1977", 8.0, "мультфильм, семейный, приключения", "«Василиса Прекрасная» (1977) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m440", 260080, "Молодильные яблоки", "Молодильные яблоки", "1974", 8.0, "мультфильм, семейный, приключения", "«Молодильные яблоки» — любимый многими мультфильм 1974 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m441", 79764, "Кот в сапогах", "Кот в сапогах", "1968", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Кот в сапогах» (1968) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m442", 81041, "Алёша Попович и Тугарин Змей", "Алёша Попович и Тугарин Змей", "2004", 7.5, "мультфильм, семейный, приключения", "«Алёша Попович и Тугарин Змей» (2004) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m443", 147818, "Добрыня Никитич и Змей Горыныч", "Добрыня Никитич и Змей Горыныч", "2006", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Добрыня Никитич и Змей Горыныч» (2006) — мультфильм для всей семьи."),
        make("m444", 252022, "Илья Муромец и Соловей-Разбойник", "Илья Муромец и Соловей-Разбойник", "2007", 7.5, "мультфильм, семейный, приключения", "«Илья Муромец и Соловей-Разбойник» (2007) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m445", 432650, "Три богатыря и Шамаханская царица", "Три богатыря и Шамаханская царица", "2010", 7.5, "мультфильм, семейный, приключения", "«Три богатыря и Шамаханская царица» — любимый многими мультфильм 2010 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m446", 592210, "Три богатыря на дальних берегах", "Три богатыря на дальних берегах", "2012", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Три богатыря на дальних берегах» (2012) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m447", 893507, "Три богатыря и Морской царь", "Три богатыря и Морской царь", "2017", 7.5, "мультфильм, семейный, приключения", "«Три богатыря и Морской царь» (2017) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m448", 1038154, "Три богатыря и принцесса Египта", "Три богатыря и принцесса Египта", "2018", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Три богатыря и принцесса Египта» (2018) — мультфильм для всей семьи."),
        make("m449", 4419497, "Три богатыря и Конь на троне", "Три богатыря и Конь на троне", "2022", 7.5, "мультфильм, семейный, приключения", "«Три богатыря и Конь на троне» (2022) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m450", 406175, "Иван Царевич и Серый Волк", "Иван Царевич и Серый Волк", "2011", 7.5, "мультфильм, семейный, приключения", "«Иван Царевич и Серый Волк» — любимый многими мультфильм 2011 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m451", 707217, "Иван Царевич и Серый Волк 2", "Иван Царевич и Серый Волк 2", "2013", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Иван Царевич и Серый Волк 2» (2013) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m452", 705346, "Иван Царевич и Серый Волк 3", "Иван Царевич и Серый Волк 3", "2015", 7.5, "мультфильм, семейный, приключения", "«Иван Царевич и Серый Волк 3» (2015) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m453", 1235963, "Иван Царевич и Серый Волк 4", "Иван Царевич и Серый Волк 4", "2019", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Иван Царевич и Серый Волк 4» (2019) — мультфильм для всей семьи."),
        make("m454", 5101781, "Иван Царевич и Серый Волк 5", "Иван Царевич и Серый Волк 5", "2022", 7.5, "мультфильм, семейный, приключения", "«Иван Царевич и Серый Волк 5» (2022) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m455", 1045583, "Конёк-Горбунок", "Конёк-Горбунок", "2021", 7.5, "мультфильм, семейный, приключения", "«Конёк-Горбунок» — любимый многими мультфильм 2021 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m456", 570117, "Смешарики. Начало", "Смешарики. Начало", "2011", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Смешарики. Начало» (2011) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m457", 840161, "Смешарики. Легенда о золотом драконе", "Смешарики. Легенда о золотом драконе", "2016", 7.5, "мультфильм, семейный, приключения", "«Смешарики. Легенда о золотом драконе» (2016) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m458", 905038, "Фиксики: Большой секрет", "Фиксики: Большой секрет", "2017", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Фиксики: Большой секрет» (2017) — мультфильм для всей семьи."),
        make("m459", 573621, "Снежная королева", "Снежная королева", "2012", 7.5, "мультфильм, семейный, приключения", "«Снежная королева» (2012) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m460", 718559, "Снежная королева 2: Перезаморозка", "Снежная королева 2", "2014", 7.5, "мультфильм, семейный, приключения", "«Снежная королева 2: Перезаморозка» — любимый многими мультфильм 2014 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m461", 905034, "Снежная королева 3: Огонь и лёд", "Снежная королева 3", "2016", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Снежная королева 3: Огонь и лёд» (2016) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m462", 839111, "Урфин Джюс и его деревянные солдаты", "Урфин Джюс и его деревянные солдаты", "2017", 7.5, "мультфильм, семейный, приключения", "«Урфин Джюс и его деревянные солдаты» (2017) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m463", 395691, "Белка и Стрелка. Звёздные собаки", "Белка и Стрелка. Звёздные собаки", "2010", 7.5, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Белка и Стрелка. Звёздные собаки» (2010) — мультфильм для всей семьи."),
        make("m464", 704920, "Богатырша", "Богатырша", "2015", 7.5, "мультфильм, семейный, приключения", "«Богатырша» (2015) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m465", 579689, "Реальная белка", "Реальная белка", "2014", 7.5, "мультфильм, семейный, приключения", "«Реальная белка» — любимый многими мультфильм 2014 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m466", 4312553, "Ганзель, Гретель и Агентство Магии", "Ганзель, Гретель и Агентство Магии", "2021", 7.5, "мультфильм, семейный, приключения", "Классика анимации: «Ганзель, Гретель и Агентство Магии» (2021) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m467", 1129833, "Астерикс и тайное зелье", "Астерикс и тайное зелье", "2018", 7.5, "мультфильм, семейный, приключения", "«Астерикс и тайное зелье» (2018) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m468", 8223, "Приключения Винни", "The Many Adventures of Winnie the Pooh", "1977", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Приключения Винни» (1977) — мультфильм для всей семьи."),
        make("m469", 14000, "Маугли", "Маугли", "1973", 8.0, "мультфильм, семейный, приключения", "«Маугли» (1973) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m470", 43254, "Приключения капитана Врунгеля", "Приключения капитана Врунгеля", "1976", 8.0, "мультфильм, семейный, приключения", "«Приключения капитана Врунгеля» — любимый многими мультфильм 1976 года, который с удовольствием смотрят и дети, и взрослые."),
        make("m471", 46435, "Незнайка в Солнечном городе", "Незнайка в Солнечном городе", "1976", 8.0, "мультфильм, семейный, приключения", "Классика анимации: «Незнайка в Солнечном городе» (1976) — добрая история с яркими героями и запоминающимися приключениями."),
        make("m472", 325788, "Кот Леопольд", "Кот Леопольд", "1975", 8.0, "мультфильм, семейный, приключения", "«Кот Леопольд» (1975) — рисованный мультфильм, полный юмора, волшебства и настоящих чудес."),
        make("m473", 427909, "Самый маленький гном", "Самый маленький гном", "1977", 8.0, "мультфильм, семейный, приключения", "Приключения, дружба и немного волшебства: «Самый маленький гном» (1977) — мультфильм для всей семьи."),
        make("m474", 738950, "Волки и овцы: Бе-е-е-зумное превращение", "Волки и овцы: Бе-е-е-зумное превращение", "2016", 7.5, "мультфильм, семейный, приключения", "«Волки и овцы: Бе-е-е-зумное превращение» (2016) — один из самых известных мультфильмов коллекции: яркая анимация и любимые персонажи."),
        make("m537", 775273, "Душа", "Soul", "2020", 8.4, "мультфильм, фэнтези, комедия, приключения, семейный, музыка", "Уже немолодой школьный учитель музыки Джо Гарднер всю жизнь мечтал выступать на сцене в составе джазового ансамбля. Однажды он успешно проходит прослушивание у легендарной саксофонистки и, возвращаясь домой вне себя от счастья, падает в люк и умирает...."),
        make("m538", 581962, "Приключения пингвиненка Лоло. Фильм второй", "Приключения пингвиненка Лоло. Фильм второй", "1987", 8.2, "мультфильм, детский, приключения, короткометражка", "Герои фильма узнают о своих природных врагах и переживают ряд опасных приключений при встрече с чайками-поморниками и морским леопардом."),
        make("m539", 581963, "Приключения пингвиненка Лоло. Фильм третий", "Приключения пингвиненка Лоло. Фильм третий", "1987", 8.2, "мультфильм, детский, короткометражка, приключения", "Лоло и Пепе попадают на браконьерское судно, где томится в клетке еще один пингвиненок по имени Мак."),
        make("m540", 186762, "Приключения пингвиненка Лоло. Фильм первый", "Приключения пингвиненка Лоло. Фильм первый", "1986", 8.2, "мультфильм, детский, короткометражка, приключения", "О занимательных приключениях пингвиненка Лоло, о природе и животном мире Антарктиды."),
        make("m541", 4502606, "Поток", "Straume", "2024", 8.1, "мультфильм, приключения, фантастика, семейный", "Происходит глобальное наводнение, и черный кот вынужден спасаться в лодке вместе с другими животными."),
        make("m542", 5277, "Мулан", "Mulan", "1998", 8.1, "мультфильм, фэнтези, комедия, приключения, семейный, военный", "На Китай напало воинственное племя гуннов. Переодевшись в мужскую одежду, девушка Мулан присоединяется к воинам и в компании маленького дракона Мушу отправляется в поход к подножию заснеженных гор."),
        make("m543", 466581, "Хранители снов", "Rise of the Guardians", "2012", 8.0, "мультфильм, фантастика, фэнтези, боевик, драма, комедия, приключения, семейный", "Когда злой дух Кромешник посягает на самое дорогое – детские мечты, Северянин, Ледяной Джек, Кролик, Зубная Фея и Песочный Человек впервые объединяются, чтобы создать команду Хранителей снов..."),
        make("m544", 8057, "Братец медвежонок", "Brother Bear", "2003", 7.9, "мультфильм, мюзикл, фэнтези, драма, комедия, приключения, семейный", "Давным-давно, в те времена, когда по Земле ходили мамонты, а вечные льды достигали южных морей, жил охотник по имени Кенаи. Он был храбр и ловок, но однажды прогневил Великих Духов, убив медведицу - священного для него зверя, чей тотем он носил на шее...."),
        make("m545", 740, "Лило и Стич", "Lilo & Stitch", "2002", 7.9, "мультфильм, фантастика, фэнтези, драма, комедия, приключения, семейный", "Лило — это маленькая девочка, живущая на Гавайах. Она сирота и живет вместе со своей старшей сестрой Нани. Лило любит всех животных, но больше всего она подружилась с собачкой по имени Стич, которая на самом деле совсем не собачка, а замаскированный..."),
        make("m546", 5213, "Покахонтас", "Pocahontas", "1995", 7.8, "мультфильм, мюзикл, драма, мелодрама, приключения, семейный", "Из Европы отправляется в Новый Свет корабль с нашим героем Джоном Смитом. Экипаж, как объясняет капитан, плывет навстречу приключениям, успеху, богатству. Но сам капитан намерен найти там нечто вполне определенное - золото. А живут в Америке индейцы, и..."),
        make("m547", 1229682, "Трансформеры: Начало", "Transformers One", "2024", 7.7, "мультфильм, фантастика, боевик, приключения, семейный", "Задолго до того как стать врагами, Оптимус Прайм и Мегатрон были союзниками, связанными братской верностью. Но их пути разошлись, и судьба Кибертрона решилась на руинах их дружбы."),
        make("m548", 280174, "Монстры на каникулах", "Hotel Transylvania", "2012", 7.7, "мультфильм, фэнтези, комедия, семейный", "Граф Дракула для себя и своей любимой дочки построил хорошо укрытый от посторонних глаз отель, куда монстры со всего света приезжают отдохнуть от семейных забот, повседневной суеты и, конечно… людей. Но вездесущие американские туристы проникают и сюда."),
        make("m549", 229854, "Бемби 2", "Bambi II", "2006", 7.7, "мультфильм, фэнтези, драма, мелодрама, семейный", "После смерти матери Бемби воссоединяется с отцом — Великим Князем леса, который берётся за воспитание юного оленя и обучает его разным лесным премудростям. Но внезапно гордый родитель обнаруживает, что он тоже может кое-чему научиться у энергичного сына."),
        make("m550", 4889667, "Элементарно", "Elemental", "2023", 7.6, "мультфильм, фэнтези, мелодрама, комедия, приключения, семейный", "В Элемент-Сити обитатели огня, воды, земли и воздуха живут вместе. У сильной и вспыльчивой Эмбер завязывается дружба с расслабленным, плывущим по течению Уэйдом — дружба, которая бросит вызов её представлениям о мире вокруг."),
        make("m551", 8226, "Фантазия 2000", "Fantasia 2000", "1999", 7.6, "мультфильм, фэнтези, семейный, музыка", "Спустя почти 60 лет аниматоры корпорации «Дисней» вынесли на суд зрителей продолжение гениального фильма, создав рисованные этюды на музыку Бетховена, Респиги, Гершвина, Шостаковича, Сен-Санса, Элгара и Стравинского. Также в «Фантазию 2000» вошел..."),
        make("m552", 1008408, "Камуфляж и шпионаж", "Spies in Disguise", "2019", 7.5, "мультфильм, фантастика, боевик, триллер, драма, комедия, приключения, семейный", "Супершпион Лэнс Стерлинг и молодой ученый Уолтер Беккет - полные противоположности. Жизнерадостный Лэнс с удовольствием каждый день спасает города и страны. Хмурый Уолтер хочет отгородиться от всех в мире собственных изобретений и гаджетов. Но когда..."),
        make("m553", 406186, "Приключения Тинтина: Тайна единорога", "The Adventures of Tintin", "2011", 7.4, "мультфильм, боевик, детектив, приключения, семейный", "Главный герой — молодой газетный репортёр Тинтин. Благодаря своей профессии он путешествует по всему миру и становится участником увлекательных приключений."),
        make("m554", 195332, "Симпсоны в кино", "The Simpsons Movie", "2007", 7.4, "мультфильм, комедия, приключения", "После того, как Гомер сбросил отходы в водохранилище, Спрингфилд объявили карантинной зоной и накрыли гигантским стеклянным колпаком. Местные жители ополчились на Симпсонов за то, что их отрезали от остального мира."),
        make("m555", 103370, "Князь Владимир", "Князь Владимир", "2006", 7.4, "мультфильм, фэнтези, боевик, драма, триллер, история", "Невиданная и загадочная древняя Русь, утопающая в красках первозданной природы и старинных праздников. Деревянные города и необъятные просторы, жестокие сражения и щедрые пиры, шумные ярмарки и грандиозные охоты. На фоне всех этих исторических событий и..."),
        make("m556", 688384, "Дом", "Home", "2015", 7.3, "мультфильм, фантастика, комедия, приключения, семейный", "Захватив Землю, раса пришельцев Був тут же начинает заниматься её благоустройством и реорганизацией. «Не стоит благодарности!» - заявляют они землянам, собранным на время в отдельных резервациях. Находчивая и рисковая девочка по имени Дар, чудом сбежавшая..."),
        make("m557", 4878248, "Миграция", "Migration", "2023", 7.2, "мультфильм, приключения, комедия, фэнтези", "Семейство крякв находится в затруднительном положении: пока отец Мак Маллард доволен тем, что его родные всегда будут в безопасности, живя в пруду в Новой Англии, мама Пэм стремится встряхнуть их и показать своим детям — сыну-подростку Даксу и маленькой..."),
        make("m558", 1005878, "Король Лев", "The Lion King", "2019", 7.2, "мультфильм, мюзикл, фэнтези, драма, приключения, семейный", "История об отважном львенке по имени Симба."),
        make("m559", 716891, "Монстры на каникулах 2", "Hotel Transylvania 2", "2015", 7.2, "мультфильм, фэнтези, комедия, семейный", "Граф Дракула выдает свою очаровательную дочь замуж за парня из мира людей, и у молодой «смешанной» пары рождается сын. Станет ли этот ребенок человеком или вампиром?"),
        make("m560", 843480, "Лего Фильм: Бэтмен", "The Lego Batman Movie", "2017", 7.1, "мультфильм, фантастика, фэнтези, боевик, комедия, приключения, семейный", "Готэму вновь грозит опасность. И на его стражу становится единственный герой, которого заслуживает этот город — Бэтмен, альтер-эго миллиардера Брюса Уэйна, живущего в своем огромном родовом поместье вместе с дворецким Альфредом. Но в этот раз супергерой..."),
        make("m561", 229318, "Леди и бродяга 2: Приключения Шалуна", "Lady and the Tramp II: Scamp's Adventure", "2001", 7.0, "мультфильм, мюзикл, мелодрама, комедия, приключения, семейный", "Продолжение классического диснеевского мультфильма о трогательных отношениях породистой Леди и бездомного пса Бродяги. Они уже родители целой своры щенков — трёх элегантных девочек и одного буйного мальчика по имени Шалун. В поисках риска и «реальной»..."),
        make("m562", 635, "Побег из курятника", "Chicken Run", "2000", 7.0, "мультфильм, драма, комедия, приключения, семейный", "Курочкам на ферме миссис Туиди приходится нелегко. Для каждой из этих несчастных птиц любое, даже самое погожее утро, может стать последним: в мгновение ока они могут угодить в суп или стать начинкой для пирожка. Безропотные домашние птички живут в..."),
        make("m563", 707956, "Аномализа", "Anomalisa", "2015", 6.9, "мультфильм, драма, мелодрама, комедия", "Майкл Стоун, автор книг по обслуживанию клиентов, страдает от неспособности контактировать с людьми. Однажды, в ходе очередной рабочей поездки, он встречает незнакомку, которая меняет его мировосприятие."),
        make("m564", 4893253, "Элио", "Elio", "2025", 6.8, "мультфильм, фантастика, комедия, приключения, семейный", "11-летний Элио, неудачник с богатой фантазией, случайно телепортируется в Коммуниверс — межпланетную организацию, объединяющую представителей далеких галактик. Ошибочно назначенный послом Земли и совершенно не готовый к такому давлению, Элио должен..."),
        make("m565", 6036, "Лесная братва", "Over the Hedge", "2006", 6.8, "мультфильм, комедия, приключения, семейный", "Медведь Винсент, угрожая съесть енота Эрджея, даёт ему всего неделю на то, чтобы вернуть уничтоженные им съестные припасы. Во время поиска еды Эрджей находит коттеджный посёлок и уговаривает других животных отправиться с ним к людям. Но первая же вылазка..."),
        make("m566", 464091, "Пираты! Банда неудачников", "The Pirates! In an Adventure with Scientists!", "2012", 6.7, "мультфильм, фэнтези, боевик, комедия, приключения, семейный, история", "Экранизация первой книги из серии романов писателя Гидеона Дефо, рассказывающих о банде незадачливых пиратов. В первой части пираты прибывают в Лондон по приглашению молодого Чарльза Дарвина, пообещавшего капитану приз за демонстрацию научному обществу..."),
        make("m567", 713465, "Снупи и мелочь пузатая в кино", "The Peanuts Movie", "2015", 6.6, "мультфильм, драма, комедия, приключения, семейный", "Чарли Браун, Снупи, Люси, Линус и другие полюбившиеся персонажи комиксов «Мелочь пузатая» впервые появятся на большом экране в полнометражном анимационном фильме, снятом с использованием последних достижений 3D-анимации. Снупи – самый симпатичный пес в..."),
        make("m568", 4740371, "Тролли 3", "Trolls Band Together", "2023", 6.5, "мультфильм, мюзикл, фэнтези, комедия, приключения, семейный", "Розочка узнает, что её возлюбленный Цветан когда-то был частью её любимого бойз-бэнда «Братаны» вместе со своими четырьмя братьями. Группа распалась, когда Цветан был ещё младенцем, и с тех пор он не видел своих братьев, но когда одного из них похищают..."),
        make("m628", 1395369, "Леди Баг и Супер-Кот: Пробуждение силы", "Ladybug & Cat Noir: Awakening", "2023", 7.6, "мультфильм, семейный, детский, фэнтези, мелодрама, комедия, приключения", "В обыкновенной французской школе учатся девочка Маринетт и мальчик Адриан, в которого она влюблена. Казалось бы, классическая история первой любви, но эти ребята совсем не те, за кого себя выдают. Когда городу угрожает опасность, Маринетт превращается в..."),
        make("m629", 979996, "Табу Тегерана", "Teheran Tabu", "2017", 7.1, "мультфильм, драма", "В отчаянных поисках свободы и счастья четверо молодых людей из Тегерана вынуждены нарушать табу исламского общества."),
        make("m630", 572477, "Хитрый койот", "Coyote vs. Acme", "2026", 7.0, "мультфильм, фэнтези, комедия, приключения, семейный", "Легендарный Хитрый Койот оказывается среди людей. Устав быть вечной жертвой неудачных изобретений корпорации «АКМЕ», он нанимает адвоката и подает на компанию в суд. Теперь вместо погони за Дорожным Бегуном его ждет судебная битва с безжалостным..."),
        make("m631", 6612, "Помогите! Я рыба", "Hjælp! Jeg er en fisk", "2000", 6.9, "мультфильм, мюзикл, фантастика, фэнтези, драма, комедия, приключения, семейный", "В мистической лаборатории профессора МакКриллса маленькая Стелла случайно выпивает эликсир, превращающий ее в морскую звезду. Фли и Чак принимают решение самим стать рыбами и искать ее в океане. Возникает одна проблема - у них есть только 48 часов, чтобы..."),
        make("m632", 470036, "Лоракс", "The Lorax", "2012", 6.7, "мультфильм, мюзикл, фэнтези, драма, комедия, приключения, семейный", "Недалекое будущее. Стоит нажать на кнопку – и мир изменится по твоему желанию: прямо под окном вырастут горы, во дворе зашумит океан. Единственная неприятность – все вокруг сделано из пластика. Но для влюбленного нет преград. Одно желание прекрасной..."),
        make("m633", 53323, "Привет, я – медведь Йоги", "Hey There, It's Yogi Bear", "1964", 6.1, "мультфильм, мюзикл, мелодрама, комедия, приключения, семейный", "Пришла весна, и в сердце медведицы Синди расцвела любовь. Но Йоги увлекся игрой в Робин Гуда ('кради у богатых, отдавай медведю'), и Рэнди Смит отправляет его в зоопарк Сан-Диего. Точнее, думает, что отправляет. Синди едет искать Йоги в Калифорнию и..."),
        make("m634", 671860, "Шерлок Гномс", "Sherlock Gnomes", "2018", 5.8, "мультфильм, мюзикл, фэнтези, драма, мелодрама, комедия, детектив, приключения, семейный", "Гномео и Джульетту ждет новое захватывающее приключение – теперь в огромном Лондоне. Когда герои с семьями и друзьями переезжают в город, их главная забота – подготовить свой новый сад к весне. Но вскоре они узнают тревожную новость: по всему Лондону...")

    ]

    private static let newYearMovies: [MediaSearchResult] = [
        make("m569", 485775, "В поисках Санта Лапуса", "The Search for Santa Paws", "2010", 6.8, "мюзикл, фэнтези, драма, приключения, семейный", "Санта Клаус получает очень необычный подарок – белого игрушечного щенка, которого Большая Рождественская Сосулька оживляет и превращает в настоящую собаку. Щенка назвали Санта Лапусом и теперь ему предстоит важная миссия – найти Санта Клауса, потерявшегося..."),
        make("m570", 694391, "Санта Лапус 2: Санта лапушки", "Santa Paws 2: The Santa Pups", "2012", 6.2, "приключения, семейный", "Когда госпожа Клаус едет в Пайнвилль, игривые щенки прячутся в ее санях. Они начинают исполнять радостные желания мальчиков и девочек Пайнвилля, но что-то идет ужасно неправильно - Рождественский дух начинает исчезать. Теперь вместе с госпожой Клаус они..."),
        make("m571", 432619, "Санта-щенки", "Santa Buddies", "2009", 6.5, "семейный, комедия, фэнтези", "Щенки Бадди отправляются на Северный полюс, чтобы спасти дух Рождества и помочь Санта-Клаусу."),
        make("m572", 957887, "Клаус", "Klaus", "2019", 8.7, "мультфильм, семейный, комедия, приключения", "Владелец почтовой империи, чтобы научить ленивого отпрыска по имени Джеспер уму-разуму, отправляет его на крайний север в город Смиренсбург. Тот должен организовать там почтовое отделение и за год обработать не менее 6000 писем. Прибыв на место, парень..."),
        make("m573", 348, "Эта замечательная жизнь", "It's a Wonderful Life", "1947", 8.4, "фэнтези, драма, мелодрама, семейный", "Джордж Бейли, житель небольшого провинциального городка, всегда хотел повидать мир, но обстоятельства не давали ему покинуть родные места. Он жертвовал собой ради других, копил каждый цент, чтобы содержать семью, брал взаймы и защищал городок от злого..."),
        make("m574", 40955, "Приходи на меня посмотреть", "Приходи на меня посмотреть", "2000", 8.2, "мелодрама, комедия", "Софья Ивановна давно не встаёт со своего кресла. А её дочь Татьяна, похоже, смирилась с положением старой девы. Вся её жизнь — это заботы о больной матери. В один из предновогодних вечеров Софья Ивановна почувствовала, что скоро умрёт, но неожиданно в..."),
        make("m575", 8222, "Кошмар перед Рождеством", "The Nightmare Before Christmas", "1993", 8.1, "мультфильм, мюзикл, фэнтези, семейный", "В царстве Хэллоуин, царстве страхов и кошмаров, живут мертвецы, уродцы, чудовища во главе с царем ужасов Джеком Скеллингтоном. Под рождество Джек случайно попадает в город Рождества, где узнает, что где-то есть радость, добро и веселье. Ему страшно..."),
        make("m576", 46701, "Морозко", "Морозко", "1964", 8.1, "фэнтези, мелодрама, детский, комедия, семейный", "Жила-была хорошая добрая девушка Настенька. Злая мачеха заставляла ее работать, не давая продыху. Однажды она решила избавиться от падчерицы и отправила ту замерзать в зимний лес. В этих же краях жил паренек Иван. Он полюбил Настеньку, да вот только был он..."),
        make("m577", 79446, "Три орешка для Золушки", "Tri orísky pro Popelku", "1973", 8.1, "фэнтези, драма, мелодрама, приключения, семейный", "Мачеха Золушки всеми силами хочет выдать свою глупую и злую родную дочь замуж за принца. Но тому совсем не хочется жениться, он ссорится с отцом и собирается покинуть дворец, но... в последний момент он влюбляется в очаровательную незнакомку в маске,..."),
        make("m578", 5928, "Один дома 2: Затерянный в Нью-Йорке", "Home Alone 2: Lost in New York", "1992", 8.0, "комедия, семейный, приключения", "Самый маленький герой Америки устраивает большой переполох в Нью-Йорке! Кевин МакКалистер вернулся! Но теперь он один не дома, а в Нью-Йорке и у него достаточно денег и кредитных карточек, чтобы превратить Большое Яблоко в собственную площадку для игр. Но,..."),
        make("m579", 6144, "Реальная любовь", "Love Actually", "2003", 8.0, "мелодрама, комедия, драма", "Любовь поистине правит всеми вокруг — от премьер-министра, влюбившегося в сотрудницу своего аппарата, до писателя, сбежавшего на юг Франции, чтобы склеить свое разбитое сердце."),
        make("m580", 664, "Семьянин", "The Family Man", "2000", 8.0, "фэнтези, драма, мелодрама, комедия", "Судьба в облике чернокожего Санты ставит перед Джеком непростой выбор. Он может быть президентом инвестиционной компании, жить в роскошной квартире, раскатывать на последней модели «Феррари» и при этом оставаться холостяком. А может стать семьянином, но..."),
        make("m581", 104927, "Отпуск по обмену", "The Holiday", "2006", 7.9, "мелодрама, комедия", "Айрис Симпкинс, автор популярной свадебной колонки в лондонской «Daily Telegraph», живет в очаровательном коттедже в английской провинции. Она влюблена в мужчину, который любит другую. Далеко от нее в Южной Калифорнии живет Аманда Вудс, владелица..."),
        make("m582", 391755, "Рождественская история", "A Christmas Carol", "2009", 7.8, "мультфильм, фэнтези, драма, комедия, приключения, семейный", "Это викторианская поучительная история о старом и ожесточившемся скупердяе Эбенезере Скрудже, который в течение одной ночи переживает испытание глубокого очищения. Мистер Скрудж — финансист/денежный меняла, который посвятил всю свою жизнь накоплению..."),
        make("m583", 1317, "Чудо на 34-й улице", "Miracle on 34th Street", "1947", 7.8, "фэнтези, драма, комедия, семейный", "Во время парада, устроенного крупным магазином в канун Рождества, актер, который был должен играть Санта Клауса, обнаружен встельку пьяным. Режиссер парада, Дорис Уокер, уговаривает прохожего старика Криса Крингла занять место Санты. После успеха парада..."),
        make("m584", 821, "Интуиция", "Serendipity", "2001", 7.7, "мелодрама, комедия", "В канун Рождества в одном из нью-йоркских магазинов американец Джонатан встречает англичанку Сару. Они проводят вместе всего несколько часов, гуляя по заснеженному городу. Саре нужно улетать на родину, и она предлагает проверить судьбу: Джонатан пишет свой..."),
        make("m585", 738499, "Гринч", "The Grinch", "2018", 7.6, "мультфильм, фэнтези, комедия, семейный", "Любой бы на месте Гринча позеленел и взбесился. Как порядочный интроверт он живёт в тёмной пещере на самой вершине горы подальше ото всех, но эти «все» готовят грандиознейшее празднование нового года. Они шумят, всё украшают и дико бесят. Кто бы отказал..."),
        make("m586", 1828, "Плохой Санта", "Bad Santa", "2003", 7.4, "драма, комедия, криминал", "Вилли — необычный Санта-Клаус. Раз в год на Рождество он вместе со своим напарником грабит очередной универмаг. К тому же в прошлом он отсидел в тюрьме, был не единожды женат, а ныне Вилли — злостный бабник и пропойца. Он по-настоящему плохой, невыносимый..."),
        make("m587", 6851, "Чудо на 34-й улице", "Miracle on 34th Street", "1994", 7.4, "фэнтези, драма, семейный", "Маленькие дети искренне верят в чудеса и всегда с замиранием сердца ждут самого волшебного праздника в году. А шестилетняя Сюзан, у которой нет папы, не верит, что Санта Клаус - настоящий волшебник. Мама давным-давно открыла девочке его «секрет». И хотя..."),
        make("m588", 464090, "Секретная служба Санта-Клауса", "Arthur Christmas", "2011", 7.3, "мультфильм, комедия, семейный, приключения, фэнтези", "Фильм приоткрывает завесу тайны над тем, каким образом Санта-Клаусу удается развезти подарки всем детям на Земле всего за одну ночь."),
        make("m589", 3755, "Полярный экспресс", "The Polar Express", "2004", 7.2, "мультфильм, мюзикл, фэнтези, комедия, приключения, семейный", "Неожиданно в канун Рождества мальчик, не веривший в существование Санта-Клауса, получает возможность отправиться к нему в гости на Северный полюс. Во время путешествия на поезде «Полярный экспресс» юный герой находит новых друзей и получает полезный урок."),
        make("m590", 84052, "Счастливого Рождества", "Joyeux Noël", "2005", 7.2, "драма", "Счастливого Рождества (2005) — драма."),
        make("m591", 573817, "Ёлки 2", "Ёлки 2", "2011", 7.0, "мелодрама, комедия, семейный", "Незадолго до Нового года Боря теряет память, и единственной зацепкой, которая может помочь, является надпись «З.Г.», которую он обнаруживает на руке. В это же время капитан полиции пытается решить проблемы личного характера и разлучить родную дочь и ее..."),
        make("m592", 5056, "Гринч – похититель Рождества", "How the Grinch Stole Christmas", "2000", 6.9, "фэнтези, комедия, семейный", "Жил-был в городе Ктограде человечек, и звали его Гринч. Был он весь зеленый и волосатый, никто его не любил. Обиделся Гринч на ктовичей и ушел жить на одинокую, обдуваемую всеми ветрами гору. Сидел там в своей пещере и злился на весь свет. Больше всего..."),
        make("m593", 464273, "Убойное Рождество Гарольда и Кумара", "A Very Harold & Kumar Christmas", "2011", 6.8, "комедия", "Убойное Рождество Гарольда и Кумара (2011) — комедия."),
        make("m594", 1256757, "Мальчик по имени Рождество", "A Boy Called Christmas", "2021", 6.6, "фэнтези, драма, приключения, семейный", "Юный Николас, чтобы найти отца, уехавшего на поиски легендарной эльфийской деревни, отправляется на север, где его ждут необыкновенные приключения."),
        make("m595", 4745231, "Миссия: Красный", "Red One", "2024", 6.6, "фэнтези, боевик, комедия, детектив, приключения", "Санта-Клаус под кодовым именем Красный похищен. Начальник службы безопасности Северного полюса должен объединиться с самым известным в мире охотником за головами. Вместе они начинают кругосветную миссию по спасению Рождества."),
        make("m596", 1191565, "На месте принцессы", "The Princess Switch", "2018", 6.6, "мелодрама, комедия", "За неделю до Рождества Маргарет, герцогиня Монтенаро, меняется местами со Стейси — обычной девушкой из Чикаго, которая один в один похожа на неё. Благодаря содействию помощника Санта-Клауса Маргарет влюбляется в сотрудника Стейси, а Стейси — в жениха..."),
        make("m597", 23068, "Я буду дома к Рождеству", "I'll Be Home for Christmas", "1998", 6.6, "комедия, семейный", "Джейку Уилкинсону, эгоистичному, хитрому и пронырливому студенту колледжа светит нелегкое дело - он должен успеть домой к Рождественскому ужину, или потерять роскошный Порше, который пообещал ему отец. И когда до срока остаются считанные часы, Джейк вдруг..."),
        make("m598", 652659, "Ёлки 3", "Ёлки 3", "2013", 6.5, "семейный, комедия", "Спустя два года они снова с нами: любимые герои «Ёлок» в самых невероятных новогодних историях. Боря и Женя, чьи годовалые дети в канун праздника доведут друзей до психушки. Маленькая девочка Настя, чьи родители разлучат ее влюбленных друг в друга собак...."),
        make("m599", 7114, "Гремлины", "Гремлины", "1984", 6.5, "семейный, комедия, фэнтези", "Гремлины (1984) — праздничный новогодний фильм."),
        make("m600", 1977, "Джек Фрост", "Jack Frost", "1998", 6.5, "семейный, комедия, фэнтези", "Джек Фрост (1998) — праздничный новогодний фильм."),
        make("m601", 484428, "Здравствуй, папа, Новый год!", "Daddy's Home", "2015", 6.5, "семейный, комедия, фэнтези", "Здравствуй, папа, Новый год! (2015) — праздничный новогодний фильм."),
        make("m602", 9262, "Новая рождественская сказка", "Scrooged", "1988", 6.5, "семейный, комедия, фэнтези", "Новая рождественская сказка (1988) — праздничный новогодний фильм."),
        make("m603", 1312838, "Один дома", "Home Sweet Home Alone", "2021", 6.5, "семейный, комедия, фэнтези", "Один дома (2021) — праздничный новогодний фильм."),
        make("m604", 81576, "Один дома 4", "Home Alone 4", "2002", 6.5, "семейный, комедия, фэнтези", "Один дома 4 (2002) — праздничный новогодний фильм."),
        make("m605", 673340, "Один дома 5", "Home Alone: The Holiday Heist", "2012", 6.5, "семейный, комедия, фэнтези", "Один дома 5 (2012) — праздничный новогодний фильм."),
        make("m606", 577229, "Плохой Санта 2", "Bad Santa 2", "2016", 6.5, "семейный, комедия, фэнтези", "Плохой Санта 2 (2016) — праздничный новогодний фильм."),
        make("m607", 6300, "Подарок на Рождество", "Подарок на Рождество", "1996", 6.5, "семейный, комедия, фэнтези", "Подарок на Рождество (1996) — праздничный новогодний фильм."),
        make("m608", 4887, "Привет семье!", "The Family Stone", "2005", 6.5, "семейный, комедия, фэнтези", "Привет семье! (2005) — праздничный новогодний фильм."),
        make("m609", 1170018, "Прошлое рождество", "Last Christmas", "2019", 6.5, "семейный, комедия, фэнтези", "Прошлое рождество (2019) — праздничный новогодний фильм."),
        make("m610", 452, "Рождественская история", "A Christmas Story", "1983", 6.5, "семейный, комедия, фэнтези", "Рождественская история (1983) — праздничный новогодний фильм."),
        make("m611", 9201, "Рождественская сказка Маппетов", "The Muppet Christmas Carol", "1992", 6.5, "семейный, комедия, фэнтези", "Рождественская сказка Маппетов (1992) — праздничный новогодний фильм."),
        make("m612", 10074, "Рождественские каникулы", "National Lampoon's Christmas Vacation", "1989", 6.5, "семейный, комедия, фэнтези", "Рождественские каникулы (1989) — праздничный новогодний фильм."),
        make("m613", 772380, "Рождественские хроники", "The Christmas Chronicles", "2018", 6.5, "семейный, комедия, фэнтези", "Рождественские хроники (2018) — праздничный новогодний фильм."),
        make("m614", 1309508, "Рождественские хроники 2", "The Christmas Chronicles 2", "2020", 6.5, "семейный, комедия, фэнтези", "Рождественские хроники 2 (2020) — праздничный новогодний фильм."),
        make("m615", 829433, "Рождество", "The Night Before", "2015", 6.5, "семейный, комедия, фэнтези", "Рождество (2015) — праздничный новогодний фильм."),
        make("m616", 63831, "Рождество с неудачниками", "Christmas with the Kranks", "2004", 6.5, "семейный, комедия, фэнтези", "Рождество с неудачниками (2004) — праздничный новогодний фильм."),
        make("m617", 1165045, "Самый счастливый сезон", "Happiest Season", "2020", 6.5, "семейный, комедия, фэнтези", "Самый счастливый сезон (2020) — праздничный новогодний фильм."),
        make("m618", 2547, "Санта-Клаус", "Санта-Клаус", "1994", 6.5, "семейный, комедия, фэнтези", "Санта-Клаус (1994) — праздничный новогодний фильм."),
        make("m619", 815, "Санта-Клаус 2", "The Santa Clause 2", "2002", 6.5, "семейный, комедия, фэнтези", "Санта-Клаус 2 (2002) — праздничный новогодний фильм."),
        make("m620", 102375, "Санта-Клаус 3", "The Santa Clause 3: The Escape Clause", "2006", 6.5, "семейный, комедия, фэнтези", "Санта-Клаус 3 (2006) — праздничный новогодний фильм."),
        make("m621", 9049, "Светлое Рождество", "White Christmas", "1954", 6.5, "семейный, комедия, фэнтези", "Светлое Рождество (1954) — праздничный новогодний фильм."),
        make("m622", 975292, "Щелкунчик и четыре королевства", "The Nutcracker and the Four Realms", "2018", 6.5, "семейный, комедия, фэнтези", "Щелкунчик и четыре королевства (2018) — праздничный новогодний фильм."),
        make("m623", 7222, "Эльф", "Elf", "2003", 6.5, "семейный, комедия, фэнтези", "Эльф (2003) — праздничный новогодний фильм."),
        make("m624", 181562, "Рождество в июле", "Christmas in July", "1940", 6.2, "драма, мелодрама, комедия", "Офисный клерк любит принимать участие в лотерее, в надежде на то, что когда-нибудь он выиграет крупную сумму денег и женится на своей девушке. Сотрудники фирмы решили над ним подшутить, они сочинили поддельную телеграмму, в которой было написано, что он..."),
        make("m625", 196826, "Фред Клаус, брат Санты", "Fred Claus", "2007", 6.2, "фэнтези, комедия, семейный", "Комедия о Фреде Клаусе, брате Санты, который является его полной противоположностью. Фред рос в святой тени своего брата Ника и, в конце концов, превратился в брюзгу, потерявшего веру в Рождество. Однажды в декабре Фред летит на Северный Полюс (первым..."),
        make("m626", 393067, "Четыре Рождества", "Four Christmases", "2008", 6.2, "комедия, мелодрама", "Влюбленная пара, Брэд и Кейт, пытаются встретить Рождество вместе со своими родителями, но дело осложняется тем, что и его, и ее родители в разводе, поэтому им нужно за один день успеть в четыре разных места..."),
        make("m627", 20789, "Один дома 3", "Home Alone 3", "1997", 5.7, "боевик, комедия, криминал, семейный", "Трое мужчин и женщина купили украденную для них новейшую микросхему, способную нейтрализовать всю систему противокосмической обороны. Положили ее в игрушечную машину, ее - в пакет с надписью «Parisian». В аэропорту обнаружилось, что в пакете игрушки нет, а...")
    ]

    private static let extraForeignMovies_1: [MediaSearchResult] = [
        make("m807", 10282, "Мать", "Mayrig", "1991", 8.7, "драма", "В 1921 году семья армян, спасаясь от геноцида, приезжает в Марсель. Через воспоминания шестилетнего ребенка представлена история семьи, объединенной любовью и нежностью. В фильме рассказывается о судьбе семьи Закарян. Азат Закарян высаживается в порту..."),
        make("m808", 156956, "Пинк Флойд: Концерт в Помпеи", "Pink Floyd: Live at Pompeii", "1972", 8.7, "концерт", "Пинк Флойд: Концерт в Помпеи (1972) — концерт."),
        make("m809", 5459137, "Рай под ногами матерей", "Бейиш — эненин таманында", "2024", 8.5, "драма", "История 35-летнего Адила, умственное развитие которого осталось на уровне 8-летнего ребенка. Адил живет в небольшом селе с 75-летней матерью Райхан апа, которая всегда говорит Адилу, что Всевышний его любит по-особому, и потому он попадет прямиком в рай...."),
        make("m810", 1382256, "Проект «Конец света»", "Project Hail Mary", "2026", 8.4, "фантастика, комедия, драма, приключения", "Микробиолог Райленд Грейс просыпается на космическом корабле, не помня ни себя, ни свою миссию. Мужчина выясняет, что он — единственный выживший из экипажа, отправленного к звезде Тау Кита в поисках спасения от катастрофы на Земле. Чтобы найти решение,..."),
        make("m811", 1402937, "Артур, ты король", "Arthur the King", "2024", 8.3, "драма, приключения, спорт", "2015 год, Коста-Рика. Во время Чемпионата мира по приключенческим гонкам (ARWS) капитан одной из команд Майкл Лайт принимает неверное решение, что приводит к очередному проигрышу. Оставшись без спонсоров, Майкл возвращается в родной Колорадо и пытается..."),
        make("m812", 848894, "Вторая жизнь Уве", "En man som heter Ove", "2015", 8.3, "драма, мелодрама, комедия", "Уве - пожилой въедливый ворчун, достающий соседей вечными придирками. Он впадает в ярость при виде брошенного не туда мусора или неправильно припаркованной машины. И кроет на чем свет стоит легкомысленную семейку новосёлов, в которой папаша и гвоздя вбить..."),
        make("m813", 12198, "Игра", "The Game", "1997", 8.3, "триллер, драма, детектив, приключения", "Николас Ван Ортон - само воплощение успеха. Он преуспевает, он невозмутим и спокоен, привык держать любую ситуацию под контролем. На день рождения Николас получает необычный подарок - билет для участия в «Игре». Ему обещают, что игра вернет яркие чувства,..."),
        make("m814", 1118042, "Капернаум", "Capharnaüm", "2018", 8.2, "драма", "12-летний Зейн не может точно ответить на вопрос, сколько у него братьев и сестер, но уверен, что детей в его семье должно было быть меньше. Несмотря на юный возраст, Зейн нелегально работает, следит за младшими, помогает старшим, ищет деньги и документы..."),
        make("m815", 244503, "Помолвка", "Vivah", "2006", 8.2, "мюзикл, триллер, драма, мелодрама, семейный", "Молодой городской пижон Прем из Дели, выросший в богатом доме, возможно, подходящий холостяк, но он еще не готов к браку. Прем соглашается на встречу с сиротой Пунам из Мадхупура только из-за своего отца, который намерен женить сына. Но случилось чудо -..."),
        make("m816", 12244, "Нокдаун", "Cinderella Man", "2005", 8.2, "драма, мелодрама, биография, спорт", "Потерпев несколько поражений кряду, подававший надежды боксёр-тяжеловес Джим Брэддок вынужден бросить спорт. Во времена Великой депрессии Брэддок берётся за любую работу, чтобы прокормить свою жену Мэй и детей. При этом он всё ещё надеется вернуться на..."),
        make("m817", 81733, "Гордость и предубеждение", "Pride & Prejudice", "2005", 8.2, "драма, мелодрама", "Англия, конец XVIII века. Родители пятерых сестер Беннет озабочены тем, чтобы удачно выдать дочерей замуж. И потому размеренная жизнь солидного семейства переворачивается вверх дном, когда по соседству появляется молодой джентльмен - мистер Бингли... Само..."),
        make("m818", 81512, "Самый быстрый Indian", "The World's Fastest Indian", "2005", 8.2, "драма, биография, спорт", "История жизни знаменитого новозеландца Берта Монро, который потратил десятилетия жизни на переоснащение своего любимого мотоцикла марки «Индиан» 1920 года выпуска с максимальной скоростью в 58 миль/ч в гоночный болид для установления рекорда скорости."),
        make("m819", 371, "Спасти рядового Райана", "Saving Private Ryan", "1998", 8.2, "военный, боевик, история", "Вторая мировая. Капитан Джон Миллер получает тяжелое задание. Вместе с отрядом из восьми человек он должен отправиться в тыл врага на поиски рядового Джеймса Райана, три родных брата которого почти одновременно погибли на полях сражений. Командование..."),
        make("m820", 1991, "Привидение", "Ghost", "1990", 8.2, "мелодрама, фэнтези, триллер, драма", "Влюблённая пара Сэм и Молли возвращается домой после приятного вечера, когда на них нападает грабитель. Защищаясь, Сэм погибает и становится призраком. Он узнаёт, что его смерть не была случайной, а над его возлюбленной нависла смертельная опасность. Чтобы..."),
        make("m821", 397, "Амадей", "Amadeus", "1984", 8.2, "драма, биография, музыка", "Вена, 1823 год. Антонио Сальери, некогда уважаемый придворный композитор императора Иосифа II, доживает дни в сумасшедшем доме. В исповеди он вспоминает свою жизнь, ознаменованную противостоянием с молодым Вольфгангом Амадеем Моцартом, который словно..."),
        make("m822", 10179, "Блеф", "Bluff storia di truffe e di imbroglioni", "1976", 8.2, "комедия, криминал", "Белль Дюк имеет старые счеты с Филиппом Бэнгом, который отбывает свой срок за решёткой. Для того чтобы поквитаться с Филиппом, Белль Дюк вступает в сговор с другим аферистом по имени Феликс, чтобы тот организовал побег Филиппа Бэнга из тюрьмы. Побег..."),
        make("m823", 14001130, "Увидеть всё", "You Can See Everything", "2026", 8.1, "документальный, биография", "В 2015 году Элизабет Холмс была самой богатой женщиной Америки, самостоятельно добившейся успеха, пока её медицинский стартап Theranos не оказался в центре крупнейшего мошеннического скандала в истории Кремниевой долины. В 2023 году, оставшись с огромными..."),
        make("m824", 5452393, "Граф Монте-Кристо", "Le Comte de Monte-Cristo", "2024", 8.1, "триллер, драма, мелодрама", "1815 год. В день свадьбы с возлюбленной молодого капитана дальнего плавания Эдмона Дантеса по лживому доносу и несправедливому обвинению в государственной измене без суда и следствия отправляют в одну из самых страшных тюрем — в замок Иф. После 4 лет..."),
        make("m825", 1134493, "Звук свободы", "Sound of Freedom", "2023", 8.1, "драма, криминал, триллер", "Оперативник Министерства внутренней безопасности Тим Баллард разочаровался в системе — много лет он выслеживал и ловил педофилов, но не вызволил из лап работорговцев ни одного ребёнка. Тим втирается в доверие к недавно пойманному распространителю детского..."),
        make("m826", 1179501, "Дело Коллини", "Der Fall Collini", "2019", 8.1, "детектив, драма, триллер", "Берлин, 2001 год. Молодой адвокат Каспар Лайнен берётся защищать пожилого итальянца Фабрицио Коллини, который по непонятным причинам убил известного немецкого бизнесмена Ханса Майера, после чего сам сдался полиции. Ситуация осложняется не только молчанием..."),
        make("m827", 252156, "Гангстер", "Gangster", "2006", 8.1, "боевик, триллер, драма, мелодрама, криминал", "В основе сюжета лежит реальная история любви между болливудской кинодивой Моникой Веди и мафиози Абу Салемом, которая долго была главной темой гламурных журналов."),
        make("m828", 82314, "Папа", "Baabul", "2006", 8.1, "драма, мелодрама, семейный", "Когда его единственный сын погибает в результате несчастного случая, Балрадж убеждает свою невестку в депрессии выйти замуж за человека, который долгое время молча любил ее."),
        make("m829", 5319, "Рэй", "Ray", "2004", 8.1, "драма, биография, музыка", "История жизни великого американского музыканта Рэя Чарльза. Нищее детство, потеря брата, ранняя слепота, наркотики, женщины, 12 детей, борьба с расизмом, а также незаурядный талант, блестящая карьера и настоящая революция в музыке."),
        make("m830", 68233, "Я рядом с тобой!!!", "Main Hoon Na", "2004", 8.1, "мюзикл, мелодрама, боевик, драма, комедия", "Рам Прасад мечтает об окончании давнишней вражды между двумя странами. Но есть силы, которые противостоят этому. Под угрозой жизнь Саньяны, дочери генерала. Чтобы защитить девушку, Рам Прасад появляется в ее школе под видом студента."),
        make("m831", 6764, "Последний самурай", "The Last Samurai", "2003", 8.1, "боевик, драма", "Япония, 1870-е годы. Нейтан Олгрен, капитан Армии США, нанят Императором Японии для обучения первой армии Страны Восходящего Солнца современному искусству ведения боевых действий."),
        make("m832", 38888, "Дорогами любви", "Chalte Chalte", "2003", 8.1, "драма, мелодрама", "Радж - водитель грузовика, Прия - богатая, умная и практичная девушка. До свадьбы разница между ними не была самой значимой проблемой, но после многое изменилось. Они - две стороны одной медали, но смогут ли преодолеть классовые барьеры, неизбежные между..."),
        make("m833", 738, "Жизнь Дэвида Гейла", "The Life of David Gale", "2002", 8.1, "триллер, драма, криминал, детектив", "Дэвид Гейл — человек, который пробовал жить в соответствии со своими принципами, но, в причудливом повороте судьбы, этот преданный отец, популярный профессор и ярый противник смертной казни окажется в камере смертников за убийство активистки Констанции..."),
        make("m834", 770, "Одиннадцать друзей Оушена", "Ocean's Eleven", "2001", 8.1, "криминал, триллер", "После выхода из тюрьмы вора Дэнни Оушена не проходит и 24 часов, а он уже планирует организовать самое сложное ограбление казино в истории. Он хочет украсть 160 млн американских долларов из трёх самых преуспевающих казино Лас-Вегаса. Все эти казино..."),
        make("m835", 3563, "Трасса 60", "Interstate 60", "2001", 8.1, "фэнтези, драма, комедия, приключения, фантастика", "Нил Оливер, на первый взгляд, вполне доволен своей жизнью: у него обеспеченные родители, милая девушка, а впереди — обучение на юриста в престижном университете. Однако будущее Нила определяет отец, не особо интересуясь мнением сына. Парень же мечтает..."),
        make("m836", 723, "Планета Ка-Пэкс", "K-PAX", "2001", 8.1, "фантастика, драма, детектив", "В Манхэттенский психиатрический институт привозят странного человека в черных очках. Он зовет себя Протом и утверждает, что его родина — далекая планета Ка-Пэкс, откуда он мгновенно перенесся на Землю в луче света. Несмотря на все усилия, опытному доктору..."),
        make("m837", 751, "Военный ныряльщик", "Men of Honor", "2000", 8.1, "драма, биография", "1948 год. Бедный темнокожий парень и сын издольщика Карл Брашир решает пойти служить во флот. Но во времена расовой сегрегации у людей с его цветом кожи нет перспектив пробиться дальше работы на кухне. Правда, Карла это не останавливает, и он решает..."),
        make("m838", 782, "Заплати другому", "Pay It Forward", "2000", 8.1, "драма", "Представьте себе — Вы оказываете кому-либо существенную услугу и просите этого человека отблагодарить не Вас, а трёх других людей, которые, в свою очередь, отблагодарят ещё троих, и так далее, распространяя тепло и доброту в мировом масштабе. Насколько..."),
        make("m839", 5059, "Знакомьтесь, Джо Блэк", "Meet Joe Black", "1998", 8.1, "мелодрама, фэнтези, драма", "В жизни газетного магната Уильяма Пэрриша появляется сама Смерть, принявшая обличье молодого человека по имени Джо Блэк. Смерть, уставшая от своих привычных обязанностей, предлагает Пэрришу необычное соглашение: магнат станет проводником Джо в мире живых,..."),
        make("m840", 21442, "Блю", "Blue", "1993", 8.1, "драма, биография", "Их души, прополощенные в синьке дождя, обсыхали на ветвях в райском саду, их иссиня-чёрные грехи уносились лоскутьями пепла в небеса. А они уходили в синюю тишину, туда, куда их сослал творец. Пришёл день, и он сам отправился вслед за ними. Где-то в..."),
        make("m841", 1996, "Грязные танцы", "Dirty Dancing", "1987", 8.1, "драма, мелодрама, музыка", "Лето 1963 года. 17-летняя Фрэнсис по прозвищу Бэби проводит каникулы с родителями в курортном отеле, где знакомится с Джонни, красивым профессиональным танцором. Словно околдованная сексуальными ритмами и ничем не сдерживаемыми движениями “грязных танцев”..."),
        make("m842", 7149768, "Дикая лошадь номер девять", "Wild Horse Nine", "2026", 8.0, "боевик, триллер, драма, комедия, криминал", "Незадолго до военного переворота в Чили в 1973 году офицеры ЦРУ Крис и Ли отправляются из Сантьяго на остров Пасхи по заданию своего начальника Эм-Джея. Пока давние напарники борются с мрачным прошлым и распутывают текущие заговоры, неожиданная связь Криса..."),
        make("m843", 11921460, "Чёрный шар", "La bola negra", "2026", 8.0, "драма, мелодрама, военный, история", "Чёрный шар (2026) — драма, мелодрама, военный, история."),
        make("m844", 5267432, "Как приручить дракона", "How to Train Your Dragon", "2025", 8.0, "фэнтези, приключения, семейный", "Подростку Иккингу не слишком близки традиции его героического племени, много лет ведущего войну с драконами. Парень неожиданно заводит дружбу с драконом Беззубиком, который поможет ему и другим викингам увидеть мир с совершенно другой стороны."),
        make("m845", 988749, "Приключения Паддингтона 3", "Paddington in Peru", "2024", 8.0, "комедия, приключения, семейный", "Паддингтон, ставший полноправным членом семьи Браунов и гражданином Великобритании, отправляется в гости к тетушке Люси на свою далекую родину — в Перу."),
        make("m846", 1064082, "777 Чарли", "777 Charlie", "2022", 8.0, "драма, комедия, приключения", "Молодой мужчина Дхарма живет уединенно, не испытывая привязанности ни к людям, ни к животным. И, конечно, одинокий ворчун вовсе не планировал заводить питомцев. Но однажды судьба преподносит Дхарме неожиданный подарок в виде бездомного лабрадора. Это..."),
        make("m847", 4489618, "Blackpink: the Movie", "Blackpink: the Movie", "2021", 8.0, "концерт, музыка", "Записи с концертов, репетиций и интервью с участницами самой популярной в мире женской поп-группы."),
        make("m848", 1304482, "Волк и лев", "Le loup et le lion", "2021", 8.0, "драма, приключения, семейный", "Юная пианистка Альма возвращается в дом, где прошло её детство. Однажды она находит маленьких волчонка и львёнка, которые оказались одни в дикой природе. Альма спасает их и втайне оставляет в своем доме. Они взрослеют вместе, и кажется, что их дружбу ничто..."),
        make("m849", 966036, "Скрытые фигуры", "Hidden Figures", "2016", 8.0, "драма, биография, история", "Команда афроамериканок проводит для НАСА ряд математических вычислений, необходимых для запуска первой космической миссии."),
        make("m850", 933307, "Опасная игра Слоун", "Miss Sloane", "2016", 8.0, "драма, криминал", "Элизабет Слоун — самый востребованный и рисковый лоббист политического бизнеса США. Ловко ведя психологические игры и используя искусство манипуляции, она сражает оппонентов своей непредсказуемостью и никогда не проигрывает. Но когда она берется за самое..."),
        make("m851", 806934, "Голос", "Boychoir", "2014", 8.0, "драма, музыка", "После смерти матери, жизнь 11-летнего Стэта складывается не совсем удачно — отсутствие внимания, нескончаемая борьба со своим окружением, проблемы с законом… Все шло под откос, пока судьба не привела его в музыкальную школу. Трудный характер Стэта не..."),
        make("m852", 104921, "Спасатель", "The Guardian", "2006", 8.0, "драма, приключения", "Бен Рэнделл, легендарный пловец-спасатель, когда-то в ужасной катастрофе потерял всю свою команду. Чтобы найти свое место в жизни и забыть о том страшном событии, он решает пойти в училище, где в его обязанности входит тренировка молодых спасателей. Здесь..."),
        make("m853", 77444, "Хулиганы", "Green Street", "2005", 8.0, "драма, криминал, спорт", "Студент факультета журналистики Мэтт Бакнер отчислен из Гарварда за преступление, которого не совершал. Его многообещающая карьера пошла коту под хвост, его будущее туманно. В поисках убежища молодой человек бежит в Лондон к своей замужней сестре Шэннон...."),
        make("m854", 49887, "Восстание", "Mangal Pandey: The Rising", "2005", 8.0, "драма, военный, биография, история", "Рассказ о человеке, вызвавшем армейский бунт и, как следствие, первую индийскую войну за независимость. В основу истории были положены реальные факты, дошедшие до нас из описаний событий далекого прошлого. Забытый герой Мангал Пандей, чье имя стало..."),
        make("m855", 3707, "Страсти Христовы", "The Passion of the Christ", "2004", 8.0, "драма", "Попытка детально воссоздать последние двенадцать часов из жизни Иисуса Христа."),
        make("m856", 9617, "Крупная рыба", "Big Fish", "2003", 8.0, "фэнтези, драма, мелодрама, приключения", "На протяжении всей жизни Уилла Блума его отец Эд рассказывал ему невероятные и абсурдные истории, которые якобы произошли с ним. Когда Уилл узнает, что отец болен раком и скоро умрёт, он вместе с женой возвращается к Эду спустя три года разлуки. Чувствуя,..."),
        make("m857", 706, "Я – Сэм", "I Am Sam", "2001", 8.0, "драма", "Сэм Доусон, 40-летний мужчина с уровнем интеллекта 7-летнего ребёнка, работающий официантом. Ему трудно было бы выжить с такими данными, если бы не дочь, плод случайной связи. Люси выросла вполне нормальным человеком и могла бы заботиться о своём отце, но..."),
        make("m858", 2056, "Октябрьское небо", "October Sky", "1999", 8.0, "драма, семейный, биография", "В октябре 1957 года произошло событие эпохального значения. Советский Союз впервые в истории человечества запустил на земную орбиту первый «Спутник». Мир стал другим. Запуск советской ракеты произвел неизгладимое впечатление на мальчика по имени Хомер..."),
        make("m859", 84988, "Страсть", "Ishq", "1997", 8.0, "мюзикл, боевик, драма, мелодрама, комедия", "Аджай - сын индийского олигарха. Раджа - нищий автомеханик. Мадху - дочь богатого бизнесмена. Каджол - девушка из бедных индийских слоев общества. Родители Аджая и Мадху мечтают пристроить своих детей в такие же богатые, как и они семьи. Да только судьба..."),
        make("m860", 1886, "Мосты округа Мэдисон", "The Bridges of Madison County", "1995", 8.0, "мелодрама, драма", "Айова, 1960-е. Франческа Джонсон родом из Италии, но теперь она — жена американского фермера и мать двоих детей. Однажды, когда муж и дети уезжают на ярмарку в другой штат, Франческа встречает приезжего одинокого фотографа Роберта Кинкейда, который на..."),
        make("m861", 34931, "Бог знает", "Ram Jaane", "1995", 8.0, "боевик, драма, мелодрама, криминал", "Фильм повествует о судьбе молодого парня, которого еще в детстве бессердечная мать выбросила на улицу. Кто-то из добрых людей подобрал его и вырастил. Но он так и остался сиротой-беспризорником без имени. На вопрос: «Как тебя зовут?» - он отвечал так, как..."),
        make("m862", 6039, "Маска", "The Mask", "1994", 8.0, "комедия, фэнтези, криминал", "Скромный и застенчивый служащий банка чувствует себя неуверенно с красивыми девушками и вообще рядом с людьми. Волей судьбы к нему попадает волшебная маска, и Стенли Ипкис приобретает способность превращаться в неуязвимое мультяшное существо с озорным..."),
        make("m863", 16115, "За бортом", "Overboard", "1987", 8.0, "мелодрама, комедия", "Джоанна Стэйтон — молодая, красивая, но высокомерная и взбалмошная миллиардерша, владелица роскошной яхты. Когда судно останавливается для ремонта в небольшом городке, она нанимает плотника Дина Проффитта, чтобы тот произвёл некоторые переделки в её..."),
        make("m864", 418, "Цельнометаллическая оболочка", "Full Metal Jacket", "1987", 8.0, "драма, военный", "Американская база подготовки новобранцев корпуса морской пехоты. Жесточайшая, бесчеловечная система призвана превратить домашних мальчишек в натренированных хладнокровных убийц. Их готовят к войне во Вьетнаме, где им придется часто задавать себе вопрос..."),
        make("m865", 15061, "Смертельное оружие", "Lethal Weapon", "1987", 8.0, "боевик, триллер, криминал", "Лос-анджелесский полицейский Мартин Риггз смел и безрассуден, он буквально лезет под пули, не боясь за свою жизнь. Семьянин Роджер Мёрто старше и осторожнее. Двое полицейских, ветераны Вьетнама, расследуют дело, связанное с подозрительным самоубийством..."),
        make("m866", 468, "Взвод", "Platoon", "1986", 8.0, "военный, история, драма", "В сентябре 1967 года куда-то в приграничный район между Вьетнамом и Камбоджей прибыл рядовой 25-го пехотного полка Крис Тэйлор. Прибыл, чтобы своими глазами увидеть, как выглядит подлинный ад. Не потусторонний, вымышленный, сочинённый писателями или..."),
        make("m867", 21844, "Клуб «Завтрак»", "The Breakfast Club", "1985", 8.0, "драма, комедия", "Пятеро школьников в наказание за проступки вынуждены приехать в школу в выходной день и написать сочинение на тему «Кем вы себя представляете?» Молодым людям с большим трудом удается разобраться в своих проблемах."),
        make("m868", 2467, "Охотники за привидениями", "Ghostbusters", "1984", 8.0, "фантастика, фэнтези, боевик, комедия", "В конце двадцатого века оказывается, что в Нью - Йорке живут не только обычные граждане, но и... привидения. Многомиллионное население не может противостоять натиску сверхъестественного. В конце концов на пути бесчисленных монстров не остается никого -..."),
        make("m869", 15089, "Бум", "La boum", "1980", 8.0, "драма, мелодрама, комедия", "Школьница Вик влюбилась в своего одноклассника. Танцы, вечеринки, первые поцелуи, встречи и расставания, ссоры и примирения... А у родителей жизнь тоже полна приключений, и не только из-за дочери."),
        make("m870", 20941, "Двое в городе", "Deux hommes dans la ville", "1973", 8.0, "драма, криминал, мелодрама", "Жермен Казенёв не один десяток лет работает в Министерстве юстиции и занимается защитой прав заключённых, а также помогает отсидевшим свой срок адаптироваться к новой жизни без возврата к криминалу. Его очередной подопечный — член банды грабителей Джино..."),
        make("m871", 347, "Лоуренс Аравийский", "Lawrence of Arabia", "1962", 8.0, "биография, драма, военный, история", "История легендарного героя Первой мировой войны — английского разведчика Т.Э. Лоуренса, действовавшего среди арабских племен и возглавившего их в походе против турок."),
        make("m872", 357, "Убить пересмешника", "To Kill a Mockingbird", "1962", 8.0, "драма, криминал", "Юрист из Алабамы в одиночку воспитывает двоих детей. В обстановке экономической депрессии, преисполненной фанатизма и ненависти он должен защищать в суде афроамериканца, ложно обвиненного в изнасиловании."),
        make("m873", 445, "Телохранитель", "Yojinbo", "1961", 8.0, "боевик, триллер, драма, криминал", "В некий японский городок приходит самурай. Самурай выглядит совершенно не по-самурайски: плохо пострижен, не причёсан. А в городе две организованные преступные группировки, созданные местечковыми олигархами из лиц, находящихся под следствием и в розыске,..."),
        make("m874", 404, "Квартира", "The Apartment", "1960", 8.0, "драма, мелодрама, комедия", "Скромный служащий страховой компании Бакстер, чтобы хоть как-то продвинуться по карьерной лестнице, одалживает ключи от своей холостяцкой квартиры не только приятелям, желающим «погулять на сторону», но и боссу. Когда дела начинают идти в гору, случается..."),
        make("m875", 5494049, "Человек-паук: Новый день", "Spider-Man: Brand New Day", "2026", 7.9, "боевик, приключения", "Одинокий и повзрослевший Питер Паркер полностью посвящает себя борьбе с преступностью в Нью-Йорке, поскольку 4 года назад после заклинания Доктора Стренджа мир и все близкие забыли его. Но с ростом угроз и нагрузки на Человека-паука его способности..."),
        make("m876", 5906586, "Школа мистера Пингвина", "The Penguin Lessons", "2024", 7.9, "семейный, драма", "Учитель английского языка находит на берегу океана крошечного пингвина. Малыш совсем ослаб и едва шевелит крыльями. Том очищает его от мазута и водорослей и отпускает на волю. Но не всё так просто. По пингвиньему кодексу чести, если тебе спасли жизнь,..."),
        make("m877", 1390797, "Великая", "Lee", "2023", 7.9, "биография, драма, история, военный", "Фотомодель и икона стиля, блиставшая на обложках Vogue, супруга египетского миллионера, муза Пикассо и Дали, культовый фотограф, автор всемирно известного «Репортажа в ванной Гитлера» и других величайших кадров, которые потрясли мир. Все это — невероятная..."),
        make("m878", 1262160, "Отец", "The Father", "2020", 7.9, "драма", "Энтони уже далеко не молод и живет один в лондонской квартире. Он считает, что прекрасно справляется со всем сам, и помощь ему не нужна, но его дочь Энн противоположного мнения. Она собралась переезжать в Париж и хочет найти отцу сиделку. Энтони упирается..."),
        make("m879", 1171976, "1917", "1917", "2019", 7.9, "военный, боевик, драма, история", "6 апреля 1917 года, разгар Первой мировой войны, Западный фронт на севере Франции. Британский генерал поручает капралу Блэйку и его сослуживцу смертельно опасную миссию. Они должны пересечь вражескую территорию, вроде бы оставленную германскими войсками, и..."),
        make("m880", 1170315, "Особенные", "Hors normes", "2019", 7.9, "драма, комедия", "Они живут среди нас, встречаются на улицах, в вагонах метро и подъездах многоэтажек. Мы не замечаем их существования или просто боимся заметить. Это мог бы быть сюжет фильма о супергероях. Но они не парят над землей и не стреляют молниями. Это история о..."),
        make("m881", 1008645, "Тайная суперзвезда", "Secret Superstar", "2017", 7.9, "музыка, семейный, драма", "14-летняя девочка из Гуджарата хочет стать певицей. Отец против, но героиня не отказывается от своей мечты — она записывает видео с песней под гитару, где скрывает лицо паранджой, и выкладывает в интернет. Ролик становится невероятно популярным."),
        make("m882", 939411, "Мотылёк", "Papillon", "2017", 7.9, "криминал, биография, драма", "Взломщик сейфов по прозвищу Мотылёк получает пожизненный срок и отправляется на каторгу за убийство, которого он не совершал. Когда вокруг враги, а надежда угасает с каждым днём заключения, лишь сила духа может помочь Мотыльку обрести свободу."),
        make("m883", 938727, "Обещание на рассвете", "La promesse de l'aube", "2017", 7.9, "драма, мелодрама, военный, биография", "Экранизация автобиографического романа писателя Ромена Гари. Еще когда будущий лауреат Гонкуровской премии был ребенком, его мать твердо решила, что он станет дипломатом и всемирно известным писателем. Несмотря на то, что над ней смеялись окружающие, а сын..."),
        make("m884", 662596, "Бойфренд из будущего", "About Time", "2013", 7.9, "фантастика, фэнтези, драма, мелодрама, комедия", "Тиму повезло – он молодой, симпатичный, многообещающий адвокат, а еще он… умеет перемещаться во времени. И чтобы очаровать девушку своей мечты, он готов повторять первое свидание вновь и вновь. Воистину, любовь с первого взгляда не всегда выходит с первого..."),
        make("m885", 496740, "Выход через сувенирную лавку", "Exit Through the Gift Shop", "2010", 7.9, "документальный, комедия, криминал, история", "Невероятная история о том, как эксцентричный буржуа французского происхождения, проживающий в Лос-Анджелесе, превратившись в кинодокументалиста, попытался отыскать Бэнкси и подружиться с ним."),
        make("m886", 87161, "Мирный воин", "Peaceful Warrior", "2006", 7.9, "драма, мелодрама, спорт, биография", "Дэн Миллмен - талантливый гимнаст колледжа, мечтающий о выступлении на Олимпийских играх. У него всё есть: награды, друзья по команде, быстрые мотоциклы, девушки и бесшабашные вечеринки. Мир Дэна переворачивается с ног на голову, когда он встречает..."),
        make("m887", 102130, "Дом у озера", "The Lake House", "2006", 7.9, "фэнтези, драма, мелодрама", "Кейт Форстер после расставания с парнем решает переехать, чтобы начать всё с чистого листа, а заодно быть ближе к работе. Она оставляет в почтовом ящике письмо для следующего жильца, объяснив некоторые нюансы. Новым съёмщиком оказывается Алекс Уайлер —..."),
        make("m888", 3793, "Константин: Повелитель тьмы", "Constantine", "2005", 7.9, "фэнтези, ужасы, боевик, детектив", "Джону Константину удалось не только побывать в аду, но и вернуться обратно. Родившись с неугодным самому себе талантом — способностью распознавать помесь ангелов и демонов, которые бродят по земле в облике людей, — Константин под давлением обстоятельств..."),
        make("m889", 77443, "Город грехов", "Sin City", "2005", 7.9, "боевик, триллер, криминал, детектив", "Город грехов — это бездна преступлений. Здесь полиция коррумпирована, а улицы смертельно опасны. Тем не менее один из жителей пытается найти убийцу своей подруги. Другой, фотограф, случайно становится свидетелем убийства полицейского и старается скрыть..."),
        make("m890", 889, "Герой", "Ying xiong", "2002", 7.9, "фэнтези, боевик, драма", "Китай расколот на княжества, но уже есть лидер, который хочет покорить соседей и стать императором объединенной страны. К нему засланы убийцы, безукоризненно владеющие боевыми искусствами и имеющие фольклорные имена — Сломанный Меч, Летящий Снег и Небо. Их..."),
        make("m891", 875, "Спеши любить", "A Walk to Remember", "2002", 7.9, "драма, мелодрама", "Лэндон Картер - кумир своей школы: он независим, красив и жесток к изгоям. И конечно, он не замечает невзрачную Джейми, думающую только об учебе. После очередной дурацкой выходки Картера заставляют заниматься с отстающими и играть в школьном спектакле. Тут..."),
        make("m892", 494, "Другие", "The Others", "2001", 7.9, "ужасы, триллер, детектив", "Грейс прячет своих детей в уединенном особняке на острове, где семейство дожидается окончания Второй мировой войны. Войны, с которой должен вернуться муж Грейс. Её дочь и сын страдают странным заболеванием, они не выносят прямого дневного света. Когда в..."),
        make("m893", 49490, "Беглецы", "Gadar: Ek Prem Katha", "2001", 7.9, "боевик, драма, мелодрама", "Не имея возможность уехать в Пакистан в 1947 во время разделения стран, Сакина остается в Индии. Здесь она находит защиту у сингха Тары, выходит за него замуж и в счастливом браке рожает ему сына. Но, узнав, что живы родители, эмигрировавшие в Пакистан,..."),
        make("m894", 594, "Искусственный разум", "Artificial Intelligence: AI", "2001", 7.9, "фантастика, драма, приключения", "В будущем мире вырвавшегося из-под контроля глобального потепления и пугающих достижений науки, смертные живут бок о бок с удивительными и сложными роботами. Но когда продвинутый прототип робота-ребенка по имени Дэвид программируется на проявление..."),
        make("m895", 661, "Эрин Брокович", "Erin Brockovich", "2000", 7.9, "драма, биография", "История об Эрин Брокович, одинокой женщине с тремя детьми, которую жизнь нечасто баловала светлыми днями. Для таких, как она, нет карьерных перспектив, есть только скромная работа в маленькой юридической фирме. Но для уверенной в себе красотки, не..."),
        make("m896", 781, "Патриот", "The Patriot", "2000", 7.9, "боевик, драма, военный, история", "Когда над страной вспыхнуло смертоносное пламя страшной войны, прославленный ветеран и отец семерых детей Бенджамин Мартин остался в стороне. Но хладнокровное убийство его сына в одночасье меняет всю его жизнь. Жажда мести превратила воинскую науку в..."),
        make("m897", 77631, "Бадшах", "Baadshah", "1999", 7.9, "боевик, триллер, мелодрама, комедия, криминал", "Весельчак и балагур Бадшах становится частным детективом для того, чтобы бороться с несправедливостью и помогать людям. Однажды, занимаясь розыском похищенного ребенка, он сталкивается с террористами, вынашивающими планы покушения на премьер-министра...."),
        make("m898", 4384, "Великан", "The Mighty", "1998", 7.9, "драма, комедия", "Случилось так, что неожиданная встреча мистическим образом изменила судьбы двух одиноких школьников. Они были абсолютно не похожи друг на друга: Макс - молчаливый, застенчивый и неуклюжий гигант и Кевин - маленький, сообразительный и неизлечимо больной. В..."),
        make("m899", 15139, "Куда приводят мечты", "What Dreams May Come", "1998", 7.9, "фэнтези, драма, мелодрама", "После гибели Криса Нилсена в автокатастрофе он, обретя бессмертие, пытается остаться рядом со своей прекрасной, но смертной женой Энни. С помощью дружественного духа, приставленного к нему в качестве проводника, он начинает привыкать к своему новому..."),
        make("m900", 7636, "Английский пациент", "The English Patient", "1996", 7.9, "драма, мелодрама, военный", "Вторая мировая война близится к концу. Молодая канадская медсестра ухаживает на заброшенной вилле за своим «английским пациентом», который получил страшные ожоги во время авиакатастрофы в пустыне Сахара. Медленно угасая, он воскрешает в памяти свой..."),
        make("m901", 6493, "Флюк", "Fluke", "1995", 7.9, "фэнтези, драма, семейный", "Душа погибшего в автомобильной катастрофе молодого человека переселяется в очаровательного новорожденного щенка. Постепенно вырастая, он находит свою семью и вспоминает прошлую жизнь. Как выясняется, он не всегда был прав, когда был человеком."),
        make("m902", 12362, "Ворон", "The Crow", "1994", 7.9, "фэнтези, боевик, драма, криминал", "В ночь на Хэллоуин банда отморозков убивает рок-музыканта Эрика Дрейвена и его невесту Шелли. Спустя год Эрик восстаёт из мёртвых, чтобы покарать убийц."),
        make("m903", 6739, "Таинственный сад", "The Secret Garden", "1993", 7.9, "фэнтези, драма, семейный", "Мэри - сирота. Она потеряла родителей во время землетрясения в Индии и теперь она воспитывается своим дядей в семейном особняке в Йоркшире в Англии. Но быть с несчастной девочкой у дяди совсем нет желания, он больше озабочен потерей своей горячо любимой..."),
        make("m904", 4275, "Путь Карлито", "Carlito's Way", "1993", 7.9, "триллер, драма, криминал", "70-е годы. Крупный наркоделец Карлито Бриганте вышел из тюрьмы, где отбыл пять лет. Теперь, возвращаясь в испанский квартал Нью-Йорка к любимой женщине, он хочет все бросить и начать честную жизнь. Однако криминальное прошлое и просьба близкого друга,..."),
        make("m905", 4466, "Что гложет Гилберта Грейпа", "What's Eating Gilbert Grape", "1993", 7.9, "драма", "Парень Гилберт Грейп живёт в маленьком городке в штате Айова вместе с двумя сёстрами, младшим братом с умственной отсталостью и матерью, страдающей от ожирения. Гилберт работает продавцом в продуктовом магазине, и у него роман с замужней женщиной. Всё..."),
        make("m906", 8178, "Совершенный мир", "A Perfect World", "1993", 7.9, "триллер, драма, криминал", "Батч Хейнс — закаленный жизнью преступник, бежавший вместе с юным заложником, видящим в Батче отца, которого у него никогда не было. Ред Гарнетт — хитрый техасский рейнджер, предводитель шерифов. Ему знакомы каждая тропинка и укрытие. И более того — ему..."),
        make("m907", 6303, "Хищник", "Predator", "1987", 7.9, "ужасы, боевик, фантастика", "Американский вертолет был сбит партизанами в Южной Америке, оставшийся в живых экипаж попал в плен. ЦРУ бросает лучшие силы для освобождения американских граждан — элитная группа спецназа во главе с Датчем отправляется в южноамериканские джунгли. Но там..."),
        make("m908", 3749, "Цветы лиловые полей", "The Color Purple", "1985", 7.9, "драма", "Действие фильма происходит в начале XX века в небольшом городке в штате Джорджия, где еще сильны вековые традиции прежнего уклада южных штатов. В центре картины - жизнь героини Силии, чье стремление найти себя в мире, закрытом для нее, превращается в..."),
        make("m909", 22791, "Полицейская история", "Ging chaat goo si", "1985", 7.9, "боевик, комедия, криминал", "В результате удачно проведенной облавы в руки полиции попадает босс наркомафии Чи. Полицейскому Кевину, принимавшему непосредственное участие в аресте, поручают охрану секретарши преступника, которая проходит по делу в качестве главного свидетеля. Но в..."),
        make("m910", 24747, "Кулак ярости", "Jing wu men", "1972", 7.9, "боевик, триллер, драма, мелодрама", "Искусный и быстрый, как молния, мастер восточных боевых искусств Чен Жен возвращается в свою бывшую школу, где его ждет страшная новость. Зверски убит глубоко почитаемый наставник, преподававший кунг-фу и карате. Действие фильма происходит в 1908 году в..."),
        make("m911", 480, "Шарада", "Charade", "1963", 7.9, "триллер, мелодрама, комедия, детектив", "Переводчица Реджина Лэмперт отдыхает на горнолыжном курорте во Французских Альпах, где знакомится с привлекательным незнакомцем Питером Джошуа. Реджина планирует развестись со своим мужем Чарльзом, но по возвращении в Париж её ждет ужасная новость: муж..."),
        make("m912", 7722, "Сладкая жизнь", "La dolce vita", "1960", 7.9, "драма, комедия", "Журналист Марчелло — наблюдатель и участник всех эпизодов жизни итальянской элиты конца 1950-х годов. Женщины сменяют друг друга, не задевая его чувств, даже явление американской кинодивы Сильвии, воплощения сексуальности и порока, не выводит его из ступора."),
        make("m913", 4922959, "Догмен", "Dogman", "2023", 7.8, "драма, боевик", "Попавшегося полиции странного мужчину в инвалидной коляске, у которого в фургоне обнаружили стаю разнопородных собак, а в месте его проживания — несколько трупов, допрашивает психиатр-криминалист. Тот охотно рассказывает о своём трудном детстве: как..."),
        make("m914", 1387021, "Лига справедливости Зака Снайдера", "Zack Snyder's Justice League", "2021", 7.8, "фантастика, боевик, фэнтези", "Вдохновившись самопожертвованием Супермена, Брюс Уэйн вновь обретает веру в человечество. Он заручается поддержкой новой союзницы Дианы Принс, чтобы сразиться с ещё более могущественным противником. Бэтмен и Чудо-женщина набирают команду сверхлюдей для..."),
        make("m915", 1325039, "Один на один", "Nowhere Special", "2020", 7.8, "драма", "Когда 34-летнему мойщику окон Джону остается жить всего несколько месяцев, он пытается сделать все возможное, чтобы обеспечить мальчику прекрасное будущее."),
        make("m916", 881374, "Рок-н-рольщики", "Sing Street", "2015", 7.8, "музыка, комедия, мелодрама", "Конор — обычный подросток. Мало того, что ему тяжело освоиться в новой школе, так он ещё влюбляется в недосягаемую красотку. Чтобы впечатлить девушку, он создаёт рок-группу и начинает играть."),
        make("m917", 255129, "Звездный путь", "Star Trek", "2009", 7.8, "фантастика, боевик, приключения", "Когда Нерон с планеты Ромул приходит из будущего, чтобы отомстить Федерации, конкуренты Кирк и Спок должны объединиться, чтобы не дать ему разрушить все, что им дорого. Во время этого будоражащего путешествия, наполненного эффектными боями, юмором и..."),
        make("m918", 14287, "Невезучие", "Tais-toi!", "2003", 7.8, "комедия, криминал", "Перед заключением Руби успевает спрятать награбленные деньги, украденные у мафии. В тюрьме он знакомится с верзилой Квентином, и теперь они вместе думают, как выбраться на волю и вытащить деньги из тайника. К тому же Руби мечтает отомстить своим бывшим..."),
        make("m919", 619, "Идентификация Борна", "The Bourne Identity", "2002", 7.8, "боевик, триллер, детектив", "Команда итальянского рыболовецкого судна находит в водах Средиземного моря тело мужчины. У него два пулевых ранения в спине и имплантированный в бедро лазерный микропроектор с номером счёта швейцарского банка. Когда незнакомец приходит в себя, оказывается,..."),
        make("m920", 737, "Жизнь как дом", "Life as a House", "2001", 7.8, "драма", "45-летний архитектор Джордж Монро, узнав о своей скорой кончине, понимает, что жизнь его прошла совсем не так, как ему хотелось бы. Он пытается исправить ошибки прошлого, став заботливым и трогательным. Несмотря на то, что его терпеть не могут все члены..."),
        make("m921", 4465, "Долорес Клэйборн", "Dolores Claiborne", "1995", 7.8, "детектив, драма, криминал, триллер", "Всю жизнь Долорес Клэйборн проработала в роскошном доме Веры Донован - самой богатой жительницы небольшого американского острова. Долорес никогда не удалялась от этого островка более чем на 50 миль. Муж, пьяница и драчун, умер от несчастного случая много..."),
        make("m922", 451, "Непрощенный", "Unforgiven", "1992", 7.8, "вестерн, драма", "История Уильяма Манни — бывшего хладнокровного убийцы, нашедшего в себе силы покончить с грязным ремеслом. Он стал фермером, завёл семью. Но все складывается совсем не так, как ему хотелось."),
        make("m923", 498, "Останься со мной", "Stand by Me", "1986", 7.8, "драма, комедия, приключения", "1950-е. Лето подходит к концу, но сезон развлечений омрачен таинственным исчезновением мальчика. Четверо друзей-подростков отправляются на его поиски."),
        make("m924", 15176, "Стыд", "Skammen", "1968", 7.8, "драма", "Ян Розенберг — композитор и руководитель симфонического оркестра, а его жена Ева — скрипачка. У Яна болезнь сердца, и врач рекомендовал супругам поселиться на острове в Балтийском море. Тем временем, начинается война, которая затрагивает супругов, и их..."),
        make("m925", 343, "На север через северо-запад", "North by Northwest", "1959", 7.8, "боевик, триллер, детектив, приключения", "Однажды успешного рекламного агента Роджера Торнхилла ошибочно принимают за агента разведки Кэплана, которого никто не знает в лицо, и хотят его убрать. Обескураженный Роджер пытается бежать. В вагоне-ресторане поезда милая женщина по имени Ив помогает ему..."),
        make("m926", 4499386, "Оставленные", "The Holdovers", "2023", 7.7, "драма, комедия", "Декабрь 1970 года. Ученики академии Бартон, престижной закрытой школы для мальчиков, разъезжаются на рождественские каникулы, но несколько неудачников, родители которых не могут или не хотят их забирать, вынуждены остаться на кампусе. Присматривать за..."),
        make("m927", 1392550, "Быстрее пули", "Bullet Train", "2022", 7.7, "боевик, комедия", "Наёмник под кодовым именем Божья Коровка отправляется на новую миссию: вместо заболевшего коллеги он должен сесть в скоростной поезд Токио — Киото, выкрасть чемоданчик и сойти на промежуточной станции. Но выполнение простого задания сильно осложняется,..."),
        make("m928", 1289764, "Золотые прииски Колара: Глава 2", "K.G.F: Chapter 2", "2022", 7.7, "боевик, триллер, криминал, драма", "Неустрашимый Рокки выполняет задание по убийству главы синдиката Гаруды и к всеобщему удивлению сам занимает его место на троне. Он устанавливает новые порядки и берёт золотодобычу под свой контроль, жёстко устраняя неугодных. Недовольные таким положением..."),
        make("m929", 1318972, "Гнев человеческий", "Wrath of Man", "2021", 7.7, "боевик, триллер", "Грузовики лос-анджелесской инкассаторской компании Fortico Security часто подвергаются нападениям, и во время очередного ограбления погибают оба охранника. Через некоторое время в компанию устраивается крепкий немногословный британец Патрик Хилл. Он..."),
        make("m930", 492174, "Боевой конь", "War Horse", "2011", 7.7, "боевик, драма, приключения, военный", "История невероятной дружбы мальчика Альберта и коня Джоуи. Когда начинается Первая мировая, и Джоуи отправляют вместе с кавалерийским полком на поля сражений Франции, Альберт, несмотря на слишком юный для военной службы возраст, все равно уходит на фронт,..."),
        make("m931", 321842, "Предложение", "The Proposal", "2009", 7.7, "мелодрама, комедия, драма", "Главная героиня фильма – ответственная начальница, которой грозит высылка в Канаду. Ради того, чтобы избежать ссылки в край озер, героиня готова на все – даже фиктивно выскочить замуж за своего молодого ассистента..."),
        make("m932", 430672, "Мать и дитя", "Mother and Child", "2009", 7.7, "драма, мелодрама", "50-летняя Карен живет как будто по привычке. Много лет назад, будучи девочкой-подростком, она вынуждена была отдать свою только что родившуюся дочь в другую семью. Ее выросшая дочь Элизабет, холодный и расчетливый адвокат, скользит по жизни по касательной..."),
        make("m933", 65770, "Воспоминания об убийстве", "Salinui chueok", "2003", 7.7, "детектив, криминал, драма, триллер", "В 1986 году в провинциальном городе Хвасон две местные женщины были убиты одним и тем же извращённым способом. Детектив Пак Ту-ман и его помощник Чо Ён-гу со всем возможным рвением пытаются найти убийцу. Точнее — заставить признаться в содеянном любого..."),
        make("m934", 634, "Чикаго", "Chicago", "2002", 7.7, "мюзикл, комедия, криминал", "Рокси Харт мечтает о песнях и танцах и о том, как сравняться с самой Велмой Келли, примадонной водевиля. И Рокси действительно оказывается с Велмой в одном положении, когда несколько очень неправильных шагов приводят обеих на скамью подсудимых. В угрюмых..."),
        make("m935", 746, "Мажестик", "The Majestic", "2001", 7.7, "драма, мелодрама", "История о человеке, ищущем самого себя. Питер, голливудский сценарист, случайно попадает в маленький городок Лоусон в Калифорнии: после автомобильной аварии он полностью теряет память. Его принимают за пропавшего без вести героя Второй мировой. Питер,..."),
        make("m936", 4250, "Четыре комнаты", "Four Rooms", "1995", 7.7, "комедия", "Четыре новеллы, связанные одним героем — коридорным Тедом, вышедшим на работу накануне Нового года. Он попадает на шабаш ведьм, чуть не погибает от руки ревнивого мужа, еле уносит ноги от шаловливых детишек гангстера и принимает участие в странном пари..."),
        make("m937", 479, "Отточенное лезвие", "Sling Blade", "1995", 7.7, "драма", "Карл после совершенного им жестокого преступления провел двадцать пять лет в сумасшедшем доме. Возвратившись в город своей молодости, в один из южных штатов Америки, он ведет себя спокойно и разумно. Это помогает ему найти работу и подружиться с мальчиком..."),
        make("m938", 6726, "Бессмертная возлюбленная", "Immortal Beloved", "1994", 7.7, "драма, мелодрама, детектив, биография, музыка", "Этот фильм - попытка рассказать истинную историю любви Людвига Ван Бетховена."),
        make("m939", 365, "Китайский квартал", "Chinatown", "1974", 7.7, "триллер, драма, детектив", "Частный детектив Гиттес принимает предложение загадочной богатой красавицы заняться расследованием обстоятельств тайного романа ее мужа-инженера. Взявшись за дело, детектив оказывается в центре скандалов, беспредела коррупции и скрытых махинаций, правда о..."),
        make("m940", 1366041, "Пришельцы. Назад в будущее", "Oegye+in 2bu", "2024", 7.6, "фантастика, боевик, приключения, фэнтези", "Представители разных эпох продолжают борьбу со злыми пришельцами. Во времена Корё, завладев Божественным Клинком, взрослая И-ан разыскивает робота-помощника; парочка магов пытается понять, кто живёт в теле Му-рыка; слепой воин ищет способ вернуть себе..."),
        make("m941", 1272469, "Король Ричард", "King Richard", "2021", 7.6, "биография, спорт, драма", "Комптон, 1988 год. Отец пяти дочерей Ричард Уильямс уже давно составил подробный план на будущее своих девочек и упорно ему следует, а из восьмилетней Винус и семилетней Серены он намеревается сделать звёзд тенниса. Хотя Ричард с женой Брэнди мало что..."),
        make("m942", 402981, "Суд над чикагской семеркой", "The Trial of the Chicago 7", "2020", 7.6, "триллер, биография, драма, история", "Чикаго, 1968 год. Демонстрация против войны во Вьетнаме вылилась в стычки с полицией. Семь участников беспорядков предстают пред судом по обвинениям в заговоре против американского правительства"),
        make("m943", 596001, "Ной", "Noah", "2014", 7.6, "драма", "Ной (2014) — драма."),
        make("m944", 648468, "Ченнайский экспресс", "Chennai Express", "2013", 7.6, "боевик, мелодрама, комедия", "Герой путешествует из столицы кинематографа Мумбаи в Рамешварам. Во время этого путешествия с ним происходят настоящие приключения. Именно в это самое время он встречает молодую девушку из Мадраса..."),
        make("m945", 487409, "Элизиум — рай не на Земле", "Элизиум — рай не на Земле", "2013", 7.6, "боевик", "Элизиум — рай не на Земле (2013) — боевик."),
        make("m946", 455165, "Стартрек: Возмездие", "Star Trek Into Darkness", "2013", 7.6, "боевик", "Стартрек: Возмездие (2013) — боевик."),
        make("m947", 506005, "Оз: Великий и Ужасный", "Oz the Great and Powerful", "2013", 7.6, "семейный", "Оз: Великий и Ужасный (2013) — семейный."),
        make("m948", 391886, "Призрачный гонщик 2", "Ghost Rider: Spirit of Vengeance", "2012", 7.6, "боевик", "Призрачный гонщик 2 (2012) — боевик."),
        make("m949", 463354, "Петля времени", "Looper", "2012", 7.6, "боевик", "Петля времени (2012) — боевик."),
        make("m950", 462938, "Мой парень — псих", "Мой парень — псих", "2012", 7.6, "комедия", "Мой парень — псих (2012) — комедия."),
        make("m951", 413080, "Мачо и ботан", "21 Jump Street", "2012", 7.6, "комедия", "Мачо и ботан (2012) — комедия."),
        make("m952", 467099, "Прометей", "Прометей", "2012", 7.6, "триллер", "Прометей (2012) — триллер."),
        make("m953", 566055, "Отверженные", "Les Misérables", "2012", 7.6, "драма", "Отверженные (2012) — драма."),
        make("m954", 464484, "Облачный атлас", "Cloud Atlas", "2012", 7.6, "драма", "Облачный атлас (2012) — драма."),
        make("m955", 647671, "Охота", "The Hunt", "2012", 7.6, "драма", "Охота (2012) — драма."),
        make("m956", 102122, "Линкольн", "Линкольн", "2012", 7.6, "драма", "Линкольн (2012) — драма."),
        make("m957", 575195, "Анна Каренина", "Анна Каренина", "2012", 7.6, "драма", "Анна Каренина (2012) — драма."),
        make("m958", 462487, "Операция «Арго»", "Операция «Арго»", "2012", 7.6, "драма", "Операция «Арго» (2012) — драма."),
        make("m959", 527662, "Сумерки. Сага: Рассвет — Часть 2", "The Twilight Saga: Breaking Dawn – Part 2", "2012", 7.6, "драма", "Сумерки. Сага: Рассвет — Часть 2 (2012) — драма."),
        make("m960", 77540, "Джон Картер", "Джон Картер", "2012", 7.6, "приключения", "Джон Картер (2012) — приключения."),
        make("m961", 539550, "Артист", "Артист", "2011", 7.6, "комедия", "Артист (2011) — комедия."),
        make("m962", 507676, "Агент Джонни Инглиш: Перезагрузка", "Агент Джонни Инглиш: Перезагрузка", "2011", 7.6, "комедия", "Агент Джонни Инглиш: Перезагрузка (2011) — комедия."),
        make("m963", 484488, "Меланхолия", "Melancholia", "2011", 7.6, "фантастика", "Меланхолия (2011) — фантастика."),
        make("m964", 502036, "Элвин и бурундуки 3D", "Alvin and the Chipmunks: Chipwrecked", "2011", 7.6, "семейный", "Элвин и бурундуки 3D (2011) — семейный."),
        make("m965", 454962, "Бунт ушастых", "Hop", "2011", 7.6, "семейный", "Бунт ушастых (2011) — семейный."),
        make("m966", 462247, "Хранитель времени", "Хранитель времени", "2011", 7.6, "приключения", "Хранитель времени (2011) — приключения."),
        make("m967", 399959, "Трон: Наследие", "Трон: Наследие", "2010", 7.6, "боевик", "Трон: Наследие (2010) — боевик."),
        make("m968", 281040, "Повелитель бури", "Повелитель бури", "2010", 7.6, "боевик", "Повелитель бури (2010) — боевик."),
        make("m969", 432550, "Неудержимые", "The Expendables", "2010", 7.6, "боевик", "Неудержимые (2010) — боевик."),
        make("m970", 406340, "Меня зовут Кхан", "My Name Is Khan", "2010", 7.6, "боевик", "Меня зовут Кхан (2010) — боевик."),
        make("m971", 419200, "Пипец", "Пипец", "2010", 7.6, "комедия", "Пипец (2010) — комедия."),
        make("m972", 405609, "Алиса в Стране чудес", "Алиса в Стране чудес", "2010", 7.6, "фэнтези", "Алиса в Стране чудес (2010) — фэнтези."),
        make("m973", 260999, "Битва титанов", "Clash of the Titans", "2010", 7.6, "фэнтези", "Битва титанов (2010) — фэнтези."),
        make("m974", 495892, "Астрал", "Астрал", "2010", 7.6, "триллер", "Астрал (2010) — триллер."),
        make("m975", 279580, "Боец", "The Fighter", "2010", 7.6, "драма", "Боец (2010) — драма."),
        make("m976", 387556, "Хатико: Самый верный друг", "Hachi: A Dog's Tale", "2010", 7.6, "драма", "Хатико: Самый верный друг (2010) — драма."),
        make("m977", 278177, "Робин Гуд", "Robin Hood", "2010", 7.6, "приключения", "Робин Гуд (2010) — приключения."),
        make("m978", 432423, "Сумерки. Сага. Затмение", "The Twilight Saga: Eclipse", "2010", 7.6, "мелодрама", "Сумерки. Сага. Затмение (2010) — мелодрама."),
        make("m979", 395066, "Папе снова 17", "17 Again", "2009", 7.6, "фэнтези", "Папе снова 17 (2009) — фэнтези."),
        make("m980", 397494, "Район № 9", "District 9", "2009", 7.6, "триллер", "Район № 9 (2009) — триллер."),
        make("m981", 257401, "Ангелы и демоны", "Ангелы и демоны", "2009", 7.6, "криминал", "Ангелы и демоны (2009) — криминал."),
        make("m982", 102510, "Знамение", "Knowing", "2009", 7.6, "детектив", "Знамение (2009) — детектив."),
        make("m983", 450213, "Невидимая сторона", "The Blind Side", "2009", 7.6, "биография", "Невидимая сторона (2009) — биография."),
        make("m984", 423210, "3 идиота", "3 Idiots", "2009", 7.6, "мелодрама", "3 идиота (2009) — мелодрама."),
        make("m985", 405704, "Преследователь", "Chugyeokja", "2008", 7.6, "триллер, криминал, боевик", "Бывший полицейский, а ныне сутенёр Чун-хо замечает, что у него стали пропадать работницы. На очередной вызов поехать некому, поэтому он отправляет к клиенту сказавшуюся больной последнюю свободную девушку по вызову. Та оставляет дома пятилетнюю дочь и..."),
        make("m986", 102611, "10 000 лет до нашей эры", "10,000 BC", "2008", 7.6, "фантастика", "10 000 лет до нашей эры (2008) — фантастика."),
        make("m987", 374718, "Монстро", "Cloverfield", "2008", 7.6, "фэнтези", "Монстро (2008) — фэнтези."),
        make("m988", 279134, "Классный мюзикл: Выпускной", "High School Musical 3: Senior Year", "2008", 7.6, "драма", "Классный мюзикл: Выпускной (2008) — драма."),
        make("m989", 243596, "Хроники Нарнии: Принц Каспиан", "The Chronicles of Narnia: Prince Caspian", "2008", 7.6, "приключения", "Хроники Нарнии: Принц Каспиан (2008) — приключения."),
        make("m990", 309475, "Операция «Валькирия»", "Valkyrie", "2008", 7.6, "биография", "Операция «Валькирия» (2008) — биография."),
        make("m991", 395773, "Харви Милк", "Харви Милк", "2008", 7.6, "биография", "Харви Милк (2008) — биография."),
        make("m992", 198009, "Австралия", "Australia", "2008", 7.6, "мелодрама", "Австралия (2008) — мелодрама."),
        make("m993", 409507, "Ип Ман", "Ip Man", "2008", 7.6, "история", "Ип Ман (2008) — история."),
        make("m994", 3948, "Призрачный гонщик", "Ghost Rider", "2007", 7.6, "боевик", "Призрачный гонщик (2007) — боевик."),
        make("m995", 197488, "Джуно", "Juno", "2007", 7.6, "комедия", "Джуно (2007) — комедия."),
        make("m996", 103791, "Эван всемогущий", "Evan Almighty", "2007", 7.6, "комедия", "Эван всемогущий (2007) — комедия."),
        make("m997", 88172, "Обитель зла 3", "Resident Evil: Extinction", "2007", 7.6, "фантастика", "Обитель зла 3 (2007) — фантастика."),
        make("m998", 404366, "Паранормальное явление", "Paranormal Activity", "2007", 7.6, "ужасы", "Паранормальное явление (2007) — ужасы."),
        make("m999", 81845, "Суини Тодд, демон-парикмахер с Флит-стрит", "Sweeney Todd: The Demon Barber of Fleet Street", "2007", 7.6, "ужасы", "Суини Тодд, демон-парикмахер с Флит-стрит (2007) — ужасы."),
        make("m1000", 196106, "Мистер Бин на отдыхе", "Mr. Bean's Holiday", "2007", 7.6, "семейный", "Мистер Бин на отдыхе (2007) — семейный."),
        make("m1001", 106165, "Зачарованная", "Enchanted", "2007", 7.6, "семейный", "Зачарованная (2007) — семейный."),
        make("m1002", 102376, "Кровавый алмаз", "Blood Diamond", "2006", 7.6, "боевик", "Кровавый алмаз (2006) — боевик."),
        make("m1003", 102474, "Борат", "Borat", "2006", 7.6, "комедия", "Борат (2006) — комедия."),
        make("m1004", 164089, "Маленькая мисс Счастье", "Маленькая мисс Счастье", "2006", 7.6, "комедия", "Маленькая мисс Счастье (2006) — комедия."),
        make("m1005", 61359, "Делай ноги", "Happy Feet", "2006", 7.6, "семейный", "Делай ноги (2006) — семейный."),
        make("m1006", 103644, "Эрагон", "Eragon", "2006", 7.6, "приключения", "Эрагон (2006) — приключения."),
        make("m1007", 81097, "Затура: Космическое приключение", "Затура: Космическое приключение", "2005", 7.6, "фантастика", "Затура: Космическое приключение (2005) — фантастика."),
        make("m1008", 86208, "V — значит вендетта", "V for Vendetta", "2005", 7.6, "триллер", "V — значит вендетта (2005) — триллер."),
        make("m1009", 81289, "Война миров", "War of the Worlds", "2005", 7.6, "триллер", "Война миров (2005) — триллер."),
        make("m1010", 21540, "Переступить черту", "Walk the Line", "2005", 7.6, "биография", "Переступить черту (2005) — биография."),
        make("m1011", 88669, "Как на небесах", "Så som i himmelen", "2004", 7.6, "драма, мелодрама, комедия, музыка", "Известный дирижер в музыкальном мире внезапно бросает все и приезжает в деревушку на севере Швеции, где он родился. Там его вскоре просят послушать местный церковный хор, который репетирует в здании церкви каждый четверг. Просто зайти и дать парочку..."),
        make("m1012", 6035, "Лемони Сникет: 33 несчастья", "Lemony Snicket's A Series of Unfortunate Events", "2004", 7.6, "комедия", "Лемони Сникет: 33 несчастья (2004) — комедия."),
        make("m1013", 41949, "Чужой против Хищника", "Alien vs. Predator", "2004", 7.6, "фантастика", "Чужой против Хищника (2004) — фантастика."),
        make("m1014", 24186, "Обитель зла 2: Апокалипсис", "Resident Evil: Apocalypse", "2004", 7.6, "фантастика", "Обитель зла 2: Апокалипсис (2004) — фантастика."),
        make("m1015", 61325, "Соучастник", "Соучастник", "2004", 7.6, "триллер", "Соучастник (2004) — триллер."),
        make("m1016", 3491, "Ван Хельсинг", "Van Helsing", "2004", 7.6, "ужасы", "Ван Хельсинг (2004) — ужасы."),
        make("m1017", 22022, "Блэйд: Троица", "Blade: Trinity", "2004", 7.6, "ужасы", "Блэйд: Троица (2004) — ужасы."),
        make("m1018", 35526, "Губка Боб Квадратные Штаны", "The SpongeBob SquarePants Movie", "2004", 7.6, "семейный", "Губка Боб Квадратные Штаны (2004) — семейный."),
        make("m1019", 6374, "Авиатор", "Авиатор", "2004", 7.6, "приключения", "Авиатор (2004) — приключения."),
        make("m1020", 48246, "Бункер", "Downfall", "2004", 7.6, "биография", "Бункер (2004) — биография."),
        make("m1021", 4721, "Александр", "Александр", "2004", 7.6, "биография", "Александр (2004) — биография."),
        make("m1022", 41830, "Море внутри", "The Sea Inside", "2004", 7.6, "биография", "Море внутри (2004) — биография."),
        make("m1023", 3561, "Дневник памяти", "The Notebook", "2004", 7.6, "мелодрама", "Дневник памяти (2004) — мелодрама."),
        make("m1024", 6829, "Однажды в Мексике", "Однажды в Мексике", "2003", 7.6, "криминал", "Однажды в Мексике (2003) — криминал."),
        make("m1025", 5930, "Трудности перевода", "Lost in Translation", "2003", 7.6, "драма", "Трудности перевода (2003) — драма."),
        make("m1026", 3730, "Таинственная река", "Таинственная река", "2003", 7.6, "детектив", "Таинственная река (2003) — детектив."),
        make("m1027", 702, "Часы", "The Hours", "2002", 7.6, "драма, биография", "Писательница Вирджиния Вулф работает над романом «Миссис Дэллоуэй», и её терзают мысли о самоубийстве. Лара Браун, молодая жена и мать, задыхается в рамках своей опрятной жизни в Лос-Анджелесе 1951 года. А Кларисса Вон устраивает вечеринку в Нью-Йорке..."),
        make("m1028", 801, "Обитель зла", "Resident Evil", "2002", 7.6, "фантастика", "Обитель зла (2002) — фантастика."),
        make("m1029", 832, "Знаки", "Signs", "2002", 7.6, "триллер", "Знаки (2002) — триллер."),
        make("m1030", 804, "Звонок", "The Ring", "2002", 7.6, "ужасы", "Звонок (2002) — ужасы."),
        make("m1031", 676, "Фрида", "Frida", "2002", 7.6, "драма", "Фрида (2002) — драма."),
        make("m1032", 712, "Бессонница", "Бессонница", "2002", 7.6, "детектив", "Бессонница (2002) — детектив."),
        make("m1033", 305, "Телефонная будка", "Phone Booth", "2002", 7.6, "детектив", "Телефонная будка (2002) — детектив."),
        make("m1034", 7945, "Девдас", "Devdas", "2002", 7.6, "мелодрама", "Девдас (2002) — мелодрама."),
        make("m1035", 729, "История рыцаря", "A Knight's Tale", "2001", 7.6, "комедия", "История рыцаря (2001) — комедия."),
        make("m1036", 870, "Ванильное небо", "Ванильное небо", "2001", 7.6, "драма", "Ванильное небо (2001) — драма."),
        make("m1037", 612, "Падение «Чёрного ястреба»", "Падение «Чёрного ястреба»", "2001", 7.6, "приключения", "Падение «Чёрного ястреба» (2001) — приключения."),
        make("m1038", 3950, "Лара Крофт: Расхитительница гробниц", "Lara Croft: Tomb Raider", "2001", 7.6, "приключения", "Лара Крофт: Расхитительница гробниц (2001) — приключения."),
        make("m1039", 466, "Малхолланд-драйв", "Mulholland Drive", "2001", 7.6, "мелодрама", "Малхолланд-драйв (2001) — мелодрама."),
        make("m1040", 880, "Чего хотят женщины", "Чего хотят женщины", "2000", 7.6, "фантастика", "Чего хотят женщины (2000) — фантастика."),
        make("m1041", 886, "Люди Икс", "Люди Икс", "2000", 7.6, "фэнтези", "Люди Икс (2000) — фэнтези."),
        make("m1042", 5558, "Талантливый мистер Рипли", "Талантливый мистер Рипли", "2000", 7.6, "триллер", "Талантливый мистер Рипли (2000) — триллер."),
        make("m1043", 11637, "Девятые врата", "The Ninth Gate", "2000", 7.6, "триллер", "Девятые врата (2000) — триллер."),
        make("m1044", 2259, "Крик 3", "Scream 3", "2000", 7.6, "детектив", "Крик 3 (2000) — детектив."),
        make("m1045", 636, "Шоколад", "Chocolat", "2000", 7.6, "мелодрама", "Шоколад (2000) — мелодрама."),
        make("m1046", 454, "Почти знаменит", "Almost Famous", "2000", 7.6, "мюзикл", "Почти знаменит (2000) — мюзикл."),
        make("m1047", 7415, "Бриллиантовый полицейский", "Blue Streak", "1999", 7.6, "боевик, триллер, комедия, криминал", "Непревзойденный эксперт по сейфам и хранящимся в них драгоценностям Майлс Логан выходит из тюрьмы и сразу направляется в полицию. Незадолго перед арестом он спрятал бесценный бриллиант в строящемся здании, которое вскоре превратилось в полицейский участок...."),
        make("m1048", 5622, "Сонная Лощина", "Сонная Лощина", "1999", 7.6, "детектив", "Сонная Лощина (1999) — детектив."),
        make("m1049", 3608, "С широко закрытыми глазами", "Eyes Wide Shut", "1999", 7.6, "детектив", "С широко закрытыми глазами (1999) — детектив."),
        make("m1050", 5011, "Столкновение с бездной", "Deep Impact", "1998", 7.6, "фантастика", "Столкновение с бездной (1998) — фантастика."),
        make("m1051", 6522, "Ловушка для родителей", "The Parent Trap", "1998", 7.6, "семейный", "Ловушка для родителей (1998) — семейный."),
        make("m1052", 2941, "Армагеддон", "Armageddon", "1998", 7.6, "приключения", "Армагеддон (1998) — приключения."),
        make("m1053", 7662, "Влюблённый Шекспир", "Влюблённый Шекспир", "1998", 7.6, "биография", "Влюблённый Шекспир (1998) — биография."),
        make("m1054", 2835, "Селена", "Selena", "1997", 7.6, "биография, музыка, драма", "История Селены Кинтанильи Перес — латиноамериканской поп-певицы, заставившей всю Америку полюбить техано."),
        make("m1055", 1807, "Крик", "Scream", "1997", 7.6, "комедия", "Крик (1997) — комедия."),
        make("m1056", 3959, "Анаконда", "Anaconda", "1997", 7.6, "приключения", "Анаконда (1997) — приключения.")
    ]

    private static let extraForeignMovies_2: [MediaSearchResult] = [
        make("m1057", 3797, "Адвокат дьявола", "Адвокат дьявола", "1997", 7.6, "детектив", "Адвокат дьявола (1997) — детектив."),
        make("m1058", 4199, "Лучше не бывает", "As Good as It Gets", "1997", 7.6, "мелодрама", "Лучше не бывает (1997) — мелодрама."),
        make("m1059", 4815, "От заката до рассвета", "From Dusk till Dawn", "1996", 7.6, "комедия", "От заката до рассвета (1996) — комедия."),
        make("m1060", 402, "Фарго", "Фарго", "1996", 7.6, "детектив", "Фарго (1996) — детектив."),
        make("m1061", 2771, "Ромео + Джульетта", "Romeo + Juliet", "1996", 7.6, "мелодрама", "Ромео + Джульетта (1996) — мелодрама."),
        make("m1062", 340, "Подозрительные лица", "The Usual Suspects", "1995", 7.6, "боевик", "Подозрительные лица (1995) — боевик."),
        make("m1063", 337, "Окно во двор", "Окно во двор", "1995", 7.6, "криминал", "Окно во двор (1995) — криминал."),
        make("m1064", 2217, "Аполлон-13", "Аполлон-13", "1995", 7.6, "драма", "Аполлон-13 (1995) — драма."),
        make("m1065", 8161, "Джуманджи", "Джуманджи", "1995", 7.6, "приключения", "Джуманджи (1995) — приключения."),
        make("m1066", 511, "Эд Вуд", "Ed Wood", "1995", 7.6, "биография", "Эд Вуд (1995) — биография."),
        make("m1067", 36136, "Почтальон", "Il Postino: The Postman", "1995", 7.6, "мелодрама", "Почтальон (1995) — мелодрама."),
        make("m1068", 2219, "Правдивая ложь", "Правдивая ложь", "1994", 7.6, "комедия", "Правдивая ложь (1994) — комедия."),
        make("m1069", 5594, "Звёздные врата", "Stargate", "1994", 7.6, "фантастика", "Звёздные врата (1994) — фантастика."),
        make("m1070", 1968, "Скорость", "Speed", "1994", 7.6, "криминал", "Скорость (1994) — криминал."),
        make("m1071", 1573, "Неспящие в Сиэтле", "Неспящие в Сиэтле", "1993", 7.6, "драма", "Неспящие в Сиэтле (1993) — драма."),
        make("m1072", 1727, "Дракула", "Bram Stoker's Dracula", "1992", 7.6, "фэнтези", "Дракула (1992) — фэнтези."),
        make("m1073", 898, "Бэтмен возвращается", "Бэтмен возвращается", "1992", 7.6, "фэнтези", "Бэтмен возвращается (1992) — фэнтези."),
        make("m1074", 1588, "Несколько хороших парней", "A Few Good Men", "1992", 7.6, "криминал", "Несколько хороших парней (1992) — криминал."),
        make("m1075", 16954, "Русалки", "Mermaids", "1990", 7.6, "драма, мелодрама, комедия", "Миссис Флэкс — женщина яркой внешности и экстравагантного поведения. Она постоянно переезжает из города в город, таская за собой двух дочерей. 9-летняя Кейт мечтает стать чемпионкой по плаванию и тренируется в ванне, а 15-летная Шарлотта одержима религией...."),
        make("m1076", 7267, "Рокки 5", "Рокки 5", "1990", 7.6, "боевик", "Рокки 5 (1990) — боевик."),
        make("m1077", 523, "Перекрёсток Миллера", "Перекрёсток Миллера", "1990", 7.6, "боевик", "Перекрёсток Миллера (1990) — боевик."),
        make("m1078", 4996, "Общество мёртвых поэтов", "Общество мёртвых поэтов", "1990", 7.6, "драма", "Общество мёртвых поэтов (1990) — драма."),
        make("m1079", 6463, "Охота за «Красным октябрём»", "Охота за «Красным октябрём»", "1990", 7.6, "военный", "Охота за «Красным октябрём» (1990) — военный."),
        make("m1080", 2037, "Танцующий с волками", "Танцующий с волками", "1990", 7.6, "военный", "Танцующий с волками (1990) — военный."),
        make("m1081", 4062, "Тёрнер и Хуч", "Turner & Hooch", "1989", 7.6, "комедия, криминал", "Профессиональный сыщик Скотт Тернер ненавидит беспорядок. В его жизни все заранее спланировано и предсказуемо. Хуч - самый неспокойный, самый невоспитанный и абсолютно неподдающийся дрессировке пес. Не повезет тому несчастному хозяину, к которому он..."),
        make("m1082", 533, "Неприкасаемые", "The Untouchables", "1987", 7.6, "история", "Неприкасаемые (1987) — история."),
        make("m1083", 10038, "Три лица Евы", "The Three Faces of Eve", "1957", 7.6, "драма, детектив", "Скромная домохозяйка и верная жена Ева Уайт страдает от сильных головных болей. Время от времени у нее случаются провалы в памяти. Мистер Уайт, заметив странное поведение жены, направляет ее к психиатру. Во время сеанса доктор Кертис Лютер видит, как у нее..."),
        make("m1084", 359, "Третий человек", "The Third Man", "1949", 7.6, "фильм-нуар, триллер, драма, детектив", "Холли Мартинс, автор бульварных романов, в надежде получить работу приезжает в послевоенную Вену по приглашению старинного приятеля Гарри Лайма. Увы, буквально накануне тот погиб в результате несчастного случая. По мнению полицейского Кэллоуэя, Лайм был..."),
        make("m1085", 570402, "Аватар: Пламя и пепел", "Avatar: Fire and Ash", "2025", 7.5, "фантастика, фэнтези, боевик, приключения", "Джейк Салли, Нейтири и их дети переживают смерть Нетейама. Противостояние с корпорацией RDA обостряется, и теперь семье предстоит столкнуться с враждебным На`ви племенем во главе с Варанг."),
        make("m1086", 998592, "Дорогая жизнь", "Dear Zindagi", "2016", 7.5, "драма, мелодрама", "Это история о Кайре, многообещающем кинематографисте, которая находится в поисках идеальной жизни. Случайная встреча с терапевтом-диссидентом помогает ей обрести новую перспективу, когда она обнаруживает, что счастье - в поиске комфорта в несовершенстве жизни."),
        make("m1087", 784389, "Прежде чем мы расстанемся", "Before We Go", "2014", 7.5, "драма, мелодрама, комедия", "Мужчина и женщина, ранее не знавшие друг друга, проводят ночь вместе. Противоречия, испытываемые героями в жизни, становятся основой для исследования друг друга и самих себя."),
        make("m1088", 280932, "Дорога перемен", "Revolutionary Road", "2008", 7.5, "драма, мелодрама", "Действие картины проходит в середине 50-х годов, главные герои - члены небольшой провинциальной семьи. Фрэнк и Эйприл Уиллер считают себя семьей среднего класса, непохожей на остальные семьи, и испытывают огромное желание перебраться в Париж. Однако судьба..."),
        make("m1089", 8091, "Охотники за разумом", "Mindhunters", "2004", 7.5, "ужасы, триллер, криминал", "На удаленном острове семь будущих агентов ФБР проходят решающий тест, чтобы попасть в элитный отдел «охотников за разумом» - людей, по мельчайшим уликам и любым сведениям составляющих психологические профили опаснейших преступников. Но испытание становится..."),
        make("m1090", 736, "Легенда Багера Ванса", "The Legend of Bagger Vance", "2000", 7.5, "драма, спорт, мелодрама, фэнтези", "Ветеран войны Раннульф Джуну когда-то был лучшим игроком в гольф во всей Саванне. Но сейчас он всего лишь разочаровавшийся во всём алкоголик. Внезапно в его жизни появляется таинственный Багер Ванс. Он открывает Раннульфу секреты истинного мастерства игры,..."),
        make("m1091", 668, "Пункт назначения", "Final Destination", "2000", 7.5, "ужасы, фантастика, триллер, детектив", "Алекс летит с классом в Париж на 10 дней. В аэропорту он узнает, что время вылета совпадает с его днем рождения. Потом, повинуясь плохому предчувствию, Алекс в панике покидает самолет, и некоторое время спустя самолет взрывается. Но вскоре пассажиры,..."),
        make("m1092", 8350, "Преследование", "Following", "1999", 7.5, "триллер, криминал, детектив", "Молодой писатель в поисках материала встречает вора, который берёт его под своё крыло."),
        make("m1093", 33804, "Шум в сердце", "Le souffle au coeur", "1971", 7.5, "драма, комедия", "14-летний Лоран Шевалье самым близким своим другом считал собственную мать. Они вдвоем поехали на горный курорт. Клара Шевалье флиртовала с одним из постояльцев отеля, ее сын познакомился с девочками-ровесницами. Однако на праздник и Лоран, и его мама..."),
        make("m1094", 5005446, "Стальная хватка", "The Iron Claw", "2023", 7.4, "биография, спорт, драма", "Их жизнь — изнурительные тренировки перед грядущим сражением. Каждый раз, выходя на арену, они рискуют остаться здесь навсегда. Толпа приветствует могучих юношей, готовых развлекать их ради мимолетной славы. Но они — не гладиаторы в Древнем Риме. А дети..."),
        make("m1095", 1055274, "Пэдмен", "Pad Man", "2018", 7.4, "биография, комедия", "История тамильского соцработника Аруначалама Муруганантама, который в конце 1990-х разработал автоматы для продажи дешевых гигиенических прокладок в наиболее отсталых сельских районах Индии."),
        make("m1096", 618287, "Иностранец", "The Foreigner", "2017", 7.4, "боевик, триллер, детектив", "Лондонский бизнесмен китайского происхождения Цюань открывает ресторан в южной части города и с гордостью наблюдает за взрослением дочери, которая превращается в красивую молодую женщину. Но однажды девушка погибает во время теракта, устроенного IRA. Видя,..."),
        make("m1097", 722995, "Свет в океане", "The Light Between Oceans", "2016", 7.4, "драма, мелодрама", "Вернувшийся с войны смотритель маяка Том встречает трепетную девушку по имени Изабель. Зародившаяся между ними любовь полностью преображает Изабель и возвращает опустошенному Тому веру в жизнь. Молодожены поселяются на уединенном острове, к берегу которого..."),
        make("m1098", 580181, "Третий акт", "The Magic of Belle Isle", "2011", 7.4, "драма, комедия", "Знаменитый писатель возвращается в маленький город, в котором стал известным. Здесь он пытается раскрыть талант у одной маленькой девочки, которая еще не научилась отпускать свое воображение на волю."),
        make("m1099", 441271, "Корпорация «Еда»", "Food, Inc.", "2008", 7.4, "документальный, новости", "Нелестный взгляд на американскую пищевую промышленность и контролирующие её корпорации."),
        make("m1100", 102151, "Хэнкок", "Hancock", "2008", 7.4, "фантастика, боевик, драма, комедия", "Есть герои, есть супергерои, и есть Хэнкок. Обладание сверхспособностями предполагает ответственность, все знают это — кроме него. За любую задачу он берётся с душой и лучшими намерениями, спасает жизни людей — ценой нечеловеческих разрушений и..."),
        make("m1101", 179084, "Самоубийцы: История любви", "Wristcutters: A Love Story", "2006", 7.4, "фэнтези, драма, мелодрама, комедия", "После того как молодой парень по имени Зия свел счеты с реальностью, он попал в безумный загробный мир, уготованный самоубийцам. Это мир унизительной работы, грязных баров и старых музыкальных автоматов. Получив работу в пиццерии, Зия понимает, что его..."),
        make("m1102", 2898, "Человек-паук 2", "Spider-Man 2", "2004", 7.4, "фантастика, боевик, приключения", "Тихоня Питер Паркер балансирует на грани двух своих жизней: супергероя Человека-паука и обычного студента колледжа. Его отношения со всеми, кто ему дорог, в опасности или зашли в тупик. А жизнь приготовила ему новое испытание. Он должен использовать все..."),
        make("m1103", 765, "Ничья земля", "No Man's Land", "2001", 7.4, "драма, комедия, военный", "Взвод боснийских солдат заблудился в ночном тумане и к утру, к ужасу своему, обнаружил, что оказался прямо перед сербской передовой, под огнем противника. После завязавшегося скорого, но жестокого боя, в траншее на нейтральной полосе оказались три раненых..."),
        make("m1104", 786, "Хамелеон", "Le placard", "2001", 7.4, "комедия", "Скромный бухгалтер фабрики резиновых изделий Франсуа Пиньон однажды из разговора коллег узнаёт о том, что его хотят уволить. Франсуа решает покончить с собой, прыгнув с балкона, но его останавливает сосед, а узнав о причине такого поступка, берётся решить..."),
        make("m1105", 378, "Крадущийся тигр, затаившийся дракон", "Wo hu cang long", "2000", 7.4, "фэнтези, боевик, драма, мелодрама", "Легендарный мастер боевых искусств Ли Мубай отправляется на поиски магического меча зеленой стали, похищенного злоумышленниками. Впереди его ждет зловещая фигура давнего противника, наемного убийцы, который после долгого отсутствия снова вернулся на тропу..."),
        make("m1106", 94985, "Войны Пентагона", "The Pentagon Wars", "1998", 7.4, "комедия, военный", "Когда полковник ВВС США Бертон получил задание оценить эффективность новой боевой машины пехоты `Брэдли`, в разработку которой уже вложено 14 миллиардов долларов, он сразу понял, что`попал`. У `Брэдли` нет ни единого шанса пройти испытания, но на него..."),
        make("m1107", 3983, "Тонкая красная линия", "The Thin Red Line", "1998", 7.4, "драма, военный, история, боевик", "Фильм рассказывает о нескольких месяцах жизни армейского подразделения, в том числе об участии этого подразделения в одной из решающих и сложных операций XX-го века - битве за Гуадалканал. Американские пехотинцы посланы на подмогу морским подразделениям,..."),
        make("m1108", 63888, "Император и убийца", "Jing ke ci qin wang", "1998", 7.4, "драма, мелодрама, история", "В 221 году до н.э. Ин Чжэн, повелитель царства Цинь, пытается подчинить себе все китайские княжества. Он вошел в историю как первый император Китая."),
        make("m1109", 57978, "Моя жизнь в розовом цвете", "Ma vie en rose", "1997", 7.4, "драма", "Как из нежного, талантливого, счастливого, всеми любимого ребенка сделать трудновоспитуемого неврастеника? Почему мальчики порой так не любят стричься? Где граница между родительской любовью и преступной жестокостью, ломкой нежной детской души? Что может..."),
        make("m1110", 5498, "Вечно молодой", "Forever Young", "1992", 7.4, "фантастика, драма, мелодрама", "1939 год. Бесшабашный пилот-испытатель Дэниэл МакКормик никак не может отважиться сделать предложение своей возлюбленной Хелен. Но счастье не ждёт до завтра — в результате несчастного случая девушка впадает в кому. Убитый горем Дэниэл соглашается на..."),
        make("m1111", 12127, "Радиоболтовня", "Talk Radio", "1988", 7.4, "триллер, драма", "Бэрри Чэмплен каждую ночь приходит в радиостудию в Далласе, чтобы вести беседы с самыми разными людьми, звонящими в прямой эфир. В этих разговорах нет никаких ограничений, запретных тем, поскольку его передача вообще называется «Шок-радио». Сам Чэмплен..."),
        make("m1112", 6712328, "Клэйфейс", "Clayface", "2026", 7.3, "фантастика, боевик", "После травмы, обезобразившей его лицо, молодой актёр Мэтт Хейген соглашается пройти особое лечение. Однако научный эксперимент не даёт тех результатов, на которые рассчитывал Мэтт, и в результате его тело и кожа становятся гибкими и податливыми, как глина...."),
        make("m1113", 5454479, "Нет другой земли", "No Other Land", "2024", 7.3, "документальный", "Базель Адра, молодой палестинский активист с Западного Берега реки Иордан, и израильский журналист Юваль Абрахам противостоят насильственному переселению родного села парня израильской армией."),
        make("m1114", 4414587, "Министерство неджентльменских дел", "The Ministry of Ungentlemanly Warfare", "2024", 7.3, "боевик, комедия, военный, история", "1942 год, Великобритания. Они — лучшие из лучших. Отпетые авантюристы и первоклассные спецы, привыкшие действовать в одиночку. Но когда на кону стоит судьба всего мира, им приходится объединиться в сверхсекретное боевое подразделение и отправиться на..."),
        make("m1115", 1289334, "Голодные игры: Баллада о змеях и певчих птицах", "The Hunger Games: The Ballad of Songbirds & Snakes", "2023", 7.3, "фантастика, боевик, триллер, драма, приключения, военный", "До того как стать деспотичным президентом Панэма, молодой Кориолан Сноу был последней надеждой своего увядающего рода — некогда великой династии, впавшей в немилость послевоенного Капитолия. Накануне десятых ежегодных Голодных игр Сноу назначают..."),
        make("m1116", 4438573, "Мой полицейский", "My Policeman", "2022", 7.3, "драма, мелодрама", "1950-е годы. Преподавательница Марион влюбляется в полицейского по имени Том, он же испытывает чувства к искусствоведу Патрику. Спустя 40 лет друзья вновь встречаются, чтобы вспомнить молодость."),
        make("m1117", 1332577, "Непрощённая", "The Unforgivable", "2021", 7.3, "драма, криминал, детектив", "Отсидев срок за тяжкое преступление, Рут Слейтер возвращается в общество, которое не желает забывать о её прошлом. Там, где был её дом, её ждёт лишь осуждение. Надеясь искупить вину, Рут решает найти младшую сестру, которую ей когда-то пришлось оставить."),
        make("m1118", 913703, "Охота на дикарей", "Hunt for the Wilderpeople", "2016", 7.3, "драма, комедия, приключения", "Рикки Бэйкер — упитанный городской хулиган. Сотрудница социальной службы Пола отвозит подростка в сельскую местность, где живёт единственная готовая принять его семья — Белла и её нелюдимый муж Гек. Когда Белла умирает, и соцзащита собирается забрать..."),
        make("m1119", 839954, "Легенда", "Legend", "2015", 7.3, "криминал, триллер, драма", "Близнецы Реджи и Ронни Крэй — культовые фигуры преступного мира Великобритании 1960-х. Братья возглавляли самую влиятельную бандитскую группировку Ист-Энда. В их послужном списке были вооруженные грабежи, рэкет, поджоги, покушения, убийства и собственный..."),
        make("m1120", 702714, "Ланчбокс", "The Lunchbox", "2013", 7.3, "драма, мелодрама", "Из-за ошибочной доставки обеда не тому человеку, у молодой домохозяйки завязывается переписка с мужчиной посредством записок, которые они оставляют в коробке для ланча..."),
        make("m1121", 462737, "Кожа, в которой я живу", "La piel que habito", "2011", 7.3, "триллер, криминал, драма", "Всемирно известный хирург Роберт Ледгард открыл секрет создания искусственной человеческой кожи. Он уверяет коллег, что производит эксперименты на мышах, однако тайно держит взаперти в своём загородном доме молодую женщину по имени Вера, которая и является..."),
        make("m1122", 4574, "Команда 49: Огненная лестница", "Ladder 49", "2004", 7.3, "боевик, триллер, драма", "Пойманному в огненную ловушку пожарному Джеку Мориссону предстоит вспомнить свою полную приключений жизнь, а его друзьям и коллегам по пожарному отряду «Лестница 49» во главе с боссом Кеннеди сделать все возможное, чтобы спасти его. Впереди у героев -..."),
        make("m1123", 697, "Особо тяжкие преступления", "High Crimes", "2002", 7.3, "триллер, драма, криминал, детектив", "Успешная юристка Клэр поражена новостью, что её любимый муж Том много лет был секретным военным агентом под прикрытием. Более того, теперь он обвиняется в убийстве мирного населения во время протестов в Сальвадоре в 1988 году. Женщина решает стать..."),
        make("m1124", 777, "Братство волка", "Le Pacte des loups", "2001", 7.3, "ужасы, боевик, триллер, драма, приключения", "Франция, 1766 год. В регионе Жеводан появляется страшное существо, прозванное жителями Зверем, которое безжалостно убивает женщин и детей. Зверь оказывается неуловимым, уходит от многочисленных облав и внезапно исчезает, поэтому лишь немногие выжившие..."),
        make("m1125", 783, "Идеальный шторм", "The Perfect Storm", "2000", 7.3, "боевик, триллер, драма, приключения", "Волны Атлантики вздымаются на 30-метровую высоту. Завывающий ветер невиданной силы. Хэллоуин 1991 года. Стихия наступает по трём фронтам, и один из них поднимает сильнейший шторм."),
        make("m1126", 4063, "Уик-энд у Берни", "Weekend at Bernie's", "1989", 7.3, "комедия, криминал", "Двое молодых работников страховой компании обнаруживают в бухгалтерских книгах, что кто-то четыре раза получил деньги по страховому полису покойника, о чем они честно сообщили своему начальнику Берни, живущему явно не по средствам. Берни, а именно он и..."),
        make("m1127", 6801, "Воспитание Риты", "Educating Rita", "1983", 7.3, "драма, комедия", "Умеренно пьющий профессор-филолог средних лет дает уроки замужней парикмахерше, типичной кокни, которая во что бы то ни стало хочет стать светской дамой."),
        make("m1128", 59558, "С Новым годом!", "La bonne année", "1973", 7.3, "драма, комедия, криминал", "Дуэт гангстеров - профессионалов, Симон и его сообщник Шарль, планируют провернуть крупное ограбление ювелирного магазина. Но неожиданно Симон влюбляется в очаровательную владелицу антикварного магазина Франсуазу, чья лавка находится как раз по соседству с..."),
        make("m1129", 401, "Ровно в полдень", "High Noon", "1952", 7.3, "триллер, драма, вестерн", "Только что поженившись, Уилл и его прекрасная блондинка-квакерша Эми собираются навсегда покинуть городок, намереваясь оставить в прошлом опасную работу и обзавестись собственным ранчо, чтобы пустить корни. Однако, в городке узнают, что свирепый убийца..."),
        make("m1130", 7378605, "Обитель зла", "Resident Evil", "2026", 7.2, "ужасы, боевик, комедия", "Медицинский курьер закончил смену и уже собирался домой к своей девушке, как вдруг подворачивается ещё один срочный заказ с двойной оплатой. Он везёт посылку в соседний Раккун-Сити и на лесной заснеженной дороге сбивает внезапно выскочившую под колёса..."),
        make("m1131", 12100082, "Тони", "Tony", "2026", 7.2, "биография, драма", "Лето в Провинстауне пахнет океаном, солнцем и устрицами, а целый год здесь умещается в несколько курортных месяцев. 19-летний Тони приезжает сюда без чётких планов на жизнь — с амбициями стать писателем и желанием покорить девушку. Случайная подработка на..."),
        make("m1132", 11823383, "Чернила", "Ink", "2026", 7.2, "триллер, драма, биография", "Амбициозный медиамагнат Руперт Мердок покупает убыточную газету и поручает дерзкому журналисту Ларри Лэмбу превратить ее в машину сенсаций, используя громкие заголовки, скандалы и сплетни. Но чем выше взлетают продажи, тем быстрее каждый из них становится..."),
        make("m1133", 4947994, "Территория зла", "Land of Bad", "2023", 7.2, "боевик, триллер", "Отряд американского спецназа тайно высаживается на территорию Филиппин для выполнения секретной миссии по спасению важного заложника. С базы поддержку с воздуха осуществляют оператор беспилотника Рипер и его напарница. Вскоре ситуация принимает неожиданный..."),
        make("m1134", 1304162, "Пропавшая без вести", "Missing", "2023", 7.2, "детектив, триллер, драма", "После смерти отца для 18-летней Джун её мама — единственная семья. Та вместе с новым ухажёром Кевином отправляется в отпуск в Колумбию, а девушка всю неделю проводит на вечеринках, но когда мама не появляется в аэропорту, дочь начинает поиски. Поскольку..."),
        make("m1135", 1322324, "Всё везде и сразу", "Everything Everywhere All at Once", "2021", 7.2, "фантастика, комедия, боевик, приключения, драма", "В жизни Эвелин царит бардак. Она никак не может составить налоговый отчёт, пожилой отец постоянно требует внимания, муж витает в облаках, а ещё и дочка добавляет проблем своей личной жизнью. Во время визита в налоговую всё запутывается ещё сильнее —..."),
        make("m1136", 1114927, "Маяк", "The Lighthouse", "2019", 7.2, "ужасы, фэнтези, драма", "1890-е годы, где-то неподалёку от побережья Новой Англии. Молодой человек Эфраим Уинслоу приезжает на отдалённый остров работать новым помощником смотрителя маяка, хромого бородатого любителя выпить Томаса Уэйка. Тот обращается с подчинённым как с личным..."),
        make("m1137", 1123456, "Зомби одним планом!", "Kamera wo tomeruna!", "2017", 7.2, "ужасы, комедия", "Во время съемок низкобюджетного фильма про зомби съёмочная группа подвергается нападению настоящих живых мертвецов."),
        make("m1138", 260898, "Молчание", "Silence", "2016", 7.2, "драма, история", "В XVII веке два священника-иезуита подвергаются насилию и преследованиям во время странствия по Японии, куда они приехали с целью найти своего наставника и распространять Евангелие."),
        make("m1139", 408396, "Седьмой сын", "The Seventh Son", "2014", 7.2, "приключения", "Седьмой сын (2014) — приключения."),
        make("m1140", 462453, "Джек — покоритель великанов", "Jack the Giant Slayer", "2013", 7.2, "боевик", "Джек — покоритель великанов (2013) — боевик."),
        make("m1141", 468564, "Охотники на гангстеров", "Gangster Squad", "2013", 7.2, "боевик", "Охотники на гангстеров (2013) — боевик."),
        make("m1142", 489439, "Возвращение героя", "The Last Stand", "2013", 7.2, "боевик", "Возвращение героя (2013) — боевик."),
        make("m1143", 484391, "Орудия смерти: Город костей", "The Mortal Instruments: City of Bones", "2013", 7.2, "боевик", "Орудия смерти: Город костей (2013) — боевик."),
        make("m1144", 601022, "Мачете убивает", "Machete Kills", "2013", 7.2, "боевик", "Мачете убивает (2013) — боевик."),
        make("m1145", 682716, "Копы в юбках", "The Heat", "2013", 7.2, "боевик", "Копы в юбках (2013) — боевик."),
        make("m1146", 683191, "Погнали!", "Getaway", "2013", 7.2, "триллер", "Погнали! (2013) — триллер."),
        make("m1147", 596266, "В доме", "In the House", "2013", 7.2, "триллер", "В доме (2013) — триллер."),
        make("m1148", 463686, "План побега", "Escape Plan", "2013", 7.2, "триллер", "План побега (2013) — триллер."),
        make("m1149", 605269, "Мама", "Mama", "2013", 7.2, "ужасы", "Мама (2013) — ужасы."),
        make("m1150", 675631, "Телекинез", "Carrie", "2013", 7.2, "ужасы", "Телекинез (2013) — ужасы."),
        make("m1151", 681849, "Лучшее предложение", "The Best Offer", "2013", 7.2, "драма", "Лучшее предложение (2013) — драма."),
        make("m1152", 623744, "Побочный эффект", "Side Effects", "2013", 7.2, "драма", "Побочный эффект (2013) — драма."),
        make("m1153", 462455, "Дружинники", "The Watch", "2012", 7.2, "боевик", "Дружинники (2012) — боевик."),
        make("m1154", 581493, "Обитель зла: Возмездие", "Resident Evil: Retribution", "2012", 7.2, "боевик", "Обитель зла: Возмездие (2012) — боевик."),
        make("m1155", 463475, "Неудержимый", "Bullet to the Head", "2012", 7.2, "боевик", "Неудержимый (2012) — боевик."),
        make("m1156", 572027, "Ограбление казино", "Ограбление казино", "2012", 7.2, "боевик", "Ограбление казино (2012) — боевик."),
        make("m1157", 622856, "Завоевание 1453", "Conquest 1453", "2012", 7.2, "боевик", "Завоевание 1453 (2012) — боевик."),
        make("m1158", 585340, "Римские приключения", "To Rome with Love", "2012", 7.2, "комедия", "Римские приключения (2012) — комедия."),
        make("m1159", 462884, "Папа-досвидос", "That's My Boy", "2012", 7.2, "комедия", "Папа-досвидос (2012) — комедия."),
        make("m1160", 412012, "Железное небо", "Iron Sky", "2012", 7.2, "комедия", "Железное небо (2012) — комедия."),
        make("m1161", 656008, "Звери дикого Юга", "Beasts of the Southern Wild", "2012", 7.2, "фэнтези", "Звери дикого Юга (2012) — фэнтези."),
        make("m1162", 535390, "Паранорман, или Как приручить зомби", "ParaNorman", "2012", 7.2, "фэнтези", "Паранорман, или Как приручить зомби (2012) — фэнтези."),
        make("m1163", 276584, "Сайлент Хилл 2", "Silent Hill: Revelation", "2012", 7.2, "ужасы", "Сайлент Хилл 2 (2012) — ужасы."),
        make("m1164", 493222, "На грани", "Man on a Ledge", "2012", 7.2, "криминал", "На грани (2012) — криминал."),
        make("m1165", 623225, "Ржавчина и кость", "Rust and Bone", "2012", 7.2, "драма", "Ржавчина и кость (2012) — драма."),
        make("m1166", 634232, "Кручёный мяч", "Trouble with the Curve", "2012", 7.2, "драма", "Кручёный мяч (2012) — драма."),
        make("m1167", 585056, "Мастер", "The Master", "2012", 7.2, "драма", "Мастер (2012) — драма."),
        make("m1168", 461784, "Счастливчик", "The Lucky One", "2012", 7.2, "драма", "Счастливчик (2012) — драма."),
        make("m1169", 461124, "Королевский роман", "A Royal Affair", "2012", 7.2, "биография", "Королевский роман (2012) — биография."),
        make("m1170", 484439, "Шаолинь", "San Siu Lam zi", "2011", 7.2, "боевик, драма", "Вражда между китайскими военачальниками достигла своего предела. В безудержном стремлении завоевать соседние территории они погружают страну в пучину раздора. Молодой воин Сяо Че, одержав победу в поединке над одним из шаолиньских мастеров, начинает этим..."),
        make("m1171", 501293, "Погоня", "Abduction", "2011", 7.2, "боевик", "Погоня (2011) — боевик."),
        make("m1172", 468551, "Ханна. Совершенное оружие", "Hanna", "2011", 7.2, "боевик", "Ханна. Совершенное оружие (2011) — боевик."),
        make("m1173", 557837, "Резня", "Carnage", "2011", 7.2, "комедия", "Резня (2011) — комедия."),
        make("m1174", 492506, "Случайный доступ", "Ra.One", "2011", 7.2, "комедия", "Случайный доступ (2011) — комедия."),
        make("m1175", 465543, "Что-то не так с Кевином", "We Need to Talk About Kevin", "2011", 7.2, "триллер", "Что-то не так с Кевином (2011) — триллер."),
        make("m1176", 195615, "Механик", "The Mechanic", "2011", 7.2, "триллер", "Механик (2011) — триллер."),
        make("m1177", 517433, "Супер 8", "Супер 8", "2011", 7.2, "ужасы", "Супер 8 (2011) — ужасы."),
        make("m1178", 416107, "Монте-Карло", "Monte Carlo", "2011", 7.2, "семейный", "Монте-Карло (2011) — семейный."),
        make("m1179", 455353, "Орёл Девятого легиона", "The Eagle", "2011", 7.2, "драма", "Орёл Девятого легиона (2011) — драма."),
        make("m1180", 461939, "Линкольн для адвоката", "The Lincoln Lawyer", "2011", 7.2, "драма", "Линкольн для адвоката (2011) — драма."),
        make("m1181", 474752, "Мушкетёры", "Мушкетёры", "2011", 7.2, "драма", "Мушкетёры (2011) — драма."),
        make("m1182", 484457, "Аноним", "Anonymous", "2011", 7.2, "драма", "Аноним (2011) — драма."),
        make("m1183", 496839, "Ларри Краун", "Larry Crowne", "2011", 7.2, "драма", "Ларри Краун (2011) — драма."),
        make("m1184", 462989, "Во мраке", "In Darkness", "2011", 7.2, "драма", "Во мраке (2011) — драма."),
        make("m1185", 523002, "7 дней и ночей с Мэрилин", "My Week with Marilyn", "2011", 7.2, "биография", "7 дней и ночей с Мэрилин (2011) — биография."),
        make("m1186", 495518, "Один день", "One Day", "2011", 7.2, "мелодрама", "Один день (2011) — мелодрама."),
        make("m1187", 463437, "Джейн Эйр", "Jane Eyre", "2011", 7.2, "мелодрама", "Джейн Эйр (2011) — мелодрама."),
        make("m1188", 462342, "Воды слонам!", "Water for Elephants", "2011", 7.2, "мелодрама", "Воды слонам! (2011) — мелодрама."),
        make("m1189", 417855, "Повелитель стихий", "Повелитель стихий", "2010", 7.2, "боевик", "Повелитель стихий (2010) — боевик."),
        make("m1190", 463579, "Мармадюк", "Marmaduke", "2010", 7.2, "боевик", "Мармадюк (2010) — боевик."),
        make("m1191", 467553, "Мачете", "Machete", "2010", 7.2, "боевик", "Мачете (2010) — боевик."),
        make("m1192", 440365, "Дневник слабака", "Diary of a Wimpy Kid", "2010", 7.2, "комедия", "Дневник слабака (2010) — комедия."),
        make("m1193", 450345, "Одноклассники", "Grown Ups", "2010", 7.2, "комедия", "Одноклассники (2010) — комедия."),
        make("m1194", 430542, "Робот", "Enthiran", "2010", 7.2, "комедия", "Робот (2010) — комедия."),
        make("m1195", 412299, "Побег из Вегаса", "Побег из Вегаса", "2010", 7.2, "комедия", "Побег из Вегаса (2010) — комедия."),
        make("m1196", 445175, "Безумное свидание", "Date Night", "2010", 7.2, "комедия", "Безумное свидание (2010) — комедия."),
        make("m1197", 462154, "Потустороннее", "Потустороннее", "2010", 7.2, "фэнтези", "Потустороннее (2010) — фэнтези."),
        make("m1198", 470656, "Погребённый заживо", "Buried", "2010", 7.2, "триллер", "Погребённый заживо (2010) — триллер."),
        make("m1199", 474714, "Вторжение: Битва за рай", "Tomorrow, When the War Began", "2010", 7.2, "триллер", "Вторжение: Битва за рай (2010) — триллер."),
        make("m1200", 460523, "Хищники", "Predators", "2010", 7.2, "ужасы", "Хищники (2010) — ужасы."),
        make("m1201", 518041, "Сезон охоты 3", "Open Season 3", "2010", 7.2, "семейный", "Сезон охоты 3 (2010) — семейный."),
        make("m1202", 463610, "Медведь Йоги", "Yogi Bear", "2010", 7.2, "семейный", "Медведь Йоги (2010) — семейный."),
        make("m1203", 406671, "Луна 2112", "Moon", "2010", 7.2, "драма", "Луна 2112 (2010) — драма."),
        make("m1204", 409185, "Шаг вперёд 3D", "Step Up 3D", "2010", 7.2, "драма", "Шаг вперёд 3D (2010) — драма."),
        make("m1205", 454522, "Ешь, молись, люби", "Eat Pray Love", "2010", 7.2, "драма", "Ешь, молись, люби (2010) — драма."),
        make("m1206", 395523, "Дорога", "The Road", "2010", 7.2, "драма", "Дорога (2010) — драма."),
        make("m1207", 430638, "Путь домой", "Путь домой", "2010", 7.2, "военный", "Путь домой (2010) — военный."),
        make("m1208", 427795, "Впусти меня. Сага", "Впусти меня. Сага", "2010", 7.2, "мелодрама", "Впусти меня. Сага (2010) — мелодрама."),
        make("m1209", 397774, "Изобретение лжи", "Изобретение лжи", "2009", 7.2, "фэнтези", "Изобретение лжи (2009) — фэнтези."),
        make("m1210", 400615, "Дитя тьмы", "Orphan", "2009", 7.2, "триллер", "Дитя тьмы (2009) — триллер."),
        make("m1211", 402567, "Разомкнутые объятия", "Broken Embraces", "2009", 7.2, "триллер", "Разомкнутые объятия (2009) — триллер."),
        make("m1212", 271999, "Запретное царство", "The Forbidden Kingdom", "2008", 7.2, "боевик", "Запретное царство (2008) — боевик."),
        make("m1213", 279600, "Явление", "The Happening", "2008", 7.2, "комедия", "Явление (2008) — комедия."),
        make("m1214", 261097, "Чернильное сердце", "Inkheart", "2008", 7.2, "семейный", "Чернильное сердце (2008) — семейный."),
        make("m1215", 81926, "Хроники Спайдервика", "The Spiderwick Chronicles", "2008", 7.2, "семейный", "Хроники Спайдервика (2008) — семейный."),
        make("m1216", 310960, "Шаг вперёд 2: Улицы", "Step Up 2: The Streets", "2008", 7.2, "драма", "Шаг вперёд 2: Улицы (2008) — драма."),
        make("m1217", 308804, "Русалочка: Начало истории Ариэль", "The Little Mermaid: Ariel's Beginning", "2008", 7.2, "мюзикл", "Русалочка: Начало истории Ариэль (2008) — мюзикл."),
        make("m1218", 252900, "Человек с Земли", "The Man from Earth", "2007", 7.2, "фантастика", "Человек с Земли (2007) — фантастика."),
        make("m1219", 195408, "Сокровище нации: Книга тайн", "Сокровище нации: Книга тайн", "2007", 7.2, "триллер", "Сокровище нации: Книга тайн (2007) — триллер."),
        make("m1220", 273302, "Мгла", "Мгла", "2007", 7.2, "ужасы", "Мгла (2007) — ужасы."),
        make("m1221", 104926, "Прощай, детка, прощай", "Gone Baby Gone", "2007", 7.2, "детектив", "Прощай, детка, прощай (2007) — детектив."),
        make("m1222", 143139, "Мёртвая тишина", "Dead Silence", "2007", 7.2, "детектив", "Мёртвая тишина (2007) — детектив."),
        make("m1223", 86566, "Август Раш", "Август Раш", "2007", 7.2, "мюзикл", "Август Раш (2007) — мюзикл."),
        make("m1224", 102531, "Через Вселенную", "Across the Universe", "2007", 7.2, "мюзикл", "Через Вселенную (2007) — мюзикл."),
        make("m1225", 101711, "16 кварталов", "16 Blocks", "2006", 7.2, "боевик", "16 кварталов (2006) — боевик."),
        make("m1226", 102251, "Байкеры 2: Настоящие чувства", "Dhoom 2", "2006", 7.2, "семейный", "Байкеры 2: Настоящие чувства (2006) — семейный."),
        make("m1227", 103785, "Не пойман — не вор", "Не пойман — не вор", "2006", 7.2, "криминал", "Не пойман — не вор (2006) — криминал."),
        make("m1228", 102148, "Плетёный человек", "The Wicker Man", "2006", 7.2, "детектив", "Плетёный человек (2006) — детектив."),
        make("m1229", 102161, "Бесстрашный", "Fearless", "2006", 7.2, "биография", "Бесстрашный (2006) — биография."),
        make("m1230", 84451, "Альфа Дог", "Alpha Dog", "2006", 7.2, "биография", "Альфа Дог (2006) — биография."),
        make("m1231", 171888, "Девушки мечты", "Dreamgirls", "2006", 7.2, "мюзикл", "Девушки мечты (2006) — мюзикл."),
        make("m1232", 81581, "Сломанные цветы", "Сломанные цветы", "2005", 7.2, "комедия", "Сломанные цветы (2005) — комедия."),
        make("m1233", 81682, "Домино", "Domino", "2005", 7.2, "драма", "Домино (2005) — драма."),
        make("m1234", 18149, "Видимость гнева", "The Upside of Anger", "2004", 7.2, "драма, комедия", "После неожиданного исчезновения мужа провинциальная домохозяйка Терри Вольфмайер вынуждена одна заботиться о четырёх дочках. Её единственным утешением становится алкоголь. Однажды Терри знакомится с соседом по имени Дэнни. Он возвращает ей волю к жизни и..."),
        make("m1235", 81522, "Тринадцатый район", "District 13", "2004", 7.2, "боевик", "Тринадцатый район (2004) — боевик."),
        make("m1236", 7561, "Страна садов", "Страна садов", "2004", 7.2, "комедия", "Страна садов (2004) — комедия."),
        make("m1237", 3523, "Женщина-кошка", "Catwoman", "2004", 7.2, "фэнтези", "Женщина-кошка (2004) — фэнтези."),
        make("m1238", 61445, "Маньчжурский кандидат", "Маньчжурский кандидат", "2004", 7.2, "триллер", "Маньчжурский кандидат (2004) — триллер."),
        make("m1239", 84063, "Байкеры", "Dhoom", "2004", 7.2, "семейный", "Байкеры (2004) — семейный."),
        make("m1240", 22361, "Давайте потанцуем", "Давайте потанцуем", "2004", 7.2, "драма", "Давайте потанцуем (2004) — драма."),
        make("m1241", 3496, "Кинси", "Kinsey", "2004", 7.2, "драма", "Кинси (2004) — драма."),
        make("m1242", 81492, "Вир и Зара", "Veer-Zaara", "2004", 7.2, "драма", "Вир и Зара (2004) — драма."),
        make("m1243", 6186, "Скуби-Ду 2: Монстры на свободе", "Scooby-Doo 2: Monsters Unleashed", "2004", 7.2, "детектив", "Скуби-Ду 2: Монстры на свободе (2004) — детектив."),
        make("m1244", 48555, "Жизнь как чудо", "Life Is a Miracle", "2004", 7.2, "военный", "Жизнь как чудо (2004) — военный."),
        make("m1245", 4851, "Призрак Оперы", "The Phantom of the Opera", "2004", 7.2, "мелодрама", "Призрак Оперы (2004) — мелодрама."),
        make("m1246", 51481, "Хористы", "The Chorus", "2004", 7.2, "мюзикл", "Хористы (2004) — мюзикл."),
        make("m1247", 7091, "Чумовая пятница", "Чумовая пятница", "2003", 7.2, "комедия", "Чумовая пятница (2003) — комедия."),
        make("m1248", 4901, "Поворот не туда", "Wrong Turn", "2003", 7.2, "триллер", "Поворот не туда (2003) — триллер."),
        make("m1249", 2207, "Дети шпионов 3: Игра окончена", "Spy Kids 3-D: Game Over", "2003", 7.2, "семейный", "Дети шпионов 3: Игра окончена (2003) — семейный."),
        make("m1250", 1952, "Великолепная афера", "Matchstick Men", "2003", 7.2, "криминал", "Великолепная афера (2003) — криминал."),
        make("m1251", 1795, "Ангелы Чарли: Только вперёд", "Charlie's Angels: Full Throttle", "2003", 7.2, "приключения", "Ангелы Чарли: Только вперёд (2003) — приключения."),
        make("m1252", 8076, "Девушка с жемчужной серёжкой", "Girl with a Pearl Earring", "2003", 7.2, "история", "Девушка с жемчужной серёжкой (2003) — история."),
        make("m1253", 1934, "С меня хватит", "Enough", "2002", 7.2, "боевик", "С меня хватит (2002) — боевик."),
        make("m1254", 4186, "Миллионер поневоле", "Миллионер поневоле", "2002", 7.2, "комедия", "Миллионер поневоле (2002) — комедия."),
        make("m1255", 842, "Дети шпионов 2: Остров несбывшихся надежд", "Spy Kids 2: The Island of Lost Dreams", "2002", 7.2, "семейный", "Дети шпионов 2: Остров несбывшихся надежд (2002) — семейный."),
        make("m1256", 4475, "Жизнь или что-то вроде того", "Life or Something Like It", "2002", 7.2, "драма", "Жизнь или что-то вроде того (2002) — драма."),
        make("m1257", 645, "Проклятие нефритового скорпиона", "The Curse of the Jade Scorpion", "2001", 7.2, "мелодрама, комедия, криминал, детектив", "Страховой агент Бриггс терпеть не может свою начальницу. Деловая и напористая, она пытается изменить всю систему поиска мошенников, которой он отдал всю жизнь. Однажды на вечеринке в клубе «Нефритовый скорпион», они, став участниками гипнотического..."),
        make("m1258", 695, "Хедвиг и The Angry Inch", "Hedwig and The Angry Inch", "2001", 7.2, "мюзикл, драма, комедия", "История амбициозного рок-певца Хедвига, который приехал в Америку, чтобы добиться славы и богатства."),
        make("m1259", 816, "За мной последний танец", "Save the Last Dance", "2001", 7.2, "криминал", "За мной последний танец (2001) — криминал."),
        make("m1260", 2613, "1492: Завоевание рая", "1492 – Conquest of Paradise", "2001", 7.2, "приключения", "1492: Завоевание рая (2001) — приключения."),
        make("m1261", 616, "Кокаин", "Blow", "2001", 7.2, "биография", "Кокаин (2001) — биография."),
        make("m1262", 572, "И твою маму тоже", "Y tu mamá también", "2001", 7.2, "мелодрама", "И твою маму тоже (2001) — мелодрама."),
        make("m1263", 7353, "Миссия на Марс", "Mission to Mars", "2000", 7.2, "боевик", "Миссия на Марс (2000) — боевик."),
        make("m1264", 799, "Вспоминая Титанов", "Вспоминая Титанов", "2000", 7.2, "биография", "Вспоминая Титанов (2000) — биография."),
        make("m1265", 865, "Ю-571", "U-571", "2000", 7.2, "военный", "Ю-571 (2000) — военный."),
        make("m1266", 2407, "Южный Парк: Большой, длинный, необрезанный", "South Park: Bigger, Longer & Uncut", "2000", 7.2, "мюзикл", "Южный Парк: Большой, длинный, необрезанный (2000) — мюзикл."),
        make("m1267", 4888, "Бар «Гадкий койот»", "Бар «Гадкий койот»", "2000", 7.2, "мюзикл", "Бар «Гадкий койот» (2000) — мюзикл."),
        make("m1268", 6437, "Догма", "Dogma", "1999", 7.2, "комедия", "Догма (1999) — комедия."),
        make("m1269", 8144, "Двойной просчёт", "Double Jeopardy", "1999", 7.2, "криминал", "Двойной просчёт (1999) — криминал."),
        make("m1270", 3954, "Враг государства", "Враг государства", "1998", 7.2, "боевик", "Враг государства (1998) — боевик."),
        make("m1271", 4171, "Город ангелов", "City of Angels", "1998", 7.2, "фэнтези", "Город ангелов (1998) — фэнтези."),
        make("m1272", 1719, "Целуя девушек", "Kiss the Girls", "1998", 7.2, "криминал", "Целуя девушек (1998) — криминал."),
        make("m1273", 3547, "Факультет", "The Faculty", "1998", 7.2, "детектив", "Факультет (1998) — детектив."),
        make("m1274", 11017, "В погоне за Эми", "Chasing Amy", "1997", 7.2, "комедия", "В погоне за Эми (1997) — комедия."),
        make("m1275", 6898, "Мышиная охота", "Мышиная охота", "1997", 7.2, "семейный", "Мышиная охота (1997) — семейный."),
        make("m1276", 2380, "101 далматинец", "101 Dalmatians", "1996", 7.2, "комедия", "101 далматинец (1996) — комедия."),
        make("m1277", 4134, "Хакеры", "Hackers", "1995", 7.2, "криминал", "Хакеры (1995) — криминал."),
        make("m1278", 22619, "Опасные мысли", "Dangerous Minds", "1995", 7.2, "биография", "Опасные мысли (1995) — биография."),
        make("m1279", 11569, "Покидая Лас-Вегас", "Leaving Las Vegas", "1995", 7.2, "мелодрама", "Покидая Лас-Вегас (1995) — мелодрама."),
        make("m1280", 6301, "Джуниор", "Джуниор", "1994", 7.2, "фантастика", "Джуниор (1994) — фантастика."),
        make("m1281", 14833, "Освободите Вилли", "Free Willy", "1993", 7.2, "семейный", "Освободите Вилли (1993) — семейный."),
        make("m1282", 6826, "Под кайфом и в смятении", "Dazed and Confused", "1993", 7.2, "драма", "Под кайфом и в смятении (1993) — драма."),
        make("m1283", 15635, "Бетховен", "Бетховен", "1992", 7.2, "семейный", "Бетховен (1992) — семейный."),
        make("m1284", 2388, "Голый пистолет 2 1/2: Запах страха", "The Naked Gun 2½: The Smell of Fear", "1991", 7.2, "комедия, детектив, криминал", "На торжественном приёме президент США назначает советником по вопросам энергетики известного учёного доктора Майнхаймера, который выступает за использование экологически чистых способов получения энергии. Данная ситуация не устраивает представителей..."),
        make("m1285", 18139, "Жареные зелёные помидоры", "Fried Green Tomatoes", "1991", 7.2, "комедия", "Жареные зелёные помидоры (1991) — комедия."),
        make("m1286", 8137, "Черепашки-ниндзя", "Teenage Mutant Ninja Turtles", "1990", 7.2, "боевик", "Черепашки-ниндзя (1990) — боевик."),
        make("m1287", 8949, "Птичка на проводе", "Птичка на проводе", "1990", 7.2, "боевик", "Птичка на проводе (1990) — боевик."),
        make("m1288", 6687, "А теперь нечто совсем другое", "And Now for Something Completely Different", "1990", 7.2, "комедия", "А теперь нечто совсем другое (1990) — комедия."),
        make("m1289", 4328, "Делай как надо", "Do the Right Thing", "1989", 7.2, "драма, комедия", "В Нью-Йорке стоит невыносимая жара. Плавится асфальт, автомобили раскалились до температуры доменных печей, а изможденные люди, обливаясь потом, мечтают провести остаток дня под струями холодного душа... Одновременно с тем, как столбик термометра..."),
        make("m1290", 12340, "Чужие среди нас", "They Live", "1988", 7.2, "боевик", "Чужие среди нас (1988) — боевик."),
        make("m1291", 10914, "Лунная походка", "Лунная походка", "1988", 7.2, "мюзикл", "Лунная походка (1988) — мюзикл."),
        make("m1292", 55790, "Пир Бабетты", "Babettes gæstebud", "1987", 7.2, "драма", "В семью только что скончавшегося Лоренца Лёвенхьельма, который воспитал в истово протестантском духе двух своих дочерей - Мартину и Филиппу, названных так в честь Мартина Лютера и его соратника Филиппа Меланхтона, приезжает из Франции в качестве..."),
        make("m1293", 18279, "Властелины вселенной", "Masters of the Universe", "1987", 7.2, "боевик", "Властелины вселенной (1987) — боевик."),
        make("m1294", 14364, "Зелиг", "Zelig", "1986", 7.2, "комедия", "Зелиг (1986) — комедия."),
        make("m1295", 13852, "Вне закона", "Down by Law", "1986", 7.2, "комедия", "Вне закона (1986) — комедия."),
        make("m1296", 13458, "Бродвей Денни Роуз", "Broadway Danny Rose", "1984", 7.2, "драма, мелодрама, комедия", "Денни Роуз - надежда и спасение безработных или потерявших веру в свой талант и успех артистов, музыкантов или певцов. Луи Канова, когда-то эстрадный исполнитель, стоящий теперь на грани алкоголизма, знакомится с Денни Роузом. Результат - Луи Канова..."),
        make("m1297", 1998, "Красный рассвет", "Red Dawn", "1984", 7.2, "военный", "Красный рассвет (1984) — военный."),
        make("m1298", 31876, "Четвертый мужчина", "De vierde man", "1983", 7.2, "триллер, драма, детектив", "Герард Реве, страдающий алкоголизмом успешный писатель, отправляется во Флиссинген, чтобы рассказать о своей новой книге в местном литературном клубе. По дороге ему начинают являться видения, которые предупреждают о грядущей беде, а в поезде он замечает..."),
        make("m1299", 6676, "Смысл жизни по Монти Пайтону", "Monty Python's The Meaning of Life", "1983", 7.2, "мюзикл", "Смысл жизни по Монти Пайтону (1983) — мюзикл."),
        make("m1300", 906, "Год опасной жизни", "Год опасной жизни", "1982", 7.2, "военный", "Год опасной жизни (1982) — военный."),
        make("m1301", 2808, "Красные", "Reds", "1981", 7.2, "военный", "Красные (1981) — военный."),
        make("m1302", 7473, "Нью-Йорк, Нью-Йорк", "Нью-Йорк, Нью-Йорк", "1977", 7.2, "мюзикл", "Нью-Йорк, Нью-Йорк (1977) — мюзикл."),
        make("m1303", 10177, "Мухаммад — посланник Бога", "The Message", "1976", 7.2, "военный", "Мухаммад — посланник Бога (1976) — военный."),
        make("m1304", 6307, "Долгое прощание", "The Long Goodbye", "1973", 7.2, "детектив, драма, криминал", "Однажды от частного детектива Филипа Марлоу уходит кошка. В ту же ночь к Филипу является старый друг Терри Леннокс, который просит подбросить его до Тихуаны. На следующий день жену Терри находят мёртвой, а к Марлоу приходят копы."),
        make("m1305", 8316, "Продюсеры", "The Producers", "1970", 7.2, "мюзикл", "Продюсеры (1970) — мюзикл."),
        make("m1306", 1330494, "До последнего грамма", "The Weight", "2026", 7.1, "триллер, приключения, криминал", "Орегон, 1933 год, время Великой депрессии. Опытный автомеханик Мерфи попадает в исправительно-трудовой лагерь за спровоцированное нападение на полицейских, и его разлучают с маленькой дочерью, которую вскоре должны отдать на удочерение. Произведя хорошее...")
    ]

    private static let extraForeignMovies_3: [MediaSearchResult] = [
        make("m1307", 5059586, "Вся красота и кровопролитие", "All the Beauty and the Bloodshed", "2022", 7.1, "документальный, история", "О борьбе фотографа Нан Голдин с печально известной семьей Саклер из крупной фармацевтической компании Purdue Pharma, ответственной за огромное количество погибших в результате опиоидной эпидемии."),
        make("m1308", 782792, "Шпион", "Spy", "2015", 7.1, "боевик, комедия", "Сьюзан Купер всю свою жизнь мечтала стать секретным агентом и даже устроилась работать в ЦРУ. Однако, дальше сотрудника самой низкой ступени ей так и не удалось продвинуться. Понимая, что осуществить свою мечту практически невозможно, она все-таки..."),
        make("m1309", 462152, "Французская сюита", "Suite Française", "2014", 7.1, "триллер, драма, мелодрама, военный", "В центре романтической истории времён Второй мировой войны — молодая девушка, живущая вместе со свекровью в оккупированной фашистами Франции. Нелюбимый муж ушёл на поле боя, и героиня влюбляется в немецкого офицера. Их объединяет любовь к музыке: она..."),
        make("m1310", 51319, "Милые кости", "The Lovely Bones", "2009", 7.1, "драма, фэнтези, триллер, криминал", "14-летнюю Сюзи Сэлмон изнасиловал и убил сосед-маньяк. В качестве бесплотного призрака она наблюдает за жизнью своей семьи и жаждет поимки душегуба."),
        make("m1311", 23342, "Tenacious D: Медиатор судьбы", "Tenacious D in The Pick of Destiny", "2006", 7.1, "мюзикл, комедия, приключения, музыка", "В один прекрасный день Джек Блэк и Кайл Гэсс встретились и решили, что они должны перевернуть историю, объединив свои музыкальные гении. Но когда успех не пришел, они находят «Выбор Судьбы» - специальный медиатор, который по легенде обладает магической..."),
        make("m1312", 79834, "Автостопом по галактике", "The Hitchhiker's Guide to the Galaxy", "2005", 7.1, "фантастика, комедия, приключения", "В один прекрасный день над Землей нависли огромные звездолеты инопланетян, и людям объявили, что их родная планета подлежит сносу, а на ее месте будет проложено шикарное межзвездное шоссе. Н-да, не повезло человечеству. Кроме самого заурядного парня по..."),
        make("m1313", 22138, "Король Артур", "King Arthur", "2004", 7.1, "боевик, драма, приключения, военный", "Фильм реконструирует события, имевшие место в провинции Британия сразу после распада Великой Римской империи, а также мифы о подвигах рыцарей короля Артура."),
        make("m1314", 5412, "Сокровище Амазонки", "The Rundown", "2003", 7.1, "боевик, триллер, комедия, приключения", "Солдат удачи получает задание найти сына заказчика, скрывающегося в джунглях Амазонки. Юношу, который одержим идеей поиска богатств страны Эльдорадо. Наёмник заражается энтузиазмом парня, и они вдвоём продолжают исследование заброшенной шахты, обещающее..."),
        make("m1315", 687, "Хардбол", "Hardball", "2001", 7.1, "драма, комедия, спорт", "Конор О’Нил, азартный игрок и спекулянт, погряз в долгах перед букмекерами. Чтобы расплатиться, мужчина решает занять нужную сумму у друга, однако тот предлагает другую схему: за 500 долларов в неделю Конор должен подменять его на посту тренера детской..."),
        make("m1316", 2013, "Экстази", "Go", "1999", 7.1, "комедия, криминал", "Утром очаровательная кассирша Рона знакомится со странной парочкой, днем оставляет свою подругу в залог, вечером оказывается в придорожной канаве без признаков жизни. Наркоделец Саймон начинает день в багажнике автомобиля, продолжает его в горящем номере с..."),
        make("m1317", 6846, "В поисках приключений", "The Quest", "1996", 7.1, "боевик, драма, приключения, криминал", "1925 год. Спасаясь от гангстеров и полиции, главарь шайки малолетних воришек-беспризорников Кристофер Дюбуа вынужден бежать из Нью-Йорка. Пережив путешествие и плен на корабле контрабандистов, встречу с пиратами и их предводителем Эдгаром Доббсом, который..."),
        make("m1318", 3628, "Суровое испытание", "The Crucible", "1996", 7.1, "драма, история", "Салем, Массачусетс. Компания девушек отправляется ночью привораживать парней под руководством Титубы, негритянки с Барбадоса. Колдовское варево на костре и дикие танцы для них - развлечение. Происходящее замечает священник. По деревне ползет слух о..."),
        make("m1319", 1933, "Голый пистолет 33 1/3: Последний выпад", "Naked Gun 33 1/3: The Final Insult", "1994", 7.1, "комедия, детектив, криминал", "Лейтенант полиции Лос-Анджелеса Фрэнк Дребин женится на Джейн и уходит на пенсию, пытаясь разобраться с нахлынувшими семейными проблемами. В это же время в тюрьму к отбывающему срок известному взрывнику Рокко приходит представитель арабских террористов и..."),
        make("m1320", 13222, "Небо и земля", "Heaven & Earth", "1993", 7.1, "боевик, драма, военный, биография, история", "Драматическая история вьетнамской женщины на протяжении 30 лет - три разных периода ее жизни. Когда-то ее жизнь была безмятежной и прекрасной... Но ее мир рухнул, когда началась Вьетнамская война. Ее судьба - это судьба женщины, оказавшейся на родной земле..."),
        make("m1321", 9206, "Домохозяйка", "Housesitter", "1992", 7.1, "мелодрама, комедия", "Талантливый архитектор Ньютон Дэвис строит дом своей мечты в родном городке и предлагает его вместе с рукой и сердцем любимой девушке Бекки. Но Бекки отвергает и первое, и второе, и третье. Расстроенный Ньютон едет в Бостон, а дом остается пустовать. В..."),
        make("m1322", 16471, "Короткое замыкание 2", "Short Circuit 2", "1988", 7.1, "фантастика, драма, комедия, семейный", "Бен Джарви, изобретатель-конструктор, получает заказ на изготовление игрушечных роботов для магазина. Он арендует рабочий цех и привлекает ассистентов, в числе которых и созданный им когда-то робот Джонни Пять. Однако прямо под цехом банда грабителей роет..."),
        make("m1323", 2451, "Конвой", "Convoy", "1978", 7.1, "боевик, комедия, драма", "Аризона. Легендарный дальнобойщик по прозвищу Резиновый Утёнок с двумя коллегами попадает в ловушку шерифа-взяточника Лайла Уоллеса, который постоянно обирает водителей. Чуть позже в отместку за оскорбления по рации Лайл в придорожной закусочной..."),
        make("m1324", 16457, "Человек по имени Конь", "A Man Called Horse", "1969", 7.1, "драма, приключения, вестерн", "Дакота. 1820 год. Джон Морган, британский аристократ, попадает в плен к индейцам племени сиу. Племя подвергло чужака жестким испытаниям, которые должен пройти новый член племени. Джон становится одним из воинов сиу. Прожив несколько лет в племени, он..."),
        make("m1325", 27818, "Все, что дозволено небесами", "All That Heaven Allows", "1955", 7.1, "драма, мелодрама", "Когда респектабельная вдова из высшего общества влюбляется в садовника, ей приходится столкнуться с непониманием окружающих и сделать непростой выбор."),
        make("m1326", 563, "Отсюда в вечность", "From Here to Eternity", "1953", 7.1, "драма, мелодрама, военный", "Роберт Ли Пруит после несчастного случая переведен в другую часть. Способный боксер, он отказывается выступать на ринге, ибо во время тренировочного боя нанес своему другу травму, в результате чего тот ослеп. Однако для армейского начальства спорт -..."),
        make("m1327", 9072, "Праздничная гостиница", "Holiday Inn", "1942", 7.1, "мюзикл, драма, мелодрама, комедия, музыка", "Певец и танцор Джим Харди оставляет шоу-бизнес, чтобы стать фермером-джентльменом в Новой Англии. Однако сельская жизнь оказывается для него слишком трудной и обыденной, и тогда Джим решает превратить свою ферму в загородный развлекательный клуб,..."),
        make("m1328", 10628573, "Это хит!", "Power Ballad", "2026", 7.0, "мюзикл, драма, комедия, музыка", "Несостоявшийся музыкант Рик подрабатывает выступлениями на свадьбах. На одной из них его просят подыграть звезде бойз-бэнда Дэнни. После вечеринки они устраивают небольшой джем-сейшн, где делятся своими мелодиями. Когда Дэнни превращает песню Рика в хит,..."),
        make("m1329", 11352711, "Роза", "Rose", "2026", 7.0, "драма, военный, биография, история", "Вскоре после Тридцатилетней войны в отдалённую протестантскую деревню приходит бывший солдат, который утверждает, что является законным наследником давно заброшенной и разрушенной усадьбы, и подтверждает свои права документом. Сперва жители относятся к..."),
        make("m1330", 5138994, "Приглашение", "The Invite", "2026", 7.0, "комедия, драма", "Джо и Анджела уже давно в браке, и у них 12-летняя дочь. Страсть и понимание в их отношениях давно уступили место ежедневным взаимным колкостям и ссорам. Единственное, что пока ещё сближает супругов — обсуждение Хока и Пины из квартиры этажом выше, ведь..."),
        make("m1331", 1397888, "Белфаст", "Belfast", "2021", 7.0, "драма, мелодрама, биография", "Белфаст, 1960-е. Девятилетнему Бадди предстоит научиться взрослой жизни в мире, который внезапно изменился до неузнаваемости. Крепкое любящее сообщество и всё, к чему он привык, никогда не будут прежними. Неизменными остаются лишь радость, смех, музыка и..."),
        make("m1332", 1344821, "Главная роль", "Competencia oficial", "2021", 7.0, "драма, комедия", "Тщеславный миллиардер задался целью вписать свое имя в историю, взявшись за создание идеального фильма. Сценарий — книга Нобелевского лауреата, режиссер — модная и эксцентричная, в главных ролях — разбитной секс-символ кумир миллионов и высоколобый..."),
        make("m1333", 1236733, "Элегия Хиллбилли", "Hillbilly Elegy", "2020", 7.0, "драма, биография", "Исследование темы американской мечты на примере трёх поколений одной семьи, живущих в горах Аппалачи на востоке Северной Америки."),
        make("m1334", 679924, "Патруль времени", "Predestination", "2013", 7.0, "фантастика, боевик, драма, детектив", "Будущее. Учёные создали машину времени, и с этим изобретением мир вышел на новый виток цивилизации. Благодаря изобретению появилась возможность исправлять ошибки прошлого, чтобы сделать настоящее лучше. Главный герой — полицейский времени, который уже..."),
        make("m1335", 278217, "Новый Человек-паук", "The Amazing Spider-Man", "2012", 7.0, "фантастика, боевик, приключения", "В детстве Питер Паркер был оставлен своими родителями, и поэтому воспитывался дядей и тётей. Шли годы, Питер был обычным примерным школьником, подвергался нападкам хулиганов и был влюблён в свою одноклассницу Гвен Стэйси, которая сама втайне отвечала ему..."),
        make("m1336", 456927, "Холостые выстрелы", "Mine vaganti", "2010", 7.0, "драма, мелодрама, комедия", "Члены большого и суматошного семейства Кантоне – отец, мать, в высшей степени эксцентричная тетя Лучиана, Томмасо, его сестра Элена и старший брат Антонио – собрались на торжественном обеде, чтобы отметить назначение Антонио главой семейного бизнеса...."),
        make("m1337", 409226, "Девушка, которая играла с огнем", "Flickan som lekte med elden", "2009", 7.0, "боевик, триллер, драма, криминал, детектив", "Поздно вечером в своей квартире застрелены журналист и его подруга — люди, изучавшие каналы поставки в Швецию секс-рабынь из Восточной Европы. Среди клиентов малопочтенного бизнеса замечены представители властных структур. Кажется очевидным, каким кругам..."),
        make("m1338", 400906, "Неудачники", "Micmacs à tire-larigot", "2009", 7.0, "боевик, комедия, криминал", "Базилю не везет по жизни. То он чуть не погибает от шальной пули, то становится бездомным, то однажды с такими же «счастливчиками» как и он сам начинает бороться за справедливость. И с кем бороться - с крупнейшими в стране производителями оружия. Но, кто..."),
        make("m1339", 400599, "Джонни Д.", "Public Enemies", "2009", 7.0, "драма, криминал, биография, история", "Америка, 1930-е годы. Дерзкие нападения сделали Джона Диллинджера героем всех угнетённых и главной мишенью для лучшего агента Мелвина Первиса и директора Бюро расследований Джона Эдгара Гувера. Никто не мог остановить банду Диллинджера. Ни одна тюрьма не..."),
        make("m1340", 410024, "Сити 24", "Er shi si cheng ji", "2008", 7.0, "документальный, драма", "Городские власти решают снести старый завод в Чэнду, чтобы на его месте построить новый элитный жилой комплекс «Сити 24». В центре повествования – представители трех разных поколений: немолодые рабочие, отправленные в связи с закрытием завода на пенсию,..."),
        make("m1341", 266758, "Арн: Рыцарь-тамплиер", "Arn: Tempelriddaren", "2007", 7.0, "боевик, драма, мелодрама, военный", "Арн, сын высокопоставленного шведского дворянина, заканчивает свое монастырское обучение и, в наказание за свою запретную любовь, отправляется в Священные Земли в качестве рыцаря-тамплиера. Там ему суждено принять участие в битве при Хатине и других..."),
        make("m1342", 64451, "Ноэль", "Noel", "2004", 7.0, "драма", "Рождество в Нью-Йорке - самое замечательное время года. По всему городу зажигаются тысячи рождественских елок, которые создают ощущение покоя и счастья. Однако для некоторых людей этого мало, они ждут чего-то невероятного, волшебного, чтобы отвлечься от..."),
        make("m1343", 694, "Рай", "Heaven", "2001", 7.0, "триллер, драма, мелодрама, криминал", "У Филиппы погибает муж, но полиция, похоже, не собирается искать виновных. Женщина решает взять правосудие в свои руки, но в результате погибают невинные люди, а она сама оказывается в тюрьме. Но, как оказалось, это не конец жизни, а начало новых..."),
        make("m1344", 827, "Любовь зла", "Shallow Hal", "2001", 7.0, "фэнтези, драма, мелодрама, комедия", "Для Хэла Ларсена начать длительные отношения с девушкой очень сложно, причем, виновата в этом даже не его не самая презентабельная внешность, а собственные чересчур завышенные запросы. Но жизнь Хэла меняется после неожиданной встречи в лифте - его..."),
        make("m1345", 617, "Бойлерная", "Boiler Room", "2000", 7.0, "драма, криминал", "Устав от несправедливой жизни, сын судьи Сет Дэвис бросает колледж и открывает в своей квартире подпольное казино. Однажды один из клиентов предлагает парню работу в брокерской фирме, где за месяц можно заработать больше, чем за год работы его казино. Сет..."),
        make("m1346", 885, "Вундеркинды", "Wonder Boys", "2000", 7.0, "драма, комедия", "Неоконченный роман, угнанная машина, убитая собака и распавшийся брак - вот лишь некоторые из неприятностей, наслоившихся друг на друга в истории о многообещающих начинаниях, которые пошли наперекосяк. Во время одного сумасшедшего уик-энда профессор Грэйди..."),
        make("m1347", 834, "Мелкие мошенники", "Small Time Crooks", "2000", 7.0, "комедия, криминал", "Мойщик посуды по профессии, а в душе аферист и мелкий воришка Рэй задумывает невероятную авантюру. Вместе с женой Фрэнсис и компанией таких же, как он сам, «деловых людей» он решается прокопать подземный тоннель и ограбить банк. Для прикрытия этой операции..."),
        make("m1348", 8438, "Звонок", "Ringu", "1998", 7.0, "ужасы, триллер, детектив", "Молодая репортер расследует загадочное суеверие о смертоносной видеокассете. В доме того, кто её посмотрит, сначала раздается странный телефонный звонок, а позже человек умирает. После того как такой же смертью умирает её племянница, женщина сама смотрит..."),
        make("m1349", 64178, "Покажи мне любовь", "Fucking Åmål", "1998", 7.0, "драма, мелодрама, комедия", "«Fucking» Омоль - маленький провинциальный городок в Швеции, где живут наши герои. Красавица Элин - самая популярная девочка школы. Ходят слухи, что она уже переспала со всеми парнями... В красавицу одновременно влюблены симпатичный, застенчивый мальчик..."),
        make("m1350", 23310, "Шпионка Хэрриэт", "Harriet the Spy", "1996", 7.0, "драма, комедия, семейный", "Хорошо, когда с детства знаешь, кем быть. А у шестиклассницы Хэрриэт уже есть профессия. Она шпионка. Хочет увидеть всё, и всё записать в свой блокнот. Главное - не попадаться! Ни в коем случае! Но уж если попадёшься - тогда держись. Держись до последнего!"),
        make("m1351", 5332, "Багровый прилив", "Crimson Tide", "1995", 7.0, "боевик, триллер, драма, военный", "В мире есть три самых могущественных человека - президент России, президент США и капитан атомной подводной лодки, несущей на своем борту смертоносное ядерное оружие. Но на любой войне случаются моменты, когда от выполнения приказа зависит судьба всего..."),
        make("m1352", 54264, "Клубничное и шоколадное", "Fresa y chocolate", "1993", 7.0, "драма, мелодрама, комедия", "Действие происходит на социалистической Кубе, где народ все еще наслаждается прелестями режима. Член молодежного коммунистического союза простой и недалекий парень Давид познакомился с гомосексуалистом Диего, настроенным против системы увлекающимся..."),
        make("m1353", 5460719, "Финикийская схема", "The Phoenician Scheme", "2025", 6.9, "драма, комедия, криминал", "1950 год, где-то на Ближнем Востоке. Экстравагантный магнат Жа-Жа Корда переживает череду покушений и затевает грандиозный трансконтинентальный проект «Финикийская схема». В стремлении защитить свою империю, Корда назначает единственной наследницей дочь..."),
        make("m1354", 10355286, "Обсессия", "Obsession", "2025", 6.9, "ужасы", "Беар давно влюблён в красавицу Никки, с которой они дружат ещё со школы. Парень опасается, что безнадёжно застрял во френдзоне, и никак не может решиться на признание. Однажды в магазине эзотерики он находит странную безделушку — волшебную палочку, которая..."),
        make("m1355", 4860047, "Химера", "La chimera", "2023", 6.9, "драма, мелодрама, комедия, приключения", "1980-е, Италия. Вернувшись в город своих воспоминаний, молодой британский археолог Артур встречает банду кладоискателей и оказывается втянут в незаконный оборот древних находок. Пока друзья Артура используют его особый дар с целью разбогатеть, сам он ищет..."),
        make("m1356", 1332827, "Точка кипения", "Boiling Point", "2020", 6.9, "триллер, драма", "В самый оживленный вечер года в популярном ресторане Лондона шеф-повар Энди Джонс рвет и мечет, а его команда балансирует на острие ножа. Вдобавок к ним приходит проверка, наносит визит ресторанный критик, а инвестор требует возврата вложенных денег...."),
        make("m1357", 1236567, "Девушка, подающая надежды", "Promising Young Woman", "2020", 6.9, "триллер, драма, криминал", "Когда-то Кассандра училась в университете и подавала большие надежды, но теперь живёт с родителями и работает в кофейне. Девушка скрывает от близких, что по вечерам посещает бары и другие увеселительные заведения, где, притворяясь сильно пьяной, ведёт..."),
        make("m1358", 1179555, "Взаперти", "Run", "2020", 6.9, "триллер, драма, детектив", "Гиперзаботливая мать-одиночка Диана Шерман воспитывает дочь Хлою в полной изоляции, контролируя каждый её шаг. Та прикована к инвалидному креслу, принимает множество таблеток, обучается дома и не общается со сверстниками. Разумеется, Хлоя растет наивной..."),
        make("m1359", 893916, "Американская милашка", "American Honey", "2016", 6.9, "драма, мелодрама", "18-летняя Стар никогда не покидала родного городка. Влюбившись с первого взгляда в парня из проезжавшего мимо микроавтобуса, она, не долго думая, отправляется колесить по Среднему Западу в компании таких же неприкаянных подростков, продающих подписку на..."),
        make("m1360", 771227, "История дельфина 2", "Dolphin Tale 2", "2014", 6.9, "драма, семейный", "Прошло несколько лет после событий, описываемых в первом фильме. Суррогатная мать Уинтер, старая дельфиниха по имени Панама, скончалась. В итоге Уинтер осталась одна, а по законам Министерства сельского хозяйства США дельфинов нельзя содержать по одному...."),
        make("m1361", 590430, "Доля ангелов", "The Angels' Share", "2012", 6.9, "драма, комедия, криминал", "Глазго. Молодой отец семейства Робби хочет навсегда расстаться со своим криминальным прошлым, но у него ничего не получается. В очередном деле Робби удается избежать тюрьмы, но его отправляют на принудительные работы. Ему и его новым товарищам Рино,..."),
        make("m1362", 463695, "Любовь и другие лекарства", "Love & Other Drugs", "2010", 6.9, "драма, мелодрама, комедия", "Девушка широких взглядов Мэгги встречает мужчину своей мечты в лице обаятельного продавца виагры, Джейми. Они начинают легкую интрижку, но оказывается, что надвигающаяся трагедия переворачивает их жизни. Но между Мэгги и Джейми существует особая «химия»,..."),
        make("m1363", 103366, "Дитя", "L'enfant", "2005", 6.9, "драма, мелодрама, криминал", "У 20-летнего Бруно и 18-летней Сони недавно родился сын Джимми. Для ухода за малышом нужны деньги, а молодая пара едва сводит концы с концами, живя на крохотное пособие Сони и редкие заработки Бруно, промышляющего мелким воровством. И вот однажды,..."),
        make("m1364", 613, "Блэйд 2", "Blade II", "2002", 6.9, "ужасы, боевик, триллер, фэнтези", "Мир вампиров в ужасе от появления новой расы суперкровососов. Именно благодаря этому легендарный Блэйд и его учитель Уистлер вынуждены объединиться со своими кровными врагами - Кровавой Стаей, элитным отрядом вампиров-воинов."),
        make("m1365", 837, "Паук", "Spider", "2002", 6.9, "триллер, драма", "Проведя 20 лет в доме для умалишенных, странный и нелюдимый Деннис Клег возвращается в мрачные закоулки Ист-Энда, где прошло его детство. Словно паук, он рыщет по паутине воспоминаний, опутавшей его больной разум, заново переживая боль и страх, ставшие его..."),
        make("m1366", 700, "Яма", "The Hole", "2001", 6.9, "триллер, драма, детектив", "Четверо студентов престижной английской школы решили устроить особенную вечеринку и выбрали для этого бункер времен войны. Бросив вызов родителям, школе, обыденной жизни и самим себе, они спускаются в зловещие катакомбы, чтобы подвергнуть свой разум, свои..."),
        make("m1367", 735, "Блондинка в законе", "Legally Blonde", "2001", 6.9, "мелодрама, комедия", "Эль Вудс — красавица, президент университетского женского клуба, носит звание «Мисс Июнь», но главное, она — натуральная блондинка. Ее бойфрэнд — лучший парень университета, и единственное, о чем она мечтает — это стать миссис Уорнер Хантингтон III. Но..."),
        make("m1368", 8177, "Пик Данте", "Dante's Peak", "1997", 6.9, "боевик, триллер, приключения", "Ученый-вулканолог Гарри Далтон, потерявший жену во время извержения вулкана, отправляется на Пик Данте, в маленький городок, расположенный на северо-западном побережье, для того, чтобы заняться там рутинной работой - исследованием сейсмической ситуации...."),
        make("m1369", 35711, "Освободите Вилли 3: Спасение", "Free Willy 3: The Rescue", "1997", 6.9, "драма, приключения, семейный", "Однажды китобой, занимющийся незаконным промыслом, решает взять с собой в море малолетнего сына, чтобы научить его `искусству` убивать китов. Но судьба распорядилась иначе — он сам становится объектом охоты кита-убийцы. Лишь дружба мальчика с косаткой..."),
        make("m1370", 2276, "Цвет ночи", "Color of Night", "1994", 6.9, "триллер, драма, мелодрама, детектив", "Брюс Уиллис в роли нью-йоркского психолога, потерявшего пациентку - она выбросилась в окно прямо во время сеанса. Чтобы прийти в себя, он едет в Лос-Анджелес к своему другу, с которым они вместе учились. Там он присутствует на групповом сеансе..."),
        make("m1371", 11078, "Эпоха невинности", "The Age of Innocence", "1993", 6.9, "драма, мелодрама", "Романтическая история показывает великолепие и лицемерие высшего света конца 70-х годов 19-го века. Ньюлэнд Арчер - преуспевающий адвокат, в глубине души желающий настоящей страсти в своем обыденном существовании. Помолвка с милой и благовоспитанной Мэй..."),
        make("m1372", 1725, "Робин Гуд: Мужчины в трико", "Robin Hood: Men in Tights", "1993", 6.9, "мюзикл, мелодрама, комедия, приключения", "Робин и его компания в трико, срывая с себя регалии вместе со штанами, должны свергнуть злобного принца Джона и найти ключ к сердцу прекрасной девы Мэриан и к поясу верности."),
        make("m1373", 2616, "Чёрный дождь", "Black Rain", "1989", 6.9, "боевик, триллер, драма, криминал", "В руки двух нью-йоркских полицейских попадает безжалостный убийца, член якудза. Партнеры эскортируют преступника в Осаку, где его ждет суд, но на японской земле злодею удаётся скрыться. Копы вместе с японским детективом бросаются на его поиски и..."),
        make("m1374", 10114, "Свидание", "The Appointment", "1969", 6.9, "драма, мелодрама", "Известный римский адвокат Федерико Фенди женат на красавице Карле. Однако у него есть основания предполагать, что Карла - элитная проститутка. Федерико прикладывает все усилия, чтобы установить истину..."),
        make("m1375", 7010, "Фантастическое путешествие", "Fantastic Voyage", "1966", 6.9, "фантастика, приключения", "Жизнь ученого в опасности. Спасти его может только хирургическое вмешательство. Но обычная операция на мозге вряд ли приведет к какому-то положительному результату. И потому специальная подводная лодка с экипажем из врачей-ученых уменьшается до размеров..."),
        make("m1376", 3337, "Дружеское увещевание", "Friendly Persuasion", "1956", 6.9, "драма, мелодрама, семейный, вестерн, военный", "Южная Индиана, 1862 год. Трогательная история о семействе квакеров, живущем на ферме: глава - Джесс, его жена Элайза и трое детей - старший сын Джошуа, средняя дочь Мэтти и малыш Джесс. Эта замечательная семья всю неделю трудится на своей ферме, а по..."),
        make("m1377", 5453069, "Мелочи жизни", "Small Things Like These", "2024", 6.8, "драма", "Ирландия, 1985 год. Накануне Рождества скромный угольщик и преданный отец семейства Билл Ферлонг случайно становится свидетелем ужасающих событий за стенами местного католического монастыря. В поисках справедливости ему приходится столкнуться с..."),
        make("m1378", 1048873, "Зона интересов", "The Zone of Interest", "2023", 6.8, "драма, биография, история", "Рудольф Хёсс работает комендантом концентрационного лагеря Освенцим. В нескольких метрах от его работы стоит его дом с просторным участком: небольшой бассейн, беседка, ухоженные лужайки, огород и даже оранжерея — его жена много времени уделяет ландшафтному..."),
        make("m1379", 587092, "Парни в лодке", "The Boys in the Boat", "2023", 6.8, "спорт, биография, драма", "История команды гребцов-аутсайдеров из Вашингтонского университета, которые отправляются на Олимпийские игры 1936 года в Берлин."),
        make("m1380", 468373, "Анчартед: На картах не значится", "Uncharted", "2022", 6.8, "приключения, боевик", "Нейтан Дрейк не видел старшего брата Сэма 15 лет, с тех пор как тот сбежал из сиротского приюта. Парень работает барменом и промышляет мелким воровством, когда на него выходит Виктор Салливан по прозвищу Салли и предлагает отправиться на поиски давно..."),
        make("m1381", 1400767, "Сирано", "Cyrano", "2021", 6.8, "мюзикл, драма, мелодрама", "Сирано де Бержерак — человек, опередивший свое время — одинаково искусен в словесных и фехтовальных поединках. Убежденный в том, что изъяны внешности делают его недостойным любви преданной подруги, блистательной Роксаны, он не рискует открыть ей свои..."),
        make("m1382", 462059, "Круиз по джунглям", "Jungle Cruise", "2021", 6.8, "приключения, комедия, фэнтези", "Хитростью и немалой сноровкой раздобыв бесценную карту верховьев Амазонки, бойкая археолог Лили Хоутон отправляется в экспедицию, чтобы найти волшебное дерево, цветок которого — согласно легенде — обладает невероятными целебными свойствами. Прихватив с..."),
        make("m1383", 92928, "Джаз в летний день", "Jazz on a Summer's Day", "2020", 6.8, "мюзикл", "Джаз в летний день (2020) — мюзикл."),
        make("m1384", 1102923, "Джуди", "Judy", "2019", 6.8, "биография, драма, мелодрама", "Зимой 1968 года Джуди Гарленд приезжает в Лондон, чтобы дать серию концертов в клубе «The Talk of the Town». После славы «Волшебника страны Оз» прошло 30 лет, но если и ослаб голос Джуди, характер и воля к жизни только окрепли. Хотя за плечами легендарной..."),
        make("m1385", 645291, "Принцесса Монако", "Grace of Monaco", "2014", 6.8, "драма, мелодрама, биография", "Весь Голливуд лежал у ее ног – роскошные виллы, oскаровские приемы и шикарные мужчины, но она выбрала королевский дворец, аристократические балы и благородного принца из маленькой страны недалеко от Франции. Она была королевой Голливуда, но предпочла стать..."),
        make("m1386", 661173, "Гонка 2", "Race 2", "2013", 6.8, "боевик", "Гонка 2 (2013) — боевик."),
        make("m1387", 566387, "21 и больше", "21 & Over", "2013", 6.8, "комедия", "21 и больше (2013) — комедия."),
        make("m1388", 596318, "Невероятное путешествие мистера Спивета", "The Young and Prodigious T. S. Spivet", "2013", 6.8, "приключения", "Невероятное путешествие мистера Спивета (2013) — приключения."),
        make("m1389", 507818, "Код доступа «Кейптаун»", "Safe House", "2012", 6.8, "боевик, триллер", "Мэтт мечтает со своей невестой переехать в Париж. Но она не знает, что уже год он работает на ЦРУ. Легендарный агент ЦРУ Фрост владеет секретной информацией. Но он вышел из-под контроля, и теперь его главное правило: «не доверяй никому – тебя предаст..."),
        make("m1390", 494938, "Закон доблести", "Act of Valor", "2012", 6.8, "боевик", "Закон доблести (2012) — боевик."),
        make("m1391", 496888, "Напролом", "Lockout", "2012", 6.8, "боевик", "Напролом (2012) — боевик."),
        make("m1392", 77894, "Три балбеса", "The Three Stooges", "2012", 6.8, "комедия", "Три балбеса (2012) — комедия."),
        make("m1393", 484437, "Фортуна Вегаса", "Lay the Favorite", "2012", 6.8, "комедия", "Фортуна Вегаса (2012) — комедия."),
        make("m1394", 684069, "Симпсоны: Мучительная продлёнка", "The Longest Daycare", "2012", 6.8, "комедия", "Симпсоны: Мучительная продлёнка (2012) — комедия."),
        make("m1395", 572299, "Агент под прикрытием", "So Undercover", "2012", 6.8, "комедия", "Агент под прикрытием (2012) — комедия."),
        make("m1396", 521607, "Универсальный солдат 4", "Universal Soldier: Day of Reckoning", "2012", 6.8, "фантастика", "Универсальный солдат 4 (2012) — фантастика."),
        make("m1397", 468996, "Странная жизнь Тимоти Грина", "The Odd Life of Timothy Green", "2012", 6.8, "фэнтези", "Странная жизнь Тимоти Грина (2012) — фэнтези."),
        make("m1398", 576451, "Шаг вперёд 4", "Step Up Revolution", "2012", 6.8, "криминал", "Шаг вперёд 4 (2012) — криминал."),
        make("m1399", 630647, "Корпорация «Святые моторы»", "Holy Motors", "2012", 6.8, "драма", "Корпорация «Святые моторы» (2012) — драма."),
        make("m1400", 467086, "Игры киллеров", "Assassination Games", "2011", 6.8, "боевик", "Игры киллеров (2011) — боевик."),
        make("m1401", 573640, "Долина волков: Палестина", "Valley of the Wolves: Palestine", "2011", 6.8, "боевик", "Долина волков: Палестина (2011) — боевик."),
        make("m1402", 463693, "Большой год", "The Big Year", "2011", 6.8, "комедия", "Большой год (2011) — комедия."),
        make("m1403", 449237, "Пираты II: Месть Стагнетти", "Pirates II: Stagnetti's Revenge", "2011", 6.8, "комедия", "Пираты II: Месть Стагнетти (2011) — комедия."),
        make("m1404", 568374, "Киллер Джо", "Killer Joe", "2011", 6.8, "комедия", "Киллер Джо (2011) — комедия."),
        make("m1405", 506456, "Примите этот вальс", "Take This Waltz", "2011", 6.8, "комедия", "Примите этот вальс (2011) — комедия."),
        make("m1406", 484474, "Однажды в Ирландии", "The Guard", "2011", 6.8, "комедия", "Однажды в Ирландии (2011) — комедия."),
        make("m1407", 472365, "Крошка из Беверли-Хиллз 2", "Beverly Hills Chihuahua 2", "2011", 6.8, "комедия", "Крошка из Беверли-Хиллз 2 (2011) — комедия."),
        make("m1408", 565923, "Берни", "Bernie", "2011", 6.8, "комедия", "Берни (2011) — комедия."),
        make("m1409", 588786, "Бункер", "The Hidden Face", "2011", 6.8, "триллер", "Бункер (2011) — триллер."),
        make("m1410", 571324, "Аполлон 18", "Apollo 18", "2011", 6.8, "триллер", "Аполлон 18 (2011) — триллер."),
        make("m1411", 542234, "Волшебные покровители: Повзрослей, Тимми Тёрнер!", "A Fairly Odd Movie: Grow Up, Timmy Turner!", "2011", 6.8, "семейный", "Волшебные покровители: Повзрослей, Тимми Тёрнер! (2011) — семейный."),
        make("m1412", 497015, "Проповедник с пулемётом", "Machine Gun Preacher", "2011", 6.8, "драма", "Проповедник с пулемётом (2011) — драма."),
        make("m1413", 503035, "Сноска", "Footnote", "2011", 6.8, "драма", "Сноска (2011) — драма."),
        make("m1414", 178586, "Воздух, которым я дышу", "The Air I Breathe", "2011", 6.8, "драма", "Воздух, которым я дышу (2011) — драма."),
        make("m1415", 571337, "Как сумасшедший", "Like Crazy", "2011", 6.8, "драма", "Как сумасшедший (2011) — драма."),
        make("m1416", 426001, "Соломенные псы", "Соломенные псы", "2011", 6.8, "драма", "Соломенные псы (2011) — драма."),
        make("m1417", 505776, "Женщина из пятого округа", "The Woman in the Fifth", "2011", 6.8, "драма", "Женщина из пятого округа (2011) — драма."),
        make("m1418", 566559, "Подпольное детство", "Clandestine Childhood", "2011", 6.8, "драма", "Подпольное детство (2011) — драма."),
        make("m1419", 506133, "Успеть за 30 минут", "30 Minutes or Less", "2011", 6.8, "детектив", "Успеть за 30 минут (2011) — детектив."),
        make("m1420", 467127, "Пина", "Pina", "2011", 6.8, "мюзикл", "Пина (2011) — мюзикл."),
        make("m1421", 462963, "Сделано в Дагенхэме", "Made in Dagenham", "2010", 6.8, "комедия", "Сделано в Дагенхэме (2010) — комедия."),
        make("m1422", 61803, "Жандарм в Нью-Йорке", "Gendarme in New York", "2010", 6.8, "комедия", "Жандарм в Нью-Йорке (2010) — комедия."),
        make("m1423", 477977, "Супер", "Супер", "2010", 6.8, "комедия", "Супер (2010) — комедия."),
        make("m1424", 463782, "Криминальная фишка от Генри", "Криминальная фишка от Генри", "2010", 6.8, "комедия", "Криминальная фишка от Генри (2010) — комедия."),
        make("m1425", 406397, "Зубная фея", "Tooth Fairy", "2010", 6.8, "комедия", "Зубная фея (2010) — комедия."),
        make("m1426", 33809, "Зази в метро", "Zazie in the Metro", "2010", 6.8, "комедия", "Зази в метро (2010) — комедия."),
        make("m1427", 446200, "Рамона и Бизус", "Ramona and Beezus", "2010", 6.8, "комедия", "Рамона и Бизус (2010) — комедия."),
        make("m1428", 503228, "Чистый лист", "My Afternoons with Margueritte", "2010", 6.8, "комедия", "Чистый лист (2010) — комедия."),
        make("m1429", 497301, "Союз зверей", "Animals United", "2010", 6.8, "семейный", "Союз зверей (2010) — семейный."),
        make("m1430", 458233, "Моя ужасная няня 2", "Nanny McPhee and the Big Bang", "2010", 6.8, "семейный", "Моя ужасная няня 2 (2010) — семейный."),
        make("m1431", 404232, "Всё самое лучшее", "All Good Things", "2010", 6.8, "криминал", "Всё самое лучшее (2010) — криминал."),
        make("m1432", 454272, "В компании мужчин", "The Company Men", "2010", 6.8, "драма", "В компании мужчин (2010) — драма."),
        make("m1433", 432996, "Генсбур. Любовь хулигана", "Gainsbourg", "2010", 6.8, "драма", "Генсбур. Любовь хулигана (2010) — драма."),
        make("m1434", 404187, "Я и Орсон Уэллс", "Me and Orson Welles", "2010", 6.8, "драма", "Я и Орсон Уэллс (2010) — драма."),
        make("m1435", 430571, "Душевная кухня", "Soul Kitchen", "2010", 6.8, "драма", "Душевная кухня (2010) — драма."),
        make("m1436", 464222, "Аджами", "Ajami", "2010", 6.8, "драма", "Аджами (2010) — драма."),
        make("m1437", 462848, "Ещё один год", "Another Year", "2010", 6.8, "драма", "Ещё один год (2010) — драма."),
        make("m1438", 437374, "Забери мою душу", "My Soul to Take", "2010", 6.8, "детектив", "Забери мою душу (2010) — детектив."),
        make("m1439", 451277, "И наступит тьма", "And Soon the Darkness", "2010", 6.8, "детектив", "И наступит тьма (2010) — детектив."),
        make("m1440", 309500, "Ранэвэйс", "The Runaways", "2010", 6.8, "биография", "Ранэвэйс (2010) — биография."),
        make("m1441", 463694, "Землетрясение", "Aftershock", "2010", 6.8, "история", "Землетрясение (2010) — история."),
        make("m1442", 80309, "Белая мгла", "Whiteout", "2009", 6.8, "боевик", "Белая мгла (2009) — боевик."),
        make("m1443", 278204, "Пришельцы на чердаке", "Aliens in the Attic", "2009", 6.8, "фантастика", "Пришельцы на чердаке (2009) — фантастика."),
        make("m1444", 261182, "Жизнь за гранью", "After.Life", "2009", 6.8, "триллер", "Жизнь за гранью (2009) — триллер."),
        make("m1445", 406333, "Последняя надежда человечества", "Against the Dark", "2009", 6.8, "триллер", "Последняя надежда человечества (2009) — триллер."),
        make("m1446", 263984, "Призраки в Коннектикуте", "The Haunting in Connecticut", "2009", 6.8, "ужасы", "Призраки в Коннектикуте (2009) — ужасы."),
        make("m1447", 462582, "Переменная облачность", "Partly Cloudy", "2009", 6.8, "семейный", "Переменная облачность (2009) — семейный."),
        make("m1448", 404175, "Пределы контроля", "The Limits of Control", "2009", 6.8, "криминал", "Пределы контроля (2009) — криминал."),
        make("m1449", 309416, "Графиня", "The Countess", "2009", 6.8, "биография", "Графиня (2009) — биография."),
        make("m1450", 325464, "На трезвую голову", "Swing Vote", "2008", 6.8, "комедия", "На трезвую голову (2008) — комедия."),
        make("m1451", 264006, "Крабат. Ученик колдуна", "Krabat", "2008", 6.8, "фэнтези", "Крабат. Ученик колдуна (2008) — фэнтези."),
        make("m1452", 281236, "Остров Ним", "Nim's Island", "2008", 6.8, "фэнтези", "Остров Ним (2008) — фэнтези."),
        make("m1453", 278359, "Седьмой", "CJ7", "2008", 6.8, "семейный", "Седьмой (2008) — семейный."),
        make("m1454", 385274, "Кадиллак Рекордс", "Cadillac Records", "2008", 6.8, "биография", "Кадиллак Рекордс (2008) — биография."),
        make("m1455", 263310, "Северная стена", "North Face", "2008", 6.8, "биография", "Северная стена (2008) — биография."),
        make("m1456", 278225, "Ночи в Роданте", "Nights in Rodanthe", "2008", 6.8, "мелодрама", "Ночи в Роданте (2008) — мелодрама."),
        make("m1457", 427896, "Мыс №7", "Cape No. 7", "2008", 6.8, "мюзикл", "Мыс №7 (2008) — мюзикл."),
        make("m1458", 195392, "Жизнь и смерть Бобби Зи", "The Death and Life of Bobby Z", "2007", 6.8, "боевик", "Жизнь и смерть Бобби Зи (2007) — боевик."),
        make("m1459", 263347, "Та-ра-рам-пам", "Ta Ra Rum Pum", "2007", 6.8, "семейный", "Та-ра-рам-пам (2007) — семейный."),
        make("m1460", 104903, "Декабрьские мальчики", "December Boys", "2007", 6.8, "драма", "Декабрьские мальчики (2007) — драма."),
        make("m1461", 268709, "Водяные лилии", "Water Lilies", "2007", 6.8, "драма", "Водяные лилии (2007) — драма."),
        make("m1462", 258689, "Просто вместе", "Hunting and Gathering", "2007", 6.8, "мелодрама", "Просто вместе (2007) — мелодрама."),
        make("m1463", 261051, "Жизнь по Джейн Остин", "The Jane Austen Book Club", "2007", 6.8, "мелодрама", "Жизнь по Джейн Остин (2007) — мелодрама."),
        make("m1464", 104920, "Громобой", "Stormbreaker", "2006", 6.8, "боевик", "Громобой (2006) — боевик."),
        make("m1465", 81917, "Признайте меня виновным", "Find Me Guilty", "2006", 6.8, "комедия", "Признайте меня виновным (2006) — комедия."),
        make("m1466", 78410, "Лохматый папа", "The Shaggy Dog", "2006", 6.8, "фэнтези", "Лохматый папа (2006) — фэнтези."),
        make("m1467", 22936, "Не говори никому", "Tell No One", "2006", 6.8, "криминал", "Не говори никому (2006) — криминал."),
        make("m1468", 87712, "Реальные девчонки", "Реальные девчонки", "2006", 6.8, "драма", "Реальные девчонки (2006) — драма."),
        make("m1469", 103156, "Эскадрилья «Лафайет»", "Flyboys", "2006", 6.8, "военный", "Эскадрилья «Лафайет» (2006) — военный."),
        make("m1470", 271684, "Кричащие", "Screamers", "2006", 6.8, "военный", "Кричащие (2006) — военный."),
        make("m1471", 102141, "Вторжение", "Breaking and Entering", "2006", 6.8, "мелодрама", "Вторжение (2006) — мелодрама."),
        make("m1472", 88190, "Кэнди", "Candy", "2006", 6.8, "мелодрама", "Кэнди (2006) — мелодрама."),
        make("m1473", 77538, "Синоптик", "The Weather Man", "2005", 6.8, "комедия", "Синоптик (2005) — комедия."),
        make("m1474", 270494, "Король и шут", "The King and the Clown", "2005", 6.8, "драма", "Король и шут (2005) — драма."),
        make("m1475", 77466, "Больше, чем любовь", "Больше, чем любовь", "2005", 6.8, "драма", "Больше, чем любовь (2005) — драма."),
        make("m1476", 81691, "Адамовы яблоки", "Adam's Apples", "2005", 6.8, "детектив", "Адамовы яблоки (2005) — детектив."),
        make("m1477", 83392, "Дневник безумной чёрной женщины", "Дневник безумной чёрной женщины", "2005", 6.8, "мелодрама", "Дневник безумной чёрной женщины (2005) — мелодрама."),
        make("m1478", 51326, "Крип", "Creep", "2004", 6.8, "ужасы", "Крип (2004) — ужасы."),
        make("m1479", 50622, "Рождение оборотня", "Ginger Snaps Back", "2004", 6.8, "ужасы", "Рождение оборотня (2004) — ужасы."),
        make("m1480", 8905, "Два брата", "Two Brothers", "2004", 6.8, "приключения", "Два брата (2004) — приключения."),
        make("m1481", 17642, "Забытое", "The Forgotten", "2004", 6.8, "детектив", "Забытое (2004) — детектив."),
        make("m1482", 81204, "Выходи за меня замуж", "Will You Marry Me?", "2004", 6.8, "мелодрама", "Выходи за меня замуж (2004) — мелодрама."),
        make("m1483", 47026, "Красота по-английски", "Stage Beauty", "2004", 6.8, "мелодрама", "Красота по-английски (2004) — мелодрама."),
        make("m1484", 2459, "Суперзвезда", "Суперзвезда", "2004", 6.8, "мелодрама", "Суперзвезда (2004) — мелодрама."),
        make("m1485", 4299, "Грязные танцы 2: Гаванские ночи", "Грязные танцы 2: Гаванские ночи", "2004", 6.8, "мелодрама", "Грязные танцы 2: Гаванские ночи (2004) — мелодрама."),
        make("m1486", 86198, "9 песен", "9 Songs", "2004", 6.8, "мелодрама", "9 песен (2004) — мелодрама."),
        make("m1487", 60182, "Зеленые мясники", "De grønne slagtere", "2003", 6.8, "драма, комедия", "Приятели Бьерне и Свен работают в мясном магазине. У Свена большие амбиции: слишком долго он подчинялся другим людям. Бьерне же равнодушен ко всему, лишь девушка по имени Астрид привлекает его внимание. Чтобы избавиться от злобного хозяина Хольгера, друзья..."),
        make("m1488", 48809, "Щепотка перца", "A Touch of Spice", "2003", 6.8, "комедия", "Щепотка перца (2003) — комедия."),
        make("m1489", 8032, "Моя жизнь без меня", "My Life Without Me", "2003", 6.8, "драма", "Моя жизнь без меня (2003) — драма."),
        make("m1490", 6787, "Девочки из календаря", "Calendar Girls", "2003", 6.8, "драма", "Девочки из календаря (2003) — драма."),
        make("m1491", 8067, "Радио", "Radio", "2003", 6.8, "драма", "Радио (2003) — драма."),
        make("m1492", 65922, "История двух сестёр", "A Tale of Two Sisters", "2003", 6.8, "детектив", "История двух сестёр (2003) — детектив."),
        make("m1493", 3979, "Уондерленд", "Wonderland", "2003", 6.8, "биография", "Уондерленд (2003) — биография."),
        make("m1494", 46979, "Реконструкция", "Reconstruction", "2003", 6.8, "мелодрама", "Реконструкция (2003) — мелодрама."),
        make("m1495", 8111, "Стрекоза", "Dragonfly", "2002", 6.8, "фантастика", "Стрекоза (2002) — фантастика."),
        make("m1496", 20787, "Атака пауков", "Атака пауков", "2002", 6.8, "фантастика", "Атака пауков (2002) — фантастика."),
        make("m1497", 9432, "Любит — не любит", "He Loves Me... He Loves Me Not", "2002", 6.8, "драма", "Любит — не любит (2002) — драма."),
        make("m1498", 63735, "Сумеречный самурай", "The Twilight Samurai", "2002", 6.8, "драма", "Сумеречный самурай (2002) — драма."),
        make("m1499", 794, "Тихий американец", "The Quiet American", "2002", 6.8, "детектив", "Тихий американец (2002) — детектив."),
        make("m1500", 574, "15 минут славы", "15 Minutes", "2001", 6.8, "боевик", "15 минут славы (2001) — боевик."),
        make("m1501", 699, "Сын невесты", "Son of the Bride", "2001", 6.8, "комедия", "Сын невесты (2001) — комедия."),
        make("m1502", 721, "Ничего себе поездочка", "Joy Ride", "2001", 6.8, "триллер", "Ничего себе поездочка (2001) — триллер."),
        make("m1503", 18109, "День святого Валентина", "Valentine", "2001", 6.8, "ужасы", "День святого Валентина (2001) — ужасы."),
        make("m1504", 611, "Именинница", "Birthday Girl", "2001", 6.8, "криминал", "Именинница (2001) — криминал."),
        make("m1505", 713, "Интим", "Intimacy", "2001", 6.8, "драма", "Интим (2001) — драма."),
        make("m1506", 76747, "Дождь", "Baran", "2001", 6.8, "драма", "Дождь (2001) — драма."),
        make("m1507", 38391, "Великий Медичи: рыцарь войны", "The Profession of Arms", "2001", 6.8, "история", "Великий Медичи: рыцарь войны (2001) — история."),
        make("m1508", 6815, "Черепа", "The Skulls", "2000", 6.8, "боевик", "Черепа (2000) — боевик."),
        make("m1509", 47386, "Объединённая зона безопасности", "Joint Security Area", "2000", 6.8, "триллер", "Объединённая зона безопасности (2000) — триллер."),
        make("m1510", 40619, "Спасибо за шоколад", "Merci pour le chocolat", "2000", 6.8, "драма", "Спасибо за шоколад (2000) — драма."),
        make("m1511", 679, "Дар", "The Gift", "2000", 6.8, "детектив", "Дар (2000) — детектив."),
        make("m1512", 54706, "Сто шагов", "One Hundred Steps", "2000", 6.8, "биография", "Сто шагов (2000) — биография."),
        make("m1513", 860, "Вместе", "Together", "2000", 6.8, "мелодрама", "Вместе (2000) — мелодрама."),
        make("m1514", 23616, "Король танцует", "Le Roi danse", "2000", 6.8, "мюзикл", "Король танцует (2000) — мюзикл."),
        make("m1515", 22803, "Великолепный", "Under Control", "1999", 6.8, "боевик", "Великолепный (1999) — боевик."),
        make("m1516", 16674, "200 сигарет", "200 Cigarettes", "1999", 6.8, "комедия", "200 сигарет (1999) — комедия."),
        make("m1517", 6219, "Вирус", "Virus", "1999", 6.8, "фантастика", "Вирус (1999) — фантастика."),
        make("m1518", 8246, "Король и я", "The King and I", "1999", 6.8, "семейный", "Король и я (1999) — семейный."),
        make("m1519", 50780, "Эме и Ягуар", "Aimée & Jaguar", "1999", 6.8, "драма", "Эме и Ягуар (1999) — драма."),
        make("m1520", 1656, "Послание в бутылке", "Message in a Bottle", "1999", 6.8, "драма", "Послание в бутылке (1999) — драма."),
        make("m1521", 5528, "Онегин", "Onegin", "1999", 6.8, "драма", "Онегин (1999) — драма."),
        make("m1522", 76748, "Цвет рая", "The Color of Paradise", "1999", 6.8, "драма", "Цвет рая (1999) — драма."),
        make("m1523", 13552, "Мой любимый враг", "My Best Fiend", "1999", 6.8, "биография", "Мой любимый враг (1999) — биография."),
        make("m1524", 2761, "Паутина лжи", "Random Hearts", "1999", 6.8, "мелодрама", "Паутина лжи (1999) — мелодрама."),
        make("m1525", 58524, "Любовники полярного круга", "Lovers of the Arctic Circle", "1998", 6.8, "детектив", "Любовники полярного круга (1998) — детектив."),
        make("m1526", 8349, "Красная скрипка", "The Red Violin", "1998", 6.8, "детектив", "Красная скрипка (1998) — детектив."),
        make("m1527", 15095, "Честная куртизанка", "Dangerous Beauty", "1998", 6.8, "биография", "Честная куртизанка (1998) — биография."),
        make("m1528", 59763, "Шестиструнный самурай", "Six-String Samurai", "1998", 6.8, "мюзикл", "Шестиструнный самурай (1998) — мюзикл."),
        make("m1529", 5530, "Выдуманная жизнь Эбботов", "Inventing the Abbotts", "1997", 6.8, "драма, мелодрама", "История братьев Дага и Джеси Холтов. Они — дети из среднеобеспеченной семьи, которые хотят подружиться с дочерьми богатого аристократа Ллойда Эббота. Оба вынуждены бороться за свою любовь."),
        make("m1530", 15643, "Король воздуха", "Air Bud", "1997", 6.8, "семейный", "Король воздуха (1997) — семейный."),
        make("m1531", 6491, "Принц Вэлиант", "Prince Valiant", "1997", 6.8, "мелодрама", "Принц Вэлиант (1997) — мелодрама."),
        make("m1532", 8267, "Любовь в Париже", "Love in Paris", "1997", 6.8, "мелодрама", "Любовь в Париже (1997) — мелодрама."),
        make("m1533", 26655, "Известные старые песни", "Same Old Song", "1997", 6.8, "мюзикл", "Известные старые песни (1997) — мюзикл."),
        make("m1534", 7443, "Худеющий", "Thinner", "1996", 6.8, "ужасы, фэнтези", "Адвокат Билли Хэллек, сбивший машиной цыганку, оправдывается перед судом благодаря своим связям. Но всех этих людей настигает суровая кара - страшные заклятия, превратившие жизнь каждого из них в особенный кошмар."),
        make("m1535", 6147, "Крайние меры", "Extreme Measures", "1996", 6.8, "триллер, драма, криминал, детектив", "Молодой нью-йоркский врач Гай Лютан узнает шокирующие детали о частных медицинских экспериментах своего коллеги - доктора Лоуренса Майрика и, как следствие, теряет работу. Но это не останавливает Гая в борьбе со своим могущественным противником."),
        make("m1536", 6166, "Гражданка Рут", "Citizen Ruth", "1996", 6.8, "драма, комедия", "Рут Ступс, неудачница, плывущая по течению, получает два известия: то, что она беременна (в пятый раз), и то, что ей в суде предъявлено обвинение. За закрытыми дверьми судья предлагает ей выход из создавшегося положения: если она пойдет к доктору и «уладит..."),
        make("m1537", 4869, "Мэрия", "City Hall", "1996", 6.8, "криминал", "Мэрия (1996) — криминал."),
        make("m1538", 3661, "Летите домой", "Летите домой", "1996", 6.8, "драма", "Летите домой (1996) — драма."),
        make("m1539", 2775, "Освободите Вилли 2: Новое приключение", "Free Willy 2: The Adventure Home", "1995", 6.8, "семейный", "Освободите Вилли 2: Новое приключение (1995) — семейный."),
        make("m1540", 6727, "Генри и Джун", "Henry & June", "1995", 6.8, "биография", "Генри и Джун (1995) — биография."),
        make("m1541", 13846, "Монстр", "The Monster", "1994", 6.8, "комедия", "Монстр (1994) — комедия."),
        make("m1542", 56328, "Сатанинское танго", "Sátántangó", "1994", 6.8, "драма", "Сатанинское танго (1994) — драма."),
        make("m1543", 24010, "Лиссабонская история", "Lisbon Story", "1994", 6.8, "мюзикл", "Лиссабонская история (1994) — мюзикл."),
        make("m1544", 9319, "Параллельный мир", "Параллельный мир", "1992", 6.8, "криминал", "Параллельный мир (1992) — криминал."),
        make("m1545", 20042, "Ход конём", "Knight Moves", "1992", 6.8, "криминал", "Ход конём (1992) — криминал."),
        make("m1546", 4842, "Школьные узы", "School Ties", "1992", 6.8, "драма", "Школьные узы (1992) — драма."),
        make("m1547", 32838, "Черепашки-ниндзя 2: Тайна изумрудного зелья", "Teenage Mutant Ninja Turtles II: The Secret of the Ooze", "1991", 6.8, "фантастика, боевик, комедия, приключения, семейный", "Они снова сражаются со злодеями из клана Футов и их главарем Шредером. Благодаря Эйприл О'Нил, профессору Джордану Пери и разносчику пиццы Кено черепашкам удается остановить распространение мутирующего вещества мутагена и спасти жителей Нью-Йорка от..."),
        make("m1548", 23200, "Отнесённые необыкновенной судьбой в лазурное море в августе", "Swept Away", "1991", 6.8, "комедия", "Отнесённые необыкновенной судьбой в лазурное море в августе (1991) — комедия."),
        make("m1549", 16980, "Лабиринт страстей", "Labyrinth of Passion", "1990", 6.8, "комедия", "Лабиринт страстей (1990) — комедия."),
        make("m1550", 13849, "Голос Луны", "The Voice of the Moon", "1990", 6.8, "комедия", "Голос Луны (1990) — комедия."),
        make("m1551", 15863, "Знаменитые братья Бейкеры", "The Fabulous Baker Boys", "1989", 6.8, "мюзикл", "Знаменитые братья Бейкеры (1989) — мюзикл."),
        make("m1552", 18190, "Высота «Гамбургер»", "Hamburger Hill", "1987", 6.8, "военный", "Высота «Гамбургер» (1987) — военный."),
        make("m1553", 17655, "Железный орёл", "Iron Eagle", "1986", 6.8, "боевик", "Железный орёл (1986) — боевик."),
        make("m1554", 7454, "Максимальное ускорение", "Maximum Overdrive", "1986", 6.8, "боевик", "Максимальное ускорение (1986) — боевик."),
        make("m1555", 15297, "Кинг-Конг жив", "King Kong Lives", "1986", 6.8, "боевик", "Кинг-Конг жив (1986) — боевик."),
        make("m1556", 22137, "Ночь пресмыкающихся", "Night of the Creeps", "1986", 6.8, "комедия", "Ночь пресмыкающихся (1986) — комедия.")
    ]

    private static let extraForeignMovies_4: [MediaSearchResult] = [
        make("m1557", 6597, "Абсолютные новички", "Absolute Beginners", "1986", 6.8, "мюзикл", "Абсолютные новички (1986) — мюзикл."),
        make("m1558", 39853, "Джинджер и Фред", "Ginger and Fred", "1985", 6.8, "комедия", "Джинджер и Фред (1985) — комедия."),
        make("m1559", 1734, "Невеста", "The Bride", "1985", 6.8, "история", "Невеста (1985) — история."),
        make("m1560", 2000, "Редкая отвага", "Uncommon Valor", "1983", 6.8, "военный", "Редкая отвага (1983) — военный."),
        make("m1561", 39856, "И корабль плывёт…", "And the Ship Sails On", "1983", 6.8, "военный", "И корабль плывёт… (1983) — военный."),
        make("m1562", 6251, "Ушко иголки", "Eye of the Needle", "1981", 6.8, "триллер, мелодрама, военный", "Великобритания, Вторая мировая война. Обычная домохозяйка Люси живёт на маленьком безлюдном острове. Однажды после сильного шторма она находит на берегу еле живого, но чертовски привлекательного мужчину."),
        make("m1563", 1775, "Последний отсчёт", "The Final Countdown", "1980", 6.8, "военный", "Последний отсчёт (1980) — военный."),
        make("m1564", 86298, "Тридцать шесть ступеней Шаолиня", "The 36th Chamber of Shaolin", "1980", 6.8, "история", "Тридцать шесть ступеней Шаолиня (1980) — история."),
        make("m1565", 8680, "Ураган с Навароне", "Force 10 from Navarone", "1978", 6.8, "военный", "Ураган с Навароне (1978) — военный."),
        make("m1566", 16451, "Дикие гуси", "The Wild Geese", "1978", 6.8, "военный", "Дикие гуси (1978) — военный."),
        make("m1567", 32535, "Оранжевый солдат", "Soldier of Orange", "1977", 6.8, "военный", "Оранжевый солдат (1977) — военный."),
        make("m1568", 16072, "Убийцы", "The Killers", "1964", 6.8, "триллер, драма, криминал, детектив", "Наёмные убийцы Чарли и Ли убивают бывшего автогонщика Джонни Норта. Они знают, что Норт участвовал в ограблении на миллион долларов и хотят найти этот миллион. А также их интересует вопрос, почему жертва не пыталась от них скрыться. Они узнают о прошлом..."),
        make("m1569", 1119, "Два всадника", "Two Rode Together", "1961", 6.8, "драма, вестерн", "Два всадника - это лейтенант кавалерии и шериф, без особого энтузиазма ставший его напарником в деликатной миссии: провести переговоры с индейцами, чтобы освободить давно похищенных ими белых поселенцев. Они и сами быстро попадают в плен, однако им удается..."),
        make("m1570", 5499518, "Грешники", "Sinners", "2025", 6.7, "ужасы, музыка", "1932 год. После долгих лет отсутствия близнецы Смок и Стэк возвращаются в родной городок в дельте Миссисипи. Они успели повоевать в траншеях Первой мировой, а потом стали гангстерами в Чикаго. Братья выкупают у белого расиста территорию с хозяйственными..."),
        make("m1571", 1208453, "Викрам", "Vikram", "2022", 6.7, "детектив, боевик, триллер, криминал", "Спецгруппе во главе с Амаром поручают расследовать дело о серийных убийствах. По мере продвижения расследования Амар приходит к выводу, что дело совсем не такое, каким казалось на первый взгляд."),
        make("m1572", 1118222, "Код 355", "The 355", "2022", 6.7, "триллер, боевик", "Когда сверхсекретная технология попадает в руки опасных наемников, непредсказуемая агент ЦРУ Мейс вынуждена объединиться с соперницами — крутым немецким агентом Мари, бывшей союзницей из МИ-6, передовым IT-спецом Хадижей и опытным колумбийским психологом..."),
        make("m1573", 969760, "Ламборгини: Человек-легенда", "Lamborghini: The Man Behind the Legend", "2022", 6.7, "биография, спорт, драма", "Ферруччо Ламборгини возвращается домой с полей Второй мировой. Италия находится в руинах. Но если для кого-то это трагедия, то для других возможности. Ламборгини не собирается копаться в земле, как его мама и папа. Он хочет собирать спорткары. Всю жизнь он..."),
        make("m1574", 880750, "Вулкан Ишканул", "Ixcanul", "2015", 6.7, "драма", "Мария, 17-летняя девушка из народа какчикель, живет со своими родителями на кофейной плантации у подножия действующего вулкана. Она будет выдана замуж за старшего работника на ферме. Но Марию это мало волнует, она стремится открыть для себя мир с другой..."),
        make("m1575", 672899, "Мачо и ботан 2", "22 Jump Street", "2014", 6.7, "комедия, боевик, криминал", "Офицерам Шмидту и Дженко теперь предстоит работать под прикрытием в местном колледже. Однако когда Дженко встречает родственную душу в футбольной команде, а Шмидт проникает в богемную среду, они начинают сомневаться в их товариществе..."),
        make("m1576", 432719, "Мельница и крест", "Mlyn i krzyz", "2011", 6.7, "драма, история", "Фантазию на тему судеб персонажей знаменитой картины Питера Брейгеля «Путь на Голгофу»."),
        make("m1577", 535314, "Женский источник", "La source des femmes", "2011", 6.7, "драма, комедия", "Действие фильма происходит в наше время в маленькой деревне, затерянной между Ближним востоком и северной Африкой. Под палящим солнцем женщины идут за водой к источнику, поднимаясь высоко в горы. Так было всегда. Но старинный обычай вызывает протест у..."),
        make("m1578", 259352, "Онг Бак 2: Непревзойденный", "Ong Bak 2", "2008", 6.7, "боевик", "В 1974 году по Буддийскому календарю и в 1421 году от Рождества христова влияние королевского двора Аюттаия времен правления короля Рама II, который сам был родом из этих мест, стало более могущественным, чем Сукхотаи. И оно росло с каждым днем, расширяя..."),
        make("m1579", 86859, "Выборы", "Hak se wui", "2005", 6.7, "криминал, драма, триллер", "Каждые два года старейшины самой древней гонконгской триады выбирают нового главу. Между двумя главными кандидатами возникает сильная конкуренция. Лок — фаворит, так как находится на хорошем счету у старейшин. Однако его соперник Большой Ди не остановится..."),
        make("m1580", 81777, "Вся правда о любви", "The Truth About Love", "2005", 6.7, "мелодрама, комедия", "Желая проверить верность и искренность чувств своего мужа, Элис заключает шутливое пари со своей сестрой - в День Святого Валентина она посылает ему анонимную «валентинку» с признаниями в любви, чтобы посмотреть на его реакцию. К несказанному удивлению..."),
        make("m1581", 7983, "Агент Джонни Инглиш", "Johnny English", "2003", 6.7, "боевик, комедия, приключения", "История самого некомпетентного и недалекого Британского дипломата, которого только можно представить, которого ошибочно принимают за самого знаменитого и опасного шпиона Великобритании, Джонни Инглиша. Из-за этой путаницы герой оказывается вовлеченным в..."),
        make("m1582", 2979, "Тормоз", "The Cooler", "2002", 6.7, "драма, мелодрама", "Всю жизнь Берни не везло. Причем до такой степени, что одно из казино Лас-Вегаса наняло его работать «тормозом», распространявшим свою «ауру неудачника» на самых везучих клиентов. А так как Берни задолжал казино огромную сумму, он прикован к нему крепче,..."),
        make("m1583", 756, "Свадьба в сезон дождей", "Monsoon Wedding", "2001", 6.7, "драма, мелодрама, комедия", "Героями этой истории стали представители «высшего среднего класса» современной Индии. Члены пенджабской семьи, для которой в порядке вещей стало пересечение западного стиля и старых традиций. Съезжаясь на свадьбу 24-летней Адити в Нью-Дели со всех концов..."),
        make("m1584", 36079, "Стрингер", "The Stringer", "1998", 6.7, "боевик, драма, мелодрама", "Вадик оказывается случайным свидетелем взрыва троллейбуса. Сделав видеозапись происшествия, он пытается предложить свой «сенсационный» материал западным телекомпаниям. В офисе одной из них он знакомится с Хелен и понимает, что новым поводом встречи с..."),
        make("m1585", 6901, "Похороны", "The Funeral", "1996", 6.7, "драма, криминал", "После убийства Джонни Темпио два его брата - Рэй и Чез - по законам семьи обязаны отомстить за его смерть. С упорством, свойственным итальянским мафиози, они вершат свой суд. Однако эта акция имеет трагические последствия для них самих..."),
        make("m1586", 9687, "Запекшаяся кровь", "Curdled", "1996", 6.7, "триллер, криминал, комедия", "Героиня этого фильма с детства была одержима тягой к смерти. Ее самым ярким детским впечатлением была кровь на белой скатерти - из окна выбросили человека, и мать выбежала на улицу и накрыла труп. Теперь она выросла и работает в фирме, занимающейся уборкой..."),
        make("m1587", 5878, "Эмос и Эндрю", "Amos & Andrew", "1993", 6.7, "комедия, криминал", "Эндрю Стерлинг, драматург, лауреат Пулитцеровской премии, купил себе «домик» на острове. Но сосед принял нового хозяина фешенебельного особняка за грабителя. И вызвал полицию. Но это еще не все. Здесь же, на острове, была тюрьма, где сидел один заключенный..."),
        make("m1588", 2285, "Дженнифер 8", "Jennifer Eight", "1992", 6.7, "триллер, драма, криминал, детектив", "У детектива Джона Берлина, идущего по следу серийного убийцы, нет ни улик, ни подозреваемых. И нет алиби. Уставший от напряженного ритма «каменных джунглей», приходящий в себя после неудачного брака, только излечившийся от алкоголизма лос-анжелесский..."),
        make("m1589", 1629, "Дешевый детектив", "The Cheap Detective", "1978", 6.7, "триллер, мелодрама, комедия, криминал, детектив", "Действие происходит в 1940 году в Сан-Франциско. Частный детектив Лу Пекинпа обвиняется в убийстве своего партнера, чья жена была его любовницей. Лейтенант ДиМаджио и его помощники ведут смехотворное расследование, а тут в кабинете Лу объявляется некая..."),
        make("m1590", 7587, "Робин и Мэриан", "Robin and Marian", "1976", 6.7, "драма, мелодрама, приключения", "После смерти короля Ричарда Львиное Сердце Робин Гуд и его неразлучный друг Маленький Джон возвращаются из крестовых походов в Англию, в Шервуд, где Робин встречает свою старую любовь Мэриан. Но старый шериф все еще на месте, и старая вражда разгорается..."),
        make("m1591", 17963, "Забавные приключения Дика и Джейн", "Fun with Dick and Jane", "1976", 6.7, "комедия, криминал", "Дик и Джейн были обычной американской семьей среднего класса Америки. Дик работал в крупной аэрокосмической компании, а Джейн вела хозяйство и воспитывала сына. Они только что переехали в новый дом, и вдруг Дика увольняют с работы. Новой работы он найти не..."),
        make("m1592", 16057, "Пламенеющая звезда", "Flaming Star", "1960", 6.7, "вестерн", "По замыслу сценариста, Пресли наполовину индеец (мать-индианка) и наполовину белый(отец и сводный брат). Их презирают и мучают белые. В герое Пресли говорит кровь индейца, не давая ему покоя, в нем эти корни слишком сильны. Вот Пресли и вынужден метаться..."),
        make("m1593", 7420147, "Бумажный тигр", "Paper Tiger", "2026", 6.6, "триллер, драма, криминал", "Нью-Йорк, 1986 год. Бывший коп Гарри и его брат, инженер Айзек, изо всех сил стремятся преуспеть в жизни и в итоге случайно оказываются втянуты в рискованную схему. Пытаясь проложить себе путь через опасный мир коррупции и насилия, братья вскоре попадают в..."),
        make("m1594", 5455250, "Под огнём", "Warfare", "2025", 6.6, "боевик, военный, история", "Рамади, Ирак, 19 ноября 2006 года. Ночью группа американских «морских котиков» занимает огневую позицию в одном из жилых домов, чтобы в дальнейшем прикрывать продвижение морпехов. Однако уже днём отряд подвергается нападению местных боевиков."),
        make("m1595", 1354368, "Ребел-Ридж", "Rebel Ridge", "2024", 6.6, "триллер, криминал, боевик, драма", "Бывший военный Терри Ричмонд приезжает в городок Шелби-Спрингс, чтобы успеть внести залог за своего кузена, пока того не перевели в тюрьму штата. Но местные полицейские задерживают Терри и устраивают гражданское изъятие — забирают всю его наличность по..."),
        make("m1596", 1262931, "Власть пса", "The Power of the Dog", "2021", 6.6, "драма, вестерн", "1920-е годы. Братья Фил и Джордж владеют крупнейшим ранчо Монтаны. Несмотря на родство и совместный бизнес, у них мало общего: Фил груб, не любит мыться и не упускает возможность унизить слабых, а Джордж тих, вежлив и предпочитает спокойно вести бизнес...."),
        make("m1597", 1443951, "Привет, мам", "Ni hao, li huan ying", "2021", 6.6, "комедия, фэнтези, драма", "С самого детства Сяолин доставляла маме неприятности, да и в школе училась не ахти. Решив дать родительнице хоть один повод для гордости, девушка подделывает сертификат о поступлении в вуз, но на семейных посиделках обман раскрывается, и теперь о её позоре..."),
        make("m1598", 1115099, "Красное уведомление", "Red Notice", "2021", 6.6, "боевик, комедия, криминал", "Более двух тысяч лет назад влюблённый в Клеопатру древнеримский генерал Марк Антоний подарил ей три яйца, украшенные золотом и драгоценными камнями. С тех пор эти вещицы окружали легенды, пока в начале XX века не были обнаружены две из них: теперь одно..."),
        make("m1599", 215682, "Единственный живой парень в Нью-Йорке", "The Only Living Boy in New York", "2017", 6.6, "драма", "Парень узнает, что его отец ходит на сторону. Он пытается это прекратить, но сам попадает в сети любовницы. Теперь, иcпользуя «полезные» советы соседей, он попытается завоевать ее сердце."),
        make("m1600", 667651, "Громче, чем бомбы", "Louder Than Bombs", "2015", 6.6, "драма", "Одна семья, трое мужчин и три взгляда на любимую женщину. Стареющий плейбой и добродушный отец семейства, остепенившийся насмешливый старший сын и хмурый романтичный подросток хранят свои воспоминания о матери и жене, которая тихому пригороду Нью-Йорка..."),
        make("m1601", 756410, "Операция «Мертвый снег» 2", "Død snø 2", "2014", 6.6, "ужасы, комедия, боевик", "После встречи в горах с нацистами-зомби лишь Мартину удалось добраться до цивилизации, а все его приятели погибли. Однако парень забыл о маленьком подарке от своей возлюбленной Ханны, — золотой монете, которую та нашла в старом доме. Эта монета — часть..."),
        make("m1602", 737543, "Ночь в музее: Секрет гробницы", "Night at the Museum: Secret of the Tomb", "2014", 6.6, "фэнтези, комедия, приключения, семейный", "Ночной сторож Музея естественной истории в Нью-Йорке Ларри Дэйли в отчаянии: его друзья-экспонаты начинают странно себя вести, а всё потому, что оживляющая их древнеегипетская золотая пластина разрушается. Только отец фараона Ахкменра знает тайну..."),
        make("m1603", 675649, "Штурм Белого дома", "White House Down", "2013", 6.6, "боевик", "Вашингтон. Сотрудник полиции Капитолия Джон Кейл, охраняющий спикера Палаты представителей, мечтает попасть в структуру охраны президента. Используя свои связи, он приходит вместе с дочерью-подростком Эмили в Белый дом на собеседование. И именно в этот..."),
        make("m1604", 409194, "Эволюция Борна", "The Bourne Legacy", "2012", 6.6, "боевик, триллер, приключения", "В игре всегда несколько фигур. Одна из них – Джейсон Борн, другая – совершенный агент Аарон Кросс. Их возможности безграничны. Но даже у идеального оружия бывают сбои…"),
        make("m1605", 584997, "Я объявляю войну", "La guerre est déclarée", "2011", 6.6, "драма, мелодрама", "Это история о молодой и хрупкой любви, о Джульетте и Ромео, которых внезапный удар выбрасывает из их теплого и гармоничного мира любви и нежности в жестокость хаоса. Болезнь их долгожданного сына, Адама, заставит их столкнуться с тяжелейшим испытанием и,..."),
        make("m1606", 47093, "Ромовый дневник", "The Rum Diary", "2010", 6.6, "драма, комедия, приключения", "1960-й год. Талантливый журналист Пол Кэмп, которого достала лживая глянцевая жизнь Нью-Йорка, бросает работу в престижном издании и уезжает в Пуэрто-Рико, где ром льется рекой, где дешево все - машины, яхты, девушки, здесь саму жизнь продают за копейки..."),
        make("m1607", 313125, "Временная петля", "Los cronocrímenes", "2007", 6.6, "фантастика, триллер", "Эктор вполне доволен жизнью: любящая жена, дом за городом. Однажды его внимание привлекает мелькнувшая в лесу полуобнаженная девушка, и движимый любопытством мужчина отправляется разведать, что же там происходит. В лесу на него нападает человек, чье лицо..."),
        make("m1608", 5276, "Шоу начинается", "Showtime", "2002", 6.6, "боевик, комедия, криминал", "Детектив департамента полиции Лос-Анджелеса Митч Престон - человек, не терпящий вздора, а также не отличающийся словоохотливостью, терпением и большим вкусом. Все, что ему надо, - это чтобы его оставили в покое, и он мог спокойно выполнять то, чем..."),
        make("m1609", 3665, "Царь скорпионов", "The Scorpion King", "2002", 6.6, "фэнтези, боевик, приключения", "Эта история произошла 5 тыс. лет назад в Египте, еще задолго до постройки первых пирамид. Злой правитель и могущественный воин Мемнон решил поработить все народы, живущие в пустыне. Со своей многочисленной армией Мемнон выигрывает одно сражение за другим...."),
        make("m1610", 774, "Страна чудаков", "Orange County", "2001", 6.6, "драма, комедия", "Шон Брумдер, занимаясь серфингом, нашел в песке на пляже копию романа Маркуса Скиннера. Эта книга легендарного автора, который преподает в университете Стэнфорда, оказывает большое влияние на Шона. После этого молодой человек решает, что должен стать..."),
        make("m1611", 20988, "Здесь на Земле", "Here on Earth", "2000", 6.6, "драма, мелодрама", "Келли - молодой человек из обеспеченной семьи. Джаспер и Саманта - его ровесники, пара с окраины. Их судьбы тесно переплетаются, когда они устраивают безумную гонку на новеньком «мерседесе» Келли, которая заканчивается трагически.Они полностью разрушают..."),
        make("m1612", 15265, "Жена священника", "The Preacher's Wife", "1996", 6.6, "фэнтези, драма, мелодрама, комедия", "Жена священника маленького городка действительно нуждалась в помощи - ее брак на грани распада, ее муж думает только о работе. Но то, что она получила в ответ на свои молитвы, оказалось настоящим чудом. Веселый и беззаботный ангел по имени Дадли спустился..."),
        make("m1613", 36135, "День зверя", "El día de la bestia", "1995", 6.6, "ужасы, комедия, фэнтези", "Католический священник отец Анхель с помощью Библии вычисляет день, когда на земле родится Антихрист. Он знает дату, но не знает место, поэтому пускается во все тяжкие, чтобы сам Дьявол подписал с ним контракт о покупке души. Помощниками святому отцу..."),
        make("m1614", 4389, "Незнакомец", "Never Talk to Strangers", "1995", 6.6, "триллер, драма, мелодрама, криминал, детектив", "Сара Тейлор – преуспевающий психолог, чья удачная карьера не встречает на своем пути никаких препятствий. Она великолепно разбирается в чужих страстях, но ничего не подозревает о собственных. Ее безмятежная жизнь спокойно течет в своем обычном русле, пока..."),
        make("m1615", 4949, "Обман", "Deceived", "1991", 6.6, "триллер, драма, криминал, детектив", "Очаровательная Адриан Сандерс все шесть лет своего брака думала, что ей невероятно повезло с мужем. Но шестилетняя семейная идиллия внезапно обрывается настоящим кошмаром. После ряда странных происшествий гибнет в автокатастрофе супруг героини. А потом она..."),
        make("m1616", 6043, "Игра в смерть", "The Dead Pool", "1988", 6.6, "боевик, триллер, криминал, детектив", "Быть известным не входит в планы детектива Гарри Кэллахана из Сан-Франциско. Его не радует перспектива оказаться в одной компании с рок-звездой, кинокритиком и известным телевизионным ведущим. К тому же все трое уже мертвы. Эти знаменитости были в тайном,..."),
        make("m1617", 3815, "На берегу реки", "River's Edge", "1986", 6.6, "драма, криминал", "Фильм рассказывает о группе подростков, которые узнают о том, что один из них убил свою девушку из их же круга и оставил тело на берегу реки. Они вынуждены выбирать между дружбой и гражданским долгом, решая сообщать или не сообщать об убийстве властям..."),
        make("m1618", 6449, "Охотник", "The Hunter", "1980", 6.6, "боевик, триллер, драма, комедия, криминал, биография", "Охотник за головами Ральф Торсон по прозвищу Папа занимается поимкой беглых преступников и подследственных, выпущенных под залог. Его новая цель — мстительный и кровожадный психопат."),
        make("m1619", 4703, "Месть Розовой пантеры", "Revenge of the Pink Panther", "1978", 6.6, "комедия, криминал, детектив", "По Франции разносится слух, что старший инспектор Клузо погиб. Вся страна скорбит, ликует лишь один инспектор Дрейфус... Наконец-то, он избавился от ненавистного коллеги! Однако его радость быстро заканчивается. Оказалось, что смерть Клузо - всего лишь..."),
        make("m1620", 6446910, "Мэйдэй", "Mayday", "2026", 6.5, "боевик, комедия, приключения", "1987 год, разгар Холодной войны. Лейтенант ВМС США Трой «Ассасин» Келли отправляется на секретное задание на территорию СССР, но операция срывается, и пилот оказывается один за линией врага. Его обнаруживает Николай Устинов, суровый бывший агент КГБ с..."),
        make("m1621", 5463777, "Они придут за тобой", "They Will Kill You", "2026", 6.5, "боевик, комедия, ужасы", "Девушка с проблемным прошлым устраивается домработницей в элитный дом на Манхэттене. В первую же ночь на неё нападают хозяева в мантиях и масках свиней, но девушка оказывается не так проста."),
        make("m1622", 1046637, "Расплата 2", "The Accountant 2", "2025", 6.5, "детектив, боевик, драма, комедия, криминал", "Заместитель директора Агентства по борьбе с финансовыми преступлениями Мэрибет Медина узнаёт о смерти своего бывшего руководителя Рэя Кинга. Пытаясь найти убийц, она использует подсказку Рэя и связывается с Кристианом Вольфом — гениальным..."),
        make("m1623", 944846, "Феррари", "Ferrari", "2023", 6.5, "биография, драма, спорт", "Модена, 1957 год. Основатель компании-национального достояния Энцо Феррари переживает смерть сына и живёт на два дома — с женой отношения не ладятся, а от давней любовницы у него растёт второй сын. Из-за низких продаж над Ferrari нависает угроза..."),
        make("m1624", 1261977, "После Янга", "After Yang", "2021", 6.5, "фантастика, драма", "Янг — любимая игрушка в семье Джейка — ломается и не подлежит гарантии. Проблема в том, что Янг — это андроид, не отличимый от настоящего человека, и расстаться с ним не так просто. Джейк обещает дочери во что бы то ни стало починить Янга, и пускается в..."),
        make("m1625", 918722, "Мулан", "Mulan", "2020", 6.5, "боевик, фэнтези, драма", "Изданный императором Китая указ о призыве на службу в армии одного мужчины из каждой семьи для защиты страны от северных захватчиков вдохновляет Мулан, старшую дочь почетного воина, занять в войсках место больного отца. Одевшись мужчиной, девушка..."),
        make("m1626", 1321017, "Bheeshma", "Bheeshma", "2020", 6.5, "семейный, комедия, фэнтези", "Bheeshma (2020) — праздничный новогодний фильм."),
        make("m1627", 1347949, "Истребитель демонов: Поезд «Бесконечный»", "Demon Slayer: Kimetsu no Yaiba the Movie: Mugen Train", "2020", 6.5, "семейный, комедия, фэнтези", "Истребитель демонов: Поезд «Бесконечный» (2020) — праздничный новогодний фильм."),
        make("m1628", 1078985, "Мэнди", "Mandy", "2018", 6.5, "семейный, комедия, фэнтези", "Мэнди (2018) — праздничный новогодний фильм."),
        make("m1629", 1032522, "Айла", "Ayla: The Daughter of War", "2017", 6.5, "семейный, комедия, фэнтези", "Айла (2017) — праздничный новогодний фильм."),
        make("m1630", 556944, "Матрица времени", "Before I Fall", "2016", 6.5, "триллер, драма, детектив", "Саманта - крутая девчонка, которой всегда и во всем везло. Но в тот день, в пятницу, 12 февраля, что-то пошло не так, а потом та авария на трассе… Саманта оказалась в заколдованном круге проклятого дня, и теперь она вынуждена проживать ужас той пятницы..."),
        make("m1631", 993581, "О. Джей: Сделано в Америке", "O.J.: Made in America", "2016", 6.5, "семейный, комедия, фэнтези", "О. Джей: Сделано в Америке (2016) — праздничный новогодний фильм."),
        make("m1632", 582158, "Любовь сквозь время", "Winter's Tale", "2014", 6.5, "фэнтези, драма, мелодрама, детектив", "Питер Лэйк — талантливый вор, который и подумать не мог, что его собственное сердце украдет очаровательная Беверли Пенн. Но их любовь родилась под несчастливой звездой: Беверли угасает на глазах от неизлечимой болезни, а Питеру суждена куда более жестокая..."),
        make("m1633", 678531, "Ренуар. Последняя любовь", "Renoir", "2012", 6.5, "мелодрама", "Лазурный берег, 1915 год. Седовласый Огюст Ренуар получает известие о том, что любимый сын Жан ранен на фронте. Единственное, что скрашивает горькое отшельничество художника, - присутствие рядом молодой рыжеволосой натурщицы. Ослепительная Андре становится..."),
        make("m1634", 453374, "Вспомнить всё", "Total Recall", "2012", 6.5, "фантастика, боевик, триллер, приключения", "Он – обычный рабочий-строитель, живущий в маленькой квартирке в захудалом районе города будущего где-то в Новой Азии. Хотя собственная жизнь его в целом устраивает, он не может избавиться от чувства, что ему хочется чего-то большего. Потребность в новых..."),
        make("m1635", 409160, "Плохой лейтенант", "The Bad Lieutenant: Port of Call - New Orleans", "2009", 6.5, "драма, криминал, детектив", "Терренс МакДонах — потомственный полицейский из Нового Орлеана. Его уважает начальство и коллеги, но у Терренса есть и другая сторона. Он замешан в воровстве и торговле наркотиками, да и сам является наркоманом. Пристрастия этого плохого полицейского —..."),
        make("m1636", 603074, "The Living Matrix", "The Living Matrix", "2009", 6.5, "семейный, комедия, фэнтези", "The Living Matrix (2009) — праздничный новогодний фильм."),
        make("m1637", 102229, "Жатва", "The Reaping", "2007", 6.5, "ужасы, триллер", "Кэтрин Уинтер, в прошлом ревностная христианка, а теперь верующая только в научный метод, одно за другим успешно расследует «божественные чудеса» в разных уголках мира. Однако главное испытание её истинной веры ещё впереди: вместе со своим напарником она..."),
        make("m1638", 77854, "Лихорадка", "The Fever", "2004", 6.5, "драма", "На глаза богатой женщины случайно попадает такое монументальное произведение, как «Капитал». Творение Карла Маркса подталкивает ее к размышлениям о судьбах современного пролетариата. В результате она отправляется в неназванную страну третьего мира, чтобы..."),
        make("m1639", 4492, "Амнезия", "Twisted", "2003", 6.5, "триллер, драма, криминал, детектив", "Джессика Шепард - амбициозный молодой полицейский. Она испытывает радость и гордость в связи с ее повышением по службе. Но ее радость быстро улетучивается, когда ей поручают расследовать серию убийств мужчин, с которыми она когда-то была близка. Джессику..."),
        make("m1640", 63767, "Однажды в Токио", "Tokyo Godfathers", "2003", 6.5, "семейный, комедия, фэнтези", "Однажды в Токио (2003) — праздничный новогодний фильм."),
        make("m1641", 874, "Пробуждая мертвецов", "Waking the Dead", "2000", 6.5, "триллер, драма, мелодрама, детектив", "Молодой офицер береговой охраны Филдинг Пирс встречает девушку своей мечты. Это настоящая любовь, которая не должна закончиться никогда. Но однажды Сара трагически погибает. Спустя несколько лет успешная карьера дала Филдингу почти все, чего он желал,..."),
        make("m1642", 9330, "Большая сделка", "The Big Kahuna", "1999", 6.5, "семейный, комедия, фэнтези", "Большая сделка (1999) — праздничный новогодний фильм."),
        make("m1643", 11532, "Уикенд Остермана", "The Osterman Weekend", "1983", 6.5, "семейный, комедия, фэнтези", "Уикенд Остермана (1983) — праздничный новогодний фильм."),
        make("m1644", 115737, "Last Days of the Victim", "Last Days of the Victim", "1982", 6.5, "семейный, комедия, фэнтези", "Last Days of the Victim (1982) — праздничный новогодний фильм."),
        make("m1645", 133709, "Usted puede ser un asesino", "Usted puede ser un asesino", "1961", 6.5, "семейный, комедия, фэнтези", "Usted puede ser un asesino (1961) — праздничный новогодний фильм."),
        make("m1646", 97018, "Мать Индия", "Mother India", "1957", 6.5, "семейный, комедия, фэнтези", "Мать Индия (1957) — праздничный новогодний фильм."),
        make("m1647", 20577, "Something of Value", "Something of Value", "1957", 6.5, "семейный, комедия, фэнтези", "Something of Value (1957) — праздничный новогодний фильм."),
        make("m1648", 1189368, "Агент Ева", "Ava", "2019", 6.4, "боевик, триллер, драма, криминал", "Она умна, красива и чрезвычайно опасна. Перемещаясь по миру словно тень, наёмная убийца Ева убирает людей по заданию руководства, но с очередным объектом всё проходит не так гладко. Когда Ева решает наладить отношения с семьёй — сестрой и матерью, которых..."),
        make("m1649", 1124521, "Тумбад", "Tumbbad", "2018", 6.4, "триллер, фэнтези, ужасы", "На заре веков Богиня-мать породила нескольких богов, и самым любимым был её первенец — Хастад. Он решил, что всё золото мира должно принадлежать ему, за что был повержен другими богами и почти уничтожен, но Богиня-мать спасла его и поместила в своё чрево...."),
        make("m1650", 1044197, "Злодейка", "Aknyeo", "2017", 6.4, "боевик, триллер, криминал, мелодрама", "С самого детства Сук-хи растили как хладнокровную убийцу. Девушка получает шанс на лучшую жизнь, когда южнокорейское ЦРУ предлагает ей 10 лет работать на них, а после обещает полную свободу. Её новую личность зовут Чхэ Ён-су, она работает театральной..."),
        make("m1651", 717025, "Драйвер на ночь", "Stretch", "2014", 6.4, "комедия, криминал", "Невезучему шоферу лимузина до выплаты внушительного долга остается отработать всего одну смену. Его последним клиентом становится загадочный молодой миллиардер, пообещавший небывалые чаевые за несколько дополнительных услуг. В погоне за так нужными ему..."),
        make("m1652", 81528, "Высший пилотаж", "Sky High", "2005", 6.4, "фантастика, боевик, комедия, семейный", "Уилл Стронгхолд — типичный подросток из довольно нетипичной семьи. Его родители, Командор Стронгхолд и Джетстрим, — супергерои, причем самые «успешные» и горячо любимые. А Уиллу, как продолжателю семейного дела, предстоит пойти не в обычный колледж, а в..."),
        make("m1653", 4798, "Праздник Эйприл", "Pieces of April", "2003", 6.4, "драма, комедия", "Эйприл Бернс - ветреная 21-летняя девушка с очень большими проблемами. Без особого желания она приглашает свое, не совсем обычное, семейство на обед в День Благодарения. Ее бойфренд Бобби очень хотел помочь в приготовлении обеда, но девушка выставила его..."),
        make("m1654", 6523, "Полночь в саду добра и зла", "Midnight in the Garden of Good and Evil", "1997", 6.4, "триллер, драма, криминал, детектив", "В городе Саванне в старом особняке справляют Рождество. Собравшиеся производят сильное впечатление на приезжего журналиста, ведь все приглашенные, включая хозяина, не без странностей. Ночью один из гостей погибает. И его смерть, равно как и последовавшие..."),
        make("m1655", 5450043, "Клара и солнце", "Klara and the Sun", "2026", 6.3, "фантастика, драма", "Родители Джози покупают для своей единственной дочери искусственную подругу — робота-компаньонку Клару. Клара живёт и познаёт мир вместе с девочкой, но их дружба не может длиться вечно."),
        make("m1656", 10359971, "Хокум", "Hokum", "2026", 6.3, "ужасы", "Американский писатель Ом Бауман приезжает в старую гостиницу в ирландской глуши, где его давно покойные родители провели медовый месяц. Он развеивает их прах и, находясь в глубокой депрессии, раздумывает, как закончить очередной роман. А номер для..."),
        make("m1657", 507758, "Токсичный мститель", "The Toxic Avenger", "2023", 6.3, "ужасы, фантастика, боевик, комедия", "Когда уборщик-неудачник Уинстон Гус падает в чан с токсичными отходами, он мутирует в Токсичного мстителя. На глазах у обезумевшей толпы Токсик превращается из изгоя в спасителя. Он сражается с безжалостными корпоративными крысами и коррумпированными..."),
        make("m1658", 1273140, "Ужасающий 2", "Terrifier 2", "2022", 6.3, "ужасы", "Воскреснув из мёртвых, клоун-маньяк Арт отправляется в прачечную, где встречает похожую на себя девочку. А тем временем старшеклассница Сиенна готовится к Хэллоуину и делает костюм по эскизу недавно умершего отца. Хотя ей не терпится в компании подруг..."),
        make("m1659", 764773, "Школа добра и зла", "The School for Good and Evil", "2022", 6.3, "фэнтези, боевик, драма, комедия", "Лучшие подруги Софи и Агата учатся в заколдованном учреждении, где дети становятся сказочными героями или злодеями."),
        make("m1660", 1328422, "Крик", "Scream", "2022", 6.3, "ужасы, детектив", "Спустя 25 лет после жестоких убийств, потрясших тихий городок Вудсборо, и выхода серии культовых слэшеров на основе тех событий старшеклассница Тара подвергается нападению, такому же, как и в фильме. Узнав о случившемся, в Вудсборо возвращается её старшая..."),
        make("m1661", 4437767, "Наблюдающий", "Watcher", "2022", 6.3, "триллер, драма, криминал", "Получив повышение, Френсис вместе с женой Джулией переезжает из Нью-Йорка в Бухарест. Пока муж пропадает на работе, девушка предоставлена самой себе — без друзей и знания языка она чувствует себя неуютно в незнакомой стране, и более того, её начинает..."),
        make("m1662", 1435413, "Спенсер", "Spencer", "2021", 6.3, "биография, драма, мелодрама", "Брак принцессы Дианы и принца Чарльза трещит по швам. Злые языки судачат о романе на стороне и прогнозируют развод. Тем не менее, на рождественские праздники в поместье Сандрингем королевская семья изображает мир. Они едят и пьют за одним столом,..."),
        make("m1663", 1046638, "Заклятие 3: По воле дьявола", "The Conjuring: The Devil Made Me Do It", "2021", 6.3, "ужасы, детектив", "18 июля 1981 года Эд и Лоррейн Уоррены присутствовали при проведении экзорцизма над маленьким Дэвидом Глатцелом. Священник и семья мальчика безуспешно пытались изгнать злобную сущность, Эд заработал сердечный приступ, и тогда Арни — парень старшей сестры..."),
        make("m1664", 453367, "Путешествие 2: Таинственный остров", "Journey 2: The Mysterious Island", "2012", 6.3, "фантастика, фэнтези, боевик, комедия, приключения, семейный", "На этот раз Шон Андерсон получает закодированный сигнал с просьбой о помощи, причем с загадочного острова, из места, где никакого острова и быть не может. Там обитают странные формы жизни, скрываются горы золота, смертоносные вулканы и не одна ошеломляющая..."),
        make("m1665", 261321, "Школа выживания", "Drillbit Taylor", "2008", 6.3, "комедия, криминал", "Трое «ботаников», мечтающих отомстить двоим школьным задиралам, за смешные деньги нанимают Дриллбита в качестве телохранителя и получают ровно то, за что заплатили. Дриллбит берет незадачливую троицу под свое крыло и начинает тренировать нелепыми и..."),
        make("m1666", 4260, "Большая жратва", "Waiting...", "2005", 6.3, "комедия", "Дин работает официантом в крупном ресторане уже четыре года. Он ни разу не задавался вопросом о том, насколько хорошо он устроился, пока не узнал, что его одноклассник в это время окончил колледж, получил степень бакалавра и устроился на высокооплачиваемую..."),
        make("m1667", 7356, "Человек-кадиллак", "Cadillac Man", "1990", 6.3, "комедия, криминал", "Джои занимается продажей автомобилей и обожает свою работу. Он задолжал местному мафиози, жена требует алименты, любовница - денег, дочь-подросток сбежала из дома, а в довершение ко всему, Джои стал продавать меньше автомобилей, и теперь ему грозит..."),
        make("m1668", 817971, "Голый пистолет", "The Naked Gun", "2025", 6.2, "комедия, детектив, боевик, криминал", "Обезвредив грабителей банка, Фрэнк Дребин — младший разнёс половину здания, за что получил запрет заниматься этим делом и был назначен на новое — расследование автоаварии, в которой погиб один из сотрудников технологической компании. Бывалый коп..."),
        make("m1669", 634944, "Трон: Арес", "Tron: Ares", "2025", 6.2, "фантастика, боевик", "Как и предсказывал Кевин Флинн, стало возможным перемещение предметов и человекоподобных программ из виртуального мира в реальный. Джулиан Диллинджер, глава компании Dillinger Systems, привлекает инвесторов демонстрацией невероятных возможностей новой..."),
        make("m1670", 1207170, "Скорая", "Ambulance", "2022", 6.2, "боевик, криминал, триллер", "Бывший военный Уилл Шарп отчаянно нуждается в деньгах на экспериментальную операцию для смертельно больной жены. Он обращается за помощью к сводному брату-преступнику Дэнни, и тот втягивает его в ограбление банка. Однако всё идет не по плану, братьям..."),
        make("m1671", 1192806, "День «да»", "Yes Day", "2021", 6.2, "комедия, семейный", "В течение одного дня родители решили на все просьбы детей отвечать «да»."),
        make("m1672", 804697, "Оно приходит за тобой", "It Follows", "2014", 6.2, "ужасы", "После ночи с парнем Джей оказывается в ловушке проклятия — нечто начинает преследовать её и подбирается всё ближе. Единственный способ спастись — постоянно убегать или передать проклятие другому."),
        make("m1673", 520648, "Пипец 2", "Kick-Ass 2", "2013", 6.2, "боевик, триллер, драма, комедия, криминал", "В реальной жизни не встретишь супергероя из комиксов, зато в ней есть настоящие герои. Харизматичный Пипец и гламурная Убивашка обрели новую команду поддержки во главе с Полковником Америка. Но кроме обычных мафиози, над городом нависает новая угроза –..."),
        make("m1674", 81567, "Гамбит", "Gambit", "2012", 6.2, "комедия, криминал", "История лондонского любителя искусств, задумавшего обмануть богатого коллекционера и заставить его купить фальшивую картину Моне. Для этого он договаривается с разбитной девахой из Техаса. Героиня не имеет никакого отношения к искусству — она работает на..."),
        make("m1675", 404891, "12 раундов", "12 Rounds", "2009", 6.2, "боевик, триллер, криминал", "Дэнни Фишер, новоорлеанский полицейский, единолично арестовывает Майлса Джексона, одного из наиболее опасных и разыскиваемых преступников в мире. Однако при этом страшный несчастный случай уносит жизнь подруги Майлса. Годом позже жаждущий мести Джексон..."),
        make("m1676", 405606, "Ханна Монтана: Кино", "Hannah Montana: The Movie", "2009", 6.2, "драма, мелодрама, комедия, семейный, музыка", "Когда популярность Ханны Монтаны берет верх над жизнью Майли Стюарт, ее отец принимает решение совершить поездку в ее родной город Тенесси,чтобы понять какая перспектива имеет большее значение в жизни Майли."),
        make("m1677", 6869, "Ложное искушение", "The Good Shepherd", "2006", 6.2, "триллер, драма, история", "Целеустремленный молодой идеалист Эдвард Уилсон поступает на службу в OSS. Это решение меняет не только его жизнь, но и мировую историю. Уилсон создает ЦРУ."),
        make("m1678", 8096, "Великий рейд", "The Great Raid", "2005", 6.2, "боевик, драма, военный", "Январь 1945 года. Молодой рейнджер армии США, полковник Генри Муччи, на которого пал выбор главнокомандующего генерала МакАртура, должен отправиться на Филиппины, чтобы спасти 500 американских военнослужащих, заточенных в лагере смерти Кабанатуан. Перед..."),
        make("m1679", 8048, "Уилбур хочет покончить с собой", "Wilbur Wants to Kill Himself", "2002", 6.2, "драма, мелодрама, комедия", "Уилбуру и его брату Харбору за тридцать. После смерти отца им достается букинистическая лавка. Уилбур, склонный к суициду, в очередной раз пытается покончить с собой. И попадает в больницу. Никто не нравится Уилбуру. Влюбляется не он, а его брат. Эллис..."),
        make("m1680", 851, "Портной из Панамы", "The Tailor of Panama", "2001", 6.2, "триллер, драма", "Секретный агент Британской разведки Энди Оснард подвержен двум неизменным страстям своей опасной профессии – одержимостью риском и чужими женами. На этот раз ему предстоит большая игра: он оказывается в центре политической интриги вокруг судьбы Панамского..."),
        make("m1681", 4926, "Максимальный риск", "Maximum Risk", "1996", 6.2, "боевик, детектив, триллер", "Французский полицейский Ален Моро узнает, что один из погибших в перестрелке бандитов по имени Михаил очень похож на него. И это мягко сказано: на самом деле у них просто одно лицо. Мать Алена неожиданно признается, что Михаил — его брат-близнец,..."),
        make("m1682", 3689, "Автостоянка", "Carpool", "1996", 6.2, "комедия", "Владелец парка аттракционов - Фрэнклин Ласло, незадачливый подкаблучник, но добрый малый, решает не упустить шанс и провернуть ограбление, чтобы спасти свое дело от разорения и отношения с маленьким сыном. Маниакальный работоголик Дэниел Миллер в день..."),
        make("m1683", 6472, "Жажда смерти 3", "Death Wish 3", "1985", 6.2, "боевик, триллер, драма, криминал", "Молодёжная банда крушит квартиру и избивает до смерти старика, посмевшего им сопротивляться. Его приехавший друг Пол Керси успевает уловить предсмертный вздох. Полиция арестовывает его по обвинению в убийстве. В камере Пол вступает в конфликт с местным..."),
        make("m1684", 21621, "Рай", "Paradise", "1982", 6.2, "мелодрама, приключения", "1823 год. Караван из Багдада в Дамаск готовится к отправлению. В нём вместе с купцами путешествуют юная красавица-англичанка Сара в сопровождении охранника и американский подросток Дэвид вместе с родителями. Когда на караван нападает печально известный..."),
        make("m1685", 1236880, "Улица страха. Часть 1: 1994", "Fear Street Part One: 1994", "2021", 6.1, "ужасы, детектив", "1994 год, два городка — Шейдисайд и Саннивейл. Как уже неоднократно происходило в Шейдисайде, один из жителей сходит с ума и убивает нескольких человек, но старшеклассницу Дину больше беспокоит, что её любовь Сэм бросила её и переехала в Саннивейл. Вскоре..."),
        make("m1686", 1190299, "Проект Power", "Project Power", "2020", 6.1, "боевик, фантастика", "В Новый Орлеан завозят капсулы, которые дают проглотившим их суперспособности на 5 минут. Но какие силы получит человек, предугадать невозможно: кого-то ждёт невидимость или суперскорость, а кого-то — мгновенная смерть. Старшеклассница Робин приторговывает..."),
        make("m1687", 888051, "Годзилла: Возрождение", "Shin Gojira", "2016", 6.1, "фантастика, драма, боевик", "Загадочная авария в туннелях под мостом-шоссе Токио Бэй Аква-Лайн ставит на уши аварийные подразделения мегаполиса. Шеф МЧС Японии созывает всех, чтобы выявить причину аварии и найти возможные решения сложившейся проблемы. Чиновники ещё не знают, что это..."),
        make("m1688", 428707, "Зловещие мертвецы: Черная книга", "Evil Dead", "2013", 6.1, "ужасы", "Молодая женщина Миа, пытаясь избавиться от наркозависимости, отправляется вместе с братом и группой друзей в лесной дом. Компания находит Книгу мёртвых и решает почитать её вслух, что приводит к ужасным последствиям."),
        make("m1689", 848, "Суперполицейские", "Super Troopers", "2001", 6.1, "комедия, криминал, детектив", "Тони, Мак, Рэббит, Фостер и Фава – полицейские штата Вермонт - живут просто припеваючи. Патрулируя небольшую территорию близ канадской границы, полицейские обленились настолько, что уже просто откровенно «забивают» на работу. Но когда в городе урезают..."),
        make("m1690", 4477, "Только она единственная", "She's the One", "1996", 6.1, "драма, мелодрама, комедия", "Микки — таксист без амбиций, его брат Фрэнсис — успешный делец с Уолл-стрит. Оба женаты, но их браки начинают трещать по швам, когда на горизонте появляется бывшая девушка Микки, которая заводит роман с Фрэнсисом."),
        make("m1691", 4784, "В ожидании выдоха", "Waiting to Exhale", "1995", 6.1, "драма, мелодрама, комедия", "В центре сюжета – судьбы четырех разных афроамериканских женщин и их взаимоотношения с мужчинами."),
        make("m1692", 4399, "Без ума от любви", "Fool for Love", "1985", 6.1, "драма", "Эдди и Мэй — бывшие возлюбленные. Несколько лет назад их любовь дала трещину, и они расстались. А сейчас они вновь встретились в провинциальном захолустье и пытаются возобновить отношения."),
        make("m1693", 838574, "Minecraft в кино", "A Minecraft Movie", "2025", 6.0, "фэнтези, комедия, приключения, боевик", "Несколько лет назад офисный сотрудник Стив с помощью волшебных артефактов оказался в сказочной стране, где все кубическое и можно создавать разные вещи. Он нашел там счастье и четвероногого друга, но попал в плен к злой колдунье Малгоше — предводительнице..."),
        make("m1694", 4472264, "Дворец", "The Palace", "2022", 6.0, "комедия", "31 декабря 1999 года. Роскошный отель в Швейцарии готовится принимать гостей — наследников миллионов, титулованных особ, вышедших в тираж пожилых звёзд и подозрительных русских с чемоданами денег. В эту ночь персоналу отеля придется сильно постараться,..."),
        make("m1695", 1000742, "Кин", "Kin", "2017", 6.0, "фантастика, драма, боевик, криминал", "Школьника Элая отстранили от занятий в школе, что, конечно же, не нравится его приемному отцу - невероятно честному человеку. И уж совсем тот не приходит в восторг, когда его родной сын возвращается из тюрьмы и сразу влипает в неприятности и долги. Всё это..."),
        make("m1696", 897699, "Рождение нации", "The Birth of a Nation", "2016", 6.0, "драма, биография, история", "Историко-драматический байопик о чернокожем рабе-мятежнике Нэте Тёрнере. Веря в свою богоизбранность, Тёрнер воспринимает затмение как знак свыше: черная ладонь накрывает солнце. Под его предводительством вспыхивает восстание, потрясшее рабовладельческую..."),
        make("m1697", 717310, "Ганмен", "The Gunman", "2015", 6.0, "боевик, триллер, криминал, детектив", "Джим Террье – ганмен, международный наемник высочайшего класса. Но когда в Компании начинают подчищать хвосты, Джим сам становится мишенью. Чтобы выжить, Джим угрожает обнародовать имеющийся у него компромат и обращается к бывшему напарнику Феликсу. Однако..."),
        make("m1698", 667880, "Даю год", "I Give It a Year", "2012", 6.0, "мелодрама, комедия", "Фильм в комедийном ключе поведает о всевозможных проблемах и трудностях, с которыми приходится сталкиваться молодоженам в первый год их семейной жизни."),
        make("m1699", 455105, "Храбрые перцем", "Your Highness", "2010", 6.0, "фэнтези, боевик, мелодрама, комедия, приключения", "Невеста храброго принца похищена, он едет на поиски, чтобы спасти ее, в сопровождении своего ленивого и бесполезного брата. Обычная рыцарская история рассказывает о храбрых и красивых героях, которые убивают драконов и спасают прекрасных дам. Но в этой..."),
        make("m1700", 102393, "История одного вампира", "Cirque du Freak: The Vampire's Assistant", "2009", 6.0, "фэнтези, боевик, триллер, приключения", "Даррен Шэн был обычным школьником. Пока однажды не отправился на представление в цирк уродов... Пока не встретил мадам Окту... Пока не столкнулся лицом к лицу с призраком ночи.. Вскоре Даррен и его друг Стив оказываются в смертельной ловушке. Даррен..."),
        make("m1701", 5181, "На всю катушку", "Living Out Loud", "1998", 6.0, "драма, мелодрама, комедия", "Долгие годы Джудит Нельсон играла перед мужем роль совершенной жены. Но равнодушие супруга, подавив в женщине почти все чувства и эмоции, отстранило ее от окружающего мира. Появление Пэта Франкато, человека с собственным горем и мечтами, неожиданно все..."),
        make("m1702", 2730, "Леший", "The Gingerbread Man", "1997", 6.0, "триллер, криминал, детектив", "Преуспевающий адвокат Рик Магрудер недавно развелся с женой. В его активе - успешная карьера, безупречная репутация. На одной из вечеринок он знакомится с привлекательной официанткой Мэллори Досс. Рик не догадывался, к чему приведет встреча с этой..."),
        make("m1703", 2223, "Елена в ящике", "Boxing Helena", "1992", 6.0, "триллер, драма, мелодрама, детектив", "Талантливейший хирург страшно переживает из-за того, что безумно любимая им красавица Елена бросила его. Он заманивает ее в свой роскошный особняк, надеясь вернуть ее любовь, но она убегает и попадает прямо под колеса машины. Хирург спасает ей жизнь в..."),
        make("m1704", 4069, "Маленький Никита", "Little Nikita", "1988", 6.0, "триллер, драма", "Мальчишка, живущий в Америке, весь такой насквозь американский, внезапно узнает, что его родители — советские шпионы."),
        make("m1705", 3942, "Улица полумесяца", "Half Moon Street", "1986", 6.0, "триллер, драма", "Лорин Слотер - доктор наук, специалист по проблемам Востока. Она - американка, возжелавшая вести независимый образ жизни в Лондоне, но на 150 фунтов стипендии не особенно разживешься. И для подработки Лорин выбирает агентство «Жасмин», обеспечивающее..."),
        make("m1706", 12267, "Исследователи", "Explorers", "1985", 6.0, "фантастика, мелодрама, комедия, приключения, семейный", "Подростков Бена и Вольфганга объединяет любовь к космосу и изобретательству. Движимые необычным сном, они со своим новым знакомым создают из найденных на свалке деталей небольшой космический корабль, управляемый и защищаемый силовым полем. Однако во время..."),
        make("m1707", 1169789, "Выбивая долги", "The Tax Collector", "2020", 5.9, "криминал, боевик", "Выбивая черный нал из должников, два коллектора перешли дорогу главе наркокартеля, практикующему шаманство. Спровоцировав конфликт между двумя бандами, который может обернуться кровавой бойней, коллекторы поставили под угрозу жизни своих семей."),
        make("m1708", 432424, "Сумерки. Сага. Рассвет: Часть 1", "The Twilight Saga: Breaking Dawn - Part 1", "2011", 5.9, "фэнтези, драма, мелодрама", "Белла Свон встаёт перед непростым выбором — сохранить жизнь себе или своему ребёнку. Она решает оставить малыша, но Эдвард и остальные члены семьи Каллен категорически против. Помощи Белле ждать не от кого, но она приходит с неожиданной стороны."),
        make("m1709", 432417, "Не бойся темноты", "Don't Be Afraid of the Dark", "2010", 5.9, "ужасы, фэнтези", "Десятилетняя Салли приезжает к отцу и его девушке, которые реставрируют старинный особняк XIX века. Там жил известный художник, но почти 150 лет назад вслед за малолетним сыном загадочно исчез. Исследуя окрестности, Салли находит потайной подвал, в который..."),
        make("m1710", 106229, "Когда звонит незнакомец", "When a Stranger Calls", "2006", 5.9, "ужасы, триллер", "На некоторые звонки лучше не отвечать - проблема лишь в том, что порой узнаешь об этом, когда уже поднял трубку… Старшеклассница Джилл остается посидеть с детьми четы Мандракис в их доме, пока хозяева ужинают в ресторане. Отправив малышей спать, девушка..."),
        make("m1711", 2049, "Доморощенный", "Homegrown", "1998", 5.9, "триллер, драма, комедия, криминал", "Хорошая жизнь закончилась для трех друзей, когда их покровитель, которому они помогали выращивать марихуану, был убит. Решив взять бизнес в свои руки, они пошли на огромный риск, но жадность не позволила им отказаться от миллионов долларов."),
        make("m1712", 5429, "Горец 3: Последнее измерение", "Highlander III: The Sorcerer", "1995", 5.9, "фантастика, фэнтези, боевик, мелодрама", "Бессмертный воин Коннор Маклауд вновь вызван на поединок, на этот раз своим самым могущественным врагом, Колдуном Кейном, заточенным под мистической горой в Японии 300 лет назад и достигшим невероятной магической силы. Ничего не подозревающие археологи..."),
        make("m1713", 5610132, "Вышка 2", "Fall 2: Deadpoint", "2026", 5.8, "триллер, драма", "После трагической гибели на вышке B67 видео Шайло разлетелись по сети, а сама она стала легендой среди экстремалов. Однако ее сестра Джакс так и не смогла смириться с утратой. Она находит список самых экстремальных мест на планете, которые Шайло мечтала..."),
        make("m1714", 4507204, "Аргайл: Супершпион", "Argylle", "2024", 5.8, "боевик, комедия", "Писательница Элли Конвей заканчивает уже пятый роман о приключениях шпиона Обри Аргайла, который борется со зловещей тайной организацией. Когда женщина отправляется на поезде к маме, к ней подсаживается развязный длинноволосый мужчина и сообщает, что он —..."),
        make("m1715", 1112990, "Мать", "The Mother", "2023", 5.8, "боевик, триллер", "Брутальная наёмная убийца пытается спасти дочь."),
        make("m1716", 1394701, "Женщина-король", "The Woman King", "2022", 5.8, "драма, история, боевик", "Королевство Дагомея, 1823 год. Элитный женский отряд королевской стражи агоджи во главе с генералом Наниской возвращает женщин, похищенных рабовладельцами из империи Ойо, что грозит спровоцировать войну. А в это время 19-летнюю девушку Нави, которая не..."),
        make("m1717", 1981, "Проснувшись в Рино", "Waking Up in Reno", "2001", 5.8, "мелодрама, комедия", "Кэнди Киркендолл и Лонни Эрл без ума друг от друга. Единственная проблема — она замужем за Роем, а он женат на Дарлин. Их роман остаётся в тайне, но ситуация меняется, когда две пары вместе отправляются в поездку через всю страну на новой машине Лонни,..."),
        make("m1718", 22056, "Горец 4: Конец игры", "Highlander: Endgame", "2000", 5.8, "фантастика, фэнтези, боевик, приключения", "Прошедшие сквозь пространство и время двое бессмертных: Коннор и Дункан Маклауды сталкиваются с общим врагом - Джейкобом Келлом, самым могущественным из оставшихся воинов. И теперь, когда впервые нарушены незыблемые правила, время подводит жестокий итог: в..."),
        make("m1719", 1446821, "В паутине страха", "Cobweb", "2022", 5.7, "ужасы", "У восьмилетнего Питера нет друзей, и к тому же один одноклассник постоянно его задирает. Однажды ночью мальчик начинает слышать звуки, а затем и голос из стены в своей комнате, но родители говорят, что это всего лишь его богатое воображение. Тем не менее..."),
        make("m1720", 940117, "Королевская кобра", "King Cobra", "2016", 5.7, "драма, криминал", "Правдивая история об ожесточенном соперничестве порно-продюсеров за горячую звезду Брента Корригана. Когда молодой красавец-гей начинает приносить студии Cobra Video баснословную прибыль, появляются охотники заполучить актера любыми способами, пусть даже..."),
        make("m1721", 9485, "Кен Парк", "Ken Park", "2002", 5.7, "драма", "Под ярким калифорнийским солнцем цветут грехи и пороки, разъедающие души обывателей маленького городка. Здесь подростки бурно выясняют отношения и тихо сходят с ума в перерывах между сексом, не отставая от своих родителей."),
        make("m1722", 6248, "Взломщики", "Crackers", "1983", 5.7, "комедия, криминал", "По улицам Сан-Франциско болтается куча бездельников, среди которых обнаруживаются и наши герои, - закоренелые тунеядцы Уэслейк и Торт. По непостижимой причине, именно на этих лодырей скряга Гарви , собравшийся уехать на денёк-другой, решается оставить свой..."),
        make("m1723", 910085, "Новые мутанты", "The New Mutants", "2020", 5.6, "фантастика, боевик, детектив, ужасы", "После нашествия на её резервацию загадочного торнадо и гибели отца Дэниель Мунстар приходит в себя связанной на больничной койке. Доктор Рейес сообщает девушке, что она — единственная выжившая, и теперь вместе с четырьмя подростками находится в..."),
        make("m1724", 505966, "Восхождение Юпитер", "Jupiter Ascending", "2015", 5.6, "фантастика, боевик, приключения", "Юпитер Джонс родилась под ночным небом, и все знаки предсказывали, что девочке предстоят великие свершения. Юпитер выросла и каждый день видит во сне звезды, но просыпается в жесткой реальности, где она работает уборщицей и моет туалеты. Личная жизнь..."),
        make("m1725", 4761, "Четвертый ангел", "The Fourth Angel", "2001", 5.6, "боевик, триллер, драма", "Он не просто жаждет мести. Он начинает собственную войну с террористами, погубившими его семью. Джек Элгин, редактор журнала «Экономист», сделал семье сюрприз, купив билеты в Индию. Но их самолет захватили террористы. А затем, прямо на глазах Джека, его..."),
        make("m1726", 4511796, "Жребий", "Salem's Lot", "2024", 5.5, "ужасы", "1975 год. Молодой писатель Бен Мирс в поисках вдохновения для нового романа приезжает в городок, где провёл детство. Там он знакомится с симпатичной девушкой, а также сталкивается с неприятием некоторых местных, так как после его появления бесследно пропал..."),
        make("m1727", 1007761, "Капоне. Лицо со шрамом", "Capone", "2020", 5.5, "драма, биография, криминал", "Вернувшись из тюрьмы, Аль Капоне продолжает оставаться предметом пристального внимания ФБР. Ведь при аресте так и не была найдена крупная сумма денег – итог всей криминальной деятельности знаменитого мафиози. По всему дому расставлены жучки, под...")
    ]

    private static let extraForeignMovies: [MediaSearchResult] = extraForeignMovies_1 + extraForeignMovies_2 + extraForeignMovies_3 + extraForeignMovies_4

    static let allMovies: [MediaSearchResult] = newYearMovies + foreignMovies + extraForeignMovies + russianMovies + sovietMovies + cartoonMovies

    private static let holidayKeywords = [
        "один дома", "ёлки", "елки", "ирония судьбы", "карнавальная ночь",
        "холодное сердце", "гринч", "клаус", "санта", "лапус", "полярный экспресс",
        "рождеств", "новогод", "новый год", "морозко", "чародеи", "эльф",
        "реальная любовь", "отпуск по обмену", "интуиция", "семьянин",
        "щелкунчик", "гремлины", "кошмар перед рождеством", "три орешка"
    ]

    static var newYearCollectionShelf: [MediaShelf] {
        let baseKeys = Set(newYearMovies.map(\.normalizedKey))
        let extras = allMovies.filter { item in
            let low = item.title.lowercased()
            return !baseKeys.contains(item.normalizedKey) && holidayKeywords.contains { low.contains($0) }
        }
        var seen = Set<String>()
        let combined = (newYearMovies + extras).filter { seen.insert($0.normalizedKey).inserted }
        return combined.isEmpty ? [] : [MediaShelf(id: "bi_newyear", title: "Новогодние и рождественские", items: combined)]
    }

    /// Отдельные подборки русского и советского кино — добавляются в каталог даже при подключённых API-ключах.
    static var russianCollectionShelves: [MediaShelf] {
        [
            MediaShelf(id: "bi_russian", title: "Русское кино", items: russianMovies),
            MediaShelf(id: "bi_soviet", title: "Советская классика", items: sovietMovies)
        ].filter { !$0.items.isEmpty }
    }

    /// Много мультфильмов: Disney/Pixar/DreamWorks, советские (Союзмультфильм) и российские.
    static var cartoonShelves: [MediaShelf] {
        [
            MediaShelf(id: "bi_cartoons", title: "Мультфильмы", items: allMovies.filter { $0.genre.contains("мультфильм") })
        ].filter { !$0.items.isEmpty }
    }

    static func shelves(from items: [MediaSearchResult]) -> [MediaShelf] {
        let genreShelves: [MediaShelf] = [
            MediaShelf(id: "bi_scifi", title: "Фантастика", items: Array(items.filter { $0.genre.contains("фантастика") }.prefix(120))),
            MediaShelf(id: "bi_action", title: "Боевики и криминал", items: Array(items.filter { $0.genre.contains("боевик") || $0.genre.contains("криминал") }.prefix(120))),
            MediaShelf(id: "bi_comedy", title: "Комедии", items: Array(items.filter { $0.genre.contains("комедия") }.prefix(120))),
            MediaShelf(id: "bi_thriller", title: "Триллеры и драмы", items: Array(items.filter { $0.genre.contains("триллер") || $0.genre.contains("драма") }.prefix(120)))
        ]

        let mainShelves: [MediaShelf] = newYearCollectionShelf + [
            MediaShelf(id: "bi_top25", title: "Лучшие фильмы", items: Array(items.prefix(40))),
            MediaShelf(id: "bi_cartoons", title: "Мультфильмы", items: items.filter { $0.genre.contains("мультфильм") })
        ] + russianCollectionShelves

        return (mainShelves + genreShelves).filter { !$0.items.isEmpty }
    }

    private static func make(_ id: String, _ kpId: Int, _ title: String, _ orig: String, _ year: String, _ rating: Double, _ genre: String, _ desc: String) -> MediaSearchResult {
        let posterURL = URL(string: "https://kinopoiskapiunofficial.tech/images/posters/kp/\(kpId).jpg")
        return MediaSearchResult(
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
            posterURL: posterURL,
            backdropURL: posterURL,
            pageURL: URL(string: "https://rutube.ru")!
        )
    }
}


// MARK: - Кураторский каталог сериалов (работает мгновенно, без VPN и API-ключей)

private enum BuiltInSeriesCatalog {
    private static let seasonCountsMap: [String: [Int]] = {
        var map: [String: [Int]] = [:]
        for entry in rawSeriesEntries {
            map["builtin_\(entry.id)"] = entry.counts
        }
        return map
    }()

    private struct RawEntry {
        let id: String
        let kpId: Int
        let title: String
        let orig: String
        let year: String
        let rating: Double
        let genre: String
        let desc: String
        let counts: [Int]
    }

    private static func make(_ id: String, _ kpId: Int, _ title: String, _ orig: String, _ year: String, _ rating: Double, _ genre: String, _ desc: String, _ counts: [Int]) -> RawEntry {
        RawEntry(id: id, kpId: kpId, title: title, orig: orig, year: year, rating: rating, genre: genre, desc: desc, counts: counts)
    }

    private static let posterOverrides: [String: String] = [
        "builtin_s279": "https://static.tvmaze.com/uploads/images/medium_portrait/648/1621498.jpg"
    ]

    private static let foreignRaw: [RawEntry] = [
        make("s279", 4324441, "Гарри Поттер", "Harry Potter", "2026", 8.7, "фэнтези, приключения, семейный, драма", "Новая масштабная экранизация книг Дж. К. Роулинг от HBO. Первый сезон подробно переносит на экран события «Философского камня»: одиннадцатилетний Гарри Поттер узнаёт, что он волшебник, и отправляется учиться в Хогвартс. В ролях: Доминик Маклафлин, Арабелла Стэнтон, Аластер Стаут и Джон Литгоу. Новые серии выходят еженедельно и подгружаются автоматически.", [2]),
        make("s1", 404900, "Во все тяжкие", "Breaking Bad", "2008", 8.9, "криминал, драма, триллер", "Школьный учитель химии Уолтер Уайт узнаёт о смертельном диагнозе и решает обеспечить семью, начав варить метамфетамин.", [7, 13, 13, 13, 17]),
        make("s2", 571335, "Бесстыжие", "Shameless", "2011", 8.7, "драма, комедия", "Многодетный отец-одиночка Фрэнк Галлагер целыми днями пропадает в барах, а шестеро его детей учатся выживать самостоятельно в чикагском гетто.", [12, 12, 12, 12, 12, 12, 12, 12, 14, 12, 13]),
        make("s3", 277537, "Декстер", "Dexter", "2006", 8.3, "триллер, криминал, драма, детектив", "Декстер Морган — судмедэксперт полиции Майами и одновременно серийный убийца, охотящийся только на преступников, избежавших правосудия.", [12, 12, 12, 12, 12, 12, 12, 12, 10]),
        make("s4", 464963, "Игра престолов", "Game of Thrones", "2011", 9.0, "фэнтези, драма, боевик", "Семь благородных домов Вестероса ведут беспощадную борьбу за Железный трон, пока на Севере пробуждается древнее зло.", [10, 10, 10, 10, 10, 10, 7, 7]),
        make("s5", 796660, "Лучше звоните Соулу", "Better Call Saul", "2015", 8.4, "криминал, драма", "История превращения мелкого адвоката Джимми Макгилла в хитроумного криминального юриста Сола Гудмана.", [10, 10, 10, 10, 10, 13]),
        make("s6", 915196, "Очень странные дела", "Stranger Things", "2016", 8.4, "фантастика, фэнтези, триллер", "В тихом американском городке пропадает мальчик, и его друзья сталкиваются с тайными правительственными экспериментами и параллельным миром.", [8, 9, 8, 9, 9]),
        make("s7", 460586, "Пацаны", "The Boys", "2019", 8.3, "фантастика, боевик, криминал", "Отряд мстителей бросает вызов коррумпированным супергероям, злоупотребляющим своей властью и славой.", [8, 8, 8, 8, 8]),
        make("s8", 716587, "Острые козырьки", "Peaky Blinders", "2013", 8.4, "криминал, драма", "Криминальный клан Шелби в послевоенном Бирмингеме 1920-х годов захватывает власть в городе и за его пределами.", [6, 6, 6, 6, 6, 6]),
        make("s9", 502838, "Шерлок", "Sherlock", "2010", 8.9, "детектив, триллер, драма", "Гениальный сыщик Шерлок Холмс и военный врач Джон Ватсон расследуют самые запутанные преступления в современном Лондоне.", [3, 3, 4, 4]),
        make("s10", 178710, "Доктор Хаус", "House, M.D.", "2004", 8.8, "драма, детектив", "Циничный, но гениальный диагност Грегори Хаус со своей командой спасает пациентов, от которых отказались все остальные врачи.", [22, 24, 24, 16, 24, 21, 23, 22]),
        make("s11", 79848, "Клан Сопрано", "The Sopranos", "1999", 8.8, "криминал, драма", "Босс мафии Северного Джерси Тони Сопрано пытается удержать баланс между криминальной империей, семьёй и визитами к психотерапевту.", [13, 13, 13, 13, 13, 21]),
        make("s12", 1227803, "Чернобыль", "Chernobyl", "2019", 8.8, "драма, история", "Хроника аварии на Чернобыльской АЭС в апреле 1986 года и подвига ликвидаторов, предотвративших ещё большую катастрофу.", [5]),
        make("s13", 4445150, "Аркейн", "Arcane", "2021", 8.7, "фантастика, фэнтези, боевик", "Сёстры Вай и Джинкс оказываются по разные стороны баррикад в мире магии, технологий и уличной борьбы Пилтовера и Зауна.", [9, 9]),
        make("s14", 685246, "Рик и Морти", "Rick and Morty", "2013", 9.0, "фантастика, комедия", "Безумный учёный Рик Санчез и его внук Морти отправляются в опасные и абсурдные путешествия по мультивселенной.", [11, 10, 10, 10, 12, 11, 10, 10, 10]),
        make("s15", 839458, "Одни из нас", "The Last of Us", "2023", 8.0, "фантастика, драма, триллер", "Контрабандист Джоэл сопровождает девочку Элли через постапокалиптическую Америку в поисках лекарства от пандемии.", [9, 7]),
        make("s16", 1394131, "Фоллаут", "Fallout", "2024", 8.0, "фантастика, боевик, приключения", "Спустя двести лет после ядерной войны девушка из подземного убежища выходит на опасную поверхность пустошей.", [8, 8]),
        make("s17", 4365427, "Уэнсдей", "Wednesday", "2022", 8.0, "фэнтези, детектив, комедия", "Уэнсдей Аддамс поступает в академию Невермор, где учится управлять своими способностями и расследует серию загадочных убийств.", [8, 8]),
        make("s18", 681831, "Настоящий детектив", "True Detective", "2014", 8.7, "детектив, триллер, криминал", "Два детектива в Луизиане на протяжении семнадцати лет расследуют мрачное ритуальное убийство.", [8, 8, 8, 6]),
        make("s19", 1046206, "Бумажный дом", "La Casa de Papel", "2017", 8.1, "криминал, триллер, боевик", "Загадочный Профессор собирает команду авантюристов для идеального ограбления Королевского монетного двора Испании.", [13, 9, 8, 8, 10]),
        make("s20", 1032606, "Тьма", "Dark", "2017", 8.1, "фантастика, триллер, детектив", "Исчезновение детей в маленьком немецком городке раскрывает тайную связь четырёх семей и путешествий во времени.", [10, 8, 8]),
        make("s21", 682255, "Викинги", "Vikings", "2013", 8.2, "история, боевик, драма", "Сага о легендарном скандинавском воине Рагнаре Лодброке, поднявшемся из простых земледельцев в конунги.", [9, 10, 10, 20, 20, 22]),
        make("s22", 508161, "Ходячие мертвецы", "The Walking Dead", "2010", 8.0, "триллер, драма", "Шериф Рик Граймс просыпается после комы в мире, захваченном зомби, и пытается спасти выживших.", [6, 13, 16, 16, 16, 16, 16, 16, 16, 22, 24]),
        make("s23", 178707, "Сверхъестественное", "Supernatural", "2005", 8.2, "фэнтези, триллер, детектив", "Братья Сэм и Дин Винчестеры колесят по Америке на старой Импале и охотятся на нечисть.", [22, 22, 16, 22, 22, 22, 23, 23, 23, 23, 23, 23, 23, 20, 21]),
        make("s24", 77044, "Друзья", "Friends", "1994", 9.2, "комедия, мелодрама", "Шестеро друзей живут по соседству на Манхэттене, делятся мечтами, строят карьеру и влюбляются.", [24, 24, 25, 24, 24, 25, 24, 24, 23, 17]),
        make("s25", 253245, "Офис", "The Office", "2005", 8.5, "комедия", "Псевдодокументальная хроника трудовых будней филиала бумажной компании Dunder Mifflin под руководством Майкла Скотта.", [6, 22, 25, 19, 28, 26, 27, 24, 27]),
        make("s26", 195523, "Мир Дикого Запада", "Westworld", "2016", 8.0, "фантастика, триллер, драма", "В футуристическом парке развлечений андроиды начинают обретать сознание и вспоминать прошлые жизни.", [10, 10, 8, 8]),
        make("s27", 1316601, "Дом Дракона", "House of the Dragon", "2022", 8.1, "фэнтези, боевик, драма", "После смерти короля Визериса династия Таргариенов начинает бескомпромиссную борьбу за Железный трон. Предводительницей «черной» ветви становится принцесса Рейнира, а на стороне «зеленой» оказывается ее лучшая подруга и дочь десницы короля Алисента.", [10, 8, 8]),
        make("s28", 1044004, "Ведьмак", "The Witcher", "2019", 7.1, "фэнтези, приключения, драма", "Ведьмак Геральт, мутант и убийца чудовищ, на своей верной лошади по кличке Плотва путешествует по Континенту.", [8, 8, 8, 8]),
        make("s29", 1118138, "Мандалорец", "The Mandalorian", "2019", 8.0, "фантастика, фэнтези, боевик", "Одинокий мандалорец-наёмник живёт на краю обитаемой галактики, куда не дотягивается закон Новой Республики. Представитель некогда могучей расы благородных воинов теперь вынужден влачить жалкое существование среди отбросов общества.", [8, 8, 8]),
        make("s30", 1209850, "Андор", "Andor", "2022", 8.2, "фантастика, фэнтези, боевик", "Приключения разведчика Кассиана Андора в годы формирования Сопротивления.", [13, 12]),
        make("s31", 1203039, "Локи", "Marvel Studios' Loki", "2021", 7.8, "фантастика, фэнтези, боевик", "Локи попадает в таинственную организацию «Управление временными изменениями» после того, как он украл Тессеракт, и путешествует во времени, меняя историю.", [6, 6]),
        make("s32", 1203040, "Ванда/Вижн", "WandaVision", "2021", 7.4, "фантастика, фэнтези, боевик", "Ванда и Вижн — молодожены, живущие в идиллическом городке Вествью. Поначалу жизнь героев кажется им идеальной, но постепенно они понимают, что это не так.", [9]),
        make("s33", 1209203, "Сокол и Зимний солдат", "The Falcon and the Winter Soldier", "2021", 6.2, "фантастика, боевик, драма", "Сэм Уилсон — бывший военный и друг Стива Роджерса — отказывается стать следующим Капитаном Америкой, поскольку считает себя недостойным наследия Роджерса, и продолжает бороться с мировыми угрозами при поддержке военно-воздушных сил.", [6]),
        make("s34", 1320559, "Лунный рыцарь", "Moon Knight", "2022", 7.1, "фэнтези, боевик, приключения", "Бывший морпех, страдающий от диссоциативного расстройства, внезапно получает власть и силы египетского бога луны.", [6]),
        make("s35", 1160046, "Оби-Ван Кеноби", "Obi-Wan Kenobi", "2022", 6.2, "фантастика, боевик, приключения", "Джедай Оби-Ван Кеноби присматривает за юным Люком Скайуокером и прячется от охотников Империи во время изгнания на Татуине.", [6]),
        make("s36", 4295117, "Асока", "Star Wars: Ahsoka", "2023", 6.9, "фантастика, фэнтези, боевик", "Асока Тано — джедай и бывший падаван Энакина Скайуокера. Она охотится за адмиралом Трауном, чтобы найти пропавшего джедая Эзру Бриджера.", [8]),
        make("s37", 4290977, "Книга Бобы Фетта", "Star Wars: The Book of Boba Fett", "2021", 7.1, "фантастика, боевик, приключения", "Боба Фетт вместе с напарницей Феннек Шанд пытается завоевать авторитет в преступном мире, захватив территорию, когда-то принадлежавшую Джаббе Хатту.", [7]),
        make("s38", 1261534, "Что если...?", "What If...?", "2021", 6.8, "мультфильм, фантастика, боевик", "Создатели сериала представляют, что будет, если изменить некоторые важные моменты из жизни персонажей Marvel.", [9, 9, 8]),
        make("s39", 817509, "Сорвиголова", "Daredevil", "2015", 8.1, "фантастика, боевик, фэнтези", "В результате несчастного случая юный Мэтт Мердок теряет зрение, но зато все остальные его чувства усиливаются в десятки раз. Повзрослев, Мердок понимает, что хочет посвятить свою жизнь защите людей и борьбе с преступностью.", [13, 13, 13]),
        make("s40", 978853, "Каратель", "The Punisher", "2017", 7.8, "боевик, триллер, драма", "После того, как семья Фрэнка Касла была убита во время перестрелки между бандами Нью-Йорка, он решает отомстить и начинает охоту на преступников города. В криминальном мире он становится известен как Каратель.", [13, 13]),
        make("s41", 817508, "Джессика Джонс", "Jessica Jones", "2015", 7.5, "фантастика, боевик, триллер", "После трагических событий, оборвавших короткую супергеройскую карьеру Джессики Джонс, девушка пытается восстановить свою личную жизнь и свою карьеру частного детектива, расследуя таинственную активность людей со сверхспособностями в Нью-Йорке.", [13, 13, 13]),
        make("s42", 861565, "Защитники", "The Defenders", "2017", 6.6, "фантастика, фэнтези, боевик", "Сорвиголова, Джессика Джонс, Люк Кейдж и Железный Кулак объединяются для борьбы с преступностью Нью-Йорка.", [8]),
        make("s43", 924910, "Корона", "The Crown", "2016", 8.4, "драма, история, биография", "История королевы Елизаветы II с момента её свадьбы в 1947 году до настоящего времени.", [10, 10, 10, 10, 10, 10]),
        make("s44", 1117735, "Элита", "Élite", "2018", 7.4, "триллер, драма, криминал", "Трое подростков из бедных семей попадают в «Лас-Энсинас» — самую престижную школу в стране. Обеспеченным детям не нравятся новички, и начинается безжалостная битва за власть. В ход идут любые средства и методы, даже убийство.", [8, 8, 8, 8, 8, 8, 8, 8]),
        make("s45", 463401, "Академия Амбрелла", "The Umbrella Academy", "2019", 7.4, "фантастика, фэнтези, боевик", "Расформированная группа супергероев воссоединяется после смерти своего приемного отца, который готовил их к спасению мира от неизвестной угрозы. Вместе они должны продолжить его дело.", [10, 10, 10, 6]),
        make("s46", 1147693, "Половое воспитание", "Sex Education", "2019", 8.0, "драма, мелодрама, комедия", "Cтеснительный и необщительный подросток-девственник Отис живёт с мамой, которая работает секс-терапевтом. Объединившись с одноклассницей Мэйв, Отис проводит сеансы терапии для своих сверстников, чтобы помочь им разобраться с неловкими и запутанными ситуациями.", [8, 8, 8, 8]),
        make("s47", 1045553, "Озарк", "Ozark", "2017", 7.9, "триллер, драма, криминал", "Финансовый консультант Марти Бёрд вместе с женой Вэнди и остальными членами семьи вынужден тайно переехать из престижного предместья Чикаго в курортный городок Озарк штата Миссури.", [10, 10, 10, 14]),
        make("s48", 104122, "Остаться в живых", "Lost", "2004", 8.1, "фантастика, детектив, фэнтези", "Красавец-лайнер, совершающий полет из Сиднея в Лос-Анджелес, неожиданно терпит крушение. 48 пассажиров оказываются на пустынном острове посреди океана. Люди в панике. Надежда быть найденными довольно призрачна.", [25, 24, 23, 14, 17, 17]),
        make("s49", 258048, "Побег", "Prison Break", "2005", 8.4, "боевик, триллер, драма", "Майкл убежден в невиновности брата, осужденного на казнь, и решает сам восстановить справедливость. Он намеренно совершает преступление, за которое попадает в ту самую тюрьму, где сидит брат.", [22, 22, 13, 22, 10]),
        make("s50", 79564, "24 часа", "24 часа", "2001", 7.8, "боевик, триллер, драма", "Жизнь Джека Бауэра, агента контртеррористического подразделения Лос-Анджелеса, настолько насыщена событиями, что от его решений не просто каждый день, а буквально каждый час зависит жизнь многих людей.", [24, 24, 24, 24, 24, 24, 25, 24, 12]),
        make("s51", 252089, "Доктор Кто", "Doctor Who", "2005", 8.6, "фантастика, драма, комедия", "Инопланетянин-гуманоид, называющий себя Доктором, путешествует через время и пространство в космическом корабле, который снаружи выглядит как полицейская будка 50-х годов.", [14, 14, 14, 19, 13, 15, 18, 14, 14, 14, 11, 12, 10, 4]),
        make("s52", 412375, "Мерлин", "Merlin", "2008", 8.1, "фэнтези, драма, приключения", "Прибыв в королевство Камелот, юный волшебник Мерлин узнаёт о том, что король Пендрагон издал указ о запрете магии. Каждого, кто осмелится нарушить новый закон, ждёт неминуемая смерть.", [13, 13, 13, 13, 13]),
        make("s53", 1301710, "Игра в кальмара", "Ojingeo geim", "2021", 7.7, "триллер, драма", "Сон Ги-хун уже немолод, разведён, по уши погряз в долгах и сидит на шее у старенькой матери.", [9, 7, 6]),
        make("s54", 1112513, "Властелин колец: Кольца власти", "The Lord of the Rings: The Rings of Power", "2022", 6.3, "фэнтези, боевик, драма", "Несмотря на то, что наступили времена относительного мира, разрозненным королевствам предстоит противостоять возрождению зла в Средиземье.", [8, 8, 8]),
        make("s55", 306084, "Теория Большого взрыва", "The Big Bang Theory", "2006", 8.6, "комедия, мелодрама", "Два блестящих физика Леонард и Шелдон — великие умы, которые понимают, как устроена вселенная. Но их гениальность ничуть не помогает им общаться с людьми, особенно с женщинами. Всё начинает меняться, когда напротив них поселяется красавица Пенни.", [17, 23, 23, 24, 24, 24, 25, 24, 24, 24, 24, 25]),
        make("s56", 401522, "Как я встретил вашу маму", "How I Met Your Mother", "2005", 8.6, "комедия, мелодрама, драма", "«Как я встретил вашу маму» — комедия про Теда и про то, как он влюбился. Все неприятности начинаются с того, что лучший друг Теда, Маршалл, вдруг неожиданно сообщает, что он хочет сделать предложение своей давней подруге Лили, воспитательнице детского…", [22, 22, 20, 24, 24, 24, 24, 24, 24]),
        make("s57", 251568, "Клиника", "Scrubs", "2001", 8.7, "комедия, драма", "Отучившись четыре года в медицинской школе, Джон Дориан приходит работать интерном в клинику. Вместе с ним здесь же будет применять полученные знания и его лучший друг со времен колледжа Крис Терк.", [24, 22, 22, 25, 24, 22, 11, 19, 13, 9, 10]),
        make("s58", 455368, "Парки и зоны отдыха", "Parks and Recreation", "2009", 8.1, "комедия", "Простой чиновник Лесли Ноуп однажды поняла, что своей работой не приносит обществу никакой пользы. Тогда же она решает превратить заброшенный карьер практически в парк культуры и отдыха.", [6, 24, 16, 22, 22, 19, 13]),
        make("s59", 714102, "Бруклин 9-9", "Brooklyn Nine-Nine", "2013", 8.3, "комедия, криминал", "История о том, что происходит, когда у детектива, не воспринимающего ничего серьезно, появляется новый руководитель, который хочет, чтобы он рос и с уважением относился к своей должности.", [22, 23, 23, 21, 22, 18, 13, 10]),
        make("s60", 471825, "Сообщество", "Community", "2009", 8.0, "комедия", "Рассказ о студенческом сообществе, которое состоит из школьных лузеров, недавно разведенных домохозяек и пожилых людей, пытающихся сохранить трезвый ум.", [25, 24, 22, 13, 13, 13]),
        make("s61", 723959, "Кремниевая долина", "Silicon Valley", "2014", 8.4, "комедия", "История о группе гиков, готовящих к запуску собственные стартапы в высокотехнологичном центре Сан-Франциско. Они бесплатно проживают в доме миллионера, но взамен им придётся отдать по 10% прибыли от будущих проектов.", [8, 10, 10, 10, 8, 7]),
        make("s62", 557806, "Форс-мажоры", "Suits", "2011", 8.5, "драма, комедия", "Убегая после неудачной попытки сбыта наркотиков, юрист-самоучка Майк Росс, выдающий себя за выпускника Гарварда, попадает на собеседование к одному из лучших адвокатов по сделкам Нью-Йорка Харви Спектру.", [12, 16, 16, 16, 16, 16, 16, 16, 10]),
        make("s63", 412344, "Менталист", "The Mentalist", "2008", 8.1, "триллер, детектив, драма", "Патрик Джейн - детектив и независимый консультант из Калифорнийского Бюро Расследований (КБР), он использует свои отточенные, как лезвие, навыки наблюдения для раскрытия тяжких преступлений.", [23, 23, 23, 24, 22, 22, 12]),
        make("s64", 409640, "Касл", "Castle", "2009", 8.1, "драма, мелодрама, комедия", "Знакомьтесь, Ричард Касл - успешный писатель детективного жанра, который в последней книге убил своего главного героя.", [10, 24, 24, 23, 24, 23, 23, 22]),
        make("s65", 243595, "Кости", "Bones", "2005", 8.0, "драма, криминал, детектив", "Доктор Темперанс Бреннан - блестящий, но одинокий антрополог, получает то, чего она меньше всего желала – напарника.", [22, 22, 15, 26, 22, 23, 13, 24, 24, 22, 22, 12]),
        make("s66", 355828, "Мыслить как преступник", "Criminal Minds", "2005", 8.1, "триллер, драма, криминал", "В Сиэтле за короткое время пропали без вести четыре молодые девушки. Возникает версия, что в городе появился серийный маньяк-убийца.", [22, 23, 20, 26, 23, 24, 23, 23, 24, 23, 22, 22, 22, 15, 10, 10, 6, 10]),
        make("s67", 428930, "Обмани меня", "Lie to Me", "2009", 8.1, "триллер, драма, криминал", "Доктор Лайтман считает, что все врут. И чтобы доказать это, ему достаточно всего лишь пару минут пообщаться с человеком. Любое движение, жест, любое неосторожное слово могут выдать в вас лжеца. Надо лишь уметь это увидеть.", [13, 22, 13]),
        make("s68", 277535, "Анатомия страсти", "Grey's Anatomy", "2005", 8.2, "драма, мелодрама", "В центре событий — молодая женщина-хирург Мередит Грей, дочь известного врача Эллис Грей. Она, как и её коллеги — такие же начинающие врачи, как она — работает в городской больнице Сиэтла.", [9, 27, 25, 16, 24, 24, 22, 24, 24, 24, 24, 24, 24, 24, 25, 21, 17, 20, 20, 10, 18, 18, 6]),
        make("s69", 1011528, "Хороший доктор", "The Good Doctor", "2017", 8.0, "драма", "История молодого талантливого врача с синдромом саванта, обладающего уникальными способностями - невероятной памятью и фантастической чувствительностью к проблемам, вспыхивающим внутри человеческого организма.", [18, 18, 20, 20, 18, 22, 10]),
        make("s70", 859908, "Мистер Робот", "Mr. Robot", "2016", 7.8, "триллер, драма, криминал", "История молодого программиста Эллиота, страдающего социофобией и решившего, что единственный приемлемый для него способ взаимодействия с людьми — это профессия хакера.", [10, 12, 10, 13]),
        make("s71", 863829, "Последнее королевство", "The Last Kingdom", "2015", 7.9, "боевик, драма, история", "Времена правления короля Уэссекса Альфреда Великого, сумевшего отвоевать английские земли у датских викингов — данов.", [8, 8, 10, 10, 10]),
        make("s72", 1415690, "Викинги: Вальхалла", "Vikings: Valhalla", "2022", 6.9, "история, боевик, драма", "Рассказ о попытке викингов завоевать Англию, путешествии Лейфа Эрикссона в Америку, а также о драматической истории любви, вражды и мести на фоне распространения христианства среди викингов.", [8, 8, 8]),
        make("s73", 257386, "Рим", "Rome", "2005", 8.4, "драма, история, боевик", "Действие сериала начинается в 52 году до н.э., когда Гай Юлий Цезарь завоевывает Галлию после восьмилетней войны и готовится возвращаться в Рим.", [12, 10]),
        make("s74", 469619, "Спартак: Кровь и песок", "Spartacus: Blood and Sand", "2010", 8.3, "боевик, драма, мелодрама", "«Спартак: Кровь и песок» – это жесткий и выразительный рассказ о самом знаменитом из римских гладиаторов. Спартака разлучили с любовью всей его жизни и заставили выходить на арену, где смерть – лучшее развлечение для толпы.", [13, 10, 10]),
        make("s75", 271970, "Тюдоры", "The Tudors", "2007", 8.0, "драма, мелодрама, военный", "Публичная и тайная жизнь представителей династии Тюдоров — противоречивого периода истории Англии. Процветание и разорение, мудрость королей и деспотия тиранов, скрытые аспекты жизни величайших деятелей того времени.", [10, 10, 8, 10]),
        make("s76", 846892, "Бойтесь ходячих мертвецов", "Fear the Walking Dead", "2015", 7.0, "ужасы, фантастика, триллер", "Действия сериала происходят параллельно с событиями зомби-апокалипсиса, показанными в сериале «Ходячие мертвецы», но в совершенно другом месте — Лос-Анджелесе.", [6, 15, 16, 16, 16, 17, 17, 13]),
        make("s77", 77043, "Зачарованные", "Charmed", "1998", 7.8, "фэнтези, драма, детектив", "Три совершенно не похожих друг на друга сестры возвращаются в бабушкин особняк, где они провели своё детство. Младшая, Фиби, находит на чердаке старинную «Книгу Таинств» и с её помощью пробуждает в себе и в сёстрах волшебные силы.", [22, 22, 22, 22, 20, 23, 22, 22]),
        make("s78", 81344, "Баффи — истребительница вампиров", "Buffy the Vampire Slayer", "1997", 7.2, "ужасы, фэнтези, боевик", "Старшеклассница Баффи Саммерс переезжает из Лос-Анджелеса в городок Саннидейл. Никто не знает, что Баффи — не простая школьница, а Избранная, которой суждено сражаться с демонами, вампирами и силами зла.", [13, 22, 22, 22, 22, 22, 22]),
        make("s79", 962012, "Ривердейл", "Riverdale", "2017", 6.5, "драма, мелодрама, криминал", "Сериал расскажет о жизни и приключениях жизнерадостного и никогда не унывающего подростка Арчи Эндрюса, а также Бэтти Купер, Вероники Лодж и их друзей из Ривердэйла.", [13, 22, 22, 19, 19, 22, 20]),
        make("s80", 582358, "13 причин почему", "13 Reasons Why", "2017", 7.3, "триллер, драма, детектив", "Однажды Клэй Дженсен находит на пороге своего дома коробку с аудиокассетами, записанными Ханной Бейкер. Он был влюблен в эту девушку в школе, пока она однажды не покончила жизнь самоубийством.", [13, 13, 13, 10]),
        make("s81", 1178445, "Эйфория", "Euphoria", "2019", 7.5, "драма, мелодрама, криминал", "17-летняя Ру Беннетт возвращается домой после лечения в реабилитационной клинике. Не имея ни малейшего желания завязывать с наркотиками, она немедленно берётся за старое.", [10, 8, 8]),
        make("s82", 986788, "Наследники", "Succession", "2018", 8.1, "драма, комедия", "Логан Рой — влиятельный пожилой глава международного медийного конгломерата Waystar Royco. В будущем правление компанией должен принять старший сын, но прежде всей семье придется пережить интриги, предательство и неприкрытую борьбу за власть.", [10, 10, 9, 10]),
        make("s83", 2000461, "Белый лотос", "The White Lotus", "2021", 7.6, "драма, комедия", "В течение недели постояльцы дорогого отеля на гавайском курорте попытаются расслабиться и забыть обо всех невзгодах. Но вряд ли им это светит: вскоре паутина интриг окутает райское место.", [6, 7, 8]),
        make("s84", 4481731, "Медведь", "The Bear", "2022", 7.7, "драма, комедия", "Молодой шеф-повар возвращается в Чикаго, чтобы управлять семейным рестораном.", [8, 10, 10, 10, 9]),
        make("s85", 1343318, "Разделение", "Severance", "2022", 8.1, "фантастика, триллер, драма", "Руководство компании Lumon Industries придумало новый способ контролировать повседневную деятельность своих сотрудников — «процедуру разделения», отделяющую рабочие воспоминания от обычных.", [9, 10]),
        make("s86", 1045172, "Йеллоустоун", "Yellowstone", "2018", 8.6, "драма, боевик", "Йеллоустоун – первый в мире национальный парк, одно из самых посещаемых мест в США. Но здесь, на границе цивилизации, происходит много такого, чего не видят туристы, что не освещается средствами массовой информации.", [9, 10, 10, 10, 14]),
        make("s87", 1421587, "Миротворец", "Peacemaker", "2022", 8.0, "фантастика, фэнтези, боевик", "История весьма комичного и очень патриотичного суперзлодея, убивающего всех на своем пути. Его ждут нелегкие поиски преступников, безумные драки и, что самое невероятное, попытки помириться с отцом.", [8, 8]),
        make("s88", 767379, "Фарго", "Fargo", "2014", 8.3, "триллер, драма, криминал", "Первый сезон. В январе 2006 года Лорн Малво, преступник и социопат, проезжает через провинциальный городок Бемиджи, штат Миннесота.", [10, 10, 10, 11, 10]),
        make("s89", 932068, "Табу", "Taboo", "2019", 7.8, "триллер, драма, детектив", "Искатель приключений Джеймс Кезайя Делейни строит свою собственную корабельную империю в начале XIX века.", [8]),
        make("s90", 1219257, "Воин", "Warrior", "2019", 8.2, "боевик, драма, криминал", "Конец XIX века. Молодой китайский эмигрант, неплохо владеющий боевыми искусствами, приезжает в Сан-Франциско и сразу же оказывается в эпицентре бандитских войн в местном Чайнатауне.", [10, 10, 10]),
        make("s91", 518192, "Аббатство Даунтон", "Downton Abbey", "2010", 8.5, "драма, мелодрама, история", "1912 год. Англия. Наследник титула графа Грэнтэма, живущего с семьей в своем родовом имении Даунтон, погибает на «Титанике».", [7, 9, 9, 9, 9, 9]),
        make("s92", 655800, "Чёрное зеркало", "Black Mirror", "2011", 8.5, "фантастика, триллер, драма", "За последние годы технологии всесторонне изменили нашу жизнь, прежде чем мы успели опомниться и усомниться в них.", [3, 4, 6, 6, 4, 5, 6]),
        make("s93", 386715, "Компьютерщики", "The IT Crowd", "2006", 7.8, "комедия", "Действие сериала происходит в офисах «Reynholm Industries» — вымышленной британской корпорации, расположенной в центре Лондона.", [6, 6, 6, 7]),
        make("s94", 1159922, "Тёмные начала", "His Dark Materials", "2019", 7.8, "фантастика, фэнтези, драма", "Юной Лире Белакве суждено освободить свой мир из тисков Магистериума, который подавляет связь людей с магией и их животными духами, известными как деймоны.", [8, 7, 8]),
        make("s95", 708065, "Тень и кость", "Shadow and Bone", "2021", 7.1, "фэнтези, боевик, драма", "В мире, разделенном на две части барьером вечной темноты, где сверхъестественные существа питаются человеческой плотью, девушка-солдат обнаруживает в себе невероятную силу, которая может объединить страну. Но против нее строят заговоры опасные силы.", [8, 8]),
        make("s96", 492613, "Волчонок", "Teen Wolf", "2011", 8.0, "фэнтези, боевик, триллер", "Сериал крутится вокруг молодого игрока в лакросс по имени Скотт Маккол. Однажды ночью он блуждал по лесу в поисках трупа и подвергся нападению оборотня. Ему удалось убежать, получив лишь небольшой укус.", [12, 12, 24, 12, 20, 20]),
        make("s97", 453191, "Дневники вампира", "The Vampire Diaries", "2009", 7.9, "драма, фэнтези, ужасы", "Прошло всего четыре месяца после трагической аварии, в которой погибли их родители, и 17-летняя Елена Гилберт и ее 15-летний брат Джереми все еще пытаются оправиться от потери и вернуться к нормальной жизни.", [22, 22, 22, 23, 22, 22, 22, 17]),
        make("s98", 762203, "Первородные", "The Originals", "2013", 8.1, "фэнтези, драма, детектив", "Ребекка, Клаус и Элайджа в 1920-х годах активно участвовали в жизни Нового Орлеана. Они тайно управляли его жителями, сделав его очень удобным для жизни сверхъестественных существ.", [22, 22, 22, 13, 13]),
        make("s99", 1120247, "Наследие", "Legacies", "2018", 7.6, "фэнтези, драма, детектив", "Рассказ о следующем поколении сверхъестественных существ в Школе Сальваторе для молодых и одаренных.", [16, 16, 16, 20]),
        make("s100", 585595, "Однажды в сказке", "Once Upon a Time", "2011", 7.9, "фэнтези, мелодрама, приключения", "Жизнь 28-летней Эммы Свон меняется, когда ее 10-летний сын Генри, от которого она отказалась много лет назад, находит Эмму и объявляет, что она является дочерью Прекрасного Принца и Белоснежки.", [22, 22, 22, 23, 23, 22, 22]),
        make("s201", 582314, "Гримм", "Grimm", "2012", 7.9, "фэнтези, ужасы, драма", "Действие происходит в современном Портленде, где детектив из отдела убийств узнаёт, что он является потомком группы охотников, известных как «Гриммы», которые сражаются, чтобы сохранить человечество в безопасности от сверхъестественных существ.", [22, 22, 22, 22, 21, 13]),
        make("s202", 733493, "Сотня", "The 100", "2014", 7.3, "фантастика, боевик, драма", "События в сериале начинают разворачиваться по прошествии девяносто семи лет после того, как всю цивилизацию уничтожила страшная атомная война.", [13, 16, 16, 13, 13, 13, 16]),
        make("s203", 77046, "Секретные материалы", "The X Files", "1993", 8.2, "фантастика, детектив, ужасы", "Агентам ФБР Дане Скалли и Фоксу Малдеру поручают работу над проектом «Секретные материалы». Это архив нераскрытых дел, связанных с паранормальными явлениями.", [24, 25, 24, 24, 21, 22, 22, 21, 19, 6, 10]),
        make("s204", 394375, "Блудливая Калифорния", "Californication", "2008", 8.1, "драма, комедия", "Известный писатель Хэнк Муди переживает творческий и личностный кризис. За пять лет он не написал ни строчки, лишился любимой женщины и окончательно погряз в пороках: марихуане, алкоголе и однодневных связях.", [12, 12, 12, 12, 12, 12, 12]),
        make("s205", 1071384, "Конец ***го мира", "The End of the F***ing World", "2017", 7.6, "триллер, драма, мелодрама", "Джеймсу семнадцать и он уверен, что он - психопат. Алисе тоже семнадцать, она - капризная новенькая девчонка в школе. Они с пол-оборота заводят подростковый роман, и Алиса уговаривает Джеймса начать поиски её отца. Джеймсу от Алисы тоже кое-что нужно.", [8, 8]),
        make("s206", 741231, "Чёрный список", "The Blacklist", "2013", 7.6, "триллер, драма, криминал", "На протяжении десятилетий бывший правительственный агент Рэймонд Реддингтон был одним из самых разыскиваемых беглецов ФБР. Неожиданно он решает сдаться...", [22, 22, 23, 22, 22, 22, 19, 22, 22, 22]),
        make("s207", 4540940, "Задача трёх тел", "The Three-Body Problem", "2023", 7.7, "фантастика, детектив, триллер", "В 2006 году нанотехнолог становится свидетелем череды странных событий в мировой науке — эксперименты на ускорителях частиц дают противоречивые результаты, из-за чего ученые, считая, что предел познания Вселенной достигнут, совершают самоубийства.", [30]),
        make("s208", 591929, "Гравити Фолз", "Gravity Falls", "2012", 8.9, "мультфильм, комедия, детектив", "Приключения двойняшек Диппера и Мэйбл, которые проводят летние каникулы у двоюродного дедушки в городке под названием Гравити Фолз.", [20, 20]),
        make("s209", 84358, "Твин Пикс", "Twin Peaks", "1990", 8.3, "триллер, драма, криминал", "На берегу озера находят завёрнутое в полиэтилен тело старшеклассницы Лоры Палмер. В ходе расследования перед внимательными взглядами агента ФБР Купера, шерифа Трумана и его помощников проходят разные жители Твин Пикс.", [8, 22, 18]),
        make("s210", 737644, "Острые предметы", "Sharp Objects", "2018", 7.5, "триллер, драма, криминал", "Камилла Прикер, не особо удачливый репортер одной из не особо успешных газет Чикаго, мечтает о блестящей карьере.", [8]),
        make("s211", 947758, "Большая маленькая ложь", "Big Little Lies", "2017", 8.2, "детектив, драма, криминал", "На благотворительном балу в школе происходит убийство, однако имя жертвы неизвестно. История о нескольких месяцах, предшествовавших происшествию - рассказ о пяти семьях, чьи дети ходят в один класс. Все эти семьи загадочным образом связаны с убийством.", [7, 7]),
        make("s212", 1228254, "Любовь, смерть и роботы", "Love, Death & Robots", "2019", 8.2, "мультфильм, фантастика, комедия", "Короткометражные фильмы на фантастические темы.", [18, 8, 9, 10]),
        make("s213", 94222, "Квантовый скачок", "Quantum Leap", "1989", 8.1, "фантастика, приключения, боевик", "1995 год. Разработав теорию о том, что человек может путешествовать во времени в пределах продолжительности собственной жизни, доктор Сэм Беккет на базе в пустынях Нью-Мехико возглавил сверхсекретный проект, названный «Квантовый Скачок» (Quantum Leap).", [8, 22, 22, 22, 22]),
        make("s214", 4476885, "Извне", "From", "2022", 7.6, "ужасы, фантастика, триллер", "Затерянный в лесу городок пленяет каждого, кому не посчастливилось туда попасть — покинуть это место невозможно.", [10, 10, 10, 10]),
        make("s215", 1282229, "Полуночная месса", "Midnight Mass", "2021", 7.2, "ужасы, фэнтези, драма", "С прибытием молодого харизматичного священника «умирающий» городок наполняется невероятными чудесами, зловещими тайнами и ожившей верой.", [7]),
        make("s216", 4526286, "Декстер: Новая кровь", "Dexter: New Blood", "2021", 7.7, "драма, криминал, детектив", "Декстер Морган живет под вымышленным именем в северной части штата Нью-Йорк. Он пытается забыть свое темное прошлое, но в городе происходит ряд загадочных похищений и убийств. Эти мрачные события заставляют Декстера снова вернуться к своему невеселому ремеслу.", [10]),
        make("s217", 5626999, "Декстер: Первородный грех", "Dexter: Original Sin", "2024", 7.9, "драма, криминал, детектив", "1991 год, Майами. Студент Декстер Морган, с ранних лет испытывающий тягу к насилию, проходит стажировку в полиции и пытается справиться с психологической травмой после смерти матери.", [10]),
        make("s218", 5165951, "Олененок", "Baby Reindeer", "2024", 7.2, "драма, комедия, триллер", "Лондон, 2015 год. Молодой неудачник Донни Данн пытается реализоваться в комедии, а пока живёт у мамы своей бывшей девушки и работает в баре.", [7]),
        make("s219", 1331649, "Медленные лошади", "Slow Horses", "2022", 7.9, "триллер, детектив", "После неудачной миссии агента британской разведки Ривера Картрайта ссылают в Слоу-Хаус. Там собраны такие же провинившиеся агенты, которые выполняют скучные задачи для деспотичного босса Джексона Лэмба.", [6, 6, 6, 6, 6, 6]),
        make("s220", 4760854, "Король Талсы", "Tulsa King", "2022", 7.6, "драма, криминал, комедия", "Осужденный нью-йоркский мафиози Дуайт Манфреди по прозвищу Генерал спустя четверть века выходит на свободу. Босс отправляет его в глушь — в Талсу, штат Оклахома — для организации там криминальной сети.", [9, 10, 10, 10]),
        make("s221", 4420223, "Мэр Кингстауна", "Mayor of Kingstown", "2021", 7.6, "триллер, драма, криминал", "Провинциальный Кингстаун находится в полном упадке, единственная приносящая доход отрасль — тюремный бизнес. Городком неофициально управляет семья Макласки, которая контролирует и заключенных, и полицию, и местную власть.", [10, 10, 10, 10]),
        make("s222", 1309707, "Тед Лассо", "Ted Lasso", "2020", 8.5, "комедия, спорт", "Тренер сборной колледжа Канзаса по американскому футболу Тед Лассо — неисправимый оптимист, всеобщий любимец и звезда YouTube.", [10, 12, 13, 10]),
        make("s223", 869554, "Шиттс Крик", "Schitt's Creek", "2015", 8.0, "комедия", "Джонни Роуз — миллиардер, сделавший состояние на сети видеосалонов, его жена — актриса мыльных опер и двое детей — хипстер Дэвид и светская львица Алексис.", [13, 13, 13, 13, 14, 15]),
        make("s224", 589167, "Американская история ужасов", "American Horror Story", "2011", 7.9, "ужасы, фантастика, триллер", "Первый сезон. Семейство Хармонов переезжает из Бостона в Лос-Анджелес, чтобы начать новую жизнь, и поселяются в старинном отреставрированном особняке, не представляя, что его предыдущие жильцы так и не нашли покоя после смерти. Второй сезон.", [12, 13, 13, 13, 12, 10, 11, 10, 9, 10, 10, 9, 13]),
        make("s225", 661938, "Стрела", "Arrow", "2013", 7.4, "фантастика, боевик, драма", "После кораблекрушения плейбой миллиардер Оливер Куин пропадает и считается погибшим в течение пяти лет, после чего его обнаруживают живым на затерянном острове в Тихом океане.", [23, 23, 23, 23, 23, 23, 22, 11]),
        make("s226", 804748, "Готэм", "Gotham", "2014", 7.7, "фантастика, боевик, триллер", "Детектив Джеймс Гордон приступает к работе в департаменте полиции Готэма. Город потрясает убийство Томаса и Марты Уэйн, влиятельных предпринимателей и филантропов, и Гордон берётся расследовать это дело.", [22, 22, 22, 22, 12]),
        make("s227", 822704, "Константин", "Constantine", "2014", 7.0, "ужасы, фэнтези, триллер", "Бывалый охотник на демонов и оккультист Джон Константин специализируется на задании жару аду. Вооруженный таинственными знаниями темных искусств и своим острым умом, он ведет неравную борьбу…ну или по крайней мере вел.", [13]),
        make("s228", 893621, "Люцифер", "Lucifer", "2016", 7.7, "фэнтези, драма, криминал", "Заскучавший и несчастный повелитель преисподней Люцифер Морнингстар оставил свой престол и отправился в современный Лос-Анджелес, где основал ночной клуб «Lux».", [13, 18, 26, 11, 16, 10]),
        make("s229", 585727, "Благие знамения", "Good Omens", "2019", 7.8, "фэнтези, комедия, драма", "Ангел Азирафель и демон Кроули несколько тысяч лет живут среди людей и за это время успели подружиться, хотя это и противоречит строгим правилам небесной и адской канцелярий.", [6, 6, 1]),
        make("s230", 574740, "Песочный человек", "The Sandman", "2022", 7.1, "ужасы, фэнтези, боевик", "В результате тайного ритуала повелитель снов Морфей оказывается в плену у оккультиста. Спустя 100 лет ему удается бежать. В его отсутствие мир сильно изменился. Теперь Морфею предстоит вернуть былую силу, возродить свое царство и понять, как изменился он сам.", [11, 12]),
        make("s231", 818185, "Конь БоДжек", "BoJack Horseman", "2014", 8.5, "мультфильм, драма, комедия", "Сюжет разворачивается вокруг коня по имени БоДжек, который хлещет виски, его бывшей возлюбленной и его друга-человека.", [13, 12, 12, 12, 12, 16]),
        make("s232", 77164, "Симпсоны", "The Simpsons", "1989", 8.4, "мультфильм, комедия", "Семейство Симпсонов — папаша Гомер, мама Мардж, дочери Лиза и маленькая Мэгги, и несносный подросток Барт — проживают в среднестатистическом городке Спрингфилд.", [13, 22, 24, 22, 22, 25, 25, 25, 25, 23, 22, 21, 22, 22, 22, 21, 22, 22, 20, 21, 23, 22, 22, 22, 22, 22, 22, 22, 21, 23, 22, 22, 22, 23, 18, 21, 18, 11]),
        make("s233", 79920, "Футурама", "Futurama", "1999", 8.2, "мультфильм, фантастика, комедия", "По нелепой случайности Фрай попадает в будущее — в 3000 год, где его ждут верные друзья в лице безумного робота Бендера и одноглазой Лилы.", [13, 19, 22, 18, 4, 26, 27, 10, 10, 10, 10]),
        make("s234", 161252, "Южный Парк", "South Park", "1997", 8.2, "мультфильм, комедия", "Приключения четырёх мальчиков и их друзей, живущих в маленьком городке Южный Парк, штат Колорадо.", [13, 18, 17, 17, 14, 17, 15, 14, 14, 14, 14, 14, 14, 14, 14, 14, 10, 10, 10, 10, 10, 10, 10, 4, 8, 9, 5, 5, 6]),
        make("s235", 161101, "Гриффины", "Family Guy", "1999", 7.7, "мультфильм, комедия", "Типичная американская семья, члены которой способны разбить все возможные стереотипы. А говорящая собака с сигаретой и сухим мартини... А грудной малыш, мечтающий поработить весь мир... Разве это отклонение? Это катарсис в каждом эпизоде!", [7, 21, 22, 27, 19, 13, 16, 21, 18, 23, 22, 21, 18, 20, 20, 20, 20, 20, 20, 20, 20, 16, 21, 17]),
        make("s236", 6058297, "Декстер: Воскрешение", "Dexter: Resurrection", "2025", 8.5, "драма, криминал, детектив", "Чудом избежавший смерти Декстер Морган отчаянно хочет сблизиться с сыном Гаррисоном, но боится ему навредить, ведь на мужчину ведет охоту бывший сослуживец. А в городе тем временем появляется опасный враг: миллиардер-психопат, манипулирующий людьми, и его телохранительница. Дорога к семейному счастью для Декстера рискует вновь стать кровавой.", [10, 9]),
        make("s237", 1007472, "Планета Земля 2", "Planet Earth II", "2016", 9.1, "документальный", "Дэвид Аттенборо демонстрирует невероятные по красоте пейзажи, заповедные и малоизученные уголки Земли.", [6]),
        make("s238", 982730, "Гранд тур", "The Grand Tour", "2016", 8.9, "ток-шоу, комедия, спорт", "Автомобильные обзоры, приключения по всему миру, встречи со знаменитостями и юмор, который является непременным атрибутом каждого выпуска.", [13, 11, 14, 4, 4, 1]),
        make("s239", 984001, "Алое сердце", "Dalui yeonin - bobogyungsim Ryeo", "2016", 8.9, "мелодрама, драма, фэнтези", "Во время солнечного затмения девушка из XXI века Ко Ха-джин попадает в прошлое, во времена государства Корё. Она просыпается в 941 году в теле 16-летней аристократки Хэ-cу. Она помнит всё, но не может вернуться обратно и вынуждена жить по законам старого мира.", [20]),
        make("s240", 1040419, "Детство Шелдона", "Young Sheldon", "2017", 8.8, "комедия", "История о непростом детстве вундеркинда Шелдона Купера. Родители юного гения не разделяют увлечения сына наукой: его мать очень религиозна, а отец, бывший футбольный тренер, предпочитает проводить вечера в компании пива и телевизора. Со сверстниками тоже...", [22, 22, 21, 18, 22, 22, 14]),
        make("s241", 1006699, "Учитель Ким, доктор Романтик", "Nangmandakteo Kim Sabu", "2016", 8.7, "драма, мелодрама", "Пу Ён-джу когда-то был известным хирургом, его даже называли Руки Бога. Но однажды он просто исчез, и никто не знал, куда. Сейчас Ён-джу — простой учитель, который любит называть себя романтичным доктором. Кан Дон-джу стал врачом, чтобы победить, Юн...", [21, 16, 16]),
        make("s242", 1142153, "Новичок", "The Rookie", "2018", 8.4, "боевик, драма, криминал", "Начинать с чистого листа всегда нелегко, особенно для уроженца маленького городка Джона Нолана, который после перевернувшего его жизнь случая решил воплотить в жизнь давнюю мечту и вступить в ряды полиции Лос-Анджелеса. Возрастного новичка встречают с...", [20, 20, 14, 22, 22, 10, 18, 18]),
        make("s243", 994468, "Удивительная миссис Мейзел", "The Marvelous Mrs. Maisel", "2017", 8.4, "драма, комедия", "Нью-Йорк, 1958 год. Домохозяйка Мириам Мейзел внезапно обнаруживает у себя скрытый талант к стендапу.", [8, 10, 8, 8, 9]),
        make("s244", 996611, "Демон", "Dokkaebi", "2016", 8.4, "фэнтези, мелодрама, драма, комедия", "Бессмертный демон токкэби много лет живет среди смертных и порядком устал от жизни. Но если ты волшебное существо, есть лишь один способ поставить точку и покинуть бренный мир — жениться на смертной. Избранницей демона становится девушка, которая может...", [16]),
        make("s245", 821565, "Нарко", "Narcos", "2015", 8.4, "криминал, драма", "Хроника криминальной жизни колумбийского наркобарона Пабло Эскобара.", [10, 10, 10]),
        make("s246", 991739, "Дрянь", "Fleabag", "2016", 8.3, "драма, комедия", "История остроумной сексуально озабоченной и упивающейся своими горестями женщины, которая бросается на баррикады повседневности современного Лондона.", [6, 6]),
        make("s247", 958607, "Леди Баг и Супер-Кот", "Miraculous: Tales of Ladybug & Cat Noir", "2015", 8.3, "мультфильм, фэнтези, детский, боевик, мелодрама, приключения, семейный", "С виду обычные старшеклассники Эдриан и Маринетт при малейшей угрозе Парижу становятся Леди Баг и Супер-котом. Их миссия — захватить акум (тёмных бабочек), которые превращают людей в суперзлодеев. Когда супергерои объединяются, оба не знают истинной...", [26, 26, 28, 26, 27, 25]),
        make("s248", 581937, "Карточный домик", "House of Cards", "2013", 8.3, "драма", "Амбициозный конгрессмен от Демократической партии Фрэнк Андервуд в обмен на обещание сделать его госсекретарём помогает Гаррету Уокеру стать президентом США. Однако после выборов глава администрации президента Линда Васкес сообщает Андервуду, что он не...", [13, 13, 13, 13, 13, 8]),
        make("s249", 4890629, "Трепет сердца", "Heartstopper", "2022", 8.2, "драма, мелодрама", "Сериал о школе, любви и взрослении, где главные герои Чарли и Ник начинают понимать, что их дружба на самом деле может быть чем-то большим.", [8, 8, 8]),
        make("s250", 1006739, "Фея тяжёлой атлетики", "Yeokdoyojeong Gim Bokju", "2016", 8.2, "мелодрама, спорт, комедия", "История о 20-летней тяжёлоатлетке и её первой любви.", [16]),
        make("s251", 417846, "Сыны анархии", "Sons of Anarchy", "2008", 8.2, "триллер, драма, криминал", "Сериал рассказывает о клубе байкеров, которые пытаются защитить свой городок от наркотиков и влияния извне, хотя сами грешат торговлей оружием. Молодой лидер клуба не слишком уверен в том, что выбрал правильный путь, и пытается что-то изменить, к...", [13, 13, 13, 14, 13, 13, 13]),
        make("s252", 1002677, "Стыд", "Skam", "2015", 8.1, "драма, мелодрама", "Сериал о жизни пяти подруг из старшей школы «Hartvig Nissens» в Осло. На примере Евы, Нуры, Вильде, Крис и Саны мы можем увидеть, какие события переживают норвежские подростки в повседневной жизни: первая любовь и измены, дружба и предательство,...", [11, 12, 10, 10]),
        make("s253", 574688, "Родина", "Homeland", "2011", 8.1, "триллер, драма, криминал, детектив", "Сержант морской пехоты ВМФ США Николас Броуди возвращается домой после восьми лет отсутствия без вести в Ираке. Кэрри Мэтисон, офицер ЦРУ, подозревает, что он причастен к подготовке террористической атаки на Америку.", [12, 12, 12, 12, 12, 12, 12, 12]),
        make("s254", 585100, "Мой маленький пони: Дружба – это чудо", "My Little Pony: Friendship Is Magic", "2010", 8.1, "мультфильм, мюзикл, детский, фантастика, фэнтези, драма, комедия, приключения", "Главная героиня — единорог по имени Твайлайт Спаркл, ученица Принцессы Селестии, которая всё время сидела за книгами и не желала ни с кем общаться. Видя, как героиня зарылась с головой в учёбу, Принцесса даёт ей задание найти друзей и посылает Твайлайт и...", [26, 26, 13, 26, 26, 26, 26, 26, 26]),
        make("s255", 582359, "В поле зрения", "Person of Interest", "2011", 8.0, "фантастика, боевик, триллер, драма, криминал, детектив", "Мистер Финч — загадочный миллиардер, разработавший компьютерную программу, которая предсказывает будущих жертв преступлений. Финч нанимает Риза — бывшего агента ЦРУ, предполагаемо, мертвого, чтобы помочь остановить эти преступления, используя ресурсы и...", [23, 22, 23, 22, 13]),
        make("s256", 412342, "Грань", "Fringe", "2008", 8.0, "фантастика, триллер, драма, детектив", "Оливия Данэм – молодой агент ФБР – вынуждена работать со штатом ученых, чтобы расследовать паранормальные явления.", [20, 23, 22, 22, 13]),
        make("s257", 1007426, "Рассказ служанки", "The Handmaid's Tale", "2017", 7.9, "фантастика, триллер, драма", "Действие разворачивается в будущем, в республике Гилеад, где у власти стоят военные. В стране жестокие порядки и нравы, уважением в обществе пользуются только офицеры и их жёны. Помимо тоталитарного устройства общества, в мире будущего есть серьёзная...", [10, 13, 13, 10, 10, 10]),
        make("s258", 1007962, "Супер Крылья: Джетт и его друзья", "Super Wings!", "2015", 7.8, "мультфильм, фантастика, приключения, детский", "Симпатичный самолётик Джетт путешествует по миру, доставляя посылки детям. Иногда во время выполнения заданий Джетт сталкивается с трудностями, и на помощь ему приходят верные друзья — команда бесстрашных трансформеров-самолётиков.", [52, 52, 40, 40, 38, 40]),
        make("s259", 462649, "Ночной администратор", "The Night Manager", "2016", 7.7, "триллер, драма, криминал, детектив", "Бывший британский солдат Джонатан Пайн работает администратором в роскошном отеле Каира, но его жизнь кардинально меняется, когда его втягивают в мир шпионажа. Пайн соглашается помочь разведке в слежке за международным бизнесменом, подозреваемым в создании...", [6, 6]),
        make("s260", 415001, "Настоящая кровь", "True Blood", "2008", 7.7, "фэнтези, триллер, драма, мелодрама, детектив", "События разворачиваются в небольшом городке в пригороде Нового Орлеана. С тех пор, как японцы изобрели синтетическую кровь “True Blood”, у вампиров отпала необходимость убивать простых смертных. Два года назад вампиры покинули свои гробы и официально...", [12, 12, 12, 12, 12, 10, 10]),
        make("s261", 405614, "Барашек Шон", "Shaun the Sheep", "2007", 7.7, "мультфильм, комедия, семейный", "Сообразительный барашек Шон по праву считается вожаком стада. Он постоянно втягивает своих собратьев в различные комические ситуации, переворачивая все вверх дном на родной ферме. Шон и его приятели постоянно вьются вокруг овчарки по кличке Битцер, которая...", [40, 40, 20, 30, 20, 10]),
        make("s262", 1254433, "Я никогда не...", "Never Have I Ever", "2020", 7.6, "драма, комедия", "Девушка-подросток индийского происхождения пытается стать популярной, но это оказывается не так просто.", [10, 10, 10, 10]),
        make("s263", 581129, "Новенькая", "New Girl", "2011", 7.6, "мелодрама, комедия", "Комедия о сексуальных отношениях мужчин и женщин. В центре сюжета – Джессика, оптимистичная, но несчастная в любви учительница начальной школы, которая после последнего разрыва въезжает в квартиру, где уже живут три парня.", [24, 25, 23, 22, 22, 22, 8]),
        make("s264", 581500, "Две девицы на мели", "2 Broke Girls", "2011", 7.6, "комедия", "Комедия о двух девушках, которые работают официантками в забегаловке, и которых объединяет общая мечта – открыть успешный бизнес. Конечно, как только они найдут деньги для этого. Колкая, знающая жизнь Макс работает на двух работах только чтобы свести концы...", [24, 24, 24, 22, 22, 21]),
        make("s265", 229861, "Звездные войны: Войны клонов", "Star Wars: The Clone Wars", "2008", 7.6, "мультфильм, фантастика, фэнтези, боевик, драма, приключения", "Великая Армия Республики, ведомая Йодой, Мейсом Винду, Оби-Ваном Кеноби и другими рыцарями-джедаями, сражается против Новой Армии Дроидов сепаратистов.", [22, 22, 22, 22, 20, 13, 12]),
        make("s266", 719762, "Люпен", "Lupin", "2021", 7.5, "криминал, детектив, драма, боевик", "Сенегальский иммигрант Ассан Диоп планирует похитить выставленное на аукцион в Лувре колье Марии-Антуанетты. 25 лет назад за кражу у богатого семейства именно этой драгоценности был несправедливо осуждён его отец, поэтому Ассаном движет месть. Ещё...", [5, 5, 7, 8]),
        make("s267", 1115630, "Ты", "You", "2018", 7.5, "триллер, драма, мелодрама, криминал", "На что вы готовы ради любви? Когда успешный менеджер книжного магазина встречает талантливую начинающую писательницу, для него ответ очевиден: абсолютно на все. Используя соцсети, он узнает мельчайшие подробности о жизни девушки, чтобы подобраться к ней...", [10, 10, 10, 10, 10]),
        make("s268", 1006726, "Орвилл", "The Orville", "2017", 7.5, "фантастика, драма, комедия, приключения", "История разворачивается в далёком будущем, спустя 400 лет от настоящего времени. В центре повествования оказывается исследовательский космический корабль «Орвилл», который принадлежит межзвёздному флоту Земли. Его разношёрстный экипаж столкнётся со...", [12, 14, 10]),
        make("s269", 1190441, "Эмили в Париже", "Emily in Paris", "2020", 7.4, "драма, мелодрама, комедия", "Американка Эмили получает неожиданное предложение отправиться в Париж по работе. Ей предстоит столкнуться с местной культурой, найти новых друзей и любовь.", [10, 10, 10, 10, 10, 10]),
        make("s270", 669089, "Видоизменённый углерод", "Altered Carbon", "2018", 7.4, "фантастика, детектив, фильм-нуар, боевик", "Земля, XXIV век. Мир, в котором появилась возможность «сгружать» человеческое сознание и личность из одного тела в другое. Идеальный мир и для преступников, и для полицейских, и для армии, но вряд ли идеальный для бывшего военного спецназовца и бывшего...", [10, 8]),
        make("s271", 517338, "Виктория-победительница", "Victorious", "2010", 7.4, "драма, мелодрама, комедия, семейный, музыка", "Хаос прибывает в жизнь 16-летней Тори Вега. Она переходит в новую школу, но не просто в школу, а в школу искусств. Голливудская школа искусств славится своими сумасшедшими талантливыми учениками, где студенты знают себе цену и готовы пойти на всё, чтобы...", [19, 12, 13, 13]),
        make("s272", 151513, "Говорящая с призраками", "Ghost Whisperer", "2005", 7.3, "фэнтези, драма", "Мелинда Гордон только что вышла замуж и открыла собственный антикварный магазин. С виду она такая же, как большинство девушек. Но на самом деле Мелинда обладает редчайшей способностью общаться с духами умерших людей. Девушка использует этот дар, чтобы...", [22, 22, 18, 23, 22]),
        make("s273", 999627, "Мой шумный дом", "The Loud House", "2015", 7.1, "мультфильм, короткометражка, мюзикл, фэнтези, боевик, драма, комедия, приключения, семейный", "Добро пожаловать в наш шумный дом! Дом, где живут Лори, Лени, Луна, Луан, Линн, Люси, Лана, Лола, Лиза, Лили и Линкольн Лауды! Поскольку Линкольн — единственный брат пяти младших и пяти старших сестёр в доме с одной ванной, жизнь его может слететь с...", [23, 26, 24, 25, 25, 26, 20, 13, 13, 13]),
        make("s274", 1254069, "Соколиный глаз", "Hawkeye", "2021", 7.0, "фантастика, боевик, драма, криминал, детектив, приключения", "Соколиный Глаз готов уйти на покой, но сперва он должен найти себе подходящую замену, поэтому начинает тренировать нового Соколиного Глаза — молодую Кейт Бишоп. Бартон должен научить Кейт, как быть супергероем без суперспособностей и спасать людей,...", [6]),
        make("s275", 993176, "Затерянные в космосе", "Lost in Space", "2018", 6.9, "фантастика, драма, детектив, приключения, семейный", "2046 год. Космический корабль теряется в космосе и терпит крушение на планете на расстоянии нескольких световых лет от планируемого места назначения. Его обитатели, семья Робинсонов, вынуждены приспособиться и выжить в новых условиях.", [10, 10, 8]),
        make("s276", 4707066, "Это всё Агата", "Agatha All Along", "2024", 6.8, "фантастика, фэнтези, боевик, драма, комедия, приключения", "Околдованная Агата Харкнесс вновь обретает свободу благодаря помощи подростка. Заинтригованная его мольбой, она отправляется на «Дорожные испытания ведьм», чтобы вернуть себе силы и выяснить мотивы своего освободителя.", [9]),
        make("s277", 591845, "Джесси", "Jessie", "2011", 6.8, "драма, комедия, семейный", "Сериал рассказывает о 18-летней Джесси, которая переезжает из Техаса в Нью-Йорк. Здесь она устраивается работать няней в семье известного режиссёра и супермодели. На плечи девушки ложится забота о четырех отпрысках звёздной пары. Но воспитание непослушных...", [26, 26, 26, 20]),
        make("s278", 419621, "Пингвины из Мадагаскара", "The Penguins of Madagascar", "2008", 6.8, "мультфильм, комедия, приключения, семейный", "Самопровозглашенные коммандос - Ковальски, Шкипер, Рико и Рядовой - выполняют ежедневные сверхсекретные операции на территории нью-йоркского зоопарка, иногда пробираясь в метро и подземные коммуникации.", [26, 39, 15])
    ]

    private static let russianRaw: [RawEntry] = [
        make("s101", 5304403, "Слово пацана. Кровь на асфальте", "Slovo patsana", "2023", 8.2, "криминал, драма", "Конец 1980-х в Казани: четырнадцатилетний школьник Андрей, уставший от давления уличных хулиганов, вступает в молодёжную группировку.", [9]),
        make("s102", 77039, "Бригада", "Brigada", "2002", 8.4, "криминал, драма, боевик", "История четырёх друзей детства, превратившихся в одну из самых влиятельных криминальных группировок России 1990-х.", [15]),
        make("s103", 687595, "Кухня", "Kuhnya", "2012", 8.2, "комедия, мелодрама", "Молодой повар Макс Лавров устраивается в элитный московский ресторан под началом эксцентричного шефа Виктора Баринова.", [20, 20, 20, 20, 20, 20]),
        make("s104", 820638, "Мажор", "Silver Spoon", "2014", 8.2, "криминал, драма, детектив", "Избалованный сын олигарха Игорь Соколовский попадает на службу в обычное отделение полиции и раскрывает тайну гибели матери.", [12, 12, 16, 8, 8]),
        make("s105", 838050, "Метод", "The Method", "2015", 8.2, "триллер, детектив, криминал", "Загадочный следователь Родион Меглин раскрывает дела самых опасных маньяков, скрывая собственный тёмный секрет.", [16, 16, 8]),
        make("s106", 1100777, "Триггер", "Trigger", "2018", 8.5, "драма, триллер", "Психолог Артём Стрелецкий практикует шоковую терапию, провоцируя клиентов ради быстрого исцеления.", [16, 16, 8]),
        make("s107", 1224067, "Вампиры средней полосы", "Vampires of Midland", "2021", 8.3, "комедия, детектив, фэнтези", "В тихом Смоленске веками живёт мирная семья вампиров, пока в городе не находят обескровленных людей.", [9, 9, 10]),
        make("s108", 1291108, "Кухня. Война за отель", "Кухня. Война за отель", "2019", 7.2, "комедия", "Потерпев фиаско в гостиничном бизнесе и попрощавшись с отелем Eleon, Элеонора уединяется в Тоскане. Всё меняется, когда виновный в её банкротстве экс-жених Дмитрий Нагиев приступает к строительству грандиозного комплекса «Курортище» в Сочи.", [13, 21]),
        make("s109", 988784, "Отель Элеон", "Отель Элеон", "2016", 7.6, "комедия", "Шеф-повар Виктор Баринов ушел на пенсию, а Элеонора Андреевна встретила мужчину своей мечты.", [21, 21, 21]),
        make("s110", 501998, "Интерны", "Interny", "2010", 7.4, "комедия", "Интерны все время попадают в идиотские ситуации, а их руководитель доктор Быков с удовольствием за этим наблюдает.", [20, 20, 20, 20, 20, 20, 20, 20, 22, 23, 20, 15, 20, 20]),
        make("s111", 421897, "Универ", "Универ", "2008", 6.2, "комедия", "Их пятеро. Они живут в соседних комнатах университетской общаги, у них общая кухня, туалет и ванная. Им ничего не остается, кроме как искренне полюбить друг друга, чем они периодически и занимаются.", [55, 45, 55, 46, 54]),
        make("s112", 568082, "Реальные пацаны", "Реальные пацаны", "2010", 7.0, "комедия", "Обычный парень Коля не может определиться между жизнью на районе и миром пермской элиты.", [32, 18, 20, 20, 32, 20, 20, 16, 20, 16, 20, 21, 21, 17]),
        make("s113", 940680, "Ольга", "Ольга", "2016", 6.7, "комедия, драма", "Главная героиня воспитывает двух детей от разных браков, заботится об отце-алкоголике и пытается наладить личную жизнь.", [20, 20, 16, 18, 16]),
        make("s114", 789914, "Физрук", "Физрук", "2014", 7.7, "комедия", "Фома всю жизнь был правой рукой влиятельного человека с полукриминальным прошлым. Когда хозяин выгнал его на пенсию, Фома решил любым способом вернуться обратно.", [20, 20, 21, 16]),
        make("s115", 727157, "Чернобыль. Зона отчуждения", "Chernobyl Zone of Exclusion", "2014", 7.7, "триллер, фантастика", "Пятеро молодых людей прыгают в старую «Волгу» и отправляются на поиски вора, часом ранее укравшего из квартиры родителей главного героя восемь миллионов рублей.", [9, 8]),
        make("s116", 1405843, "Пищеблок", "Kitchenblock", "2021", 7.4, "триллер, детектив, фэнтези", "Пока вся страна следит за Олимпиадой-80, в пионерском лагере «Буревестник» на Волге происходят странные события. Дети загадочно исчезают по ночам, а потом возвращаются — но совсем не такими, как прежде.", [8, 8]),
        make("s117", 4360157, "Хрустальный", "Хрустальный", "2021", 8.3, "детектив, триллер, драма", "Сергей Смирнов — один из лучших охотников за маньяками в Москве. По особому приглашению губернатора он приступает к расследованию похищений и убийств мальчиков в родном городе — Хрустальном.", [10]),
        make("s118", 1355060, "Топи", "Топи", "2021", 6.9, "триллер", "Столкнувшись с неразрешимыми проблемами, пять молодых москвичей убегают в монастырь неподалеку от полузаброшенной деревни Топи. Они воспринимают поездку как приключение, долгожданную свободу от забот и возможность забыться.", [7]),
        make("s119", 1108685, "Колл-центр", "Колл-центр", "2019", 7.5, "триллер, драма, криминал", "Москва, офисная высотка. На 12-м этаже находится колл-центр интернет-магазина «Бутик для взрослых».", [8]),
        make("s120", 1108690, "Перевал Дятлова", "Dead Mountain", "2020", 7.9, "детектив, триллер, драма", "Зима 1959 года, Уральские горы. Группа из девяти студентов под руководством Игоря Дятлова отправилась в поход к заснеженным вершинам. Из этого путешествия живым не вернулся никто.", [9]),
        make("s121", 1312007, "Чики", "Чики", "2020", 7.7, "драма, комедия, криминал", "Юг. Поля подсолнухов, шашлычный дымок, спелые арбузы, джигиты на лошадях и жигулях. У трассы в притоне нелегким трудом зарабатывают на жизнь три подруги – Света, Марина и Людка. Раньше их было четверо.", [8]),
        make("s122", 1108682, "Эпидемия", "Эпидемия", "2019", 7.9, "драма, фантастика, триллер", "Новый неизвестный вирус превращает Москву в город мёртвых. Электричества нет, деньги потеряли свою ценность, те, кто ещё не заражён, отчаянно сражаются за еду и бензин. Сергей, его любимая и её сын-аутист живут за городом, где пока ещё безопасно.", [8, 9]),
        make("s123", 1272366, "Дылды", "Дылды", "2019", 7.8, "комедия, спорт", "Тренер Михаил Ковалёв теряет работу из-за скандального характера и неуважительного отношения к женщинам. Чтобы вернуться в Суперлигу, ему нужно выиграть чемпионат по волейболу с провинциальной студенческой женской командой.", [21, 21, 17]),
        make("s124", 837646, "Екатерина", "Ekaterina", "2014", 8.0, "биография, история, драма", "1745. Царствующая императрица Елизавета Петровна бесплодна. Единственный наследник - ее слабоумный племянник Петр III.", [12, 12, 16, 16]),
        make("s125", 780306, "Великая", "Velikaya", "2015", 8.0, "драма, история, биография", "История становления личности самодержицы Екатерины Великой с момента ее приезда в Россию на правах невесты великого князя Петра Фёдоровича и до восхождения на российский престол. Почти 20 лет дворцовых интриг, заговоров, борьбы за власть и личных драм.", [12, 12]),
        make("s126", 1118176, "Годунов", "Годунов", "2018", 8.5, "история, драма", "Рассказ о семье Годуновых, который охватывает период со времени правления Ивана Грозного до восшествия на престол Михаила Романова.", [8, 9]),
        make("s127", 1044487, "Домашний арест", "Домашний арест", "2019", 8.0, "комедия", "Мэр небольшого города попался на взятке, и в качестве меры пресечения ему назначен домашний арест по месту прописки.", [12]),
        make("s128", 713333, "Оттепель", "The Thaw", "2013", 7.8, "драма, мелодрама", "Студия «Мосфильм», 1961 год. Виктор Хрусталев - молодой, талантливый оператор. Однажды он выпивал со своим другом-сценаристом Костиком в общаге ВГИКа. И нужно же было такому случиться, Костя выпал из окна и погиб.", [12]),
        make("s129", 1405930, "Территория", "Territoriya", "2020", 7.6, "детектив, фэнтези, триллер", "19-летний Егор Чудинов отправляется на поиски родителей, которые пропали во время этнографической экспедиции по Пермскому краю.", [7, 9]),
        make("s130", 79429, "Мастер и Маргарита", "Mistrz i Malgorzata", "2005", 8.2, "триллер, драма, мелодрама", "1930-е годы. В Москве появляется загадочный иностранец, который представляется Воландом. Вместе с ним в жизнь советского города вторгается чертовщина и мистика, а прислуга этого господина сводит с ума обывателей и морочит им голову.", [12]),
        make("s131", 394047, "Папины дочки", "Papiny dochki", "2007", 6.2, "комедия, семейный", "Практикующего психотерапевта, эксперта в семейных отношениях, бросает жена. Одного… с пятью дочерьми на руках. Но это – только начало кошмара. С ним остается теща и куча проблем!", [21, 19, 20, 20, 20, 20, 25, 20, 20, 20, 25, 20, 20, 20, 20, 20, 20, 20, 20, 20]),
        make("s132", 89596, "Моя прекрасная няня", "My beautiful nanny", "2004", 5.1, "комедия", "Действие сериала происходит в Москве. Тридцатилетняя Вика Прутковская до пятнадцати лет жила в Мариуполе. Сейчас она живет с родителями на окраине Москвы и работает в небольшом магазине одежды, принадлежащем ее жениху Антону.", [25, 20, 23, 20, 16, 29, 40]),
        make("s133", 479090, "Воронины", "The Voronins", "2009", 5.5, "комедия, приключения", "Действие сериала разворачивается в одной московской «сталинке», где в трехкомнатной квартире живет молодая семья. Главные герои - молодая женщина Вера, ее муж Костя, два полугодовалых сына-близнеца и пятилетняя дочурка.", [20, 20, 20, 19, 20, 22, 18, 20, 25, 25, 20, 26, 28, 32, 20, 20, 20, 27, 19, 33, 21, 18, 36, 22]),
        make("s134", 424970, "Сваты", "Сваты", "2008", 8.1, "комедия", "Обычная современная девочка Женя изучает английский, разбирается в мобильных и компьютерах, а когда вырастет, хочет стать президентом страны или его женой. И вот, ее родители едут отдыхать в Италию, и оставляют Женю под присмотром бабушек и дедушек.", [2, 2, 12, 16, 16, 16, 9]),
        make("s135", 81035, "Бедная Настя", "Бедная Настя", "2003", 6.1, "драма, мелодрама", "Барон Корф вырастил Анну как родную дочь и мечтает увидеть её на сцене императорского театра. Светский Петербург тоже видит в Анне несомненный талант, и ей прочат большое будущее. Но мало кто знает, что девушка - крепостная.", [127]),
        make("s136", 230590, "Не родись красивой", "Be Not Born Beautiful", "2005", 4.8, "мелодрама", "Катя - главная героиня фильма, уверенно поднимается вверх по служебной лестнице. И в это время неожиданно ее настигает... любовь. У Кати кружится голова от счастья, но неожиданно она понимает, что была лишь тайным оружием в нечестной игре.", [200]),
        make("s137", 566575, "Закрытая школа", "The Private School", "2011", 6.3, "триллер, драма, детектив", "Сериал рассказывает о жизни учеников и преподавателей элитной школы-интерната, расположенной в старинной усадьбе посреди мрачного, но живописного леса. В их замкнутом мире все переживания намного острее, чем в обычной школьной жизни.", [20, 40, 44, 42]),
        make("s138", 675488, "Карпов", "Карпов", "2012", 8.4, "драма, криминал", "Освободившись после принудительного лечения в психиатрической клинике, Карпов оказывается «у разбитого корыта». Не осталось ничего из того, чего он так долго добивался: ни денег, ни положения, ни власти.", [32, 30, 33]),
        make("s139", 431219, "Глухарь", "Глухарь", "2008", 8.1, "детектив, драма, криминал", "Жизнь не очень ласкова к молодому следователю, капитану Сергею Глухареву, и его приятелю, сотруднику районного ДПС Денису Антошину, которые дружат с детства.", [48, 48, 64]),
        make("s140", 77052, "Улицы разбитых фонарей", "Улицы разбитых фонарей", "1997", 6.7, "боевик, драма, детектив", "Каждый новый день - новое преступление. За каждым углом поджидает опасность. Главный козырь бандитов в бескомпромиссной криминальной бойне - страх обывателей. Единственные, кто может бросить вызов преступникам - лишенные страха менты.", [31, 26, 26, 26, 26, 26, 26, 26, 32, 32, 32, 36, 40, 36, 40, 40]),
        make("s141", 79923, "Убойная сила", "Убойная сила", "2000", 7.8, "боевик, комедия, криминал", "Сериал описывает трудовые будни питерских оперов. Сотрудники убойного отдела Игорь Плахов, Василий Рогов и Анатолий Дукалис день за днем расследуют нелегкие дела, мечтая избавить город от преступности.", [9, 11, 10, 6, 5, 12]),
        make("s142", 231141, "Ментовские войны", "Ментовские войны", "2004", 8.3, "драма, мелодрама, криминал", "Криминальный авторитет Герман Дробышев, по кличке «Моцарт», решил передать в руки закона двух разоблаченных киллеров. После этого жизнь начальника «убойного» отдела Романа Шилова, ведущего это дело, круто перевернулась.", [12, 12, 12, 9, 16, 16, 24, 16, 16, 16, 16]),
        make("s143", 77381, "Бандитский Петербург", "Бандитский Петербург: Барон", "2000", 7.9, "драма, криминал", "Вор в законе Юрий Михеев по прозвищу Барон вместе с напарником грабит наполненную антиквариатом квартиру Михаила Монахова, приближенного к бандитским структурам банкира и помощника депутата.", [5, 10, 8, 7, 5, 7, 12, 12, 12, 12]),
        make("s144", 252028, "Агент национальной безопасности", "Агент национальной безопасности", "1999", 6.5, "боевик, криминал, приключения", "Леха Николаев - агент национальной безопасности. Ему поручают самые сложные и рискованные дела, он почти всегда работает один, без прикрытия, рассчитывая только на собственные силы и небольшую долю везения.", [12, 12, 12, 12, 12, 8]),
        make("s145", 378244, "Ликвидация", "Ликвидация", "2007", 8.6, "детектив, криминал, триллер", "Послевоенная Одесса, разгул преступности. В городе орудует банда бывших диверсантов во главе с загадочным Академиком, которого не знают даже свои. Бандиты грабят военные склады и пытаются переправить продовольствие, обмундирование и оружие бандеровцам.", [14]),
        make("s146", 89540, "Семнадцать мгновений весны", "17 Moments in Spring", "1973", 9.0, "военный, драма, приключения", "Германия, канун окончания Второй мировой войны. Советский разведчик полковник Исаев, он же - штандартенфюрер СС Штирлиц, исполняет последние задания Центра, диктуемые ходом военных действий и политическими интригами верхов противоборствующих сторон.", [12]),
        make("s147", 77202, "Место встречи изменить нельзя", "Место встречи изменить нельзя", "1979", 8.9, "криминал, детектив, боевик", "Убийства, засады, погони, перестрелки на фоне послевоенной Москвы. Сотрудники МУРа против таинственной и неуловимой банды «Чёрная кошка». Демобилизовавшийся офицер разведки Володя Шарапов начинает работать в отделе по борьбе с бандитизмом.", [5]),
        make("s148", 85020, "Большая перемена", "AMC Visionaries: Secret History of Comics", "1972", 8.5, "мелодрама, комедия", "Нестор Северов проваливается на экзамене в аспирантуру и идёт работать учителем в вечернюю школу. Он становится классным руководителем 9-го «А» - «удивительного, прекрасного, сумасшедшего» класса.", [1]),
        make("s149", 4640303, "Жизнь по вызову", "Жизнь по вызову", "2022", 7.1, "драма", "Александр Шмидт — хозяин элитного эскорт-агентства. Его называют Мэджик — он и его команда способны выполнить практически любое желание. Среди клиентов уважаемые люди: бизнесмены, политики, силовики, общественные деятели.", [10, 10, 10]),
        make("s150", 4443734, "Фишер", "Фишер", "2023", 7.9, "детектив, драма, криминал", "Интеллигентный следователь Валерий Козырев, его дерзкий напарник из Ростова Евгений Боков и другие коллеги расследуют преступления, связанные с серийными убийствами.", [8, 8, 8]),
        make("s151", 5019944, "Кибердеревня", "Cybervillage", "2023", 8.1, "приключения, фантастика, комедия", "2100 год. Николай счастливо живет с семьей в кибердеревне на Марсе. Он спокойно ведет роботизированное хозяйство, пока на планету не прилетает руководитель огромной корпорации — Барагозин, который хочет построить на месте деревни новый завод.", [11, 10]),
        make("s152", 4380815, "Балет", "Балет", "2023", 7.7, "драма", "В прошлом советская прима-балерина, а ныне хореограф с мировым именем Рута Майерс возвращается в страну спустя почти 40 лет, чтобы поставить на сцене главного балетного театра страны спектакль.", [9]),
        make("s153", 1207237, "Полярный", "Полярный", "2019", 8.2, "комедия, криминал", "Известный в середине 90-х бандит Витя Мясник, давно отошедший от дел и владеющий экофермой, по просьбе бывшего подельника согласился передержать на своём офшорном банковском счёте воровской общак.", [15, 17, 17, 17, 12, 16]),
        make("s154", 1047269, "Лапси", "Лапси", "2018", 7.5, "драма", "В карельской деревне обнаружен штамм нетипичного для местности заболевания — лихорадки Западного Нила. Руководитель НИИ Вирусологии отправляет на разведку эпидемиологов-вирусологов Веру Бойко и Николая Романова.", [8, 8]),
        make("s155", 977755, "Звоните ДиКаприо!", "Звоните ДиКаприо!", "2018", 7.1, "комедия, драма", "Егор Румянцев — звезда популярного сериала про врачей. Он слетает с катушек от успеха: срывает съемки, путается в любовных связях, всем врет. Румянцев чувствует себя неуязвимым и живет для себя, ни во что не ставя чувства других людей.", [8]),
        make("s156", 4642708, "Нулевой пациент", "Нулевой пациент", "2022", 8.4, "драма, детектив", "1988 год, Калмыцкая АССР. Молодой врач детской больницы Кирсан Аюшев подозревает, что у нескольких его пациентов ВИЧ. Старшие коллеги не верят, что такое возможно, поэтому Кирсан тайком отправляет пробы в Москву.", [8]),
        make("s157", 4760889, "Почка", "Почка", "2021", 7.5, "драма, комедия", "В жизни инспектора пожарной службы Натальи Кустовой всё хорошо — каждая инспекция заканчивается серьезным кушем. Ради выгоды она не остановится ни перед чем: разденет даже родного брата и сестру.", [10, 8, 8]),
        make("s158", 1191043, "Содержанки", "Содержанки", "2019", 7.3, "триллер, драма", "Москва, наши дни. Город больших денег и страстей, великолепных женщин и состоятельных мужчин, светских раутов и опасных интриг.", [8, 8, 8, 9]),
        make("s159", 992490, "Бывшие", "Бывшие", "2017", 7.8, "драма, мелодрама", "Яна — пациентка реабилитационной клиники для алкоголиков и наркозависимых. Перед ней стоит нелегкий путь к выздоровлению. Но однажды в жизни Яны все меняется, когда она встречает нового психолога-консультанта Илью.", [8, 8, 8]),
        make("s160", 1044102, "Ивановы-Ивановы", "Ивановы-Ивановы", "2017", 7.8, "комедия", "Две семьи Ивановых узнают, что 16 лет назад их детей перепутали в роддоме. Как быть, если любимый сын на самом деле не родной, а твою кровиночку воспитывают чужие люди? Ещё и в роскоши, которая тебе даже не снилась.", [20, 20, 21, 21, 21, 17, 12, 12]),
        make("s161", 1049547, "Фитнес", "Фитнес", "2018", 7.4, "комедия", "«Быстрее, выше, сильнее»… В мире Аси такому девизу не место. Так же, как и комплексам из-за лишнего веса. Тем более, есть дела поважнее – подготовка к свадьбе в самом разгаре.", [20, 20, 20, 20, 20]),
        make("s162", 826743, "Тест на беременность", "Тест на беременность", "2014", 8.3, "мелодрама", "В экспериментальный научно-медицинский центр приходит новая заведующая акушерским отделением – молодая и талантливая Наталья Бахметьева. В первый же день работы она вызывает бурю эмоций у своих новых коллег.", [16, 16, 8, 8]),
        make("s163", 913033, "Полицейский с Рублёвки", "Policeman from Rublevka", "2016", 8.0, "криминал, комедия, драма", "«Полицейский с Рублёвки» — это история о Грише Измайлове, полицейском, который призван охранять покой и порядок в самом элитном районе России, где живут невероятно богатые люди.", [8, 8, 8, 8, 8]),
        make("s164", 584956, "Склифосовский", "Склифосовский", "2012", 8.1, "драма, мелодрама", "Фильм о сложных, драматичных, подчас героических буднях врачей главного института скорой помощи – знаменитого «Склифа». Их работа – испытание на прочность, каждый день они дают кому-то вторую жизнь...", [24, 24, 24, 24, 28, 30, 16, 16, 16, 16, 16, 16, 16]),
        make("s165", 4531254, "Два холма", "Два холма", "2022", 7.6, "комедия, фантастика", "Что будет, если в результате биологической войны почти все мужское население вымрет? Женщины погорюют (недолго), а потом объединятся и создадут новый лучший мир — с экогородками, возобновляемой энергией, возможностями заниматься чем захочется, хоть…", [13, 14, 12]),
        make("s166", 1311936, "Трудные подростки", "Трудные подростки", "2019", 8.2, "драма, комедия, спорт", "Некогда популярный футболист и капитан национальной сборной Антон Ковалёв, отсидев два года за пьяный дебош, выходит на свободу. Испорченная репутация не позволяет ему получить престижную работу.", [8, 8, 8, 8, 12]),
        make("s167", 1306638, "Мир! Дружба! Жвачка!", "Мир! Дружба! Жвачка!", "2020", 8.1, "драма, комедия, криминал", "1993 год. 14-летний Санька Рябинин живет обычной подростковой жизнью — ищет приключений, пытается защититься от районных хулиганов, не хочет ходить в музыкалку, не знает, как общаться с девчонками и с кого из взрослых брать пример.", [9, 9, 9]),
        make("s168", 5089333, "Плейлист волонтёра", "Плейлист волонтёра", "2023", 7.6, "драма", "Штапич рано обзавелся семьей и также стремительно её лишился, успел поставить крест на карьере и уже в 25 лет остался не у дел.", [8]),
        make("s169", 5321393, "Инспектор Гаврилов", "Инспектор Гаврилов", "2023", 8.2, "комедия", "В надежде начать новую жизнь рецидивист Саша Медный решается на последнее ограбление. Но все идет не по плану. Скрываясь от преследования на поезде до Владивостока, он присваивает себе имя и форму соседа по купе — майора Гаврилова.", [17, 17, 13]),
        make("s170", 5437615, "Аутсорс", "Аутсорс", "2025", 7.8, "драма", "В 1996 году накануне принятия Россией моратория на смертную казнь на работу в тюрьме особого назначения выходит новый надзиратель Константин. Встретившись с отцом одной из жертв, Константин понимает, что близкие люди имеют право на исполнение наказания.", [8]),
        make("s171", 5430480, "Комбинация", "Комбинация", "2024", 7.6, "музыка, биография, драма", "1987 год. Бывший сотрудник саратовского ОБХСС Александр Шишинин после рождения дочери решает круто изменить свою жизнь и заняться тем, о чем всегда мечтал, — продюсировать музыкальную группу. Он знакомится с талантливым композитором Виталием Окороковым.", [8]),
        make("s172", 4867443, "Лихие", "Лихие", "2024", 7.5, "криминал, драма", "Хабаровский край. Тайга. Павел Лиховцев, старший егерь и охотник на медведей, держит в тайге пасеку и воспитывает старшего сына Женьку настоящим мужиком. Но с приходом 90-х пасека разоряется.", [8, 8]),
        make("s173", 4491001, "ЮЗЗЗ", "ЮЗЗЗ", "2022", 7.9, "драма, криминал", "Ростов-на-Дону, наши дни. В одном из рабочих спальных районов на юго-западе города, окрещённого жителями «ЮЗ» кипит жизнь – местная группировка молодых парней то и дело меряется силой с ровесниками из «блатного» центра, ну а взрослые «хозяева» районов…", [8]),
        make("s174", 4902970, "13 клиническая", "13 клиническая", "2022", 7.9, "драма, фантастика, детектив", "Неизлечимо больной хирург Кирилл находит работу в клинике, где врачи борются со сверхъестественными явлениями. Единственный способ выжить — показать себя с лучшей стороны и убедить новое руководство, что он нужен больнице.", [8]),
        make("s175", 1108681, "Карамора", "Карамора", "2021", 7.0, "фэнтези, триллер", "Альтернативная реальность — дореволюционная Россия начала ХХ века. Молодой русский анархист по прозвищу Карамора теряет возлюбленную Алину в столкновении с представителями тайной организации, защищающей интересы тех, кто веками управляет миром.", [8]),
        make("s176", 4771892, "Чёрная весна", "The Black Spring", "2022", 7.6, "драма", "17-летний Мел и его друзья живут в небольшом приморском городке. Обычная жизнь резко меняется, когда к ним попадает пара дуэльных пистолетов: с их помощью Мел решает отстоять честь своей лучшей подруги Анжелы, в которую с детства влюблен.", [8]),
        make("s177", 5149270, "Волшебный участок", "Волшебный участок", "2023", 7.9, "боевик, фэнтези, комедия", "Лёха — бывший полицейский. В разгар запоя он узнает о смертельной болезни своей сестры Кати. Она не хочет, чтобы после смерти ее дочку отдали в детский дом, и просит Лёху взяться за голову, чтобы он стал опекуном восьмилетней девочки.", [8, 8]),
        make("s178", 5075846, "Лада Голд", "Лада Голд", "2023", 7.3, "детектив, комедия, мелодрама", "Артур, внук криминального авторитета Мидаса, вынужденно возвращается из Нидерландов в Россию на похороны деда. Павел, внук известного на весь Тольятти милиционера-героя Огурцова, увяз в проблемах с родными, девушкой и деньгами.", [8]),
        make("s179", 777031, "Библиотекарь", "Библиотекарь", "2023", 7.5, "фэнтези, детектив", "Актёр-неудачник Алексей Вязинцев узнаёт, что при загадочных обстоятельствах был убит его отец. Алексей едет в Широнино, родной город отца, чтобы продать его квартиру, но вместо этого оказывается втянут в череду опасных событий.", [8]),
        make("s180", 5364334, "Игры", "Игры", "2024", 7.9, "драма, спорт", "СССР, конец 1970-х. Сын функционера Игорь Зорин попадает в оргкомитет Олимпиады-80, где будет работать под начальством строгой и принципиальной Ирины Светловой.", [8]),
        make("s181", 5319850, "Последний богатырь. Наследие", "Последний богатырь. Наследие", "2024", 8.4, "фэнтези, комедия, приключения", "У Ивана, которому как раз исполнилось 50, две дочери: старшая, богатырка Марья, и младшая, начинающая колдунья Софья.", [8]),
        make("s182", 1108411, "Шифр", "Шифр", "2018", 8.4, "детектив", "Москва, 1956 год. Четыре женщины, которых связывает военное прошлое — работа в спецотделе ГРУ — сходятся вновь, чтобы вести расследования и помогать следственным органам в особо запутанных делах.", [16, 16, 16, 16]),
        make("s183", 687929, "Мосгаз", "MosGaz", "2012", 7.4, "детектив, криминал", "1962 год. Москва. Владимир Ионесян, по кличке Мосгаз, стал первым официально признанным серийным маньяком в Советском Союзе. Его кровавые деяния навсегда вошли в историю криминалистики, а его прозвищем мамы пугали детей.", [8, 10, 8, 8, 8, 8, 8, 8, 8, 8, 8, 8]),
        make("s184", 684449, "Нюхач", "The Sniffer", "2013", 7.6, "боевик, драма, криминал", "Его зовут Нюхач. Он обладает сверхчувствительным обонянием, для него не существует тайн и нераскрываемых преступлений. По запаху Нюхач может рассказать все и даже больше о любом человеке: что он ел, с кем он спал, есть ли у него алиби.", [8, 8, 8, 8]),
        make("s185", 630232, "СашаТаня", "СашаТаня", "2013", 4.9, "комедия", "Саша Сергеев освободился от офисного рабства и ушел в вынужденный декрет. Денег в семье нет, помощь папы-олигарха он по-прежнему игнорирует, а кушать хочется. В том числе и сотрудникам банка, в котором семья Сергеевых взяла ипотеку.", [40, 40, 39, 40, 39, 40, 40, 40, 40, 40]),
        make("s186", 5249042, "Папины дочки. Новые", "Daddy's Daughters. New", "2023", 8.3, "комедия", "Проклятие Васнецовых настигает уже повзрослевших дочерей семейного психотерапевта. В канун очередной годовщины свадьбы из дома сбегает Даша, оставив трудоголику Венику прощальное письмо, обручальное кольцо и четырёх дочерей.", [20, 20, 20, 20, 20, 20]),
        make("s187", 1171652, "Гранд", "Grand", "2018", 7.7, "комедия", "Амбициозная и склонная к авантюрам студентка пятого курса Алтайского университета туризма и отдыха Ксения Завгородняя мечтает работать в гостиничном бизнесе и открыть собственный отель.", [21, 23, 21, 21, 22])
    ]

    private static let rawSeriesEntries: [RawEntry] = foreignRaw + russianRaw

    private static func toMedia(_ e: RawEntry) -> MediaSearchResult {
        let key = "builtin_\(e.id)"
        let posterURL = URL(string: posterOverrides[key] ?? "https://kinopoiskapiunofficial.tech/images/posters/kp/\(e.kpId).jpg")
        return MediaSearchResult(
            id: key,
            normalizedKey: key,
            providerName: "Сериалы",
            title: e.title,
            originalTitle: e.orig,
            year: e.year,
            rating: e.rating,
            genre: e.genre,
            description: e.desc,
            isSeries: true,
            posterURL: posterURL,
            backdropURL: posterURL,
            pageURL: URL(string: "https://rutube.ru")!
        )
    }

    static let foreignSeries: [MediaSearchResult] = foreignRaw.map(toMedia)
    static let russianSeries: [MediaSearchResult] = russianRaw.map(toMedia)
    static let allSeries: [MediaSearchResult] = foreignSeries + russianSeries

    static func shelves() -> [MediaShelf] {
        [
            MediaShelf(id: "bs_pop", title: "Популярные сериалы", items: Array(allSeries.prefix(35))),
            MediaShelf(id: "bs_ru", title: "Российские сериалы", items: russianSeries),
            MediaShelf(id: "bs_crime", title: "Криминал и триллеры", items: Array(allSeries.filter { $0.genre.contains("криминал") || $0.genre.contains("триллер") }.prefix(50))),
            MediaShelf(id: "bs_drama", title: "Драмы и детективы", items: Array(allSeries.filter { $0.genre.contains("драма") || $0.genre.contains("детектив") }.prefix(50))),
            MediaShelf(id: "bs_scifi", title: "Фантастика и фэнтези", items: Array(allSeries.filter { $0.genre.contains("фантастика") || $0.genre.contains("фэнтези") }.prefix(50))),
            MediaShelf(id: "bs_comedy", title: "Комедии", items: Array(allSeries.filter { $0.genre.contains("комедия") }.prefix(50)))
        ].filter { !$0.items.isEmpty }
    }

    static func seasonsFor(_ normalizedKey: String) -> [Int]? {
        seasonCountsMap[normalizedKey]
    }
}

private enum BuiltInAnimeCatalog {
    private struct RawAnime {
        let id: String
        let shikiId: Int
        let title: String
        let orig: String
        let year: String
        let rating: Double
        let genre: String
        let desc: String
        let seasonCounts: [Int]
        let poster: String
    }

    private static func make(_ id: String, _ shikiId: Int, _ title: String, _ orig: String, _ year: String, _ rating: Double, _ genre: String, _ desc: String, _ seasonCounts: [Int], _ poster: String) -> RawAnime {
        RawAnime(id: id, shikiId: shikiId, title: title, orig: orig, year: year, rating: rating, genre: genre, desc: desc, seasonCounts: seasonCounts, poster: poster)
    }

    private static func make(_ id: String, _ shikiId: Int, _ title: String, _ orig: String, _ year: String, _ rating: Double, _ genre: String, _ desc: String, _ epCount: Int, _ poster: String) -> RawAnime {
        RawAnime(id: id, shikiId: shikiId, title: title, orig: orig, year: year, rating: rating, genre: genre, desc: desc, seasonCounts: [epCount], poster: poster)
    }

    private static let rawAnime: [RawAnime] = [
        make("a1", 40748, "Магическая битва", "Jujutsu Kaisen", "2020", 8.3, "аниме, экшен, фэнтези", "Юдзи Итадори проглатывает проклятый палец короля проклятий и поступает в Токийский магический техникум.", [24, 23], "https://anilibria.top/storage/releases/posters/8789/6dmupxwogGAY8PHlMTT33486cRXJB8np.jpg"),
        make("a2", 38000, "Клинок, рассекающий демонов", "Kimetsu no Yaiba", "2019", 8.2, "аниме, экшен, фэнтези", "Тандзиро Камадо становится истребителем демонов, чтобы отомстить за семью и вернуть сестре Незуко человеческий облик.", [26, 18, 11, 8], "https://anilibria.top/storage/releases/posters/8325/nCaLGeaSAbDMzqOOppaCuEoq60DnZCVf.jpg"),
        make("a3", 5114, "Стальной алхимик: Братство", "Fullmetal Alchemist: Brotherhood", "2009", 8.9, "аниме, экшен, приключения, фэнтези", "Братья Эдвард и Альфонс Элрики ищут Философский камень, чтобы вернуть свои тела после неудачной трансмутации.", [64], "https://anilibria.top/storage/releases/posters/9528/SafS69THYdMNV37taMYNS5khvorT0t7V.jpg"),
        make("a4", 30276, "Ванпанчмен", "One Punch Man", "2015", 8.6, "аниме, экшен, комедия", "Сайтама — герой, который побеждает любого врага одним ударом, но от этого только скучает и ищет достойного соперника.", [12, 12], "https://anilibria.top/storage/releases/posters/1210/XssyhK2MH4H8S7A35bMJeuXbpFgbaW4X.jpg"),
        make("a5", 31964, "Моя геройская академия", "Boku no Hero Academia", "2016", 7.9, "аниме, экшен, фэнтези", "Идзуку Мидория мечтает стать героем, несмотря на отсутствие суперспособностей, и поступает в академию героев Юэй.", [13, 25, 25, 25, 25, 25, 21], "https://anilibria.top/storage/releases/posters/2114/YOyVgpSxEQB4lWF0AALliMxjxFNtBMHk.jpg"),
        make("a6", 9253, "Врата Штейна", "Steins;Gate", "2011", 8.8, "аниме, фантастика, триллер", "Учёный-любитель Ринтаро Окабэ случайно изобретает способ отправлять сообщения в прошлое и запускает цепочку трагических событий.", [25], "https://anilibria.top/storage/releases/posters/8674/gGOdZGwIkKrCYj0LCdkDrobUrqwv9AnT.jpg"),
        make("a7", 20583, "Волейбол!!", "Haikyuu!!", "2014", 8.6, "аниме, спорт, комедия", "Шоё Хината мечтает стать волейбольным асом и вместе со своим бывшим соперником Кагэямой возрождает школьный клуб Карасуно.", [25, 25, 10, 25], "https://anilibria.top/storage/releases/posters/1337/EvD56Opo1A2ItWUgl83nyCPDrLL4Qq3n.jpg"),
        make("a8", 22319, "Токийский гуль", "Tokyo Ghoul", "2014", 7.8, "аниме, ужасы, экшен", "Студент Кэн Канэки после встречи с гулем становится получеловеком-полугулем и пытается найти своё место в двух мирах.", [12, 12, 12, 12], "https://anilibria.top/storage/releases/posters/432/LpoztaRxyEgwc29nheLdWR5sKVdEAOqS.jpg"),
        make("a9", 37521, "Сага о Винланде", "Vinland Saga", "2019", 8.8, "аниме, экшен, история", "Юный Торфинн жаждет мести за отца и отправляется в поход с викингами, мечтая о мирной земле Винланд.", [24, 24], "https://anilibria.top/storage/releases/posters/8424/JvkbcD3sBTnc9gXxlMsb2ckjlufy3UnU.jpg"),
        make("a10", 52991, "Провожающая в последний путь Фрирен", "Sousou no Frieren", "2023", 8.8, "аниме, приключения, фэнтези", "Эльфийка-магичка Фрирен отправляется в новое путешествие, чтобы лучше понять людей и проститься со своими спутниками.", [28], "https://anilibria.top/storage/releases/posters/9542/PaDTDJMU3ybqwWr5BRXydhSM8qbwIhBd.jpg"),
        make("a11", 37779, "Обещанный Неверленд", "Yakusoku no Neverland", "2019", 8.5, "аниме, триллер, детектив", "Дети приюта узнают страшную тайну своего дома и готовят побег под предводительством Эммы и Нормана.", [12, 11], "https://anilibria.top/storage/releases/posters/8040/cOk3JonghQZOHvi1NXAyjWxvyx3PSAgC.jpg"),
        make("a12", 42310, "Киберпанк: Бегущие по краю", "Cyberpunk: Edgerunners", "2022", 8.2, "аниме, фантастика, экшен", "Уличный парень Дэвид становится наёмником-киборгом в Найт-Сити, чтобы выжить в мире технологий и корпораций.", [10], "https://anilibria.top/storage/releases/posters/9307/k2g37dpWT3e0Dgj5vFe38g5IQeRDnnGh.jpg"),
        make("a13", 39806, "Клинок Бессмертного", "Mugen no Juunin: Immortal", "2019", 7.7, "аниме, экшен, приключения", "Бессмертный самурай Мандзи идёт на войну с убийцами своего клана, чтобы наконец обрести покой.", [24], "https://anilibria.top/storage/releases/posters/8499/CEELMkKTEah6KxzMtVLEsy0FL2Sjwbq5.jpg"),
        make("a14", 38691, "Доктор Стоун", "Dr. Stone", "2019", 8.3, "аниме, фантастика, приключения", "Через тысячи лет после загадочного окаменения гениальный учёный Сэнку пытается восстановить цивилизацию.", [24, 11, 22], "https://anilibria.top/storage/releases/posters/8398/F1wKA5OXKjB6gItpe1woI8Qj7DCTd5HX.jpg"),
        make("a15", 1, "Ковбой Бибоп", "Cowboy Bebop", "1998", 8.8, "аниме, фантастика, экшен", "Команда охотников за головами на корабле «Бибоп» путешествует по Солнечной системе в поисках наживы.", [26], "https://anilibria.top/storage/releases/posters/8443/kcgslQNElQpgvOFxPtsKmXQ3oqX5lyxM.jpg"),
        make("a16", 52701, "Подземелье вкусностей", "Dungeon Meshi", "2024", 8.6, "аниме, приключения, комедия", "Отряд авантюристов спускается в подземелье, чтобы спасти сестру Лая, и готовит еду из встреченных монстров.", [24], "https://anilibria.top/storage/releases/posters/9612/UGku0qpJzfEJMtcf3exNM63a1MPGrRfr.jpg"),
        make("a17", 1535, "Тетрадь смерти", "Death Note", "2006", 8.5, "аниме, триллер, детектив", "Старшеклассник Лайт Ягами находит тетрадь бога смерти Рюка: любой человек, чьё имя будет туда вписано, умрёт.", [37], "https://kinopoiskapiunofficial.tech/images/posters/kp/406148.jpg"),
        make("a18", 16498, "Атака титанов", "Shingeki no Kyojin", "2013", 8.7, "аниме, экшен, фэнтези", "Человечество укрылось за гигантскими стенами от титанов-людоедов, пока Эрен Йегер не решает уничтожить всех чудовищ.", [25, 12, 22, 30], "https://kinopoiskapiunofficial.tech/images/posters/kp/749374.jpg"),
        make("a19", 44511, "Человек-бензопила", "Chainsaw Man", "2022", 8.4, "аниме, экшен, фэнтези", "Бедный парень Дэндзи сливается с демоном-бензопилой Почитой и начинает охоту на демонов в составе спецбюро.", [12], "https://kinopoiskapiunofficial.tech/images/posters/kp/2040161.jpg"),
        make("a20", 49596, "Синяя тюрьма: Блю Лок", "Blue Lock", "2022", 8.5, "аниме, спорт, триллер", "Три сотни лучших юных нападающих Японии собираются в закрытом проекте «Блю Лок» ради отбора идеального форварда.", [24, 14], "https://kinopoiskapiunofficial.tech/images/posters/kp/4624770.jpg"),
        make("a21", 11771, "Баскетбол Куроко", "Kuroko no Basket", "2012", 8.1, "аниме, спорт, комедия", "Незаметный на площадке Тэцуя Куроко и мощный новичок Тайга Кагами ведут команду школы Сэйрин к победе.", [25, 25, 25], "https://kinopoiskapiunofficial.tech/images/posters/kp/676672.jpg"),
        make("a22", 1575, "Код Гиас: Восстание Лелуша", "Code Geass", "2006", 8.6, "аниме, экшен, фантастика", "Изгнанный принц Лелуш получает силу абсолютного повиновения Гиас и возглавляет восстание против Британии.", [25, 25], "https://anilibria.top/storage/releases/posters/9782/VpG6HWa7N4HhWQ0pVfhgL6D8SiQHkJCO.jpg"),
        make("a23", 1735, "Наруто: Ураганные хроники", "Naruto: Shippuuden", "2007", 8.5, "аниме, экшен, приключения", "Повзрослевший ниндзя Наруто Узумаки возвращается в Коноху, чтобы спасти друга Саске и защитить мир от организации Акацуки.", [500], "https://anilibria.top/storage/releases/posters/413/oNGrAgRa8RNXfZNf8NTL4EzOV1PsAiFD.jpg"),
        make("a24", 269, "Блич", "Bleach", "2004", 8.2, "аниме, экшен, фэнтези", "Школьник Ичиго Куросаки получает силу проводника душ и защищает людей от злых духов — пустых.", [366], "https://anilibria.top/storage/releases/posters/8452/bJotddCEwNlavuWUX6yUPCCP173Nxc8e.jpg"),
        make("a25", 11061, "Охотник х Охотник", "Hunter x Hunter", "2011", 8.7, "аниме, экшен, приключения", "Юный Гон Фрикс отправляется на экзамен Охотников, чтобы пройти по стопам своего легендарного отца.", [148], "https://anilibria.top/storage/releases/posters/10294/DJH6l8g7gykL58F6ECUbHMxodbhu1Un3.jpg"),
        make("a26", 52299, "Поднятие уровня в одиночку", "Solo Leveling", "2024", 8.4, "аниме, экшен, фэнтези", "Слабейший охотник Сон Джин-у получает таинственную Систему, позволяющую ему бесконечно повышать собственный уровень.", [12, 13], "https://anilibria.top/storage/releases/posters/9600/1RwzksvrU3kCWOcWELGVuMYINrwtM6pA.jpg"),
        make("a27", 32182, "Моб Психо 100", "Mob Psycho 100", "2016", 8.4, "аниме, экшен, комедия", "Застенчивый школьник Сигэо с колоссальной силой телекинеза пытается жить обычной жизнью, подавляя эмоции.", [12, 13, 12], "https://anilibria.top/storage/releases/posters/2622/AeySGfVDvfc3xmhXuOMFQO7fgDUqEfJ8.jpg"),
        make("a28", 33352, "Виолетта Эвергарден", "Violet Evergarden", "2018", 8.5, "аниме, драма", "Бывшая девушка-солдат учится писать письма для других людей, чтобы понять последние слова своего командира.", [13], "https://anilibria.top/storage/releases/posters/5620/l1zmMrzFIrIaSf7qMiukjmPkIkmKm9KU.jpg"),
        make("a33", 14719, "Невероятные приключения ДжоДжо", "JoJo no Kimyou na Bouken", "2012", 8.2, "аниме, экшен, приключения", "Девятнадцатый век, Великобритания. Отец Джонатана Джостара, также известного как ДжоДжо, внезапно приводит в семейный особняк паренька по имени Дио Брандо, который, вместо того чтобы стать новым другом ДжоДжо, становится его серьёзной…", [26, 48, 39, 39, 38], "https://anilibria.top/storage/releases/posters/8586/KO89JyixsJmZPfp0xf4SyAjg5ZVebF0X.jpg"),
        make("a34", 50265, "Семья шпиона", "Spy x Family", "2022", 8.2, "аниме, комедия, экшен", "Для выполнения новой миссии секретный агент должен завести поддельную семью. Но он и не подозревает, что его фиктивная жена — наёмная убийца, а удочеренная маленькая девочка — телепат, которая хочет, чтобы приёмные родители, несмотря ни на что,…", [25, 12], "https://anilibria.top/storage/releases/posters/9161/cd7NdGwnpqSltVbZQZ9PEbWYVG98JSvj.jpg"),
        make("a35", 42249, "Токийские мстители", "Tokyo Revengers", "2021", 6.7, "аниме, экшен, драма", "26-летний неудачник Такэмити узнаёт, что его бывшая девушка Хината и её младший брат были убиты токийской преступной группировкой Мандзикай.", [24, 13, 13], "https://anilibria.top/storage/releases/posters/8965/FSGK3fp2gUAXmmrGsuyVp17HGaAJ016Z.jpg"),
        make("a36", 34572, "Чёрный клевер", "Black Clover", "2017", 8.3, "аниме, экшен, фэнтези", "Ещё младенцами в один и тот же день Аста с Юно были подброшены под двери церкви одной отдалённой деревни. Годы шли, мальчики росли, а миром вокруг них правила магия.", [170], "https://kinopoiskapiunofficial.tech/images/posters/kp/1049731.jpg"),
        make("a37", 37430, "О моём перерождении в слизь", "Tensei shitara Slime Datta Ken", "2018", 8.5, "аниме, фэнтези, комедия", "Обычный служащий финансовой компании Сатору Миками погибает, защищая коллегу от грабителя с ножом.", [24, 24, 24], "https://kinopoiskapiunofficial.tech/images/posters/kp/1224030.jpg"),
        make("a38", 30, "Евангелион", "Neon Genesis Evangelion", "1995", 8.1, "аниме, фантастика, драма", "2015 год, Токио-3. 15 лет назад произошёл Второй удар, в результате чего Антарктида растаяла, Землю накрыла глобальная катастрофа, и большая часть человечества погибла.", [26], "https://kinopoiskapiunofficial.tech/images/posters/kp/95323.jpg"),
        make("a39", 13601, "Психопаспорт", "Psycho-Pass", "2012", 7.9, "аниме, фантастика, триллер", "Япония, XXII век. С целью предотвращения преступлений была разработана система Sibyl. Это позволило объективно определять уровень угрозы у каждого гражданина путем проверки его психического состояния на наличие признаков преступного умысла.", [22, 11, 8], "https://anilibria.top/storage/releases/posters/9527/rtnBjQktOOq6QTwssNQ2DUi6g4mEujuy.jpg"),
        make("a40", 33, "Берсерк", "Berserk", "1997", 8.6, "аниме, экшен, фэнтези", "Через предательство и кровь к власти пришел новый король. Его демоны-подручные чинят несправедливости до тех пор, пока в город однажды ночью не приходит тяжело вооруженный воин.", [25], "https://kinopoiskapiunofficial.tech/images/posters/kp/257376.jpg"),
        make("a41", 39486, "Семь смертных грехов", "Nanatsu no Taizai", "2014", 6.8, "аниме, экшен, фэнтези", "Маленький городок в Калифорнии. Его основали предки Харпер Грейс – «звезды» небольшой группы одноклассников. Какие только страсти не разгораются среди них за несколько месяцев до окончания школы!", [24, 24, 24, 24], "https://kinopoiskapiunofficial.tech/images/posters/kp/567420.jpg"),
        make("a42", 11757, "Мастера меча онлайн", "Sword Art Online", "2012", 7.9, "аниме, фантастика, экшен", "Опытному геймеру Кирито повезло поучаствовать в бета-тестировании самой ожидаемой компьютерной игры нового поколения - Sword Art Online.", [25, 24, 47], "https://anilibria.top/storage/releases/posters/4857/3nbHHeAvOFsPJu67L8CuAEmSCKCHiEnh.jpg"),
        make("a43", 397243, "Человек-бензопила. Фильм: История Резе", "Chainsaw Man Movie: Reze-hen", "2025", 8.3, "аниме, экшен, фэнтези, романтика", "Сходив на свидание с Макимой, Дэндзи решает, что отныне его сердце будет принадлежать только ей. Но парень попадает под дождь и прячется в телефонной будке, где укрывается и милая девушка Резе. Она улыбается и приглашает Дэндзи в кафе, где сама работает, а тот, не в силах сопротивляться, начинает заходить туда каждый день и всё больше влюбляется в новую знакомую.", [1], "https://kinopoiskapiunofficial.tech/images/posters/kp/5430477.jpg"),
        make("a44", 21, "Ван-Пис", "One Piece", "1999", 8.7, "аниме, экшен, приключения, фэнтези", "Юный пират Монки Д. Луффи собирает команду и отправляется в плавание по Гранд Лайн на поиски легендарного сокровища Ван-Пис, чтобы стать Королём пиратов.", [1180], "https://anilibria.top/storage/releases/posters/10290/9hzZgHAJRHkGWLE8zXC0vORihiaOkZe9.jpg")
    ]

    static let seasonCountsMap: [String: [Int]] = {
        var map: [String: [Int]] = [:]
        for item in rawAnime { map["builtin_\(item.id)"] = item.seasonCounts }
        return map
    }()

    static let episodeCounts: [String: Int] = {
        var map: [String: Int] = [:]
        for item in rawAnime { map["builtin_\(item.id)"] = item.seasonCounts.reduce(0, +) }
        return map
    }()

    static func seasonsFor(_ normalizedKey: String) -> [Int]? {
        seasonCountsMap[normalizedKey]
    }

    static let allAnime: [MediaSearchResult] = rawAnime.map { item in
        let key = "builtin_\(item.id)"
        let url = URL(string: item.poster)
        return MediaSearchResult(
            id: key,
            normalizedKey: key,
            providerName: "Аниме",
            title: item.title,
            originalTitle: item.orig,
            year: item.year,
            rating: item.rating,
            genre: item.genre,
            description: item.desc,
            isSeries: true,
            posterURL: url,
            backdropURL: url,
            pageURL: URL(string: "https://anilibria.top")!
        )
    }

    static let deathNoteItem: MediaSearchResult = allAnime.first { $0.normalizedKey == "builtin_a17" }!

    static let extraCuratedItems: [MediaSearchResult] = allAnime.filter {
        ["builtin_a17", "builtin_a18", "builtin_a19", "builtin_a20", "builtin_a21", "builtin_a43"].contains($0.normalizedKey)
    }

    static func shelves() -> [MediaShelf] {
        [
            MediaShelf(id: "ba_best", title: "Лучшие аниме", items: Array(allAnime.prefix(50))),
            MediaShelf(id: "ba_action", title: "Экшен и фэнтези", items: allAnime.filter { $0.genre.contains("экшен") || $0.genre.contains("фэнтези") }),
            MediaShelf(id: "ba_sports", title: "Спортивные аниме", items: allAnime.filter { $0.genre.contains("спорт") })
        ].filter { !$0.items.isEmpty }
    }
}

// MARK: - Связанные тайтлы (франшизы и циклы)

enum RelatedTitles {
    private static let separators = [":", " - ", " — ", " – ", ". ", " ("]

    private static let manualGroups: [[String]] = [
        ["builtin_s3", "builtin_s216", "builtin_s217", "builtin_s236"],
        ["builtin_a19", "builtin_a43"],
        ["builtin_m569", "builtin_m570", "builtin_m571"],
        ["builtin_m43", "builtin_m44", "builtin_m45", "builtin_m46", "builtin_m47", "builtin_m48", "builtin_m49", "builtin_m50", "builtin_s279"],
        ["builtin_m51", "builtin_m52", "builtin_m53", "builtin_m54", "builtin_m55", "builtin_m56", "builtin_m57", "builtin_m58", "builtin_m59", "builtin_m60", "builtin_m61"],
        ["builtin_m65", "builtin_m66", "builtin_m67", "builtin_m68", "builtin_m69", "builtin_m70"],
        ["builtin_m26", "builtin_m208", "builtin_m209", "builtin_m210"],
        ["builtin_m85", "builtin_m86", "builtin_m87", "builtin_m88", "builtin_m89", "builtin_m90", "builtin_m91", "builtin_m92", "builtin_m93", "builtin_m94"],
        ["builtin_m244", "builtin_m277", "builtin_m278"],
        ["builtin_m175", "builtin_m176", "builtin_m177", "builtin_m178", "builtin_m179"],
        ["builtin_m167", "builtin_m168", "builtin_m169", "builtin_m170", "builtin_m171", "builtin_m172", "builtin_m173", "builtin_m174"],
        ["builtin_m79", "builtin_m80", "builtin_m81", "builtin_m82", "builtin_m83", "builtin_m84"],
        ["builtin_m17", "builtin_m156", "builtin_m157"],
        ["builtin_m158", "builtin_m159", "builtin_m160", "builtin_m161"],
        ["builtin_m200", "builtin_m201", "builtin_m202", "builtin_m203", "builtin_m204", "builtin_m205", "builtin_m206", "builtin_m207"],
        ["builtin_m193", "builtin_m194", "builtin_m195", "builtin_m196", "builtin_m197", "builtin_m198", "builtin_m199"],
        ["builtin_m74", "builtin_m75", "builtin_m76", "builtin_m77", "builtin_m78"],
        ["builtin_m263", "builtin_m274"]
    ]

    private static let allItems: [MediaSearchResult] =
        BuiltInMoviesCatalog.allMovies + BuiltInSeriesCatalog.allSeries + BuiltInAnimeCatalog.allAnime

    private static let byKey: [String: MediaSearchResult] = {
        var map: [String: MediaSearchResult] = [:]
        for item in allItems { map[item.normalizedKey] = item }
        return map
    }()

    private static func normalize(_ value: String) -> String {
        value.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func titlePrefix(_ title: String) -> (prefix: String, hasSub: Bool) {
        let t = normalize(title)
        var cut: String.Index?
        for sep in separators {
            if let range = t.range(of: sep), range.lowerBound > t.startIndex {
                if cut == nil || range.lowerBound < cut! { cut = range.lowerBound }
            }
        }
        guard let cutIndex = cut else { return (t, false) }
        var prefix = String(t[..<cutIndex])
        while let last = prefix.last, last == " " || last == "." || last == "-" || last == "—" || last == "–" {
            prefix.removeLast()
        }
        return (prefix, true)
    }

    static func related(to item: MediaSearchResult) -> [MediaSearchResult] {
        let key = item.normalizedKey
        // Тайтл из внешнего источника (KP/TVMaze/AniLibria) может совпадать со встроенным —
        // используем его как «себя», чтобы не показать в связанных сам же тайтл.
        let selfItem = byKey[key] ?? allItems.first { candidate in
            normalize(candidate.title) == normalize(item.title) && (item.year.isEmpty || candidate.year == item.year)
        }
        let selfKey = selfItem?.normalizedKey ?? key
        let selfTitle = selfItem?.title ?? item.title
        let itemTitleNorm = normalize(item.title)
        let itemYear = item.year
        var found: [String: MediaSearchResult] = [:]
        for group in manualGroups where group.contains(selfKey) {
            for otherKey in group {
                if otherKey != selfKey, let other = byKey[otherKey] { found[otherKey] = other }
            }
        }
        let base = titlePrefix(selfTitle)
        if base.prefix.count >= 4 {
            for other in allItems {
                if other.normalizedKey == selfKey || found[other.normalizedKey] != nil { continue }
                if normalize(other.title) == itemTitleNorm && (itemYear.isEmpty || other.year == itemYear) { continue }
                let op = titlePrefix(other.title)
                guard !op.prefix.isEmpty, op.prefix == base.prefix else { continue }
                if base.hasSub {
                    if op.hasSub || normalize(other.title) == base.prefix { found[other.normalizedKey] = other }
                } else if op.hasSub {
                    found[other.normalizedKey] = other
                }
            }
        }
        return found.values.sorted { a, b in
            let ya = Int(a.year) ?? 0
            let yb = Int(b.year) ?? 0
            if ya != yb { return ya < yb }
            return a.title.localizedCompare(b.title) == .orderedAscending
        }
    }
}

// MARK: - AniLibria API v1 (Аниме без VPN: Лучшие + Спортивные + Каталог)

private enum AniLibriaCatalogClient {
    struct CatalogResponse: Decodable { let data: [Release]? }
    struct Release: Decodable {
        let id: Int
        let type: TypeInfo?
        let name: NameInfo?
        let year: Int?
        let description: String?
        let episodes_total: Int?
        let poster: PosterInfo?
        let genres: [GenreInfo]?
        let episodes: [EpisodeDTO]?

        struct TypeInfo: Decodable { let value: String? }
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

    static func fetchCurated(queries: [String]) async -> ([MediaSearchResult], [String: Int]) {
        var ordered: [(Int, MediaSearchResult, Int)] = []

        await withTaskGroup(of: (Int, MediaSearchResult?, Int).self) { group in
            for (idx, query) in queries.enumerated() {
                group.addTask {
                    let (found, counts) = (try? await search(query: query)) ?? ([], [:])
                    guard !found.isEmpty else { return (idx, nil, 0) }
                    let normQ = query.lowercased().replacingOccurrences(of: "ё", with: "е")
                    let exact = found
                        .filter {
                            let t = $0.title.lowercased().replacingOccurrences(of: "ё", with: "е")
                            let o = $0.originalTitle.lowercased()
                            return t.contains(normQ) || o.contains(normQ)
                        }
                        .sorted { (Int($0.year) ?? 9999) < (Int($1.year) ?? 9999) }
                        .first

                    guard let chosen = exact ?? found.first else { return (idx, nil, 0) }
                    return (idx, chosen, counts[chosen.normalizedKey] ?? 12)
                }
            }
            for await (idx, item, epCount) in group {
                if let item { ordered.append((idx, item, epCount)) }
            }
        }

        var items: [MediaSearchResult] = []
        var counts: [String: Int] = [:]
        var seen = Set<String>()

        for (_, item, epCount) in ordered.sorted(by: { $0.0 < $1.0 }) {
            if seen.insert(item.normalizedKey).inserted {
                items.append(item)
                counts[item.normalizedKey] = epCount
            }
        }
        return (items, counts)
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
            let preview = buildImageURL(ep.preview?.src ?? ep.preview?.optimized?.src)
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
            let relType = (rel.type?.value ?? "").uppercased()
            let lowTitle = "\(title) \(orig)".lowercased().replacingOccurrences(of: "ё", with: "е")
            if rel.id == 5158 || ((lowTitle.contains("тетрадь смерти") || lowTitle.contains("death note")) && (relType == "MOVIE" || rel.episodes_total == nil)) {
                continue
            }
            let year = rel.year.map { "\($0)" } ?? "—"
            let epCount = rel.episodes_total ?? 12
            counts[key] = epCount

            let genreNames = (rel.genres ?? []).compactMap(\.name).map { $0.lowercased() }
            let genreStr = genreNames.isEmpty ? "аниме" : genreNames.joined(separator: ", ")
            let posterURL = buildImageURL(rel.poster?.src ?? rel.poster?.optimized?.src)

            items.append(MediaSearchResult(
                id: key,
                normalizedKey: key,
                providerName: "Аниме",
                title: title,
                originalTitle: orig,
                year: year,
                rating: 8.3,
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
        "science-fiction": "фантастика", "sci-fi": "фантастика", "sci-fi & fantasy": "фантастика",
        "fantasy": "фэнтези", "thriller": "триллер", "action": "боевик",
        "action & adventure": "боевик, приключения", "adventure": "приключения",
        "mystery": "детектив", "horror": "ужасы", "romance": "мелодрама",
        "supernatural": "мистика", "war": "военный", "history": "история",
        "family": "семейный", "kids & family": "семейный", "anime": "аниме"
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
        "fallout": "Фоллаут",
        "the boy's word: blood on the asphalt": "Слово пацана. Кровь на асфальте",
        "the boy's word": "Слово пацана"
    ]

    static func translateGenres(_ genres: [String]?) -> String {
        guard let genres, !genres.isEmpty else { return "фильм" }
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

// MARK: - Умный поиск по коротким названиям, сокращениям и опечаткам пробелов

private enum SearchQueryHelper {
    private static let shortcuts: [String: String] = [
        "джо джо": "ДжоДжо",
        "джоджо": "ДжоДжо",
        "jojo": "JoJo",
        "жжба": "ДжоДжо",
        "аот": "Атака титанов",
        "aot": "Атака титанов",
        "титаны": "Атака титанов",
        "атака": "Атака титанов",
        "гуль": "Токийский гуль",
        "бензопила": "Человек-бензопила",
        "клинок": "Клинок, рассекающий демонов",
        "крд": "Клинок, рассекающий демонов",
        "магичка": "Магическая битва",
        "маг битва": "Магическая битва",
        "мга": "Моя геройская академия",
        "геройка": "Моя геройская академия",
        "ван пис": "Ван-Пис",
        "ванпис": "Ван-Пис",
        "хантер": "Охотник х Охотник",
        "тетрадь": "Тетрадь смерти",
        "тетрадка": "Тетрадь смерти",
        "волейбол": "Волейбол",
        "блю лок": "Синяя тюрьма",
        "блюлок": "Синяя тюрьма",
        "куроко": "Баскетбол Куроко",
        "тяжкие": "Во все тяжкие",
        "во все": "Во все тяжкие",
        "бб": "Во все тяжкие",
        "соул": "Лучше звоните Соулу",
        "бесстыжие": "Бесстыжие",
        "пацан": "Слово пацана",
        "слово": "Слово пацана",
        "ип": "Игра престолов",
        "престолы": "Игра престолов",
        "осд": "Очень странные дела",
        "странные дела": "Очень странные дела",
        "козырьки": "Острые козырьки",
        "гп": "Гарри Поттер",
        "поттер": "Гарри Поттер",
        "чп": "Человек-паук",
        "паук": "Человек-паук",
        "жч": "Железный человек",
        "бэтс": "Тёмный рыцарь",
        "бэтмен": "Тёмный рыцарь",
        "дедпул": "Дэдпул",
        "дэдпул": "Дэдпул",
        "уик": "Джон Уик",
        "интерстелар": "Интерстеллар",
        "шоушенк": "Побег из Шоушенка",
        "миля": "Зелёная миля",
        "операция ы": "Операция «Ы»",
        "операцияы": "Операция «Ы»",
        "кин дза дза": "Кин-дза-дза!",
        "киндзадза": "Кин-дза-дза!",
        "т 34": "Т-34",
        "т34": "Т-34",
        "ирония судьбы": "Ирония судьбы",
        "служебный роман": "Служебный роман",
        "с легким паром": "Ирония судьбы",
        "белое солнце": "Белое солнце пустыни",
        "джентльмены удачи": "Джентльмены удачи",
        "иван васильевич": "Иван Васильевич меняет профессию",
        "бриллиантовая рука": "Бриллиантовая рука",
        "кавказская пленница": "Кавказская пленница",
        "собачье сердце": "Собачье сердце"
    ]

    static func expand(_ raw: String) -> (primary: String, animeTerms: [String], allSearchTerms: [String]) {
        let lower = raw.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let compact = lower.replacingOccurrences(of: " ", with: "")
        let mapped = shortcuts[lower] ?? shortcuts[compact]
        let primary = mapped ?? raw

        var animeList = [primary]
        if compact != lower && compact.count >= 4 {
            animeList.append(compact)
        }
        if primary.lowercased() != raw.lowercased() {
            animeList.append(raw)
        }

        var seenAnime = Set<String>()
        let uniqueAnime = animeList.filter { seenAnime.insert($0.lowercased()).inserted }

        var allTerms = uniqueAnime
        allTerms.append(compact)
        var seenAll = Set<String>()
        let uniqueAll = allTerms.filter { seenAll.insert($0.lowercased()).inserted }

        return (primary, uniqueAnime, uniqueAll)
    }

    static func matchesLocal(item: MediaSearchResult, terms: [String]) -> Bool {
        let titleNorm = item.title.lowercased().replacingOccurrences(of: "ё", with: "е")
        let titleCompact = titleNorm.replacingOccurrences(of: " ", with: "")
        let origNorm = item.originalTitle.lowercased()
        let origCompact = origNorm.replacingOccurrences(of: " ", with: "")

        for term in terms {
            let t = term.lowercased().replacingOccurrences(of: "ё", with: "е")
            let tCompact = t.replacingOccurrences(of: " ", with: "")
            if titleNorm.contains(t) || origNorm.contains(t) || titleCompact.contains(tCompact) || origCompact.contains(tCompact) {
                return true
            }
        }
        return false
    }
}