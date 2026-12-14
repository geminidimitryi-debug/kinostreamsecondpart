import Foundation

enum AnimeSourcesResolver {

    /// Ищет аниме в AniLibria / AniLiberty API v1 (работает без токена, отдаёт прямой .m3u8 для CustomApplePlayerView)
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
            if let found = await searchAniLibria(query: query, season: season, episode: episode) {
                return found
            }
        }
        return nil
    }

    /// Ищет все озвучки (AniDub, Студийная Банда, Dream Cast, AniLibria и др.) через Kodik API (если указан токен)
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

                // Если есть конкретная ссылка на нужный сезон и серию
                if let seasonDict = item.seasons?["\(season)"]?.episodes,
                   let epLink = seasonDict["\(episode)"] {
                    linkStr = epLink
                } else if let firstSeason = item.seasons?.values.first?.episodes,
                          let epLink = firstSeason["\(episode)"] {
                    linkStr = epLink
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
        let name: NameInfo?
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

    private static func searchAniLibria(query: String, season: Int, episode: Int) async -> ResolvedVideo? {
        var components = URLComponents(string: "https://anilibria.top/api/v1/app/search/releases")
        components?.queryItems = [URLQueryItem(name: "query", value: query)]
        guard let searchURL = components?.url else { return nil }

        do {
            var req = URLRequest(url: searchURL)
            req.timeoutInterval = 10
            let (data, _) = try await URLSession.shared.data(for: req)
            let releases = try JSONDecoder().decode([AniLibriaReleaseSummary].self, from: data)
            guard !releases.isEmpty else { return nil }

            // Если ищем 2+ сезон, приоритезируем релиз с номером сезона в названии
            let chosen: AniLibriaReleaseSummary
            if season > 1,
               let seasonMatch = releases.first(where: {
                   let full = (($0.name?.main ?? "") + " " + ($0.name?.english ?? "")).lowercased()
                   return full.contains("\(season)")
               }) {
                chosen = seasonMatch
            } else {
                chosen = releases[0]
            }

            guard let detailURL = URL(string: "https://anilibria.top/api/v1/anime/releases/\(chosen.id)") else {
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
            }) ?? (episodes.indices.contains(episode - 1) ? episodes[episode - 1] : nil)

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