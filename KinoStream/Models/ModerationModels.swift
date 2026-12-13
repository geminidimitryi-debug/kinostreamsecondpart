import Foundation
import SwiftData

enum MediaSourcePreference: String, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case vk = "vk"
    case rutube = "rutube"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Авто (VK + RuTube)"
        case .vk: return "Только VK Видео"
        case .rutube: return "Только RuTube"
        }
    }
}

@Model
final class MediaModerationRule {
    @Attribute(.unique) var mediaKey: String
    var preferredSourceRaw: String = "auto"
    var customURLString: String? = nil
    var blockedVideoIdsRaw: String = ""
    var updatedAt: Date = Date.now

    init(
        mediaKey: String,
        preferredSourceRaw: String = "auto",
        customURLString: String? = nil,
        blockedVideoIdsRaw: String = "",
        updatedAt: Date = .now
    ) {
        self.mediaKey = mediaKey
        self.preferredSourceRaw = preferredSourceRaw
        self.customURLString = customURLString
        self.blockedVideoIdsRaw = blockedVideoIdsRaw
        self.updatedAt = updatedAt
    }

    var preferredSource: MediaSourcePreference {
        get { MediaSourcePreference(rawValue: preferredSourceRaw) ?? .auto }
        set { preferredSourceRaw = newValue.rawValue }
    }

    var blockedVideoIds: Set<String> {
        Set(
            blockedVideoIdsRaw
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        )
    }

    func addBlockedVideoId(_ id: String) {
        var current = blockedVideoIds
        current.insert(id)
        blockedVideoIdsRaw = current.sorted().joined(separator: ",")
        updatedAt = .now
    }
}

enum ReportReason: String, CaseIterable, Identifiable {
    case wrongVersion = "Другой фильм / другая версия сериала"
    case wrongEpisode = "Не та серия или не тот сезон"
    case reactionOrJunk = "Открылась реакция / обзор / трейлер"
    case playbackError = "Видео не загружается или удалено"
    case other = "Другая проблема"

    var id: String { rawValue }
}

enum VideoLinkConverter {
    static func normalize(input: String) -> (url: URL, isDirect: Bool)? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let withScheme = (trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://"))
            ? trimmed
            : "https://\(trimmed)"

        guard let url = URL(string: withScheme) else { return nil }
        let lower = withScheme.lowercased()

        if lower.contains(".m3u8") || lower.contains(".mp4") {
            return (url, true)
        }

        if lower.contains("vk.com/video") || lower.contains("vkvideo.ru/video") {
            if !lower.contains("video_ext.php"),
               let regex = try? NSRegularExpression(pattern: #"video(-?\d+)_(\d+)"#),
               let match = regex.firstMatch(in: withScheme, range: NSRange(withScheme.startIndex..., in: withScheme)),
               let r1 = Range(match.range(at: 1), in: withScheme),
               let r2 = Range(match.range(at: 2), in: withScheme) {
                let oid = String(withScheme[r1])
                let id = String(withScheme[r2])
                if let embed = URL(string: "https://vk.com/video_ext.php?oid=\(oid)&id=\(id)&hd=2&autoplay=1") {
                    return (embed, false)
                }
            }
        }

        if lower.contains("rutube.ru/video/") {
            if let regex = try? NSRegularExpression(pattern: #"rutube\.ru/video/([a-zA-Z0-9]+)"#),
               let match = regex.firstMatch(in: withScheme, range: NSRange(withScheme.startIndex..., in: withScheme)),
               let r1 = Range(match.range(at: 1), in: withScheme) {
                let videoId = String(withScheme[r1])
                if let embed = URL(string: "https://rutube.ru/play/embed/\(videoId)/?autoplay=1") {
                    return (embed, false)
                }
            }
        }

        return (url, false)
    }
}

struct UserReportPayload: Encodable {
    let mediaTitle: String
    let originalTitle: String
    let year: String
    let isSeries: Bool
    let season: Int
    let episode: Int
    let voiceover: String
    let reason: String
    let comment: String
    let currentSource: String
    let badVideoId: String
    let badVideoTitle: String
    let badVideoURL: String
    let timestamp: String
}

enum ReportService {
    enum ReportError: LocalizedError {
        case notConfigured
        case serverError(Int)

        var errorDescription: String? {
            switch self {
            case .notConfigured:
                return "Отправка репортов пока не настроена в сборке (пустой developerGithubRepo/Token в SourcesConfig.swift)."
            case .serverError(let code):
                return "Ошибка отправки (HTTP \(code))."
            }
        }
    }

    static func sendToGitHub(_ payload: UserReportPayload) async throws -> String {
        let repo = SourcesConfig.developerGithubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = SourcesConfig.developerGithubToken.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !repo.isEmpty, !token.isEmpty,
              let url = URL(string: "https://api.github.com/repos/\(repo)/issues") else {
            throw ReportError.notConfigured
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let jsonData = (try? encoder.encode(payload)) ?? Data()
        let jsonString = String(data: jsonData, encoding: .utf8) ?? "{}"

        let epTag = payload.isSeries ? " С\(payload.season) Э\(payload.episode)" : ""
        let issueTitle = "[Репорт] \(payload.mediaTitle)\(epTag) — \(payload.reason)"
        let issueBody = """
        ### Жалоба пользователя из KinoStream

        * **Тайтл:** \(payload.mediaTitle) (\(payload.originalTitle), \(payload.year))
        * **Серия:** \(payload.isSeries ? "Сезон \(payload.season), Серия \(payload.episode)" : "Фильм")
        * **Озвучка:** \(payload.voiceover)
        * **Причина:** \(payload.reason)
        * **Комментарий:** \(payload.comment.isEmpty ? "—" : payload.comment)
        * **Что открылось:** \(payload.badVideoTitle.isEmpty ? "Ничего" : payload.badVideoTitle) (\(payload.currentSource))
        * **URL:** \(payload.badVideoURL)

        ```json
        \(jsonString)
        ```
        """

        let bodyDict: [String: Any] = [
            "title": issueTitle,
            "body": issueBody,
            "labels": ["user-report"]
        ]

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: bodyDict)

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ReportError.serverError(http.statusCode)
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let number = json["number"] as? Int {
            return "Репорт #\(number) отправлен. Спасибо!"
        }
        return "Репорт отправлен. Спасибо!"
    }
}