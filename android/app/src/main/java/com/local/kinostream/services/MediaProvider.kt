package com.local.kinostream.services

import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.local.kinostream.data.EpisodeOption
import com.local.kinostream.data.HomeCategory
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.MediaSearchResult
import com.local.kinostream.data.MediaShelf
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.SeasonOption
import com.local.kinostream.data.VoiceoverOption
import com.local.kinostream.data.optCleanString
import com.local.kinostream.data.optNullableString
import com.local.kinostream.data.optSafeDouble
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.coroutines.withContext
import okhttp3.Request
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit
import kotlin.math.max

object SearchAggregator {
    var results by mutableStateOf<List<MediaSearchResult>>(emptyList())
    var featuredItems by mutableStateOf<List<MediaSearchResult>>(emptyList())
    var isSearching by mutableStateOf(false)

    var movieShelves by mutableStateOf<List<MediaShelf>>(emptyList())
    var seriesShelves by mutableStateOf<List<MediaShelf>>(emptyList())
    var animeShelves by mutableStateOf<List<MediaShelf>>(emptyList())
    var loadingCategories by mutableStateOf<Set<HomeCategory>>(emptySet())

    private val animeEpisodeCounts = ConcurrentHashMap<String, Int>()
    private val aggregatorScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var searchGeneration = 0

    private val kpKey: String get() = PlayerSettings.effectiveKinopoiskKey
    private val tmdbKey: String get() = PlayerSettings.effectiveTMDBKey

    fun shelves(forCategory: HomeCategory): List<MediaShelf> = when (forCategory) {
        HomeCategory.MOVIES -> movieShelves
        HomeCategory.SERIES -> seriesShelves
        HomeCategory.ANIME -> animeShelves
    }

    fun isLoading(category: HomeCategory): Boolean = loadingCategories.contains(category)

    suspend fun reloadAllCategories() {
        withContext(Dispatchers.Main) {
            movieShelves = emptyList()
            seriesShelves = emptyList()
            animeShelves = emptyList()
            featuredItems = emptyList()
        }
        loadHomeCategory(HomeCategory.MOVIES)
    }

    suspend fun loadHomeCategory(category: HomeCategory, force: Boolean = false) {
        val shouldStart = withContext(Dispatchers.Main) {
            if ((!force && shelves(category).isNotEmpty()) || loadingCategories.contains(category)) {
                false
            } else {
                loadingCategories = loadingCategories + category
                true
            }
        }
        if (!shouldStart) return

        aggregatorScope.launch {
            try {
                when (category) {
                    HomeCategory.MOVIES -> {
                        val loaded = loadMovieShelves()
                        withContext(Dispatchers.Main) {
                            movieShelves = loaded
                            if (featuredItems.isEmpty() && loaded.isNotEmpty()) {
                                featuredItems = loaded.first().items
                            }
                        }
                    }
                    HomeCategory.SERIES -> {
                        if (kpKey.isEmpty() && tmdbKey.isEmpty()) {
                            val builtIn = BuiltInSeriesCatalog.shelves()
                            withContext(Dispatchers.Main) {
                                seriesShelves = builtIn
                            }
                            val extra = loadSeriesShelves()
                            if (extra.isNotEmpty()) {
                                withContext(Dispatchers.Main) {
                                    seriesShelves = extra
                                }
                            }
                        } else {
                            val loaded = loadSeriesShelves()
                            withContext(Dispatchers.Main) {
                                seriesShelves = loaded
                            }
                        }
                    }
                    HomeCategory.ANIME -> {
                        val (loaded, epCounts) = loadAnimeShelves()
                        animeEpisodeCounts.putAll(epCounts)
                        withContext(Dispatchers.Main) {
                            animeShelves = loaded
                        }
                    }
                }
            } finally {
                withContext(Dispatchers.Main) {
                    loadingCategories = loadingCategories - category
                }
            }
        }.join()
    }

    private suspend fun loadMovieShelves(): List<MediaShelf> = withContext(Dispatchers.IO) {
        if (kpKey.isNotEmpty()) {
            val specs = listOf(
                Triple("kp_m_top", "Лучшие фильмы", "TOP_250_MOVIES"),
                Triple("kp_m_pop", "Популярные фильмы", "TOP_POPULAR_MOVIES"),
                Triple("kp_m_com", "Комиксы и блокбастеры", "COMICS_THEME"),
                Triple("kp_m_fam", "Семейные", "FAMILY")
            )
            val kpShelves = specs.mapNotNull { (id, title, type) ->
                val items = runCatching { KinopoiskClient.fetchCollection(type, kpKey) }.getOrDefault(emptyList())
                if (items.isNotEmpty()) MediaShelf(id, title, items) else null
            }
            if (kpShelves.isNotEmpty()) {
                return@withContext kpShelves + BuiltInMoviesCatalog.russianCollectionShelves
            }
        }

        if (tmdbKey.isNotEmpty()) {
            val specs = listOf(
                Triple("m_top", "Лучшие фильмы", null),
                Triple("m_scifi", "Фантастика", 878),
                Triple("m_action", "Боевики", 28),
                Triple("m_comedy", "Комедии", 35),
                Triple("m_thriller", "Триллеры и драмы", 53)
            )
            val tmdbShelves = fetchTMDBShelves("movie", specs)
            if (tmdbShelves.isNotEmpty()) {
                return@withContext tmdbShelves + BuiltInMoviesCatalog.russianCollectionShelves
            }
        }

        BuiltInMoviesCatalog.shelves(BuiltInMoviesCatalog.allMovies)
    }

    private suspend fun loadSeriesShelves(): List<MediaShelf> = withContext(Dispatchers.IO) {
        if (kpKey.isNotEmpty()) {
            val specs = listOf(
                Triple("kp_s_pop", "Популярные сериалы", "POPULAR_SERIES"),
                Triple("kp_s_top", "Топ 250 сериалов", "TOP_250_TV_SHOWS")
            )
            val kpShelves = specs.mapNotNull { (id, title, type) ->
                val items = runCatching { KinopoiskClient.fetchCollection(type, kpKey) }.getOrDefault(emptyList())
                if (items.isNotEmpty()) MediaShelf(id, title, items) else null
            }
            if (kpShelves.isNotEmpty()) return@withContext kpShelves
        }

        if (tmdbKey.isNotEmpty()) {
            val specs = listOf(
                Triple("s_pop", "Популярные сериалы", null),
                Triple("s_crime", "Криминал", 80),
                Triple("s_drama", "Драмы", 18),
                Triple("s_scifi", "Фантастика и фэнтези", 10765),
                Triple("s_comedy", "Комедии", 35)
            )
            val tmdbShelves = fetchTMDBShelves("tv", specs)
            if (tmdbShelves.isNotEmpty()) return@withContext tmdbShelves
        }

        // Только проверенный встроенный каталог: у каждого сериала есть точный Kinopoisk ID,
        // поэтому любой сериал с главного экрана гарантированно запускается через прямой HLS-источник
        // (TVMaze-сериалы без KP ID уходили в поиск RuTube и часто не находились).
        BuiltInSeriesCatalog.shelves()
    }

    private suspend fun loadAnimeShelves(): Pair<List<MediaShelf>, Map<String, Int>> = withContext(Dispatchers.IO) {
        val bestAnimeQueries = listOf(
            "Обещанный Неверленд", "Стальной алхимик", "Хантер х Хантер",
            "Магическая битва", "Клинок, рассекающий демонов", "Блич",
            "Код Гиас", "Врата Штейна", "Токийский Гуль", "Ванпанчмен",
            "Невероятные приключения ДжоДжо", "Провожающая в последний путь Фрирен",
            "Поднятие уровня в одиночку", "Сага о Винланде", "Моб Психо 100",
            "Доктор Стоун", "Виолетта Эвергарден", "Киберпанк: Бегущие по краю"
        )
        val sportsAnimeQueries = listOf(
            "Волейбол", "Аой Ашито",
            "Скейт: Бесконечность", "Мегалобокс", "Медалистка",
            "Принц страйда", "Бакуман"
        )

        coroutineScope {
            val latestDeferred = async {
                runCatching { AniLibriaCatalogClient.fetchLatestAndPopular() }
                    .getOrDefault(emptyList<MediaSearchResult>() to emptyMap())
            }
            val bestDeferred = async { AniLibriaCatalogClient.fetchCurated(bestAnimeQueries) }
            val sportsDeferred = async { AniLibriaCatalogClient.fetchCurated(sportsAnimeQueries) }

            val (latestItems, latestCounts) = latestDeferred.await()
            val (bestItemsRaw, bestCounts) = bestDeferred.await()
            val (sportsItems, sportsCounts) = sportsDeferred.await()

            val bestItems = bestItemsRaw.distinctBy { it.normalizedKey }

            val counts = mutableMapOf<String, Int>()
            counts.putAll(BuiltInAnimeCatalog.episodeCounts)
            counts.putAll(latestCounts)
            counts.putAll(sportsCounts)
            counts.putAll(bestCounts)

            val uniquePool = (bestItems + latestItems).distinctBy { it.normalizedKey }
            val shelves = mutableListOf<MediaShelf>()
            if (bestItems.isNotEmpty()) shelves.add(MediaShelf("a_best", "Лучшие аниме", bestItems))
            if (sportsItems.isNotEmpty()) shelves.add(MediaShelf("a_sports", "Спортивные аниме", sportsItems))

            val genreSpecs = listOf(
                Triple("a_action", "Экшен и приключения", listOf("экшен", "приключения", "сёнэн")),
                Triple("a_fantasy", "Фэнтези и исекай", listOf("фэнтези", "магия", "исэкай")),
                Triple("a_comedy", "Комедия и романтика", listOf("комедия", "повседневность", "романтика")),
                Triple("a_new", "Свежие релизы", emptyList())
            )

            for ((id, title, matchGenres) in genreSpecs) {
                val filtered = if (matchGenres.isEmpty()) {
                    latestItems.take(16)
                } else {
                    uniquePool.filter { item ->
                        matchGenres.any { item.genre.contains(it, ignoreCase = true) }
                    }.take(16)
                }
                if (filtered.isNotEmpty()) shelves.add(MediaShelf(id, title, filtered))
            }

            if (shelves.isEmpty()) {
                return@coroutineScope BuiltInAnimeCatalog.shelves() to BuiltInAnimeCatalog.episodeCounts
            }

            shelves to counts
        }
    }

    private suspend fun fetchTMDBShelves(
        mediaType: String,
        specs: List<Triple<String, String, Int?>>
    ): List<MediaShelf> = coroutineScope {
        val key = tmdbKey
        specs.mapIndexed { idx, (id, title, genreId) ->
            async {
                val items = runCatching { TMDBClient.discover(mediaType, genreId, key) }.getOrDefault(emptyList())
                idx to if (items.isNotEmpty()) MediaShelf(id, title, items) else null
            }
        }.awaitAll().sortedBy { it.first }.mapNotNull { it.second }
    }

