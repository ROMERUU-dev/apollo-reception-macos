import AppKit
import Foundation

final class ECLinePrinterAdapter: PrinterAdapter {
    static let queueName = "Apollo_EC_PM_80320"
    static let modelName = "EC Line EC-PM-80320"
    private let spooler: RawPrintSpooling
    private let logoStore: TicketLogoStore
    private let rasterizer: ReceiptRasterizer

    init(
        spooler: RawPrintSpooling = CUPSRawSpooler(),
        logoStore: TicketLogoStore = .shared,
        rasterizer: ReceiptRasterizer = ReceiptRasterizer()
    ) {
        self.spooler = spooler
        self.logoStore = logoStore
        self.rasterizer = rasterizer
    }

    var isAvailable: Bool { spooler.queueExists(Self.queueName) }

    func information(isDefault: Bool) -> [String: Any] {
        [
            "id": Self.queueName,
            "name": Self.modelName,
            "isDefault": isDefault,
            "supportedWidths": ["58mm", "80mm"],
            "connectionType": "usb",
            "dpi": 203,
            "cutModes": ["none", "full", "partial"]
        ]
    }

    func submit(
        document: [String: Any],
        preferences: LocalDevicePreferences,
        copies: Int,
        printJobID: String
    ) throws -> Int {
        guard isAvailable else {
            throw BridgeError(code: .printerUnavailable, message: "La cola CUPS de la EC Line de Belstrel PACS no está disponible.")
        }
        let logo = preferences.logoEnabled && (document["facility"] as? [String: Any])?["logoReference"] as? String == TicketLogoStore.assetID
            ? logoStore.assetURL
            : nil
        let bitmap = try rasterizer.rasterize(
            document: document,
            width: preferences.width,
            logoURL: logo,
            logoAlignment: preferences.logoAlignment
        )
        var job = Data()
        for _ in 0..<copies {
            job.append(ESCPOSJobBuilder.receipt(bitmap: bitmap, cutMode: preferences.cutMode))
        }
        return try spooler.submit(
            data: job,
            queue: Self.queueName,
            jobName: "Belstrel PACS recibo \(printJobID.prefix(8))"
        )
    }

    func submitDrawerPulse(actionID: String) throws -> Int {
        guard isAvailable else {
            throw BridgeError(code: .printerUnavailable, message: "La cola CUPS de la EC Line de Belstrel PACS no está disponible.")
        }
        return try spooler.submit(
            data: ESCPOSJobBuilder.drawerPulse(),
            queue: Self.queueName,
            jobName: "Belstrel PACS cajón \(actionID.prefix(8))"
        )
    }
}

struct ReceiptBitmap: Equatable {
    let width: Int
    let height: Int
    let packedMonochromeData: Data

    func previewImage() -> NSImage? {
        let bytesPerRow = width / 8
        guard width > 0,
              height > 0,
              width.isMultiple(of: 8),
              packedMonochromeData.count == bytesPerRow * height else { return nil }

        var grayscale = Data(repeating: 255, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let byte = packedMonochromeData[y * bytesPerRow + x / 8]
                if byte & UInt8(0x80 >> (x % 8)) != 0 {
                    grayscale[y * width + x] = 0
                }
            }
        }
        guard let provider = CGDataProvider(data: grayscale as CFData),
              let image = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
              ) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: width, height: height))
    }

}

