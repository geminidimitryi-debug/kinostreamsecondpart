import Foundation
import Observation

protocol MediaProvider: Sendable {
    var name: String { get }
    func featured() async throws -> [MediaSearchResult]
    func search(query: String) async throws -> [MediaSearchResult]
    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption]
}

// MARK: - Агрегатор параллельного поиска

@Observable
final class SearchAggregator {
    static let shared = SearchAggregator(providers: [
        DemoStreamProviderA(),
        DemoStreamProviderB()
    ])

    let providers: [MediaProvider]
    var results: [MediaSearchResult] = []
    var featuredItems: [MediaSearchResult] = []
    var isSearching = false

    init(providers: [MediaProvider]) {
        self.providers = providers
    }

    @MainActor
    func loadFeatured() async {
        guard featuredItems.isEmpty else { return }
        var collected: [MediaSearchResult] = []
        await withTaskGroup(of: [MediaSearchResult].self) { group in
            for provider in providers {
                group.addTask {
                    (try? await provider.featured()) ?? []
                }
            }
            for await items in group {
                collected.append(contentsOf: items)
            }
        }
        // Убираем дубликаты по normalizedKey для витрины
        var seen = Set<String>()
        featuredItems = collected.filter { seen.insert($0.normalizedKey).inserted }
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

        await withTaskGroup(of: [MediaSearchResult].self) { group in
            for provider in providers {
                group.addTask {
                    (try? await provider.search(query: trimmed)) ?? []
                }
            }
            for await batch in group {
                results.append(contentsOf: batch)
            }
        }

        isSearching = false
    }

    func fetchAllSources(for normalizedKey: String, title: String) async -> [MediaSearchResult] {
        var found: [MediaSearchResult] = []
        await withTaskGroup(of: [MediaSearchResult].self) { group in
            for provider in providers {
                group.addTask {
                    let items = (try? await provider.search(query: title)) ?? []
                    return items.filter { $0.normalizedKey == normalizedKey }
                }
            }
            for await items in group {
                found.append(contentsOf: items)
            }
        }
        return found
    }

    func fetchVoiceovers(for item: MediaSearchResult) async -> [VoiceoverOption] {
        guard let provider = providers.first(where: { $0.name == item.providerName }) else {
            return []
        }
        return (try? await provider.fetchVoiceovers(for: item)) ?? []
    }
}

// MARK: - Демо-провайдер 1 (Прямой HLS / AVPlayer)

struct DemoStreamProviderA: MediaProvider {
    let name = "Источник HLS-1"

    private let sampleHLS = URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8")!

    private var catalog: [MediaSearchResult] {
        [
            MediaSearchResult(
                id: "a_shameless",
                normalizedKey: "shameless_us",
                providerName: name,
                title: "Бесстыжие",
                originalTitle: "Shameless",
                year: "2011–2021",
                rating: 8.7,
                genre: "драма, комедия",
                description: "История о неблагополучной семье Галлагеров из южной части Чикаго, где старшая дочь Фиона пытается удержать на плаву пятерых братьев и сестёр.",
                isSeries: true,
                posterURL: URL(string: "https://images.unsplash.com/photo-1536440136628-849c177e76a1?w=600"),
                backdropURL: URL(string: "https://images.unsplash.com/photo-1489599849927-2ee91cede3ba?w=1200"),
                pageURL: URL(string: "https://example.com/provider-a/shameless")!
            ),
            MediaSearchResult(
                id: "a_interstellar",
                normalizedKey: "interstellar_2014",
                providerName: name,
                title: "Интерстеллар",
                originalTitle: "Interstellar",
                year: "2014",
                rating: 8.6,
                genre: "фантастика, драма",
                description: "Когда засуха и пыльные бури приводят человечество к кризису, группа исследователей отправляется сквозь червоточину в поисках нового дома.",
                isSeries: false,
                posterURL: URL(string: "https://images.unsplash.com/photo-1451187580459-43490279c0fa?w=600"),
                backdropURL: URL(string: "https://images.unsplash.com/photo-1446776811953-b23d57bd21aa?w=1200"),
                pageURL: URL(string: "https://example.com/provider-a/interstellar")!
            )
        ]
    }

