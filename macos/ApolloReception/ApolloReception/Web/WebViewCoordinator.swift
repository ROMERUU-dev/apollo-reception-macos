import AppKit
import PDFKit
import UniformTypeIdentifiers
@preconcurrency import WebKit

extension Notification.Name {
    /// ⌘P from the app menu: print the page in the key window (list, viewer or a print sheet).
    static let apolloPrintKeyWindow = Notification.Name("apolloPrintKeyWindow")
}

@MainActor
final class WebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let navigationPolicy: NavigationPolicy
    private unowned let appState: AppState

    weak var webView: WKWebView?
    var bridgeHandler: BridgeMessageHandler?
    var lastReloadGeneration = 0
    /// Windows opened by the portal with `window.open` (e.g. the study viewer). Kept alive here.
    private var childWindows: [NSWindow] = []
    /// Viewer windows opened from the main portal window (the list): one per open study, shown as
    /// TABS of one window. The technician leaves the next studies open; signing one closes its tab
    /// (the list closes it) and the next one stays. The tab shows the page title (the patient).
    private var viewerWindows: [NSWindow] = []
    private var titleObservations: [ObjectIdentifier: NSKeyValueObservation] = [:]

    init(configuration: AppConfiguration, appState: AppState) {
        navigationPolicy = NavigationPolicy(origins: OriginPolicy(configuration: configuration))
        self.appState = appState
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(printKeyWindow), name: .apolloPrintKeyWindow, object: nil)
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
        // "Solo el reporte" in the station app: print the report PDF natively instead of opening it.
        if let url, url.path.hasSuffix("/report.pdf"),
           URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains(where: { $0.name == "print" && $0.value == "1" }) == true {
            printReportPDF(url, from: webView)
            return nil
        }

        let openedFromList = webView === self.webView
        let child = AutoScalingWebView(frame: .zero, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        child.allowsBackForwardNavigationGestures = false
        let ownScreen = webView.window?.screen ?? NSScreen.main
        // The list lives on one screen (the side one); the viewer goes to the other one, preferring
        // the iMac's own display. Popups opened from the viewer (print sheets) stay on its screen.
        let screen = openedFromList ? Self.viewerScreen(listScreen: ownScreen) : ownScreen
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1400, height: 900)
        var frame = visible
        if let w = windowFeatures.width?.doubleValue, let h = windowFeatures.height?.doubleValue, !openedFromList {
            let size = NSSize(width: min(w, visible.width), height: min(h, visible.height))
            frame = NSRect(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2, width: size.width, height: size.height)
        }
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = openedFromList ? "Belstrel PACS · Visor" : "Belstrel PACS"
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentView = child
        if openedFromList {
            window.tabbingIdentifier = "belstrel-visor"
            window.tabbingMode = .preferred
            // The tab label follows the viewer's <title> ("PACIENTE · Belstrel PACS").
            titleObservations[ObjectIdentifier(window)] = child.observe(\.title, options: [.new]) { [weak window] view, _ in
                guard let title = view.title, !title.isEmpty else { return }
                DispatchQueue.main.async { window?.title = title }
            }
            if let host = viewerWindows.last(where: { $0.isVisible }) {
                host.addTabbedWindow(window, ordered: .above)
            } else {
                window.setFrame(frame, display: true)
            }
            viewerWindows.append(window)
        } else {
            window.setFrame(frame, display: true)
        }
        window.makeKeyAndOrderFront(nil)
        childWindows.append(window)
        NotificationCenter.default.addObserver(self, selector: #selector(childWindowWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
        return child
    }

    /// Any screen but the list's: the built-in display first (the iMac), then the primary one.
    static func viewerScreen(listScreen: NSScreen?) -> NSScreen? {
        let others = NSScreen.screens.filter { $0 != listScreen }
        guard !others.isEmpty else { return listScreen }
        func isBuiltIn(_ screen: NSScreen) -> Bool {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return false }
            return CGDisplayIsBuiltin(CGDirectDisplayID(id.uint32Value)) != 0
        }
        return others.first(where: isBuiltIn) ?? others.first(where: { $0 == NSScreen.screens.first }) ?? others.first
    }

    // MARK: Printing

    /// `window.print()` reaches a WKWebView's UI delegate on macOS only through WebKit's private
    /// delegate selectors; without them it does nothing. Print the page with its print CSS.
    @objc(_webView:printFrame:)
    func _webView(_ webView: WKWebView, printFrame frame: AnyObject) {
        runPrint(webView)
    }

    @objc(_webView:printFrame:pdfFirstPageSize:completionHandler:)
    func _webView(_ webView: WKWebView, printFrame frame: AnyObject, pdfFirstPageSize: CGSize, completionHandler: @escaping () -> Void) {
        runPrint(webView)
        completionHandler()
    }

    @objc private func printKeyWindow() {
        guard let key = NSApp.keyWindow else { return }
        if let web = key.contentView as? WKWebView {
            runPrint(web)
        } else if let main = webView, main.window === key {
            runPrint(main)
        }
    }

    static func letterPrintInfo() -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.paperSize = NSSize(width: 612, height: 792) // carta
        info.topMargin = 0
        info.bottomMargin = 0
        info.leftMargin = 0
        info.rightMargin = 0
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        return info
    }

    private func runPrint(_ target: WKWebView) {
        let operation = target.printOperation(with: Self.letterPrintInfo())
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        // WKWebView prints blank pages unless the operation's view has a frame.
        operation.view?.frame = target.bounds
        if let window = target.window {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    /// Fetch the report PDF with the web view's session cookies and print it with PDFKit, so the
    /// médico gets the macOS print dialog (the Mac's printer or the recepción Epson) directly.
    private func printReportPDF(_ url: URL, from webView: WKWebView) {
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            var request = URLRequest(url: url)
            request.setValue("application/pdf", forHTTPHeaderField: "Accept")
            let matching = cookies.filter { cookie in
                guard let host = url.host else { return false }
                let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
                return host == domain || host.hasSuffix("." + domain)
            }
            HTTPCookie.requestHeaderFields(with: matching).forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            URLSession.shared.dataTask(with: request) { data, response, _ in
                Task { @MainActor in
                    guard let self else { return }
                    let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
                    guard ok, let data, let document = PDFDocument(data: data),
                          let operation = document.printOperation(for: Self.letterPrintInfo(), scalingMode: .pageScaleToFit, autoRotate: true)
                    else {
                        self.appState.failLoading("No se pudo obtener el reporte para imprimir.")
                        return
                    }
                    operation.showsPrintPanel = true
                    if let window = webView.window {
                        operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
                    } else {
                        operation.run()
                    }
                }
            }.resume()
        }
    }

    @objc private func childWindowWillClose(_ note: Notification) {
        guard let closed = note.object as? NSWindow else { return }
        NotificationCenter.default.removeObserver(self, name: NSWindow.willCloseNotification, object: closed)
        (closed.contentView as? WKWebView)?.stopLoading()
        childWindows.removeAll { $0 === closed }
        viewerWindows.removeAll { $0 === closed }
        titleObservations.removeValue(forKey: ObjectIdentifier(closed))?.invalidate()
    }

    /// `win.focus()` from the list on a study that is already open: bring its tab to the front.
    @objc(_focusWebView:)
    func _focusWebView(_ webView: WKWebView) {
        webView.window?.makeKeyAndOrderFront(nil)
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
