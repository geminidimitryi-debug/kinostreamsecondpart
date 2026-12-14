import Foundation

enum AnimeSourcesResolver {

    /// Ищет аниме в AniLibria / AniLiberty API v1 со строгой проверкой названия и сезона
    static func resolveAniLibria(
        title: String,
        originalTitle: String,
        season: Int,
        episode: Int
    ) async -> ResolvedVideo? {
        let queries = [title, originalTitle]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for query in queries {
            if let found = await searchAniLibria(
                query: query,
                expectedTitle: title,
                expectedOriginal: originalTitle,
                season: season,
                episode: episode
            ) {
                return found
            }
        }
        return nil
    }

    /// Ищет все озвучки через Kodik API (если указан токен)
    static func resolveKodik(
        shikimoriId: String?,
        title: String,
        season: Int,
        episode: Int,
        preferredVoiceover: String
    ) async -> [ResolvedVideo] {
        let token = PlayerSettings.shared.effectiveKodikToken
        guard !token.isEmpty else { return [] }

        var components = URLComponents(string: "https://kodikapi.com/search")
        var items: [URLQueryItem] = [
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "with_episodes", value: "true")
        ]

        if let shiki = shikimoriId, !shiki.isEmpty {
            items.append(URLQueryItem(name: "shikimori_id", value: shiki))
        } else {
            items.append(URLQueryItem(name: "title", value: title))
            items.append(URLQueryItem(name: "types", value: "anime-serial,anime"))
        }
        components?.queryItems = items

        guard let url = components?.url else { return [] }

