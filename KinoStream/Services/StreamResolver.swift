import Foundation

struct ResolvedVideo: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let durationSeconds: Int
    let embedURL: URL

    var formattedDuration: String {
        let mins = durationSeconds / 60
        if mins >= 60 {
            return "\(mins / 60)ч \(mins % 60)м"
        }
        return "\(mins) мин"
    }
}

enum StreamResolver {
    /// Автоматически подбирает прямые embed-плееры без показа страницы поиска
    static func resolve(
        providerName: String,
        title: String,
        year: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        voiceover: String
    ) async -> [ResolvedVideo] {
        let minDuration = isSeries ? 900 : 2400 // Отсекаем трейлеры (15+ мин для серий, 40+ мин для фильмов)

        let primaryQuery: String
        let fallbackQuery: String

        if isSeries {
            primaryQuery = "\(title) \(season) сезон \(episode) серия \(voiceover)"
            fallbackQuery = "\(title) \(season) сезон \(episode) серия"
        } else {
            let cleanYear = (year == "—") ? "" : year
            primaryQuery = "\(title) \(cleanYear) фильм \(voiceover)"
            fallbackQuery = "\(title) \(cleanYear) фильм"
        }

        let lowerProvider = providerName.lowercased()

        if lowerProvider.contains("rutube") {
            let primary = await searchRuTube(query: primaryQuery, minDuration: minDuration)
            if !primary.isEmpty { return primary }
            return await searchRuTube(query: fallbackQuery, minDuration: minDuration)
        }

        if lowerProvider.contains("vk") {
            let token = SourcesConfig.vkAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { return [] }
            let primary = await searchVK(query: primaryQuery, minDuration: minDuration, token: token)
            if !primary.isEmpty { return primary }
            return await searchVK(query: fallbackQuery, minDuration: minDuration, token: token)
        }

        return []
    }

    // MARK: - RuTube API (работает без ключа)

    private struct RuTubeResponse: Decodable {
        let results: [RuTubeItem]?
    }

    private struct RuTubeItem: Decodable {
        let id: String
        let title: String
        let duration: Int?
        let embed_url: String?
    }

    private static func searchRuTube(query: String, minDuration: Int) async -> [ResolvedVideo] {
        var components = URLComponents(string: "https://rutube.ru/api/search/video/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { return [] }

        do {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(RuTubeResponse.self, from: data)
            let items = decoded.results ?? []

            let mapped: [ResolvedVideo] = items.compactMap { item in
                let rawEmbed = item.embed_url ?? "https://rutube.ru/play/embed/\(item.id)"
                guard let embedURL = URL(string: rawEmbed) else { return nil }
                return ResolvedVideo(
                    id: item.id,
                    title: item.title,
                    durationSeconds: item.duration ?? 0,
                    embedURL: embedURL
                )
            }

            // Сначала берём полные серии/фильмы, если их нет — сортируем по длительности (самые длинные сверху)
            let fullLength = mapped.filter { $0.durationSeconds >= minDuration }
            let result = fullLength.isEmpty
                ? mapped.sorted { $0.durationSeconds > $1.durationSeconds }
                : fullLength

            return Array(result.prefix(6))
        } catch {
            return []
        }
    }

    // MARK: - VK Video API (если указан SourcesConfig.vkAccessToken)

    private struct VKResponse: Decodable {
        let response: VKBody?
        struct VKBody: Decodable {
            let items: [VKItem]?
        }
        struct VKItem: Decodable {
            let id: Int
            let title: String?
            let duration: Int?
            let player: String?
        }
    }

    private static func searchVK(query: String, minDuration: Int, token: String) async -> [ResolvedVideo] {
        var components = URLComponents(string: "https://api.vk.com/method/video.search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "longer", value: "\(minDuration)"),
            URLQueryItem(name: "count", value: "8"),
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "v", value: "5.199")
        ]
        guard let url = components?.url else { return [] }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let decoded = try JSONDecoder().decode(VKResponse.self, from: data)
            let items = decoded.response?.items ?? []

            return items.compactMap { item in
                guard let playerStr = item.player, let embedURL = URL(string: playerStr) else { return nil }
                return ResolvedVideo(
                    id: "vk_\(item.id)",
                    title: item.title ?? query,
                    durationSeconds: item.duration ?? 0,
                    embedURL: embedURL
                )
            }
        } catch {
            return []
        }
    }
}