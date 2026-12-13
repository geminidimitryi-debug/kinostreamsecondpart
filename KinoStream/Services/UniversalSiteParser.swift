import Foundation
import SwiftSoup

struct SiteParserRule: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let categories: Set<MediaCategory>
    let baseURL: String
    let featuredURL: String?
    let searchURLTemplate: String
    var searchPostBody: String? = nil

    let cardSelector: String
    let titleSelector: String
    let linkSelector: String
    let posterSelector: String
    let posterAttribute: String
    let yearSelector: String?

    let descriptionSelector: String?
    let episodeSelector: String?
    let defaultVoiceovers: [String]
}

struct UniversalSiteParser: MediaProvider {
    let rule: SiteParserRule
    var name: String { rule.name }

    private static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    func featured() async throws -> [MediaSearchResult] {
        guard let urlStr = rule.featuredURL, let url = URL(string: urlStr) else { return [] }
        let html = try await fetchHTML(url: url)
        return parseCards(html: html)
    }

    func search(query: String) async throws -> [MediaSearchResult] {
        let encoded = formEncode(query)
        let filledURL = rule.searchURLTemplate.replacingOccurrences(of: "{query}", with: encoded)
        guard let url = URL(string: filledURL) else { return [] }

        let filledBody = rule.searchPostBody?.replacingOccurrences(of: "{query}", with: encoded)
        let html = try await fetchHTML(url: url, postBody: filledBody)
        return parseCards(html: html)
    }

    func fetchVoiceovers(for item: MediaSearchResult) async throws -> [VoiceoverOption] {
        let html = try await fetchHTML(url: item.pageURL)
        let doc = try SwiftSoup.parse(html, rule.baseURL)

        // 1. Если на странице есть список ссылок на серии
        var episodes: [EpisodeOption] = []
        if let epSelector = rule.episodeSelector, !epSelector.isEmpty,
           let epElements = try? doc.select(epSelector), !epElements.isEmpty() {
            for (idx, el) in epElements.array().enumerated() {
                let epTitle = (try? el.text().trimmingCharacters(in: .whitespacesAndNewlines)) ?? "Серия \(idx + 1)"
                let rawHref = (try? el.attr("href")) ?? ""
                guard let epURL = resolveURL(rawHref) else { continue }

                let isDirect = isDirectVideoURL(epURL.absoluteString)
                episodes.append(
                    EpisodeOption(
                        id: idx + 1,
                        title: epTitle.isEmpty ? "Серия \(idx + 1)" : epTitle,
                        durationMinutes: 45,
                        streamURL: epURL,
                        isDirectStream: isDirect
                    )
                )
            }
        }

        // 2. Ищем прямые потоки (.m3u8 / .mp4) прямо в HTML текущей страницы
        if episodes.isEmpty {
            let streams = extractDirectStreams(doc: doc, rawHTML: html)
            if !streams.isEmpty {
                let voiceoverNames = rule.defaultVoiceovers.isEmpty ? ["Основная"] : rule.defaultVoiceovers

                if streams.count > 1 && streams.count <= voiceoverNames.count {
                    return streams.enumerated().map { idx, streamURL in
                        VoiceoverOption(
                            id: "\(rule.id)_vo_\(idx)",
                            name: voiceoverNames[idx],
                            seasons: [
                                SeasonOption(id: 1, episodes: [
                                    EpisodeOption(
                                        id: 1,
                                        title: item.title,
                                        durationMinutes: 90,
                                        streamURL: streamURL,
                                        isDirectStream: true
                                    )
                                ])
                            ]
                        )
                    }
                } else {
                    let mainStream = streams[0]
                    return voiceoverNames.map { voName in
                        VoiceoverOption(
                            id: "\(rule.id)_\(voName)",
                            name: voName,
                            seasons: [
                                SeasonOption(id: 1, episodes: [
                                    EpisodeOption(
                                        id: 1,
                                        title: item.title,
                                        durationMinutes: 90,
                                        streamURL: mainStream,
                                        isDirectStream: true
                                    )
                                ])
                            ]
                        )
                    }
                }
            }
        }

        // 3. Если серии найдены
        if !episodes.isEmpty {
            let voiceoverNames = rule.defaultVoiceovers.isEmpty ? ["Основная"] : rule.defaultVoiceovers
            return voiceoverNames.map { voName in
                VoiceoverOption(
                    id: "\(rule.id)_\(voName)",
                    name: voName,
                    seasons: [SeasonOption(id: 1, episodes: episodes)]
                )
            }
        }

        // 4. Запасной вариант: iframe / веб-плеер
        let iframeURL = extractFirstIframe(doc: doc) ?? item.pageURL
        let voName = rule.defaultVoiceovers.first ?? "Веб-плеер"
        return [
            VoiceoverOption(
                id: "\(rule.id)_fallback",
                name: voName,
                seasons: [
                    SeasonOption(id: 1, episodes: [
                        EpisodeOption(
                            id: 1,
                            title: item.title,
                            durationMinutes: 90,
                            streamURL: iframeURL,
                            isDirectStream: false
                        )
                    ])
                ]
            )
        ]
    }

