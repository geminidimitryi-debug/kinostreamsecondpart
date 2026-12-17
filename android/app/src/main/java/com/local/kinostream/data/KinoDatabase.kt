package com.local.kinostream.data

import android.content.ContentValues
import android.content.Context
import android.content.SharedPreferences
import android.database.sqlite.SQLiteDatabase
import android.database.sqlite.SQLiteOpenHelper
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

object KinoDatabase {
    private const val DB_NAME = "kinostream.db"
    private const val DB_VERSION = 1

    private const val TABLE_HISTORY = "watch_history"
    private const val TABLE_RULES = "moderation_rules"

    private lateinit var helper: DBHelper

    private val _history = MutableStateFlow<List<WatchHistoryItem>>(emptyList())
    val history: StateFlow<List<WatchHistoryItem>> = _history.asStateFlow()

    private val _rules = MutableStateFlow<List<MediaModerationRule>>(emptyList())
    val rules: StateFlow<List<MediaModerationRule>> = _rules.asStateFlow()

    fun init(context: Context) {
        if (::helper.isInitialized) return
        helper = DBHelper(context.applicationContext)
        reloadAll()
    }

    @Synchronized
    private fun reloadAll() {
        _history.value = queryHistory()
        _rules.value = queryRules()
    }

    private fun queryHistory(): List<WatchHistoryItem> {
        val db = helper.readableDatabase
        val list = mutableListOf<WatchHistoryItem>()
        db.query(
            TABLE_HISTORY,
            null,
            null,
            null,
            null,
            null,
            "last_watched_at DESC"
        ).use { c ->
            while (c.moveToNext()) {
                list.add(
                    WatchHistoryItem(
                        contentKey = c.getString(c.getColumnIndexOrThrow("content_key")),
                        normalizedMediaKey = c.getString(c.getColumnIndexOrThrow("normalized_media_key")),
                        title = c.getString(c.getColumnIndexOrThrow("title")),
                        originalTitle = c.getString(c.getColumnIndexOrThrow("original_title")),
                        year = c.getString(c.getColumnIndexOrThrow("year")),
                        rating = c.getDouble(c.getColumnIndexOrThrow("rating")),
                        genre = c.getString(c.getColumnIndexOrThrow("genre")),
                        descriptionText = c.getString(c.getColumnIndexOrThrow("description_text")),
                        posterURLString = c.getString(c.getColumnIndexOrThrow("poster_url")),
                        backdropURLString = c.getString(c.getColumnIndexOrThrow("backdrop_url")),
                        isSeries = c.getInt(c.getColumnIndexOrThrow("is_series")) == 1,
                        season = c.getInt(c.getColumnIndexOrThrow("season")),
                        episode = c.getInt(c.getColumnIndexOrThrow("episode")),
                        lastPositionSeconds = c.getDouble(c.getColumnIndexOrThrow("last_position_seconds")),
                        totalDurationSeconds = c.getDouble(c.getColumnIndexOrThrow("total_duration_seconds")),
                        providerName = c.getString(c.getColumnIndexOrThrow("provider_name")),
                        voiceoverName = c.getString(c.getColumnIndexOrThrow("voiceover_name")),
                        lastWatchedAt = c.getLong(c.getColumnIndexOrThrow("last_watched_at"))
                    )
                )
            }
        }
        return list
    }

    private fun queryRules(): List<MediaModerationRule> {
        val db = helper.readableDatabase
        val list = mutableListOf<MediaModerationRule>()
        db.query(TABLE_RULES, null, null, null, null, null, null).use { c ->
            while (c.moveToNext()) {
                list.add(
                    MediaModerationRule(
                        mediaKey = c.getString(c.getColumnIndexOrThrow("media_key")),
                        preferredSourceRaw = c.getString(c.getColumnIndexOrThrow("preferred_source_raw")),
                        customURLString = c.getString(c.getColumnIndexOrThrow("custom_url_string")),
                        blockedVideoIdsRaw = c.getString(c.getColumnIndexOrThrow("blocked_video_ids_raw")),
                        updatedAt = c.getLong(c.getColumnIndexOrThrow("updated_at"))
                    )
                )
            }
        }
        return list
    }