    suspend fun searchAll(query: String) {
        val trimmed = query.trim()
        if (trimmed.isEmpty()) {
            withContext(Dispatchers.Main) {
                results = emptyList()
                isSearching = false
            }
            return
        }

        val currentGen = withContext(Dispatchers.Main) {
            searchGeneration += 1
            isSearching = true
            searchGeneration
        }

        val expanded = SearchQueryHelper.expand(trimmed)
        val primaryQuery = expanded.primary
        val allTerms = expanded.allSearchTerms

        val localPool = SourcesConfig.directMovies.map { it.toMediaSearchResult() } +
            movieShelves.flatMap { it.items } +
            BuiltInMoviesCatalog.allMovies +
            BuiltInSeriesCatalog.allSeries +
            BuiltInAnimeCatalog.allAnime +
            seriesShelves.flatMap { it.items } +
            animeShelves.flatMap { it.items }

        val uniqueInstant = localPool
            .filter { SearchQueryHelper.matchesLocal(it, allTerms) }
            .distinctBy { it.normalizedKey }

        withContext(Dispatchers.Main) {
            if (currentGen == searchGeneration) {
                results = uniqueInstant
            }
        }

        val found = uniqueInstant.toMutableList()
        val currentKPKey = kpKey
        val currentTMDBKey = tmdbKey

        withContext(Dispatchers.IO) {
            coroutineScope {
                val tasks = mutableListOf<kotlinx.coroutines.Deferred<Pair<List<MediaSearchResult>, Map<String, Int>>>>()

                for (term in expanded.animeTerms) {
                    tasks.add(async {
                        runCatching { AniLibriaCatalogClient.search(term) }.getOrDefault(emptyList<MediaSearchResult>() to emptyMap())
                    })
                }
                tasks.add(async {
                    MoviePosterResolver.searchMovies(primaryQuery, 15) to emptyMap()
                })
                if (currentKPKey.isNotEmpty()) {
                    tasks.add(async {
                        runCatching { KinopoiskClient.search(primaryQuery, currentKPKey) }.getOrDefault(emptyList()) to emptyMap()
                    })
                }
                if (currentTMDBKey.isNotEmpty()) {
                    tasks.add(async {
                        runCatching { TMDBClient.search(primaryQuery, currentTMDBKey) }.getOrDefault(emptyList()) to emptyMap()
                    })
                }
                if (currentKPKey.isEmpty()) {
                    tasks.add(async {
                        runCatching { TVMazeClient.searchRussianFriendly(primaryQuery) }.getOrDefault(emptyList()) to emptyMap()
                    })
                }

                for (t in tasks) {
                    val (batch, epCounts) = t.await()
                    found.addAll(batch)
                    animeEpisodeCounts.putAll(epCounts)
                }
            }
        }

        withContext(Dispatchers.Main) {
            if (currentGen == searchGeneration) {
                results = found.distinctBy { it.normalizedKey }
                isSearching = false
            }
        }
    }

    suspend fun fetchVoiceovers(item: MediaSearchResult): List<VoiceoverOption> {
        val direct = SourcesConfig.directMovies.firstOrNull { "direct_${it.id}" == item.normalizedKey }
        if (direct != null) {
            return listOf(
                VoiceoverOption(
                    id = "direct_${direct.id}",
                    name = direct.voiceoverName,
                    seasons = listOf(
                        SeasonOption(
                            id = 1,
                            episodes = listOf(
                                EpisodeOption(
                                    id = 1,
                                    title = direct.title,
                                    durationMinutes = 90,
                                    streamURL = direct.streamURL,
                                    isDirectStream = true,
                                    previewURL = item.backdropURL ?: item.posterURL
                                )
                            )
                        )
                    )
                )
            )
        }

        val rawSeasons = loadSeasonsStructure(item)
        val isAnime = item.normalizedKey.startsWith("anilibria_") ||
            item.normalizedKey.startsWith("shiki_") ||
            item.normalizedKey.startsWith("builtin_a") ||
            item.genre.lowercase().contains("аниме")

        val voiceoverNames = if (isAnime) {
            listOf("AniLibria (Нативный HLS)", "AniDub", "Студийная Банда", "Dream Cast", "JAM", "Субтитры")
        } else {
            listOf("Дубляж", "Русская озвучка", "Субтитры", "Оригинал")
        }

        val placeholderURL = "https://rutube.ru"
        return voiceoverNames.map { voName ->
            val seasons = rawSeasons.map { seasonData ->
                val episodes = seasonData.episodes.map { ep ->
                    EpisodeOption(
                        id = ep.number,
                        title = ep.title,
                        durationMinutes = ep.duration,
                        streamURL = ep.directURL ?: placeholderURL,
                        isDirectStream = ep.directURL != null,
                        previewURL = ep.previewURL
                    )
                }
                SeasonOption(id = seasonData.seasonNumber, episodes = episodes)
            }
            VoiceoverOption(id = "auto_$voName", name = voName, seasons = seasons)
        }
    }

    private data class RawEpisodeInfo(
        val number: Int,
        val title: String,
        val duration: Int,
        val previewURL: String?,
        val directURL: String? = null
    )

    private data class RawSeasonData(
        val seasonNumber: Int,
        val episodes: List<RawEpisodeInfo>
    )

    private suspend fun loadSeasonsStructure(item: MediaSearchResult): List<RawSeasonData> = withContext(Dispatchers.IO) {
        val fallbackPreview = item.backdropURL ?: item.posterURL
        if (!item.isSeries) {
            return@withContext listOf(
                RawSeasonData(1, listOf(RawEpisodeInfo(1, item.title, 110, fallbackPreview)))
            )
        }

        if (item.normalizedKey.startsWith("anilibria_")) {
            val releaseId = item.normalizedKey.removePrefix("anilibria_").toIntOrNull()
            if (releaseId != null) {
                val eps = runCatching { AniLibriaCatalogClient.fetchEpisodes(releaseId) }.getOrDefault(emptyList())
                if (eps.isNotEmpty()) {
                    return@withContext listOf(
                        RawSeasonData(
                            1,
                            eps.map {
                                RawEpisodeInfo(
                                    number = it.number,
                                    title = it.title,
                                    duration = it.duration,
                                    previewURL = it.previewURL ?: fallbackPreview,
                                    directURL = it.streamURL
                                )
                            }
                        )
                    )
                }
            }
        }

        if (item.normalizedKey.startsWith("tmdb_tv_") && tmdbKey.isNotEmpty()) {
            val tvId = item.normalizedKey.removePrefix("tmdb_tv_").toIntOrNull()
            if (tvId != null) {
                val detailed = runCatching { TMDBClient.fetchSeasonsWithRussianEpisodes(tvId, tmdbKey) }.getOrDefault(emptyList())
                if (detailed.isNotEmpty()) {
                    return@withContext detailed.map { s ->
                        RawSeasonData(
                            s.season,
                            s.episodes.map { ep ->
                                RawEpisodeInfo(ep.number, ep.title, ep.duration, ep.previewURL ?: fallbackPreview)
                            }
                        )
                    }
                }
            }
        }

        if (item.normalizedKey.startsWith("tvmaze_")) {
            val showId = item.normalizedKey.removePrefix("tvmaze_").toIntOrNull()
            if (showId != null) {
                val grouped = runCatching { TVMazeClient.fetchRussianEpisodes(showId) }.getOrDefault(emptyList())
                if (grouped.isNotEmpty()) {
                    return@withContext grouped.map { s ->
                        RawSeasonData(
                            s.season,
                            s.episodes.map { ep ->
                                RawEpisodeInfo(ep.number, ep.title, ep.duration, ep.previewURL ?: fallbackPreview)
                            }
                        )
                    }
                }
            }
        }

        BuiltInSeriesCatalog.seasonsFor(item.normalizedKey)?.let { seasonEpCounts ->
            return@withContext seasonEpCounts.mapIndexed { idx, epCount ->
                val eps = (1..epCount).map { epNum ->
                    RawEpisodeInfo(epNum, "Серия $epNum", 45, fallbackPreview)
                }
                RawSeasonData(idx + 1, eps)
            }
        }

        val count = max(
            8,
            animeEpisodeCounts[item.normalizedKey]
                ?: BuiltInAnimeCatalog.episodeCounts[item.normalizedKey]
                ?: 10
        )
        val fallback = (1..count).map { RawEpisodeInfo(it, "Серия $it", 45, fallbackPreview) }
        listOf(RawSeasonData(1, fallback))
    }
}

private fun DirectLegalMovie.toMediaSearchResult(): MediaSearchResult =
    MediaSearchResult(
        id = "direct_$id",
        normalizedKey = "direct_$id",
        providerName = "Фильмы",
        title = title,
        originalTitle = title,
        year = year,
        rating = rating,
        genre = genre,
        description = description,
        isSeries = false,
        posterURL = posterURL,
        backdropURL = posterURL,
        pageURL = streamURL
    )

// MARK: - Поиск официальных фильмов через iTunes API

private object MoviePosterResolver {
    suspend fun searchMovies(query: String, limit: Int = 15): List<MediaSearchResult> = withContext(Dispatchers.IO) {
        val engTerm = if (RussianTextHelper.hasCyrillic(query)) {
            RussianTextHelper.translateQueryToEnglish(query)
        } else {
            query
        }

        val url = Uri.parse("https://itunes.apple.com/search").buildUpon()
            .appendQueryParameter("term", engTerm)
            .appendQueryParameter("country", "us")
            .appendQueryParameter("media", "movie")
            .appendQueryParameter("entity", "movie")
            .appendQueryParameter("limit", limit.toString())
            .build()
            .toString()

        val client = HttpClientProvider.client.newBuilder().readTimeout(8, TimeUnit.SECONDS).build()
        val rawList = runCatching {
            client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
                if (!resp.isSuccessful) return@use emptyList<JSONObject>()
                val arr = JSONObject(resp.body?.string().orEmpty()).optJSONArray("results") ?: return@use emptyList()
                (0 until arr.length()).take(limit).mapNotNull { arr.optJSONObject(it) }
            }
        }.getOrDefault(emptyList())

        coroutineScope {
            rawList.mapIndexed { idx, item ->
                async {
                    val origTitle = item.optCleanString("trackName")
                    if (origTitle.isEmpty()) return@async idx to null
                    val ruTitle = RussianTextHelper.translateToRussian(origTitle)
                    val rawDesc = item.optNullableString("longDescription") ?: item.optCleanString("shortDescription")
                    val ruDesc = if (rawDesc.isEmpty()) "Описание отсутствует." else RussianTextHelper.translateToRussian(rawDesc)
                    val year = item.optCleanString("releaseDate").take(4).ifEmpty { "—" }
                    val poster = item.optNullableString("artworkUrl100")
                        ?.replace("100x100bb", "600x600bb")
                    val rawId = if (item.has("trackId")) item.optInt("trackId") else origTitle.hashCode()
                    val genreRaw = item.optCleanString("primaryGenreName")
                    val genre = if (genreRaw.isNotEmpty()) RussianTextHelper.translateGenres(listOf(genreRaw)) else "фильм"

                    idx to MediaSearchResult(
                        id = "itunes_$rawId",
                        normalizedKey = "itunes_$rawId",
                        providerName = "Фильмы",
                        title = ruTitle,
                        originalTitle = origTitle,
                        year = year,
                        rating = 7.6,
                        genre = genre,
                        description = ruDesc,
                        isSeries = false,
                        posterURL = poster,
                        backdropURL = poster,
                        pageURL = "https://rutube.ru"
                    )
                }
            }.awaitAll().sortedBy { it.first }.mapNotNull { it.second }
        }
    }
}

// MARK: - Кураторский каталог реальных фильмов