struct ReceiptRasterizer {
    func rasterize(
        document: [String: Any],
        width: ReceiptPaperWidth,
        logoURL: URL?,
        logoAlignment: LogoAlignment
    ) throws -> ReceiptBitmap {
        let lines = receiptLines(document, columns: width.previewColumns)
        let pixelsWide = width.printableDots
        let horizontalMargin = 12
        let lineHeight: CGFloat = width == .mm80 ? 30 : 26
        let fontSize = Self.fittedFontSize(
            columns: width.previewColumns,
            availableWidth: CGFloat(pixelsWide - horizontalMargin * 2),
            preferred: width == .mm80 ? 21 : 18
        )
        var logo: NSImage?
        var logoRect = NSRect.zero
        if let logoURL, let loaded = NSImage(contentsOf: logoURL), loaded.size.width > 0, loaded.size.height > 0 {
            logo = loaded
            let maximumWidth = CGFloat(pixelsWide - horizontalMargin * 2)
            let size = Self.scaledLogoSize(original: loaded.size, maximumWidth: maximumWidth, maximumHeight: 180)
            let originX: CGFloat
            switch logoAlignment {
            case .left: originX = CGFloat(horizontalMargin)
            case .center: originX = (CGFloat(pixelsWide) - size.width) / 2
            case .right: originX = CGFloat(pixelsWide - horizontalMargin) - size.width
            }
            logoRect = NSRect(x: originX, y: 12, width: size.width, height: size.height)
        }
        let textStart = (logo == nil ? 12 : logoRect.maxY + 16)
        let pixelsHigh = Int(ceil(textStart + CGFloat(lines.count) * lineHeight + 16))
        guard pixelsHigh > 0, pixelsHigh <= 16_000 else {
            throw BridgeError(code: .printFailed, message: "Receipt raster height is unsupported.")
        }

        var grayscale = [UInt8](repeating: 255, count: pixelsWide * pixelsHigh)
        grayscale.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: pixelsWide,
                height: pixelsHigh,
                bitsPerComponent: 8,
                bytesPerRow: pixelsWide,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: pixelsWide, height: pixelsHigh))
            let graphics = Self.topLeftGraphicsContext(context, height: pixelsHigh)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            graphics.imageInterpolation = .high
            logo?.draw(in: logoRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: NSColor.black
            ]
            for (index, line) in lines.enumerated() {
                NSString(string: line).draw(
                    at: NSPoint(x: CGFloat(horizontalMargin), y: textStart + CGFloat(index) * lineHeight),
                    withAttributes: attributes
                )
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        let bayer = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        var packed = Data(capacity: (pixelsWide / 8) * pixelsHigh)
        for y in 0..<pixelsHigh {
            for byteX in 0..<(pixelsWide / 8) {
                var byte: UInt8 = 0
                for bit in 0..<8 {
                    let x = byteX * 8 + bit
                    let luminance = Int(grayscale[y * pixelsWide + x])
                    let threshold = 96 + bayer[(y % 4) * 4 + (x % 4)] * 8
                    if luminance < threshold { byte |= UInt8(0x80 >> bit) }
                }
                packed.append(byte)
            }
        }
        return ReceiptBitmap(width: pixelsWide, height: pixelsHigh, packedMonochromeData: packed)
    }

    static func topLeftGraphicsContext(_ context: CGContext, height: Int) -> NSGraphicsContext {
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        return NSGraphicsContext(cgContext: context, flipped: true)
    }

    /// Largest monospaced font size, up to `preferred`, whose `columns` glyphs fit in `availableWidth`.
    static func fittedFontSize(columns: Int, availableWidth: CGFloat, preferred: CGFloat) -> CGFloat {
        let reference: CGFloat = 100
        let font = NSFont.monospacedSystemFont(ofSize: reference, weight: .regular)
        let advance = NSString(string: "0").size(withAttributes: [.font: font]).width / reference
        guard advance > 0, columns > 0 else { return preferred }
        return min(preferred, floor(availableWidth / (CGFloat(columns) * advance) * 10) / 10)
    }

    static func scaledLogoSize(original: NSSize, maximumWidth: CGFloat, maximumHeight: CGFloat) -> NSSize {
        guard original.width > 0, original.height > 0 else { return .zero }
        let scale = min(1, maximumWidth / original.width, maximumHeight / original.height)
        return NSSize(width: original.width * scale, height: original.height * scale)
    }

    func receiptLines(_ document: [String: Any], columns: Int) -> [String] {
        var output: [String] = []
        let facility = document["facility"] as? [String: Any]
        appendCentered(facility?["name"] as? String ?? "BELSTREL PACS", to: &output, columns: columns)
        if let legalName = facility?["legalName"] as? String, !legalName.isEmpty { appendCentered(legalName, to: &output, columns: columns) }
        if let taxID = facility?["taxId"] as? String, !taxID.isEmpty { appendCentered("RFC \(taxID)", to: &output, columns: columns) }
        if let address = facility?["address"] as? String, !address.isEmpty { appendCentered(address, to: &output, columns: columns) }
        if let phone = facility?["phone"] as? String, !phone.isEmpty { appendCentered("Tel. \(phone)", to: &output, columns: columns) }
        if let header = document["header"] as? [String: Any], let values = header["lines"] as? [String] {
            values.forEach { appendCentered($0, to: &output, columns: columns) }
        }
        output.append(String(repeating: "-", count: columns))
        output.append((document["kind"] as? String ?? "voucher").replacingOccurrences(of: "_", with: " ").uppercased())
        if let reference = document["reference"] as? String { output.append(contentsOf: wrap("Documento: \(reference)", columns: columns)) }
        if let issuedAt = document["issuedAt"] as? String { output.append(contentsOf: wrap("Fecha: \(Self.localDate(issuedAt))", columns: columns)) }
        if let lines = document["lines"] as? [[String: Any]] {
            for line in lines {
                let quantity = line["quantity"] as? String ?? "1"
                let description = line["description"] as? String ?? "Concepto"
                output.append(contentsOf: wrap("\(quantity) x \(description)", columns: columns))
                if let total = line["total"] as? [String: Any] { output.append(rightAligned(money(total), columns: columns)) }
            }
        }
        output.append(String(repeating: "-", count: columns))
        if let subtotal = document["subtotal"] as? [String: Any] { output.append(columnsLine("Subtotal", money(subtotal), columns: columns)) }
        if let total = document["total"] as? [String: Any] { output.append(columnsLine("TOTAL", money(total), columns: columns)) }
        if let payments = document["payments"] as? [[String: Any]] {
            for payment in payments {
                let label = payment["label"] as? String ?? "Pago"
                if let amount = payment["amount"] as? [String: Any] { output.append(columnsLine(label, money(amount), columns: columns)) }
            }
        }
        if let change = document["change"] as? [String: Any] { output.append(columnsLine("Cambio", money(change), columns: columns)) }
        output.append(String(repeating: "-", count: columns))
        if let footer = document["footer"] as? [String: Any], let values = footer["lines"] as? [String] {
            values.forEach { appendCentered($0, to: &output, columns: columns) }
        }
        return output
    }

    /// Prints ISO-8601 timestamps as local "dd/MM/yyyy HH:mm"; leaves anything else untouched.
    static func localDate(_ value: String, timeZone: TimeZone = .current) -> String {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = parser.date(from: value) ?? ISO8601DateFormatter().date(from: value)
        guard let date else { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "es_MX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"
        return formatter.string(from: date)
    }

    private func money(_ value: [String: Any]) -> String {
        let amount = Decimal(string: value["amount"] as? String ?? "0.00") ?? 0
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = value["currency"] as? String ?? "MXN"
        formatter.locale = Locale(identifier: "es_MX")
        return "\(formatter.string(from: amount as NSDecimalNumber) ?? "$0.00") \(formatter.currencyCode ?? "MXN")"
    }

    private func appendCentered(_ value: String, to output: inout [String], columns: Int) {
        wrap(value, columns: columns).forEach { line in
            output.append(String(repeating: " ", count: max(0, (columns - line.count) / 2)) + line)
        }
    }

    private func wrap(_ value: String, columns: Int) -> [String] {
        let words = value.split(whereSeparator: \.isWhitespace).map(String.init)
        var lines: [String] = []
        var current = ""
        for word in words {
            var remainder = word
            while remainder.count > columns {
                if !current.isEmpty { lines.append(current); current = "" }
                lines.append(String(remainder.prefix(columns)))
                remainder = String(remainder.dropFirst(columns))
            }
            if current.isEmpty { current = remainder }
            else if current.count + 1 + remainder.count <= columns { current += " " + remainder }
            else { lines.append(current); current = remainder }
        }
        if !current.isEmpty { lines.append(current) }
        return lines.isEmpty ? [""] : lines
    }

    private func columnsLine(_ left: String, _ right: String, columns: Int) -> String {
        let clippedRight = String(right.suffix(min(right.count, columns / 2)))
        let available = max(1, columns - clippedRight.count - 1)
        let clippedLeft = String(left.prefix(available))
        return clippedLeft + String(repeating: " ", count: max(1, columns - clippedLeft.count - clippedRight.count)) + clippedRight
    }

    private func rightAligned(_ value: String, columns: Int) -> String {
        let clipped = String(value.suffix(min(value.count, columns)))
        return String(repeating: " ", count: max(0, columns - clipped.count)) + clipped
    }
}

