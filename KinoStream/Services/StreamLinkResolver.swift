import Foundation

/// Прямая ссылка на видеопоток вместе с заголовками, которые нужны для её открытия.
struct ResolvedStreamLink: Hashable, Sendable {
    let url: URL
    let headers: [String: String]
}

/// Превращает ссылку на страницу/плеер (VK, RuTube, сторонний сайт) в прямой HLS/MP4 поток,
/// чтобы видео открывалось во встроенном плеере приложения, а не на сайте-источнике.
enum StreamLinkResolver {
    private static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static func resolve(url: URL, season: Int = 1, episode: Int = 1) async -> ResolvedStreamLink? {
        if isLikelyDirectStream(url) {
            let headers = defaultHeaders(for: url)
            return ResolvedStreamLink(url: url, headers: headers)
        }

        if let rutubeID = extractRuTubeID(from: url) {
            if let resolved = await resolveRuTube(videoID: rutubeID) {
                return resolved
            }
        }

        if let (oid, videoID) = extractVKVideo(from: url) {
            if let resolved = await resolveVK(oid: oid, videoID: videoID) {
                return resolved
            }
        }

        if isDatavexEmbed(url) {
            if let resolved = await resolveDatavex(embedURL: url, season: season, episode: episode, referer: nil) {
                return resolved
            }
        }

        return await resolveGeneric(pageURL: url, depth: 0, visited: [], season: season, episode: episode)
    }

    // MARK: - RuTube

    private static func resolveRuTube(videoID: String) async -> ResolvedStreamLink? {
        guard let apiURL = URL(string: "https://rutube.ru/api/play/options/\(videoID)/?format=json&no_404=true") else {
            return nil
        }

        var request = URLRequest(url: apiURL)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://rutube.ru/", forHTTPHeaderField: "Referer")
        request.timeoutInterval = 8

        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let balancer = root["video_balancer"] as? [String: Any] else {
            return nil
        }

        let headers = [
            "User-Agent": mobileUserAgent,
            "Referer": "https://rutube.ru/"
        ]

        let candidates = [balancer["m3u8"] as? String, balancer["hls"] as? String].compactMap { $0 }
        for raw in candidates {
            guard let streamURL = URL(string: raw) else { continue }
            if await verifyHLS(streamURL, headers: headers) {
                return ResolvedStreamLink(url: streamURL, headers: headers)
            }
        }
        return nil
    }