private object BuiltInMoviesCatalog {
    private val foreignMovies: List<MediaSearchResult> = listOf(
        make("m1", 258687, "Интерстеллар", "Interstellar", "2014", 8.6, "фантастика, драма", "Когда засуха приводит человечество к продовольственному кризису, коллектив исследователей отправляется сквозь червоточину в поисках нового дома."),
        make("m2", 447301, "Начало", "Inception", "2010", 8.7, "фантастика, триллер", "Кобб — талантливый вор, лучший в искусстве извлечения секретов из глубин подсознания во время сна."),
        make("m3", 326, "Побег из Шоушенка", "The Shawshank Redemption", "1994", 9.1, "драма", "Бухгалтер Энди Дюфрейн обвинён в убийстве и приговорён к пожизненному заключению в тюрьме Шоушенк."),
        make("m4", 435, "Зелёная миля", "The Green Mile", "1999", 9.1, "драма, фэнтези", "Пол Эджкомб — начальник блока смертников в тюрьме «Холодная гора», куда однажды привозят загадочного великана Джона Коффи."),
        make("m5", 448, "Форрест Гамп", "Forrest Gump", "1994", 8.9, "драма, комедия", "Сидя на автобусной остановке, простодушный Форрест Гамп рассказывает случайным встречным историю своей удивительной жизни."),
        make("m6", 535341, "1+1", "The Intouchables", "2011", 8.8, "драма, комедия", "Пострадав в результате несчастного случая, богатый аристократ Филипп нанимает в помощники парня из пригорода Дрисса."),
        make("m7", 361, "Бойцовский клуб", "Fight Club", "1999", 8.7, "триллер, драма", "Сотрудник страховой компании страдает от бессонницы и знакомится с харизматичным продавцом мыла Тайлером Дёрденом."),
        make("m8", 111543, "Тёмный рыцарь", "The Dark Knight", "2008", 8.5, "боевик, триллер, криминал", "Бэтмен сталкивается с новым противником — гениальным и беспощадным Джокером, погружающим Готэм в хаос."),
        make("m9", 342, "Криминальное чтиво", "Pulp Fiction", "1994", 8.7, "криминал, триллер", "Переплетение нескольких историй о гангстерах, боксёре и незадачливых грабителях в Лос-Анджелесе."),
        make("m10", 301, "Матрица", "The Matrix", "1999", 8.5, "фантастика, боевик", "Хакер Нео узнаёт, что привычный мир — лишь компьютерная симуляция, созданная машинами."),
        make("m11", 3498, "Властелин колец: Возвращение короля", "The Lord of the Rings: The Return of the King", "2003", 8.7, "фэнтези, приключения", "Последняя битва за Средиземье и финальный путь Фродо к Роковой горе."),
        make("m12", 1143242, "Джентльмены", "The Gentlemen", "2019", 8.5, "криминал, комедия, боевик", "Талантливый выпускник Оксфорда решает продать свою прибыльную империю в Лондоне, что запускает цепочку интриг."),
        make("m13", 462682, "Волк с Уолл-стрит", "The Wolf of Wall Street", "2013", 8.0, "комедия, драма, криминал", "История стремительного взлёта и падения нью-йоркского брокера Джордана Белфорта."),
        make("m14", 397667, "Остров проклятых", "Shutter Island", "2009", 8.5, "триллер, детектив", "Два судебных пристава отправляются на остров в лечебницу для умалишённых преступников, чтобы расследовать исчезновение пациентки."),
        make("m15", 409424, "Дюна", "Dune", "2021", 7.7, "фантастика, приключения", "Наследник дома Атрейдесов Пол отправляется на самую опасную планету во Вселенной — Арракис."),
        make("m16", 1108577, "Зелёная книга", "Green Book", "2018", 8.4, "драма, комедия", "Вышибала Тони Болтун становится водителем знаменитого пианиста Дона Ширли в турне по югу США."),
        make("m17", 476, "Назад в будущее", "Back to the Future", "1985", 8.6, "фантастика, комедия", "Подросток Марти с помощью машины времени, сооружённой его другом-профессором, попадает из 80-х в 1955 год."),
        make("m18", 389, "Леон", "Léon: The Professional", "1994", 8.7, "боевик, триллер, драма", "Профессиональный киллер Леон берёт под свою защиту 12-летнюю соседку Матильду, чью семью убили коррумпированные копы."),
        make("m19", 474, "Гладиатор", "Gladiator", "2000", 8.6, "боевик, драма", "Преданный римский полководец Максимус становится гладиатором, чтобы отомстить новому императору."),
        make("m20", 195334, "Престиж", "The Prestige", "2006", 8.5, "триллер, фантастика, детектив", "Два лондонских фокусника-иллюзиониста вступают в опасное соперничество ради создания идеального трюка."),
        make("m21", 81314, "Отступники", "The Departed", "2006", 8.5, "криминал, триллер", "Два лучших выпускника полицейской академии оказываются по разные стороны баррикад: один — агент под прикрытием, другой — крот мафии."),
        make("m22", 526, "Большой куш", "Snatch", "2000", 8.5, "криминал, комедия, боевик", "Френки Четыре Пальца должен переправить краденый алмаз из Англии в США, но вместо этого попадает в эпицентр разборок."),
        make("m23", 1043758, "Паразиты", "Parasite", "2019", 8.0, "триллер, драма, комедия", "Бедная семья постепенно устраивается работать в роскошный дом богатых бизнесменов, скрывая своё родство."),
        make("m24", 324, "Поймай меня, если сможешь", "Catch Me If You Can", "2002", 8.5, "криминал, комедия, драма", "История юного гениального афериста Фрэнка Абигнейла и агента ФБР, идущего по его следу."),
        make("m25", 329, "Список Шиндлера", "Schindler's List", "1993", 8.8, "драма", "Реальная история немецкого промышленника Оскара Шиндлера, спасшего более тысячи жизней во время Второй мировой войны."),
        make("m26", 762738, "Джон Уик", "John Wick", "2014", 7.4, "боевик, триллер", "Бывший наёмный убийца возвращается в криминальный мир ради мести."),
        make("m27", 462360, "Дэдпул", "Deadpool", "2016", 7.6, "боевик, комедия, фантастика", "Уэйд Уилсон — наёмник, который после секретного эксперимента обретает способность к регенерации и чувство чёрного юмора."),
        make("m28", 843650, "Мстители: Финал", "Avengers: Endgame", "2019", 7.9, "фантастика, боевик", "Оставшиеся в живых Мстители разрабатывают дерзкий план, чтобы вернуть половину Вселенной."),
        make("m29", 1309570, "Человек-паук: Нет пути домой", "Spider-Man: No Way Home", "2021", 7.9, "фантастика, боевик", "Жизнь Питера Паркера меняется, когда весь мир узнаёт, кто скрывается под маской Человека-паука."),
        make("m30", 589290, "Бегущий по лезвию 2049", "Blade Runner 2049", "2017", 7.8, "фантастика, триллер", "Офицер полиции Кей раскрывает тайну, способную погрузить остатки человеческого общества в хаос."),
        make("m31", 841700, "Марсианин", "The Martian", "2015", 7.8, "фантастика, драма", "Астронавт Марк Уотни остаётся один на Марсе и вынужден применить всю свою изобретательность, чтобы выжить."),
        make("m32", 426004, "Мальчишник в Вегасе", "The Hangover", "2009", 7.9, "комедия", "После бурной вечеринки в Лас-Вегасе друзья просыпаются в разгромленном номере и пытаются найти пропавшего жениха."),
        make("m33", 8124, "Один дома", "Home Alone", "1990", 8.3, "комедия", "Забытый родителями на Рождество восьмилетний Кевин защищает свой дом от двух незадачливых грабителей."),
        make("m34", 1188529, "Достать ножи", "Knives Out", "2019", 8.1, "детектив, комедия, триллер", "Знаменитый детектив Бенуа Блан расследует загадочную смерть автора криминальных романов в кругу его эксцентричной семьи."),
        make("m35", 377, "Семь", "Se7en", "1995", 8.3, "триллер, детектив, криминал", "Два детектива идут по следу изобретательного убийцы, наказывающего жертв за семь смертных грехов."),
        make("m36", 4664634, "Оппенгеймер", "Oppenheimer", "2023", 8.1, "драма, триллер", "История жизни физика-теоретика Роберта Оппенгеймера, возглавлявшего разработки ядерного оружия."),
        make("m37", 1048334, "Джокер", "Joker", "2019", 8.0, "триллер, драма, криминал", "Комик-неудачник Артур Флек сталкивается с жестокостью Готэма и постепенно превращается в символ хаоса.")
    )

    private val russianMovies: List<MediaSearchResult> = listOf(
        make("ru1", 41519, "Брат", "Brother", "1997", 8.0, "криминал, драма, боевик", "Вернувшись с Чечни, Данила Багров приезжает в Петербург и оказывается в мире наёмных убийц, где находит своё место."),
        make("ru2", 41520, "Брат 2", "Brother 2", "2000", 7.6, "боевик, криминал, драма", "Данила Багров отправляется в Америку по просьбе друга и сталкивается с русской мафией и американским шоу-бизнесом."),
        make("ru3", 259251, "Груз 200", "Cargo 200", "2007", 7.1, "криминал, драма, триллер", "Ленинград 1984 года: исчезновение девушки вскрывает мрачную изнанку позднесоветского общества."),
        make("ru4", 57166, "Бумер", "Bimmer", "2003", 7.6, "криминал, драма", "Четверо друзей угоняют BMW и пускаются в бега после случайного убийства."),
        make("ru5", 84830, "Жмурки", "Dead Man's Bluff", "2005", 7.4, "криминал, комедия", "В лихие девяностые два незадачливых бандита получают заказ на похищение конкурента, и всё идёт не по плану."),
        make("ru6", 42576, "Игла", "The Needle", "1988", 7.5, "драма, криминал, музыка", "Моряк Моро возвращается в Алма-Ату, чтобы выбить долг у наркодилеров и спасти свою бывшую девушку."),
        make("ru7", 43545, "Асса", "Assa", "1987", 7.6, "драма, мелодрама, музыка", "История любви наивной девушки и обаятельного гангстера на фоне заката советской эпохи."),
        make("ru8", 398099, "Морфий", "Morphine", "2008", 7.4, "драма, триллер", "Земский врач Сергей Поляков избавляет пациентов от боли, но сам всё глубже погружается в морфиновую зависимость."),
        make("ru9", 7650, "Про уродов и людей", "Of Freaks and Men", "1998", 7.5, "драма, комедия, история", "Жёсткая фарсовая притча о фотографе, который шантажирует провинциальную семью фотографиями."),
        make("ru10", 41431, "Война", "War", "2002", 7.8, "боевик, драма, военный", "Чеченский плен и попытка вернуться к мирной жизни глазами двух героев с разными судьбами."),
        make("ru11", 500358, "Кочегар", "The Stoker", "2010", 7.1, "драма, криминал", "Отставной офицер работает кочегаром в котельной, пока в его прошлое не возвращаются старые долги."),
        make("ru12", 41010, "Антикиллер", "Antikiller", "2002", 7.1, "боевик, криминал", "Бывший оперативник по прозвищу Лис выходит из тюрьмы и вступает в войну с криминальными авторитетами."),
        make("ru13", 257337, "Остров", "The Island", "2006", 7.9, "драма", "Монах-отшельник, мучимый грехом прошлого, обретает дар исцеления и ищет прощения."),
        make("ru15", 705356, "Левиафан", "Leviathan", "2014", 7.5, "драма, криминал", "В провинциальном городе простой механик пытается противостоять коррумпированному мэру и теряет всё."),
        make("ru16", 808639, "Дурак", "The Fool", "2014", 7.6, "драма", "Сантехник Дмитрий обнаруживает, что обрушающийся дом вот-вот рухнет, и пытается спасти жильцов."),
        make("ru17", 675498, "Майор", "The Major", "2013", 7.1, "драма, криминал", "Майор полиции пытается замять случайное убийство, но ситуация выходит из-под контроля."),
        make("ru18", 839818, "Экипаж", "The Crew", "2016", 7.2, "драма, боевик", "Молодой лётчик попадает в экипаж опытного командира и вместе с ним переживает аварию и спасательную операцию."),
        make("ru19", 930878, "Т-34", "T-34", "2018", 7.6, "военный, боевик, драма", "Танкист Николай Ивушкин бежит из фашистского плена на захваченном Т-34."),
        make("ru21", 601564, "Легенда №17", "Legend No. 17", "2013", 7.8, "драма, спорт, биография", "История легендарного хоккеиста Валерия Харламова и его тренера Анатолия Тарасова."),
        make("ru22", 1183582, "Холоп", "The Slave", "2019", 7.0, "комедия", "Избалованный мажор Гриша попадает в инсценировку крепостного права и учится ценить труд и людей."),
        make("ru23", 976642, "Последний богатырь", "The Last Warrior", "2017", 7.0, "фэнтези, приключения, комедия", "Иван случайно попадает в сказочный Белогорье и должен стать настоящим богатырём, чтобы спасти новый мир."),
        make("ru24", 4370148, "Чебурашка", "Cheburashka", "2023", 7.3, "комедия, семейный, фэнтези", "Необычный зверёк Чебурашка находит друзей в приморском городке и помогает одинокому Гене."),
        make("ru25", 4448519, "Вызов", "The Challenge", "2023", 8.0, "драма", "Хирург отправляется на МКС, чтобы за считанные часы провести сложнейшую операцию космонавту."),
        make("ru26", 893506, "Салют-7", "Salyut-7", "2017", 7.5, "драма, приключения, триллер", "Советские космонавты отправляются на орбиту, чтобы вернуть к жизни потерявшую связь станцию «Салют-7»."),
        make("ru27", 885316, "Время первых", "The Age of Pioneers", "2017", 7.6, "приключения, триллер, история", "Алексей Леонов выходит в открытый космос первым в истории и оказывается на грани гибели."),
        make("ru28", 84674, "9 рота", "9th Company", "2005", 7.7, "боевик, драма, военный", "Молодые новобранцы проходят через учебку и попадают на войну в Афганистане."),
        make("ru29", 79850, "Ночной дозор", "Night Watch", "2004", 7.3, "фэнтези, боевик, триллер", "Борьба Светлых и Тёмных сил веками идёт в Москве, а судьба перемирия зависит от обычного программиста."),
        make("ru30", 79925, "Дневной дозор", "Day Watch", "2005", 6.8, "фэнтези, боевик, приключения", "Антон Городецкий ищет способ вернуть возлюбленную и предотвратить войну двух Дозоров."),
        make("ru31", 40775, "Турецкий гамбит", "The Turkish Gambit", "2005", 7.2, "боевик, детектив, история", "Во время русско-турецкой войны скромный чиновник Эраст Фандорин раскрывает шпионский заговор."),
        make("ru32", 94111, "Статский советник", "The State Counsellor", "2005", 7.1, "драма, криминал, детектив", "Эраст Фандорин расследует убийство высокопоставленного чиновника и выходит на след революционной организации."),
        make("ru33", 900052, "Лёд", "Ice", "2018", 7.2, "драма, мелодрама, спорт", "После травмы фигуристка Надя возвращается на лёд и встречает простого хоккеиста, способного вернуть ей веру в себя."),
        make("ru34", 1326397, "Батя", "Batya", "2021", 7.3, "комедия, драма", "Взрослый сын вместе с семьёй отправляется в путешествие с суровым отцом, чтобы наконец понять друг друга."),
        make("ru35", 41360, "Звезда", "The Star", "2002", 7.8, "военный, драма", "Разведгруппа лейтенанта Травкина отправляется в немецкий тыл и ценой жизни добывает важные сведения."),
        make("ru36", 1225587, "Серебряные коньки", "Silver Skates", "2020", 7.5, "драма, мелодрама, приключения", "В Петербурге начала XX века курьер Алёша и дворянская дочь Алиса находят любовь вопреки сословным преградам."),
        make("ru37", 653696, "Географ глобус пропил", "The Geographer Drank His Globe Away", "2013", 7.3, "драма", "Учитель географии Виктор Служкин пытается найти общий язык с трудными подростками и разобраться в себе."),
        make("ru38", 7967, "Кукушка", "The Cuckoo", "2002", 7.7, "драма, комедия, военный", "На финском хуторе встречаются саамская женщина, финский снайпер и русский капитан, и война отступает перед человечностью."),
        make("ru39", 7653, "Особенности национальной охоты", "Peculiarities of the National Hunt", "1995", 7.7, "комедия", "Столичный культуролог отправляется на охоту с колоритными русскими егерями и познаёт все её «особенности»."),
        make("ru40", 41133, "ДМБ", "DMB", "2000", 7.4, "комедия", "Абсурдная и смешная история о призывниках, их службе в армии и демобилизации."),
        make("ru41", 252063, "Питер FM", "Peter FM", "2006", 7.0, "мелодрама, комедия", "Радиоведущая и архитектор постоянно пересекаются в Петербурге, но не знают, что их голоса уже связали их в эфире."),
        make("ru42", 417840, "Каникулы строгого режима", "High Security Vacation", "2009", 7.2, "комедия, приключения", "Двое заключённых сбегают из колонии и устраиваются вожатыми в детский лагерь."),
        make("ru43", 843784, "Самый лучший день", "The Best Day Ever", "2015", 6.8, "комедия, мелодрама", "Сотрудник ГИБДД внезапно оказывается между свадьбой с невестой и встречей с популярной певицей."),
        make("ru44", 1115471, "Мастер и Маргарита", "The Master and Margarita", "2024", 7.3, "драма, фэнтези, детектив", "Новая экранизация романа Булгакова о Мастере, Маргарите, Воланде и его свите в Москве 1930-х."),
        make("ru45", 40783, "Трудно быть богом", "Hard to Be a God", "2013", 6.8, "фантастика, драма", "Учёный Руми Маэстро наблюдает за жизнью средневекового Арканара, но не имеет права вмешиваться."),
        make("ru46", 104893, "Generation П", "Generation P", "2011", 6.9, "фантастика, драма, комедия", "Копирайтер Вавилен Татарский становится творцом виртуальной реальности, формирующей сознание целого поколения.")
    )

