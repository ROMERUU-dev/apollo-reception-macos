import Foundation

final class PrinterDrivenDrawerAdapter {
    static let cooldown: TimeInterval = 2
    static let diagnosticGrant = "apollo-debug-local-opt-in"
    /// Reasons the reception flow may open the drawer without a supervisor: opening and closing a
    /// cash session. The grant names the session (`cash-session:<uuid>`) and each session opens the
    /// drawer at most once per reason while the app runs.
    static let cashSessionReasons: Set<String> = ["cash_opening", "cash_closing"]
    static let cashSessionGrantPrefix = "cash-session:"

    private let printer: PrinterAdapter
    private let now: () -> Date
    private let enabled: Bool
    private let diagnosticAllowed: Bool
    private var lastPulseAt: Date?
    private var results: [String: [String: Any]] = [:]
    private let lock = NSLock()

    init(printer: PrinterAdapter, enabled: Bool, diagnosticAllowed: Bool = false, now: @escaping () -> Date = Date.init) {
        self.printer = printer
        self.enabled = enabled
        self.diagnosticAllowed = diagnosticAllowed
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
              let grant = payload["authorizationGrant"] as? String,
              let reasonCode = payload["reasonCode"] as? String,
              let resultKey = Self.authorizedKey(actionID: actionID, grant: grant, reasonCode: reasonCode, diagnosticAllowed: diagnosticAllowed) else {
            throw BridgeError(code: .drawerUnauthorized, message: "Drawer opening is not authorized for this action.")
        }

        lock.lock()
        defer { lock.unlock() }
        if let prior = results[resultKey] { return prior.merging(["actionId": actionID]) { _, new in new } }
        let current = now()
        if let lastPulseAt, current.timeIntervalSince(lastPulseAt) < Self.cooldown {
            throw BridgeError(code: .cooldownActive, message: "Drawer diagnostic cooldown is active.")
        }
        _ = try printer.submitDrawerPulse(actionID: actionID)
        lastPulseAt = current
        let result: [String: Any] = [
            "actionId": actionID,
            "status": "pulse_sent",
            "reasonCode": reasonCode,
            "performedAt": HardwareController.timestamp(current)
        ]
        results[resultKey] = result
        return result
    }

    /// Idempotency key for an authorized request, or nil when the request is not authorized.
    static func authorizedKey(actionID: String, grant: String, reasonCode: String, diagnosticAllowed: Bool) -> String? {
        if grant.hasPrefix(cashSessionGrantPrefix),
           let sessionID = UUID(uuidString: String(grant.dropFirst(cashSessionGrantPrefix.count))) {
            if cashSessionReasons.contains(reasonCode) {
                return "\(reasonCode):\(sessionID.uuidString.lowercased())"
            }
            // Manual "Abrir cajón" from the cash screen of an open session: each press opens once,
            // still limited by the cooldown.
            if reasonCode == "supervisor_override" {
                return "manual:\(actionID.lowercased())"
            }
        }
        if diagnosticAllowed, grant == diagnosticGrant, reasonCode == "supervisor_override" {
            return "diagnostic:\(actionID)"
        }
        return nil
    }
}
