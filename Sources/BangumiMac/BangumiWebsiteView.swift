import SwiftUI
import WebKit

struct BangumiWebsiteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var page: BangumiWebPage
    let title: String
    let subtitle: String

    init(title: String, subtitle: String, url: URL) {
        self.title = title
        self.subtitle = subtitle
        _page = State(initialValue: BangumiWebPage(url: url))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(20)
            Divider()
            BangumiWebContent(page: page)
        }
        .frame(width: 960, height: 650)
    }
}

struct BangumiWebPage: Equatable {
    let url: URL
    private let id = UUID()
}

struct BangumiWebContent: View {
    @State private var browser = BangumiWebBrowser()
    let page: BangumiWebPage

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Button {
                    browser.webView.goBack()
                } label: {
                    Label("返回上一页", systemImage: "chevron.left").labelStyle(.iconOnly)
                }
                .disabled(!browser.canGoBack)
                .help("返回上一页")
                Button {
                    browser.reload()
                } label: {
                    Label("重新加载网页", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .help("重新加载网页")
                Spacer()
                Link("用浏览器打开", destination: browser.currentURL ?? page.url)
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            Divider()
            BangumiWebView(browser: browser, page: page)
                .overlay {
                    if let error = browser.error {
                        LoadFailure(message: error) { browser.reload() }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(.background)
                    } else if browser.loading {
                        ProgressView("正在打开 Bangumi…")
                            .padding(16)
                            .background(.regularMaterial, in: .rect(cornerRadius: 8))
                            .allowsHitTesting(false)
                    }
                }
        }
    }
}

private struct BangumiWebView: NSViewRepresentable {
    let browser: BangumiWebBrowser
    let page: BangumiWebPage

    func makeNSView(context: Context) -> WKWebView { browser.webView }

    func updateNSView(_ webView: WKWebView, context: Context) {
        browser.load(page)
    }
}

@MainActor
@Observable
final class BangumiWebBrowser: NSObject, WKNavigationDelegate {
    private(set) var loading = true
    private(set) var error: String?
    private(set) var canGoBack = false
    private(set) var currentURL: URL?
    private var page: BangumiWebPage?
    private var lastRequest: URLRequest?

    @ObservationIgnored
    private(set) lazy var webView: WKWebView = {
        let webView = WKWebView()
        webView.navigationDelegate = self
        return webView
    }()

    func load(_ page: BangumiWebPage) {
        guard self.page != page else { return }
        self.page = page
        webView.load(URLRequest(url: page.url, cachePolicy: .reloadIgnoringLocalCacheData))
    }

    func reload() {
        if error != nil, let lastRequest {
            webView.load(lastRequest)
        } else if let url = webView.url ?? page?.url {
            webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.targetFrame?.isMainFrame == false { return .allow }
        guard let url = action.request.url, url.scheme == "https", url.host == "bgm.tv" else { return .cancel }
        if action.targetFrame == nil {
            webView.load(action.request)
            return .cancel
        }
        if action.request.httpMethod == "GET" {
            lastRequest = action.request
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        loading = true
        error = nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        updateLocation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loading = false
        updateLocation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        loading = false
        error = "Bangumi 网页已停止响应。"
    }

    private func updateLocation() {
        canGoBack = webView.canGoBack
        currentURL = webView.url
    }

    private func showFailure(_ error: Error) {
        if (error as? URLError)?.code == .cancelled { return }
        loading = false
        self.error = error.localizedDescription
    }
}
