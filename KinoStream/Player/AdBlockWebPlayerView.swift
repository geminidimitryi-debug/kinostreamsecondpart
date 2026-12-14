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

        // 1. Перехват .m3u8 / .mp4 на уровне fetch и XMLHttpRequest до загрузки плеера (работает и для blob:)
        let networkSnifferScript = """
        (function() {
            if (window.__kpSnifferInstalled) return;
            window.__kpSnifferInstalled = true;
            let sent = false;

            function reportIfStream(rawUrl) {
                if (sent || !rawUrl || typeof rawUrl !== 'string') return;
                const lower = rawUrl.toLowerCase();
                if ((lower.includes('.m3u8') || lower.includes('.mp4')) && !lower.startsWith('blob:')) {
                    try {
                        const abs = new URL(rawUrl, window.location.href).href;
                        sent = true;
                        window.webkit.messageHandlers.directStream.postMessage(abs);
                    } catch (e) {}
                }
            }

            const origFetch = window.fetch;
            if (origFetch) {
                window.fetch = function(input, init) {
                    const url = (typeof input === 'string') ? input : (input && input.url);
                    reportIfStream(url);
                    return origFetch.apply(this, arguments);
                };
            }

            const origOpen = XMLHttpRequest.prototype.open;
            XMLHttpRequest.prototype.open = function(method, url) {
                reportIfStream(url);
                return origOpen.apply(this, arguments);
            };
        })();
        """

        let startScript = WKUserScript(source: networkSnifferScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        userContentController.addUserScript(startScript)

        // 2. Автозапуск, очистка лишних элементов и отслеживание прогресса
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
                        'button[aria-label*="Воспроизвести"], button[aria-label*="Play"], [class*="playButton"], [class*="play-button"], .vjs-big-play-button'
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

                const src = v.currentSrc || v.src || '';
                if (src && !src.startsWith('blob:') && (src.includes('.m3u8') || src.includes('.mp4'))) {
                    if (!v.dataset.kpNotified) {
                        v.dataset.kpNotified = '1';
                        window.webkit.messageHandlers.directStream.postMessage(src);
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
        webView.scrollView.isScrollEnabled = false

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