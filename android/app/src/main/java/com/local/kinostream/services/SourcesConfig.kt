package com.local.kinostream.services

enum class MediaCategory {
    MOVIE,
    SERIES,
    ANIME
}

data class DirectLegalMovie(
    val id: String,
    val title: String,
    val year: String,
    val rating: Double,
    val genre: String,
    val description: String,
    val posterURL: String,
    val streamURL: String,
    val voiceoverName: String
)

data class TitleSiteOverride(
    val keywords: List<String>,
    val excludedKeywords: List<String> = emptyList(),
    val siteName: String,
    val urlTemplate: String
)

object SourcesConfig {
    const val tmdbApiKey: String = ""
    const val vkAccessToken: String = ""
    const val kodikApiToken: String = ""
    const val developerGithubRepo: String = ""
    const val developerGithubToken: String = ""

    const val defaultShamelessSiteTemplate =
        "https://shameless-series.ru/{season}-sezon-{episode}-seriya"

    const val defaultDexterSiteTemplate =
        "https://api.datavex.ws/embed/kp/277537?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultSlovoPatsanaSiteTemplate =
        "https://api.datavex.ws/embed/kp/5304403?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    val dexterExcludedKeywords = listOf(
        "первородный", "original sin", "new blood", "новая кровь", "воскрешение", "resurrection"
    )

    val titleSiteOverrides: List<TitleSiteOverride> = listOf(
        TitleSiteOverride(
            keywords = listOf("бесстыжие", "shameless"),
            siteName = "Сайт Бесстыжие",
            urlTemplate = defaultShamelessSiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("декстер", "dexter"),
            excludedKeywords = dexterExcludedKeywords,
            siteName = "Сайт Декстер",
            urlTemplate = defaultDexterSiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf(
                "слово пацана", "кровь на асфальте", "слово мальчика",
                "the boy's word", "blood on the asphalt", "slovo patsana"
            ),
            siteName = "Слово пацана (онлайн)",
            urlTemplate = defaultSlovoPatsanaSiteTemplate
        )
    )

    val directMovies: List<DirectLegalMovie> = emptyList()
}
