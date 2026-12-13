import Foundation

struct ResolvedVideo: Identifiable, Hashable, Sendable {
    let id: String
    let sourceName: String      // "RuTube" или "VK Видео"
    let title: String
    let durationSeconds: Int
    let embedURL: URL
    let score: Int

    var formattedDuration: String {
        let mins = durationSeconds / 60
        if mins >= 60 {
            return "\(mins / 60)ч \(mins % 60)м"
        }
        return "\(mins) мин"
    }
}

enum AutoStreamResolver {
    /// Стоп-слова для отсева реакций, обзоров, трейлеров и нарезок
    private static let junkKeywords: [String] = [
        "реакция", "реакции", "реакт", "react", "reaction",
        "обзор", "разбор", "пересказ", "краткий пересказ", "за 10 минут", "за 5 минут",
        "трейлер", "тизер", "trailer", "teaser", "промо", "анонс",
        "нарезка", "лучшие моменты", "моменты", "приколы", "мемы", "шортс", "shorts",
        "мнение", "критика", "смотрю", "смотрим", "впервые смотрю",
        "эдит", "edit", "amv", "клип", "опенинг", "opening", "эндинг", "ending",
        "спойлер", "интервью", "подкаст", "теории", "пасхалки", "объяснение концовки",
        "стрим", "stream", "прохождение"
    ]

    /// Автоматически ищет видео одновременно на RuTube и VK, фильтрует мусор и возвращает лучшие совпадения
    static func resolve(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Bool,
        isAnime: Bool,
        season: Int,
        episode: Int,
        voiceover: String
    ) async -> [ResolvedVideo] {
        // Реалистичные границы длительности в секундах
        let durationRange: ClosedRange<Int>
        if isAnime && isSeries {
            durationRange = 900...2400       // 15–40 мин (серия аниме)
        } else if isSeries {
            durationRange = 1200...5100      // 20–85 мин (серия сериала)
        } else {
            durationRange = 3900...15000     // 65–250 мин (полнометражный фильм)
        }

        let cleanYear = (year == "—") ? "" : year
        let primaryQuery: String
        let fallbackQuery: String

        if isSeries {
            primaryQuery = "\(title) \(season) сезон \(episode) серия \(voiceover)"
            fallbackQuery = "\(title) \(season) сезон \(episode) серия"
        } else {
            primaryQuery = "\(title) \(cleanYear) фильм \(voiceover)"
            fallbackQuery = "\(title) \(cleanYear) фильм"
        }

        // 1. Первый проход с учётом озвучки
        var candidates = await searchAllPlatforms(query: primaryQuery, minDuration: durationRange.lowerBound)
        var filtered = filterAndRank(
            candidates: candidates,
            title: title,
            originalTitle: originalTitle,
            isSeries: isSeries,
            season: season,
            episode: episode,
            voiceover: voiceover,
            durationRange: durationRange
        )

        // 2. Если с озвучкой ничего чистого не нашлось — ищем без неё
        if filtered.isEmpty {
            candidates = await searchAllPlatforms(query: fallbackQuery, minDuration: durationRange.lowerBound)
            filtered = filterAndRank(
                candidates: candidates,
                title: title,
                originalTitle: originalTitle,
                isSeries: isSeries,
                season: season,
                episode: episode,
                voiceover: voiceover,
                durationRange: durationRange
            )
        }

        return Array(filtered.prefix(6))
    }

    private static func searchAllPlatforms(query: String, minDuration: Int) async -> [ResolvedVideo] {
        var collected: [ResolvedVideo] = []
        let vkToken = SourcesConfig.vkAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)

