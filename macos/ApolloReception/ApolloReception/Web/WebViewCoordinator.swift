import AppKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

@MainActor
final class WebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let navigationPolicy: NavigationPolicy
    private unowned let appState: AppState

    weak var webView: WKWebView?
    var bridgeHandler: BridgeMessageHandler?
    var lastReloadGeneration = 0
    /// Windows opened by the portal with `window.open` (e.g. the study viewer). Kept alive here.
    private var childWindows: [NSWindow] = []

    init(configuration: AppConfiguration, appState: AppState) {
        navigationPolicy = NavigationPolicy(origins: OriginPolicy(configuration: configuration))
        self.appState = appState
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        let disposition = navigationPolicy.disposition(for: NavigationRequest(
            url: navigationAction.request.url,
            isUserInitiated: navigationAction.navigationType == .linkActivated,
            opensNewWindow: navigationAction.targetFrame == nil
        ))

        switch disposition {
        case .allow:
            decisionHandler(.allow)
        case .loadInCurrentWebView:
            decisionHandler(.cancel)
            webView.load(navigationAction.request)
        case .openExternally:
            decisionHandler(.cancel)
            if let url = navigationAction.request.url { NSWorkspace.shared.open(url) }
        case .block:
            appState.noteBlockedNavigation(navigationAction.request.url)
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void
    ) {
        let disposition = navigationPolicy.disposition(for: NavigationRequest(
            url: navigationResponse.response.url,
            isUserInitiated: false,
            opensNewWindow: false
        ))
        decisionHandler(disposition == .allow ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        appState.beginLoading(webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        appState.finishLoading(webView.url)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        report(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        appState.failLoading("Web content stopped unexpectedly. Reload is available.")
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.title = "Seleccionar logo para ticket"
        panel.prompt = "Seleccionar imagen"
        panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        let finish: (NSApplication.ModalResponse) -> Void = { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
        if let window = webView.window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    /// `window.open` from the portal (the physician opens studies in the viewer this way and keeps
    /// the opener link for `postMessage`). Same-origin or sign-in pages open in a new app window;
    /// anything else goes to the default browser.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        let url = navigationAction.request.url
        let isBlank = url == nil || url?.absoluteString.isEmpty == true || url?.absoluteString == "about:blank"
        if !isBlank {
            switch navigationPolicy.disposition(for: NavigationRequest(url: url, isUserInitiated: true, opensNewWindow: false)) {
            case .allow, .loadInCurrentWebView: break
            case .openExternally:
                if let url { NSWorkspace.shared.open(url) }
                return nil
            case .block:
                appState.noteBlockedNavigation(url)
                return nil
            }
        }
        let child = AutoScalingWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        child.allowsBackForwardNavigationGestures = false
        let screenFrame = (webView.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        let window = NSWindow(contentRect: screenFrame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Belstrel PACS · Visor"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = child
        window.setFrame(screenFrame, display: true)
        window.makeKeyAndOrderFront(nil)
        childWindows.append(window)
        NotificationCenter.default.addObserver(self, selector: #selector(childWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
        return child
    }

    @objc private func childWindowWillClose(_ note: Notification) {
        guard let closed = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: closed)
        (closed.contentView as? WKWebView)?.stopLoading()
        childWindows.removeAll { $0 === closed }
    }

    func webViewDidClose(_ webView: WKWebView) {
        childWindows.first { $0.contentView === webView }?.close()
    }

    private func report(_ error: Error) {
        let value = error as NSError
        if value.domain == NSURLErrorDomain && value.code == NSURLErrorCancelled { return }
        appState.failLoading("Web load failed (\(value.domain) \(value.code)).")
    }
}
