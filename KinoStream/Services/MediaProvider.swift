import Foundation
import Observation

protocol MediaProvider: Sendable {
    var name: String { get }
    func featured() async throws -> [MediaSearchResult]
    func search(query: String) async throws -> [MediaSearchResult]
    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption]
}

// MARK: - Агрегатор каталогов (Аниме + Сериалы + Фильмы) и сайтов

@Observable
final class SearchAggregator {
    static let shared = SearchAggregator()

    var results: [MediaSearchResult] = []
    var featuredItems: [MediaSearchResult] = []
    var isSearching = false

    private var catalogCache: [String: MediaSearchResult] = [:]
    private var animeEpisodeCounts: [String: Int] = [:]

    private var useTMDB: Bool {
        !SourcesConfig.tmdbApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @MainActor
    func loadFeatured() async {
        guard featuredItems.isEmpty else { return }

        var collected: [MediaSearchResult] = SourcesConfig.directMovies.map { $0.toMediaSearchResult() }

        await withTaskGroup(of: ([MediaSearchResult], [String: Int]).self) { group in
            // 1. Популярное аниме (Shikimori)
            group.addTask {
                let res = (try? await ShikimoriClient.fetchPopular()) ?? ([], [:])
                return res
            }
            // 2. Тренды кино/сериалов (TMDB или iTunes)
            if useTMDB {
                group.addTask {
                    let items = (try? await TMDBClient.fetchTrending()) ?? []
                    return (items, [:])
                }
            } else {
                group.addTask {
                    let items = (try? await ITunesCatalogClient.search(query: "фантастика")) ?? []
                    return (items, [:])
                }
            }

            for await (batch, epCounts) in group {
                collected.append(contentsOf: batch)
                for (k, v) in epCounts { animeEpisodeCounts[k] = v }
            }
        }

        var seen = Set<String>()
        let unique = collected.filter { seen.insert($0.normalizedKey).inserted }
        for item in unique {
            catalogCache[item.normalizedKey] = item
        }
        featuredItems = unique
    }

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

        await withTaskGroup(of: ([MediaSearchResult], [String: Int]).self) { group in
            // Аниме (Shikimori — ищет и на русском, и на английском)
            group.addTask {
                (try? await ShikimoriClient.search(query: trimmed)) ?? ([], [:])
            }

            if useTMDB {
                // Фильмы + Сериалы на русском (TMDB)
                group.addTask {
                    let items = (try? await TMDBClient.search(query: trimmed)) ?? []
                    return (items, [:])
                }
            } else {
                // Сериалы (TVMaze — реальные сезоны и серии)
                group.addTask {
                    let items = (try? await TVMazeClient.search(query: trimmed)) ?? []
                    return (items, [:])
                }
                // Фильмы на русском (iTunes)
                group.addTask {
                    let items = (try? await ITunesCatalogClient.search(query: trimmed)) ?? []
                    return (items, [:])
                }
            }

            for await (batch, epCounts) in group {
                found.append(contentsOf: batch)
                for (k, v) in epCounts { animeEpisodeCounts[k] = v }
            }
        }

        for item in found {
            catalogCache[item.normalizedKey] = item
        }
        results = found
        isSearching = false
    }

    @MainActor
    func fetchAllSources(for normalizedKey: String, title: String) async -> [MediaSearchResult] {
        if let direct = SourcesConfig.directMovies.first(where: { "direct_\($0.id)" == normalizedKey }) {
            return [direct.toMediaSearchResult()]
        }

        guard let base = catalogCache[normalizedKey] ?? featuredItems.first(where: { $0.normalizedKey == normalizedKey }) else {
            return []
        }

        let category = detectCategory(for: base)
        let matchingSites = SourcesConfig.webSources.filter { $0.categories.contains(category) }
        let sitesToUse = matchingSites.isEmpty ? SourcesConfig.webSources : matchingSites

        return sitesToUse.map { site in
            MediaSearchResult(
                id: "\(base.normalizedKey)_\(site.id)",
                normalizedKey: base.normalizedKey,
                providerName: site.name,
                title: base.title,
                originalTitle: base.originalTitle,
                year: base.year,
                rating: base.rating,
                genre: base.genre,
                description: base.description,
                isSeries: base.isSeries,
                posterURL: base.posterURL,
                backdropURL: base.backdropURL,
                pageURL: buildURL(site: site, item: base, season: 1, episode: 1, voiceover: site.voiceovers.first ?? "")
            )
        }
    }