    private val sovietMovies: List<MediaSearchResult> = listOf(
        make("ru101", 77331, "Ирония судьбы, или С лёгким паром!", "The Irony of Fate", "1975", 8.2, "комедия, мелодрама, драма", "Перепутав адреса, москвич Женя Лукашин попадает в ленинградскую квартиру Нади и накануне Нового года встречает свою судьбу."),
        make("ru102", 43869, "Служебный роман", "Office Romance", "1977", 8.2, "мелодрама, комедия", "Неуклюжий сотрудник статистического учреждения неожиданно влюбляется в собственную строгую начальницу."),
        make("ru103", 46708, "Москва слезам не верит", "Moscow Does Not Believe in Tears", "1979", 8.2, "мелодрама, драма, комедия", "Три подруги приезжают в Москву в 1950-е, и спустя двадцать лет каждая приходит к своему счастью."),
        make("ru104", 46066, "Белое солнце пустыни", "White Sun of the Desert", "1970", 8.2, "боевик, комедия, приключения, военный", "Красноармеец Фёдор Сухов защищает гарем от бандита Абдуллы в среднеазиатской пустыне."),
        make("ru105", 44386, "Джентльмены удачи", "Gentlemen of Fortune", "1971", 8.3, "комедия, криминал", "Доброго воспитателя детсада отправляют в колонию под видом опасного рецидивиста."),
        make("ru106", 42664, "Иван Васильевич меняет профессию", "Ivan Vasilievich Changes Profession", "1973", 8.3, "комедия, фантастика, приключения", "Изобретатель Тимофеев переносит Ивана Грозного в современную Москву, а управдома Шпака — в XVI век."),
        make("ru107", 46225, "Бриллиантовая рука", "The Diamond Arm", "1968", 8.4, "комедия, криминал, приключения", "Скромный Семён Семёнович Горбунков случайно становится курьером контрабандистов с гипсом на руке."),
        make("ru108", 44745, "Кавказская пленница, или Новые приключения Шурика", "Kidnapping, Caucasian Style", "1966", 8.2, "комедия, приключения", "Студент Шурик помогает вырваться из плена кавказской красавице Нине, похищенной собственным женихом."),
        make("ru109", 42782, "Операция «Ы» и другие приключения Шурика", "Operation Y and Other Shurik's Adventures", "1965", 8.3, "комедия, криминал", "Три новеллы о студенте Шурике: он готовится к экзаменам, охраняет склад и воспитывает хулигана."),
        make("ru110", 46789, "12 стульев", "The Twelve Chairs", "1971", 8.0, "комедия, приключения, криминал", "Великий комбинатор Остап Бендер ищет бриллианты, спрятанные в одном из двенадцати стульев мадам Петуховой."),
        make("ru111", 77335, "Собачье сердце", "Heart of a Dog", "1988", 8.1, "драма, комедия, фантастика", "Профессор Преображенский пересаживает собаке Шарику человеческий гипофиз, и результат превосходит все ожидания."),
        make("ru112", 43970, "Сталкер", "Stalker", "1979", 8.1, "фантастика, драма, детектив", "Проводник ведёт двоих путников в Зону к комнате, где исполняются самые сокровенные желания."),
        make("ru113", 43911, "Солярис", "Solaris", "1972", 7.9, "фантастика, драма, детектив", "Психолог Крис Кельвин прибывает на станцию у планеты Солярис, где память обретает плоть."),
        make("ru114", 8385, "Андрей Рублёв", "Andrei Rublev", "1966", 8.1, "драма, история", "История иконописца Андрея Рублёва на фоне жестоких и трагических событий Руси XV века."),
        make("ru115", 45275, "Зеркало", "Mirror", "1975", 7.9, "драма, биография", "Поэтическая исповедь режиссёра, сплетающая воспоминания детства, войну и образ матери."),
        make("ru116", 46089, "Берегись автомобиля", "Beware of the Car", "1966", 8.1, "комедия, криминал, мелодрама", "Скромный страховой агент по ночам угоняет автомобили у спекулянтов, чтобы вернуть их государству."),
        make("ru117", 44027, "Судьба человека", "Fate of a Man", "1959", 8.4, "драма, военный", "Война отнимает у Андрея Соколова семью, но не способность сострадать и оставаться человеком."),
        make("ru118", 7724, "Летят журавли", "The Cranes Are Flying", "1957", 8.3, "драма, мелодрама, военный", "Вероника теряет на войне любимого и проходит через предательство, потерю и надежду."),
        make("ru119", 43395, "А зори здесь тихие", "The Dawns Here Are Quiet", "1972", 8.1, "драма, военный", "Старшина и пятеро молодых зенитчиц вступают в неравный бой с диверсантами."),
        make("ru120", 45146, "Любовь и голуби", "Love and Pigeons", "1984", 8.1, "комедия, мелодрама", "Василий Кузякин уезжает на курорт, где его настигает курортный роман, а дома ждёт жена и голуби."),
        make("ru121", 77203, "Покровские ворота", "Pokrovskie Gates", "1982", 8.3, "комедия, мелодрама, музыка", "Атмосферная история об обитателях коммунальной квартиры в Москве 1950-х."),
        make("ru122", 44811, "Кин-дза-дза!", "Kin-dza-dza!", "1986", 8.2, "фантастика, комедия, приключения", "Два землянина случайно переносятся на пустынную планету Плюк с чуждыми порядками и языком."),
        make("ru123", 45524, "Чучело", "Scarecrow", "1983", 7.9, "драма", "Новая ученица Лена Бероева становится изгоем в классе после того, как берёт на себя чужую вину."),
        make("ru124", 45028, "Курьер", "Courier", "1986", 7.8, "драма, комедия", "Странный московский юноша Иван работает курьером и пытается найти своё место в жизни.")
    )

    val allMovies: List<MediaSearchResult> = foreignMovies + russianMovies + sovietMovies

    val russianCollectionShelves: List<MediaShelf>
        get() = listOf(
            MediaShelf("bi_russian", "Русское кино", russianMovies),
            MediaShelf("bi_soviet", "Советская классика", sovietMovies)
        ).filter { it.items.isNotEmpty() }

    fun shelves(items: List<MediaSearchResult>): List<MediaShelf> {
        val genreShelves = listOf(
            MediaShelf("bi_scifi", "Фантастика", items.filter { it.genre.contains("фантастика") }.take(30)),
            MediaShelf("bi_action", "Боевики и криминал", items.filter { it.genre.contains("боевик") || it.genre.contains("криминал") }.take(30)),
            MediaShelf("bi_comedy", "Комедии", items.filter { it.genre.contains("комедия") }.take(30)),
            MediaShelf("bi_thriller", "Триллеры и драмы", items.filter { it.genre.contains("триллер") || it.genre.contains("драма") }.take(30))
        )
        val mainShelves = listOf(MediaShelf("bi_top25", "Лучшие фильмы", items.take(25))) + russianCollectionShelves
        return (mainShelves + genreShelves).filter { it.items.isNotEmpty() }
    }

    private fun make(
        id: String,
        kpId: Int,
        title: String,
        orig: String,
        year: String,
        rating: Double,
        genre: String,
        desc: String
    ): MediaSearchResult {
        val posterURL = "https://kinopoiskapiunofficial.tech/images/posters/kp/$kpId.jpg"
        return MediaSearchResult(
            id = "builtin_$id",
            normalizedKey = "builtin_$id",
            providerName = "Фильмы",
            title = title,
            originalTitle = orig,
            year = year,
            rating = rating,
            genre = genre,
            description = desc,
            isSeries = false,
            posterURL = posterURL,
            backdropURL = posterURL,
            pageURL = "https://rutube.ru"
        )
    }
}

// MARK: - Кураторский каталог сериалов (работает мгновенно, без VPN и API-ключей)

private object BuiltInSeriesCatalog {
    private val seasonCountsMap = mutableMapOf<String, List<Int>>()

