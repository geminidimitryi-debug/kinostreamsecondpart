import SwiftUI
import WebKit

struct AdBlockWebPlayerView: UIViewRepresentable {
    let url: URL
    var season: Int = 1
    var episode: Int = 1
    var enableStreamSniffer: Bool = false
    let startTimeSeconds: Double
    let seekCommand: SeekCommand?
    var onDirectStreamFound: ((URL, [String: String]) -> Void)? = nil
    let onProgress: (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onDirectStreamFound: onDirectStreamFound, onProgress: onProgress)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let hostLower = (url.host ?? "").lowercased()
        let isStandardHost = hostLower.contains("rutube.ru") || hostLower.contains("vk.com") || hostLower.contains("vkvideo.ru")
        if !isStandardHost {
            config.websiteDataStore = .nonPersistent()
        }

        let userContentController = WKUserContentController()
        let weakHandler = WeakScriptMessageHandler(delegate: context.coordinator)
        userContentController.add(weakHandler, name: "videoProgress")
        userContentController.add(weakHandler, name: "directStream")

        // 0. Перехватчик потоков по содержимому #EXTM3U (XHR / fetch) и по URL
        if enableStreamSniffer {
            let snifferScript = """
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

                        const payload = {
                            url: abs,
                            referer: window.location.href,
                            origin: window.location.origin,
                            cookie: document.cookie || ''
                        };

                        const send = () => {
                            try {
                                window.webkit.messageHandlers.directStream.postMessage(payload);
                            } catch (e) {}
                        };

                        if (delayMs > 0) {
                            setTimeout(send, delayMs);
                        } else {
                            send();
                        }
                    } catch (e) {}
                };

                function inspectCandidate(rawUrl) {
                    if (!rawUrl || typeof rawUrl !== 'string') return;
                    try {
                        const abs = new URL(rawUrl, window.location.href).href;
                        if (isVideoStreamURL(abs)) {
                            window.__kpSendStream(abs, 700);
                        }
                    } catch (e) {}
                }

                // Перехват fetch: проверяем URL + содержимое #EXTM3U для текстовых ответов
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

                // Перехват XHR: проверяем URL + responseText на #EXTM3U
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
                                const finalUrl = this.responseURL || this.__kpURL;
                                window.__kpSendStream(finalUrl, 600);
                            }
                        } catch (e) {}
                    });
                    return origSend.apply(this, arguments);
                };

                // Перехват установки video.src и setAttribute('src', ...)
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

                const origSetAttr = Element.prototype.setAttribute;
                Element.prototype.setAttribute = function(name, value) {
                    if (name && name.toLowerCase() === 'src' && (this.tagName === 'VIDEO' || this.tagName === 'SOURCE')) {
                        inspectCandidate(value);
                    }
                    return origSetAttr.apply(this, arguments);
                };
            })();
            """
            let startScript = WKUserScript(source: snifferScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            userContentController.addUserScript(startScript)
        }

        // 1. Поиск плеера, синхронизация сезона/серии в iframe-балансере и разворот на весь экран
        let isolatePlayerScript = """
        (function() {
            if (window.top !== window.self) return;

            let isolated = false;
            const targetSeason = \(season);
            const targetEpisode = \(episode);
            const host = (window.location.hostname || '').toLowerCase();
            if (host.includes('rutube.ru') && window.location.pathname.includes('/play/embed/')) return;
            if (host.includes('vk.com') && window.location.pathname.includes('video_ext.php')) return;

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
                    const knownBalancers = [
                        'kodik', 'alloha', 'collaps', 'videocdn', 'hdvb', 'bazon',
                        'voidboost', 'ashdi', 'ustore', 'kinobox', 'cdnmovies',
                        'flcksbr', 'cdn', 'player', 'embed'
                    ];
                    const hasSeasonParam = u.searchParams.has('season') || u.searchParams.has('episode');
                    const isBalancer = hasSeasonParam || knownBalancers.some(k => h.includes(k));

                    if (isBalancer) {
                        const curS = u.searchParams.get('season');
                        const curE = u.searchParams.get('episode');
                        if (curS !== String(targetSeason) || curE !== String(targetEpisode)) {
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
                        if (src.includes('player') || src.includes('embed') || src.includes('video') || src.includes('cdn') || src.includes('kodik') || src.includes('alloha') || src.includes('collaps') || src.includes('bazon')) {
                            s += 500000;
                        }
                        if (s > bestScore) {
                            bestScore = s;
                            best = f;
                        }
                    }
                    return best;
                }

                const playerBox = document.querySelector('#player, #oframeplayer, .player-box, .video-player, .video-js, [id*="player"] video');
                if (playerBox) {
                    return playerBox.tagName === 'VIDEO' ? (playerBox.parentElement || playerBox) : playerBox;
                }

                const video = document.querySelector('video');
                if (video) return video;

                return null;
            }

            function isolateNow() {
                if (isolated) return;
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
                    html, body {
                        margin: 0 !important;
                        padding: 0 !important;
                        width: 100vw !important;
                        height: 100vh !important;
                        overflow: hidden !important;
                        background: #000 !important;
                    }
                    body *:not([data-kp-keep="1"]):not([data-kp-keep="1"] *) {
                        display: none !important;
                        visibility: hidden !important;
                    }
                    [data-kp-player="1"] {
                        position: fixed !important;
                        top: 0 !important;
                        left: 0 !important;
                        width: 100vw !important;
                        height: 100vh !important;
                        max-width: 100vw !important;
                        max-height: 100vh !important;
                        border: 0 !important;
                        margin: 0 !important;
                        padding: 0 !important;
                        z-index: 2147483647 !important;
                        background: #000 !important;
                    }
                `;
                document.documentElement.appendChild(style);
                target.setAttribute('data-kp-player', '1');
            }

            setInterval(isolateNow, 350);
        })();
        """

        let mainFrameScript = WKUserScript(source: isolatePlayerScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        userContentController.addUserScript(mainFrameScript)

        // 2. Автозапуск, извлечение потока из <video> и performance entries, сохранение прогресса
        let snifferFlagJS = enableStreamSniffer ? "true" : "false"
        let domScriptSource = """
        (function() {
            const enableSniff = \(snifferFlagJS);
            const style = document.createElement('style');
            style.textContent = `
                a[href*="rutube.ru"],
                [class*="logo"], [class*="Logo"],
                [class*="topBar"], [class*="top-bar"],
                [class*="watermark"], [class*="Watermark"],
                [class*="share"], [class*="Share"] {
                    display: none !important;
                    opacity: 0 !important;
                    pointer-events: none !important;
                }
            `;
            document.documentElement.appendChild(style);

            const adSelectors = [
                'iframe[src*="doubleclick"]',
                'iframe[src*="googlesyndication"]',
                'iframe[src*="an.yandex"]',
                'div[id^="yandex_rtb"]'
            ];

            let sought = false;
            let autoPlayed = false;
            const startSec = \(Int(startTimeSeconds));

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
                adSelectors.forEach(sel => {
                    document.querySelectorAll(sel).forEach(el => { el.style.display = 'none'; });
                });

                if (!autoPlayed) {
                    const playBtn = document.querySelector(
                        'button[aria-label*="Воспроизвести"], button[aria-label*="Play"], [class*="playButton"], [class*="play-button"], .vjs-big-play-button, pjsdiv[id*="play"]'
                    );
                    if (playBtn) {
                        playBtn.click();
                        autoPlayed = true;
                    }
                }

                const v = document.querySelector('video');
                if (!v) {
                    scanPerformanceForHLS();
                    return;
                }

                v.setAttribute('playsinline', '');
                v.setAttribute('webkit-playsinline', '');
                try { v.muted = false; if (v.volume < 0.05) v.volume = 1.0; } catch (e) {}

                if (enableSniff && window.__kpSendStream) {
                    const sourceEl = v.querySelector('source');
                    const src = v.currentSrc || v.src || (sourceEl ? sourceEl.src : '') || '';
                    const low = src.toLowerCase();

                    if (src && low.startsWith('http') && !low.startsWith('blob:')) {
                        const isLongVideo = (v.duration && isFinite(v.duration) && v.duration > 300);
                        const looksLikeStream = low.includes('.m3u8') || low.includes('m3u8') || low.includes('.mp4') || low.includes('/hls/') || low.includes('manifest');
                        if (isLongVideo || looksLikeStream) {
                            window.__kpSendStream(src, 0);
                        }
                    } else {
                        scanPerformanceForHLS();
                    }
                }

                if (!autoPlayed && v.paused) {
                    const p = v.play();
                    if (p && p.then) {
                        p.then(() => { autoPlayed = true; }).catch(() => {});
                    }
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
                    if (now - lastSent > 1000 && v.duration > 0) {
                        lastSent = now;
                        window.webkit.messageHandlers.videoProgress.postMessage({
                            currentTime: v.currentTime,
                            duration: v.duration
                        });
                    }
                });
            }

            setInterval(tryStartAndHook, 600);
        })();
        """

        let endScript = WKUserScript(source: domScriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        userContentController.addUserScript(endScript)
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        context.coordinator.webView = webView
        webView.uiDelegate = context.coordinator
        webView.backgroundColor = .black
        webView.isOpaque = false
        webView.scrollView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = true

        let adBlockJSON = """
        [
            {"trigger": {"url-filter": ".*doubleclick\\\\.net.*"}, "action": {"type": "block"}},
            {"trigger": {"url-filter": ".*googlesyndication\\\\.com.*"}, "action": {"type": "block"}},
            {"trigger": {"url-filter": ".*adservice\\\\.google.*"}, "action": {"type": "block"}},
            {"trigger": {"url-filter": ".*yandex\\\\.ru/ads.*"}, "action": {"type": "block"}},
            {"trigger": {"url-filter": ".*an\\\\.yandex\\\\.ru.*"}, "action": {"type": "block"}},
            {"trigger": {"url-filter": ".*popads\\\\.net.*"}, "action": {"type": "block"}},
            {"trigger": {"url-filter": ".*exoclick\\\\.com.*"}, "action": {"type": "block"}}
        ]
        """

        let finalURL = preparedURL(from: url)

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "KPAdBlockRules",
            encodedContentRuleList: adBlockJSON
        ) { ruleList, _ in
            DispatchQueue.main.async {
                if let ruleList {
                    webView.configuration.userContentController.add(ruleList)
                }
                webView.load(URLRequest(url: finalURL))
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if let command = seekCommand, command.id != context.coordinator.lastSeekCommandId {
            context.coordinator.lastSeekCommandId = command.id
            let js = "var v = document.querySelector('video'); if (v && v.duration > \(command.seconds)) { v.currentTime = \(command.seconds); }"
            uiView.evaluateJavaScript(js, completionHandler: nil)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "videoProgress")
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "directStream")
    }

    private func preparedURL(from rawURL: URL) -> URL {
        guard let host = rawURL.host?.lowercased(), host.contains("rutube") else { return rawURL }
        var components = URLComponents(url: rawURL, resolvingAgainstBaseURL: false)
        var items = components?.queryItems ?? []
        if !items.contains(where: { $0.name == "autoplay" }) {
            items.append(URLQueryItem(name: "autoplay", value: "1"))
        }
        components?.queryItems = items
        return components?.url ?? rawURL
    }

    final class Coordinator: NSObject, WKUIDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let onDirectStreamFound: ((URL, [String: String]) -> Void)?
        let onProgress: (Double, Double) -> Void
        var lastSeekCommandId: UUID?

        init(onDirectStreamFound: ((URL, [String: String]) -> Void)?, onProgress: @escaping (Double, Double) -> Void) {
            self.onDirectStreamFound = onDirectStreamFound
            self.onProgress = onProgress
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "directStream" {
                guard let dict = message.body as? [String: Any],
                      let urlStr = dict["url"] as? String,
                      let streamURL = URL(string: urlStr) else { return }

                var hdrs: [String: String] = [
                    "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
                ]
                if let ref = dict["referer"] as? String, !ref.isEmpty {
                    hdrs["Referer"] = ref
                }
                if let orig = dict["origin"] as? String, !orig.isEmpty, orig != "null" {
                    hdrs["Origin"] = orig
                }
                let jsCookie = (dict["cookie"] as? String) ?? ""

                // Подтягиваем все HttpOnly-куки из WKHTTPCookieStore для домена потока и реферера
                guard let store = webView?.configuration.websiteDataStore.httpCookieStore else {
                    if !jsCookie.isEmpty { hdrs["Cookie"] = jsCookie }
                    DispatchQueue.main.async {
                        self.onDirectStreamFound?(streamURL, hdrs)
                    }
                    return
                }

                let streamHost = (streamURL.host ?? "").lowercased()
                let refHost = (URL(string: hdrs["Referer"] ?? "")?.host ?? "").lowercased()

                store.getAllCookies { cookies in
                    var pairs: [String: String] = [:]
                    for part in jsCookie.split(separator: ";") {
                        let kv = part.split(separator: "=", maxSplits: 1)
                        if kv.count == 2 {
                            pairs[kv[0].trimmingCharacters(in: .whitespaces)] = kv[1].trimmingCharacters(in: .whitespaces)
                        }
                    }
                    for c in cookies {
                        let dom = c.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
                        if streamHost.hasSuffix(dom) || (!refHost.isEmpty && refHost.hasSuffix(dom)) {
                            pairs[c.name] = c.value
                        }
                    }
                    if !pairs.isEmpty {
                        hdrs["Cookie"] = pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
                    }
                    DispatchQueue.main.async {
                        self.onDirectStreamFound?(streamURL, hdrs)
                    }
                }
                return
            }

            guard message.name == "videoProgress",
                  let body = message.body as? [String: Double],
                  let current = body["currentTime"],
                  let duration = body["duration"],
                  duration > 0 else { return }

            DispatchQueue.main.async {
                self.onProgress(current, duration)
            }
        }
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?
    init(delegate: WKScriptMessageHandler) { self.delegate = delegate }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}