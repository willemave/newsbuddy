//
//  LearningDeckWebView.swift
//  newsly
//

import Observation
import OSLog
import SwiftUI
import UIKit
import WebKit

private let learningDeckWebLogger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "org.willemaw.newsly",
    category: "LearningDeckWebView"
)

struct LearningDeckWebLogOrigin: Equatable {
    let scheme: String
    let host: String

    init(url: URL?) {
        scheme = url?.scheme ?? "none"
        host = url?.host ?? "none"
    }
}

/// Bridges the SwiftUI reader to the underlying reveal.js `WKWebView`: exposes a
/// load phase for loading/error overlays and forwards deck-level commands.
@Observable
final class LearningDeckReaderWebController {
    enum LoadPhase {
        case loading
        case loaded
        case failed
    }

    private(set) var phase: LoadPhase = .loading
    @ObservationIgnored
    private weak var webView: WKWebView?

    func attach(_ webView: WKWebView) {
        self.webView = webView
    }

    func markLoading() {
        if phase != .loading { phase = .loading }
    }

    func markLoaded() {
        if phase != .loaded { phase = .loaded }
    }

    func markFailed(error: Error, url: URL?) {
        phase = .failed
        let nsError = error as NSError
        let origin = LearningDeckWebLogOrigin(url: url)
        learningDeckWebLogger.error(
            "Deck load failed domain=\(nsError.domain, privacy: .public) code=\(nsError.code) scheme=\(origin.scheme, privacy: .public) host=\(origin.host, privacy: .public)"
        )
    }

    func markFailed(httpStatusCode: Int, url: URL?) {
        phase = .failed
        let origin = LearningDeckWebLogOrigin(url: url)
        learningDeckWebLogger.error(
            "Deck load failed status=\(httpStatusCode) scheme=\(origin.scheme, privacy: .public) host=\(origin.host, privacy: .public)"
        )
    }

    func reload() {
        markLoading()
        webView?.reload()
    }

    func toggleOverview() { evaluate("if (window.Reveal && Reveal.toggleOverview) { Reveal.toggleOverview(); }") }

    private func evaluate(_ javascript: String) {
        webView?.evaluateJavaScript(javascript)
    }
}

private extension URL {
    /// Whether two URLs point at the same document, ignoring the fragment that
    /// reveal.js mutates during in-deck slide navigation.
    func newslySameDocument(as other: URL) -> Bool {
        var lhs = URLComponents(url: self, resolvingAgainstBaseURL: false)
        var rhs = URLComponents(url: other, resolvingAgainstBaseURL: false)
        lhs?.fragment = nil
        rhs?.fragment = nil
        return lhs?.url == rhs?.url
    }

    var newslyNormalizedPort: Int? {
        if let port { return port }
        switch scheme?.lowercased() {
        case "https": return 443
        case "http": return 80
        default: return nil
        }
    }

    func newslySameOrigin(as other: URL) -> Bool {
        guard let lhsScheme = scheme?.lowercased(),
              let rhsScheme = other.scheme?.lowercased(),
              let lhsHost = host?.lowercased(),
              let rhsHost = other.host?.lowercased() else {
            return false
        }
        return lhsScheme == rhsScheme
            && lhsHost == rhsHost
            && newslyNormalizedPort == other.newslyNormalizedPort
    }

    /// Directory prefix for a hosted deck URL (for example `/learning/signed/<token>/`).
    var newslyDeckBaseDirectoryPath: String {
        let normalized = standardized.path
        let rawPath = absoluteString
            .split(separator: "#", maxSplits: 1).first
            .flatMap { $0.split(separator: "?", maxSplits: 1).first }
            .map(String.init) ?? ""
        if hasDirectoryPath || rawPath.hasSuffix("/") {
            return normalized.hasSuffix("/") ? normalized : normalized + "/"
        }
        let parent = (normalized as NSString).deletingLastPathComponent
        return parent.hasSuffix("/") ? parent : parent + "/"
    }
}

enum LearningDeckNavigationDecision: Equatable {
    case allow
    case cancel
    case openExternally(URL)
}

