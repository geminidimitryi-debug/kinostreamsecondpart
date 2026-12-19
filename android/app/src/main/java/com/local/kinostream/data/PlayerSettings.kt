package com.local.kinostream.data

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.local.kinostream.services.SourcesConfig

object PlayerSettings {
    private const val PREFS_NAME = "kinostream_settings"

    private object Keys {
        const val SKIP_INTRO_ENABLED = "kp_skipIntroEnabled"
        const val AUTO_SKIP_INTRO = "kp_autoSkipIntro"
        const val INTRO_DURATION_SECONDS = "kp_introDurationSeconds"
        const val SKIP_OUTRO_ENABLED = "kp_skipOutroEnabled"
        const val AUTO_PLAY_NEXT_EPISODE = "kp_autoPlayNextEpisode"
        const val OUTRO_DURATION_SECONDS = "kp_outroDurationSeconds"
        const val TMDB_API_KEY = "kp_tmdbApiKey"
        const val KINOPOISK_API_KEY = "kp_kinopoiskApiKey"
        const val VK_ACCESS_TOKEN = "kp_vkAccessToken"
        const val KODIK_API_TOKEN = "kp_kodikApiToken"
        const val SHAMELESS_SITE_TEMPLATE = "kp_shamelessSiteTemplate"
        const val DEXTER_SITE_TEMPLATE = "kp_dexterSiteTemplate"
        const val DEFAULT_SOURCE_RAW = "kp_defaultSourceRaw"
        const val PREFERRED_QUALITY = "kp_preferredVideoQuality"
        const val GITHUB_REPO = "kp_githubRepo"
        const val GITHUB_TOKEN = "kp_githubToken"
    }

    private lateinit var prefs: SharedPreferences

    var skipIntroEnabled by mutableStateOf(true)
        private set
    var autoSkipIntro by mutableStateOf(false)
        private set
    var introDurationSeconds by mutableIntStateOf(85)
        private set
    var skipOutroEnabled by mutableStateOf(true)
        private set
    var autoPlayNextEpisode by mutableStateOf(false)
        private set
    var outroDurationSeconds by mutableIntStateOf(90)
        private set
    var tmdbApiKey by mutableStateOf("")
        private set
    var kinopoiskApiKey by mutableStateOf("")
        private set
    var vkAccessToken by mutableStateOf("")
        private set
    var kodikApiToken by mutableStateOf("")
        private set
    var shamelessSiteTemplate by mutableStateOf(SourcesConfig.defaultShamelessSiteTemplate)
        private set
    var dexterSiteTemplate by mutableStateOf(SourcesConfig.defaultDexterSiteTemplate)
        private set
    var defaultSourceRaw by mutableStateOf("auto")
        private set
    var preferredVideoQuality by mutableStateOf("auto")
        private set
    var githubRepo by mutableStateOf("")
        private set
    var githubToken by mutableStateOf("")
        private set

    fun init(context: Context) {
        prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        skipIntroEnabled = prefs.getBoolean(Keys.SKIP_INTRO_ENABLED, true)
        autoSkipIntro = prefs.getBoolean(Keys.AUTO_SKIP_INTRO, false)
        val savedIntro = prefs.getInt(Keys.INTRO_DURATION_SECONDS, 0)
        introDurationSeconds = if (savedIntro > 0) savedIntro else 85
        skipOutroEnabled = prefs.getBoolean(Keys.SKIP_OUTRO_ENABLED, true)
        autoPlayNextEpisode = prefs.getBoolean(Keys.AUTO_PLAY_NEXT_EPISODE, false)
        val savedOutro = prefs.getInt(Keys.OUTRO_DURATION_SECONDS, 0)
        outroDurationSeconds = if (savedOutro > 0) savedOutro else 90
        tmdbApiKey = prefs.getString(Keys.TMDB_API_KEY, "") ?: ""
        kinopoiskApiKey = prefs.getString(Keys.KINOPOISK_API_KEY, "") ?: ""
        vkAccessToken = prefs.getString(Keys.VK_ACCESS_TOKEN, "") ?: ""
        kodikApiToken = prefs.getString(Keys.KODIK_API_TOKEN, "") ?: ""

        val savedShameless = (prefs.getString(Keys.SHAMELESS_SITE_TEMPLATE, "") ?: "").trim()
        shamelessSiteTemplate = savedShameless.ifEmpty { SourcesConfig.defaultShamelessSiteTemplate }

        val savedDexter = (prefs.getString(Keys.DEXTER_SITE_TEMPLATE, "") ?: "").trim()
        dexterSiteTemplate = savedDexter.ifEmpty { SourcesConfig.defaultDexterSiteTemplate }

        defaultSourceRaw = prefs.getString(Keys.DEFAULT_SOURCE_RAW, "auto") ?: "auto"
        preferredVideoQuality = prefs.getString(Keys.PREFERRED_QUALITY, "auto") ?: "auto"
        githubRepo = prefs.getString(Keys.GITHUB_REPO, "") ?: ""
        githubToken = prefs.getString(Keys.GITHUB_TOKEN, "") ?: ""
    }

