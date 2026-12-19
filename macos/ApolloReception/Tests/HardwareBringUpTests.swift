import AppKit
import XCTest
@testable import ApolloReception

final class HardwareBringUpTests: XCTestCase {
    private var temporaryURL: URL!

    override func setUpWithError() throws {
        temporaryURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryURL)
    }

    func testECLineAdapterSelectionIsExactAndQueueGated() {
        let unavailable = ECLinePrinterAdapter(spooler: RecordingSpooler(queueAvailable: false), logoStore: TicketLogoStore(baseURL: temporaryURL))
        XCTAssertFalse(unavailable.isAvailable)
        let available = ECLinePrinterAdapter(spooler: RecordingSpooler(queueAvailable: true), logoStore: TicketLogoStore(baseURL: temporaryURL))
        XCTAssertTrue(available.isAvailable)
        XCTAssertEqual(available.information(isDefault: true)["id"] as? String, "Apollo_EC_PM_80320")
        XCTAssertEqual(available.information(isDefault: true)["dpi"] as? Int, 203)
    }

    func testCutMappingAndExactlyOneCut() {
        let bitmap = ReceiptBitmap(width: 8, height: 1, packedMonochromeData: Data([0xff]))
        let none = ESCPOSJobBuilder.receipt(bitmap: bitmap, cutMode: .none)
        let full = ESCPOSJobBuilder.receipt(bitmap: bitmap, cutMode: .full)
        let partial = ESCPOSJobBuilder.receipt(bitmap: bitmap, cutMode: .partial)
        XCTAssertEqual(occurrences(of: [0x1d, 0x56], in: none), 0)
        XCTAssertTrue(none.suffix(3).elementsEqual([0x1b, 0x64, ESCPOSJobBuilder.finalFeedLines]))
        XCTAssertEqual(occurrences(of: [0x1d, 0x56], in: full), 1)
        XCTAssertTrue(full.suffix(3).elementsEqual([0x1d, 0x56, 0x00]))
        XCTAssertEqual(occurrences(of: [0x1d, 0x56], in: partial), 1)
        XCTAssertTrue(partial.suffix(3).elementsEqual([0x1d, 0x56, 0x01]))
    }

    func testReceiptOrderingIsInitializeRasterFeedCut() {
        let bitmap = ReceiptBitmap(width: 8, height: 1, packedMonochromeData: Data([0x80]))
        let data = ESCPOSJobBuilder.receipt(bitmap: bitmap, cutMode: .partial)
        XCTAssertTrue(data.starts(with: [0x1b, 0x40]))
        XCTAssertLessThan(index(of: [0x1d, 0x76, 0x30], in: data)!, index(of: [0x1b, 0x64], in: data)!)
        XCTAssertLessThan(index(of: [0x1b, 0x64], in: data)!, index(of: [0x1d, 0x56], in: data)!)
    }

    func testDrawerPulseUsesDocumentedHighLevelAdapterSequence() {
        XCTAssertEqual(ESCPOSJobBuilder.drawerPulse(), Data([0x1b, 0x40, 0x1b, 0x70, 0x00, 0x32, 0x64]))
    }

    func testPNGValidImportAndAtomicReplacement() throws {
        let store = TicketLogoStore(baseURL: temporaryURL)
        let firstURL = try writePNG(name: "first.png", width: 4, height: 2, gray: 0)
        let first = try store.importLogo(from: firstURL)
        XCTAssertEqual(first.assetId, "ticket-logo")
        XCTAssertEqual(first.logicalName, "first.png")
        XCTAssertEqual(first.width, 4)
        XCTAssertEqual(first.height, 2)
        XCTAssertEqual(first.sha256.count, 64)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: store.assetURL.path)[.posixPermissions] as? Int, 0o600)

        let secondURL = try writePNG(name: "second.png", width: 3, height: 3, gray: 255)
        let second = try store.importLogo(from: secondURL)
        XCTAssertNotEqual(first.sha256, second.sha256)
        XCTAssertEqual(store.metadata(), second)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.assetURL.path))
    }

    func testPNGWrongMagicCorruptAndOversizedAreRejected() throws {
        let store = TicketLogoStore(baseURL: temporaryURL)
        let wrong = temporaryURL.appendingPathComponent("wrong.png")
        try Data("not-png".utf8).write(to: wrong)
        assertBridgeError(.assetInvalid) { try store.importLogo(from: wrong) }

        let corrupt = temporaryURL.appendingPathComponent("corrupt.png")
        try Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]).write(to: corrupt)
        assertBridgeError(.assetInvalid) { try store.importLogo(from: corrupt) }

        let oversized = temporaryURL.appendingPathComponent("oversized.png")
        var data = Data(repeating: 0, count: TicketLogoStore.maximumFileBytes + 1)
        data.replaceSubrange(0..<8, with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        try data.write(to: oversized)
        assertBridgeError(.assetTooLarge) { try store.importLogo(from: oversized) }
    }

    func testLogoStoreRejectsSymlinkOverwrite() throws {
        let branding = temporaryURL.appendingPathComponent("branding", isDirectory: true)
        try FileManager.default.createDirectory(at: branding, withIntermediateDirectories: true)
        let outside = temporaryURL.appendingPathComponent("outside")
        try Data().write(to: outside)
        try FileManager.default.createSymbolicLink(
            at: branding.appendingPathComponent("ticket-logo.png"),
            withDestinationURL: outside
        )
        let source = try writePNG(name: "safe.png", width: 2, height: 2, gray: 64)
        let store = TicketLogoStore(baseURL: temporaryURL)
        assertBridgeError(.assetInvalid) { try store.importLogo(from: source) }
    }

    func testLogoScalingPreservesAspectRatioAndDoesNotUpscale() {
        let wide = ReceiptRasterizer.scaledLogoSize(original: NSSize(width: 1200, height: 300), maximumWidth: 576, maximumHeight: 180)
        XCTAssertEqual(wide.width / wide.height, 4, accuracy: 0.001)
        XCTAssertLessThanOrEqual(wide.width, 576)
        let small = ReceiptRasterizer.scaledLogoSize(original: NSSize(width: 100, height: 50), maximumWidth: 576, maximumHeight: 180)
        XCTAssertEqual(small, NSSize(width: 100, height: 50))
    }

    func testRasterWidthsAreDeterministicFor58And80() throws {
        let rasterizer = ReceiptRasterizer()
        let document = syntheticDocument()
        XCTAssertEqual(try rasterizer.rasterize(document: document, width: .mm58, logoURL: nil, logoAlignment: .center).width, 384)
        XCTAssertEqual(try rasterizer.rasterize(document: document, width: .mm80, logoURL: nil, logoAlignment: .center).width, 576)
    }

    func testRasterGraphicsContextKeepsAsymmetricGlyphTopLeftAndReadable() throws {
        let width = 120
        let height = 100
        var grayscale = [UInt8](repeating: 255, count: width * height)
        grayscale.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let graphics = ReceiptRasterizer.topLeftGraphicsContext(context, height: height)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            NSString(string: "F").draw(
                at: NSPoint(x: 10, y: 8),
                withAttributes: [
                    .font: NSFont.monospacedSystemFont(ofSize: 36, weight: .regular),
                    .foregroundColor: NSColor.black
                ]
            )
            NSGraphicsContext.restoreGraphicsState()
        }

        let ink = grayscale.enumerated().compactMap { offset, value -> (x: Int, y: Int)? in
            value < 128 ? (offset % width, offset / width) : nil
        }
        XCTAssertFalse(ink.isEmpty)
        let minX = try XCTUnwrap(ink.map(\.x).min())
        let maxX = try XCTUnwrap(ink.map(\.x).max())
        let averageY = ink.map(\.y).reduce(0, +) / ink.count
        XCTAssertLessThan(averageY, height / 2, "The glyph must remain in the requested top half.")

        let quarter = max(1, (maxX - minX + 1) / 4)
        let leftStemInk = ink.filter { $0.x < minX + quarter }.count
        let rightEdgeInk = ink.filter { $0.x > maxX - quarter }.count
        XCTAssertGreaterThan(leftStemInk, rightEdgeInk, "The F stem must remain on the left, not mirrored.")

        let bitmap = ReceiptBitmap(width: 8, height: 1, packedMonochromeData: Data([0x80]))
        XCTAssertNotNil(bitmap.previewImage())
    }

    func testDuplicatePrintJobIsNotResubmitted() throws {
        let printer = RecordingPrinter()
        let controller = makeController(printer: printer, environment: ["APOLLO_ENABLE_POS_HARDWARE": "1"])
        let payload: [String: Any] = ["printJobId": "90000000-0000-4000-8000-000000000001", "document": syntheticDocument(), "options": [:]]
        let first = try controller.printJob(payload: payload)
        let second = try controller.printJob(payload: payload)
        XCTAssertEqual(first["status"] as? String, "accepted")
        XCTAssertEqual(second["status"] as? String, "accepted")
        XCTAssertEqual(printer.printSubmissions, 1)
    }

    func testUnsupportedPrinterSelectionIsRejected() {
        let controller = makeController(printer: RecordingPrinter(), environment: [:])
        assertBridgeError(.printerUnavailable) { try controller.updateDeviceProfile(payload: ["printerId": "arbitrary-usb-device"]) }
    }

    func testCashOpeningAndClosingOpenTheDrawerOncePerSession() throws {
        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let printer = RecordingPrinter()
        let controller = makeController(printer: printer, environment: ["APOLLO_ENABLE_POS_HARDWARE": "1", "APOLLO_ENABLE_CASH_DRAWER": "1"], now: { clock })
        XCTAssertEqual(controller.capabilities()["cashDrawer"] as? Bool, true)
        func payload(_ id: String, _ reason: String, _ grant: String = "cash-session:a1b2c3d4-0000-4000-8000-000000000001") -> [String: Any] {
            ["actionId": id, "authorizationGrant": grant, "reasonCode": reason]
        }
        let opened = try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000001", "cash_opening"))
        XCTAssertEqual(opened["status"] as? String, "pulse_sent")
        XCTAssertEqual(opened["reasonCode"] as? String, "cash_opening")
        XCTAssertEqual(printer.drawerSubmissions, 1)
        // Same session and reason with a new action id: no second pulse.
        let repeated = try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000002", "cash_opening"))
        XCTAssertEqual(repeated["actionId"] as? String, "92000000-0000-4000-8000-000000000002")
        XCTAssertEqual(printer.drawerSubmissions, 1)
        clock.addTimeInterval(PrinterDrivenDrawerAdapter.cooldown)
        _ = try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000003", "cash_closing"))
        XCTAssertEqual(printer.drawerSubmissions, 2)
        // Other reasons, malformed grants and the diagnostic grant are refused in production mode.
        assertBridgeError(.drawerUnauthorized) { try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000004", "cash_payment")) }
        assertBridgeError(.drawerUnauthorized) { try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000005", "cash_opening", "cash-session:not-a-uuid")) }
        assertBridgeError(.drawerUnauthorized) { try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000006", "supervisor_override", PrinterDrivenDrawerAdapter.diagnosticGrant)) }
        // Manual button: every press with a new action id pulses, subject to the cooldown.
        clock.addTimeInterval(PrinterDrivenDrawerAdapter.cooldown)
        _ = try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000007", "supervisor_override"))
        XCTAssertEqual(printer.drawerSubmissions, 3)
        assertBridgeError(.cooldownActive) { try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000008", "supervisor_override")) }
        clock.addTimeInterval(PrinterDrivenDrawerAdapter.cooldown)
        _ = try controller.openDrawer(payload: payload("92000000-0000-4000-8000-000000000009", "supervisor_override"))
        XCTAssertEqual(printer.drawerSubmissions, 4)
    }

    func testCashDrawerStaysClosedWhileAltosRunsOrHardwareIsOff() {
        let altos = makeController(printer: RecordingPrinter(), environment: ["APOLLO_ENABLE_POS_HARDWARE": "1", "APOLLO_ENABLE_CASH_DRAWER": "1"], conflictingApplicationRunning: { true })
        let grant: [String: Any] = ["actionId": "93000000-0000-4000-8000-000000000001", "authorizationGrant": "cash-session:a1b2c3d4-0000-4000-8000-000000000001", "reasonCode": "cash_opening"]
        assertBridgeError(.drawerUnavailable) { try altos.openDrawer(payload: grant) }
        let off = makeController(printer: RecordingPrinter(), environment: ["APOLLO_ENABLE_CASH_DRAWER": "1"])
        assertBridgeError(.drawerUnavailable) { try off.openDrawer(payload: grant) }
    }

    func testDrawerDebugGateProductionDenialCooldownAndUnknownStatus() throws {
        let disabledPrinter = RecordingPrinter()
        let disabled = makeController(printer: disabledPrinter, environment: ["APOLLO_ENABLE_POS_HARDWARE": "1"])
        XCTAssertEqual(disabled.capabilities()["cashDrawer"] as? Bool, false)
        assertBridgeError(.drawerUnavailable) { try disabled.openDrawer(payload: drawerPayload(id: "91000000-0000-4000-8000-000000000001")) }

        var clock = Date(timeIntervalSince1970: 1_700_000_000)
        let printer = RecordingPrinter()
        let enabled = makeController(
            printer: printer,
            environment: ["APOLLO_ENABLE_POS_HARDWARE": "1", "APOLLO_ENABLE_DRAWER_DIAGNOSTICS": "1"],
            now: { clock }
        )
        XCTAssertEqual(enabled.capabilities()["cashDrawer"] as? Bool, true)
        XCTAssertEqual(try enabled.drawerStatus()["state"] as? String, "unknown")
        assertBridgeError(.drawerUnauthorized) {
            var invalid = drawerPayload(id: "91000000-0000-4000-8000-000000000002")
            invalid["authorizationGrant"] = "not-a-production-grant"
            return try enabled.openDrawer(payload: invalid)
        }
        let first = try enabled.openDrawer(payload: drawerPayload(id: "91000000-0000-4000-8000-000000000003"))
        XCTAssertEqual(first["status"] as? String, "pulse_sent")
        XCTAssertEqual(printer.drawerSubmissions, 1)
        XCTAssertNoThrow(try enabled.openDrawer(payload: drawerPayload(id: "91000000-0000-4000-8000-000000000003")))
        XCTAssertEqual(printer.drawerSubmissions, 1)
        assertBridgeError(.cooldownActive) { try enabled.openDrawer(payload: drawerPayload(id: "91000000-0000-4000-8000-000000000004")) }
        clock.addTimeInterval(PrinterDrivenDrawerAdapter.cooldown)
        XCTAssertNoThrow(try enabled.openDrawer(payload: drawerPayload(id: "91000000-0000-4000-8000-000000000005")))
        XCTAssertEqual(printer.drawerSubmissions, 2)
    }

    func testCapabilitiesAreDynamicAndDeviceSettingsRemainLocal() {
        let unavailable = makeController(printer: RecordingPrinter(available: false), environment: ["APOLLO_ENABLE_POS_HARDWARE": "1"])
        XCTAssertEqual(unavailable.capabilities()["printing"] as? Bool, false)
        XCTAssertEqual(unavailable.capabilities()["deviceSettings"] as? Bool, true)
        let disabled = makeController(printer: RecordingPrinter(), environment: [:])
        XCTAssertEqual(disabled.capabilities()["printing"] as? Bool, false)
        let enabled = makeController(printer: RecordingPrinter(), environment: ["APOLLO_ENABLE_POS_HARDWARE": "1"])
        XCTAssertEqual(enabled.capabilities()["printing"] as? Bool, true)
        XCTAssertEqual(enabled.capabilities()["printerStatus"] as? Bool, false)
    }

    func testAltosConflictDisablesPrintingAndRejectsBeforeSpooling() throws {
        let printer = RecordingPrinter()
        let controller = makeController(
            printer: printer,
            environment: ["APOLLO_ENABLE_POS_HARDWARE": "1"],
            conflictingApplicationRunning: { true }
        )

        XCTAssertEqual(controller.capabilities()["printing"] as? Bool, false)
        XCTAssertEqual(try controller.printerStatus(printerId: nil)["state"] as? String, "busy")
        assertBridgeError(.printerBusy) {
            try controller.printTest(options: ["copies": 1, "cutMode": "none"])
        }
        XCTAssertEqual(printer.printSubmissions, 0)
    }

    private func makeController(
        printer: PrinterAdapter,
        environment: [String: String],
        conflictingApplicationRunning: @escaping () -> Bool = { false },
        now: @escaping () -> Date = Date.init
    ) -> HardwareController {
        HardwareController(
            printer: printer,
            logoStore: TicketLogoStore(baseURL: temporaryURL),
            profileStore: DeviceProfileStore(baseURL: temporaryURL),
            environment: environment,
            // Isolated defaults: the reception iMac enables hardware in the app's real defaults domain.
            userDefaults: UserDefaults(suiteName: "HardwareBringUpTests-\(UUID().uuidString)")!,
            conflictingApplicationRunning: conflictingApplicationRunning,
            now: now
        )
    }

    private func drawerPayload(id: String) -> [String: Any] {
        ["actionId": id, "authorizationGrant": PrinterDrivenDrawerAdapter.diagnosticGrant, "reasonCode": "supervisor_override"]
    }

    private func syntheticDocument() -> [String: Any] {
        let money: [String: Any] = ["currency": "MXN", "amount": "1234.56"]
        return [
            "version": 1, "kind": "voucher", "documentId": "92000000-0000-4000-8000-000000000001",
            "reference": "TEST-0001", "issuedAt": "2026-07-10T00:00:00.000Z",
            "facility": ["name": "BELSTREL PACS"],
            "lines": [["description": "Línea sintética larga á é í ó ú ñ Ñ para validar wrapping", "quantity": "1", "unitAmount": money, "total": money]],
            "subtotal": money, "adjustments": [], "total": money,
            "payments": [["method": "cash", "label": "Pago", "amount": money]],
            "footer": ["lines": ["*** SIN VALIDEZ CLÍNICA ***"]]
        ]
    }

    private func writePNG(name: String, width: Int, height: Int, gray: UInt8) throws -> URL {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        let color = NSColor(calibratedWhite: CGFloat(gray) / 255, alpha: 1)
        for x in 0..<width { for y in 0..<height { bitmap.setColor(color, atX: x, y: y) } }
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let url = temporaryURL.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func assertBridgeError<T>(_ code: BridgeErrorCode, _ work: () throws -> T) {
        XCTAssertThrowsError(try work()) { error in XCTAssertEqual((error as? BridgeError)?.code, code) }
    }

    private func occurrences(of needle: [UInt8], in data: Data) -> Int {
        guard !needle.isEmpty, data.count >= needle.count else { return 0 }
        return (0...(data.count - needle.count)).filter { data[$0..<($0 + needle.count)].elementsEqual(needle) }.count
    }

    private func index(of needle: [UInt8], in data: Data) -> Int? {
        guard data.count >= needle.count else { return nil }
        return (0...(data.count - needle.count)).first { data[$0..<($0 + needle.count)].elementsEqual(needle) }
    }
}

private final class RecordingSpooler: RawPrintSpooling {
    let queueAvailable: Bool
    private(set) var submissions: [Data] = []
    init(queueAvailable: Bool) { self.queueAvailable = queueAvailable }
    func queueExists(_ queue: String) -> Bool { queueAvailable && queue == ECLinePrinterAdapter.queueName }
    func submit(data: Data, queue: String, jobName: String) throws -> Int { submissions.append(data); return submissions.count }
}

private final class RecordingPrinter: PrinterAdapter {
    let isAvailable: Bool
    private(set) var printSubmissions = 0
    private(set) var drawerSubmissions = 0
    init(available: Bool = true) { isAvailable = available }
    func information(isDefault: Bool) -> [String: Any] { ["id": ECLinePrinterAdapter.queueName, "name": "EC Line", "isDefault": isDefault, "supportedWidths": ["80mm"]] }
    func submit(document: [String: Any], preferences: LocalDevicePreferences, copies: Int, printJobID: String) throws -> Int { printSubmissions += 1; return printSubmissions }
    func submitDrawerPulse(actionID: String) throws -> Int { drawerSubmissions += 1; return drawerSubmissions }
}

final class HardwareOptInTests: XCTestCase {
    private func defaults(_ enabled: Bool?) -> UserDefaults {
        let suite = "hardware-opt-in-\(UUID().uuidString)"
        let store = UserDefaults(suiteName: suite)!
        if let enabled { store.set(enabled, forKey: "APOLLO_ENABLE_POS_HARDWARE") }
        return store
    }

    func testPrintingStaysDisabledWithoutOptIn() {
        let controller = HardwareController(environment: [:], userDefaults: defaults(nil), conflictingApplicationRunning: { false })
        XCTAssertThrowsError(try controller.printTest(options: [:]))
    }

    func testUserDefaultsOptInEnablesHardwareGate() {
        let controller = HardwareController(
            printer: CountingPrinterForOptIn(),
            environment: [:],
            userDefaults: defaults(true),
            conflictingApplicationRunning: { false }
        )
        XCTAssertEqual(try controller.printTest(options: [:])["status"] as? String, "accepted")
    }
}

private final class CountingPrinterForOptIn: PrinterAdapter {
    var isAvailable: Bool { true }
    func information(isDefault: Bool) -> [String: Any] { ["id": ECLinePrinterAdapter.queueName, "name": "EC Line", "isDefault": isDefault, "supportedWidths": ["80mm"]] }
    func submit(document: [String: Any], preferences: LocalDevicePreferences, copies: Int, printJobID: String) throws -> Int { 1 }
    func submitDrawerPulse(actionID: String) throws -> Int { 1 }
}

final class ReceiptRasterLayoutTests: XCTestCase {
    private func ink(_ bitmap: ReceiptBitmap, x: Int, y: Int) -> Bool {
        let byte = bitmap.packedMonochromeData[y * (bitmap.width / 8) + x / 8]
        return byte & UInt8(0x80 >> (x % 8)) != 0
    }

    func testReceiptPrintsFacilityDetailsAndBelstrelDefault() {
        let lines = ReceiptRasterizer().receiptLines([
            "facility": ["name": "Radio diagnostico", "legalName": "Razon Social SA", "taxId": "XAXX010101000", "address": "Calle 1", "phone": "638 000 0000"],
        ], columns: 48).map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(Array(lines.prefix(5)), ["Radio diagnostico", "Razon Social SA", "RFC XAXX010101000", "Calle 1", "Tel. 638 000 0000"])
        let fallback = ReceiptRasterizer().receiptLines([:], columns: 48).map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(fallback.first, "BELSTREL PACS")
        XCTAssertFalse(fallback.joined().uppercased().contains("APOLLO"))
    }

    func testFullWidthTextFitsInsidePrintableArea() throws {
        for width in [ReceiptPaperWidth.mm80, .mm58] {
            let available = CGFloat(width.printableDots - 24)
            let size = ReceiptRasterizer.fittedFontSize(columns: width.previewColumns, availableWidth: available, preferred: 21)
            let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
            let line = String(repeating: "0", count: width.previewColumns)
            XCTAssertLessThanOrEqual(NSString(string: line).size(withAttributes: [.font: font]).width, available)
            XCTAssertGreaterThanOrEqual(size, 15)
        }
    }

    func testRightAlignedAmountEndsInsideRightMargin() throws {
        let money: [String: Any] = ["currency": "MXN", "amount": "100.00"]
        let bitmap = try ReceiptRasterizer().rasterize(
            document: ["subtotal": money], width: .mm80, logoURL: nil, logoAlignment: .center
        )
        var rightInk = false
        var marginInk = false
        for y in 0..<bitmap.height {
            for x in 500..<564 where ink(bitmap, x: x, y: y) { rightInk = true }
            for x in 566..<576 where ink(bitmap, x: x, y: y) { marginInk = true }
        }
        XCTAssertTrue(rightInk, "Amount should reach the right side of the receipt.")
        XCTAssertFalse(marginInk, "Text must not run into the right margin.")
    }

    func testIssuedAtPrintsAsLocalTime() {
        let hermosillo = TimeZone(identifier: "America/Hermosillo")!
        XCTAssertEqual(ReceiptRasterizer.localDate("2026-12-18T21:07:51.298Z", timeZone: hermosillo), "18/12/2026 14:07")
        XCTAssertEqual(ReceiptRasterizer.localDate("2026-12-18T21:07:51Z", timeZone: hermosillo), "18/12/2026 14:07")
        XCTAssertEqual(ReceiptRasterizer.localDate("not a date"), "not a date")
    }

    func testLogoIsNotUpsideDown() throws {
        let side = 40
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite,
            bytesPerRow: side, bitsPerPixel: 8
        )!
        let pixels = rep.bitmapData!
        for y in 0..<side {
            for x in 0..<side { pixels[y * side + x] = y < side / 2 ? 0 : 255 }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("logo-\(UUID().uuidString).png")
        try rep.representation(using: .png, properties: [:])!.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let bitmap = try ReceiptRasterizer().rasterize(document: [:], width: .mm80, logoURL: url, logoAlignment: .center)
        // Logo is drawn at y = 12..52, centered at x = 288. Top half of the source is black.
        XCTAssertTrue(ink(bitmap, x: 288, y: 16), "Top of logo must print at the top.")
        XCTAssertFalse(ink(bitmap, x: 288, y: 48), "Bottom of logo must print at the bottom.")
    }
}

/// Physical bring-up on the reception iMac. Skipped unless run with
/// `TEST_RUNNER_APOLLO_PHYSICAL_POS=print` or `=drawer` so CI and normal runs never touch hardware.
final class PhysicalPOSBringUpTests: XCTestCase {
    private func controller() throws -> HardwareController {
        HardwareController(
            environment: ["APOLLO_ENABLE_POS_HARDWARE": "1", "APOLLO_ENABLE_DRAWER_DIAGNOSTICS": "1"],
            conflictingApplicationRunning: { false }
        )
    }

    func testPhysicalPrintTestReceipt() throws {
        guard ProcessInfo.processInfo.environment["APOLLO_PHYSICAL_POS"] == "print" else {
            throw XCTSkip("Physical POS print test not requested.")
        }
        if let logoPath = ProcessInfo.processInfo.environment["APOLLO_IMPORT_LOGO"] {
            let imported = try TicketLogoStore.shared.importLogo(from: URL(fileURLWithPath: logoPath))
            print("PHYSICAL_LOGO_IMPORTED \(imported.logicalName) \(imported.width)x\(imported.height)")
        }
        let result = try controller().printTest(options: ["copies": 1])
        print("PHYSICAL_PRINT_RESULT \(result)")
        XCTAssertEqual(result["status"] as? String, "accepted")
    }

    func testPhysicalDrawerPulse() throws {
        guard ProcessInfo.processInfo.environment["APOLLO_PHYSICAL_POS"] == "drawer" else {
            throw XCTSkip("Physical POS drawer test not requested.")
        }
        let result = try controller().openDrawer(payload: [
            "actionId": UUID().uuidString,
            "authorizationGrant": PrinterDrivenDrawerAdapter.diagnosticGrant,
            "reasonCode": "supervisor_override"
        ])
        print("PHYSICAL_DRAWER_RESULT \(result)")
        XCTAssertEqual(result["status"] as? String, "pulse_sent")
    }
}

final class AutoScalingWebViewTests: XCTestCase {
    func testZoomGrowsWithWideWindowsAndIsCapped() {
        XCTAssertEqual(AutoScalingWebView.zoom(forWidth: 1200), 1)
        XCTAssertEqual(AutoScalingWebView.zoom(forWidth: 1600), 1)
        XCTAssertEqual(AutoScalingWebView.zoom(forWidth: 2560), 1.6)
        XCTAssertEqual(AutoScalingWebView.zoom(forWidth: 2000), 1.25)
        XCTAssertEqual(AutoScalingWebView.zoom(forWidth: 5120), 1.6)
    }
}
