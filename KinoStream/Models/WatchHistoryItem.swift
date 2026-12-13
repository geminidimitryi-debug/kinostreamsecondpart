import Foundation
import SwiftData

@Model
final class WatchHistoryItem {
    @Attribute(.unique) var contentKey: String
    var normalizedMediaKey: String
    var title: String
    var posterURLString: String?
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
        posterURLString: String?,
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
        self.posterURLString = posterURLString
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

    var subtitleText: String {
        let remainingMin = max(1, Int((totalDurationSeconds - lastPositionSeconds) / 60))
        if isSeries {
            return "С\(season) Э\(episode) • осталось \(remainingMin) мин"
        } else {
            return "Осталось \(remainingMin) мин"
        }
    }

    var formattedTimecode: String {
        let total = Int(lastPositionSeconds)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}