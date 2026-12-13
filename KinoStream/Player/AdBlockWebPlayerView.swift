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
        // false заставляет iOS открывать видео с сайта в нативном полноэкранном плеере Apple
        config.allowsInlineMediaPlayback = false
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContentController = WKUserContentController()
        let weakHandler = WeakScriptMessageHandler(delegate: context.coordinator)
        userContentController.add(weakHandler, name: "videoProgress")
        userContentController.add(weakHandler, name: "directStream")

        let scriptSource = """
        (function() {
            const adSelectors = [
                '[class*="ads"]', '[id*="ads"]', '[class*="banner"]',
                '[class*="popup"]', '[class*="overlay"]', 'iframe[src*="doubleclick"]'
            ];
            function cleanDOM() {
                adSelectors.forEach(sel => {
                    document.querySelectorAll(sel).forEach(el => {
                        if (!el.querySelector('video')) el.style.display = 'none';
                    });
                });
            }
            setInterval(cleanDOM, 1500);

            let sought = false;
            const startSec = \(Int(startTimeSeconds));

            function checkDirectSrc(v) {
                if (v.dataset.kpSentStream) return;
                const raw = v.currentSrc || v.src || (v.querySelector('source') && v.querySelector('source').src) || '';
                if (!raw || raw.startsWith('blob:')) return;
                try {
                    const abs = new URL(raw, window.location.href).href;
                    if (abs.includes('.m3u8') || abs.includes('.mp4')) {
                        v.dataset.kpSentStream = '1';
                        v.pause();
                        window.webkit.messageHandlers.directStream.postMessage(abs);
                    }
                } catch(e) {}
            }

            function hookVideo() {
                const v = document.querySelector('video');
                if (!v) return;

                // Убираем playsinline, чтобы iOS открывал системный полноэкранный плеер Apple
                v.removeAttribute('playsinline');
                v.removeAttribute('webkit-playsinline');

                checkDirectSrc(v);

                if (v.dataset.kpHooked) return;
                v.dataset.kpHooked = '1';

                v.addEventListener('loadedmetadata', () => {
                    checkDirectSrc(v);
                    if (!sought && startSec > 3 && v.duration > startSec) {
                        v.currentTime = startSec;
                        sought = true;
                    }
                });

                v.addEventListener('play', () => {
                    checkDirectSrc(v);
                });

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
            setInterval(hookVideo, 1000);
        })();
        """

        let userScript = WKUserScript(source: scriptSource, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
        userContentController.addUserScript(userScript)
        config.userContentController = userContentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.uiDelegate = context.coordinator
        webView.backgroundColor = .black
        webView.isOpaque = false
        webView.scrollView.backgroundColor = .black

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

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "KPAdBlockRules",
            encodedContentRuleList: adBlockJSON
        ) { ruleList, _ in
            if let ruleList {
                webView.configuration.userContentController.add(ruleList)
            }
            webView.load(URLRequest(url: url))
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
               let urlString = message.body as? String,
               let streamURL = URL(string: urlString) {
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