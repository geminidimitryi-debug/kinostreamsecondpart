import Foundation
import Observation

protocol MediaProvider: Sendable {
    var name: String { get }
    func featured() async throws -> [MediaSearchResult]
    func search(query: String) async throws -> [MediaSearchResult]
    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption]
}

struct RemoteCatalogEntry: Decodable, Sendable {
    let id: String
    let title: String
    let originalTitle: String?
    let year: String?
    let rating: Double?
    let genre: String?
    let description: String?
    let isSeries: Bool?
    let posterURL: String?
    let backdropURL: String?
    let voiceovers: [RemoteVoiceover]

    struct RemoteVoiceover: Decodable, Sendable {
        let name: String
        let seasons: [RemoteSeason]
    }
    struct RemoteSeason: Decodable, Sendable {
        let season: Int
        let episodes: [RemoteEpisode]
    }
    struct RemoteEpisode: Decodable, Sendable {
        let episode: Int
        let title: String?
        let durationMinutes: Int?
        let streamURL: String
    }

    func toMediaSearchResult() -> MediaSearchResult {
        MediaSearchResult(
            id: "remote_\(id)",
            normalizedKey: "remote_\(id)",
            providerName: "HLS-каталог",
            title: title,
            originalTitle: originalTitle ?? title,
            year: year ?? "—",
            rating: rating ?? 8.0,
            genre: genre ?? ((isSeries ?? false) ? "сериал" : "фильм"),
            description: description ?? "Описание отсутствует.",
            isSeries: isSeries ?? false,
            posterURL: posterURL.flatMap { URL(string: $0) },
            backdropURL: (backdropURL ?? posterURL).flatMap { URL(string: $0) },
            pageURL: URL(string: "https://example.com")!
        )
    }

    func toVoiceoverOptions() -> [VoiceoverOption] {
        voiceovers.map { vo in
            let seasons = vo.seasons.map { s in
                let eps = s.episodes.compactMap { ep -> EpisodeOption? in
                    guard let url = URL(string: ep.streamURL) else { return nil }
                    return EpisodeOption(
                        id: ep.episode,
                        title: ep.title ?? "Серия \(ep.episode)",
                        durationMinutes: ep.durationMinutes ?? 45,
                        streamURL: url,
                        isDirectStream: true
                    )
                }
                return SeasonOption(id: s.season, episodes: eps)
            }
            return VoiceoverOption(id: "remote_\(id)_\(vo.name)", name: vo.name, seasons: seasons)
        }
    }
}

@Observable
final class SearchAggregator {
    static let shared = SearchAggregator()

    var results: [MediaSearchResult] = []
    var featuredItems: [MediaSearchResult] = []
    var isSearching = false

    private var remoteCache: [String: RemoteCatalogEntry] = [:]
    private var remoteCatalogLoaded = false

    private var siteParsers: [UniversalSiteParser] {
        SourcesConfig.customSites.map { UniversalSiteParser(rule: $0) }
    }

    @MainActor
    private func loadRemoteCatalogIfNeeded() async {
        guard !remoteCatalogLoaded else { return }
        remoteCatalogLoaded = true

        let urlStr = SourcesConfig.remoteCatalogURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !urlStr.isEmpty, let url = URL(string: urlStr) else { return }

        if let (data, _) = try? await URLSession.shared.data(from: url),
           let decoded = try? JSONDecoder().decode([RemoteCatalogEntry].self, from: data) {
            for entry in decoded {
                remoteCache["remote_\(entry.id)"] = entry
            }
        }
    }

    @MainActor
    func loadFeatured() async {
        guard featuredItems.isEmpty else { return }
        await loadRemoteCatalogIfNeeded()

        var collected: [MediaSearchResult] = []
        collected.append(contentsOf: remoteCache.values.map { $0.toMediaSearchResult() })
        collected.append(contentsOf: SourcesConfig.directMovies.map { $0.toMediaSearchResult() })

        await withTaskGroup(of: [MediaSearchResult].self) { group in
            for parser in siteParsers {
                group.addTask {
                    (try? await parser.featured()) ?? []
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }

        var seen = Set<String>()
        featuredItems = collected.filter { seen.insert($0.id).inserted }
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
        await loadRemoteCatalogIfNeeded()

        var found: [MediaSearchResult] = []

        found.append(contentsOf: remoteCache.values
            .filter {
                $0.title.localizedCaseInsensitiveContains(trimmed)
                || ($0.originalTitle?.localizedCaseInsensitiveContains(trimmed) ?? false)
            }
            .map { $0.toMediaSearchResult() }
        )

        found.append(contentsOf: SourcesConfig.directMovies
            .filter { $0.title.localizedCaseInsensitiveContains(trimmed) }
            .map { $0.toMediaSearchResult() }
        )

        // Параллельный поиск по всем добавленным в SourcesConfig.customSites сайтам
        await withTaskGroup(of: [MediaSearchResult].self) { group in
            for parser in siteParsers {
                group.addTask {
                    (try? await parser.search(query: trimmed)) ?? []
                }
            }
            for await batch in group {
                found.append(contentsOf: batch)
            }
        }

        results = found
        isSearching = false
    }

    @MainActor
    func fetchAllSources(for normalizedKey: String, title: String) async -> [MediaSearchResult] {
        if let remote = remoteCache[normalizedKey] {
            return [remote.toMediaSearchResult()]
        }
        if let direct = SourcesConfig.directMovies.first(where: { "direct_\($0.id)" == normalizedKey }) {
            return [direct.toMediaSearchResult()]
        }

        var matches: [MediaSearchResult] = []
        await withTaskGroup(of: [MediaSearchResult].self) { group in
            for parser in siteParsers {
                group.addTask {
                    let items = (try? await parser.search(query: title)) ?? []
                    return items.filter { $0.title.localizedCaseInsensitiveContains(title) }
                }
            }
            for await batch in group {
                if let first = batch.first {
                    matches.append(first)
                }
            }
        }
        return matches
    }

    @MainActor
    func fetchVoiceovers(for item: MediaSearchResult) async -> [VoiceoverOption] {
        if let remote = remoteCache[item.normalizedKey] {
            return remote.toVoiceoverOptions()
        }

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

        if let parser = siteParsers.first(where: { $0.name == item.providerName }) {
            return (try? await parser.fetchVoiceovers(for: item)) ?? []
        }

        return []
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