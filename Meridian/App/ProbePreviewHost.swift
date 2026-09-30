import AppKit
import WebKit
import MeridianCore

@MainActor
final class ProbePreviewHost: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    var didLoad: (() -> Void)?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        webView.navigationDelegate = self
        webView.setAccessibilityIdentifier("probe-markdown-preview")
    }

    func load(_ source: String) { webView.loadHTMLString(MarkdownPreview.html(source), baseURL: nil) }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { didLoad?() }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else { return .cancel }
        if navigationAction.navigationType == .linkActivated,
           let external = MarkdownPreview.allowedExternalURL(url.absoluteString) {
            NSWorkspace.shared.open(external)
            return .cancel
        }
        return url.absoluteString == "about:blank" && navigationAction.navigationType != .linkActivated ? .allow : .cancel
    }
}
