package com.local.kinostream.data

import java.util.UUID

enum class HomeCategory(val title: String) {
    MOVIES("Фильмы"),
    SERIES("Сериалы"),
    ANIME("Аниме")
}

data class MediaSearchResult(
    val id: String,
    val normalizedKey: String,
    val providerName: String,
    val title: String,
    val originalTitle: String,
    val year: String,
    val rating: Double,
    val genre: String,
    val description: String,
    val isSeries: Boolean,
    val posterURL: String?,
    val backdropURL: String?,
    val pageURL: String
)

data class MediaShelf(
    val id: String,
    val title: String,
    val items: List<MediaSearchResult>
)

data class VoiceoverOption(
    val id: String,
    val name: String,
    val seasons: List<SeasonOption>
)

data class SeasonOption(
    val id: Int,
    val episodes: List<EpisodeOption>
)

data class EpisodeOption(
    val id: Int,
    val title: String,
    val durationMinutes: Int,
    val streamURL: String,
    val isDirectStream: Boolean,
    val previewURL: String? = null
)

data class VoiceoverStreamOption(
    val id: String,
    val name: String,
    val streamURL: String,
    val isDirectStream: Boolean
)

data class SeekCommand(
    val id: String = UUID.randomUUID().toString(),
    val seconds: Double
)

data class PlaybackRequest(
    val id: String = UUID.randomUUID().toString(),
    val media: MediaSearchResult,
    val providerName: String,
    val voiceoverName: String,
    val season: Int,
    val episode: Int,
    val episodeTitle: String,
    val streamURL: String,
    val isDirectStream: Boolean,
    val startTimeSeconds: Double,
    val availableVoiceovers: List<VoiceoverStreamOption>,
    val allVoiceovers: List<VoiceoverOption>
) {
    val contentKey: String
        get() = if (media.isSeries) {
            "${media.normalizedKey}_s${season}_e${episode}"
        } else {
            media.normalizedKey
        }
}