        await withTaskGroup(of: [ResolvedVideo].self) { group in
            group.addTask {
                await searchRuTube(query: query)
            }
            if !vkToken.isEmpty {
                group.addTask {
                    await searchVK(query: query, minDuration: minDuration, token: vkToken)
                }
            }

            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }
        return collected
    }

    private static func filterAndRank(
        candidates: [ResolvedVideo],
        title: String,
        originalTitle: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        voiceover: String,
        durationRange: ClosedRange<Int>
    ) -> [ResolvedVideo] {
        let titleWords = extractKeywords(from: title)
        let originalWords = extractKeywords(from: originalTitle)
        let voWords = extractKeywords(from: voiceover)

        var seenURLs = Set<String>()
        var scored: [ResolvedVideo] = []

        for item in candidates {
            guard seenURLs.insert(item.embedURL.absoluteString).inserted else { continue }

            let lowerTitle = item.title.lowercased()

            // 1. Жёстко отсекаем реакции, обзоры, трейлеры и нарезки
            if junkKeywords.contains(where: { lowerTitle.contains($0) }) {
                continue
            }

            // 2. Отсекаем ролики неверной длительности
            guard durationRange.contains(item.durationSeconds) else {
                continue
            }

            // 3. Проверяем совпадение по названию фильма / сериала
            let ruMatchCount = titleWords.filter { lowerTitle.contains($0) }.count
            let origMatchCount = originalWords.filter { lowerTitle.contains($0) }.count
            let bestWordMatches = max(ruMatchCount, origMatchCount)

            // Должно совпасть хотя бы одно значимое слово из названия
            if !titleWords.isEmpty && bestWordMatches == 0 {
                continue
            }

            var score = bestWordMatches * 20

            // 4. Для сериалов и аниме проверяем номер серии и сезона
            if isSeries {
                let hasEpisode = matchesEpisode(in: lowerTitle, episode: episode)
                let hasSeason = matchesSeason(in: lowerTitle, season: season)
                if hasEpisode { score += 35 }
                if hasSeason { score += 20 }
                // Если в заголовке явно указана другая серия — понижаем приоритет
                if !hasEpisode { score -= 20 }
            }

            // 5. Бонус за совпадение озвучки
            if voWords.contains(where: { lowerTitle.contains($0) }) {
                score += 15
            }

            // 6. Небольшой бонус за полнометражность
            if item.durationSeconds > durationRange.lowerBound + 600 {
                score += 5
            }

            scored.append(
                ResolvedVideo(
                    id: item.id,
                    sourceName: item.sourceName,
                    title: item.title,
                    durationSeconds: item.durationSeconds,
                    embedURL: item.embedURL,
                    score: score
                )
            )
        }

        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.durationSeconds > rhs.durationSeconds
        }
    }

    private static func extractKeywords(from text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 }
    }

    private static func matchesEpisode(in text: String, episode: Int) -> Bool {
        let patterns = [
            "\(episode) серия", "серия \(episode)",
            "\(episode) эпизод", "эпизод \(episode)",
            "e\(episode)", "e0\(episode)", "ep\(episode)", "ep \(episode)"
        ]
        return patterns.contains { text.contains($0) }
    }

    private static func matchesSeason(in text: String, season: Int) -> Bool {
        let patterns = [
            "\(season) сезон", "сезон \(season)",
            "s\(season)", "s0\(season)"
        ]
        return patterns.contains { text.contains($0) }
    }

    // MARK: - RuTube API

    private struct RuTubeResponse: Decodable {
        let results: [RuTubeItem]?
    }

    private struct RuTubeItem: Decodable {
        let id: String
        let title: String
        let duration: Int?
        let embed_url: String?
    }

    private static func searchRuTube(query: String) async -> [ResolvedVideo] {
        var components = URLComponents(string: "https://rutube.ru/api/search/video/")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "format", value: "json")
        ]
        guard let url = components?.url else { return [] }

        do {
            var request = URLRequest(url: url)
            request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
            request.timeoutInterval = 12

            let (data, _) = try await URLSession.shared.data(for: request)
            let decoded = try JSONDecoder().decode(RuTubeResponse.self, from: data)

            return (decoded.results ?? []).compactMap { item in
                let rawEmbed = item.embed_url ?? "https://rutube.ru/play/embed/\(item.id)"
                guard let embedURL = URL(string: rawEmbed) else { return nil }
                return ResolvedVideo(
                    id: "rt_\(item.id)",
                    sourceName: "RuTube",
                    title: item.title,
                    durationSeconds: item.duration ?? 0,
                    embedURL: embedURL,
                    score: 0
                )
            }
        } catch {
            return []
        }
    }

    // MARK: - VK Video API (подключается автоматически, если указан vkAccessToken)

    private struct VKResponse: Decodable {
        let response: VKBody?
        struct VKBody: Decodable { let items: [VKItem]? }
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
            URLQueryItem(name: "count", value: "15"),
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "v", value: "5.199")
        ]
        guard let url = components?.url else { return [] }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let decoded = try JSONDecoder().decode(VKResponse.self, from: data)

            return (decoded.response?.items ?? []).compactMap { item in
                guard let playerStr = item.player, let embedURL = URL(string: playerStr) else { return nil }
                return ResolvedVideo(
                    id: "vk_\(item.id)",
                    sourceName: "VK Видео",
                    title: item.title ?? query,
                    durationSeconds: item.duration ?? 0,
                    embedURL: embedURL,
                    score: 0
                )
            }
        } catch {
            return []
        }
    }
}