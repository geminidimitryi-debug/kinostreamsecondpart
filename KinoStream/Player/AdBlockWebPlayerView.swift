import SwiftUI
import WebKit

struct AdBlockWebPlayerView: UIViewRepresentable {
    let url: URL
    let startTimeSeconds: Double
    let seekCommand: SeekCommand?
    var onDirectStreamFound: ((URL) -> Void)? = nil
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

        let userContentController = WKUserContentController()
        let weakHandler = WeakScriptMessageHandler(delegate: context.coordinator)
        userContentController.add(weakHandler, name: "videoProgress")
        userContentController.add(weakHandler, name: "directStream")

        // 1. Поиск и разворот плеера на весь экран (включая ленивые iframe ниже постера)
        let isolatePlayerScript = """
        (function() {
            if (window.top !== window.self) return;

            let isolated = false;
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

            function findMainPlayer() {
                wakeLazyFrames();

                // 1. Ищем iframe плеера по всему документу (даже если он ниже по странице)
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
                        if (src.includes('player') || src.includes('embed') || src.includes('video') || src.includes('cdn') || src.includes('kodik') || src.includes('alloha') || src.includes('bazon')) {
                            s += 500000;
                        }
                        if (s > bestScore) {
                            bestScore = s;
                            best = f;
                        }
                    }
                    return best;
                }

                // 2. Ищем контейнер JS-плеера (PlayerJS, VideoJS и т.п.)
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

            setInterval(isolateNow, 600);
        })();
        """

        let mainFrameScript = WKUserScript(source: isolatePlayerScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        userContentController.addUserScript(mainFrameScript)

        // 2. Автозапуск и сохранение прогресса
        let domScriptSource = """
        (function() {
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
                if (!v) return;

                v.setAttribute('playsinline', '');
                v.setAttribute('webkit-playsinline', '');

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

            setInterval(tryStartAndHook, 700);
        })();
        """

        let endScript = WKUserScript(source: domScriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        userContentController.addUserScript(endScript)
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.backgroundColor = .black
        webView.isOpaque = false
        webView.scrollView.backgroundColor = .black
        // Скролл оставляем включённым, чтобы прогружались ленивые плееры ниже по странице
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
        let onDirectStreamFound: ((URL) -> Void)?
        let onProgress: (Double, Double) -> Void
        var lastSeekCommandId: UUID?

        init(onDirectStreamFound: ((URL) -> Void)?, onProgress: @escaping (Double, Double) -> Void) {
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
            if message.name == "directStream",
               let urlStr = message.body as? String,
               let streamURL = URL(string: urlStr) {
                DispatchQueue.main.async {
                    self.onDirectStreamFound?(streamURL)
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