enum LearningDeckNavigationPolicy {
    static func decide(
        targetURL: URL?,
        allowedURL: URL?,
        isMainFrame: Bool,
        navigationType: WKNavigationType
    ) -> LearningDeckNavigationDecision {
        guard let targetURL else { return .cancel }
        if targetURL.absoluteString == "about:blank" {
            return .allow
        }
        guard let allowedURL else { return .cancel }

        if isAllowedInDeck(targetURL: targetURL, allowedURL: allowedURL) {
            return .allow
        }

        // Never bounce same-origin escapes (for example `/admin/` or sibling decks) out to Safari.
        if !allowedURL.isFileURL, targetURL.newslySameOrigin(as: allowedURL) {
            return .cancel
        }

        if isMainFrame,
           navigationType == .linkActivated,
           let scheme = targetURL.scheme?.lowercased(),
           scheme == "https" || scheme == "http" {
            return .openExternally(targetURL)
        }

        return .cancel
    }

    private static func isAllowedInDeck(targetURL: URL, allowedURL: URL) -> Bool {
        if allowedURL.isFileURL {
            guard targetURL.isFileURL,
                  let targetPath = normalizedContainedPath(for: targetURL.standardizedFileURL),
                  let allowedPath = normalizedContainedPath(for: allowedURL.standardizedFileURL) else {
                return false
            }
            if targetPath == allowedPath {
                return true
            }
            let baseDir = (allowedPath as NSString).deletingLastPathComponent
            let prefix = baseDir.hasSuffix("/") ? baseDir : baseDir + "/"
            return targetPath.hasPrefix(prefix)
        }

        guard let scheme = targetURL.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              targetURL.newslySameOrigin(as: allowedURL),
              let targetPath = normalizedContainedPath(for: targetURL) else {
            return false
        }

        if targetURL.newslySameDocument(as: allowedURL) {
            return true
        }

        let basePrefix = allowedURL.newslyDeckBaseDirectoryPath
        return targetPath == basePrefix || targetPath.hasPrefix(basePrefix)
    }

    /// Rejects raw or percent-encoded path traversal (`..`, `%2e%2e`, `..%2f`, double-encoded
    /// variants, backslashes, and NULs) before checking deck directory containment.
    private static func normalizedContainedPath(for url: URL) -> String? {
        var candidate = url.standardized.path
        for _ in 0..<3 {
            if candidate.contains("\\") || candidate.contains("\0") {
                return nil
            }
            if candidate.split(separator: "/").contains("..") {
                return nil
            }
            guard let decoded = candidate.removingPercentEncoding, decoded != candidate else {
                break
            }
            candidate = decoded
        }
        if candidate.contains("\\")
            || candidate.contains("\0")
            || candidate.split(separator: "/").contains("..") {
            return nil
        }
        return (candidate as NSString).standardizingPath
    }
}

