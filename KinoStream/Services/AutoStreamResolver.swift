import Foundation

struct ResolvedVideo: Identifiable, Hashable, Sendable {
    let id: String
    let sourceName: String
    let title: String
    let durationSeconds: Int
    let embedURL: URL
    let directStreamURL: URL?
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
    private static let junkKeywords: [String] = [
        "реакция", "реакции", "реакт", "react", "reaction",
        "обзор", "разбор", "пересказ", "краткий пересказ", "за 10 минут", "за 5 минут",
        "трейлер", "тизер", "trailer", "teaser", "промо", "анонс",
        "нарезка", "лучшие моменты", "моменты", "приколы", "мемы", "шортс", "shorts",
        "мнение", "критика", "смотрю", "смотрим", "впервые смотрю",
        "эдит", "edit", "amv", "клип", "опенинг", "opening", "эндинг", "ending",
        "спойлер", "интервью", "подкаст", "теории", "пасхалки", "объяснение концовки",
        "стрим", "stream", "прохождение", "геймплей", "gameplay", "летсплей", "letsplay",
        "майнкрафт", "minecraft", "роблокс", "roblox", "гта", "gta", "rp", "рп",
        "озвучка манги", "манга", "manga", "комикс", "аудиокнига", "фанфик", "пародия",
        "все серии", "весь сезон", "полностью сезон", "подряд", "марафон", "сборник"
    ]

    private static let foreignRemakeMarkers: [String] = [
        "русская версия", "российская версия", "нтв", "стс", "тнт", "ремейк", "адаптация"
    ]

    private static let stopWords: Set<String> = [
        "в", "во", "на", "с", "со", "и", "к", "по", "о", "об", "из", "от", "за", "у", "до", "не", "но", "а",
        "the", "a", "an", "of", "in", "on", "at", "to", "for", "and", "or",
        "сериал", "фильм", "аниме", "смотреть", "онлайн", "hd", "1080", "720"
    ]