    func featured() async throws -> [MediaSearchResult] {
        catalog
    }

    func search(query: String) async throws -> [MediaSearchResult] {
        let q = query.lowercased()
        return catalog.filter {
            $0.title.lowercased().contains(q) || $0.originalTitle.lowercased().contains(q)
        }
    }

    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption] {
        if item.isSeries {
            return [
                VoiceoverOption(
                    id: "a_alexfilm",
                    name: "AlexFilm (18+)",
                    seasons: makeDemoSeasons(streamURL: sampleHLS, isDirect: true)
                ),
                VoiceoverOption(
                    id: "a_orig",
                    name: "Оригинал + субтитры",
                    seasons: makeDemoSeasons(streamURL: sampleHLS, isDirect: true)
                )
            ]
        } else {
            return [
                VoiceoverOption(
                    id: "a_dub",
                    name: "Дубляж (HD 1080p)",
                    seasons: [
                        SeasonOption(id: 1, episodes: [
                            EpisodeOption(id: 1, title: item.title, durationMinutes: 169, streamURL: sampleHLS, isDirectStream: true)
                        ])
                    ]
                )
            ]
        }
    }
}

// MARK: - Демо-провайдер 2 (Альтернативный источник с другими озвучками)

struct DemoStreamProviderB: MediaProvider {
    let name = "Источник HLS-2"

    private let sampleHLS = URL(string: "https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8")!

    private var catalog: [MediaSearchResult] {
        [
            MediaSearchResult(
                id: "b_shameless",
                normalizedKey: "shameless_us",
                providerName: name,
                title: "Бесстыжие",
                originalTitle: "Shameless",
                year: "2011–2021",
                rating: 8.7,
                genre: "драма, комедия",
                description: "История о неблагополучной семье Галлагеров из южной части Чикаго.",
                isSeries: true,
                posterURL: URL(string: "https://images.unsplash.com/photo-1536440136628-849c177e76a1?w=600"),
                backdropURL: URL(string: "https://images.unsplash.com/photo-1489599849927-2ee91cede3ba?w=1200"),
                pageURL: URL(string: "https://example.com/provider-b/shameless")!
            ),
            MediaSearchResult(
                id: "b_breaking_bad",
                normalizedKey: "breaking_bad",
                providerName: name,
                title: "Во все тяжкие",
                originalTitle: "Breaking Bad",
                year: "2008–2013",
                rating: 8.9,
                genre: "криминал, драма",
                description: "Школьный учитель химии Уолтер Уайт узнаёт о тяжёлом диагнозе и решает обеспечить семью любыми способами.",
                isSeries: true,
                posterURL: URL(string: "https://images.unsplash.com/photo-1518676590629-3dcbd9c5a5c9?w=600"),
                backdropURL: URL(string: "https://images.unsplash.com/photo-1478720568477-152d9b164e26?w=1200"),
                pageURL: URL(string: "https://example.com/provider-b/breaking-bad")!
            )
        ]
    }

    func featured() async throws -> [MediaSearchResult] {
        catalog
    }

    func search(query: String) async throws -> [MediaSearchResult] {
        let q = query.lowercased()
        return catalog.filter {
            $0.title.lowercased().contains(q) || $0.originalTitle.lowercased().contains(q)
        }
    }

    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption] {
        [
            VoiceoverOption(
                id: "b_lostfilm",
                name: "LostFilm",
                seasons: makeDemoSeasons(streamURL: sampleHLS, isDirect: true)
            ),
            VoiceoverOption(
                id: "b_kubik",
                name: "Кубик в Кубе",
                seasons: makeDemoSeasons(streamURL: sampleHLS, isDirect: true)
            )
        ]
    }
}

private func makeDemoSeasons(streamURL: URL, isDirect: Bool) -> [SeasonOption] {
    (1...3).map { season in
        let episodes = (1...6).map { ep in
            EpisodeOption(
                id: ep,
                title: "Серия \(ep)",
                durationMinutes: 52,
                streamURL: streamURL,
                isDirectStream: isDirect
            )
        }
        return SeasonOption(id: season, episodes: episodes)
    }
}