struct LearningDeckWebView: UIViewRepresentable {
    let url: URL
    let controller: LearningDeckReaderWebController
    @Binding var slideContext: LearningDeckSlideContext

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, slideContext: $slideContext)
    }

    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: Coordinator.messageHandlerName)

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = contentController
        configuration.allowsInlineMediaPlayback = true

        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.isOpaque = false
        webView.backgroundColor = .clear
        controller.attach(webView)
        controller.markLoading()
        load(url, in: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // reveal.js (hash: true) writes the current slide into the URL fragment
        // (#/h/v) as the deck is navigated, which changes webView.url. Reloading on
        // those fragment-only changes would clobber navigation back to the first
        // slide, so only reload when the underlying document URL actually changes.
        let activeURL = webView.url ?? context.coordinator.lastRequestedURL
        if let current = activeURL, current.newslySameDocument(as: url) {
            return
        }
        controller.attach(webView)
        controller.markLoading()
        load(url, in: webView, coordinator: context.coordinator)
    }

    private func load(_ url: URL, in webView: WKWebView, coordinator: Coordinator) {
        coordinator.lastRequestedURL = url
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: Coordinator.messageHandlerName
        )
        webView.navigationDelegate = nil
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        static let messageHandlerName = "newslyLearningDeck"

        private let controller: LearningDeckReaderWebController
        @Binding private var slideContext: LearningDeckSlideContext
        var lastRequestedURL: URL?
        private var lastAnnouncedKey: String?

        init(
            controller: LearningDeckReaderWebController,
            slideContext: Binding<LearningDeckSlideContext>
        ) {
            self.controller = controller
            _slideContext = slideContext
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            controller.markLoading()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            controller.markLoaded()
            injectSlideBridge(into: webView)
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            recordFailure(error, in: webView)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            recordFailure(error, in: webView)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            let targetURL = navigationAction.request.url
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            let decision = LearningDeckNavigationPolicy.decide(
                targetURL: targetURL,
                allowedURL: lastRequestedURL,
                isMainFrame: isMainFrame,
                navigationType: navigationAction.navigationType
            )
            switch decision {
            case .allow:
                decisionHandler(.allow)
            case .openExternally(let externalURL):
                UIApplication.shared.open(externalURL)
                decisionHandler(.cancel)
            case .cancel:
                let origin = LearningDeckWebLogOrigin(url: targetURL)
                learningDeckWebLogger.warning(
                    "Blocked deck navigation mainFrame=\(isMainFrame) scheme=\(origin.scheme, privacy: .public) host=\(origin.host, privacy: .public)"
                )
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationResponse: WKNavigationResponse,
            decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
        ) {
            guard
                navigationResponse.isForMainFrame,
                let response = navigationResponse.response as? HTTPURLResponse,
                !(200..<400).contains(response.statusCode)
            else {
                decisionHandler(.allow)
                return
            }
            controller.markFailed(
                httpStatusCode: response.statusCode,
                url: response.url
            )
            decisionHandler(.cancel)
        }

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard let context = LearningDeckSlideContext(scriptPayload: message.body) else {
                return
            }
            slideContext = context
            announceIfNeeded(context)
        }

        private func injectSlideBridge(into webView: WKWebView) {
            webView.evaluateJavaScript(Self.installSlideChangedHookScript)
        }

        private func recordFailure(_ error: Error, in webView: WKWebView) {
            guard ClientFailure.classify(error) != .cancelled else { return }
            let nsError = error as NSError
            let failingURL = nsError.userInfo[NSURLErrorFailingURLErrorKey] as? URL
            controller.markFailed(error: error, url: failingURL ?? webView.url)
        }

        private func announceIfNeeded(_ context: LearningDeckSlideContext) {
            guard context.horizontalIndex != nil || context.verticalIndex != nil else { return }
            let horizontal = (context.horizontalIndex ?? 0) + 1
            let vertical = context.verticalIndex ?? 0
            let key = "\(horizontal).\(vertical)"
            guard key != lastAnnouncedKey else { return }
            lastAnnouncedKey = key

            var label = "Slide \(horizontal)"
            if vertical > 0 { label += ".\(vertical + 1)" }
            if let total = context.totalSlides, total > 0 { label += " of \(total)" }
            if let title = context.title, !title.isEmpty { label += ", \(title)" }
            UIAccessibility.post(notification: .announcement, argument: label)
        }

        private static let installSlideChangedHookScript = """
        (function () {
          if (window.__newslyLearningDeckBridgeInstalled) return;
          window.__newslyLearningDeckBridgeInstalled = true;
          function compact(value) {
            return String(value || "").replace(/\\s+/g, " ").trim();
          }
          function payload() {
            var reveal = window.Reveal;
            var indices = reveal && typeof reveal.getIndices === "function"
              ? reveal.getIndices()
              : {};
            var total = reveal && typeof reveal.getHorizontalSlides === "function"
              ? reveal.getHorizontalSlides().length
              : null;
            var slide = reveal && typeof reveal.getCurrentSlide === "function"
              ? reveal.getCurrentSlide()
              : document.querySelector(".reveal .slides section.present") || document.querySelector("section.present");
            var titleNode = slide ? slide.querySelector("h1, h2, h3, .slide-title") : null;
            return {
              h: Number.isFinite(indices.h) ? indices.h : null,
              v: Number.isFinite(indices.v) ? indices.v : null,
              total: Number.isFinite(total) ? total : null,
              title: compact(titleNode ? titleNode.innerText || titleNode.textContent : ""),
              text: compact(slide ? slide.innerText || slide.textContent : document.body.innerText)
            };
          }
          function send() {
            if (!window.webkit || !window.webkit.messageHandlers || !window.webkit.messageHandlers.newslyLearningDeck) return;
            window.webkit.messageHandlers.newslyLearningDeck.postMessage(payload());
          }
          function bindReveal() {
            if (window.Reveal && typeof window.Reveal.on === "function") {
              window.Reveal.on("ready", send);
              window.Reveal.on("slidechanged", send);
              send();
              return;
            }
            window.setTimeout(bindReveal, 150);
          }
          bindReveal();
          window.setTimeout(send, 250);
          window.setTimeout(send, 1000);
        }());
        """
    }
}
