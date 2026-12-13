import SwiftUI
import WebKit

struct AdBlockWebPlayerView: UIViewRepresentable {
    let url: URL
    let startTimeSeconds: Double
    let seekCommand: SeekCommand?
    let onProgress: (Double, Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onProgress: onProgress)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let userContentController = WKUserContentController()
        let weakHandler = WeakScriptMessageHandler(delegate: context.coordinator)
        userContentController.add(weakHandler, name: "videoProgress")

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

            function hookVideo() {
                const v = document.querySelector('video');
                if (!v || v.dataset.kpHooked) return;
                v.dataset.kpHooked = '1';

                v.addEventListener('loadedmetadata', () => {
                    if (!sought && startSec > 3 && v.duration > startSec) {
                        v.currentTime = startSec;
                        sought = true;
                    }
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
    }

    final class Coordinator: NSObject, WKUIDelegate, WKScriptMessageHandler {
        let onProgress: (Double, Double) -> Void
        var lastSeekCommandId: UUID?

        init(onProgress: @escaping (Double, Double) -> Void) {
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