import AppKit
import Foundation

final class HardwareController: HardwareControlling {
    static let shared = HardwareController()

    private let printer: PrinterAdapter
    private let drawer: PrinterDrivenDrawerAdapter
    private let logoStore: TicketLogoStore
    private let profileStore: DeviceProfileStore
    private let now: () -> Date
    private let conflictingApplicationRunning: () -> Bool
    private let hardwareEnabled: Bool
    private var printResults: [String: [String: Any]] = [:]
    private let printLock = NSLock()

    init(
        printer: PrinterAdapter? = nil,
        logoStore: TicketLogoStore = .shared,
        profileStore: DeviceProfileStore = DeviceProfileStore(),
        environment: [String: String] = ProcessInfo.processInfo.environment,
        userDefaults: UserDefaults = .standard,
        conflictingApplicationRunning: @escaping () -> Bool = HardwareController.isAltosRunning,
        now: @escaping () -> Date = Date.init
    ) {
        let selectedPrinter = printer ?? ECLinePrinterAdapter(logoStore: logoStore)
        self.printer = selectedPrinter
        self.logoStore = logoStore
        self.profileStore = profileStore
        self.now = now
        self.conflictingApplicationRunning = conflictingApplicationRunning
        // Local, non-secret machine opt-in: process environment for development,
        // or `defaults write dev.romeruu.apollo-reception APOLLO_ENABLE_POS_HARDWARE -bool true`
        // on the reception Mac. Drawer control stays Debug-only regardless.
        hardwareEnabled = environment["APOLLO_ENABLE_POS_HARDWARE"] == "1"
            || userDefaults.bool(forKey: "APOLLO_ENABLE_POS_HARDWARE")
        // The cash drawer hangs off the receipt printer (RJ11). It opens on cash opening/closing when
        // this Mac opts in with `APOLLO_ENABLE_CASH_DRAWER`; the supervisor diagnostic stays Debug-only.
        #if DEBUG
        let diagnosticAllowed = environment["APOLLO_ENABLE_DRAWER_DIAGNOSTICS"] == "1"
        #else
        let diagnosticAllowed = false
        #endif
        let cashDrawerEnabled = environment["APOLLO_ENABLE_CASH_DRAWER"] == "1"
            || userDefaults.bool(forKey: "APOLLO_ENABLE_CASH_DRAWER")
        drawer = PrinterDrivenDrawerAdapter(
            printer: selectedPrinter,
            enabled: diagnosticAllowed || cashDrawerEnabled,
            diagnosticAllowed: diagnosticAllowed,
            now: now
        )
    }

    func capabilities() -> [String: Any] {
        let printing = hardwareEnabled && printer.isAvailable && !conflictingApplicationRunning()
        return [
            "printing": printing,
            "cashDrawer": printing && drawer.isAvailable,
            "printerStatus": false,
            "deviceSettings": true
        ]
    }

    func listPrinters() throws -> [[String: Any]] {
        printer.isAvailable ? [printer.information(isDefault: true)] : []
    }

    func printerStatus(printerId: String?) throws -> [String: Any] {
        let id = printerId ?? ECLinePrinterAdapter.queueName
        guard id == ECLinePrinterAdapter.queueName else {
            return ["printerId": id, "state": "unavailable", "message": "Printer is not supported by this adapter."]
        }
        guard printer.isAvailable else {
            return ["printerId": id, "state": "unavailable", "message": "La cola CUPS de Belstrel PACS no está configurada."]
        }
        if conflictingApplicationRunning() {
            return [
                "printerId": id,
                "state": "busy",
                "message": "Belstrel PACS no puede imprimir mientras ALTOS está abierto (comparten la impresora USB)."
            ]
        }
        return [
            "printerId": id,
            "state": "ready",
            "message": "CUPS queue is reachable; physical paper/cover state is not observable."
        ]
    }

    func printTest(options: [String: Any]) throws -> [String: Any] {
        let jobID = UUID().uuidString
        let preferences = try resolvedPreferences(options: options)
        let document = syntheticDocument(includeLogo: preferences.logoEnabled && logoStore.metadata() != nil)
        return try submit(document: document, preferences: preferences, copies: options["copies"] as? Int ?? 1, printJobID: jobID)
    }

    func printJob(payload: [String: Any]) throws -> [String: Any] {
        guard let printJobID = payload["printJobId"] as? String,
              let document = payload["document"] as? [String: Any],
              let options = payload["options"] as? [String: Any] else {
            throw BridgeError(code: .invalidRequest, message: "Structured print job is invalid.")
        }
        let preferences = try resolvedPreferences(options: options)
        return try submit(
            document: document,
            preferences: preferences,
            copies: options["copies"] as? Int ?? 1,
            printJobID: printJobID
        )
    }

    func drawerStatus() throws -> [String: Any] { drawer.status() }

    func openDrawer(payload: [String: Any]) throws -> [String: Any] {
        NSLog("[drawer] request %@ hardware=%d drawer=%d", payload["reasonCode"] as? String ?? "?", hardwareEnabled ? 1 : 0, drawer.isAvailable ? 1 : 0)
        guard hardwareEnabled else {
            throw BridgeError(code: .drawerUnavailable, message: "POS hardware is not enabled on this Mac.")
        }
        guard !conflictingApplicationRunning() else {
            throw BridgeError(code: .drawerUnavailable, message: "Belstrel PACS no puede abrir el cajón mientras ALTOS está abierto.")
        }
        do {
            let result = try drawer.open(payload: payload)
            NSLog("[drawer] %@ ok", payload["reasonCode"] as? String ?? "?")
            return result
        } catch {
            NSLog("[drawer] %@ refused: %@", payload["reasonCode"] as? String ?? "?", String(describing: error))
            throw error
        }
    }

