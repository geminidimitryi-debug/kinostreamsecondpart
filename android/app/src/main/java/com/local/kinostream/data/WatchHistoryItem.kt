package com.local.kinostream.data

import com.local.kinostream.services.SourcesConfig
import kotlin.math.max

data class WatchHistoryItem(
    val contentKey: String,
    val normalizedMediaKey: String,
    val title: String,
    val originalTitle: String = "",
    val year: String = "—",
    val rating: Double = 7.5,
    val genre: String = "",
    val descriptionText: String = "",
    val posterURLString: String?,
    val backdropURLString: String? = null,
    val isSeries: Boolean,
    val season: Int,
    val episode: Int,
    val lastPositionSeconds: Double,
    val totalDurationSeconds: Double,
    val providerName: String,
    val voiceoverName: String,
    val lastWatchedAt: Long = System.currentTimeMillis()
) {
    val progress: Float
        get() {
            if (totalDurationSeconds <= 0.0) return 0f
            return (lastPositionSeconds / totalDurationSeconds).toFloat().coerceIn(0f, 1f)
        }

    val effectiveBackdropURL: String?
        get() = backdropURLString ?: posterURLString

    val subtitleText: String
        get() {
            val remainingMin = max(1, ((totalDurationSeconds - lastPositionSeconds) / 60.0).toInt())
            return if (isSeries) {
                "С$season Э$episode • осталось $remainingMin мин"
            } else {
                "Осталось $remainingMin мин"
            }
        }

    val formattedTimecode: String
        get() = formatTime(lastPositionSeconds)

    val formattedDuration: String
        get() = formatTime(totalDurationSeconds)

    fun toMediaSearchResult(): MediaSearchResult {
        val fallbackGenre = if (isSeries) {
            if (normalizedMediaKey.startsWith("shiki_")) "аниме" else "сериал"
        } else {
            "фильм"
        }

        return MediaSearchResult(
            id = normalizedMediaKey,
            normalizedKey = normalizedMediaKey,
            providerName = providerName,
            title = title,
            originalTitle = originalTitle.ifEmpty { title },
            year = year,
            rating = rating,
            genre = genre.ifEmpty { fallbackGenre },
            description = descriptionText.ifEmpty { "Продолжение просмотра." },
            isSeries = isSeries,
            posterURL = posterURLString,
            backdropURL = backdropURLString ?: posterURLString,
            pageURL = "https://rutube.ru"
        )
    }

    fun toPlaybackRequest(): PlaybackRequest {
        val media = toMediaSearchResult()
        val directMatch = SourcesConfig.directMovies.firstOrNull { "direct_${it.id}" == normalizedMediaKey }
        val directURL = directMatch?.streamURL

        return PlaybackRequest(
            media = media,
            providerName = providerName,
            voiceoverName = voiceoverName,
            season = season,
            episode = episode,
            episodeTitle = if (isSeries) "Серия $episode" else title,
            streamURL = directURL ?: "https://rutube.ru",
            isDirectStream = directURL != null,
            startTimeSeconds = lastPositionSeconds,
            availableVoiceovers = emptyList(),
            allVoiceovers = emptyList()
        )
    }

    companion object {
        fun formatTime(seconds: Double): String {
            if (!seconds.isFinite() || seconds < 0.0) return "00:00"
            val total = seconds.toInt()
            val hours = total / 3600
            val minutes = (total % 3600) / 60
            val secs = total % 60
            return if (hours > 0) {
                String.format("%d:%02d:%02d", hours, minutes, secs)
            } else {
                String.format("%02d:%02d", minutes, secs)
            }
        }
    }
}
