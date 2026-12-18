import Foundation

enum ReceiptPaperWidth: String, Codable, CaseIterable {
    case mm58 = "58mm"
    case mm80 = "80mm"

    var printableDots: Int { self == .mm80 ? 576 : 384 }
    var previewColumns: Int { self == .mm80 ? 48 : 32 }
}

enum ReceiptCutMode: String, Codable, CaseIterable {
    case none
    case full
    case partial
}

enum LogoAlignment: String, Codable, CaseIterable {
    case left
    case center
    case right
}

struct TicketLogoMetadata: Codable, Equatable {
    let assetId: String
    let logicalName: String
    let width: Int
    let height: Int
    let fileSize: Int
    let sha256: String
    let updatedAt: String

    var dictionary: [String: Any] {
        [
            "assetId": assetId,
            "logicalName": logicalName,
            "width": width,
            "height": height,
            "fileSize": fileSize,
            "sha256": sha256,
            "updatedAt": updatedAt,
            "status": "ready",
            "previewURL": "apollo-reception-asset://ticket-logo?rev=\(sha256)"
        ]
    }
}

struct LocalDevicePreferences: Codable, Equatable {
    var printerId = ECLinePrinterAdapter.queueName
    var width = ReceiptPaperWidth.mm80
    var cutMode = ReceiptCutMode.partial
    var logoEnabled = true
    var logoAlignment = LogoAlignment.center
}

protocol HardwareControlling {
    func capabilities() -> [String: Any]
    func listPrinters() throws -> [[String: Any]]
    func printerStatus(printerId: String?) throws -> [String: Any]
    func printTest(options: [String: Any]) throws -> [String: Any]
    func printJob(payload: [String: Any]) throws -> [String: Any]
    func drawerStatus() throws -> [String: Any]
    func openDrawer(payload: [String: Any]) throws -> [String: Any]
    func deviceProfile() throws -> [String: Any]
    func updateDeviceProfile(payload: [String: Any]) throws -> [String: Any]
    func selectTicketLogo() throws -> [String: Any]
    func removeTicketLogo() throws -> [String: Any]
}

final class DeviceProfileStore {
    private let fileManager: FileManager
    private let profileURL: URL

    init(baseURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        let root = baseURL ?? fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ApolloReception", isDirectory: true)
        profileURL = root.appendingPathComponent("device-profile.json", isDirectory: false)
    }

    func load() -> LocalDevicePreferences {
        guard let data = try? Data(contentsOf: profileURL),
              let value = try? JSONDecoder().decode(LocalDevicePreferences.self, from: data) else {
            return LocalDevicePreferences()
        }
        return value
    }

    func save(_ value: LocalDevicePreferences) throws {
        let directory = profileURL.deletingLastPathComponent()
        try ensurePrivateDirectory(directory)
        if try isSymbolicLink(profileURL) {
            throw BridgeError(code: .deviceSettingsUnavailable, message: "Device profile path is not a regular file.")
        }
        let data = try JSONEncoder().encode(value)
        try data.write(to: profileURL, options: [.atomic])
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: profileURL.path)
    }

    private func ensurePrivateDirectory(_ url: URL) throws {
        var isDirectory: ObjCBool = false
        if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue, try !isSymbolicLink(url) else {
                throw BridgeError(code: .deviceSettingsUnavailable, message: "Application Support path is unsafe.")
            }
        } else {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
    }

    private func isSymbolicLink(_ url: URL) throws -> Bool {
        guard fileManager.fileExists(atPath: url.path) else { return false }
        return try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
    }
}
