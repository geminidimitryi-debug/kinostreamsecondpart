package com.local.kinostream

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.disk.DiskCache
import coil.memory.MemoryCache
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.KinoDatabase
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.SearchHistoryStore

class KinoStreamApplication : Application(), ImageLoaderFactory {
    override fun onCreate() {
        super.onCreate()
        PlayerSettings.init(this)
        SearchHistoryStore.init(this)
        KinoDatabase.init(this)
    }

    override fun newImageLoader(): ImageLoader {
        val imageClient = HttpClientProvider.client.newBuilder()
            .addInterceptor { chain ->
                val req = chain.request().newBuilder()
                    .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
                    .build()
                chain.proceed(req)
            }
            .build()

        return ImageLoader.Builder(this)
            .okHttpClient(imageClient)
            .memoryCache {
                MemoryCache.Builder(this)
                    .maxSizeBytes(80 * 1024 * 1024)
                    .build()
            }
            .diskCache {
                DiskCache.Builder()
                    .directory(cacheDir.resolve("poster_cache"))
                    .maxSizeBytes(200L * 1024 * 1024)
                    .build()
            }
            .crossfade(true)
            .build()
    }
}