    // MARK: - Внутренний разбор HTML

    private func formEncode(_ string: String) -> String {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        return string.addingPercentEncoding(withAllowedCharacters: allowed) ?? string
    }

    private func fetchHTML(url: URL, postBody: String? = nil) async throws -> String {
        var req = URLRequest(url: url)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("ru-RU,ru;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        req.timeoutInterval = 15

        if let postBody {
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = postBody.data(using: .utf8)
        }

        let (data, _) = try await URLSession.shared.data(for: req)
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        return String(data: data, encoding: .windowsCP1251) ?? ""
    }

    private func parseCards(html: String) -> [MediaSearchResult] {
        guard let doc = try? SwiftSoup.parse(html, rule.baseURL),
              let cards = try? doc.select(rule.cardSelector) else {
            return []
        }

        let isAnime = rule.categories.contains(.anime) && !rule.categories.contains(.movie)
        let isSeries = rule.categories.contains(.series) || isAnime

        var items: [MediaSearchResult] = []

        for card in cards.array().prefix(30) {
            let title = (try? card.select(rule.titleSelector).first()?.text().trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
            guard !title.isEmpty else { continue }

            let rawLink = (try? card.select(rule.linkSelector).first()?.attr("href")) ?? ""
            guard let pageURL = resolveURL(rawLink) else { continue }

            let posterEl = try? card.select(rule.posterSelector).first()
            let rawPoster = (try? posterEl?.attr(rule.posterAttribute)) ?? (try? posterEl?.attr("src")) ?? ""
            let posterURL = resolveURL(rawPoster)

            let year: String
            if let yearSel = rule.yearSelector, !yearSel.isEmpty,
               let parsedYear = try? card.select(yearSel).first()?.text().trimmingCharacters(in: .whitespacesAndNewlines),
               !parsedYear.isEmpty {
                year = parsedYear
            } else {
                year = "—"
            }

            let slug = title.lowercased().filter { $0.isLetter || $0.isNumber }
            let normalizedKey = "site_\(rule.id)_\(slug)"

            items.append(
                MediaSearchResult(
                    id: "\(rule.id)_\(pageURL.absoluteString.hashValue)",
                    normalizedKey: normalizedKey,
                    providerName: rule.name,
                    title: title,
                    originalTitle: title,
                    year: year,
                    rating: 7.5,
                    genre: isAnime ? "аниме" : (isSeries ? "сериал" : "фильм"),
                    description: "Источник: \(rule.name)",
                    isSeries: isSeries,
                    posterURL: posterURL,
                    backdropURL: posterURL,
                    pageURL: pageURL
                )
            )
        }

        return items
    }

    private func extractDirectStreams(doc: Document, rawHTML: String) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()

        func appendIfValid(_ raw: String) {
            let unescaped = raw
                .replacingOccurrences(of: "\\/", with: "/")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = resolveURL(unescaped),
                  isDirectVideoURL(url.absoluteString),
                  seen.insert(url.absoluteString).inserted else { return }
            found.append(url)
        }

        if let mediaTags = try? doc.select("video[src], source[src]") {
            for tag in mediaTags.array() {
                if let src = try? tag.attr("src") {
                    appendIfValid(src)
                }
            }
        }

        let pattern = #"https?:(?:\\/|/){2}[^"'\s<>\\]+\.(?:m3u8|mp4)(?:\?[^"'\s<>\\]*)?"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let range = NSRange(rawHTML.startIndex..<rawHTML.endIndex, in: rawHTML)
            for match in regex.matches(in: rawHTML, range: range) {
                if let swiftRange = Range(match.range, in: rawHTML) {
                    appendIfValid(String(rawHTML[swiftRange]))
                }
            }
        }

        return found.sorted { lhs, rhs in
            let lIsHLS = lhs.absoluteString.lowercased().contains(".m3u8")
            let rIsHLS = rhs.absoluteString.lowercased().contains(".m3u8")
            return lIsHLS && !rIsHLS
        }
    }

    private func extractFirstIframe(doc: Document) -> URL? {
        guard let iframes = try? doc.select("iframe[src]") else { return nil }
        for iframe in iframes.array() {
            if let src = try? iframe.attr("src"), let url = resolveURL(src) {
                return url
            }
        }
        return nil
    }

    private func resolveURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("//") {
            return URL(string: "https:\(trimmed)")
        }
        if let abs = URL(string: trimmed), abs.scheme != nil {
            return abs
        }
        guard let base = URL(string: rule.baseURL) else { return nil }
        return URL(string: trimmed, relativeTo: base)?.absoluteURL
    }

    private func isDirectVideoURL(_ string: String) -> Bool {
        let lower = string.lowercased()
        return lower.contains(".m3u8") || lower.contains(".mp4")
    }
}