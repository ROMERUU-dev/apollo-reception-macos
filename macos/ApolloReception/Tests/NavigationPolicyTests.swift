import XCTest
@testable import ApolloReception

final class NavigationPolicyTests: XCTestCase {
    private var policy: NavigationPolicy!

    override func setUpWithError() throws {
        policy = NavigationPolicy(origins: OriginPolicy(
            apolloOrigin: try WebOrigin(url: XCTUnwrap(URL(string: "https://apollo.example"))),
            oidcOrigins: [try WebOrigin(url: XCTUnwrap(URL(string: "https://login.example")))],
            externalOrigins: [try WebOrigin(url: XCTUnwrap(URL(string: "https://docs.example")))]
        ))
    }

    func testApolloOriginIsAllowed() {
        XCTAssertEqual(disposition("https://apollo.example/recepcion"), .allow)
    }

    func testOIDCOriginIsAllowed() {
        XCTAssertEqual(disposition("https://login.example/oauth/authorize"), .allow)
    }

    func testUnknownHTTPSOriginIsBlocked() {
        XCTAssertEqual(disposition("https://unknown.example/"), .block)
    }

    func testJavaScriptSchemeIsBlocked() {
        XCTAssertEqual(disposition("javascript:alert(1)"), .block)
    }

    func testFileSchemeIsBlocked() {
        XCTAssertEqual(disposition("file:///tmp/index.html"), .block)
    }

    func testMalformedURLIsBlocked() {
        XCTAssertEqual(policy.disposition(for: NavigationRequest(url: nil, isUserInitiated: false, opensNewWindow: false)), .block)
    }

    func testAllowlistedExternalLinkOpensOutsideOnlyWhenUserInitiated() {
        XCTAssertEqual(disposition("https://docs.example/help", userInitiated: true), .openExternally)
        XCTAssertEqual(disposition("https://docs.example/help", userInitiated: false), .block)
    }

    func testWhatsAppLinksOpenOutsideEvenFromScript() {
        XCTAssertEqual(disposition("https://wa.me/526383837070?text=Hola"), .openExternally)
        XCTAssertEqual(disposition("https://api.whatsapp.com/send?phone=526383837070"), .openExternally)
        XCTAssertEqual(disposition("whatsapp://send?phone=526383837070"), .openExternally)
        XCTAssertEqual(disposition("http://wa.me/526383837070"), .block)
        XCTAssertEqual(disposition("https://wa.me.evil.example/1"), .block)
    }

    func testWhatsAppAppURLKeepsPhoneAndText() throws {
        let app = try XCTUnwrap(WhatsAppLink.appURL(for: XCTUnwrap(URL(string: "https://wa.me/16025551234?text=Su%20estudio%20https%3A%2F%2Fportal.example%2Fp%3Ftoken%3Dabc"))))
        let items = URLComponents(url: app, resolvingAgainstBaseURL: false)?.queryItems
        XCTAssertEqual(app.scheme, "whatsapp")
        XCTAssertEqual(app.host, "send")
        XCTAssertEqual(items?.first { $0.name == "phone" }?.value, "16025551234")
        XCTAssertEqual(items?.first { $0.name == "text" }?.value, "Su estudio https://portal.example/p?token=abc")
    }

    func testApolloNewWindowLoadsInCurrentWebView() {
        XCTAssertEqual(disposition("https://apollo.example/recepcion/settings", opensNewWindow: true), .loadInCurrentWebView)
    }

    func testBridgePrivilegeBelongsOnlyToApolloOrigin() {
        let origins = policy.origins
        XCTAssertTrue(origins.allowsBridge(scheme: "https", host: "apollo.example", port: 443))
        XCTAssertFalse(origins.allowsBridge(scheme: "https", host: "login.example", port: 443))
        XCTAssertFalse(origins.allowsBridge(scheme: "https", host: "unknown.example", port: 443))
        XCTAssertTrue(origins.allowsBridge(documentURL: URL(string: "https://apollo.example/recepcion")))
        XCTAssertFalse(origins.allowsBridge(documentURL: URL(string: "https://apollo.example/auth/realms/apollo")))
        XCTAssertFalse(origins.allowsBridge(documentURL: URL(string: "https://apollo.example/oauth2/start")))
    }

    private func disposition(
        _ value: String,
        userInitiated: Bool = false,
        opensNewWindow: Bool = false
    ) -> NavigationDisposition {
        policy.disposition(for: NavigationRequest(
            url: URL(string: value),
            isUserInitiated: userInitiated,
            opensNewWindow: opensNewWindow
        ))
    }
}