    private val foreignSeries: List<MediaSearchResult> = listOf(
        make("s1", 404900, "Во все тяжкие", "Breaking Bad", "2008", 8.9, "криминал, драма, триллер", "Школьный учитель химии Уолтер Уайт узнаёт о смертельном диагнозе и решает обеспечить семью, начав варить метамфетамин.", listOf(7, 13, 13, 13, 17)),
        make("s2", 571335, "Бесстыжие", "Shameless", "2011", 8.7, "драма, комедия", "Многодетный отец-одиночка Фрэнк Галлагер целыми днями пропадает в барах, а шестеро его детей учатся выживать самостоятельно в чикагском гетто.", listOf(12, 12, 12, 12, 12, 12, 12, 12, 14, 12, 13)),
        make("s3", 277537, "Декстер", "Dexter", "2006", 8.3, "триллер, криминал, драма, детектив", "Декстер Морган — судмедэксперт полиции Майами и одновременно серийный убийца, охотящийся только на преступников, избежавших правосудия.", listOf(12, 12, 12, 12, 12, 12, 12, 12, 10)),
        make("s4", 464963, "Игра престолов", "Game of Thrones", "2011", 9.0, "фэнтези, драма, боевик", "Семь благородных домов Вестероса ведут беспощадную борьбу за Железный трон, пока на Севере пробуждается древнее зло.", listOf(10, 10, 10, 10, 10, 10, 7, 7)),
        make("s5", 796660, "Лучше звоните Соулу", "Better Call Saul", "2015", 8.4, "криминал, драма", "История превращения мелкого адвоката Джимми Макгилла в хитроумного криминального юриста Сола Гудмана.", listOf(10, 10, 10, 10, 10, 13)),
        make("s6", 915196, "Очень странные дела", "Stranger Things", "2016", 8.4, "фантастика, фэнтези, триллер", "В тихом американском городке пропадает мальчик, и его друзья сталкиваются с тайными правительственными экспериментами и параллельным миром.", listOf(8, 9, 8, 9, 9)),
        make("s7", 460586, "Пацаны", "The Boys", "2019", 8.3, "фантастика, боевик, криминал", "Отряд мстителей бросает вызов коррумпированным супергероям, злоупотребляющим своей властью и славой.", listOf(8, 8, 8, 8, 8)),
        make("s8", 716587, "Острые козырьки", "Peaky Blinders", "2013", 8.4, "криминал, драма", "Криминальный клан Шелби в послевоенном Бирмингеме 1920-х годов захватывает власть в городе и за его пределами.", listOf(6, 6, 6, 6, 6, 6)),
        make("s9", 502838, "Шерлок", "Sherlock", "2010", 8.9, "детектив, триллер, драма", "Гениальный сыщик Шерлок Холмс и военный врач Джон Ватсон расследуют самые запутанные преступления в современном Лондоне.", listOf(3, 3, 4, 4)),
        make("s10", 178710, "Доктор Хаус", "House, M.D.", "2004", 8.8, "драма, детектив", "Циничный, но гениальный диагност Грегори Хаус со своей командой спасает пациентов, от которых отказались все остальные врачи.", listOf(22, 24, 24, 16, 24, 21, 23, 22)),
        make("s11", 79848, "Клан Сопрано", "The Sopranos", "1999", 8.8, "криминал, драма", "Босс мафии Северного Джерси Тони Сопрано пытается удержать баланс между криминальной империей, семьёй и визитами к психотерапевту.", listOf(13, 13, 13, 13, 13, 21)),
        make("s12", 1227803, "Чернобыль", "Chernobyl", "2019", 8.8, "драма, история", "Хроника аварии на Чернобыльской АЭС в апреле 1986 года и подвига ликвидаторов, предотвративших ещё большую катастрофу.", listOf(5)),
        make("s13", 4445150, "Аркейн", "Arcane", "2021", 8.7, "фантастика, фэнтези, боевик", "Сёстры Вай и Джинкс оказываются по разные стороны баррикад в мире магии, технологий и уличной борьбы Пилтовера и Зауна.", listOf(9, 9)),
        make("s14", 685246, "Рик и Морти", "Rick and Morty", "2013", 9.0, "фантастика, комедия", "Безумный учёный Рик Санчез и его внук Морти отправляются в опасные и абсурдные путешествия по мультивселенной.", listOf(11, 10, 10, 10, 12, 11, 10, 10, 10)),
        make("s15", 839458, "Одни из нас", "The Last of Us", "2023", 8.0, "фантастика, драма, триллер", "Контрабандист Джоэл сопровождает девочку Элли через постапокалиптическую Америку в поисках лекарства от пандемии.", listOf(9, 7)),
        make("s16", 1394131, "Фоллаут", "Fallout", "2024", 8.0, "фантастика, боевик, приключения", "Спустя двести лет после ядерной войны девушка из подземного убежища выходит на опасную поверхность пустошей.", listOf(8, 8)),
        make("s17", 4365427, "Уэнсдей", "Wednesday", "2022", 8.0, "фэнтези, детектив, комедия", "Уэнсдей Аддамс поступает в академию Невермор, где учится управлять своими способностями и расследует серию загадочных убийств.", listOf(8, 8)),
        make("s18", 681831, "Настоящий детектив", "True Detective", "2014", 8.7, "детектив, триллер, криминал", "Два детектива в Луизиане на протяжении семнадцати лет расследуют мрачное ритуальное убийство.", listOf(8, 8, 8, 6)),
        make("s19", 1046206, "Бумажный дом", "La Casa de Papel", "2017", 8.1, "криминал, триллер, боевик", "Загадочный Профессор собирает команду авантюристов для идеального ограбления Королевского монетного двора Испании.", listOf(13, 9, 8, 8, 10)),
        make("s20", 1032606, "Тьма", "Dark", "2017", 8.1, "фантастика, триллер, детектив", "Исчезновение детей в маленьком немецком городке раскрывает тайную связь четырёх семей и путешествий во времени.", listOf(10, 8, 8)),
        make("s21", 682255, "Викинги", "Vikings", "2013", 8.2, "история, боевик, драма", "Сага о легендарном скандинавском воине Рагнаре Лодброке, поднявшемся из простых земледельцев в конунги.", listOf(9, 10, 10, 20, 20, 22)),
        make("s22", 508161, "Ходячие мертвецы", "The Walking Dead", "2010", 8.0, "триллер, драма", "Шериф Рик Граймс просыпается после комы в мире, захваченном зомби, и пытается спасти выживших.", listOf(6, 13, 16, 16, 16, 16, 16, 16, 16, 22, 24)),
        make("s23", 178707, "Сверхъестественное", "Supernatural", "2005", 8.2, "фэнтези, триллер, детектив", "Братья Сэм и Дин Винчестеры колесят по Америке на старой Импале и охотятся на нечисть.", listOf(22, 22, 16, 22, 22, 22, 23, 23, 23, 23, 23, 23, 23, 20, 21)),
        make("s24", 77044, "Друзья", "Friends", "1994", 9.2, "комедия, мелодрама", "Шестеро друзей живут по соседству на Манхэттене, делятся мечтами, строят карьеру и влюбляются.", listOf(24, 24, 25, 24, 24, 25, 24, 24, 23, 17)),
        make("s25", 253245, "Офис", "The Office", "2005", 8.5, "комедия", "Псевдодокументальная хроника трудовых будней филиала бумажной компании Dunder Mifflin под руководством Майкла Скотта.", listOf(6, 22, 25, 19, 28, 26, 27, 24, 27)),
        make("s26", 195523, "Мир Дикого Запада", "Westworld", "2016", 8.0, "фантастика, триллер, драма", "В футуристическом парке развлечений андроиды начинают обретать сознание и вспоминать прошлые жизни.", listOf(10, 10, 8, 8))
    )

    private val russianSeries: List<MediaSearchResult> = listOf(
        make("s101", 5304403, "Слово пацана. Кровь на асфальте", "Slovo patsana", "2023", 8.2, "криминал, драма", "Конец 1980-х в Казани: четырнадцатилетний школьник Андрей, уставший от давления уличных хулиганов, вступает в молодёжную группировку.", listOf(9)),
        make("s102", 77039, "Бригада", "Brigada", "2002", 8.4, "криминал, драма, боевик", "История четырёх друзей детства, превратившихся в одну из самых влиятельных криминальных группировок России 1990-х.", listOf(15)),
        make("s103", 687595, "Кухня", "Kuhnya", "2012", 8.2, "комедия, мелодрама", "Молодой повар Макс Лавров устраивается в элитный московский ресторан под началом эксцентричного шефа Виктора Баринова.", listOf(20, 20, 20, 20, 20, 20)),
        make("s104", 820638, "Мажор", "Silver Spoon", "2014", 8.2, "криминал, драма, детектив", "Избалованный сын олигарха Игорь Соколовский попадает на службу в обычное отделение полиции и раскрывает тайну гибели матери.", listOf(12, 12, 16, 8, 8)),
        make("s105", 838050, "Метод", "The Method", "2015", 8.2, "триллер, детектив, криминал", "Загадочный следователь Родион Меглин раскрывает дела самых опасных маньяков, скрывая собственный тёмный секрет.", listOf(16, 16, 8)),
        make("s106", 1100777, "Триггер", "Trigger", "2018", 8.5, "драма, триллер", "Психолог Артём Стрелецкий практикует шоковую терапию, провоцируя клиентов ради быстрого исцеления.", listOf(16, 16, 8)),
        make("s107", 1224067, "Вампиры средней полосы", "Vampires of Midland", "2021", 8.3, "комедия, детектив, фэнтези", "В тихом Смоленске веками живёт мирная семья вампиров, пока в городе не находят обескровленных людей.", listOf(9, 9, 10))
    )

    val allSeries: List<MediaSearchResult> = foreignSeries + russianSeries

    fun shelves(): List<MediaShelf> = listOf(
        MediaShelf("bs_pop", "Популярные сериалы", allSeries.take(15)),
        MediaShelf("bs_ru", "Российские сериалы", russianSeries),
        MediaShelf("bs_crime", "Криминал и триллеры", allSeries.filter { it.genre.contains("криминал") || it.genre.contains("триллер") }.take(20)),
        MediaShelf("bs_drama", "Драмы и детективы", allSeries.filter { it.genre.contains("драма") || it.genre.contains("детектив") }.take(20)),
        MediaShelf("bs_scifi", "Фантастика и фэнтези", allSeries.filter { it.genre.contains("фантастика") || it.genre.contains("фэнтези") }.take(20)),
        MediaShelf("bs_comedy", "Комедии", allSeries.filter { it.genre.contains("комедия") }.take(20))
    ).filter { it.items.isNotEmpty() }

    fun seasonsFor(normalizedKey: String): List<Int>? = seasonCountsMap[normalizedKey]

    private fun make(
        id: String,
        kpId: Int,
        title: String,
        orig: String,
        year: String,
        rating: Double,
        genre: String,
        desc: String,
        seasonEpCounts: List<Int>
    ): MediaSearchResult {
        val key = "builtin_$id"
        seasonCountsMap[key] = seasonEpCounts
        val posterURL = "https://kinopoiskapiunofficial.tech/images/posters/kp/$kpId.jpg"
        return MediaSearchResult(
            id = key,
            normalizedKey = key,
            providerName = "Сериалы",
            title = title,
            originalTitle = orig,
            year = year,
            rating = rating,
            genre = genre,
            description = desc,
            isSeries = true,
            posterURL = posterURL,
            backdropURL = posterURL,
            pageURL = "https://rutube.ru"
        )
    }
}

// MARK: - Резервный каталог аниме (если AniLibria временно недоступна / rate-limit)

private object BuiltInAnimeCatalog {
    val episodeCounts = mutableMapOf<String, Int>()

