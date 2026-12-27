import Foundation

struct KinoboxResolved {
    let link: ResolvedStreamLink
    let sourceName: String
    let pageUrl: URL
    let qualities: [StreamQualityOption]
    let isHls: Bool
    var maxHeight: Int = 0
}

/// Резервный резолвер через Kinobox-плееры (fbphdplay.top / api.kinobox.tv):
/// Veoveo (HLS, все сезоны и серии) и Turbo (MP4 с выбором качества).
/// Используется, когда прямой datavex/Collaps embed недоступен.
enum KinoboxResolver {
    private static let desktopUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    private static let playerBases = [
        "https://fbphdplay.top/api/players",
        "https://api.kinobox.tv/api/players"
    ]
    private static let cacheTTL: TimeInterval = 15 * 60

    private final class CacheStore {
        private let lock = NSLock()
        private var players: [Int: (Date, [[String: Any]])] = [:]
        private var playersCooldownUntil: Date = .distantPast
        private var veoveo: [String: (Date, [[String: Any]])] = [:]
        private var turbo: [String: (Date, [String: Any])] = [:]

        func isPlayersOnCooldown() -> Bool {
            lock.lock(); defer { lock.unlock() }
            return Date() < playersCooldownUntil
        }
        func markPlayersUnreachable(seconds: TimeInterval) {
            lock.lock(); defer { lock.unlock() }
            playersCooldownUntil = Date().addingTimeInterval(seconds)
        }
        func clearPlayersCooldown() {
            lock.lock(); defer { lock.unlock() }
            playersCooldownUntil = .distantPast
        }

        func getPlayers(_ kpId: Int) -> [[String: Any]]? {
            lock.lock(); defer { lock.unlock() }
            guard let item = players[kpId], Date().timeIntervalSince(item.0) < cacheTTL else { return nil }
            return item.1
        }
        func setPlayers(_ kpId: Int, _ list: [[String: Any]]) {
            lock.lock(); defer { lock.unlock() }
            players[kpId] = (Date(), list)
        }
        func getVeoveo(_ key: String) -> [[String: Any]]? {
            lock.lock(); defer { lock.unlock() }
            guard let item = veoveo[key], Date().timeIntervalSince(item.0) < cacheTTL else { return nil }
            return item.1
        }
        func setVeoveo(_ key: String, _ list: [[String: Any]]) {
            lock.lock(); defer { lock.unlock() }
            veoveo[key] = (Date(), list)
        }
        func getTurbo(_ key: String) -> [String: Any]? {
            lock.lock(); defer { lock.unlock() }
            guard let item = turbo[key], Date().timeIntervalSince(item.0) < cacheTTL else { return nil }
            return item.1
        }
        func setTurbo(_ key: String, _ obj: [String: Any]) {
            lock.lock(); defer { lock.unlock() }
            turbo[key] = (Date(), obj)
        }
    }
    private static let cache = CacheStore()

    // MARK: - HTTP