    private static let sxeRegex = try? NSRegularExpression(
        pattern: #"(?<![a-zа-яё0-9])s0*(\d{1,2})\s*[.\-_ ]?\s*e0*(\d{1,4})(?!\d)"#,
        options: [.caseInsensitive]
    )
    private static let xFormatRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)0*(\d{1,2})\s*[xх]\s*0*(\d{1,4})(?!\d)"#,
        options: [.caseInsensitive]
    )
    private static let seasonBeforeRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)0*(\d{1,2})\s*(?:сезон(?:а|е|ов)?|сез\.?|season)(?![a-zа-яё0-9])"#,
        options: [.caseInsensitive]
    )
    private static let seasonAfterRegex = try? NSRegularExpression(
        pattern: #"(?<![a-zа-яё0-9])(?:сезон|season)\s*[:#№\-]?\s*0*(\d{1,2})(?!\d)"#,
        options: [.caseInsensitive]
    )
    private static let episodeBeforeRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)0*(\d{1,4})\s*(?:сери(?:я|и|ю|й)|сер\.?|эпизод(?:а|е|ов)?|эп\.?|episode|ep\.?)(?![a-zа-яё0-9])"#,
        options: [.caseInsensitive]
    )
    private static let episodeAfterRegex = try? NSRegularExpression(
        pattern: #"(?<![a-zа-яё0-9])(?:серия|серии|эпизод|episode|ep\.?)\s*[:#№\-]?\s*0*(\d{1,4})(?!\d)"#,
        options: [.caseInsensitive]
    )
    private static let episodeRangeRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)(\d{1,3})\s*[-–—]\s*(\d{1,3})\s*(?:сери(?:и|й|я)|сер\.?|эпизод(?:ы|ов)?|ep)"#,
        options: [.caseInsensitive]
    )
    private static let episodeRangeAfterRegex = try? NSRegularExpression(
        pattern: #"(?:серии|серий|эпизоды|episodes)\s*[:#№]?\s*(\d{1,3})\s*[-–—]\s*(\d{1,3})(?!\d)"#,
        options: [.caseInsensitive]
    )
    private static let yearRegex = try? NSRegularExpression(
        pattern: #"(?<!\d)(19\d{2}|20[0-2]\d)(?!\d)"#
    )

    static func resolve(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Bool,
        isAnime: Bool,
        season: Int,
        episode: Int,
        voiceover: String,
        preferredSource: MediaSourcePreference = .auto,
        blockedIds: Set<String> = [],
        normalizedKey: String = ""
    ) async -> [ResolvedVideo] {

        // 0. Проверяем персональный сайт для конкретного сериала (например, «Бесстыжие»)
        if let customSiteVideo = await resolveTitleSiteOverride(
            title: title,
            originalTitle: originalTitle,
            season: season,
            episode: episode
        ) {
            return [customSiteVideo]
        }

        // 1. Для аниме сначала пробуем специализированные источники (AniLibria HLS + Kodik со всеми озвучками)
        var specialAnimeVideos: [ResolvedVideo] = []
        if isAnime && preferredSource == .auto {
            let shikiId = normalizedKey.hasPrefix("shiki_")
                ? normalizedKey.replacingOccurrences(of: "shiki_", with: "")
                : nil

            async let kodikTask = AnimeSourcesResolver.resolveKodik(
                shikimoriId: shikiId,
                title: title,
                season: season,
                episode: episode,
                preferredVoiceover: voiceover
            )
            async let anilibriaTask = AnimeSourcesResolver.resolveAniLibria(
                title: title,
                originalTitle: originalTitle,
                season: season,
                episode: episode
            )

            let kodikFound = await kodikTask
            let anilibriaFound = await anilibriaTask

            let wantsAniLibria = voiceover.lowercased().contains("anilibria")
            if wantsAniLibria, let al = anilibriaFound, !blockedIds.contains(al.id) {
                specialAnimeVideos.append(al)
            }
            specialAnimeVideos.append(contentsOf: kodikFound.filter { !blockedIds.contains($0.id) })
            if !wantsAniLibria, let al = anilibriaFound, !blockedIds.contains(al.id) {
                specialAnimeVideos.append(al)
            }

            if !specialAnimeVideos.isEmpty && (wantsAniLibria || !kodikFound.isEmpty) {
                return Array(specialAnimeVideos.prefix(8))
            }
        }

        // 2. Поиск по RuTube и VK Видео
        let durationRange: ClosedRange<Int>
        if isAnime && isSeries {
            durationRange = 900...2700
        } else if isSeries {
            durationRange = 1100...5400
        } else {
            durationRange = 3600...16000
        }

        let cleanVoiceover = voiceover
            .replacingOccurrences(of: "(Нативный HLS)", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let queries = buildQueries(
            title: title,
            originalTitle: originalTitle,
            year: year,
            isSeries: isSeries,
            isAnime: isAnime,
            season: season,
            episode: episode,
            voiceover: cleanVoiceover
        )

        var allCandidates: [ResolvedVideo] = []
        await withTaskGroup(of: [ResolvedVideo].self) { group in
            for query in queries {
                group.addTask {
                    await searchPlatforms(
                        query: query,
                        minDuration: durationRange.lowerBound,
                        preferredSource: preferredSource
                    )
                }
            }
            for await batch in group {
                allCandidates.append(contentsOf: batch)
            }
        }

        let strictResults = filterAndRankStrict(
            candidates: allCandidates,
            title: title,
            originalTitle: originalTitle,
            year: year,
            isSeries: isSeries,
            season: season,
            episode: episode,
            voiceover: cleanVoiceover,
            durationRange: durationRange,
            blockedIds: blockedIds
        )

        // Пробуем достать проверенный прямой HLS-поток (.m3u8) с RuTube API,
        // чтобы фильм открывался сразу в нашем CustomApplePlayerView (без интерфейса RuTube).
        let topStrict = Array(strictResults.prefix(4))
        var enrichedStrict: [ResolvedVideo] = []
        await withTaskGroup(of: ResolvedVideo.self) { group in
            for video in topStrict {
                group.addTask {
                    if video.id.hasPrefix("rt_") {
                        let rtId = String(video.id.dropFirst(3))
                        if let hls = await fetchVerifiedRuTubeHLS(videoId: rtId) {
                            return ResolvedVideo(
                                id: video.id,
                                sourceName: "RuTube (Нативный HLS)",
                                title: video.title,
                                durationSeconds: video.durationSeconds,
                                embedURL: video.embedURL,
                                directStreamURL: hls,
                                score: video.score + 20
                            )
                        }
                    }
                    return video
                }
            }
            for await item in group {
                enrichedStrict.append(item)
            }
        }

        var combined = specialAnimeVideos + enrichedStrict
        combined.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.durationSeconds > rhs.durationSeconds
        }

        // 3. Гарантированный фолбэк для VK Видео
        if combined.isEmpty && preferredSource == .vk {
            let vkQuery = queries.first ?? title
            if let encoded = vkQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let fallbackURL = URL(string: "https://vkvideo.ru/?q=\(encoded)") {
                return [
                    ResolvedVideo(
                        id: "vk_web_\(vkQuery.hashValue)",
                        sourceName: "VK Видео (Поиск)",
                        title: "\(title) — выберите видео в VK",
                        durationSeconds: 0,
                        embedURL: fallbackURL,
                        directStreamURL: nil,
                        score: 1
                    )
                ]
            }
        }

        return Array(combined.prefix(8))
    }

    // MARK: - Персональный сайт для «Бесстыжих» и других сериалов

    private static func resolveTitleSiteOverride(
        title: String,
        originalTitle: String,
        season: Int,
        episode: Int
    ) async -> ResolvedVideo? {
        let combinedTitle = normalize("\(title) \(originalTitle)")

        let userShamelessTemplate = PlayerSettings.shared.shamelessSiteTemplate
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !userShamelessTemplate.isEmpty,
           (combinedTitle.contains("бесстыжие") || combinedTitle.contains("shameless")) {
            return await buildOverrideVideo(
                siteName: "Сайт Бесстыжие",
                template: userShamelessTemplate,
                title: title,
                season: season,
                episode: episode
            )
        }

        for rule in SourcesConfig.titleSiteOverrides {
            let cleanTemplate = rule.urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTemplate.isEmpty else { continue }
            if rule.keywords.contains(where: { combinedTitle.contains(normalize($0)) }) {
                return await buildOverrideVideo(
                    siteName: rule.siteName,
                    template: cleanTemplate,
                    title: title,
                    season: season,
                    episode: episode
                )
            }
        }

        return nil
    }

    private static func buildOverrideVideo(
        siteName: String,
        template: String,
        title: String,
        season: Int,
        episode: Int
    ) async -> ResolvedVideo? {
        let filled = template
            .replacingOccurrences(of: "{season}", with: "\(season)")
            .replacingOccurrences(of: "{episode}", with: "\(episode)")
            .replacingOccurrences(of: "{s02}", with: String(format: "%02d", season))
            .replacingOccurrences(of: "{e02}", with: String(format: "%02d", episode))

        let withScheme = (filled.hasPrefix("http://") || filled.hasPrefix("https://"))
            ? filled
            : "https://\(filled)"

        guard let targetURL = URL(string: withScheme) else { return nil }

        let lower = withScheme.lowercased()
        if lower.contains(".m3u8") || lower.contains(".mp4") {
            return ResolvedVideo(
                id: "override_\(siteName)_\(season)_\(episode)",
                sourceName: siteName,
                title: "\(title) — С\(season) Э\(episode)",
                durationSeconds: 3200,
                embedURL: targetURL,
                directStreamURL: targetURL,
                score: 500
            )
        }

        let extracted = await extractDirectOrEmbed(from: targetURL)

        return ResolvedVideo(
            id: "override_\(siteName)_\(season)_\(episode)",
            sourceName: siteName,
            title: "\(title) — С\(season) Э\(episode)",
            durationSeconds: 3200,
            embedURL: extracted.embedURL ?? targetURL,
            directStreamURL: extracted.directURL,
            score: 500
        )
    }

    // MARK: - Извлечение прямого потока (.m3u8 / .mp4) или чистого iframe плеера

    private static func extractDirectStream(from pageURL: URL) async -> URL? {
        let result = await extractDirectOrEmbed(from: pageURL)
        return result.directURL
    }

    private static func extractDirectOrEmbed(from pageURL: URL, referer: URL? = nil, depth: Int = 0) async -> (directURL: URL?, embedURL: URL?) {
        var req = URLRequest(url: pageURL)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
        if let referer {
            req.setValue(referer.absoluteString, forHTTPHeaderField: "Referer")
        }
        req.timeoutInterval = 7

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let rawText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) else {
            return (nil, nil)
        }

        let unescaped = rawText.replacingOccurrences(of: "\\/", with: "/")

        let streamPattern = #"https?://[^"'\s<>\\]+\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?"#
        if let regex = try? NSRegularExpression(pattern: streamPattern, options: [.caseInsensitive]) {
            let range = NSRange(unescaped.startIndex..<unescaped.endIndex, in: unescaped)
            for match in regex.matches(in: unescaped, range: range) {
                if let r = Range(match.range, in: unescaped),
                   let url = URL(string: String(unescaped[r])) {
                    return (url, nil)
                }
            }
        }

        guard depth == 0 else { return (nil, nil) }

        let iframePattern = #"<iframe[^>]+src=["']([^"']+)["']"#
        if let regex = try? NSRegularExpression(pattern: iframePattern, options: [.caseInsensitive]) {
            let range = NSRange(unescaped.startIndex..<unescaped.endIndex, in: unescaped)
            for match in regex.matches(in: unescaped, range: range) {
                guard let r = Range(match.range(at: 1), in: unescaped) else { continue }
                let rawSrc = String(unescaped[r]).trimmingCharacters(in: .whitespacesAndNewlines)
                let lowerSrc = rawSrc.lowercased()

                if lowerSrc.contains("google") || lowerSrc.contains("yandex") || lowerSrc.contains("doubleclick") || lowerSrc.contains("vk.com/widget") {
                    continue
                }

                let resolvedIframe: URL?
                if rawSrc.hasPrefix("//") {
                    resolvedIframe = URL(string: "https:\(rawSrc)")
                } else if rawSrc.hasPrefix("http") {
                    resolvedIframe = URL(string: rawSrc)
                } else {
                    resolvedIframe = URL(string: rawSrc, relativeTo: pageURL)?.absoluteURL
                }

                guard let iframeURL = resolvedIframe else { continue }

                let nested = await extractDirectOrEmbed(from: iframeURL, referer: pageURL, depth: 1)
                if let direct = nested.directURL {
                    return (direct, iframeURL)
                }
                return (nil, iframeURL)
            }
        }

        return (nil, nil)
    }

    private static func buildQueries(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Bool,
        isAnime: Bool,
        season: Int,
        episode: Int,
        voiceover: String
    ) -> [String] {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanOrig = originalTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanYear = (year == "—" || year.isEmpty) ? "" : String(year.prefix(4))
        let hasDistinctOrig = !cleanOrig.isEmpty && normalize(cleanOrig) != normalize(cleanTitle)

        var list: [String] = []

        if isSeries {
            if isAnime && season == 1 {
                list.append("\(cleanTitle) \(episode) серия \(voiceover)")
                list.append("\(cleanTitle) \(episode) серия")
                list.append("\(cleanTitle) 1 сезон \(episode) серия")
            } else {
                list.append("\(cleanTitle) \(season) сезон \(episode) серия \(voiceover)")
                list.append("\(cleanTitle) \(season) сезон \(episode) серия")
                if season == 1 {
                    list.append("\(cleanTitle) \(episode) серия")
                }
            }

            if hasDistinctOrig {
                let sPad = String(format: "%02d", season)
                let ePad = String(format: "%02d", episode)
                list.append("\(cleanOrig) \(season) сезон \(episode) серия")
                list.append("\(cleanOrig) S\(sPad)E\(ePad)")
            }
        } else {
            list.append("\(cleanTitle) \(cleanYear) фильм \(voiceover)")
            list.append("\(cleanTitle) \(cleanYear) фильм")
            list.append("\(cleanTitle) \(cleanYear)")
            if hasDistinctOrig {
                list.append("\(cleanOrig) \(cleanYear)")
            }
        }

        var seen = Set<String>()
        return list
            .map { $0.replacingOccurrences(of: "  ", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private static func searchPlatforms(
        query: String,
        minDuration: Int,
        preferredSource: MediaSourcePreference
    ) async -> [ResolvedVideo] {
        var collected: [ResolvedVideo] = []
        let vkToken = PlayerSettings.shared.effectiveVKToken

        await withTaskGroup(of: [ResolvedVideo].self) { group in
            if preferredSource == .auto || preferredSource == .rutube {
                group.addTask {
                    await searchRuTube(query: query)
                }
            }
            if preferredSource == .auto || preferredSource == .vk {
                group.addTask {
                    if !vkToken.isEmpty {
                        let apiItems = await searchVKAPI(query: query, minDuration: minDuration, token: vkToken)
                        if !apiItems.isEmpty { return apiItems }
                    }
                    return await searchVKPublicWeb(query: query)
                }
            }
            for await batch in group {
                collected.append(contentsOf: batch)
            }
        }
        return collected
    }

    private static func filterAndRankStrict(
        candidates: [ResolvedVideo],
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        voiceover: String,
        durationRange: ClosedRange<Int>,
        blockedIds: Set<String>
    ) -> [ResolvedVideo] {
        let voWords = significantTokens(from: voiceover)
        let expectedYearInt = Int(String(year.prefix(4)))
        let isForeignShow = !originalTitle.isEmpty && originalTitle.range(of: "[A-Za-z]", options: .regularExpression) != nil

        var seenURLs = Set<String>()
        var scored: [ResolvedVideo] = []

        for item in candidates {
            if blockedIds.contains(item.id) { continue }
            guard seenURLs.insert(item.embedURL.absoluteString).inserted else { continue }

            let normTitle = normalize(item.title)

            if junkKeywords.contains(where: { normTitle.contains($0) }) { continue }
            if isSeries && containsEpisodeRange(in: normTitle) { continue }
            if isForeignShow && foreignRemakeMarkers.contains(where: { normTitle.contains($0) }) { continue }

            if item.durationSeconds > 0 {
                guard durationRange.contains(item.durationSeconds) else { continue }
            }

            let ruMatch = matchTitle(videoNormTitle: normTitle, expectedTitle: title)
            let origMatch = matchTitle(videoNormTitle: normTitle, expectedTitle: originalTitle)
            let titleScore = max(ruMatch.score, origMatch.score)
            guard ruMatch.matched || origMatch.matched else { continue }

            let mentionedYears = extractYears(from: normTitle)
            var yearBonus = 0
            if let expYear = expectedYearInt, !mentionedYears.isEmpty {
                if isSeries {
                    if mentionedYears.allSatisfy({ $0 < expYear - 1 }) { continue }
                    if season == 1 && mentionedYears.allSatisfy({ $0 > expYear + 2 }) { continue }
                    if mentionedYears.contains(where: { abs($0 - expYear) <= 1 }) { yearBonus = 25 }
                } else {
                    if !mentionedYears.contains(where: { abs($0 - expYear) <= 1 }) { continue }
                    yearBonus = 30
                }
            }

            let parsed = extractSeasonAndEpisode(from: normTitle)
            var score = titleScore + yearBonus

            if isSeries {
                guard parsed.episodes == [episode] else { continue }
                score += 100

                if !parsed.seasons.isEmpty {
                    guard parsed.seasons == [season] else { continue }
                    score += 60
                } else {
                    guard season == 1 else { continue }
                    score += 15
                }
            } else {
                if !parsed.episodes.isEmpty || !parsed.seasons.isEmpty { continue }
            }

            if !voWords.isEmpty && voWords.contains(where: { normTitle.contains($0) }) {
                score += 25
            }

            if item.sourceName == "VK Видео" && isSeries {
                score += 15
            }

            scored.append(
                ResolvedVideo(
                    id: item.id,
                    sourceName: item.sourceName,
                    title: item.title,
                    durationSeconds: item.durationSeconds,
                    embedURL: item.embedURL,
                    directStreamURL: nil,
                    score: score
                )
            )
        }

        return scored.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.durationSeconds > rhs.durationSeconds
        }
    }

    private static func normalize(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    private static func tokenize(_ normalized: String) -> [String] {
        normalized
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    private static func significantTokens(from text: String) -> [String] {
        let all = tokenize(normalize(text))
        let filtered = all.filter { $0.count >= 2 && !stopWords.contains($0) }
        return filtered.isEmpty ? all : filtered
    }

    private static func matchTitle(videoNormTitle: String, expectedTitle: String) -> (matched: Bool, score: Int) {
        let expectedNorm = normalize(expectedTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expectedNorm.isEmpty else { return (false, 0) }

        let videoTokens = tokenize(videoNormTitle)
        let expectedTokens = significantTokens(from: expectedNorm)
        guard !expectedTokens.isEmpty else { return (false, 0) }

        let videoJoined = " " + videoTokens.joined(separator: " ") + " "
        let expectedJoined = " " + tokenize(expectedNorm).joined(separator: " ") + " "
        if videoJoined.contains(expectedJoined) {
            return (true, 80 + expectedTokens.count * 10)
        }

        var matchedCount = 0
        for expectedWord in expectedTokens {
            let wordMatched = videoTokens.contains { token in
                if token == expectedWord { return true }
                if expectedWord.count >= 5 && token.count >= 5 {
                    let stemLen = max(4, expectedWord.count - 2)
                    let stem = String(expectedWord.prefix(stemLen))
                    if token.hasPrefix(stem) && abs(token.count - expectedWord.count) <= 2 {
                        return true
                    }
                }
                return false
            }
            if wordMatched { matchedCount += 1 }
        }

        let requiredCount = expectedTokens.count <= 3
            ? expectedTokens.count
            : Int(ceil(Double(expectedTokens.count) * 0.8))

        guard matchedCount >= requiredCount else { return (false, 0) }
        return (true, 40 + matchedCount * 15)
    }

    private static func extractYears(from text: String) -> [Int] {
        guard let yearRegex else { return [] }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        return yearRegex.matches(in: text, range: fullRange).compactMap { match in
            guard let r = Range(match.range(at: 1), in: text) else { return nil }
            return Int(text[r])
        }
    }

    private static func extractSeasonAndEpisode(from text: String) -> (seasons: Set<Int>, episodes: Set<Int>) {
        var seasons = Set<Int>()
        var episodes = Set<Int>()
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)

        func parseInt(_ match: NSTextCheckingResult, group: Int) -> Int? {
            guard group < match.numberOfRanges,
                  let r = Range(match.range(at: group), in: text) else { return nil }
            return Int(text[r])
        }

        for regex in [sxeRegex, xFormatRegex].compactMap({ $0 }) {
            for match in regex.matches(in: text, range: fullRange) {
                if let s = parseInt(match, group: 1), s > 0, s <= 50 { seasons.insert(s) }
                if let e = parseInt(match, group: 2), e > 0, e < 1900 { episodes.insert(e) }
            }
        }
        for regex in [seasonBeforeRegex, seasonAfterRegex].compactMap({ $0 }) {
            for match in regex.matches(in: text, range: fullRange) {
                if let s = parseInt(match, group: 1), s > 0, s <= 50 { seasons.insert(s) }
            }
        }
        for regex in [episodeBeforeRegex, episodeAfterRegex].compactMap({ $0 }) {
            for match in regex.matches(in: text, range: fullRange) {
                if let e = parseInt(match, group: 1), e > 0, e < 1900 { episodes.insert(e) }
            }
        }

        return (seasons, episodes)
    }

    private static func containsEpisodeRange(in text: String) -> Bool {
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        for regex in [episodeRangeRegex, episodeRangeAfterRegex].compactMap({ $0 }) {
            for match in regex.matches(in: text, range: fullRange) {
                if let r1 = Range(match.range(at: 1), in: text),
                   let r2 = Range(match.range(at: 2), in: text),
                   let a = Int(text[r1]), let b = Int(text[r2]),
                   a < b && b < 1900 {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - RuTube API

    private struct RuTubeResponse: Decodable { let results: [RuTubeItem]? }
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
                    directStreamURL: nil,
                    score: 0
                )
            }
        } catch {
            return []
        }
    }

    /// Получает прямую ссылку .m3u8 через RuTube play/options и проверяет, что поток реально отдаёт #EXTM3U
    private static func fetchVerifiedRuTubeHLS(videoId: String) async -> URL? {
        guard let url = URL(string: "https://rutube.ru/api/play/options/\(videoId)/?format=json&no_404=true") else {
            return nil
        }

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://rutube.ru/", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 6

        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let balancer = root["video_balancer"] as? [String: Any],
              let m3u8Str = balancer["m3u8"] as? String,
              let m3u8URL = URL(string: m3u8Str) else {
            return nil
        }

        // Проверяем, что AVPlayer сможет прочитать манифест без 403/чёрного экрана
        var checkReq = URLRequest(url: m3u8URL)
        checkReq.timeoutInterval = 5
        guard let (m3u8Data, response) = try? await URLSession.shared.data(for: checkReq),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let text = String(data: m3u8Data, encoding: .utf8),
              text.contains("#EXTM3U") else {
            return nil
        }

        return m3u8URL
    }

    // MARK: - VK Video API + Публичный веб-поиск без токена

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

    private static func searchVKAPI(query: String, minDuration: Int, token: String) async -> [ResolvedVideo] {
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
                    directStreamURL: nil,
                    score: 0
                )
            }
        } catch {
            return []
        }
    }

    private static func searchVKPublicWeb(query: String) async -> [ResolvedVideo] {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://vkvideo.ru/?q=\(encoded)") else {
            return []
        }

        do {
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1", forHTTPHeaderField: "User-Agent")
            req.setValue("ru-RU,ru;q=0.9", forHTTPHeaderField: "Accept-Language")
            req.timeoutInterval = 10

            let (data, _) = try await URLSession.shared.data(for: req)
            let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1251) ?? ""
            guard !html.isEmpty else { return [] }

            let pattern = #"href="[^"]*?/video(-?\d+)_(\d+)[^"]*"[^>]*>([^<]{4,140})<"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return []
            }

            let range = NSRange(html.startIndex..<html.endIndex, in: html)
            var found: [ResolvedVideo] = []
            var seen = Set<String>()

            for match in regex.matches(in: html, range: range).prefix(15) {
                guard let r1 = Range(match.range(at: 1), in: html),
                      let r2 = Range(match.range(at: 2), in: html),
                      let r3 = Range(match.range(at: 3), in: html) else { continue }

                let oid = String(html[r1])
                let vid = String(html[r2])
                let rawTitle = String(html[r3]).trimmingCharacters(in: .whitespacesAndNewlines)
                let key = "\(oid)_\(vid)"

                guard !rawTitle.isEmpty, seen.insert(key).inserted,
                      let embedURL = URL(string: "https://vk.com/video_ext.php?oid=\(oid)&id=\(vid)&hd=2&autoplay=1") else {
                    continue
                }

                found.append(
                    ResolvedVideo(
                        id: "vk_\(key)",
                        sourceName: "VK Видео",
                        title: rawTitle,
                        durationSeconds: 0,
                        embedURL: embedURL,
                        directStreamURL: nil,
                        score: 0
                    )
                )
            }
            return found
        } catch {
            return []
        }
    }
}