    // Все тайтлы проверены в библиотеке AniLibria (id релиза совпадает с карточкой),
    // поэтому любая карточка гарантированно открывается и воспроизводится через AniLibria HLS.
    val allAnime: List<MediaSearchResult> = listOf(
        make("a1", 40748, "Магическая битва", "Jujutsu Kaisen", "2020", 8.3, "аниме, экшен, фэнтези", "Юдзи Итадори проглатывает проклятый палец короля проклятий и поступает в Токийский магический техникум.", 24),
        make("a2", 38000, "Клинок, рассекающий демонов", "Kimetsu no Yaiba", "2019", 8.2, "аниме, экшен, фэнтези", "Тандзиро Камадо становится истребителем демонов, чтобы отомстить за семью и вернуть сестре Незуко человеческий облик.", 26),
        make("a3", 5114, "Стальной алхимик: Братство", "Fullmetal Alchemist: Brotherhood", "2009", 8.9, "аниме, экшен, приключения, фэнтези", "Братья Эдвард и Альфонс Элрики ищут Философский камень, чтобы вернуть свои тела после неудачной трансмутации.", 64),
        make("a4", 30276, "Ванпанчмен", "One Punch Man", "2015", 8.6, "аниме, экшен, комедия", "Сайтама — герой, который побеждает любого врага одним ударом, но от этого только скучает и ищет достойного соперника.", 12),
        make("a5", 31964, "Моя геройская академия", "Boku no Hero Academia", "2016", 7.9, "аниме, экшен, фэнтези", "Идзуку Мидория мечтает стать героем, несмотря на отсутствие суперспособностей, и поступает в академию героев Юэй.", 13),
        make("a6", 9253, "Врата Штейна", "Steins;Gate", "2011", 8.8, "аниме, фантастика, триллер", "Учёный-любитель Ринтаро Окабэ случайно изобретает способ отправлять сообщения в прошлое и запускает цепочку трагических событий.", 25),
        make("a7", 20583, "Волейбол!!", "Haikyuu!!", "2014", 8.6, "аниме, спорт, комедия", "Шоё Хината мечтает стать волейбольным асом и вместе со своим бывшим соперником Кагэямой возрождает школьный клуб Карасуно.", 25),
        make("a8", 22319, "Токийский гуль", "Tokyo Ghoul", "2014", 7.8, "аниме, ужасы, экшен", "Студент Кэн Канэки после встречи с гулем становится получеловеком-полугулем и пытается найти своё место в двух мирах.", 12),
        make("a9", 37521, "Сага о Винланде", "Vinland Saga", "2019", 8.8, "аниме, экшен, история", "Юный Торфинн жаждет мести за отца и отправляется в поход с викингами, мечтая о мирной земле Винланд.", 24),
        make("a10", 52991, "Провожающая в последний путь Фрирен", "Sousou no Frieren", "2023", 8.8, "аниме, приключения, фэнтези", "Эльфийка-магичка Фрирен отправляется в новое путешествие, чтобы лучше понять людей и проститься со своими спутниками.", 28),
        make("a11", 37779, "Обещанный Неверленд", "Yakusoku no Neverland", "2019", 8.5, "аниме, триллер, детектив", "Дети приюта узнают страшную тайну своего дома и готовят побег под предводительством Эммы и Нормана.", 12),
        make("a12", 42310, "Киберпанк: Бегущие по краю", "Cyberpunk: Edgerunners", "2022", 8.2, "аниме, фантастика, экшен", "Уличный парень Дэвид становится наёмником-киборгом в Найт-Сити, чтобы выжить в мире технологий и корпораций.", 10),
        make("a13", 39806, "Клинок Бессмертного", "Mugen no Juunin: Immortal", "2019", 7.7, "аниме, экшен, приключения", "Бессмертный самурай Мандзи идёт на войну с убийцами своего клана, чтобы наконец обрести покой.", 24),
        make("a14", 38691, "Доктор Стоун", "Dr. Stone", "2019", 8.3, "аниме, фантастика, приключения", "Через тысячи лет после загадочного окаменения гениальный учёный Сэнку пытается восстановить цивилизацию.", 24),
        make("a15", 1, "Ковбой Бибоп", "Cowboy Bebop", "1998", 8.8, "аниме, фантастика, экшен", "Команда охотников за головами на корабле «Бибоп» путешествует по Солнечной системе в поисках наживы.", 26),
        make("a16", 52701, "Подземелье вкусностей", "Dungeon Meshi", "2024", 8.6, "аниме, приключения, комедия", "Отряд авантюристов спускается в подземелье, чтобы спасти сестру Лая, и готовит еду из встреченных монстров.", 24)
    )

    fun shelves(): List<MediaShelf> = listOf(
        MediaShelf("ba_best", "Лучшие аниме", allAnime.take(10)),
        MediaShelf("ba_action", "Экшен и фэнтези", allAnime.filter { it.genre.contains("экшен") || it.genre.contains("фэнтези") }),
        MediaShelf("ba_sports", "Спортивные аниме", allAnime.filter { it.genre.contains("спорт") })
    ).filter { it.items.isNotEmpty() }

    private fun make(
        id: String,
        shikimoriId: Int,
        title: String,
        orig: String,
        year: String,
        rating: Double,
        genre: String,
        desc: String,
        epCount: Int
    ): MediaSearchResult {
        val key = "builtin_$id"
        episodeCounts[key] = epCount
        // Обложки берём с Shikimori — стабильные прямые ссылки без placeholder-заглушек.
        val posterURL = "https://shikimori.one/system/animes/original/$shikimoriId.jpg"
        return MediaSearchResult(
            id = key,
            normalizedKey = key,
            providerName = "Аниме",
            title = title,
            originalTitle = orig,
            year = year,
            rating = rating,
            genre = genre,
            description = desc,
            isSeries = true,
            posterURL = posterURL,
            backdropURL = posterURL,
            pageURL = "https://anilibria.top"
        )
    }
}

// MARK: - AniLibria API v1

private object AniLibriaCatalogClient {
    data class AniEpisode(
        val number: Int,
        val title: String,
        val duration: Int,
        val previewURL: String?,
        val streamURL: String?
    )

    private val requestSemaphore = Semaphore(3)

    suspend fun fetchCurated(queries: List<String>): Pair<List<MediaSearchResult>, Map<String, Int>> = coroutineScope {
        val ordered = queries.mapIndexed { idx, query ->
            async {
                requestSemaphore.withPermit {
                    delay(60)
                    val (found, counts) = runCatching { search(query) }.getOrDefault(emptyList<MediaSearchResult>() to emptyMap())
                    if (found.isEmpty()) return@withPermit Triple(idx, null as MediaSearchResult?, 0)
                    val normQ = query.lowercase().replace('ё', 'е')
                    val exact = found.filter {
                        it.title.lowercase().replace('ё', 'е').contains(normQ) ||
                            it.originalTitle.lowercase().contains(normQ)
                    }.minByOrNull { it.year.toIntOrNull() ?: 9999 }
                    val chosen = exact ?: return@withPermit Triple(idx, null as MediaSearchResult?, 0)
                    Triple(idx, chosen, counts[chosen.normalizedKey] ?: 12)
                }
            }
        }.awaitAll()

        val items = mutableListOf<MediaSearchResult>()
        val counts = mutableMapOf<String, Int>()
        val seen = mutableSetOf<String>()
        for ((_, item, epCount) in ordered.sortedBy { it.first }) {
            if (item != null && seen.add(item.normalizedKey)) {
                items.add(item)
                counts[item.normalizedKey] = epCount
            }
        }
        items to counts
    }

    fun fetchLatestAndPopular(): Pair<List<MediaSearchResult>, Map<String, Int>> {
        val url = "https://anilibria.top/api/v1/anime/catalog/releases?limit=40&page=1"
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .header("Accept", "application/json")
            .build()
        HttpClientProvider.client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return emptyList<MediaSearchResult>() to emptyMap()
            val body = resp.body?.string()?.trim().orEmpty()
            if (!body.startsWith("{")) return emptyList<MediaSearchResult>() to emptyMap()
            val root = JSONObject(body)
            val data = root.optJSONArray("data") ?: JSONArray()
            return mapReleases(data)
        }
    }

    fun search(query: String): Pair<List<MediaSearchResult>, Map<String, Int>> {
        val url = Uri.parse("https://anilibria.top/api/v1/app/search/releases").buildUpon()
            .appendQueryParameter("query", query)
            .build()
            .toString()
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .header("Accept", "application/json")
            .build()
        HttpClientProvider.client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return emptyList<MediaSearchResult>() to emptyMap()
            val body = resp.body?.string()?.trim().orEmpty()
            if (!body.startsWith("[")) return emptyList<MediaSearchResult>() to emptyMap()
            val data = JSONArray(body)
            return mapReleases(data)
        }
    }

    fun fetchEpisodes(releaseId: Int): List<AniEpisode> {
        val url = "https://anilibria.top/api/v1/anime/releases/$releaseId"
        HttpClientProvider.client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
            val detail = JSONObject(resp.body?.string().orEmpty())
            val eps = detail.optJSONArray("episodes") ?: return emptyList()
            val out = mutableListOf<AniEpisode>()
            for (idx in 0 until eps.length()) {
                val ep = eps.optJSONObject(idx) ?: continue
                val ord = if (ep.has("ordinal") && !ep.isNull("ordinal")) ep.optDouble("ordinal").toInt() else null
                val sort = if (ep.has("sort_order") && !ep.isNull("sort_order")) ep.optInt("sort_order") else null
                val num = ord ?: sort ?: (idx + 1)
                val name = ep.optNullableString("name") ?: "Серия $num"
                val durSec = if (ep.has("duration") && !ep.isNull("duration")) ep.optInt("duration") else 1440
                val mins = max(1, durSec / 60)
                val previewObj = ep.optJSONObject("preview")
                val previewPath = previewObj?.optJSONObject("optimized")?.optNullableString("src")
                    ?: previewObj?.optJSONObject("optimized")?.optNullableString("preview")
                    ?: previewObj?.optNullableString("src")
                    ?: previewObj?.optNullableString("preview")
                val streamStr = ep.optNullableString("hls_1080")
                    ?: ep.optNullableString("hls_720")
                    ?: ep.optNullableString("hls_480")

                out.add(AniEpisode(num, name, mins, buildImageURL(previewPath), streamStr))
            }
            return out
        }
    }

    private fun mapReleases(releases: JSONArray): Pair<List<MediaSearchResult>, Map<String, Int>> {
        val items = mutableListOf<MediaSearchResult>()
        val counts = mutableMapOf<String, Int>()

        for (i in 0 until releases.length()) {
            val rel = releases.optJSONObject(i) ?: continue
            val id = rel.optInt("id")
            val key = "anilibria_$id"
            val nameObj = rel.optJSONObject("name")
            val mainName = nameObj?.optCleanString("main").orEmpty()
            val engName = nameObj?.optCleanString("english").orEmpty()
            val title = mainName.ifEmpty { engName.ifEmpty { "Аниме" } }
            val orig = engName.ifEmpty { title }
            val year = if (rel.has("year") && !rel.isNull("year")) rel.optInt("year").toString() else "—"
            val epCount = if (rel.has("episodes_total") && !rel.isNull("episodes_total")) rel.optInt("episodes_total") else 12
            counts[key] = epCount

            val genresArr = rel.optJSONArray("genres")
            val genreNames = if (genresArr != null) {
                (0 until genresArr.length()).mapNotNull {
                    genresArr.optJSONObject(it)?.optCleanString("name")?.lowercase()?.takeIf { g -> g.isNotEmpty() }
                }
            } else {
                emptyList()
            }
            val genreStr = if (genreNames.isEmpty()) "аниме" else genreNames.joinToString(", ")

            val posterObj = rel.optJSONObject("poster")
            val optPosterObj = posterObj?.optJSONObject("optimized")
            val posterPath = optPosterObj?.optNullableString("src")
                ?: optPosterObj?.optNullableString("preview")
                ?: optPosterObj?.optNullableString("thumbnail")
                ?: posterObj?.optNullableString("src")
                ?: posterObj?.optNullableString("preview")
                ?: posterObj?.optNullableString("thumbnail")
            val shikimoriId = rel.optJSONObject("shikimori")?.let { s ->
                if (s.has("id") && !s.isNull("id")) s.optInt("id").takeIf { it > 0 } else null
            }
            val posterURL = buildImageURL(posterPath)
                ?: shikimoriId?.let { "https://shikimori.one/system/animes/original/$it.jpg" }
            val desc = rel.optNullableString("description") ?: "Аниме-сериал ($epCount серий)."

            items.add(
                MediaSearchResult(
                    id = key,
                    normalizedKey = key,
                    providerName = "Аниме",
                    title = title,
                    originalTitle = orig,
                    year = year,
                    rating = 8.3,
                    genre = genreStr,
                    description = desc,
                    isSeries = epCount != 1,
                    posterURL = posterURL,
                    backdropURL = posterURL,
                    pageURL = "https://anilibria.top"
                )
            )
        }
        return items to counts
    }

    private fun buildImageURL(path: String?): String? {
        if (path.isNullOrBlank() || path.equals("null", ignoreCase = true)) return null
        if (path.startsWith("http")) return path
        val normalized = if (path.startsWith("/")) path else "/$path"
        return "https://anilibria.top$normalized"
    }
}

// MARK: - Kinopoisk Unofficial API