    func deviceProfile() throws -> [String: Any] {
        let preferences = profileStore.load()
        var ticket: [String: Any] = [
            "width": preferences.width.rawValue,
            "cutMode": preferences.cutMode.rawValue,
            "logoEnabled": preferences.logoEnabled,
            "logoAlignment": preferences.logoAlignment.rawValue
        ]
        if let logo = logoStore.metadata() { ticket["logo"] = logo.dictionary }
        return [
            "deviceId": "apollo-reception-imac",
            "displayName": "Belstrel PACS Recepción iMac",
            "platform": "macos",
            "settingsWritable": true,
            "selectedPrinterId": preferences.printerId,
            "ticket": ticket,
            "diagnosticDrawerEnabled": drawer.isAvailable
        ]
    }

    func updateDeviceProfile(payload: [String: Any]) throws -> [String: Any] {
        var preferences = profileStore.load()
        if let printerID = payload["printerId"] as? String {
            guard printerID == ECLinePrinterAdapter.queueName else {
                throw BridgeError(code: .printerUnavailable, message: "Selected printer has no supported native adapter.")
            }
            preferences.printerId = printerID
        }
        if let raw = payload["width"] as? String, let value = ReceiptPaperWidth(rawValue: raw) { preferences.width = value }
        if let raw = payload["cutMode"] as? String, let value = ReceiptCutMode(rawValue: raw) { preferences.cutMode = value }
        if let value = payload["logoEnabled"] as? Bool { preferences.logoEnabled = value }
        if let raw = payload["logoAlignment"] as? String, let value = LogoAlignment(rawValue: raw) { preferences.logoAlignment = value }
        try profileStore.save(preferences)
        return try deviceProfile()
    }

    func selectTicketLogo() throws -> [String: Any] {
        let metadata = try logoStore.selectLogo()
        var preferences = profileStore.load()
        preferences.logoEnabled = true
        try profileStore.save(preferences)
        return metadata.dictionary
    }

    func removeTicketLogo() throws -> [String: Any] {
        let removed = try logoStore.removeLogo()
        var preferences = profileStore.load()
        preferences.logoEnabled = false
        try profileStore.save(preferences)
        return ["removed": removed]
    }

    func diagnosticPreviewBitmap() throws -> ReceiptBitmap {
        try ReceiptRasterizer().rasterize(
            document: syntheticDocument(includeLogo: false),
            width: .mm80,
            logoURL: nil,
            logoAlignment: .center
        )
    }

    private func resolvedPreferences(options: [String: Any]) throws -> LocalDevicePreferences {
        guard hardwareEnabled else {
            throw BridgeError(code: .unsupportedCapability, message: "Physical POS hardware requires explicit local opt-in.")
        }
        guard !conflictingApplicationRunning() else {
            throw BridgeError(
                code: .printerBusy,
                message: "Belstrel PACS no puede imprimir mientras ALTOS está abierto (comparten la impresora USB)."
            )
        }
        var preferences = profileStore.load()
        if let printerID = options["printerId"] as? String {
            guard printerID == preferences.printerId, printerID == ECLinePrinterAdapter.queueName else {
                throw BridgeError(code: .printerUnavailable, message: "Requested printer is not the selected supported adapter.")
            }
        }
        if let raw = options["width"] as? String, let value = ReceiptPaperWidth(rawValue: raw) { preferences.width = value }
        if let raw = options["cutMode"] as? String, let value = ReceiptCutMode(rawValue: raw) { preferences.cutMode = value }
        return preferences
    }

    private func submit(
        document: [String: Any],
        preferences: LocalDevicePreferences,
        copies: Int,
        printJobID: String
    ) throws -> [String: Any] {
        printLock.lock()
        defer { printLock.unlock() }
        if let prior = printResults[printJobID] { return prior }
        guard !conflictingApplicationRunning() else {
            throw BridgeError(
                code: .printerBusy,
                message: "Belstrel PACS no puede imprimir mientras ALTOS está abierto (comparten la impresora USB)."
            )
        }
        guard hardwareEnabled && printer.isAvailable else {
            throw BridgeError(code: .printerUnavailable, message: "Physical printer adapter is unavailable.")
        }
        let acceptedAt = now()
        _ = try printer.submit(
            document: document,
            preferences: preferences,
            copies: copies,
            printJobID: printJobID
        )
        let result: [String: Any] = [
            "printJobId": printJobID,
            "status": "accepted",
            "acceptedAt": Self.timestamp(acceptedAt)
        ]
        printResults[printJobID] = result
        return result
    }

    private func syntheticDocument(includeLogo: Bool) -> [String: Any] {
        let money: [String: Any] = ["currency": "MXN", "amount": "100.00"]
        let zero: [String: Any] = ["currency": "MXN", "amount": "0.00"]
        return [
            "version": 1,
            "kind": "voucher",
            "documentId": UUID().uuidString,
            "reference": "TEST-0001",
            "issuedAt": Self.timestamp(now()),
            "header": ["lines": ["PRUEBA DE IMPRESIÓN", "Bridge: Connected"]],
            "facility": ["name": "BELSTREL PACS"]
                .merging(includeLogo ? ["logoReference": TicketLogoStore.assetID] : [:]) { current, _ in current },
            "lines": [["description": "Texto sintético á é í ó ú ñ Ñ", "quantity": "1", "unitAmount": money, "total": money]],
            "subtotal": money,
            "adjustments": [],
            "total": money,
            "payments": [["method": "cash", "label": "Pago", "amount": money]],
            "change": zero,
            "footer": ["lines": ["*** TICKET SINTÉTICO ***", "*** SIN VALIDEZ CLÍNICA ***"]]
        ]
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private static func isAltosRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: "com.alto.pluton").isEmpty
    }
}
