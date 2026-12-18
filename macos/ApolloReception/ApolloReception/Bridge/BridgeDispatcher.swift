import Foundation

struct BridgeDispatcher {
    private let now: () -> Date
    private let hardware: HardwareControlling

    init(now: @escaping () -> Date = Date.init, hardware: HardwareControlling = HardwareController.shared) {
        self.now = now
        self.hardware = hardware
    }

    func dispatch(_ request: BridgeRequest) throws -> Any {
        switch request.command {
        case .getVersion:
            return [
                "bridgeVersion": BridgeProtocolV1.version,
                "protocol": BridgeProtocolV1.name
            ]
        case .getCapabilities:
            return [
                "bridgeVersion": BridgeProtocolV1.version,
                "platform": "macos",
                "capabilities": hardware.capabilities()
            ]
        case .ping:
            return [
                "pong": request.payload["nonce"] as? String ?? "",
                "timestamp": timestamp(now())
            ]
        case .printerList:
            return try hardware.listPrinters()
        case .printerStatus:
            return try hardware.printerStatus(printerId: request.payload["printerId"] as? String)
        case .printerPrintTest:
            return try hardware.printTest(options: request.payload)
        case .printerPrintJob:
            return try hardware.printJob(payload: request.payload)
        case .drawerStatus:
            return try hardware.drawerStatus()
        case .drawerOpen:
            return try hardware.openDrawer(payload: request.payload)
        case .deviceGetProfile:
            return try hardware.deviceProfile()
        case .deviceUpdateProfile:
            return try hardware.updateDeviceProfile(payload: request.payload)
        case .deviceSelectTicketLogo:
            return try hardware.selectTicketLogo()
        case .deviceRemoveTicketLogo:
            return try hardware.removeTicketLogo()
        }
    }

    private func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