    private static func httpGet(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 12) async -> (Int, String)? {
        var request = URLRequest(url: url)
        request.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.timeoutInterval = timeout
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return nil }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (code, String(data: data, encoding: .utf8) ?? "")
    }

    // MARK: - Kinobox players

    private static func fetchPlayers(kpId: Int) async -> [[String: Any]] {
        if let cached = cache.getPlayers(kpId) { return cached }
        // Если оба домена Kinobox (fbphdplay.top / api.kinobox.tv) недавно не отвечали —
        // не ждём таймаут на каждом открытии фильма.
        if cache.isPlayersOnCooldown() { return [] }
        var hadNetworkFailure = true
        for base in playerBases {
            let sep = base.contains("?") ? "&" : "?"
            guard let url = URL(string: base + sep + "kinopoisk=\(kpId)") else { continue }
            guard let (code, body) = await httpGet(url, headers: [
                "Accept": "application/json",
                "Referer": "https://fbphdplay.top/"
            ], timeout: 4.5) else { continue }
            hadNetworkFailure = false
            guard (200...299).contains(code) else { continue }
            guard let data = body.data(using: .utf8),
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = root["data"] as? [[String: Any]] else { continue }
            let valid = list.filter { ($0["iframeUrl"] as? String)?.hasPrefix("http") == true }
            if !valid.isEmpty {
                cache.clearPlayersCooldown()
                cache.setPlayers(kpId, valid)
                return valid
            }
        }
        if hadNetworkFailure {
            cache.markPlayersUnreachable(seconds: 180)
        }
        return []
    }

    // MARK: - Veoveo

    private static func sliceBalancedBraces(_ text: String, from index: String.Index) -> String? {
        guard let start = text[index...].firstIndex(of: "{") else { return nil }
        var depth = 0
        var inStr = false
        var qChar: Character = "\0"
        var esc = false
        var i = start
        while i < text.endIndex {
            let ch = text[i]
            if inStr {
                if esc { esc = false }
                else if ch == "\\" { esc = true }
                else if ch == qChar { inStr = false }
            } else if ch == "\"" || ch == "'" {
                inStr = true
                qChar = ch
            } else if ch == "{" {
                depth += 1
            } else if ch == "}" {
                depth -= 1
                if depth == 0 { return String(text[start...i]) }
            }
            i = text.index(after: i)
        }
        return nil
    }

    private static func parseVeoveoConfig(_ html: String) -> (base: String, headers: [String: String])? {
        guard let regex = try? NSRegularExpression(pattern: #"window\.ENV_BASE_URL\s*=\s*['"]([^'"]+)['"]"#, options: [.caseInsensitive]) else { return nil }
        let ns = html as NSString
        guard let m = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var base = ns.substring(with: m.range(at: 1))
        while base.hasSuffix("/") { base.removeLast() }
        if base.isEmpty { return nil }

        var headers: [String: String] = [:]
        if let headersRange = html.range(of: "window.REQUEST_HEADERS"),
           let raw = sliceBalancedBraces(html, from: headersRange.lowerBound) {
            var parsed: [String: Any]?
            if let data = raw.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                parsed = obj
            } else {
                let jsonified = raw.replacingOccurrences(
                    of: #"'([^'\\]*(?:\\.[^'\\]*)*)'"#,
                    with: "\"$1\"",
                    options: [.regularExpression]
                ).replacingOccurrences(of: #",\s*}"#, with: "}", options: [.regularExpression])
                if let data = jsonified.data(using: .utf8),
                   let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    parsed = obj
                }
            }
            if let parsed = parsed {
                for (k, v) in parsed {
                    if let s = v as? String { headers[k] = s }
                }
            }
        }
        return (base, headers)
    }

    private static func fetchVeoveoEpisodes(_ iframeUrl: String) async -> [[String: Any]]? {
        if let cached = cache.getVeoveo(iframeUrl) { return cached }
        guard let pageURL = URL(string: iframeUrl) else { return nil }
        guard let (code, html) = await httpGet(pageURL, headers: ["Referer": "https://fbphdplay.top/"]),
              (200...299).contains(code), !html.isEmpty else { return nil }
        guard let cfg = parseVeoveoConfig(html) else { return nil }

        let comps = URLComponents(url: pageURL, resolvingAgainstBaseURL: false)
        guard let movieId = comps?.queryItems?.first(where: { $0.name == "movie_id" })?.value, !movieId.isEmpty else { return nil }
        var origin = "https://kurolesya.link"
        if let scheme = pageURL.scheme, let host = pageURL.host {
            origin = "\(scheme)://\(host)"
        }
        guard let encodedId = movieId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let epURL = URL(string: cfg.base + "/catalog-api/episodes?content-id=" + encodedId) else { return nil }

        var headers = cfg.headers
        headers["Accept"] = "application/json"
        headers["Referer"] = origin + "/"
        headers["Origin"] = origin
        guard let (epCode, epBody) = await httpGet(epURL, headers: headers),
              (200...299).contains(epCode),
              let data = epBody.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !arr.isEmpty else { return nil }
        cache.setVeoveo(iframeUrl, arr)
        return arr
    }

    private static func scoreRussianTrackName(_ name: String, isForeign: Bool) -> Int {
        let s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return 0 }
        let low = s.lowercased()
        func matches(_ pattern: String, _ text: String) -> Bool {
            text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
        if matches(#"\((?:ukr|ua)\)|\bукр\b|\bбагатог"#, s) { return -200 }
        if matches(#"\((?:de|pt|es|fr|it|jp|ja|en|eng)\)"#, s) { return -250 }
        if matches(#"оригинал\s*\(eng\)"#, low) { return -250 }
        // В Veoveo мастер-плейлист со всеми русскими озвучками часто называется «Оригинал»
        // (внутри #EXT-X-MEDIA:TYPE=AUDIO лежат «01. Дубляж (RUS)», «LostFilm (RUS)» и т.д.).
        if low == "original" || low == "оригинал" || low == "default" {
            return isForeign ? 150 : 160
        }
        var score = 0
        if matches(#"\bдубляж\b|\bдублир|\(ru\)\s*dub|\bdub\b|пифагор|мосфильм|невафильм|rhs|red head sound"#, low) {
            score += 200
        } else if matches(#"\bmvo\b|многогол|lostfilm|tvshows|hdrezka|newstudio|jaskier|кубик"#, low) {
            score += 170
        } else if matches(#"\bdvo\b|двухгол|авторск|\bvo\b|одноголос"#, low) {
            score += 120
        }
        if matches(#"\(ru\)|\(rus\)|\bрус\b|[а-яё]"#, s) { score += 60 }
        if low.contains("dvdrip") || low.contains("camrip") { score -= 60 }
        return score
    }

    private static func intValue(_ any: Any?) -> Int {
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) ?? 0 }
        return 0
    }

    private static func selectVeoveoEpisode(_ episodes: [[String: Any]], isSeries: Bool, season: Int, episode: Int) -> [String: Any]? {
        guard !episodes.isEmpty else { return nil }
        if !isSeries { return episodes.first }
        let s = season > 0 ? season : 1
        let e = episode > 0 ? episode : 1

        func seasonOf(_ ep: [String: Any]) -> Int {
            let sn = intValue((ep["season"] as? [String: Any])?["order"])
            return sn > 0 ? sn : 1
        }

        for ep in episodes where seasonOf(ep) == s && intValue(ep["order"]) == e {
            return ep
        }
        if e > 1 {
            var bySeason: [Int: [[String: Any]]] = [:]
            for ep in episodes {
                bySeason[seasonOf(ep), default: []].append(ep)
            }
            var prior = 0
            for (sn, list) in bySeason where sn < s { prior += list.count }
            let cur = (bySeason[s] ?? []).sorted { intValue($0["order"]) < intValue($1["order"]) }
            let rel = e - prior
            if rel >= 1 && rel <= cur.count {
                return cur.first(where: { intValue($0["order"]) == rel }) ?? cur[rel - 1]
            }
        }
        return nil
    }

    private struct StreamProbeResult {
        let isHls: Bool
        let isMp4: Bool
        let maxHeight: Int
        let hasRussianAudio: Bool
        let hasOnlyForeignAudio: Bool
    }

    /// Безопасная проверка потока: читает НЕ БОЛЕЕ 64 КБ через Range (не скачивает 1.6 ГБ MP4!).
    private static func probeStream(_ url: URL) async -> StreamProbeResult? {
        var req = URLRequest(url: url)
        let headers = StreamLinkResolver.defaultHeaders(for: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.setValue("bytes=0-65535", forHTTPHeaderField: "Range")
        req.timeoutInterval = 8
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode) || http.statusCode == 206 else {
                return nil
            }
            let ct = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            var data = Data()
            data.reserveCapacity(65536)
            for try await b in bytes {
                data.append(b)
                if data.count >= 65536 { break }
            }
            if data.count >= 8 {
                let ftyp = Data("ftyp".utf8)
                if data[4..<8] == ftyp || ct.contains("video/mp4") {
                    return StreamProbeResult(isHls: false, isMp4: true, maxHeight: 0, hasRussianAudio: true, hasOnlyForeignAudio: false)
                }
            }
            guard let text = String(data: data, encoding: .utf8), text.contains("#EXTM3U") else { return nil }
            var maxH = 0
            if let resRegex = try? NSRegularExpression(pattern: #"RESOLUTION=\d+x(\d+)"#, options: [.caseInsensitive]) {
                let ns = text as NSString
                for m in resRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let h = Int(ns.substring(with: m.range(at: 1))) ?? 0
                    if h > maxH { maxH = h }
                }
            }
            var audioNames: [String] = []
            if let audRegex = try? NSRegularExpression(pattern: #"TYPE=AUDIO[^\n]*NAME="([^"]+)""#, options: [.caseInsensitive]) {
                let ns = text as NSString
                for m in audRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    audioNames.append(ns.substring(with: m.range(at: 1)).lowercased())
                }
            }
            let hasRu = audioNames.contains {
                $0.contains("(rus)") || $0.contains("(ru)") || $0.contains("рус") ||
                    $0.contains("дубляж") || $0.contains("многогол") || $0.contains("авторск")
            }
            let onlyForeign = !audioNames.isEmpty && !hasRu
            return StreamProbeResult(isHls: true, isMp4: false, maxHeight: maxH, hasRussianAudio: hasRu, hasOnlyForeignAudio: onlyForeign)
        } catch {
            return nil
        }
    }

    private struct VeoveoVariant {
        let url: String
        let score: Int
    }

    private static func resolveVeoveo(
        iframeUrl: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        isForeign: Bool
    ) async -> KinoboxResolved? {
        guard let episodes = await fetchVeoveoEpisodes(iframeUrl),
              let ep = selectVeoveoEpisode(episodes, isSeries: isSeries, season: season, episode: episode),
              let variants = ep["episodeVariants"] as? [[String: Any]] else { return nil }

        var list: [VeoveoVariant] = []
        var seenURLs = Set<String>()
        for v in variants {
            var url = (v["filepath"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if url.isEmpty {
                url = (v["m3u8MasterFilePath"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard url.hasPrefix("http://") || url.hasPrefix("https://"), seenURLs.insert(url).inserted else { continue }
            let title = (v["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let qHint = (v["streamQuality"] as? String ?? "").lowercased()
            var score = scoreRussianTrackName(title, isForeign: isForeign)
            if url.lowercased().contains("m3u8") { score += 30 }
            if qHint.contains("1080") || qHint.contains("fhd") || qHint.contains("bdremux") || qHint.contains("bdrip") { score += 20 }
            if qHint.contains("dvdrip") || qHint.contains("cam") { score -= 40 }
            list.append(VeoveoVariant(url: url, score: score))
        }
        list.sort { $0.score > $1.score }

        var best: KinoboxResolved?
        var bestRank = Int.min
        for item in list.prefix(6) {
            guard let streamURL = URL(string: item.url),
                  let probe = await probeStream(streamURL) else { continue }
            if probe.hasOnlyForeignAudio && isForeign { continue }
            let headers = StreamLinkResolver.defaultHeaders(for: streamURL)
            var rank = 100
            if probe.isHls && probe.maxHeight >= 1000 { rank = 1000 + probe.maxHeight }
            else if probe.isHls && probe.maxHeight >= 700 { rank = 700 + probe.maxHeight }
            else if probe.isHls && probe.maxHeight > 0 { rank = 400 + probe.maxHeight }
            else if probe.isHls { rank = 500 }
            else if probe.isMp4 { rank = 350 }
            if probe.hasRussianAudio { rank += 80 }
            rank += max(-100, min(100, item.score)) / 4

            if rank > bestRank {
                bestRank = rank
                let qLabel = probe.maxHeight >= 1000 ? " 1080p" : (probe.maxHeight >= 700 ? " 720p" : "")
                best = KinoboxResolved(
                    link: ResolvedStreamLink(url: streamURL, headers: headers),
                    sourceName: probe.isHls ? "Veoveo (HLS\(qLabel))" : "Veoveo (MP4)",
                    pageUrl: URL(string: iframeUrl) ?? streamURL,
                    qualities: [],
                    isHls: probe.isHls,
                    maxHeight: probe.maxHeight
                )
                if probe.isHls && probe.maxHeight >= 1000 && (!isForeign || probe.hasRussianAudio) {
                    break
                }
            }
        }
        return best
    }

    // MARK: - Turbo

    private static func parseTurboPayload(_ html: String) -> [String: Any]? {
        guard let marker = html.range(of: "new Player(") else { return nil }
        let afterMarker = html.index(marker.lowerBound, offsetBy: 11)
        guard afterMarker < html.endIndex else { return nil }
        let q = html[afterMarker]
        guard q == "\"" || q == "'" else { return nil }
        let contentStart = html.index(after: afterMarker)
        guard let end = html[contentStart...].firstIndex(of: q) else { return nil }
        let enc = String(html[contentStart..<end])
        guard let eyRange = enc.range(of: "eyJ") else { return nil }
        var cleaned = String(enc[eyRange.lowerBound...]).replacingOccurrences(
            of: #"//[^=]{3,16}="#,
            with: "",
            options: [.regularExpression]
        )
        cleaned = String(cleaned.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=") })
        while cleaned.count % 4 != 0 { cleaned += "=" }
        guard let data = Data(base64Encoded: cleaned),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj
    }

    private static func parseNumberFromLabel(_ label: String, fallback: Int) -> Int {
        guard let regex = try? NSRegularExpression(pattern: #"\d+"#) else { return fallback }
        let ns = label as NSString
        guard let m = regex.firstMatch(in: label, range: NSRange(location: 0, length: ns.length)) else { return fallback }
        return Int(ns.substring(with: m.range)) ?? fallback
    }

    private static func parseTurboQualities(_ fileStr: String) -> [StreamQualityOption] {
        let raw = fileStr.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return [] }
        var result: [StreamQualityOption] = []
        var seen = Set<String>()
        if let regex = try? NSRegularExpression(pattern: #"\[(\d{3,4})p\]([^,\[]+)"#, options: [.caseInsensitive]) {
            let ns = raw as NSString
            let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            for m in matches {
                let h = Int(ns.substring(with: m.range(at: 1))) ?? 0
                var part = ns.substring(with: m.range(at: 2))
                if let orRange = part.range(of: #"\s+or\s+"#, options: [.regularExpression, .caseInsensitive]) {
                    part = String(part[..<orRange.lowerBound])
                }
                part = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard part.hasPrefix("http://") || part.hasPrefix("https://"), !seen.contains(part),
                      let url = URL(string: part) else { continue }
                seen.insert(part)
                result.append(StreamQualityOption(label: "\(h)p", height: h, url: url))
            }
        }
        if result.isEmpty && (raw.hasPrefix("http://") || raw.hasPrefix("https://")) {
            let first = raw.components(separatedBy: CharacterSet(charactersIn: ", \n\r")).first(where: { $0.hasPrefix("http") }) ?? ""
            if let url = URL(string: first) {
                result.append(StreamQualityOption(label: "HD", height: 720, url: url))
            }
        }
        return result.sorted { $0.height > $1.height }
    }

    private static func fetchTurboPayload(_ iframeUrl: String) async -> [String: Any]? {
        if let cached = cache.getTurbo(iframeUrl) { return cached }
        guard let pageURL = URL(string: iframeUrl) else { return nil }
        guard let (code, html) = await httpGet(pageURL, headers: ["Referer": "https://fbphdplay.top/"]),
              (200...299).contains(code), !html.isEmpty else { return nil }
        guard let obj = parseTurboPayload(html), obj["file"] != nil else { return nil }
        cache.setTurbo(iframeUrl, obj)
        return obj
    }

    private static func pickBestTurboFile(_ entries: [[String: Any]], isForeign: Bool) -> [StreamQualityOption]? {
        var best: [StreamQualityOption]?
        var bestScore = Int.min
        for entry in entries {
            let qualities = parseTurboQualities(entry["file"] as? String ?? "")
            if qualities.isEmpty { continue }
            let score = scoreRussianTrackName(entry["title"] as? String ?? "", isForeign: isForeign)
            if score > bestScore {
                bestScore = score
                best = qualities
            }
        }
        return best
    }

    private static func turboResult(iframeUrl: String, qualities: [StreamQualityOption]) -> KinoboxResolved? {
        guard let top = qualities.first else { return nil }
        let headers = StreamLinkResolver.defaultHeaders(for: top.url)
        return KinoboxResolved(
            link: ResolvedStreamLink(url: top.url, headers: headers),
            sourceName: "Turbo (MP4 \(top.label))",
            pageUrl: URL(string: iframeUrl) ?? top.url,
            qualities: qualities,
            isHls: false,
            maxHeight: top.height
        )
    }

    private static func resolveTurbo(
        iframeUrl: String,
        isSeries: Bool,
        season: Int,
        episode: Int,
        isForeign: Bool
    ) async -> KinoboxResolved? {
        guard let payload = await fetchTurboPayload(iframeUrl), let f = payload["file"] else { return nil }

        if let fileStr = f as? String {
            if isSeries { return nil }
            return turboResult(iframeUrl: iframeUrl, qualities: parseTurboQualities(fileStr))
        }
        guard let arr = f as? [[String: Any]], !arr.isEmpty else { return nil }

        let hasFolders = (arr.first?["folder"] as? [[String: Any]]) != nil
        if !isSeries || !hasFolders {
            guard let picked = pickBestTurboFile(arr, isForeign: isForeign) else { return nil }
            return turboResult(iframeUrl: iframeUrl, qualities: picked)
        }

        let s = season > 0 ? season : 1
        let e = episode > 0 ? episode : 1

        guard let sObj = arr.enumerated().first(where: { parseNumberFromLabel(($0.element["title"] as? String) ?? "", fallback: $0.offset + 1) == s })?.element,
              let sFolder = sObj["folder"] as? [[String: Any]], !sFolder.isEmpty else { return nil }

        var epObj = sFolder.enumerated().first(where: {
            parseNumberFromLabel(($0.element["title"] as? String) ?? "", fallback: $0.offset + 1) == e
        })?.element
        if epObj == nil && e > 1 {
            var prior = 0
            for (idx, sec) in arr.enumerated() {
                let sn = parseNumberFromLabel((sec["title"] as? String) ?? "", fallback: idx + 1)
                if sn < s { prior += (sec["folder"] as? [[String: Any]])?.count ?? 0 }
            }
            let rel = e - prior
            if rel >= 1 && rel <= sFolder.count {
                epObj = sFolder[rel - 1]
            }
        }
        guard let target = epObj else { return nil }

        if let epFile = target["file"] as? String {
            return turboResult(iframeUrl: iframeUrl, qualities: parseTurboQualities(epFile))
        }
        if let epFolder = target["folder"] as? [[String: Any]] {
            guard let picked = pickBestTurboFile(epFolder, isForeign: isForeign) else { return nil }
            return turboResult(iframeUrl: iframeUrl, qualities: picked)
        }
        return nil
    }

    // MARK: - Entry point

    static func resolveAll(
        kpId: Int,
        isSeries: Bool,
        season: Int,
        episode: Int,
        originalTitle: String = ""
    ) async -> [KinoboxResolved] {
        let players = await fetchPlayers(kpId: kpId)
        if players.isEmpty { return [] }
        let isForeign = originalTitle.range(of: "[A-Za-z]", options: .regularExpression) != nil
        var results: [KinoboxResolved] = []

        if let veoveo = players.first(where: { ((($0["type"] as? String) ?? "").lowercased()).contains("veoveo") }),
           let iframe = veoveo["iframeUrl"] as? String,
           let res = await resolveVeoveo(iframeUrl: iframe, isSeries: isSeries, season: season, episode: episode, isForeign: isForeign) {
            results.append(res)
        }
        if let turbo = players.first(where: { ((($0["type"] as? String) ?? "").lowercased()).contains("turbo") }),
           let iframe = turbo["iframeUrl"] as? String,
           let res = await resolveTurbo(iframeUrl: iframe, isSeries: isSeries, season: season, episode: episode, isForeign: isForeign) {
            results.append(res)
        }
        return results
    }

    static func resolve(
        kpId: Int,
        isSeries: Bool,
        season: Int,
        episode: Int,
        originalTitle: String = ""
    ) async -> KinoboxResolved? {
        await resolveAll(kpId: kpId, isSeries: isSeries, season: season, episode: episode, originalTitle: originalTitle).first
    }
}
