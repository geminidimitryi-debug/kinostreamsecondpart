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
    val urlTemplate: String,
    val requireSeries: Boolean = false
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
        "https://api.nextembed.ws/embed/kp/277537?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultHarryPotterHboSiteTemplate =
        "https://api.nextembed.ws/embed/kp/4324441?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultSlovoPatsanaSiteTemplate =
        "https://api.nextembed.ws/embed/kp/5304403?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultKuhnyaSiteTemplate =
        "https://api.nextembed.ws/embed/kp/687595?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultKuhnyaHotelSiteTemplate =
        "https://api.nextembed.ws/embed/kp/1291108?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultHotelEleonSiteTemplate =
        "https://api.nextembed.ws/embed/kp/988784?theme=2&season={season}&episode={episode}&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultObitelTmySiteTemplate =
        "https://api.nextembed.ws/embed/kp/1063128?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultIllusion1SiteTemplate =
        "https://api.nextembed.ws/embed/kp/522892?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"

    const val defaultIllusion2SiteTemplate =
        "https://api.nextembed.ws/embed/kp/786958?theme=2&sharing=false&fullscreenTitleOnly=true&noPreview=true"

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
            keywords = listOf("гарри поттер", "harry potter"),
            excludedKeywords = listOf(
                "2001", "2002", "2004", "2005", "2007", "2009", "2010", "2011",
                "тайная комната", "узник азкабана", "кубок огня", "орден феникса",
                "принц-полукровка", "дары смерти", "20 лет спустя", "возвращение в хогвартс",
                "chamber of secrets", "prisoner of azkaban", "goblet of fire",
                "order of the phoenix", "half-blood prince", "deathly hallows",
                "турнир факультетов", "wizards of baking"
            ),
            siteName = "Гарри Поттер HBO (онлайн)",
            urlTemplate = defaultHarryPotterHboSiteTemplate,
            requireSeries = true
        ),
        TitleSiteOverride(
            keywords = listOf(
                "слово пацана", "кровь на асфальте", "слово мальчика",
                "the boy's word", "blood on the asphalt", "slovo patsana"
            ),
            siteName = "Слово пацана (онлайн)",
            urlTemplate = defaultSlovoPatsanaSiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("кухня. война за отель", "война за отель"),
            siteName = "Кухня: Война за отель (онлайн)",
            urlTemplate = defaultKuhnyaHotelSiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("кухня", "kuhnya"),
            excludedKeywords = listOf("война за отель", "последняя битва", "в париже", "адская", "дьявольская", "мама"),
            siteName = "Кухня (онлайн)",
            urlTemplate = defaultKuhnyaSiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("отель элеон", "hotel eleon"),
            siteName = "Отель Элеон (онлайн)",
            urlTemplate = defaultHotelEleonSiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("обитель тьмы"),
            siteName = "Обитель тьмы (онлайн)",
            urlTemplate = defaultObitelTmySiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("иллюзия обмана 2", "now you see me 2"),
            siteName = "Иллюзия обмана 2 (онлайн)",
            urlTemplate = defaultIllusion2SiteTemplate
        ),
        TitleSiteOverride(
            keywords = listOf("иллюзия обмана", "now you see me"),
            excludedKeywords = listOf("2", "3", "обзор", "трейлер"),
            siteName = "Иллюзия обмана (онлайн)",
            urlTemplate = defaultIllusion1SiteTemplate
        )
    )

    val directMovies: List<DirectLegalMovie> = emptyList()
}