        do {
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            let (data, _) = try await URLSession.shared.data(for: req)
            let decoded = try JSONDecoder().decode(KodikResponse.self, from: data)

            let preferredNorm = preferredVoiceover.lowercased()
            var videos: [ResolvedVideo] = []

            for item in decoded.results ?? [] {
                let studio = item.translation?.title ?? "Kodik"
                var linkStr = item.link

                if let seasonDict = item.seasons?["\(season)"]?.episodes,
                   let epLink = seasonDict["\(episode)"] {
                    linkStr = epLink
                } else if season == 1,
                          let firstSeason = item.seasons?.values.first?.episodes,
                          let epLink = firstSeason["\(episode)"] {
                    linkStr = epLink
                } else if season > 1 {
                    continue
                }

                if linkStr.hasPrefix("//") {
                    linkStr = "https:\(linkStr)"
                }
                guard let embedURL = URL(string: linkStr) else { continue }

                var score = 200
                if studio.lowercased().contains(preferredNorm) || preferredNorm.contains(studio.lowercased()) {
                    score += 120
                }

                videos.append(
                    ResolvedVideo(
                        id: "kodik_\(item.id)_\(season)_\(episode)",
                        sourceName: "Kodik • \(studio)",
                        title: "\(item.title) (\(studio)) — \(episode) серия",
                        durationSeconds: 1440,
                        embedURL: embedURL,
                        directStreamURL: nil,
                        score: score
                    )
                )
            }

            return videos.sorted { $0.score > $1.score }
        } catch {
            return []
        }
    }

    // MARK: - AniLiberty / AniLibria API v1

    private struct AniLibriaReleaseSummary: Decodable {
        let id: Int
        let year: Int?
        let type: TypeInfo?
        let name: NameInfo?

        struct TypeInfo: Decodable { let value: String? }
        struct NameInfo: Decodable {
            let main: String?
            let english: String?
        }
    }

    private struct AniLibriaReleaseDetail: Decodable {
        let id: Int
        let name: AniLibriaReleaseSummary.NameInfo?
        let episodes: [AniLibriaEpisode]?
    }

    private struct AniLibriaEpisode: Decodable {
        let id: String?
        let ordinal: Double?
        let sort_order: Int?
        let name: String?
        let duration: Int?
        let hls_1080: String?
        let hls_720: String?
        let hls_480: String?
    }

    private static func searchAniLibria(
        query: String,
        expectedTitle: String,
        expectedOriginal: String,
        season: Int,
        episode: Int
    ) async -> ResolvedVideo? {
        var components = URLComponents(string: "https://anilibria.top/api/v1/app/search/releases")
        components?.queryItems = [URLQueryItem(name: "query", value: query)]
        guard let searchURL = components?.url else { return nil }

        do {
            var req = URLRequest(url: searchURL)
            req.timeoutInterval = 10
            let (data, _) = try await URLSession.shared.data(for: req)
            let releases = try JSONDecoder().decode([AniLibriaReleaseSummary].self, from: data)
            guard !releases.isEmpty else { return nil }

            // 1. Оставляем ТОЛЬКО релизы, название которых действительно совпадает с искомым аниме
            let matchingReleases = releases.filter { rel in
                let ru = rel.name?.main ?? ""
                let en = rel.name?.english ?? ""
                return titlesMatch(candidate: ru, expected: expectedTitle)
                    || titlesMatch(candidate: en, expected: expectedOriginal)
                    || titlesMatch(candidate: ru, expected: expectedOriginal)
                    || titlesMatch(candidate: en, expected: expectedTitle)
            }

            guard !matchingReleases.isEmpty else { return nil }

            // 2. Выбираем нужный сезон (НИКОГДА не подсовываем 1-й сезон вместо 3-го или 4-го)
            let tvReleases = matchingReleases
                .filter { ($0.type?.value ?? "TV").uppercased() != "MOVIE" }
                .sorted { ($0.year ?? 9999) < ($1.year ?? 9999) }

            let pool = tvReleases.isEmpty ? matchingReleases : tvReleases

            let chosen: AniLibriaReleaseSummary?
            if season == 1 {
                chosen = pool.first { rel in
                    let full = normalize("\(rel.name?.main ?? "") \(rel.name?.english ?? "")")
                    return !full.contains("2 сезон") && !full.contains("3 сезон") && !full.contains("4 сезон")
                        && !full.contains("season 2") && !full.contains("season 3") && !full.contains("season 4")
                } ?? pool.first
            } else {
                // Сначала ищем явное упоминание номера сезона ("2 сезон", "season 3", "часть 2")
                if let explicit = pool.first(where: { rel in
                    let full = normalize("\(rel.name?.main ?? "") \(rel.name?.english ?? "")")
                    return full.contains("\(season) сезон")
                        || full.contains("сезон \(season)")
                        || full.contains("season \(season)")
                        || full.contains(" \(season)")
                }) {
                    chosen = explicit
                } else if pool.count >= season {
                    // Если у сезонов разные подзаголовки (как «Токийский гуль: Перерождение»), берём по хронологии выхода
                    chosen = pool[season - 1]
                } else {
                    // Нужного сезона нет на AniLibria — возвращаем nil вместо 1-го сезона
                    chosen = nil
                }
            }

            guard let targetRelease = chosen,
                  let detailURL = URL(string: "https://anilibria.top/api/v1/anime/releases/\(targetRelease.id)") else {
                return nil
            }

            var detailReq = URLRequest(url: detailURL)
            detailReq.timeoutInterval = 10
            let (detailData, _) = try await URLSession.shared.data(for: detailReq)
            let detail = try JSONDecoder().decode(AniLibriaReleaseDetail.self, from: detailData)

            guard let episodes = detail.episodes, !episodes.isEmpty else { return nil }

            let targetEp = episodes.first(where: {
                if let ord = $0.ordinal, Int(ord) == episode { return true }
                if let sort = $0.sort_order, sort == episode { return true }
                return false
            })

            guard let ep = targetEp else { return nil }
            let rawStream = ep.hls_1080 ?? ep.hls_720 ?? ep.hls_480
            guard let streamStr = rawStream, !streamStr.isEmpty,
                  let streamURL = URL(string: streamStr) else {
                return nil
            }

            let releaseTitle = detail.name?.main ?? query
            let epName = (ep.name?.isEmpty == false) ? " — \(ep.name!)" : ""

            return ResolvedVideo(
                id: "anilibria_\(detail.id)_\(episode)",
                sourceName: "AniLibria (HLS)",
                title: "\(releaseTitle) • \(episode) серия\(epName)",
                durationSeconds: ep.duration ?? 1440,
                embedURL: streamURL,
                directStreamURL: streamURL,
                score: 350
            )
        } catch {
            return nil
        }
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    private static func tokens(from text: String) -> [String] {
        let stop: Set<String> = ["в", "на", "и", "с", "о", "по", "the", "a", "an", "of", "no", "tv", "сезон", "season"]
        let all = normalize(text)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 2 && !stop.contains($0) }
        return all
    }

    private static func titlesMatch(candidate: String, expected: String) -> Bool {
        let candTokens = tokens(from: candidate)
        let expTokens = tokens(from: expected)
        guard !candTokens.isEmpty, !expTokens.isEmpty else { return false }

        var matched = 0
        for word in expTokens {
            let found = candTokens.contains { tok in
                if tok == word { return true }
                if word.count >= 5 && tok.count >= 5 {
                    let stem = String(word.prefix(word.count - 2))
                    if tok.hasPrefix(stem) && abs(tok.count - word.count) <= 2 { return true }
                }
                return false
            }
            if found { matched += 1 }
        }

        // Для названий из 1–3 слов («Человек-бензопила», «Токийский гуль») обязаны совпасть ВСЕ слова
        let required = expTokens.count <= 3 ? expTokens.count : Int(ceil(Double(expTokens.count) * 0.8))
        return matched >= required
    }

    // MARK: - Kodik Models

    private struct KodikResponse: Decodable {
        let results: [KodikItem]?
    }

    private struct KodikItem: Decodable {
        let id: String
        let title: String
        let link: String
        let translation: KodikTranslation?
        let seasons: [String: KodikSeason]?
    }

    private struct KodikTranslation: Decodable {
        let title: String
    }

    private struct KodikSeason: Decodable {
        let episodes: [String: String]?
    }
}