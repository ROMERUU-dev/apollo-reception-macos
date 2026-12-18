import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
@preconcurrency import WebKit

final class TicketLogoStore {
    static let shared = TicketLogoStore()
    static let assetID = "ticket-logo"
    static let maximumFileBytes = 5 * 1024 * 1024
    static let maximumDimension = 4096
    private static let pngSignature = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])

    private let fileManager: FileManager
    private let directoryURL: URL
    let assetURL: URL
    private let metadataURL: URL

    init(baseURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let root = baseURL ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ApolloReception", isDirectory: true)
        directoryURL = root.appendingPathComponent("branding", isDirectory: true)
        assetURL = directoryURL.appendingPathComponent("ticket-logo.png", isDirectory: false)
        metadataURL = directoryURL.appendingPathComponent("ticket-logo.json", isDirectory: false)
    }

    func selectLogo() throws -> TicketLogoMetadata {
        let panel = NSOpenPanel()
        panel.title = "Seleccionar logo PNG para ticket"
        panel.prompt = "Seleccionar PNG"
        panel.allowedContentTypes = [.png]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else {
            throw BridgeError(code: .invalidRequest, message: "Logo selection was cancelled.")
        }
        return try importLogo(from: url)
    }

    func importLogo(from sourceURL: URL) throws -> TicketLogoMetadata {
        let values = try sourceURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentTypeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw BridgeError(code: .assetInvalid, message: "Selected logo must be a regular PNG file.")
        }
        guard values.contentType?.conforms(to: .png) == true else {
            throw BridgeError(code: .assetInvalid, message: "Selected file is not identified as PNG.")
        }
        let data = try Data(contentsOf: sourceURL, options: [.mappedIfSafe])
        guard !data.isEmpty, data.count <= Self.maximumFileBytes else {
            throw BridgeError(code: .assetTooLarge, message: "PNG logo exceeds the 5 MiB local limit.")
        }
        guard data.prefix(Self.pngSignature.count) == Self.pngSignature else {
            throw BridgeError(code: .assetInvalid, message: "Selected file does not have a valid PNG signature.")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0,
              width <= Self.maximumDimension, height <= Self.maximumDimension,
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil else {
            throw BridgeError(code: .assetInvalid, message: "PNG logo is corrupt or has unsupported dimensions.")
        }

        try ensurePrivateDirectory()
        if try isSymbolicLink(assetURL) || (try isSymbolicLink(metadataURL)) {
            throw BridgeError(code: .assetInvalid, message: "Ticket logo storage path is unsafe.")
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let logicalName = String(sourceURL.lastPathComponent.prefix(120))
        let metadata = TicketLogoMetadata(
            assetId: Self.assetID,
            logicalName: logicalName.isEmpty ? "ticket-logo.png" : logicalName,
            width: width,
            height: height,
            fileSize: data.count,
            sha256: digest,
            updatedAt: Self.timestamp(Date())
        )
        try atomicReplace(data, at: assetURL)
        try atomicReplace(try JSONEncoder().encode(metadata), at: metadataURL)
        return metadata
    }

    func metadata() -> TicketLogoMetadata? {
        guard let data = try? Data(contentsOf: metadataURL),
              let value = try? JSONDecoder().decode(TicketLogoMetadata.self, from: data),
              fileManager.fileExists(atPath: assetURL.path),
              (try? isSymbolicLink(assetURL)) == false else { return nil }
        return value
    }

    func removeLogo() throws -> Bool {
        try ensurePrivateDirectory()
        guard try !isSymbolicLink(assetURL), try !isSymbolicLink(metadataURL) else {
            throw BridgeError(code: .assetInvalid, message: "Ticket logo storage path is unsafe.")
        }
        let existed = fileManager.fileExists(atPath: assetURL.path) || fileManager.fileExists(atPath: metadataURL.path)
        if fileManager.fileExists(atPath: assetURL.path) { try fileManager.removeItem(at: assetURL) }
        if fileManager.fileExists(atPath: metadataURL.path) { try fileManager.removeItem(at: metadataURL) }
        return existed
    }

    private func ensurePrivateDirectory() throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: directoryURL.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue, try !isSymbolicLink(directoryURL) else {
                throw BridgeError(code: .assetInvalid, message: "Ticket branding directory is unsafe.")
            }
        } else {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func isSymbolicLink(_ url: URL) throws -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return false }
        return try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
    }

    private func atomicReplace(_ data: Data, at destination: URL) throws {
        let temporary = directoryURL.appendingPathComponent(".\(UUID().uuidString).tmp", isDirectory: false)
        try data.write(to: temporary, options: [.withoutOverwriting])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        do {
            if fileManager.fileExists(atPath: destination.path) {
                _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try fileManager.moveItem(at: temporary, to: destination)
            }
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

final class TicketLogoURLSchemeHandler: NSObject, WKURLSchemeHandler {
    private let store: TicketLogoStore

    init(store: TicketLogoStore = .shared) { self.store = store }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme == "apollo-reception-asset",
              url.host == TicketLogoStore.assetID,
              url.path.isEmpty,
              urlSchemeTask.request.httpMethod == "GET",
              store.metadata() != nil,
              let data = try? Data(contentsOf: store.assetURL) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let response = URLResponse(url: url, mimeType: "image/png", expectedContentLength: data.count, textEncodingName: nil)
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