    private static func extractRuTubeID(from url: URL) -> String? {
        let host = (url.host ?? "").lowercased()
        guard host.contains("rutube.ru") || host.contains("rutube") else { return nil }
        let text = url.absoluteString
        let patterns = [
            #"/(?:video|play/embed|shorts|live)/([0-9a-fA-F]{32})"#,
            #"/(?:video|play/embed|shorts)/([0-9a-zA-Z_-]{16,})"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let r = Range(match.range(at: 1), in: text) {
                let id = String(text[r])
                if id.lowercased() != "play" && id.lowercased() != "embed" {
                    return id
                }
            }
        }
        return nil
    }

    // MARK: - VK Видео

    private static func extractVKVideo(from url: URL) -> (oid: String, videoID: String)? {
        let host = (url.host ?? "").lowercased()
        let isVKHost = host.contains("vk.com") || host.contains("vkvideo.ru") || host.contains("vk.ru")
        guard isVKHost else { return nil }

        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let items = components.queryItems,
           let oid = items.first(where: { $0.name == "oid" })?.value,
           let videoID = items.first(where: { $0.name == "id" })?.value,
           isNumericID(oid, allowMinus: true), isNumericID(videoID, allowMinus: false) {
            return (oid, videoID)
        }

        let text = url.absoluteString
        let pattern = #"video(-?\d+)_(\d+)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = regex.firstMatch(in: text, range: range),
               let r1 = Range(match.range(at: 1), in: text),
               let r2 = Range(match.range(at: 2), in: text) {
                return (String(text[r1]), String(text[r2]))
            }
        }
        return nil
    }

    private static func isNumericID(_ value: String, allowMinus: Bool) -> Bool {
        let digits = allowMinus && value.hasPrefix("-") ? String(value.dropFirst()) : value
        return !digits.isEmpty && digits.allSatisfy { $0.isNumber }
    }

    private static func resolveVK(oid: String, videoID: String) async -> ResolvedStreamLink? {
        let headers = [
            "User-Agent": mobileUserAgent,
            "Referer": "https://vk.com/"
        ]

        let token = PlayerSettings.shared.effectiveVKToken
        if !token.isEmpty,
           let apiURL = await resolveVKViaAPI(oid: oid, videoID: videoID, token: token) {
            return ResolvedStreamLink(url: apiURL, headers: headers)
        }

        let embedString = "https://vk.com/video_ext.php?oid=\(oid)&id=\(videoID)&hd=2&autoplay=1"
        guard let base = URL(string: embedString),
              let endpoint = URL(string: "https://vk.com/al_video.php?act=show") else { return nil }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        request.setValue("https://vk.com", forHTTPHeaderField: "Origin")
        request.setValue(embedString, forHTTPHeaderField: "Referer")
        request.timeoutInterval = 12
        request.httpBody = "act=show&al=1&video=\(oid)_\(videoID)&module=direct&is_rtsp=0".data(using: .utf8)

        guard let (data, _) = try? await URLSession.shared.data(for: request) else {
            return nil
        }
        let rawText = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1251)
            ?? ""

        let text = decodeEscapes(rawText)
        let candidates = extractStreamURLs(from: text, baseURL: base)

        for candidate in candidates where candidate.absoluteString.lowercased().contains("m3u8") {
            if await verifyHLS(candidate, headers: headers) {
                return ResolvedStreamLink(url: candidate, headers: headers)
            }
        }
        for candidate in candidates.prefix(4) {
            if await verifyStream(candidate, headers: headers) {
                return ResolvedStreamLink(url: candidate, headers: headers)
            }
        }
        return nil
    }

    private static func resolveVKViaAPI(oid: String, videoID: String, token: String) async -> URL? {
        var components = URLComponents(string: "https://api.vk.com/method/video.get")
        components?.queryItems = [
            URLQueryItem(name: "videos", value: "\(oid)_\(videoID)"),
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "v", value: "5.199")
        ]
        guard let url = components?.url else { return nil }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let items = response["items"] as? [[String: Any]],
              let first = items.first,
              let files = first["files"] as? [String: Any] else {
            return nil
        }

        let preferredKeys = ["hls", "mp4_1080", "mp4_720", "mp4_480", "mp4_360", "mp4_240", "external"]
        for key in preferredKeys {
            if let value = files[key] as? String,
               let streamURL = URL(string: value),
               let scheme = streamURL.scheme?.lowercased(),
               scheme == "http" || scheme == "https" {
                return streamURL
            }
        }
        return nil
    }

    // MARK: - Универсальный разбор страницы сайта

    private static func resolveGeneric(
        pageURL: URL,
        depth: Int,
        visited: Set<String>,
        referer: String? = nil,
        season: Int = 1,
        episode: Int = 1
    ) async -> ResolvedStreamLink? {
        guard depth <= 3, visited.count < 10, !visited.contains(pageURL.absoluteString) else { return nil }
        var visited = visited
        visited.insert(pageURL.absoluteString)

        var request = URLRequest(url: pageURL)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("ru-RU,ru;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        // Как во встроенном iframe браузера: Referer — это адрес родительской страницы.
        // Некоторые плееры (например, api.datavex.ws) по Referer решают, отдавать ли
        // источник конкретной серии или общий плейлист всех сезонов.
        let refererValue = referer ?? "\(pageURL.scheme ?? "https")://\(pageURL.host ?? "")/"
        request.setValue(refererValue, forHTTPHeaderField: "Referer")
        request.timeoutInterval = 12

        // Загружаем страницу целиком одним запросом: побайтовое чтение через
        // URLSession.AsyncBytes на больших HTML (100+ КБ) занимало десятки секунд,
        // из-за чего плеер очень долго висел на загрузке.
        let rawData: Data
        let response: URLResponse
        do {
            (rawData, response) = try await URLSession.shared.data(for: request)
        } catch {
            return nil
        }
        let http = response as? HTTPURLResponse
        let mime = (http?.value(forHTTPHeaderField: "Content-Type") ?? http?.mimeType ?? "").lowercased()

        if mime.contains("mpegurl") || mime.contains("video/") || mime.contains("octet-stream") {
            let headers = defaultHeaders(for: pageURL)
            return ResolvedStreamLink(url: pageURL, headers: headers)
        }

        let data = rawData.count > 2_500_000 ? Data(rawData.prefix(2_500_000)) : rawData
        let html = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1251)
            ?? ""
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)

        // Страница сама оказалась плейлистом (например, m3u8 с Content-Type text/plain)
        if trimmed.hasPrefix("#EXTM3U") {
            let headers = defaultHeaders(for: pageURL)
            return ResolvedStreamLink(url: pageURL, headers: headers)
        }

        // 1. Прямые ссылки в HTML/JS
        let candidates = extractStreamURLs(from: html, baseURL: pageURL)
        for candidate in candidates.prefix(6) {
            let headers = headersForStream(candidate, pageURL: pageURL)
            if await verifyStream(candidate, headers: headers) {
                return ResolvedStreamLink(url: candidate, headers: headers)
            }
        }

        // 2. iframe-плееры (включая вложенные)
        let iframes = extractIframeURLs(from: html, baseURL: pageURL)
        for iframe in iframes.prefix(5) {
            if isAdHost(iframe) { continue }
            if let rutubeID = extractRuTubeID(from: iframe) {
                if let resolved = await resolveRuTube(videoID: rutubeID) { return resolved }
                continue
            }
            if let (oid, videoID) = extractVKVideo(from: iframe) {
                if let resolved = await resolveVK(oid: oid, videoID: videoID) { return resolved }
                continue
            }
            if isDatavexEmbed(iframe) {
                if let resolved = await resolveDatavex(
                    embedURL: iframe,
                    season: season,
                    episode: episode,
                    referer: pageURL.absoluteString
                ) {
                    return resolved
                }
                continue
            }
            if let resolved = await resolveGeneric(
                pageURL: iframe,
                depth: depth + 1,
                visited: visited,
                referer: pageURL.absoluteString,
                season: season,
                episode: episode
            ) {
                return resolved
            }
        }

        return nil
    }

    // MARK: - Collaps / Datavex embed (с рабочими зеркалами)

    static let collapsBases: [String] = [
        "https://api.nextembed.ws/embed/kp/",
        "https://api.ortified.ws/embed/kp/",
        "https://api.datavex.ws/embed/kp/",
        "https://api.kinogram.best/embed/kp/"
    ]

    private enum CollapsFetchResult {
        case success(ResolvedStreamLink, URL)
        case notFound
        case rateLimited
        case transientError
    }

    private final class CollapsCooldown {
        private let lock = NSLock()
        private var until: Date = .distantPast

        func isActive() -> Bool {
            lock.lock(); defer { lock.unlock() }
            return Date() < until
        }
        func set(seconds: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            until = Date().addingTimeInterval(seconds)
        }
        func clear() {
            lock.lock(); defer { lock.unlock() }
            until = .distantPast
        }
    }
    private static let collapsCooldown = CollapsCooldown()

    static func resolveCollaps(
        kpId: Int,
        isSeries: Bool,
        season: Int,
        episode: Int
    ) async -> (link: ResolvedStreamLink, embedURL: URL)? {
        if collapsCooldown.isActive() { return nil }

        var allRateLimited = true
        var sawRateLimit = false
        var sawNotFound = false

        for base in collapsBases {
            let urlStr = isSeries
                ? "\(base)\(kpId)?theme=2&season=\(season)&episode=\(episode)&sharing=false&fullscreenTitleOnly=true&noPreview=true"
                : "\(base)\(kpId)?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"
            guard let embedURL = URL(string: urlStr) else { continue }

            let result = await resolveDatavexWithStatus(
                embedURL: embedURL,
                season: season,
                episode: episode,
                referer: nil
            )
            switch result {
            case .success(let link, let usedURL):
                collapsCooldown.clear()
                return (link, usedURL)
            case .notFound:
                // Тайтл отсутствует в базе Collaps — остальные зеркала обычно тоже отдадут 404,
                // и глобальный cooldown ставить НЕ нужно.
                sawNotFound = true
                allRateLimited = false
                if sawNotFound { return nil }
            case .rateLimited:
                sawRateLimit = true
            case .transientError:
                allRateLimited = false
            }
        }

        if sawRateLimit && allRateLimited {
            collapsCooldown.set(seconds: 60)
        }
        return nil
    }

    private static func isDatavexEmbed(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        guard path.contains("/embed/") else { return false }
        return host.contains("datavex")
            || host.contains("nextembed")
            || host.contains("ortified")
            || host.contains("kinogram")
    }

    /// Разбирает embed-страницу Collaps (nextembed / ortified / datavex / kinogram).
    ///
    /// Без «правильного» Referer сайта-партнёра страница содержит полный плейлист всех
    /// сезонов и серий (объект `seasons`), поэтому брать первый попавшийся .m3u8 нельзя —
    /// это может быть совсем другой сезон. Выбираем поток строго по запрошенным сезону и серии.
    private static func resolveDatavex(
        embedURL: URL,
        season: Int,
        episode: Int,
        referer: String?
    ) async -> ResolvedStreamLink? {
        if case .success(let link, _) = await resolveDatavexWithStatus(
            embedURL: embedURL,
            season: season,
            episode: episode,
            referer: referer
        ) {
            return link
        }
        return nil
    }

    private static func resolveDatavexWithStatus(
        embedURL: URL,
        season: Int,
        episode: Int,
        referer: String?
    ) async -> CollapsFetchResult {
        var targetSeason = season
        var targetEpisode = episode

        if let components = URLComponents(url: embedURL, resolvingAgainstBaseURL: false),
           let items = components.queryItems {
            if let rawSeason = items.first(where: { $0.name.lowercased() == "season" })?.value,
               let parsedSeason = Int(rawSeason), parsedSeason > 0 {
                targetSeason = parsedSeason
            }
            if let rawEpisode = items.first(where: { $0.name.lowercased() == "episode" })?.value,
               let parsedEpisode = Int(rawEpisode), parsedEpisode > 0 {
                targetEpisode = parsedEpisode
            }
        }

        var request = URLRequest(url: embedURL)
        request.setValue(mobileUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("ru-RU,ru;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue(referer ?? embedURL.absoluteString, forHTTPHeaderField: "Referer")
        request.timeoutInterval = 8

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            return .transientError
        }

        guard let http = response as? HTTPURLResponse else {
            return .transientError
        }
        if http.statusCode == 404 {
            return .notFound
        }
        if http.statusCode == 422 || http.statusCode == 429 {
            return .rateLimited
        }
        guard (200...299).contains(http.statusCode) else {
            return .transientError
        }

        let raw = String(data: data, encoding: .utf8)
            ?? String(data: data, encoding: .windowsCP1251)
            ?? ""
        guard !raw.isEmpty else { return .transientError }

        // Если на странице есть полный плейлист — берём только нужную серию.
        if let seasonsJSON = extractDatavexSeasonsJSON(from: raw) {
            guard let streamURL = selectDatavexStream(
                fromSeasonsJSON: seasonsJSON,
                season: targetSeason,
                episode: targetEpisode
            ) else {
                return .notFound
            }
            if let link = await makeVerifiedDatavexLink(streamURL, pageURL: embedURL) {
                return .success(link, embedURL)
            }
            return .transientError
        }

        // Под Referer сайта-партнёра datavex отдаёт страницу с единственным нужным потоком.
        let candidates = extractStreamURLs(from: raw, baseURL: embedURL)
        for candidate in candidates.prefix(4) {
            if let resolved = await makeVerifiedDatavexLink(candidate, pageURL: embedURL) {
                return .success(resolved, embedURL)
            }
        }
        return .notFound
    }

    private static func extractDatavexSeasonsJSON(from html: String) -> String? {
        guard let playlistRange = html.range(of: "playlist:") else { return nil }
        guard let seasonsRange = html.range(of: "seasons:", range: playlistRange.upperBound..<html.endIndex) else {
            return nil
        }
        guard let openBracket = html[seasonsRange.upperBound...].firstIndex(of: "[") else { return nil }

        var depth = 0
        var inString = false
        var escaped = false
        var index = openBracket

        while index < html.endIndex {
            let character = html[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                depth -= 1
                if depth == 0 {
                    return String(html[openBracket...index])
                }
            }
            index = html.index(after: index)
        }
        return nil
    }

    private static func selectDatavexStream(fromSeasonsJSON json: String, season: Int, episode: Int) -> URL? {
        guard let data = json.data(using: .utf8),
              let seasons = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let seasonObject = seasons.first(where: { integerValue($0["season"]) == season }),
              let episodes = seasonObject["episodes"] as? [[String: Any]],
              !episodes.isEmpty else {
            return nil
        }

        var episodeObject = episodes.first(where: { integerValue($0["episode"]) == episode })
            ?? episodes.first(where: { String(describing: $0["episode"] ?? "") == String(episode) })

        // Некоторые сериалы (например, «Кухня») имеют сквозную нумерацию (2 сезон: 21..40),
        // тогда как запрос может прийти с относительным номером серии 1..20 внутри сезона.
        if episodeObject == nil && episode >= 1 {
            let sorted = episodes.sorted { (integerValue($0["episode"]) ?? 0) < (integerValue($1["episode"]) ?? 0) }
            let firstEp = integerValue(sorted.first?["episode"]) ?? 0
            if firstEp > 1 && episode <= sorted.count {
                episodeObject = sorted[episode - 1]
            }
        }

        guard let hls = episodeObject?["hls"] as? String else {
            return nil
        }

        let cleaned = decodeEscapes(hls).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: cleaned),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private static func integerValue(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String {
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func makeVerifiedDatavexLink(_ streamURL: URL, pageURL: URL) async -> ResolvedStreamLink? {
        let primaryHeaders = headersForStream(streamURL, pageURL: pageURL)
        if await verifyStream(streamURL, headers: primaryHeaders) {
            return ResolvedStreamLink(url: streamURL, headers: primaryHeaders)
        }
        let fallbackHeaders = defaultHeaders(for: streamURL)
        if fallbackHeaders != primaryHeaders,
           await verifyStream(streamURL, headers: fallbackHeaders) {
            return ResolvedStreamLink(url: streamURL, headers: fallbackHeaders)
        }
        return nil
    }

    private static func extractStreamURLs(from raw: String, baseURL: URL) -> [URL] {
        let text = decodeEscapes(raw)
        var results: [URL] = []
        var seen = Set<String>()

        func append(_ value: String) {
            let cleaned = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n\"'<>()[]{},;"))
            guard !cleaned.isEmpty, !cleaned.hasPrefix("blob:"), !cleaned.hasPrefix("data:") else { return }
            let resolved: URL?
            if cleaned.hasPrefix("//") {
                resolved = URL(string: "https:\(cleaned)")
            } else if let absolute = URL(string: cleaned), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                resolved = absolute
            } else {
                resolved = URL(string: cleaned, relativeTo: baseURL)?.absoluteURL
            }
            guard let url = resolved,
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
            let key = url.absoluteString
            if seen.insert(key).inserted {
                results.append(url)
            }
        }

        // Важно: после .m3u8/.mp4 должен идти разделитель (кавычка, пробел, конец строки).
        // Иначе ссылка вида «/video.mp4/master.m3u8?token=...» обрезается до «/video.mp4»
        // (и такой «поток» отдаёт 404).
        let patterns: [(pattern: String, group: Int)] = [
            (#"https?://[^"'\s<>\\]+?\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?(?=["'\s<>\\]|$)"#, 0),
            (#"(?<!:)//[^"'\s<>\\]+?\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?(?=["'\s<>\\]|$)"#, 0),
            (#"["'](/[^"'\s<>\\]+?\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?)["']"#, 1)
        ]

        for item in patterns {
            guard let regex = try? NSRegularExpression(pattern: item.pattern, options: [.caseInsensitive]) else { continue }
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in regex.matches(in: text, range: fullRange) {
                let targetRange = match.range(at: item.group)
                guard targetRange.location != NSNotFound, let swiftRange = Range(targetRange, in: text) else { continue }
                append(String(text[swiftRange]))
            }
        }

        return results
            .filter { !isJunkStreamURL($0.absoluteString.lowercased()) }
            .sorted { streamRank($0) > streamRank($1) }
    }

    private static func extractIframeURLs(from raw: String, baseURL: URL) -> [URL] {
        let text = decodeEscapes(raw)
        var results: [URL] = []
        var seen = Set<String>()

        func append(_ value: String) {
            guard let url = resolveRawURL(value, baseURL: baseURL) else { return }
            if seen.insert(url.absoluteString).inserted {
                results.append(url)
            }
        }

        let tagRegex = try? NSRegularExpression(pattern: #"<iframe\b[^>]*>"#, options: [.caseInsensitive])
        let attrRegex = try? NSRegularExpression(pattern: #"(?:src|data-src|data-url|data-lazy-src)\s*=\s*["']([^"']+)["']"#, options: [.caseInsensitive])

        if let tagRegex, let attrRegex {
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for tagMatch in tagRegex.matches(in: text, range: fullRange) {
                guard let tagRange = Range(tagMatch.range, in: text) else { continue }
                let tag = String(text[tagRange])
                let tagNSRange = NSRange(tag.startIndex..<tag.endIndex, in: tag)
                for attrMatch in attrRegex.matches(in: tag, range: tagNSRange) {
                    if let r = Range(attrMatch.range(at: 1), in: tag) {
                        append(String(tag[r]))
                    }
                }
            }
        }

        let jsonRegex = try? NSRegularExpression(
            pattern: #""(?:iframe_url|iframe|embed_url|player_url)"\s*:\s*"([^"]+)""#,
            options: [.caseInsensitive]
        )
        if let jsonRegex {
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            for match in jsonRegex.matches(in: text, range: fullRange) {
                if let r = Range(match.range(at: 1), in: text) {
                    append(String(text[r]))
                }
            }
        }

        return results.sorted { iframeRank($0) > iframeRank($1) }
    }

    private static func resolveRawURL(_ raw: String, baseURL: URL) -> URL? {
        let cleaned = decodeEscapes(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        let lower = cleaned.lowercased()
        guard !lower.hasPrefix("about:"), !lower.hasPrefix("javascript:"), !lower.hasPrefix("data:") else { return nil }
        if lower.hasPrefix("//") {
            return URL(string: "https:\(cleaned)")
        }
        if let absolute = URL(string: cleaned), let scheme = absolute.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return absolute
        }
        guard let url = URL(string: cleaned, relativeTo: baseURL)?.absoluteURL,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        return url
    }

    // MARK: - Фильтры и проверки

    private static func isLikelyDirectStream(_ url: URL) -> Bool {
        let path = url.path.lowercased()
        return path.contains(".m3u8") || path.contains(".mp4")
    }

    private static func isJunkStreamURL(_ lowercased: String) -> Bool {
        let junk = [
            "trailer", "teaser", "promo", "preview", "thumb", "banner", "vast", "vpaid",
            "preroll", "doubleclick", "googlesyndication", "an.yandex", "adfox", "adserver",
            "/ads/", "/ad/", "ad_", "_ad.", "watermark"
        ]
        return junk.contains { lowercased.contains($0) }
    }

    private static func streamRank(_ url: URL) -> Int {
        let s = url.absoluteString.lowercased()
        var score = 0
        if s.contains("m3u8") { score += 100 }
        if s.contains(".mp4") { score += 30 }
        if s.contains("master") || s.contains("index") { score += 20 }
        if s.contains("1080") || s.contains("720") { score += 5 }
        return score
    }

    private static func iframeRank(_ url: URL) -> Int {
        let s = url.absoluteString.lowercased()
        var score = 0
        for keyword in ["player", "embed", "video", "kodik", "alloha", "collaps", "videocdn", "hdvb", "bazon", "voidboost", "ashdi", "cdnmovies"] {
            if s.contains(keyword) { score += 10 }
        }
        return score
    }

    private static func isAdHost(_ url: URL) -> Bool {
        let host = (url.host ?? "").lowercased()
        let bad = [
            "google", "googlesyndication", "doubleclick", "yandex", "adfox", "adservice",
            "telegram", "disqus", "facebook", "twitter", "metrica"
        ]
        if bad.contains(where: { host.contains($0) }) { return true }
        let ext = url.pathExtension.lowercased()
        return ["js", "css", "png", "jpg", "jpeg", "gif", "webp", "svg", "ico", "woff", "woff2"].contains(ext)
    }

    static func defaultHeaders(for url: URL) -> [String: String] {
        let host = (url.host ?? "").lowercased()
        if host.contains("rutube.ru") || host.contains("rutubelist.ru") {
            return ["User-Agent": mobileUserAgent, "Referer": "https://rutube.ru/"]
        }
        if host.contains("vk.com") || host.contains("vkvideo.ru") || host.contains("vk.ru")
            || host.contains("okcdn.ru") || host.contains("vk-cdn.net") || host.contains("userapi.com") {
            return ["User-Agent": mobileUserAgent, "Referer": "https://vk.com/"]
        }
        return ["User-Agent": mobileUserAgent]
    }

    private static func headersForStream(_ streamURL: URL, pageURL: URL) -> [String: String] {
        let host = (streamURL.host ?? "").lowercased()
        if host.contains("rutube.ru") || host.contains("rutubelist.ru")
            || host.contains("vk.com") || host.contains("vkvideo.ru") || host.contains("vk.ru")
            || host.contains("okcdn.ru") || host.contains("vk-cdn.net") || host.contains("userapi.com") {
            return defaultHeaders(for: streamURL)
        }
        return [
            "User-Agent": mobileUserAgent,
            "Referer": pageURL.absoluteString
        ]
    }

    private static func fetchProbe(url: URL, headers: [String: String], range: Bool) async -> (Data, HTTPURLResponse)? {
        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if range {
            request.setValue("bytes=0-4095", forHTTPHeaderField: "Range")
        }
        request.timeoutInterval = 7

        // Читаем только первые байты ответа: даже если сервер проигнорирует Range,
        // мы не будем скачивать целиком многогигабайтный mp4.
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { return nil }
            var data = Data()
            data.reserveCapacity(4096)
            for try await byte in bytes {
                data.append(byte)
                if data.count >= 4096 { break }
            }
            return (data, http)
        } catch {
            return nil
        }
    }

    private static func verifyHLS(_ url: URL, headers: [String: String]) async -> Bool {
        guard let (data, http) = await fetchProbe(url: url, headers: headers, range: true) else { return false }
        if http.statusCode == 416,
           let (fullData, fullHTTP) = await fetchProbe(url: url, headers: headers, range: false),
           (200...299).contains(fullHTTP.statusCode) {
            return String(data: fullData.prefix(4096), encoding: .utf8)?.contains("#EXTM3U") == true
        }
        guard (200...299).contains(http.statusCode) || http.statusCode == 206 else { return false }
        return String(data: data.prefix(4096), encoding: .utf8)?.contains("#EXTM3U") == true
    }

    private static func verifyStream(_ url: URL, headers: [String: String]) async -> Bool {
        let lower = url.absoluteString.lowercased()
        if lower.contains("m3u8") {
            return await verifyHLS(url, headers: headers)
        }
        guard let (data, http) = await fetchProbe(url: url, headers: headers, range: true) else { return false }
        guard (200...299).contains(http.statusCode) || http.statusCode == 206 || http.statusCode == 416 else {
            return false
        }
        let mime = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if mime.contains("mpegurl") {
            return String(data: data.prefix(4096), encoding: .utf8)?.contains("#EXTM3U") == true
        }
        if mime.contains("text/html") { return false }
        if http.statusCode == 416 { return url.pathExtension.lowercased() == "mp4" }
        return mime.contains("video/") || mime.contains("octet-stream") || http.statusCode == 206 || data.count > 512
    }

    private static func decodeEscapes(_ input: String) -> String {
        var text = input
        let replacements: [(String, String)] = [
            ("\\/", "/"),
            ("\\u0026", "&"),
            ("\\u002F", "/"),
            ("\\u002f", "/"),
            ("\\u003A", ":"),
            ("\\u003a", ":"),
            ("\\u003D", "="),
            ("\\u003d", "="),
            ("&amp;", "&"),
            ("&#038;", "&"),
            ("&#38;", "&"),
            ("&#x26;", "&"),
            ("&#x2F;", "/"),
            ("&#x2f;", "/"),
            ("&#47;", "/"),
            ("&quot;", "\"")
        ]
        for (target, replacement) in replacements {
            text = text.replacingOccurrences(of: target, with: replacement)
        }
        return text
    }
}
