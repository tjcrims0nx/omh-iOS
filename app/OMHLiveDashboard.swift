import SwiftUI
import WebKit

/// Displays the same React application served by the bundled loopback runtime.
struct OMHLiveDashboard: UIViewRepresentable {
    let url: URL

    final class Coordinator: NSObject, WKNavigationDelegate {
        let origin: URL
        init(_ origin: URL) { self.origin = origin }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let target = action.request.url
            let local = target?.scheme == origin.scheme && target?.host == "127.0.0.1" &&
                target?.port == origin.port && target?.user == nil && target?.password == nil
            decisionHandler(local ? .allow : .cancel)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(url) }
    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.navigationDelegate = context.coordinator
        view.accessibilityIdentifier = "omh.live.dashboard"
        view.load(URLRequest(url: url))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
