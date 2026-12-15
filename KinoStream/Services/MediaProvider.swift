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
                return kpShelves + BuiltInMoviesCatalog.russianCollectionShelves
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
                return tmdbShelves + BuiltInMoviesCatalog.russianCollectionShelves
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
            "Тетрадь смерти",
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

        let (bestItems, bestCounts) = await bestTask
        let (sportsItems, sportsCounts) = await sportsTask
        let (latestItems, latestCounts) = await latestTask

        var counts: [String: Int] = [:]
        for (k, v) in latestCounts { counts[k] = v }
        for (k, v) in sportsCounts { counts[k] = v }
        for (k, v) in bestCounts { counts[k] = v }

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

        // 1. Мгновенные подсказки из уже загруженных подборок и Топ-фильмов
        var instantLocal: [MediaSearchResult] = []
        let localPool = SourcesConfig.directMovies.map { $0.toMediaSearchResult() }
            + movieShelves.flatMap(\.items)
            + BuiltInMoviesCatalog.allMovies
            + seriesShelves.flatMap(\.items)
            + animeShelves.flatMap(\.items)

        for item in localPool {
            if SearchQueryHelper.matchesLocal(item: item, terms: allTerms) {
                instantLocal.append(item)
            }
        }

        var localSeen = Set<String>()
        let uniqueInstant = instantLocal.filter { localSeen.insert($0.normalizedKey).inserted }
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
                found.append(contentsOf: batch)
                for (k, v) in epCounts { animeEpisodeCounts[k] = v }
            }
        }

        guard currentGen == searchGeneration, !Task.isCancelled else { return }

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
                    let hiRes = item.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "600x600bb")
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
        make("m37", 1048334, "Джокер", "Joker", "2019", 8.0, "триллер, драма, криминал", "Комик-неудачник Артур Флек сталкивается с жестокостью Готэма и постепенно превращается в символ хаоса.")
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
        make("ru46", 104893, "Generation П", "Generation P", "2011", 6.9, "фантастика, драма, комедия", "Копирайтер Вавилен Татарский становится творцом виртуальной реальности, формирующей сознание целого поколения.")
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
        make("ru124", 45028, "Курьер", "Courier", "1986", 7.8, "драма, комедия", "Странный московский юноша Иван работает курьером и пытается найти своё место в жизни.")
    ]

    static let allMovies: [MediaSearchResult] = foreignMovies + russianMovies + sovietMovies

    /// Отдельные подборки русского и советского кино — добавляются в каталог даже при подключённых API-ключах.
    static var russianCollectionShelves: [MediaShelf] {
        [
            MediaShelf(id: "bi_russian", title: "Русское кино", items: russianMovies),
            MediaShelf(id: "bi_soviet", title: "Советская классика", items: sovietMovies)
        ].filter { !$0.items.isEmpty }
    }

    static func shelves(from items: [MediaSearchResult]) -> [MediaShelf] {
        let genreShelves: [MediaShelf] = [
            MediaShelf(id: "bi_scifi", title: "Фантастика", items: Array(items.filter { $0.genre.contains("фантастика") }.prefix(30))),
            MediaShelf(id: "bi_action", title: "Боевики и криминал", items: Array(items.filter { $0.genre.contains("боевик") || $0.genre.contains("криминал") }.prefix(30))),
            MediaShelf(id: "bi_comedy", title: "Комедии", items: Array(items.filter { $0.genre.contains("комедия") }.prefix(30))),
            MediaShelf(id: "bi_thriller", title: "Триллеры и драмы", items: Array(items.filter { $0.genre.contains("триллер") || $0.genre.contains("драма") }.prefix(30)))
        ]

        let mainShelves: [MediaShelf] = [
            MediaShelf(id: "bi_top25", title: "Лучшие фильмы", items: Array(items.prefix(25)))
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

// MARK: - AniLibria API v1 (Аниме без VPN: Лучшие + Спортивные + Каталог)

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