    @Synchronized
    fun upsertHistory(item: WatchHistoryItem) {
        val db = helper.writableDatabase
        val cv = ContentValues().apply {
            put("content_key", item.contentKey)
            put("normalized_media_key", item.normalizedMediaKey)
            put("title", item.title)
            put("original_title", item.originalTitle)
            put("year", item.year)
            put("rating", item.rating)
            put("genre", item.genre)
            put("description_text", item.descriptionText)
            put("poster_url", item.posterURLString)
            put("backdrop_url", item.backdropURLString)
            put("is_series", if (item.isSeries) 1 else 0)
            put("season", item.season)
            put("episode", item.episode)
            put("last_position_seconds", item.lastPositionSeconds)
            put("total_duration_seconds", item.totalDurationSeconds)
            put("provider_name", item.providerName)
            put("voiceover_name", item.voiceoverName)
            put("last_watched_at", item.lastWatchedAt)
        }
        db.insertWithOnConflict(TABLE_HISTORY, null, cv, SQLiteDatabase.CONFLICT_REPLACE)
        _history.value = queryHistory()
    }

    @Synchronized
    fun deleteHistory(contentKey: String) {
        helper.writableDatabase.delete(TABLE_HISTORY, "content_key = ?", arrayOf(contentKey))
        _history.value = queryHistory()
    }

    @Synchronized
    fun getRule(mediaKey: String): MediaModerationRule? =
        _rules.value.firstOrNull { it.mediaKey == mediaKey }

    @Synchronized
    fun getOrCreateRule(mediaKey: String): MediaModerationRule {
        val existing = getRule(mediaKey)
        if (existing != null) return existing
        val created = MediaModerationRule(mediaKey = mediaKey)
        saveRule(created)
        return created
    }

    @Synchronized
    fun saveRule(rule: MediaModerationRule) {
        val db = helper.writableDatabase
        val cv = ContentValues().apply {
            put("media_key", rule.mediaKey)
            put("preferred_source_raw", rule.preferredSourceRaw)
            put("custom_url_string", rule.customURLString)
            put("blocked_video_ids_raw", rule.blockedVideoIdsRaw)
            put("updated_at", rule.updatedAt)
        }
        db.insertWithOnConflict(TABLE_RULES, null, cv, SQLiteDatabase.CONFLICT_REPLACE)
        _rules.value = queryRules()
    }

    private class DBHelper(context: Context) : SQLiteOpenHelper(context, DB_NAME, null, DB_VERSION) {
        override fun onCreate(db: SQLiteDatabase) {
            db.execSQL(
                """
                CREATE TABLE $TABLE_HISTORY (
                    content_key TEXT PRIMARY KEY,
                    normalized_media_key TEXT NOT NULL,
                    title TEXT NOT NULL,
                    original_title TEXT NOT NULL,
                    year TEXT NOT NULL,
                    rating REAL NOT NULL,
                    genre TEXT NOT NULL,
                    description_text TEXT NOT NULL,
                    poster_url TEXT,
                    backdrop_url TEXT,
                    is_series INTEGER NOT NULL,
                    season INTEGER NOT NULL,
                    episode INTEGER NOT NULL,
                    last_position_seconds REAL NOT NULL,
                    total_duration_seconds REAL NOT NULL,
                    provider_name TEXT NOT NULL,
                    voiceover_name TEXT NOT NULL,
                    last_watched_at INTEGER NOT NULL
                )
                """.trimIndent()
            )
            db.execSQL(
                """
                CREATE TABLE $TABLE_RULES (
                    media_key TEXT PRIMARY KEY,
                    preferred_source_raw TEXT NOT NULL,
                    custom_url_string TEXT,
                    blocked_video_ids_raw TEXT NOT NULL,
                    updated_at INTEGER NOT NULL
                )
                """.trimIndent()
            )
        }

        override fun onUpgrade(db: SQLiteDatabase, oldVersion: Int, newVersion: Int) = Unit
    }
}

object SearchHistoryStore {
    private const val PREFS_NAME = "kinostream_search_history"
    private const val KEY = "kp_search_history_v1"
    private const val MAX_ITEMS = 15

    private lateinit var prefs: SharedPreferences

    fun init(context: Context) {
        prefs = context.applicationContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    }

    fun load(): List<String> {
        val raw = prefs.getString(KEY, "") ?: ""
        if (raw.isEmpty()) return emptyList()
        return raw.split("\u001F").filter { it.isNotEmpty() }
    }

    fun add(query: String): List<String> {
        val clean = query.trim()
        if (clean.length < 2) return load()
        val current = load().filterNot { it.equals(clean, ignoreCase = true) }.toMutableList()
        current.add(0, clean)
        val trimmed = current.take(MAX_ITEMS)
        prefs.edit().putString(KEY, trimmed.joinToString("\u001F")).apply()
        return trimmed
    }

    fun remove(query: String): List<String> {
        val updated = load().filter { it != query }
        prefs.edit().putString(KEY, updated.joinToString("\u001F")).apply()
        return updated
    }

    fun clear() {
        prefs.edit().remove(KEY).apply()
    }
}
