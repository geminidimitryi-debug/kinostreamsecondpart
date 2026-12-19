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
            //    (исключаем фильм «Тетрадь смерти» id=5158 / MOVIE)
            let matchingReleases = releases.filter { rel in
                let ru = rel.name?.main ?? ""
                let en = rel.name?.english ?? ""
                let low = normalize("\(ru) \(en)")
                if rel.id == 5158 || ((low.contains("тетрадь смерти") || low.contains("death note")) && (rel.type?.value ?? "").uppercased() == "MOVIE") {
                    return false
                }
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

            guard !tvReleases.isEmpty else { return nil }
            let pool = tvReleases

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
            var qOpts: [StreamQualityOption] = []
            if let s = ep.hls_1080, !s.isEmpty, let u = URL(string: s) {
                qOpts.append(StreamQualityOption(label: "1080p", height: 1080, url: u))
            }
            if let s = ep.hls_720, !s.isEmpty, let u = URL(string: s) {
                qOpts.append(StreamQualityOption(label: "720p", height: 720, url: u))
            }
            if let s = ep.hls_480, !s.isEmpty, let u = URL(string: s) {
                qOpts.append(StreamQualityOption(label: "480p", height: 480, url: u))
            }
            guard let streamURL = qOpts.first?.url else {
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
                qualityOptions: qOpts,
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

    // MARK: - Бесплатный резервный источник аниме (Yani.tv + Kodik прямой HLS)

    private actor YaniCache {
        static let shared = YaniCache()
        private var videos: [Int: [YaniVideo]] = [:]
        func get(_ id: Int) -> [YaniVideo]? { videos[id] }
        func set(_ id: Int, list: [YaniVideo]) { videos[id] = list }
    }

    private struct YaniSearchResponse: Decodable { let response: [YaniAnime]? }
    private struct YaniAnime: Decodable {
        let anime_id: Int?
        let anime_url: String?
        let title: String?
        let year: Int?
    }
    private struct YaniVideosResponse: Decodable { let response: [YaniVideo]? }
    private struct YaniVideo: Decodable, Sendable {
        let number: String?
        let iframe_url: String?
        let data: YaniVideoData?
        struct YaniVideoData: Decodable, Sendable {
            let player: String?
            let dubbing: String?
        }
    }

    static func resolveYaniKodik(
        title: String,
        originalTitle: String,
        season: Int,
        episode: Int,
        preferredVoiceover: String
    ) async -> [ResolvedVideo] {
        var queries: [String] = []
        for q in [title, originalTitle].map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !q.isEmpty {
            if !queries.contains(q) { queries.append(q) }
        }

        var targetAnimeId: Int?
        var targetTitle = title

        for q in queries {
            var comp = URLComponents(string: "https://api.yani.tv/anime")
            comp?.queryItems = [URLQueryItem(name: "q", value: q)]
            guard let url = comp?.url else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 12
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")

            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let decoded = try? JSONDecoder().decode(YaniSearchResponse.self, from: data) else { continue }

            var candidates: [(id: Int, year: Int, title: String)] = []
            for item in decoded.response ?? [] {
                guard let aid = item.anime_id, aid > 0, let t = item.title, !t.isEmpty else { continue }
                let slug = (item.anime_url ?? "").lowercased()
                if slug.contains("film") || slug.contains("movie") { continue }
                if titlesMatch(candidate: t, expected: title)
                    || titlesMatch(candidate: t, expected: originalTitle)
                    || normalize(t).contains(normalize(title)) {
                    candidates.append((aid, item.year ?? 9999, t))
                }
            }
            if !candidates.isEmpty {
                let sorted = candidates.sorted { $0.year < $1.year }
                let picked: (id: Int, year: Int, title: String)
                if season > 1 && sorted.count >= season {
                    picked = sorted.first(where: { normalize($0.title).contains("\(season)") }) ?? sorted[season - 1]
                } else {
                    picked = sorted.first(where: { !normalize($0.title).contains("перезапись") && !normalize($0.title).contains("2") }) ?? sorted[0]
                }
                targetAnimeId = picked.id
                targetTitle = picked.title
                break
            }
        }

        guard let animeId = targetAnimeId else { return [] }

        let videos: [YaniVideo]
        if let cached = await YaniCache.shared.get(animeId) {
            videos = cached
        } else {
            guard let vURL = URL(string: "https://api.yani.tv/anime/\(animeId)/videos") else { return [] }
            var req = URLRequest(url: vURL)
            req.timeoutInterval = 12
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let decoded = try? JSONDecoder().decode(YaniVideosResponse.self, from: data),
                  let list = decoded.response else { return [] }
            await YaniCache.shared.set(animeId, list: list)
            videos = list
        }

        let prefLow = normalize(preferredVoiceover)
        var matches: [(dub: String, iframe: String, prio: Int)] = []
        var seenIframes = Set<String>()

        for v in videos {
            let player = v.data?.player ?? ""
            guard player.localizedCaseInsensitiveContains("Kodik") else { continue }
            guard let epStr = v.number, Int(epStr.trimmingCharacters(in: .whitespacesAndNewlines)) == episode else { continue }
            var ifr = (v.iframe_url ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !ifr.isEmpty else { continue }
            if ifr.hasPrefix("//") { ifr = "https:\(ifr)" }
            guard ifr.hasPrefix("http"), seenIframes.insert(ifr).inserted else { continue }

            let dub = (v.data?.dubbing?.isEmpty == false) ? v.data!.dubbing! : "Озвучка"
            let dLow = normalize(dub)
            var prio = 50
            if !prefLow.isEmpty && (dLow.contains(prefLow) || prefLow.contains(dLow)) { prio += 200 }
            if dLow.contains("дублир") || dLow.contains("дубляж") { prio += 80 }
            else if dLow.contains("2x2") || dLow.contains("anilibria") || dLow.contains("anidub") || dLow.contains("студийн") { prio += 60 }
            else if dLow.contains("субтитр") { prio += 20 }
            matches.append((dub, ifr, prio))
        }

        var out: [ResolvedVideo] = []
        for (idx, cand) in matches.sorted(by: { $0.prio > $1.prio }).prefix(4).enumerated() {
            guard let iframeURL = URL(string: cand.iframe) else { continue }
            let qOpts = await extractKodikQualities(iframeURL: iframeURL)
            guard let streamURL = qOpts.first?.url else { continue }
            out.append(ResolvedVideo(
                id: "yani_\(animeId)_\(episode)_\(idx)",
                sourceName: "Kodik • \(cand.dub)",
                title: "\(targetTitle) • \(episode) серия (\(cand.dub))",
                durationSeconds: 1440,
                embedURL: iframeURL,
                directStreamURL: streamURL,
                streamHeaders: ["User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"],
                qualityOptions: qOpts,
                score: 340 - idx
            ))
            if out.count >= 2 { break }
        }
        return out
    }

    private static func extractKodikQualities(iframeURL: URL) async -> [StreamQualityOption] {
        let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        var req = URLRequest(url: iframeURL)
        req.timeoutInterval = 12
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("https://yummyani.me/", forHTTPHeaderField: "Referer")

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let html = String(data: data, encoding: .utf8) else { return [] }

        func grab(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
                  let r = Range(match.range(at: 1), in: html) else { return nil }
            return String(html[r])
        }

        guard let d = grab(#"var\s+domain\s*=\s*"([^"]+)""#),
              let dSign = grab(#"var\s+d_sign\s*=\s*"([^"]+)""#),
              let pd = grab(#"var\s+pd\s*=\s*"([^"]+)""#),
              let pdSign = grab(#"var\s+pd_sign\s*=\s*"([^"]+)""#),
              let ref = grab(#"var\s+ref\s*=\s*"([^"]+)""#),
              let refSign = grab(#"var\s+ref_sign\s*=\s*"([^"]+)""#),
              let vType = grab(#"vInfo\.type\s*=\s*'([^']+)'"#),
              let vHash = grab(#"vInfo\.hash\s*=\s*'([^']+)'"#),
              let vId = grab(#"vInfo\.id\s*=\s*'([^']+)'"#) else { return [] }

        let host = iframeURL.host ?? "kodikplayer.com"
        guard let ftorURL = URL(string: "https://\(host)/ftor") else { return [] }

        var formItems = URLComponents()
        formItems.queryItems = [
            URLQueryItem(name: "d", value: d),
            URLQueryItem(name: "d_sign", value: dSign),
            URLQueryItem(name: "pd", value: pd),
            URLQueryItem(name: "pd_sign", value: pdSign),
            URLQueryItem(name: "ref", value: ref),
            URLQueryItem(name: "ref_sign", value: refSign),
            URLQueryItem(name: "bad_user", value: "false"),
            URLQueryItem(name: "cdn_is_working", value: "true"),
            URLQueryItem(name: "type", value: vType),
            URLQueryItem(name: "hash", value: vHash),
            URLQueryItem(name: "id", value: vId)
        ]

        var postReq = URLRequest(url: ftorURL)
        postReq.httpMethod = "POST"
        postReq.timeoutInterval = 12
        postReq.httpBody = formItems.percentEncodedQuery?.data(using: .utf8)
        postReq.setValue(ua, forHTTPHeaderField: "User-Agent")
        postReq.setValue(iframeURL.absoluteString, forHTTPHeaderField: "Referer")
        postReq.setValue("https://\(host)", forHTTPHeaderField: "Origin")
        postReq.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        postReq.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")

        guard let (fData, _) = try? await URLSession.shared.data(for: postReq),
              let root = try? JSONSerialization.jsonObject(with: fData) as? [String: Any],
              let links = root["links"] as? [String: [[String: Any]]] else { return [] }

        var result: [StreamQualityOption] = []
        var seenURLs = Set<String>()
        for key in links.keys.sorted(by: { (Int($0) ?? 0) > (Int($1) ?? 0) }) {
            guard let src = links[key]?.first?["src"] as? String, !src.isEmpty else { continue }
            var rotated = ""
            for scalar in src.unicodeScalars {
                let v = scalar.value
                if v >= 65 && v <= 90 {
                    rotated.unicodeScalars.append(UnicodeScalar(65 + ((v - 65 + 18) % 26))!)
                } else if v >= 97 && v <= 122 {
                    rotated.unicodeScalars.append(UnicodeScalar(97 + ((v - 97 + 18) % 26))!)
                } else {
                    rotated.unicodeScalars.append(scalar)
                }
            }
            let rem = rotated.count % 4
            let padded = rem == 0 ? rotated : rotated + String(repeating: "=", count: 4 - rem)
            guard let b64Data = Data(base64Encoded: padded),
                  let decoded = String(data: b64Data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !decoded.isEmpty else { continue }
            let urlStr = decoded.hasPrefix("//") ? "https:\(decoded)" : decoded
            guard let u = URL(string: urlStr), seenURLs.insert(u.absoluteString).inserted else { continue }
            result.append(StreamQualityOption(label: "\(key)p", height: Int(key) ?? 0, url: u))
        }
        return result
    }
}