enum ESCPOSJobBuilder {
    static let finalFeedLines: UInt8 = 10

    static func receipt(bitmap: ReceiptBitmap, cutMode: ReceiptCutMode) -> Data {
        var data = Data([0x1b, 0x40, 0x1b, 0x61, 0x01])
        let bytesWide = bitmap.width / 8
        data.append(contentsOf: [
            0x1d, 0x76, 0x30, 0x00,
            UInt8(bytesWide & 0xff), UInt8((bytesWide >> 8) & 0xff),
            UInt8(bitmap.height & 0xff), UInt8((bitmap.height >> 8) & 0xff)
        ])
        data.append(bitmap.packedMonochromeData)
        data.append(contentsOf: [0x1b, 0x64, finalFeedLines])
        switch cutMode {
        case .none: break
        case .full: data.append(contentsOf: [0x1d, 0x56, 0x00])
        case .partial: data.append(contentsOf: [0x1d, 0x56, 0x01])
        }
        return data
    }

    static func drawerPulse() -> Data {
        // EC-PM-80320 manual: ESC p m t1 t2; t1/t2 are 2 ms units.
        // 100 ms on / 200 ms low is a conservative diagnostic pulse for drawer pin 2.
        Data([0x1b, 0x40, 0x1b, 0x70, 0x00, 0x32, 0x64])
    }
}