private object KinopoiskClient {
    fun fetchCollection(type: String, apiKey: String): List<MediaSearchResult> {
        val url = "https://kinopoiskapiunofficial.tech/api/v2.2/films/collections?type=$type&page=1"
        val req = Request.Builder()
            .url(url)
            .header("X-API-KEY", apiKey)
            .header("Content-Type", "application/json")
            .build()

        val client = HttpClientProvider.client.newBuilder().readTimeout(10, TimeUnit.SECONDS).build()
        client.newCall(req).execute().use { resp ->
            val root = JSONObject(resp.body?.string().orEmpty())
            val items = root.optJSONArray("items") ?: return emptyList()
            val out = mutableListOf<MediaSearchResult>()
            for (i in 0 until items.length()) {
                val f = items.optJSONObject(i) ?: continue
                val nameRu = f.optCleanString("nameRu")
                val nameOrig = f.optCleanString("nameOriginal")
                val title = nameRu.ifEmpty { nameOrig }
                if (title.isEmpty()) continue
                val fType = f.optCleanString("type")
                val isSeries = fType == "TV_SERIES" || fType == "MINI_SERIES" || fType == "TV_SHOW"
                val poster = f.optNullableString("posterUrl") ?: f.optNullableString("posterUrlPreview")
                val genres = extractGenres(f.optJSONArray("genres"))
                val kpId = f.optInt("kinopoiskId")
                val year = if (f.has("year") && !f.isNull("year")) f.optInt("year").toString() else "—"
                val rating = f.optSafeDouble("ratingKinopoisk", 7.5)
                val desc = f.optNullableString("description") ?: "Описание отсутствует."

                out.add(
                    MediaSearchResult(
                        id = "kp_$kpId",
                        normalizedKey = "kp_$kpId",
                        providerName = if (isSeries) "Сериалы" else "Фильмы",
                        title = title,
                        originalTitle = nameOrig.ifEmpty { title },
                        year = year,
                        rating = rating,
                        genre = genres.ifEmpty { if (isSeries) "сериал" else "фильм" },
                        description = desc,
                        isSeries = isSeries,
                        posterURL = poster,
                        backdropURL = poster,
                        pageURL = "https://rutube.ru"
                    )
                )
            }
            return out
        }
    }

    fun search(query: String, apiKey: String): List<MediaSearchResult> {
        val url = "https://kinopoiskapiunofficial.tech/api/v2.1/films/search-by-keyword?keyword=${Uri.encode(query)}&page=1"
        val req = Request.Builder()
            .url(url)
            .header("X-API-KEY", apiKey)
            .header("Content-Type", "application/json")
            .build()

        val client = HttpClientProvider.client.newBuilder().readTimeout(10, TimeUnit.SECONDS).build()
        client.newCall(req).execute().use { resp ->
            val root = JSONObject(resp.body?.string().orEmpty())
            val films = root.optJSONArray("films") ?: return emptyList()
            val out = mutableListOf<MediaSearchResult>()
            for (i in 0 until films.length()) {
                val f = films.optJSONObject(i) ?: continue
                val nameRu = f.optCleanString("nameRu")
                val nameEn = f.optCleanString("nameEn")
                val title = nameRu.ifEmpty { nameEn }
                if (title.isEmpty()) continue
                val fType = f.optCleanString("type")
                val isSeries = fType == "TV_SERIES" || fType == "MINI_SERIES" || fType == "TV_SHOW"
                val poster = f.optNullableString("posterUrl") ?: f.optNullableString("posterUrlPreview")
                val genres = extractGenres(f.optJSONArray("genres"))
                val filmId = f.optInt("filmId")
                val year = f.optNullableString("year") ?: "—"
                val rating = f.optCleanString("rating").toDoubleOrNull() ?: 7.4
                val desc = f.optNullableString("description") ?: "Описание отсутствует."

                out.add(
                    MediaSearchResult(
                        id = "kp_$filmId",
                        normalizedKey = "kp_$filmId",
                        providerName = if (isSeries) "Сериалы" else "Фильмы",
                        title = title,
                        originalTitle = nameEn.ifEmpty { title },
                        year = year,
                        rating = rating,
                        genre = genres.ifEmpty { if (isSeries) "сериал" else "фильм" },
                        description = desc,
                        isSeries = isSeries,
                        posterURL = poster,
                        backdropURL = poster,
                        pageURL = "https://rutube.ru"
                    )
                )
            }
            return out
        }
    }

    private fun extractGenres(arr: JSONArray?): String {
        if (arr == null) return ""
        return (0 until arr.length())
            .mapNotNull { arr.optJSONObject(it)?.optString("genre")?.takeIf { g -> g.isNotEmpty() } }
            .joinToString(", ")
    }
}

// MARK: - Автопереводчик на русский

private object RussianTextHelper {
    private val cache = ConcurrentHashMap<String, String>()
    private val cyrillicRegex = Regex("""[А-Яа-яЁё]""")

    private val genreMap = mapOf(
        "drama" to "драма", "crime" to "криминал", "comedy" to "комедия",
        "science-fiction" to "фантастика", "sci-fi" to "фантастика", "sci-fi & fantasy" to "фантастика",
        "fantasy" to "фэнтези", "thriller" to "триллер", "action" to "боевик",
        "action & adventure" to "боевик, приключения", "adventure" to "приключения",
        "mystery" to "детектив", "horror" to "ужасы", "romance" to "мелодрама",
        "supernatural" to "мистика", "war" to "военный", "history" to "история",
        "family" to "семейный", "kids & family" to "семейный", "anime" to "аниме"
    )

    val knownSeriesRuByEn = mapOf(
        "breaking bad" to "Во все тяжкие",
        "better call saul" to "Лучше звоните Соулу",
        "shameless" to "Бесстыжие",
        "game of thrones" to "Игра престолов",
        "stranger things" to "Очень странные дела",
        "the boys" to "Пацаны",
        "peaky blinders" to "Острые козырьки",
        "sherlock" to "Шерлок",
        "dexter" to "Декстер",
        "house" to "Доктор Хаус",
        "the walking dead" to "Ходячие мертвецы",
        "friends" to "Друзья",
        "the office" to "Офис",
        "supernatural" to "Сверхъестественное",
        "the sopranos" to "Клан Сопрано",
        "rick and morty" to "Рик и Морти",
        "vikings" to "Викинги",
        "chernobyl" to "Чернобыль",
        "arcane" to "Аркейн",
        "the last of us" to "Одни из нас",
        "wednesday" to "Уэнсдей",
        "fallout" to "Фоллаут",
        "the boy's word: blood on the asphalt" to "Слово пацана. Кровь на асфальте",
        "the boy's word" to "Слово пацана"
    )

    fun translateGenres(genres: List<String>?): String {
        if (genres.isNullOrEmpty()) return "фильм"
        return genres.joinToString(", ") { genreMap[it.lowercase()] ?: it.lowercase() }
    }

    fun hasCyrillic(text: String): Boolean = cyrillicRegex.containsMatchIn(text)

    fun knownRussianTitle(englishTitle: String): String? =
        knownSeriesRuByEn[englishTitle.trim().lowercase()]

    fun translateToRussian(text: String): String {
        val trimmed = text.trim()
        if (trimmed.isEmpty() || hasCyrillic(trimmed)) return trimmed
        knownRussianTitle(trimmed)?.let { return it }

        val cacheKey = "ru:$trimmed"
        cache[cacheKey]?.let { return it }

        val translated = callTranslateAPI(trimmed, "en", "ru", 450) ?: trimmed
        cache[cacheKey] = translated
        return translated
    }

    fun translateBatchToRussian(titles: List<String>): List<String> {
        if (titles.isEmpty()) return emptyList()
        val joined = titles.joinToString("\n")
        val cacheKey = "batch:$joined"
        cache[cacheKey]?.let { cached ->
            val parts = cached.split("\n")
            if (parts.size == titles.size) return parts
        }
        val translated = callTranslateAPI(joined, "en", "ru", 2500)
        if (translated != null) {
            val parts = translated.split("\n").map { it.trim() }
            if (parts.size == titles.size) {
                cache[cacheKey] = parts.joinToString("\n")
                return parts
            }
        }
        return titles
    }

    fun translateQueryToEnglish(query: String): String {
        val trimmed = query.trim()
        if (!hasCyrillic(trimmed)) return trimmed
        val lower = trimmed.lowercase()
        knownSeriesRuByEn.entries.firstOrNull { it.value.lowercase() == lower }?.let { return it.key }
        val cacheKey = "en:$lower"
        cache[cacheKey]?.let { return it }
        val translated = callTranslateAPI(trimmed, "ru", "en", 200) ?: trimmed
        cache[cacheKey] = translated
        return translated
    }

    private fun callTranslateAPI(text: String, from: String, to: String, maxChars: Int): String? {
        val url = Uri.parse("https://translate.googleapis.com/translate_a/single").buildUpon()
            .appendQueryParameter("client", "gtx")
            .appendQueryParameter("sl", from)
            .appendQueryParameter("tl", to)
            .appendQueryParameter("dt", "t")
            .appendQueryParameter("q", text.take(maxChars))
            .build()
            .toString()

        val client = HttpClientProvider.client.newBuilder().readTimeout(5, TimeUnit.SECONDS).build()
        return runCatching {
            client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
                val root = JSONArray(resp.body?.string().orEmpty())
                val sentences = root.optJSONArray(0) ?: return@use null
                val sb = StringBuilder()
                for (i in 0 until sentences.length()) {
                    sb.append(sentences.optJSONArray(i)?.optString(0).orEmpty())
                }
                sb.toString().ifEmpty { null }
            }
        }.getOrNull()
    }
}

// MARK: - TVMaze API

private object TVMazeClient {
    data class TVMazeEpisode(
        val number: Int,
        val title: String,
        val duration: Int,
        val previewURL: String?
    )

    data class TVMazeSeason(
        val season: Int,
        val episodes: List<TVMazeEpisode>
    )

    private val htmlTagRegex = Regex("""<[^>]+>""")

    fun fetchTopCatalog(): List<MediaSearchResult> {
        val url = "https://api.tvmaze.com/shows?page=0"
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .build()
        HttpClientProvider.client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return emptyList()
            val body = resp.body?.string()?.trim().orEmpty()
            if (!body.startsWith("[")) return emptyList()
            val arr = JSONArray(body)
            val shows = (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
            val filtered = shows.filter { show ->
                val avg = safeDouble(show.optJSONObject("rating"), "average", 0.0)
                val img = show.optJSONObject("image")
                val hasImg = img != null && (img.optNullableString("original") != null || img.optNullableString("medium") != null)
                avg >= 7.5 && hasImg
            }.sortedWith(
                compareByDescending<JSONObject> {
                    RussianTextHelper.knownRussianTitle(it.optCleanString("name")) != null
                }.thenByDescending {
                    safeDouble(it.optJSONObject("rating"), "average", 0.0)
                }
            ).take(40)

            return filtered.map { mapShow(it, translate = false) }
        }
    }

    suspend fun searchRussianFriendly(query: String): List<MediaSearchResult> = withContext(Dispatchers.IO) {
        val engQuery = RussianTextHelper.translateQueryToEnglish(query)
        val url = "https://api.tvmaze.com/search/shows?q=${Uri.encode(engQuery)}"
        val req = Request.Builder()
            .url(url)
            .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
            .build()
        val shows = HttpClientProvider.client.newCall(req).execute().use { resp ->
            if (!resp.isSuccessful) return@use emptyList<JSONObject>()
            val body = resp.body?.string()?.trim().orEmpty()
            if (!body.startsWith("[")) return@use emptyList()
            val arr = JSONArray(body)
            (0 until arr.length()).take(10).mapNotNull { arr.optJSONObject(it)?.optJSONObject("show") }
        }
        coroutineScope {
            shows.mapIndexed { idx, show ->
                async { idx to mapShow(show, translate = true) }
            }.awaitAll().sortedBy { it.first }.map { it.second }
        }
    }

    private fun safeDouble(obj: JSONObject?, key: String, fallback: Double): Double {
        if (obj == null || !obj.has(key) || obj.isNull(key)) return fallback
        val v = obj.optDouble(key, fallback)
        return if (v.isNaN() || v.isInfinite()) fallback else v
    }

    suspend fun fetchRussianEpisodes(showId: Int): List<TVMazeSeason> = withContext(Dispatchers.IO) {
        val url = "https://api.tvmaze.com/shows/$showId/episodes"
        val arr = HttpClientProvider.client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
            JSONArray(resp.body?.string().orEmpty())
        }
        val grouped = linkedMapOf<Int, MutableList<JSONObject>>()
        for (i in 0 until arr.length()) {
            val ep = arr.optJSONObject(i) ?: continue
            val season = ep.optInt("season", 1)
            grouped.getOrPut(season) { mutableListOf() }.add(ep)
        }

