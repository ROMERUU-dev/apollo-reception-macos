import Foundation

final class PrinterDrivenDrawerAdapter {
    static let cooldown: TimeInterval = 2
    static let diagnosticGrant = "apollo-debug-local-opt-in"

    private let printer: PrinterAdapter
    private let now: () -> Date
    private let enabled: Bool
    private var lastPulseAt: Date?
    private var results: [String: [String: Any]] = [:]
    private let lock = NSLock()

    init(printer: PrinterAdapter, enabled: Bool, now: @escaping () -> Date = Date.init) {
        self.printer = printer
        self.enabled = enabled
        self.now = now
    }

    var isAvailable: Bool { enabled && printer.isAvailable }

    func status() -> [String: Any] {
        guard isAvailable else {
            return ["state": "unavailable", "message": "Cash drawer production control is disabled."]
        }
        return ["state": "unknown", "message": "Printer-driven drawer has no verified open/closed sensor path."]
    }

    func open(payload: [String: Any]) throws -> [String: Any] {
        guard isAvailable else {
            throw BridgeError(code: .drawerUnavailable, message: "Diagnostic cash drawer adapter is unavailable.")
        }
        guard let actionID = payload["actionId"] as? String,
              payload["authorizationGrant"] as? String == Self.diagnosticGrant,
              payload["reasonCode"] as? String == "supervisor_override" else {
            throw BridgeError(code: .drawerUnauthorized, message: "Production drawer authorization is not implemented.")
        }

        lock.lock()
        defer { lock.unlock() }
        if let prior = results[actionID] { return prior }
        let current = now()
        if let lastPulseAt, current.timeIntervalSince(lastPulseAt) < Self.cooldown {
            throw BridgeError(code: .cooldownActive, message: "Drawer diagnostic cooldown is active.")
        }
        _ = try printer.submitDrawerPulse(actionID: actionID)
        lastPulseAt = current
        let result: [String: Any] = [
            "actionId": actionID,
            "status": "pulse_sent",
            "reasonCode": "supervisor_override",
            "performedAt": HardwareController.timestamp(current)
        ]
        results[actionID] = result
        return result
    }
}
