package com.local.kinostream.ui.player

import android.annotation.SuppressLint
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.JavascriptInterface
import android.webkit.WebChromeClient
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebSettings
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.viewinterop.AndroidView
import com.local.kinostream.data.HttpClientProvider
import com.local.kinostream.data.SeekCommand
import org.json.JSONObject
import java.io.ByteArrayInputStream

@SuppressLint("SetJavaScriptEnabled")
@Composable
fun AdBlockWebPlayerView(
    url: String,
    season: Int = 1,
    episode: Int = 1,
    enableStreamSniffer: Boolean = false,
    startTimeSeconds: Double,
    seekCommand: SeekCommand?,
    onDirectStreamFound: ((String, Map<String, String>) -> Unit)? = null,
    onProgress: (Double, Double) -> Unit,
    modifier: Modifier = Modifier
) {
    val latestOnStream by rememberUpdatedState(onDirectStreamFound)
    val latestOnProgress by rememberUpdatedState(onProgress)
    var webViewRef by remember { mutableStateOf<WebView?>(null) }
    var lastSeekId by remember { mutableStateOf<String?>(null) }

    val preparedUrl = remember(url) {
        val uri = runCatching { Uri.parse(url) }.getOrNull()
        val host = uri?.host?.lowercase().orEmpty()
        if (host.contains("rutube") && uri != null && uri.getQueryParameter("autoplay") == null) {
            uri.buildUpon().appendQueryParameter("autoplay", "1").build().toString()
        } else {
            url
        }
    }

    val snifferScript = remember(enableStreamSniffer) {
        if (!enableStreamSniffer) "" else """
        (function() {
            if (window.__kpSnifferInstalled) return;
            window.__kpSnifferInstalled = true;
            window.__kpSentURLs = new Set();

            function isAdOrAsset(u) {
                const low = u.toLowerCase();
                const bad = [
                    'doubleclick', 'googlesyndication', 'yandex', 'preroll', 'vast',
                    'banner', '/ads/', 'adserver', 'promo', 'trailer', 'preview', 'thumb',
                    '.vtt', '.srt', '.jpg', '.jpeg', '.png', '.webp', '.svg', '.css', '.js', '.woff', '.ico'
                ];
                return bad.some(k => low.includes(k));
            }

            function isBinarySegment(u) {
                const low = u.toLowerCase().split('?')[0];
                return low.endsWith('.ts') || low.endsWith('.m4s') || low.endsWith('.m4a')
                    || low.endsWith('.m4v') || low.endsWith('.mp4') || low.endsWith('.aac')
                    || low.endsWith('.webm') || low.endsWith('.key');
            }

            function isVideoStreamURL(u) {
                const low = u.toLowerCase();
                if (!low.startsWith('http') || low.startsWith('blob:') || isAdOrAsset(low)) return false;
                return low.includes('.m3u8')
                    || low.includes('m3u8')
                    || low.includes('/hls/')
                    || low.includes('manifest')
                    || low.includes('playlist')
                    || low.includes('.mp4');
            }

            window.__kpSendStream = function(rawUrl, delayMs) {
                if (!rawUrl || typeof rawUrl !== 'string') return;
                try {
                    const abs = new URL(rawUrl, window.location.href).href;
                    if (!abs.startsWith('http') || abs.startsWith('blob:') || isAdOrAsset(abs)) return;
                    if (window.__kpSentURLs.has(abs)) return;
                    window.__kpSentURLs.add(abs);

                    const payload = JSON.stringify({
                        url: abs,
                        referer: window.location.href,
                        origin: window.location.origin,
                        cookie: document.cookie || ''
                    });

                    const send = () => {
                        try {
                            if (window.KinoAndroidBridge) {
                                window.KinoAndroidBridge.onDirectStream(payload);
                            }
                        } catch (e) {}
                    };

                    if (delayMs > 0) setTimeout(send, delayMs); else send();
                } catch (e) {}
            };

            function inspectCandidate(rawUrl) {
                if (!rawUrl || typeof rawUrl !== 'string') return;
                try {
                    const abs = new URL(rawUrl, window.location.href).href;
                    if (isVideoStreamURL(abs)) window.__kpSendStream(abs, 700);
                } catch (e) {}
            }

            const origFetch = window.fetch;
            if (origFetch) {
                window.fetch = function(input, init) {
                    const reqUrl = (typeof input === 'string') ? input : (input && input.url);
                    inspectCandidate(reqUrl);
                    const promise = origFetch.apply(this, arguments);
                    promise.then(res => {
                        try {
                            const finalUrl = (res && res.url) ? res.url : reqUrl;
                            if (!finalUrl || isAdOrAsset(finalUrl) || isBinarySegment(finalUrl)) return;
                            const ct = ((res.headers && res.headers.get('content-type')) || '').toLowerCase();
                            const maybePlaylist = ct.includes('mpegurl') || ct.includes('text/plain')
                                || ct.includes('application/vnd.apple') || ct === ''
                                || finalUrl.toLowerCase().includes('hls')
                                || finalUrl.toLowerCase().includes('master')
                                || finalUrl.toLowerCase().includes('.txt');
                            if (maybePlaylist && res.clone) {
                                res.clone().text().then(txt => {
                                    if (txt && txt.trimStart().startsWith('#EXTM3U')) {
                                        window.__kpSendStream(finalUrl, 600);
                                    }
                                }).catch(() => {});
                            }
                        } catch (e) {}
                    }).catch(() => {});
                    return promise;
                };
            }

            const origOpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function(method, url) {
                this.__kpURL = url;
                inspectCandidate(url);
                return origOpen.apply(this, arguments);
            };
            const origSend = XMLHttpRequest.prototype.send;
            XMLHttpRequest.prototype.send = function() {
                this.addEventListener('load', function() {
                    try {
                        if (this.responseType && this.responseType !== 'text') return;
                        const txt = this.responseText;
                        if (typeof txt === 'string' && txt.trimStart().startsWith('#EXTM3U')) {
                            window.__kpSendStream(this.responseURL || this.__kpURL, 600);
                        }
                    } catch (e) {}
                });
                return origSend.apply(this, arguments);
            };

            const srcDesc = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, 'src');
            if (srcDesc && srcDesc.set) {
                Object.defineProperty(HTMLMediaElement.prototype, 'src', {
                    get: srcDesc.get,
                    set: function(val) {
                        inspectCandidate(val);
                        return srcDesc.set.call(this, val);
                    },
                    configurable: true
                });
            }
        })();
        """.trimIndent()
    }

    val endScript = remember(season, episode, startTimeSeconds, enableStreamSniffer) {
        val startSec = startTimeSeconds.toInt()
        val sniffFlag = if (enableStreamSniffer) "true" else "false"
        """
        (function() {
            if (window.top === window.self && !window.__kpIsolatorInstalled) {
                window.__kpIsolatorInstalled = true;
                let isolated = false;
                const targetSeason = $season;
                const targetEpisode = $episode;
                const host = (window.location.hostname || '').toLowerCase();
                const skipIsolate = (host.includes('rutube.ru') && window.location.pathname.includes('/play/embed/')) ||
                    (host.includes('vk.com') && window.location.pathname.includes('video_ext.php'));

                function isAdFrame(el) {
                    const src = ((el.getAttribute('src') || '') + ' ' + (el.getAttribute('data-src') || '')).toLowerCase();
                    const id = (el.id || '').toLowerCase();
                    const cls = (el.className || '').toString().toLowerCase();
                    const bad = ['google', 'yandex', 'doubleclick', 'ads', 'banner', 'widget', 'comment', 'chat', 'vk.com/widget', 'telegram', 'disqus', 'metrica'];
                    return bad.some(k => src.includes(k) || id.includes(k) || cls.includes(k));
                }

                function wakeLazyFrames() {
                    document.querySelectorAll('iframe[data-src], iframe[data-lazy-src]').forEach(f => {
                        if (isAdFrame(f)) return;
                        const lazy = f.getAttribute('data-src') || f.getAttribute('data-lazy-src');
                        if (lazy && (!f.getAttribute('src') || f.getAttribute('src') === 'about:blank')) {
                            f.setAttribute('src', lazy);
                        }
                    });
                }

                function syncBalancerIframe(frame) {
                    if (!frame || frame.tagName !== 'IFRAME' || frame.dataset.kpSeasonSynced) return;
                    const rawSrc = frame.getAttribute('src') || '';
                    if (!rawSrc || rawSrc === 'about:blank') return;
                    try {
                        const u = new URL(rawSrc, window.location.href);
                        const h = u.hostname.toLowerCase();
                        const knownBalancers = ['kodik', 'alloha', 'collaps', 'videocdn', 'hdvb', 'bazon', 'voidboost', 'ashdi', 'ustore', 'kinobox', 'cdnmovies', 'flcksbr', 'cdn', 'player', 'embed'];
                        const hasSeasonParam = u.searchParams.has('season') || u.searchParams.has('episode');
                        if (hasSeasonParam || knownBalancers.some(k => h.includes(k))) {
                            if (u.searchParams.get('season') !== String(targetSeason) || u.searchParams.get('episode') !== String(targetEpisode)) {
                                u.searchParams.set('season', String(targetSeason));
                                u.searchParams.set('episode', String(targetEpisode));
                                frame.dataset.kpSeasonSynced = '1';
                                frame.setAttribute('src', u.toString());
                                return;
                            }
                        }
                        frame.dataset.kpSeasonSynced = '1';
                    } catch (e) {}
                }

                function findMainPlayer() {
                    wakeLazyFrames();
                    const iframes = Array.from(document.querySelectorAll('iframe')).filter(f => {
                        if (isAdFrame(f)) return false;
                        const src = (f.getAttribute('src') || '').toLowerCase();
                        return src.startsWith('http') || src.startsWith('//');
                    });
                    if (iframes.length > 0) {
                        let best = iframes[0];
                        let bestScore = -1;
                        for (const f of iframes) {
                            const rect = f.getBoundingClientRect();
                            const src = (f.getAttribute('src') || '').toLowerCase();
                            let s = rect.width * rect.height;
                            if (src.includes('player') || src.includes('embed') || src.includes('video') || src.includes('cdn') || src.includes('kodik') || src.includes('alloha') || src.includes('collaps') || src.includes('bazon')) s += 500000;
                            if (s > bestScore) { bestScore = s; best = f; }
                        }
                        return best;
                    }
                    const playerBox = document.querySelector('#player, #oframeplayer, .player-box, .video-player, .video-js, [id*="player"] video');
                    if (playerBox) return playerBox.tagName === 'VIDEO' ? (playerBox.parentElement || playerBox) : playerBox;
                    return document.querySelector('video');
                }

                function isolateNow() {
                    if (skipIsolate || isolated) return;
                    const target = findMainPlayer();
                    if (!target) return;
                    isolated = true;
                    syncBalancerIframe(target);
                    target.scrollIntoView({ behavior: 'instant', block: 'center' });
                    let curr = target;
                    while (curr && curr !== document.documentElement) {
                        curr.setAttribute('data-kp-keep', '1');
                        curr = curr.parentElement;
                    }
                    const style = document.createElement('style');
                    style.textContent = `
                        html, body { margin:0!important; padding:0!important; width:100vw!important; height:100vh!important; overflow:hidden!important; background:#000!important; }
                        body *:not([data-kp-keep="1"]):not([data-kp-keep="1"] *) { display:none!important; visibility:hidden!important; }
                        [data-kp-player="1"] { position:fixed!important; top:0!important; left:0!important; width:100vw!important; height:100vh!important; max-width:100vw!important; max-height:100vh!important; border:0!important; margin:0!important; padding:0!important; z-index:2147483647!important; background:#000!important; }
                    `;
                    document.documentElement.appendChild(style);
                    target.setAttribute('data-kp-player', '1');
                }

                setInterval(isolateNow, 350);
            }

            if (!window.__kpDomHookInstalled) {
                window.__kpDomHookInstalled = true;
                const enableSniff = $sniffFlag;
                const startSec = $startSec;
                const style = document.createElement('style');
                style.textContent = `
                    a[href*="rutube.ru"], [class*="logo"], [class*="Logo"], [class*="topBar"], [class*="top-bar"], [class*="watermark"], [class*="Watermark"], [class*="share"], [class*="Share"] {
                        display: none !important; opacity: 0 !important; pointer-events: none !important;
                    }
                `;
                document.documentElement.appendChild(style);

                let sought = false;
                let autoPlayed = false;

                function scanPerformanceForHLS() {
                    if (!enableSniff || !window.performance || !performance.getEntriesByType || !window.__kpSendStream) return;
                    const entries = performance.getEntriesByType('resource');
                    for (let i = entries.length - 1; i >= 0; i--) {
                        const name = entries[i].name || '';
                        const low = name.toLowerCase();
                        if (low.includes('.m3u8') || low.includes('m3u8') || low.includes('manifest') || low.includes('/hls/')) {
                            window.__kpSendStream(name, 0);
                            return;
                        }
                    }
                }

                function tryStartAndHook() {
                    if (!autoPlayed) {
                        const playBtn = document.querySelector('button[aria-label*="Воспроизвести"], button[aria-label*="Play"], [class*="playButton"], [class*="play-button"], .vjs-big-play-button, pjsdiv[id*="play"]');
                        if (playBtn) { playBtn.click(); autoPlayed = true; }
                    }
                    const v = document.querySelector('video');
                    if (!v) { scanPerformanceForHLS(); return; }
                    v.setAttribute('playsinline', '');
                    try { v.muted = false; if (v.volume < 0.05) v.volume = 1.0; } catch (e) {}
                    if (enableSniff && window.__kpSendStream) {
                        const sourceEl = v.querySelector('source');
                        const src = v.currentSrc || v.src || (sourceEl ? sourceEl.src : '') || '';
                        const low = src.toLowerCase();
                        if (src && low.startsWith('http') && !low.startsWith('blob:')) {
                            const isLongVideo = (v.duration && isFinite(v.duration) && v.duration > 300);
                            const looksLikeStream = low.includes('.m3u8') || low.includes('m3u8') || low.includes('.mp4') || low.includes('/hls/') || low.includes('manifest');
                            if (isLongVideo || looksLikeStream) window.__kpSendStream(src, 0);
                        } else {
                            scanPerformanceForHLS();
                        }
                    }
                    if (!autoPlayed && v.paused) {
                        const p = v.play();
                        if (p && p.then) p.then(() => { autoPlayed = true; }).catch(() => {});
                    }
                    if (v.dataset.kpHooked) return;
                    v.dataset.kpHooked = '1';
                    const applySeek = () => {
                        if (!sought && startSec > 3 && v.duration > startSec) {
                            v.currentTime = startSec;
                            sought = true;
                        }
                    };
                    v.addEventListener('loadedmetadata', applySeek);
                    v.addEventListener('playing', applySeek);
                    if (v.readyState >= 1) applySeek();

                    let lastSent = 0;
                    v.addEventListener('timeupdate', () => {
                        const now = Date.now();
                        if (now - lastSent > 1000 && v.duration > 0 && window.KinoAndroidBridge) {
                            lastSent = now;
                            window.KinoAndroidBridge.onProgress(v.currentTime, v.duration);
                        }
                    });
                }
                setInterval(tryStartAndHook, 600);
            }
        })();
        """.trimIndent()
    }

    LaunchedEffect(seekCommand) {
        if (seekCommand != null && seekCommand.id != lastSeekId) {
            lastSeekId = seekCommand.id
            val js = "var v = document.querySelector('video'); if (v && v.duration > ${seekCommand.seconds}) { v.currentTime = ${seekCommand.seconds}; }"
            webViewRef?.evaluateJavascript(js, null)
        }
    }

    DisposableEffect(Unit) {
        onDispose {
            runCatching {
                webViewRef?.apply {
                    stopLoading()
                    removeJavascriptInterface("KinoAndroidBridge")
                    loadUrl("about:blank")
                    removeAllViews()
                    destroy()
                }
            }
            webViewRef = null
        }
    }

    val mainHandler = remember { Handler(Looper.getMainLooper()) }
    val bridge = remember {
        object {
            @JavascriptInterface
            fun onProgress(current: Double, duration: Double) {
                if (duration > 0) {
                    mainHandler.post { latestOnProgress(current, duration) }
                }
            }

            @JavascriptInterface
            fun onDirectStream(jsonPayload: String) {
                val obj = runCatching { JSONObject(jsonPayload) }.getOrNull() ?: return
                val streamUrl = obj.optString("url")
                if (streamUrl.isEmpty()) return

                val headers = mutableMapOf(
                    "User-Agent" to HttpClientProvider.MOBILE_USER_AGENT
                )
                val ref = obj.optString("referer")
                if (ref.isNotEmpty()) headers["Referer"] = ref
                val orig = obj.optString("origin")
                if (orig.isNotEmpty() && orig != "null") headers["Origin"] = orig

                val pairs = linkedMapOf<String, String>()
                val jsCookie = obj.optString("cookie")
                for (part in jsCookie.split(";")) {
                    val kv = part.split("=", limit = 2)
                    if (kv.size == 2) pairs[kv[0].trim()] = kv[1].trim()
                }
                val cookieManager = CookieManager.getInstance()
                val cookieForStream = cookieManager.getCookie(streamUrl).orEmpty()
                val cookieForRef = if (ref.isNotEmpty()) cookieManager.getCookie(ref).orEmpty() else ""
                for (rawCookie in listOf(cookieForRef, cookieForStream)) {
                    for (part in rawCookie.split(";")) {
                        val kv = part.split("=", limit = 2)
                        if (kv.size == 2) pairs[kv[0].trim()] = kv[1].trim()
                    }
                }
                if (pairs.isNotEmpty()) {
                    headers["Cookie"] = pairs.entries.joinToString("; ") { "${it.key}=${it.value}" }
                }

                mainHandler.post {
                    latestOnStream?.invoke(streamUrl, headers)
                }
            }
        }
    }

    AndroidView(
        factory = { ctx ->
            runCatching {
                WebView(ctx).apply {
                    layoutParams = ViewGroup.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT,
                        ViewGroup.LayoutParams.MATCH_PARENT
                    )
                    setBackgroundColor(android.graphics.Color.BLACK)
                    settings.javaScriptEnabled = true
                    settings.domStorageEnabled = true
                    settings.javaScriptCanOpenWindowsAutomatically = false
                    settings.setSupportMultipleWindows(false)
                    settings.mediaPlaybackRequiresUserGesture = false
                    settings.mixedContentMode = WebSettings.MIXED_CONTENT_ALWAYS_ALLOW
                    settings.userAgentString = HttpClientProvider.MOBILE_USER_AGENT
                    runCatching {
                        CookieManager.getInstance().setAcceptCookie(true)
                        CookieManager.getInstance().setAcceptThirdPartyCookies(this, true)
                    }

                    addJavascriptInterface(bridge, "KinoAndroidBridge")
                    webChromeClient = WebChromeClient()
                    webViewClient = object : WebViewClient() {
                        private val adDomains = listOf(
                            "doubleclick.net", "googlesyndication.com", "adservice.google",
                            "yandex.ru/ads", "an.yandex.ru", "popads.net", "exoclick.com"
                        )

                        override fun shouldOverrideUrlLoading(
                            view: WebView?,
                            request: WebResourceRequest?
                        ): Boolean {
                            val u = request?.url?.toString().orEmpty()
                            val low = u.lowercase()
                            if (!low.startsWith("http://") && !low.startsWith("https://")) return true
                            if (adDomains.any { low.contains(it) }) return true
                            return false
                        }

                        override fun shouldInterceptRequest(
                            view: WebView?,
                            request: WebResourceRequest?
                        ): WebResourceResponse? {
                            val u = request?.url?.toString()?.lowercase().orEmpty()
                            if (adDomains.any { u.contains(it) }) {
                                return WebResourceResponse("text/plain", "utf-8", ByteArrayInputStream(ByteArray(0)))
                            }
                            return super.shouldInterceptRequest(view, request)
                        }

                        override fun onPageStarted(view: WebView?, url: String?, favicon: android.graphics.Bitmap?) {
                            super.onPageStarted(view, url, favicon)
                            if (snifferScript.isNotEmpty()) {
                                view?.evaluateJavascript(snifferScript, null)
                            }
                        }

                        override fun onPageFinished(view: WebView?, url: String?) {
                            super.onPageFinished(view, url)
                            if (snifferScript.isNotEmpty()) {
                                view?.evaluateJavascript(snifferScript, null)
                            }
                            view?.evaluateJavascript(endScript, null)
                        }
                    }
                    tag = preparedUrl
                    loadUrl(preparedUrl)
                    webViewRef = this
                }
            }.getOrElse {
                android.view.View(ctx).apply { setBackgroundColor(android.graphics.Color.BLACK) }
            }
        },
        update = { view ->
            if (view is WebView && view.tag != preparedUrl) {
                view.tag = preparedUrl
                runCatching { view.loadUrl(preparedUrl) }
            }
        },
        modifier = modifier
    )
}
