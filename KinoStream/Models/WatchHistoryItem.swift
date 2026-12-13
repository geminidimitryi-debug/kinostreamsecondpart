import Foundation
import SwiftData

@Model
final class WatchHistoryItem {
    @Attribute(.unique) var contentKey: String
    var normalizedMediaKey: String
    var title: String
    var originalTitle: String = ""
    var year: String = "—"
    var rating: Double = 7.5
    var genre: String = ""
    var descriptionText: String = ""
    var posterURLString: String?
    var backdropURLString: String? = nil
    var isSeries: Bool
    var season: Int
    var episode: Int
    var lastPositionSeconds: Double
    var totalDurationSeconds: Double
    var providerName: String
    var voiceoverName: String
    var lastWatchedAt: Date

    init(
        contentKey: String,
        normalizedMediaKey: String,
        title: String,
        originalTitle: String = "",
        year: String = "—",
        rating: Double = 7.5,
        genre: String = "",
        descriptionText: String = "",
        posterURLString: String?,
        backdropURLString: String? = nil,
        isSeries: Bool,
        season: Int,
        episode: Int,
        lastPositionSeconds: Double,
        totalDurationSeconds: Double,
        providerName: String,
        voiceoverName: String,
        lastWatchedAt: Date = .now
    ) {
        self.contentKey = contentKey
        self.normalizedMediaKey = normalizedMediaKey
        self.title = title
        self.originalTitle = originalTitle.isEmpty ? title : originalTitle
        self.year = year
        self.rating = rating
        self.genre = genre
        self.descriptionText = descriptionText
        self.posterURLString = posterURLString
        self.backdropURLString = backdropURLString ?? posterURLString
        self.isSeries = isSeries
        self.season = season
        self.episode = episode
        self.lastPositionSeconds = lastPositionSeconds
        self.totalDurationSeconds = totalDurationSeconds
        self.providerName = providerName
        self.voiceoverName = voiceoverName
        self.lastWatchedAt = lastWatchedAt
    }

    var progress: Double {
        guard totalDurationSeconds > 0 else { return 0 }
        return min(max(lastPositionSeconds / totalDurationSeconds, 0), 1)
    }

    var posterURL: URL? {
        posterURLString.flatMap { URL(string: $0) }
    }

    var backdropURL: URL? {
        (backdropURLString ?? posterURLString).flatMap { URL(string: $0) }
    }

    var subtitleText: String {
        let remainingMin = max(1, Int((totalDurationSeconds - lastPositionSeconds) / 60))
        if isSeries {
            return "С\(season) Э\(episode) • осталось \(remainingMin) мин"
        } else {
            return "Осталось \(remainingMin) мин"
        }
    }

    var formattedTimecode: String {
        Self.formatTime(lastPositionSeconds)
    }

    var formattedDuration: String {
        Self.formatTime(totalDurationSeconds)
    }

    private static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    func toMediaSearchResult() -> MediaSearchResult {
        let fallbackGenre = isSeries
            ? (normalizedMediaKey.hasPrefix("shiki_") ? "аниме" : "сериал")
            : "фильм"

        return MediaSearchResult(
            id: normalizedMediaKey,
            normalizedKey: normalizedMediaKey,
            providerName: providerName,
            title: title,
            originalTitle: originalTitle.isEmpty ? title : originalTitle,
            year: year,
            rating: rating,
            genre: genre.isEmpty ? fallbackGenre : genre,
            description: descriptionText.isEmpty ? "Продолжение просмотра." : descriptionText,
            isSeries: isSeries,
            posterURL: posterURL,
            backdropURL: backdropURL,
            pageURL: URL(string: "https://rutube.ru")!
        )
    }

    /// Создаёт запрос для немедленного запуска плеера на сохранённой секунде и озвучке
    func toPlaybackRequest() -> PlaybackRequest {
        let media = toMediaSearchResult()
        let directMatch = SourcesConfig.directMovies.first(where: { "direct_\($0.id)" == normalizedMediaKey })
        let directURL = directMatch.flatMap { URL(string: $0.streamURL) }
        let isDirect = directURL != nil

        return PlaybackRequest(
            media: media,
            providerName: providerName,
            voiceoverName: voiceoverName,
            season: season,
            episode: episode,
            episodeTitle: isSeries ? "Серия \(episode)" : title,
            streamURL: directURL ?? URL(string: "https://rutube.ru")!,
            isDirectStream: isDirect,
            startTimeSeconds: lastPositionSeconds,
            availableVoiceovers: [],
            allVoiceovers: []
        )
    }
}