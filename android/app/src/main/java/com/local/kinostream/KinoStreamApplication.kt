package com.local.kinostream

import android.app.ActivityManager
import android.app.Application
import android.app.UiModeManager
import android.content.Context
import android.content.res.Configuration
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
        val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        val uiMode = getSystemService(Context.UI_MODE_SERVICE) as? UiModeManager
        val isTv = uiMode?.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION
        val isLowRam = am?.isLowRamDevice == true || (am?.memoryClass ?: 256) <= 192 || isTv

        val dispatcher = Dispatcher().apply {
            maxRequests = if (isLowRam) 10 else 24
            maxRequestsPerHost = if (isLowRam) 4 else 8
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
                while (attempt < 2) {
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
                    if (attempt < 2) {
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
            .allowRgb565(true)
            .memoryCache {
                MemoryCache.Builder(this)
                    .maxSizePercent(if (isLowRam) 0.15 else 0.22)
                    .build()
            }
            .diskCache {
                DiskCache.Builder()
                    .directory(cacheDir.resolve("poster_cache"))
                    .maxSizeBytes(if (isLowRam) 100L * 1024 * 1024 else 200L * 1024 * 1024)
                    .build()
            }
            .crossfade(!isLowRam)
            .build()
    }
}