    @MainActor
    func fetchVoiceovers(for item: MediaSearchResult) async -> [VoiceoverOption] {
        // 1. Прямой поток
        if let direct = SourcesConfig.directMovies.first(where: { "direct_\($0.id)" == item.normalizedKey }),
           let url = URL(string: direct.streamURL) {
            return [
                VoiceoverOption(
                    id: "direct_\(direct.id)",
                    name: direct.voiceoverName,
                    seasons: [
                        SeasonOption(id: 1, episodes: [
                            EpisodeOption(id: 1, title: direct.title, durationMinutes: 90, streamURL: url, isDirectStream: true)
                        ])
                    ]
                )
            ]
        }

        guard let site = SourcesConfig.webSources.first(where: { $0.name == item.providerName }) else {
            return []
        }

        // 2. Получаем реальную структуру сезонов и серий в зависимости от каталога
        let rawSeasons = await loadSeasonsStructure(for: item)

        return site.voiceovers.map { voName in
            let seasons: [SeasonOption] = rawSeasons.map { seasonData in
                let episodes: [EpisodeOption] = seasonData.episodes.map { ep in
                    let targetURL = buildURL(
                        site: site,
                        item: item,
                        season: seasonData.seasonNumber,
                        episode: ep.number,
                        voiceover: voName
                    )
                    return EpisodeOption(
                        id: ep.number,
                        title: ep.title,
                        durationMinutes: ep.duration,
                        streamURL: targetURL,
                        isDirectStream: false
                    )
                }
                return SeasonOption(id: seasonData.seasonNumber, episodes: episodes)
            }

            return VoiceoverOption(
                id: "\(site.id)_\(voName)",
                name: voName,
                seasons: seasons
            )
        }
    }

    private struct RawSeasonData {
        let seasonNumber: Int
        let episodes: [(number: Int, title: String, duration: Int)]
    }

    private func loadSeasonsStructure(for item: MediaSearchResult) async -> [RawSeasonData] {
        guard item.isSeries else {
            return [RawSeasonData(seasonNumber: 1, episodes: [(1, item.title, 110)])]
        }

        // Аниме (Shikimori)
        if item.normalizedKey.hasPrefix("shiki_") {
            let count = max(1, animeEpisodeCounts[item.normalizedKey] ?? 12)
            let eps = (1...count).map { ($0, "Серия \($0)", 24) }
            return [RawSeasonData(seasonNumber: 1, episodes: eps)]
        }

        // Сериал (TVMaze — реальные сезоны и названия серий)
        if item.normalizedKey.hasPrefix("tvmaze_"),
           let showId = Int(item.normalizedKey.replacingOccurrences(of: "tvmaze_", with: "")) {
            let grouped = (try? await TVMazeClient.fetchEpisodes(showId: showId)) ?? []
            if !grouped.isEmpty {
                return grouped.map { RawSeasonData(seasonNumber: $0.season, episodes: $0.episodes) }
            }
        }

        // Сериал (TMDB)
        if item.normalizedKey.hasPrefix("tmdb_tv_"), useTMDB,
           let tvId = Int(item.normalizedKey.replacingOccurrences(of: "tmdb_tv_", with: "")) {
            let counts = (try? await TMDBClient.fetchSeasons(tvId: tvId)) ?? []
            if !counts.isEmpty {
                return counts.map { pair in
                    let eps = (1...max(1, pair.episodes)).map { ($0, "Серия \($0)", 45) }
                    return RawSeasonData(seasonNumber: pair.season, episodes: eps)
                }
            }
        }

        // Запасной вариант
        let fallback = (1...10).map { ($0, "Серия \($0)", 45) }
        return [RawSeasonData(seasonNumber: 1, episodes: fallback)]
    }

    private func detectCategory(for item: MediaSearchResult) -> MediaCategory {
        if item.normalizedKey.hasPrefix("shiki_") { return .anime }
        if item.isSeries { return .series }
        return .movie
    }

    private func buildURL(site: WebSiteSource, item: MediaSearchResult, season: Int, episode: Int, voiceover: String) -> URL {
        let template = item.isSeries ? site.seriesTemplate : site.movieTemplate

        func encode(_ str: String) -> String {
            str.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? str
        }

        let filled = template
            .replacingOccurrences(of: "{query}", with: encode(item.title))
            .replacingOccurrences(of: "{original}", with: encode(item.originalTitle))
            .replacingOccurrences(of: "{year}", with: encode(item.year))
            .replacingOccurrences(of: "{season}", with: "\(season)")
            .replacingOccurrences(of: "{episode}", with: "\(episode)")
            .replacingOccurrences(of: "{voiceover}", with: encode(voiceover))

        return URL(string: filled) ?? URL(string: "https://rutube.ru")!
    }
}

