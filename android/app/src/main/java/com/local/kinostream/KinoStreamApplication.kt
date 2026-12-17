package com.local.kinostream

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.disk.DiskCache
import coil.memory.MemoryCache
import com.local.kinostream.data.AccountSync
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.KinoDatabase
import com.local.kinostream.data.PlayerSettings
import com.local.kinostream.data.SearchHistoryStore
import okhttp3.Dispatcher
import okhttp3.Response
import java.io.IOException

class KinoStreamApplication : Application(), ImageLoaderFactory {
    override fun onCreate() {
        super.onCreate()
        PlayerSettings.init(this)
        SearchHistoryStore.init(this)
        KinoDatabase.init(this)
        AccountSync.init(this)
    }

    override fun newImageLoader(): ImageLoader {
        val dispatcher = Dispatcher().apply {
            maxRequests = 48
            maxRequestsPerHost = 12
        }

        val imageClient = HttpClientProvider.client.newBuilder()
            .dispatcher(dispatcher)
            .retryOnConnectionFailure(true)
            .addInterceptor { chain ->
                val request = chain.request().newBuilder()
                    .header("User-Agent", HttpClientProvider.MOBILE_USER_AGENT)
                    .header("Accept", "image/webp,image/apng,image/*,*/*;q=0.8")
                    .build()

                var attempt = 0
                var lastError: IOException? = null
                while (attempt < 3) {
                    try {
                        val response: Response = chain.proceed(request)
                        if (response.isSuccessful || response.code !in listOf(429, 500, 502, 503, 504)) {
                            return@addInterceptor response
                        }
                        response.close()
                    } catch (e: IOException) {
                        lastError = e
                    }
                    attempt++
                    if (attempt < 3) {
                        try {
                            Thread.sleep(250L * attempt)
                        } catch (_: InterruptedException) {
                            break
                        }
                    }
                }
                throw lastError ?: IOException("Image request failed")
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
