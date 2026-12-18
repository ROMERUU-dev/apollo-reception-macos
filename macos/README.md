# Native macOS layer

`ApolloReception/` contains the real SwiftUI/AppKit/WebKit application and its Xcode project. The product is `ApolloReception.app`; it embeds the existing Apollo `/recepcion` web route in a persistent `WKWebView` and exposes the narrow Bridge Protocol v1 handler.

The bridge implements introspection plus printing, printer status, device settings, ticket-logo branding, and a printer-driven cash-drawer pulse for the EC Line EC-PM-80320 (see [ADR 0002](../docs/adr/0002-ec-line-physical-pos-adapter.md)). Jobs go to a raw CUPS queue `Apollo_EC_PM_80320` (PPD in `tools/cups/`); there is no vendor SDK and no raw USB/serial API exposed to web content. There is no signing configuration, notarization, or installer yet.

`../Generated/ApolloBridgeModels.swift` and `../Support/JSONValue.swift` are schema-generated Codable models (`npm run generate:swift`, verified by `npm run check:swift`). They are not yet part of the Xcode target.

See [macOS native shell](../docs/macos-native-shell.md) for configuration, build, test, and validation boundaries.
