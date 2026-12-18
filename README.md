# Apollo Reception for macOS

Apollo Reception keeps the existing Apollo React `/recepcion` UI and adds a narrow, versioned desktop bridge for device capabilities. It does not rewrite Reception in Swift.

**Current status: macOS Native Shell Phase.** The portable Linux foundation remains intact, and a real SwiftUI/AppKit `ApolloReception.app` now embeds WKWebView plus the minimum Bridge Protocol v1 implementation. No patient or production data belongs in this public repository.

## Architecture

```text
Apollo React /recepcion
        │
ReceiptPrintingService / CashDrawerService
        │
ApolloDesktopBridge
   ├── BrowserAdapter
   ├── MockDesktopAdapter (Linux development only)
   └── Mac WKWebView transport
                │
        Swift + WKWebView bridge shell
```

The web page can send only ten strict commands. There is no arbitrary shell, filesystem, USB, serial, or raw printer-byte API.

## Run on Linux

Node 22.12 or newer and npm 10 or newer are required.

```bash
npm ci
npm run typecheck
npm test
npm run build
npm run simulator
```

For a non-interactive demonstration of all required states:

```bash
npm run simulator:demo
```

The browser simulator supports ready/offline/out-of-paper/busy printer states, available/unavailable/open/closed drawer states, redacted event logs, authorized and rejected mock actions, and 58/80 mm conceptual previews. It does not access physical devices.

## Packages

- `@apollo/bridge-contract`: protocol types, JSON Schema runtime validation, size limits, and deterministic envelopes.
- `@apollo/bridge-client`: correlated client, timeout/cancellation handling, BrowserAdapter, and the `apolloBridge` WKWebView transport (JavaScript half of the native channel).
- `@apollo/receipt-core`: structured tickets, safe decimal money, text preview, and escaped HTML preview.
- `@apollo/hardware-mock`: deterministic Linux device adapter and validated in-process transport.
- `@apollo/react-integration`: the Apollo composition root (`composeDesktopPlatform`), centralized printing/drawer services, and fail-closed mode selection.
- `@apollo/webview-policy`: portable WKWebView origin/navigation/route/external-link policy as reviewable, tested configuration.
- `@apollo/swift-models`: generates Swift Codable models from the JSON Schemas (`npm run generate:swift`, drift-checked by `npm run check:swift`).

See [Apollo integration](docs/apollo-integration.md) for the adoption boundary. The package dependency should be pinned to a reviewed tag or commit; do not copy source into Apollo or make the web build depend on macOS.

## Native macOS shell

The real Xcode project, configuration model, navigation/origin policies, Swift bridge, tests, and CLI build commands live under `macos/ApolloReception`. See [macOS native shell](docs/macos-native-shell.md).

Printing, printer status, device settings, and ticket-logo branding are routed to the native EC Line EC-PM-80320 adapter through a raw CUPS queue named `Apollo_EC_PM_80320` (see [ADR 0002](docs/adr/0002-ec-line-physical-pos-adapter.md)). Print results report `accepted`, never proof of paper output. The cash drawer only reports `pulse_sent` (never physical `open`); its status stays `unknown`, and the diagnostic pulse is Debug-only with explicit local opt-in. Release drawer control stays denied until a backend Hardware Action Grant exists. Physical printing on the reception iMac is not yet validated.

## Explicitly not validated

This phase does **not** claim a working Apollo production login/OIDC flow, AppKit printing, printer vendor SDK, ESC/POS transport, physical drawer control, Apple Silicon run, Apple signing, notarization, or DMG. Those require the missing deployment configuration, accounts, distribution decisions, and real target hardware described in [macOS handoff](docs/macos-handoff.md).