    var defaultSource: MediaSourcePreference
        get() = MediaSourcePreference.fromRaw(defaultSourceRaw)
        set(value) {
            defaultSourceRaw = value.rawValue
            prefs.edit().putString(Keys.DEFAULT_SOURCE_RAW, value.rawValue).apply()
        }

    fun updateSkipIntroEnabled(value: Boolean) {
        skipIntroEnabled = value
        prefs.edit().putBoolean(Keys.SKIP_INTRO_ENABLED, value).apply()
    }

    fun updateAutoSkipIntro(value: Boolean) {
        autoSkipIntro = value
        prefs.edit().putBoolean(Keys.AUTO_SKIP_INTRO, value).apply()
    }

    fun updateIntroDurationSeconds(value: Int) {
        val clamped = value.coerceIn(15, 180)
        introDurationSeconds = clamped
        prefs.edit().putInt(Keys.INTRO_DURATION_SECONDS, clamped).apply()
    }

    fun updateSkipOutroEnabled(value: Boolean) {
        skipOutroEnabled = value
        prefs.edit().putBoolean(Keys.SKIP_OUTRO_ENABLED, value).apply()
    }

    fun updateAutoPlayNextEpisode(value: Boolean) {
        autoPlayNextEpisode = value
        prefs.edit().putBoolean(Keys.AUTO_PLAY_NEXT_EPISODE, value).apply()
    }

    fun updateOutroDurationSeconds(value: Int) {
        val clamped = value.coerceIn(15, 240)
        outroDurationSeconds = clamped
        prefs.edit().putInt(Keys.OUTRO_DURATION_SECONDS, clamped).apply()
    }

    fun updateTmdbApiKey(value: String) {
        tmdbApiKey = value
        prefs.edit().putString(Keys.TMDB_API_KEY, value).apply()
    }

    fun updateKinopoiskApiKey(value: String) {
        kinopoiskApiKey = value
        prefs.edit().putString(Keys.KINOPOISK_API_KEY, value).apply()
    }

    fun updateVkAccessToken(value: String) {
        vkAccessToken = value
        prefs.edit().putString(Keys.VK_ACCESS_TOKEN, value).apply()
    }

    fun updateKodikApiToken(value: String) {
        kodikApiToken = value
        prefs.edit().putString(Keys.KODIK_API_TOKEN, value).apply()
    }

    fun updateShamelessSiteTemplate(value: String) {
        shamelessSiteTemplate = value
        prefs.edit().putString(Keys.SHAMELESS_SITE_TEMPLATE, value).apply()
    }

    fun updateDexterSiteTemplate(value: String) {
        dexterSiteTemplate = value
        prefs.edit().putString(Keys.DEXTER_SITE_TEMPLATE, value).apply()
    }

    fun updatePreferredVideoQuality(value: String) {
        preferredVideoQuality = value
        prefs.edit().putString(Keys.PREFERRED_QUALITY, value).apply()
    }

    val effectiveTMDBKey: String
        get() = tmdbApiKey.trim().ifEmpty { SourcesConfig.tmdbApiKey.trim() }

    val effectiveKinopoiskKey: String
        get() = kinopoiskApiKey.trim()

    val effectiveVKToken: String
        get() = vkAccessToken.trim().ifEmpty { SourcesConfig.vkAccessToken.trim() }

    val effectiveKodikToken: String
        get() = kodikApiToken.trim().ifEmpty { SourcesConfig.kodikApiToken.trim() }
}
