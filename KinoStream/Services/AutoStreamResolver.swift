import Foundation

struct StreamQualityOption: Identifiable, Hashable, Sendable {
    var id: String { label }
    let label: String
    let height: Int
    let url: URL
}

struct ResolvedVideo: Identifiable, Hashable, Sendable {
    let id: String
    let sourceName: String
    let title: String
    let durationSeconds: Int
    let embedURL: URL
    let directStreamURL: URL?
    var streamHeaders: [String: String]? = nil
    var qualityOptions: [StreamQualityOption] = []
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
        "видеоигра", "видеоигры", "симулятор", "школьник", "школьники", "по мотивам игры",
        "озвучка манги", "манга", "manga", "комикс", "аудиокнига", "фанфик", "пародия",
        "все серии", "весь сезон", "полностью сезон", "подряд", "марафон", "сборник",
        "badcomedian", "деконструкция", "стоит ли смотреть", "анализ фильма",
        "киноклуб", "кинореверсы", "обсуждение", "обсуждаем", "видеоэссе", "киногрехи", "ляпы",
        "rytp", "пуп", "новогодний беспредел"
    ]

    private static let foreignRemakeMarkers: [String] = [
        "русская версия", "российская версия", "нтв", "стс", "тнт", "ремейк", "адаптация"
    ]

    /// Признаки игровых/рекламных/обзорных роликов в канале и описании RuTube.
    private static let junkMetadataKeywords: [String] = [
        "pandaplay", "twitch", "sites.google.com", "roblox", "роблокс",
        "minecraft", "майнкрафт", "gta", "гта", "геймплей", "gameplay",
        "прохождение", "летсплей", "letsplay", "стрим", "stream",
        "реакция", "реакции", "реакц", "разбор", "разбираем", "обзор",
        "обсуждаем", "обсуждение", "подкаст", "podcast", "видеоэссе", "эссе",
        "кинообзор", "киноразбор", "деконструкц", "анализ фильма", "кинокритик",
        "трейлер", "тизер", "анонс", "нарезка", "лучшие моменты", "пародия",
        "донат", "donate", "boosty", "бусти", "промокод", "сбер", "тинькофф",
        "накрутка", "симулятор", "видеоигр", "стример", "смотрим фильм",
        "в реальной жизни", "стоит ли", "объяснение", "пасхалк", "концовк",
        "грехи", "киноляп", "подписк", "купить билет", "прошиваем гаджет"
    ]

    private static let junkMetadataCategories: [String] = [
        "видеоигр", "игры", "игровые", "киберспорт", "авто", "красота",
        "еда", "кулинария", "ремонт", "строительство", "недвижимость",
        "финансы", "крипт", "политик", "новости", "обучение", "техника", "гаджет"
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
        pattern: #"(?<!\d)0*(\d{1,4})\s*[-–—]?\s*(?:сери(?:я|и|ю|й)|сер\.?|эпизод(?:а|е|ов)?|эп\.?|episode|ep\.?)(?![a-zа-яё0-9])"#,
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

    // Проверенные чистые RuTube HLS для фильмов, у которых в Collaps вшита заглушка Lift (liftapp.ink)
    private static let cleanRuTubeOverrides: [Int: [(id: String, duration: Int)]] = [
        485775: [
            ("214ef1e8c6c83c6e1c46c5a861b2dd22", 5788),
            ("baca408537cdc197f8b71aa6c2684469", 5591)
        ], // В поисках Санта Лапуса (2010) — 720p 5.2 Mbps без Lift-заглушки
        694391: [
            ("cd511c58eb2daebdcfa6fb12760dce19", 5173)
        ], // Санта Лапус 2: Санта лапушки (2012) — 720p 5.3 Mbps без Lift-заглушки
        432619: [
            ("7bdb92b6f83ac017809f3caeb1a01733", 5312)
        ] // Санта-щенки / Рождественская пятёрка (2009) — 1080p Full HD
    ]

    private static func resolveCleanRuTubeOverride(
        kpId: Int,
        title: String,
        blockedIds: Set<String>
    ) async -> [ResolvedVideo] {
        guard let entries = cleanRuTubeOverrides[kpId] else { return [] }
        var found: [ResolvedVideo] = []
        for (idx, entry) in entries.enumerated() {
            let rid = "rt_clean_\(kpId)_\(entry.id)"
            if blockedIds.contains(rid) { continue }
            guard let embedURL = URL(string: "https://rutube.ru/play/embed/\(entry.id)") else { continue }
            if case .playableHLS(let hlsURL, let w, let h) = await verifyAndEnrichRuTube(videoId: entry.id) {
                let qLabel: String
                if h >= 1000 || w >= 1800 {
                    qLabel = "1080p"
                } else if h >= 700 || w >= 1200 {
                    qLabel = "720p"
                } else {
                    qLabel = "HLS"
                }
                found.append(
                    ResolvedVideo(
                        id: rid,
                        sourceName: "RuTube (HLS \(qLabel))",
                        title: title,
                        durationSeconds: entry.duration,
                        embedURL: embedURL,
                        directStreamURL: hlsURL,
                        streamHeaders: [
                            "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15",
                            "Referer": "https://rutube.ru/"
                        ],
                        score: 520 - idx
                    )
                )
            }
        }
        return found
    }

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
        normalizedKey: String = "",
        kinopoiskId: Int? = nil
    ) async -> [ResolvedVideo] {

        // 0. Пользовательский шаблон из Настроек (если явно заменён пользователем)
        let hasCustomUserTemplate = hasUserOverriddenTemplate(title: title, originalTitle: originalTitle)
        if hasCustomUserTemplate,
           let customSiteVideo = await resolveTitleSiteOverride(
               title: title,
               originalTitle: originalTitle,
               season: season,
               episode: episode
           ), !blockedIds.contains(customSiteVideo.id) {
            return [customSiteVideo]
        }

        // 0.5. Проверенные чистые RuTube HLS для фильмов с битой заглушкой в Collaps (например, Санта Лапус 1/2)
        if let kpId = kinopoiskId, !isSeries, preferredSource == .auto {
            let cleanOverride = await resolveCleanRuTubeOverride(kpId: kpId, title: title, blockedIds: blockedIds)
            if !cleanOverride.isEmpty {
                return cleanOverride
            }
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

            if specialAnimeVideos.isEmpty {
                let yaniVideos = await AnimeSourcesResolver.resolveYaniKodik(
                    title: title,
                    originalTitle: originalTitle,
                    season: season,
                    episode: episode,
                    preferredVoiceover: voiceover
                )
                specialAnimeVideos.append(contentsOf: yaniVideos.filter { !blockedIds.contains($0.id) })
            }

            if !specialAnimeVideos.isEmpty && (wantsAniLibria || !kodikFound.isEmpty || specialAnimeVideos.contains(where: { $0.id.hasPrefix("yani_") })) {
                return Array(specialAnimeVideos.prefix(8))
            }
        }

        // 1.5. Прямой Kinopoisk-источник: запускаем ПАРАЛЛЕЛЬНО:
        //  - Kinobox (Veoveo/Turbo 1080p, если доступен),
        //  - RuTube Full HD (строгий поиск 1080p HLS без DRM/рекламы),
        //  - зеркала Collaps (nextembed / ortified / datavex / kinogram, 720p — гарантированный резерв).
        if let kpId = kinopoiskId, preferredSource == .auto {
            let epLabel = isSeries ? " — С\(season) Э\(episode)" : ""
            let dxId = "dx_\(kpId)_\(season)_\(episode)"
            let rtDurationRange = isSeries ? 1100...5400 : 3600...16000
            let cleanVoice = voiceover.replacingOccurrences(of: "(Нативный HLS)", with: "").trimmingCharacters(in: .whitespacesAndNewlines)

            async let kbTask = KinoboxResolver.resolveAll(
                kpId: kpId,
                isSeries: isSeries,
                season: season,
                episode: episode,
                originalTitle: originalTitle
            )
            async let colTask = resolveCollapsIfAllowed(
                blocked: blockedIds.contains(dxId),
                kpId: kpId,
                isSeries: isSeries,
                season: season,
                episode: episode
            )
            async let rtTask = resolveRuTubeFullHDWithTimeout(
                title: title,
                originalTitle: originalTitle,
                year: year,
                isSeries: isSeries,
                season: season,
                episode: episode,
                voiceover: cleanVoice,
                durationRange: rtDurationRange,
                blockedIds: blockedIds
            )

            let kbList = await kbTask
            let colResult = await colTask
            let rtFullHD = await rtTask

            let mappedKB = kbList.enumerated().compactMap { idx, kb -> ResolvedVideo? in
                let kbId = idx == 0 ? "kb_\(kpId)_\(season)_\(episode)" : "kb_\(kpId)_\(season)_\(episode)_\(idx)"
                if blockedIds.contains(kbId) { return nil }
                return ResolvedVideo(
                    id: kbId,
                    sourceName: kb.sourceName,
                    title: "\(title)\(epLabel)",
                    durationSeconds: isSeries ? 2700 : 6600,
                    embedURL: kb.pageUrl,
                    directStreamURL: kb.link.url,
                    streamHeaders: kb.link.headers,
                    qualityOptions: kb.qualities,
                    score: 460 - idx
                )
            }
            let dxVideo: ResolvedVideo? = colResult.map { res in
                ResolvedVideo(
                    id: dxId,
                    sourceName: "Collaps (HLS 720p)",
                    title: "\(title)\(epLabel)",
                    durationSeconds: isSeries ? 2700 : 6600,
                    embedURL: res.embedURL,
                    directStreamURL: res.link.url,
                    streamHeaders: res.link.headers,
                    score: 455
                )
            }

            let kbBestHeight = kbList.map { $0.maxHeight }.max() ?? 0
            let kbHasQualityChoice = kbList.contains { $0.qualities.count > 1 }
            var assembled: [ResolvedVideo] = []
            if !mappedKB.isEmpty && kbBestHeight >= 1000 {
                assembled.append(contentsOf: mappedKB)
                if let rt = rtFullHD { assembled.append(rt) }
                if let dx = dxVideo { assembled.append(dx) }
            } else if let rt = rtFullHD {
                assembled.append(rt)
                if let dx = dxVideo { assembled.append(dx) }
                assembled.append(contentsOf: mappedKB)
            } else if !mappedKB.isEmpty && (kbBestHeight >= 720 || kbHasQualityChoice) {
                assembled.append(contentsOf: mappedKB)
                if let dx = dxVideo { assembled.append(dx) }
            } else if let dx = dxVideo {
                assembled.append(dx)
                assembled.append(contentsOf: mappedKB)
            } else {
                assembled.append(contentsOf: mappedKB)
            }
            var seenIds = Set<String>()
            let unique = assembled.filter { seenIds.insert($0.id).inserted }
            if !unique.isEmpty {
                return Array(unique.prefix(8))
            }
        }

        // 1.7. Встроенный оверрайд для сериалов, если Kinobox/Collaps не сработали
        if !hasCustomUserTemplate,
           let customSiteVideo = await resolveTitleSiteOverride(
               title: title,
               originalTitle: originalTitle,
               season: season,
               episode: episode
           ), !blockedIds.contains(customSiteVideo.id) {
            return [customSiteVideo]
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

        var strictResults = filterAndRankStrict(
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

        // Для коротких советских/анимационных мультфильмов (например, 8–20 минут на RuTube),
        // которых нет в Collaps, делаем запасной поиск с расширенным диапазоном длительности.
        if strictResults.isEmpty && !isSeries {
            let relaxedRange = 300...16000
            var relaxedCandidates = allCandidates
            await withTaskGroup(of: [ResolvedVideo].self) { group in
                for query in queries.prefix(2) {
                    group.addTask {
                        await searchPlatforms(
                            query: query,
                            minDuration: relaxedRange.lowerBound,
                            preferredSource: preferredSource
                        )
                    }
                }
                for await batch in group {
                    relaxedCandidates.append(contentsOf: batch)
                }
            }
            strictResults = filterAndRankStrict(
                candidates: relaxedCandidates,
                title: title,
                originalTitle: originalTitle,
                year: year,
                isSeries: isSeries,
                season: season,
                episode: episode,
                voiceover: cleanVoiceover,
                durationRange: relaxedRange,
                blockedIds: blockedIds
            )
        }

        // Проверяем топ-8 кандидатов на воспроизводимость и достаём прямой HLS (.m3u8), отсекая платные подписки PREMIER/DRM
        let topStrict = Array(strictResults.prefix(8))
        let restStrict = Array(strictResults.dropFirst(8))
        var enrichedStrict: [ResolvedVideo] = []
        await withTaskGroup(of: ResolvedVideo?.self) { group in
            for video in topStrict {
                group.addTask {
                    if video.id.hasPrefix("rt_") {
                        let rtId = String(video.id.dropFirst(3))
                        switch await verifyAndEnrichRuTube(videoId: rtId) {
                        case .playableHLS(let hls, let maxW, let maxH):
                            let isFullHD = maxH >= 1000 || maxW >= 1800
                            let isHD = isFullHD || maxH >= 700 || maxW >= 1200
                            let label = isFullHD ? "RuTube (HLS 1080p)" : (isHD ? "RuTube (HLS 720p)" : "RuTube (Нативный HLS)")
                            let bonus = isFullHD ? 40 : (isHD ? 25 : 15)
                            return ResolvedVideo(
                                id: video.id,
                                sourceName: label,
                                title: video.title,
                                durationSeconds: video.durationSeconds,
                                embedURL: video.embedURL,
                                directStreamURL: hls,
                                streamHeaders: StreamLinkResolver.defaultHeaders(for: hls),
                                score: video.score + bonus
                            )
                        case .embedOnly:
                            return video
                        case .unavailable:
                            return nil
                        }
                    }
                    return video
                }
            }
            for await item in group {
                if let item { enrichedStrict.append(item) }
            }
        }

        var combined = specialAnimeVideos + enrichedStrict + restStrict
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

    private static func resolveCollapsIfAllowed(
        blocked: Bool,
        kpId: Int,
        isSeries: Bool,
        season: Int,
        episode: Int
    ) async -> (link: ResolvedStreamLink, embedURL: URL)? {
        if blocked { return nil }
        return await StreamLinkResolver.resolveCollaps(
            kpId: kpId,
            isSeries: isSeries,
            season: season,
            episode: episode
        )
    }

    private static func hasUserOverriddenTemplate(title: String, originalTitle: String) -> Bool {
        let combined = normalize("\(title) \(originalTitle)")
        for rule in SourcesConfig.titleSiteOverrides {
            guard rule.keywords.contains(where: { combined.contains(normalize($0)) }) else { continue }
            guard !rule.excludedKeywords.contains(where: { combined.contains(normalize($0)) }) else { continue }
            let eff = effectiveTemplate(for: rule)
            let def = rule.urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            return !eff.isEmpty && eff != def
        }
        return false
    }

    private static func resolveTitleSiteOverride(
        title: String,
        originalTitle: String,
        season: Int,
        episode: Int
    ) async -> ResolvedVideo? {
        let combinedTitle = normalize("\(title) \(originalTitle)")

        for rule in SourcesConfig.titleSiteOverrides {
            guard rule.keywords.contains(where: { combinedTitle.contains(normalize($0)) }) else { continue }
            guard !rule.excludedKeywords.contains(where: { combinedTitle.contains(normalize($0)) }) else { continue }

            let template = effectiveTemplate(for: rule)
            guard !template.isEmpty else { continue }

            // 2. Главный оверрайд для сериалов, когда Kinobox/Collaps недоступны,
            //    и пользователь задал свой шаблон или это не datavex-шаблон.
            return await buildOverrideVideo(
                siteName: rule.siteName,
                template: template,
                title: title,
                season: season,
                episode: episode
            )
        }

        return nil
    }

    /// Пользовательский шаблон из Настроек имеет приоритет, иначе используется встроенный.
    private static func effectiveTemplate(for rule: TitleSiteOverride) -> String {
        let keywords = rule.keywords.map(normalize)
        let userTemplate: String

        if keywords.contains(where: { $0.contains("бесстыж") || $0.contains("shameless") }) {
            userTemplate = PlayerSettings.shared.shamelessSiteTemplate
        } else if keywords.contains(where: { $0.contains("декстер") || $0.contains("dexter") }) {
            userTemplate = PlayerSettings.shared.dexterSiteTemplate
        } else {
            userTemplate = ""
        }

        let cleanedUser = userTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanedUser.isEmpty { return cleanedUser }
        return rule.urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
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
        let isDirect = lower.contains(".m3u8") || lower.contains(".mp4")

        if !isDirect {
            if let resolved = await StreamLinkResolver.resolve(url: targetURL, season: season, episode: episode) {
                return ResolvedVideo(
                    id: "override_\(siteName)_\(season)_\(episode)",
                    sourceName: siteName,
                    title: "\(title) — С\(season) Э\(episode)",
                    durationSeconds: 3200,
                    embedURL: targetURL,
                    directStreamURL: resolved.url,
                    streamHeaders: resolved.headers,
                    score: 500
                )
            }
            // Если datavex-оверрайд недоступен — идём дальше (Kinobox / другие источники)
            return nil
        }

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
                    if mentionedYears.contains(expYear) {
                        yearBonus = 30
                    } else if mentionedYears.contains(where: { abs($0 - expYear) == 1 }) {
                        // Соседний год тоже допустим (премьера/производство), но точный год важнее:
                        // так «Остров (2006)» не перебивается американским «Остров (2005)».
                        yearBonus = 15
                    } else {
                        continue
                    }
                }
            }

            let parsed = extractSeasonAndEpisode(from: normTitle)
            var score = titleScore + yearBonus + item.score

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
                if item.durationSeconds > 0 && item.durationSeconds <= 4560 &&
                    !normTitle.contains("фильм") && !normTitle.contains("hd") {
                    score -= 30
                }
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

        if expectedNorm == "1+1" {
            let matched = videoNormTitle.contains("1+1")
                || videoNormTitle.contains("1 + 1")
                || videoNormTitle.contains("один плюс один")
                || videoNormTitle.contains("неприкасаемые")
            return matched ? (true, 100) : (false, 0)
        }

        let videoTokens = tokenize(videoNormTitle)
        let expectedTokens = significantTokens(from: expectedNorm)
        guard !expectedTokens.isEmpty else { return (false, 0) }

        // Чем больше в названии ролика посторонних слов (другое кино, обзоры, описания),
        // тем ниже он в выдаче: «Война (фильм, 2002)» должна быть выше «Война Харта (фильм, 2002)».
        let expectedAllTokens = Set(tokenize(expectedNorm))
        let extraWordCount = videoTokens.filter { token in
            if stopWords.contains(token) { return false }
            if token.count == 4, let year = Int(token), (1900...2099).contains(year) { return false }
            if expectedAllTokens.contains(token) { return false }
            if expectedTokens.contains(where: { expectedWord in
                if expectedWord.count >= 5 && token.count >= 5 {
                    let stemLen = max(4, expectedWord.count - 2)
                    let stem = String(expectedWord.prefix(stemLen))
                    return token.hasPrefix(stem) && abs(token.count - expectedWord.count) <= 2
                }
                return false
            }) { return false }
            return true
        }.count
        let extraPenalty = min(36, extraWordCount * 6)

        let videoJoined = " " + videoTokens.joined(separator: " ") + " "
        let expectedJoined = " " + tokenize(expectedNorm).joined(separator: " ") + " "
        if videoJoined.contains(expectedJoined) {
            return (true, max(25, 80 + expectedTokens.count * 10 - extraPenalty))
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
        return (true, max(25, 40 + matchedCount * 15 - extraPenalty))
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
        let description: String?
        let author: RuTubeNamed?
        let category: RuTubeNamed?

        struct RuTubeNamed: Decodable {
            let name: String?
        }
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
                // Отсеиваем игровые/рекламные/обзорные ролики по каналу, категории и описанию.
                // Одного названия недостаточно: «Слово пацана 1 серия» может оказаться
                // геймплеем школьников или промо-роликом канала.
                let authorName = item.author?.name ?? ""
                let categoryName = item.category?.name ?? ""
                let description = item.description ?? ""
                let normalizedCategory = normalize(categoryName)
                if junkMetadataCategories.contains(where: { normalizedCategory.contains($0) }) {
                    return nil
                }
                let metadata = normalize("\(authorName) \(categoryName) \(description)")
                if junkMetadataKeywords.contains(where: { metadata.contains($0) }) {
                    return nil
                }
                let normalizedTitle = normalize(item.title)
                if junkKeywords.contains(where: { normalizedTitle.contains($0) }) {
                    return nil
                }

                let rawEmbed = item.embed_url ?? "https://rutube.ru/play/embed/\(item.id)"
                guard let embedURL = URL(string: rawEmbed) else { return nil }
                let categoryBonus: Int
                if normalizedCategory.contains("фильм") || normalizedCategory.contains("сериал") {
                    categoryBonus = 20
                } else if normalizedCategory.contains("разн") {
                    categoryBonus = -10
                } else {
                    categoryBonus = 0
                }
                return ResolvedVideo(
                    id: "rt_\(item.id)",
                    sourceName: "RuTube",
                    title: item.title,
                    durationSeconds: item.duration ?? 0,
                    embedURL: embedURL,
                    directStreamURL: nil,
                    score: categoryBonus
                )
            }
        } catch {
            return []
        }
    }

    private enum RuTubeVerifyResult {
        case playableHLS(URL, maxWidth: Int, maxHeight: Int)
        case embedOnly
        case unavailable
    }

    private static let hlsResolutionRegex = try? NSRegularExpression(
        pattern: #"RESOLUTION=(\d+)x(\d+)"#,
        options: [.caseInsensitive]
    )

    private static func parseHlsMaxResolution(from playlist: String) -> (width: Int, height: Int) {
        guard let regex = hlsResolutionRegex else { return (0, 0) }
        let ns = playlist as NSString
        var maxW = 0
        var maxH = 0
        for m in regex.matches(in: playlist, range: NSRange(location: 0, length: ns.length)) {
            let w = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let h = Int(ns.substring(with: m.range(at: 2))) ?? 0
            if h > maxH || (h == maxH && w > maxW) {
                maxW = w
                maxH = h
            }
        }
        return (maxW, maxH)
    }

    private static func resolveRuTubeFullHDWithTimeout(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        voiceover: String,
        durationRange: ClosedRange<Int>,
        blockedIds: Set<String>
    ) async -> ResolvedVideo? {
        await withTaskGroup(of: ResolvedVideo?.self) { group in
            group.addTask {
                await resolveRuTubeFullHD(
                    title: title,
                    originalTitle: originalTitle,
                    year: year,
                    isSeries: isSeries,
                    season: season,
                    episode: episode,
                    voiceover: voiceover,
                    durationRange: durationRange,
                    blockedIds: blockedIds
                )
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func resolveRuTubeFullHD(
        title: String,
        originalTitle: String,
        year: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        voiceover: String,
        durationRange: ClosedRange<Int>,
        blockedIds: Set<String>
    ) async -> ResolvedVideo? {
        let cleanYear = String(year.filter { $0.isNumber }.prefix(4))
        var queries: [String] = []
        if isSeries {
            queries = [
                "\(title) \(season) сезон \(episode) серия",
                String(format: "%@ S%02dE%02d", title, season, episode)
            ]
        } else {
            if cleanYear.count == 4 { queries.append("\(title) \(cleanYear) фильм") }
            queries.append("\(title) фильм")
            queries.append(title)
        }

        var candidates: [ResolvedVideo] = []
        await withTaskGroup(of: [ResolvedVideo].self) { group in
            for q in queries {
                group.addTask { await searchRuTube(query: q) }
            }
            for await batch in group {
                candidates.append(contentsOf: batch)
            }
        }
        guard !candidates.isEmpty else { return nil }

        var strict = filterAndRankStrict(
            candidates: candidates,
            title: title,
            originalTitle: originalTitle,
            year: year,
            isSeries: isSeries,
            season: season,
            episode: episode,
            voiceover: voiceover,
            durationRange: durationRange,
            blockedIds: blockedIds
        ).filter { $0.id.hasPrefix("rt_") }.prefix(5)

        // Короткометражные советские мультфильмы (4–60 мин)
        if strict.isEmpty && !isSeries && durationRange.lowerBound >= 3600 {
            strict = filterAndRankStrict(
                candidates: candidates,
                title: title,
                originalTitle: originalTitle,
                year: year,
                isSeries: false,
                season: season,
                episode: episode,
                voiceover: voiceover,
                durationRange: 240...3599,
                blockedIds: blockedIds
            ).filter { $0.id.hasPrefix("rt_") }.prefix(5)
        }

        // Принимаем любой чистый RuTube HLS (1080p > 720p > SD), чтобы не попадать на заглушку Lift в Collaps
        var best: ResolvedVideo? = nil
        for cand in strict {
            let rtId = String(cand.id.dropFirst(3))
            if case .playableHLS(let hls, let maxW, let maxH) = await verifyAndEnrichRuTube(videoId: rtId) {
                let qLabel: String
                let qScore: Int
                if maxH >= 1000 || maxW >= 1800 {
                    qLabel = "1080p"; qScore = 468
                } else if maxH >= 700 || maxW >= 1200 {
                    qLabel = "720p"; qScore = 462
                } else {
                    qLabel = "HLS"; qScore = 457
                }
                let vid = ResolvedVideo(
                    id: cand.id,
                    sourceName: "RuTube (HLS \(qLabel))",
                    title: cand.title,
                    durationSeconds: cand.durationSeconds,
                    embedURL: cand.embedURL,
                    directStreamURL: hls,
                    streamHeaders: StreamLinkResolver.defaultHeaders(for: hls),
                    score: qScore
                )
                if qScore == 468 { return vid }
                if best == nil || vid.score > best!.score { best = vid }
            }
        }
        return best
    }

    /// Проверяет доступность ролика (отсекает платные подписки PREMIER/DRM) и достаёт прямой .m3u8
    private static func verifyAndEnrichRuTube(videoId: String) async -> RuTubeVerifyResult {
        guard let url = URL(string: "https://rutube.ru/api/play/options/\(videoId)/?format=json&no_404=true") else {
            return .embedOnly
        }

        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        req.setValue("https://rutube.ru/", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 6

        guard let (data, response) = try? await URLSession.shared.data(for: req) else {
            return .embedOnly
        }
        if let http = response as? HTTPURLResponse,
           http.statusCode == 244 || http.statusCode == 403 || http.statusCode == 404 || http.statusCode == 451 {
            return .unavailable
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .embedOnly
        }

        if let acl = root["acl_access"] as? [String: Any],
           let allowed = acl["allowed"] as? Bool,
           !allowed {
            return .unavailable
        }
        if root["drm_info"] != nil && !(root["drm_info"] is NSNull) {
            return .unavailable
        }
        if let detail = root["detail"] as? [String: Any] {
            let dType = (detail["type"] as? String ?? "").lowercased()
            let dName = (detail["name"] as? String ?? "").lowercased()
            if dType.contains("subscription") || dName.contains("подписк") || dName.contains("premier") {
                return .unavailable
            }
        }

        guard let balancer = root["video_balancer"] as? [String: Any],
              let m3u8Str = (balancer["m3u8"] as? String) ?? (balancer["hls"] as? String),
              let m3u8URL = URL(string: m3u8Str) else {
            return .embedOnly
        }

        var checkReq = URLRequest(url: m3u8URL)
        checkReq.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
        checkReq.setValue("https://rutube.ru/", forHTTPHeaderField: "Referer")
        checkReq.timeoutInterval = 5
        guard let (m3u8Data, checkResp) = try? await URLSession.shared.data(for: checkReq),
              let http = checkResp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let text = String(data: m3u8Data, encoding: .utf8),
              text.contains("#EXTM3U") else {
            return .embedOnly
        }

        let res = parseHlsMaxResolution(from: text)
        return .playableHLS(m3u8URL, maxWidth: res.width, maxHeight: res.height)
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