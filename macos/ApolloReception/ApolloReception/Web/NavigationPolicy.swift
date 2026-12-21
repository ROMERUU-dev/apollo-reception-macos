import Foundation

struct NavigationRequest {
    let url: URL?
    let isUserInitiated: Bool
    let opensNewWindow: Bool
}

enum NavigationDisposition: Equatable {
    case allow
    case loadInCurrentWebView
    case openExternally
    case block
}

struct NavigationPolicy {
    let origins: OriginPolicy

    func disposition(for request: NavigationRequest) -> NavigationDisposition {
        // "Reenviar por WhatsApp de recepción": the portal sends the results link through the
        // clinic's own WhatsApp (wa.me). It is opened with a script after an API call, so it is
        // never a link click; hand it to WhatsApp/the browser instead of blocking it (blank window).
        if WhatsAppLink.matches(request.url) { return .openExternally }
        switch origins.classify(request.url) {
        case .apollo, .oidc:
            return request.opensNewWindow ? .loadInCurrentWebView : .allow
        case .external:
            return request.isUserInitiated ? .openExternally : .block
        case .blocked:
            return .block
        }
    }
}


/// wa.me / api.whatsapp.com / whatsapp:// links that the portal uses to share results.
enum WhatsAppLink {
    static let hosts: Set<String> = ["wa.me", "api.whatsapp.com", "web.whatsapp.com"]

    static func matches(_ url: URL?) -> Bool {
        guard let url, let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "whatsapp" { return true }
        guard scheme == "https", let host = url.host?.lowercased(), url.user == nil, url.password == nil else { return false }
        return hosts.contains(host)
    }

    /// `whatsapp://send?phone=…&text=…` for the WhatsApp app, from a wa.me or api.whatsapp.com link.
    static func appURL(for url: URL) -> URL? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if components.scheme?.lowercased() == "whatsapp" { return url }
        var phone: String?
        if components.host?.lowercased() == "wa.me" {
            let digits = components.path.filter(\.isNumber)
            phone = digits.isEmpty ? nil : digits
        } else {
            phone = components.queryItems?.first(where: { $0.name == "phone" })?.value?.filter(\.isNumber)
        }
        let text = components.queryItems?.first(where: { $0.name == "text" })?.value
        var app = URLComponents()
        app.scheme = "whatsapp"
        app.host = "send"
        var items: [URLQueryItem] = []
        if let phone, !phone.isEmpty { items.append(URLQueryItem(name: "phone", value: phone)) }
        if let text { items.append(URLQueryItem(name: "text", value: text)) }
        app.queryItems = items.isEmpty ? nil : items
        return app.url
    }
}
