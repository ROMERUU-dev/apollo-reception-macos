import AppKit
import Darwin
import Foundation

protocol PrinterAdapter {
    var isAvailable: Bool { get }
    func information(isDefault: Bool) -> [String: Any]
    func submit(document: [String: Any], preferences: LocalDevicePreferences, copies: Int, printJobID: String) throws -> Int
    func submitDrawerPulse(actionID: String) throws -> Int
}

protocol RawPrintSpooling {
    func queueExists(_ queue: String) -> Bool
    func submit(data: Data, queue: String, jobName: String) throws -> Int
}

final class CUPSRawSpooler: RawPrintSpooling {
    private typealias CupsPrintFile = @convention(c) (
        UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32, UnsafeMutableRawPointer?
    ) -> Int32
    private typealias CupsLastErrorString = @convention(c) () -> UnsafePointer<CChar>?
    private typealias CupsAddOption = @convention(c) (
        UnsafePointer<CChar>, UnsafePointer<CChar>, Int32, UnsafeMutablePointer<UnsafeMutableRawPointer?>
    ) -> Int32
    private typealias CupsFreeOptions = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Void

    private typealias CupsGetNamedDest = @convention(c) (
        UnsafeMutableRawPointer?, UnsafePointer<CChar>, UnsafePointer<CChar>?
    ) -> UnsafeMutableRawPointer?
    private typealias CupsFreeDests = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Void

    /// Looks the queue up by its CUPS name. `NSPrinter.printerNames` returns the
    /// human-readable description (e.g. "Apollo EC Line EC-PM-80320 (raw)"),
    /// not the queue name, so it cannot be used for this check.
    func queueExists(_ queue: String) -> Bool {
        guard let handle = dlopen("/usr/lib/libcups.2.dylib", RTLD_NOW | RTLD_LOCAL) else { return false }
        defer { dlclose(handle) }
        guard let getSymbol = dlsym(handle, "cupsGetNamedDest"),
              let freeSymbol = dlsym(handle, "cupsFreeDests") else { return false }
        let getNamedDest = unsafeBitCast(getSymbol, to: CupsGetNamedDest.self)
        let freeDests = unsafeBitCast(freeSymbol, to: CupsFreeDests.self)
        guard let dest = queue.withCString({ getNamedDest(nil, $0, nil) }) else { return false }
        freeDests(1, dest)
        return true
    }

    func submit(data: Data, queue: String, jobName: String) throws -> Int {
        guard queueExists(queue) else {
            throw BridgeError(code: .printerUnavailable, message: "La cola de impresora configurada en Belstrel PACS no está disponible.")
        }
        guard let handle = dlopen("/usr/lib/libcups.2.dylib", RTLD_NOW | RTLD_LOCAL),
              let printSymbol = dlsym(handle, "cupsPrintFile"),
              let addOptionSymbol = dlsym(handle, "cupsAddOption"),
              let freeOptionsSymbol = dlsym(handle, "cupsFreeOptions") else {
            throw BridgeError(code: .printFailed, message: "CUPS printing API is unavailable.")
        }
        defer { dlclose(handle) }
        let printFile = unsafeBitCast(printSymbol, to: CupsPrintFile.self)
        let addOption = unsafeBitCast(addOptionSymbol, to: CupsAddOption.self)
        let freeOptions = unsafeBitCast(freeOptionsSymbol, to: CupsFreeOptions.self)
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("apollo-\(UUID().uuidString).bin", isDirectory: false)
        do {
            try data.write(to: temporary, options: [.withoutOverwriting])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        } catch {
            throw BridgeError(code: .printFailed, message: "Unable to stage the local print job.")
        }
        defer { try? FileManager.default.removeItem(at: temporary) }

        var options: UnsafeMutableRawPointer? = nil
        var optionCount: Int32 = 0
        optionCount = "raw".withCString { name in
            "true".withCString { value in addOption(name, value, optionCount, &options) }
        }
        optionCount = "document-format".withCString { name in
            "application/vnd.cups-raw".withCString { value in addOption(name, value, optionCount, &options) }
        }
        defer { freeOptions(optionCount, options) }
        let jobID = queue.withCString { queuePointer in
            temporary.path.withCString { pathPointer in
                jobName.withCString { titlePointer in
                    printFile(queuePointer, pathPointer, titlePointer, optionCount, options)
                }
            }
        }
        guard jobID > 0 else {
            var detail = "CUPS rejected the print job."
            if let errorSymbol = dlsym(handle, "cupsLastErrorString") {
                let lastError = unsafeBitCast(errorSymbol, to: CupsLastErrorString.self)
                if let pointer = lastError() { detail = String(cString: pointer) }
            }
            throw BridgeError(code: .printFailed, message: String(detail.prefix(200)))
        }
        return Int(jobID)
    }
}