private extension DirectLegalMovie {
    func toMediaSearchResult() -> MediaSearchResult {
        MediaSearchResult(
            id: "direct_\(id)",
            normalizedKey: "direct_\(id)",
            providerName: "Прямой поток",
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

// MARK: - 1. Аниме-каталог без ключа (Shikimori API, на русском)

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

        struct ImageInfo: Decodable {
            let original: String?
            let preview: String?
        }
    }

    static func fetchPopular() async throws -> ([MediaSearchResult], [String: Int]) {
        guard let url = URL(string: "https://shikimori.one/api/animes?limit=15&order=popularity&status=released") else {
            return ([], [:])
        }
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

            if epCount > 0 {
                episodeCounts[key] = epCount
            }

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

// MARK: - 2. Каталог сериалов без ключа (TVMaze API — реальные сезоны и серии)

private enum TVMazeClient {
    struct SearchEntry: Decodable {
        let show: Show
    }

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
    }

    static func search(query: String) async throws -> [MediaSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.tvmaze.com/search/shows?q=\(encoded)") else {
            return []
        }

        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode([SearchEntry].self, from: data)

        return decoded.prefix(15).map { entry in
            let show = entry.show
            let key = "tvmaze_\(show.id)"
            let year = String((show.premiered ?? "").prefix(4))
            let cleanSummary = (show.summary ?? "Описание отсутствует.")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)

            return MediaSearchResult(
                id: key,
                normalizedKey: key,
                providerName: "Сериалы",
                title: show.name,
                originalTitle: show.name,
                year: year.isEmpty ? "—" : year,
                rating: show.rating?.average ?? 7.4,
                genre: (show.genres?.isEmpty == false) ? show.genres!.joined(separator: ", ").lowercased() : "сериал",
                description: cleanSummary,
                isSeries: true,
                posterURL: show.image?.medium.flatMap { URL(string: $0) },
                backdropURL: show.image?.original.flatMap { URL(string: $0) },
                pageURL: URL(string: "https://www.tvmaze.com/shows/\(show.id)")!
            )
        }
    }

    static func fetchEpisodes(showId: Int) async throws -> [(season: Int, episodes: [(number: Int, title: String, duration: Int)])] {
        guard let url = URL(string: "https://api.tvmaze.com/shows/\(showId)/episodes") else { return [] }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode([EpisodeDTO].self, from: data)

        let grouped = Dictionary(grouping: decoded) { $0.season }
        return grouped.keys.sorted().map { seasonNum in
            let eps = (grouped[seasonNum] ?? []).enumerated().map { idx, ep in
                (number: ep.number ?? (idx + 1), title: ep.name, duration: ep.runtime ?? 45)
            }
            return (season: seasonNum, episodes: eps)
        }
    }
}

// MARK: - 3. Каталог фильмов на русском без ключа (iTunes Search API)

private enum ITunesCatalogClient {
    struct Response: Decodable {
        let results: [Item]
    }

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

    static func search(query: String) async throws -> [MediaSearchResult] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&country=ru&lang=ru_ru&media=movie&limit=20") else {
            return []
        }

        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(Response.self, from: data)

        return decoded.results.compactMap { item in
            guard let title = item.trackName ?? item.collectionName else { return nil }
            let rawId = item.trackId ?? item.collectionId ?? title.hashValue
            let year = String((item.releaseDate ?? "").prefix(4))
            let hiResPoster = item.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "600x600bb")

            return MediaSearchResult(
                id: "itunes_\(rawId)",
                normalizedKey: "itunes_\(rawId)",
                providerName: "Фильмы",
                title: title,
                originalTitle: title,
                year: year.isEmpty ? "—" : year,
                rating: 7.5,
                genre: item.primaryGenreName ?? "кино",
                description: item.longDescription ?? item.shortDescription ?? "Описание отсутствует.",
                isSeries: false,
                posterURL: hiResPoster.flatMap { URL(string: $0) },
                backdropURL: hiResPoster.flatMap { URL(string: $0) },
                pageURL: URL(string: "https://rutube.ru")!
            )
        }
    }
}

// MARK: - 4. Опциональный TMDB (если указан ключ в SourcesConfig.tmdbApiKey)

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
        struct SeasonInfo: Decodable {
            let season_number: Int
            let episode_count: Int
        }
    }

    static func fetchTrending() async throws -> [MediaSearchResult] {
        let key = SourcesConfig.tmdbApiKey
        guard let url = URL(string: "https://api.themoviedb.org/3/trending/all/week?api_key=\(key)&language=ru-RU") else {
            return []
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        return mapItems(decoded.results)
    }

    static func search(query: String) async throws -> [MediaSearchResult] {
        let key = SourcesConfig.tmdbApiKey
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://api.themoviedb.org/3/search/multi?api_key=\(key)&language=ru-RU&query=\(encoded)") else {
            return []
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(SearchResponse.self, from: data)
        return mapItems(decoded.results)
    }

    static func fetchSeasons(tvId: Int) async throws -> [(season: Int, episodes: Int)] {
        let key = SourcesConfig.tmdbApiKey
        guard let url = URL(string: "https://api.themoviedb.org/3/tv/\(tvId)?api_key=\(key)&language=ru-RU") else {
            return []
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let decoded = try JSONDecoder().decode(TVDetails.self, from: data)
        return (decoded.seasons ?? [])
            .filter { $0.season_number > 0 && $0.episode_count > 0 }
            .map { ($0.season_number, $0.episode_count) }
    }

    private static func mapItems(_ items: [Item]) -> [MediaSearchResult] {
        items.compactMap { item in
            let type = item.media_type ?? (item.title != nil ? "movie" : "tv")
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
                posterURL: item.poster_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") },
                backdropURL: item.backdrop_path.flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") },
                pageURL: URL(string: "https://rutube.ru")!
            )
        }
    }
}