        coroutineScope {
            grouped.entries.map { (seasonNum, rawEps) ->
                async {
                    val engNames = rawEps.mapIndexed { idx, ep ->
                        val num = if (ep.has("number") && !ep.isNull("number")) ep.optInt("number") else idx + 1
                        ep.optNullableString("name") ?: "Episode $num"
                    }
                    val ruNames = RussianTextHelper.translateBatchToRussian(engNames)
                    val mapped = rawEps.mapIndexed { idx, ep ->
                        val num = if (ep.has("number") && !ep.isNull("number")) ep.optInt("number") else idx + 1
                        val ruTitle = ruNames.getOrNull(idx)?.takeIf { it.isNotEmpty() } ?: "Серия $num"
                        val img = ep.optJSONObject("image")
                        val preview = img?.optNullableString("original") ?: img?.optNullableString("medium")
                        val runtime = if (ep.has("runtime") && !ep.isNull("runtime")) ep.optInt("runtime") else 45
                        TVMazeEpisode(num, ruTitle, runtime, preview)
                    }
                    TVMazeSeason(seasonNum, mapped)
                }
            }.awaitAll().sortedBy { it.season }
        }
    }

    private fun mapShow(show: JSONObject, translate: Boolean): MediaSearchResult {
        val id = show.optInt("id")
        val engName = show.optCleanString("name")
        val ruTitle = if (translate) {
            RussianTextHelper.translateToRussian(engName)
        } else {
            RussianTextHelper.knownRussianTitle(engName) ?: engName
        }
        val cleanSummary = show.optCleanString("summary").replace(htmlTagRegex, "")
        val desc = when {
            cleanSummary.isEmpty() -> "Описание отсутствует."
            translate -> RussianTextHelper.translateToRussian(cleanSummary)
            else -> cleanSummary
        }
        val year = show.optCleanString("premiered").take(4).ifEmpty { "—" }
        val img = show.optJSONObject("image")
        val hiRes = img?.optNullableString("original") ?: img?.optNullableString("medium")
        val genresArr = show.optJSONArray("genres")
        val genres = if (genresArr != null) {
            (0 until genresArr.length()).mapNotNull { genresArr.optString(it).takeIf { s -> s.isNotEmpty() } }
        } else {
            null
        }
        val avg = safeDouble(show.optJSONObject("rating"), "average", 7.6)
        val rating = if (avg > 0.0) avg else 7.6

        return MediaSearchResult(
            id = "tvmaze_$id",
            normalizedKey = "tvmaze_$id",
            providerName = "Сериалы",
            title = ruTitle,
            originalTitle = engName,
            year = year,
            rating = rating,
            genre = RussianTextHelper.translateGenres(genres),
            description = desc,
            isSeries = true,
            posterURL = hiRes,
            backdropURL = hiRes,
            pageURL = "https://www.tvmaze.com/shows/$id"
        )
    }
}

// MARK: - TMDB API

private object TMDBClient {
    fun discover(mediaType: String, genreId: Int?, apiKey: String): List<MediaSearchResult> {
        var url = "https://api.themoviedb.org/3/discover/$mediaType?api_key=$apiKey&language=ru-RU&sort_by=popularity.desc&vote_count.gte=100"
        if (genreId != null) url += "&with_genres=$genreId"
        HttpClientProvider.client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
            val results = JSONObject(resp.body?.string().orEmpty()).optJSONArray("results") ?: return emptyList()
            return mapItems(results, mediaType)
        }
    }

    fun search(query: String, apiKey: String): List<MediaSearchResult> {
        val url = "https://api.themoviedb.org/3/search/multi?api_key=$apiKey&language=ru-RU&query=${Uri.encode(query)}"
        HttpClientProvider.client.newCall(Request.Builder().url(url).build()).execute().use { resp ->
            val results = JSONObject(resp.body?.string().orEmpty()).optJSONArray("results") ?: return emptyList()
            return mapItems(results, null)
        }
    }

    suspend fun fetchSeasonsWithRussianEpisodes(tvId: Int, apiKey: String): List<TVMazeClient.TVMazeSeason> = withContext(Dispatchers.IO) {
        val tvUrl = "https://api.themoviedb.org/3/tv/$tvId?api_key=$apiKey&language=ru-RU"
        val seasonsArr = HttpClientProvider.client.newCall(Request.Builder().url(tvUrl).build()).execute().use { resp ->
            JSONObject(resp.body?.string().orEmpty()).optJSONArray("seasons") ?: return@withContext emptyList()
        }
        val validSeasons = (0 until seasonsArr.length()).mapNotNull { seasonsArr.optJSONObject(it) }
            .filter { it.optInt("season_number") > 0 && it.optInt("episode_count") > 0 }

        coroutineScope {
            validSeasons.map { season ->
                async {
                    val sNum = season.optInt("season_number")
                    val epCount = season.optInt("episode_count")
                    val sUrl = "https://api.themoviedb.org/3/tv/$tvId/season/$sNum?api_key=$apiKey&language=ru-RU"
                    val eps = runCatching {
                        HttpClientProvider.client.newCall(Request.Builder().url(sUrl).build()).execute().use { resp ->
                            JSONObject(resp.body?.string().orEmpty()).optJSONArray("episodes")
                        }
                    }.getOrNull()

                    val mapped = if (eps != null && eps.length() > 0) {
                        (0 until eps.length()).mapNotNull { idx ->
                            val ep = eps.optJSONObject(idx) ?: return@mapNotNull null
                            val epNum = ep.optInt("episode_number")
                            val name = ep.optNullableString("name") ?: "Серия $epNum"
                            val still = ep.optNullableString("still_path")
                                ?.let { "https://image.tmdb.org/t/p/w500$it" }
                            val runtime = if (ep.has("runtime") && !ep.isNull("runtime")) ep.optInt("runtime") else 45
                            TVMazeClient.TVMazeEpisode(epNum, name, runtime, still)
                        }
                    } else {
                        (1..epCount).map { TVMazeClient.TVMazeEpisode(it, "Серия $it", 45, null) }
                    }
                    TVMazeClient.TVMazeSeason(sNum, mapped)
                }
            }.awaitAll().sortedBy { it.season }
        }
    }

    private fun mapItems(items: JSONArray, forcedType: String?): List<MediaSearchResult> {
        val out = mutableListOf<MediaSearchResult>()
        for (i in 0 until items.length()) {
            val item = items.optJSONObject(i) ?: continue
            val type = forcedType ?: item.optNullableString("media_type") ?: if (item.has("title")) "movie" else "tv"
            if (type != "movie" && type != "tv") continue
            val title = item.optNullableString("title") ?: item.optCleanString("name")
            if (title.isEmpty()) continue
            val isSeries = type == "tv"
            val dateStr = item.optNullableString("release_date") ?: item.optCleanString("first_air_date")
            val year = dateStr.take(4).ifEmpty { "—" }
            val origTitle = item.optNullableString("original_title") ?: item.optNullableString("original_name") ?: title
            val poster = item.optNullableString("poster_path")?.let { "https://image.tmdb.org/t/p/w780$it" }
            val backdrop = item.optNullableString("backdrop_path")?.let { "https://image.tmdb.org/t/p/w1280$it" }
            val rating = item.optSafeDouble("vote_average", 7.0)
            val desc = item.optNullableString("overview") ?: "Описание отсутствует."
            val id = item.optInt("id")

            out.add(
                MediaSearchResult(
                    id = "tmdb_${type}_$id",
                    normalizedKey = "tmdb_${type}_$id",
                    providerName = if (isSeries) "Сериалы" else "Фильмы",
                    title = title,
                    originalTitle = origTitle,
                    year = year,
                    rating = rating,
                    genre = if (isSeries) "сериал" else "фильм",
                    description = desc,
                    isSeries = isSeries,
                    posterURL = poster,
                    backdropURL = backdrop ?: poster,
                    pageURL = "https://rutube.ru"
                )
            )
        }
        return out
    }
}

// MARK: - Умный поиск по коротким названиям

private object SearchQueryHelper {
    private val shortcuts = mapOf(
        "джо джо" to "ДжоДжо", "джоджо" to "ДжоДжо", "jojo" to "JoJo", "жжба" to "ДжоДжо",
        "аот" to "Атака титанов", "aot" to "Атака титанов", "титаны" to "Атака титанов", "атака" to "Атака титанов",
        "гуль" to "Токийский гуль", "бензопила" to "Человек-бензопила",
        "клинок" to "Клинок, рассекающий демонов", "крд" to "Клинок, рассекающий демонов",
        "магичка" to "Магическая битва", "маг битва" to "Магическая битва",
        "мга" to "Моя геройская академия", "геройка" to "Моя геройская академия",
        "ван пис" to "Ван-Пис", "ванпис" to "Ван-Пис",
        "хантер" to "Охотник х Охотник", "тетрадь" to "Тетрадь смерти", "тетрадка" to "Тетрадь смерти",
        "волейбол" to "Волейбол", "блю лок" to "Синяя тюрьма", "блюлок" to "Синяя тюрьма",
        "куроко" to "Баскетбол Куроко", "тяжкие" to "Во все тяжкие", "во все" to "Во все тяжкие",
        "бб" to "Во все тяжкие", "соул" to "Лучше звоните Соулу",
        "бесстыжие" to "Бесстыжие", "пацан" to "Слово пацана", "слово" to "Слово пацана",
        "ип" to "Игра престолов", "престолы" to "Игра престолов",
        "осд" to "Очень странные дела", "странные дела" to "Очень странные дела",
        "козырьки" to "Острые козырьки", "гп" to "Гарри Поттер", "поттер" to "Гарри Поттер",
        "чп" to "Человек-паук", "паук" to "Человек-паук", "жч" to "Железный человек",
        "бэтс" to "Тёмный рыцарь", "бэтмен" to "Тёмный рыцарь",
        "дедпул" to "Дэдпул", "дэдпул" to "Дэдпул", "уик" to "Джон Уик",
        "интерстелар" to "Интерстеллар", "шоушенк" to "Побег из Шоушенка", "миля" to "Зелёная миля",
        "операция ы" to "Операция «Ы»", "операцияы" to "Операция «Ы»",
        "кин дза дза" to "Кин-дза-дза!", "киндзадза" to "Кин-дза-дза!",
        "т 34" to "Т-34", "т34" to "Т-34", "ирония судьбы" to "Ирония судьбы",
        "служебный роман" to "Служебный роман", "с легким паром" to "Ирония судьбы",
        "белое солнце" to "Белое солнце пустыни", "джентльмены удачи" to "Джентльмены удачи",
        "иван васильевич" to "Иван Васильевич меняет профессию",
        "бриллиантовая рука" to "Бриллиантовая рука", "кавказская пленница" to "Кавказская пленница",
        "собачье сердце" to "Собачье сердце"
    )

    data class Expanded(
        val primary: String,
        val animeTerms: List<String>,
        val allSearchTerms: List<String>
    )

    fun expand(raw: String): Expanded {
        val lower = raw.lowercase().replace('ё', 'е').trim()
        val compact = lower.replace(" ", "")
        val mapped = shortcuts[lower] ?: shortcuts[compact]
        val primary = mapped ?: raw

        val animeList = mutableListOf(primary)
        if (compact != lower && compact.length >= 4) animeList.add(compact)
        if (!primary.equals(raw, ignoreCase = true)) animeList.add(raw)
        val uniqueAnime = animeList.distinctBy { it.lowercase() }

        val allTerms = (uniqueAnime + compact).distinctBy { it.lowercase() }
        return Expanded(primary, uniqueAnime, allTerms)
    }

    fun matchesLocal(item: MediaSearchResult, terms: List<String>): Boolean {
        val titleNorm = item.title.lowercase().replace('ё', 'е')
        val titleCompact = titleNorm.replace(" ", "")
        val origNorm = item.originalTitle.lowercase()
        val origCompact = origNorm.replace(" ", "")

        return terms.any { term ->
            val t = term.lowercase().replace('ё', 'е')
            val tCompact = t.replace(" ", "")
            titleNorm.contains(t) || origNorm.contains(t) ||
                titleCompact.contains(tCompact) || origCompact.contains(tCompact)
        }
    }
}
