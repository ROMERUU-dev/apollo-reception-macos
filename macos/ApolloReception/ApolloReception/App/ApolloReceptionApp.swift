import AppKit
import SwiftUI

@main
struct ApolloReceptionApp: App {
    @StateObject private var appState = AppState()

    init() {
        // Corrector del reporte del médico: WKWebView solo subraya y autocorrige si la app lo tiene
        // encendido en sus preferencias (WebKit lee estas llaves). Se registran como valor por
        // defecto para que Edición > Ortografía siga pudiendo apagarlo.
        UserDefaults.standard.register(defaults: [
            "WebContinuousSpellCheckingEnabled": true,
            "WebAutomaticSpellingCorrectionEnabled": true,
            "WebAutomaticTextReplacementEnabled": true,
            "WebGrammarCheckingEnabled": false,
        ])
    }

    var body: some Scene {
        WindowGroup("Belstrel PACS") {
            ContentView(appState: appState)
                .frame(minWidth: 900, minHeight: 620)
                .background(WindowFiller())
        }
        .defaultSize(width: 1200, height: 800)
        .commands {
            CommandGroup(replacing: .printItem) {
                Button("Imprimir…") {
                    NotificationCenter.default.post(name: .apolloPrintKeyWindow, object: nil)
                }
                .keyboardShortcut("p", modifiers: .command)
            }
        }
    }
}

private struct ContentView: View {
    @ObservedObject var appState: AppState

    var body: some View {
        Group {
            if appState.localDiagnosticsEnabled {
                LocalDiagnosticsView(hardwareEnabled: appState.localDiagnosticHardwareEnabled)
            } else if let configuration = appState.configuration {
                ReceptionWebView(configuration: configuration, appState: appState)
                    .overlay(alignment: .bottomLeading) {
                        statusBadge
                    }
                    .toolbar {
                        Button("Reload") { appState.reload() }
                            .keyboardShortcut("r", modifiers: .command)
                    }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 38))
                    Text("Belstrel PACS no está configurado")
                        .font(.title2)
                    Text(appState.configurationError ?? "Configuration is unavailable.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Text("Set APOLLO_ENVIRONMENT and APOLLO_BASE_URL. No production URL is selected automatically.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(32)
            }
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch appState.loadState {
        case .idle:
            EmptyView()
        case .loading:
            Label("Loading", systemImage: "arrow.triangle.2.circlepath")
                .statusBadgeStyle()
        case .ready:
            EmptyView()
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .statusBadgeStyle()
        }
    }
}

private struct LocalDiagnosticsView: View {
    let hardwareEnabled: Bool

    @State private var previewImage: NSImage?
    @State private var statusMessage = "No se ha enviado ningún trabajo de impresión."
    @State private var isSubmitting = false
    @State private var confirmsPrint = false

    private var printingAvailable: Bool {
        hardwareEnabled && (HardwareController.shared.capabilities()["printing"] as? Bool == true)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "network.slash")
                    .font(.system(size: 30))
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Diagnóstico local de Belstrel PACS")
                        .font(.title2)
                    Text("Sin servidor, sin datos clínicos y sin control de cajón")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Label(
                    printingAvailable
                        ? "Impresión habilitada por proceso"
                        : hardwareEnabled ? "Bloqueado mientras Altos está abierto" : "Hardware bloqueado",
                    systemImage: printingAvailable ? "printer.fill" : "lock.fill"
                )
                .foregroundStyle(printingAvailable ? .orange : .green)
            }

            Divider()

            GroupBox("Vista previa lógica — 80 mm") {
                ScrollView([.vertical, .horizontal]) {
                    if let previewImage {
                        Image(nsImage: previewImage)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 420)
                            .background(Color.white)
                            .accessibilityLabel("Vista previa del ticket sintético Belstrel PACS")
                    } else {
                        ProgressView("Generando vista previa local…")
                            .frame(maxWidth: .infinity, minHeight: 280)
                    }
                }
                .frame(maxHeight: 430)
            }

            HStack {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Imprimir 1 prueba sin corte") {
                    confirmsPrint = true
                }
                .disabled(!printingAvailable || isSubmitting)
            }
        }
        .padding(24)
        .onAppear(perform: loadPreview)
        .confirmationDialog(
            "Enviar exactamente un ticket sintético",
            isPresented: $confirmsPrint,
            titleVisibility: .visible
        ) {
            Button("Imprimir 1 copia") { printOneTest() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("La prueba usa 80 mm, no corta y no envía pulso al cajón.")
        }
    }

    private func loadPreview() {
        guard previewImage == nil else { return }
        do {
            let bitmap = try HardwareController.shared.diagnosticPreviewBitmap()
            guard let image = bitmap.previewImage() else {
                statusMessage = "No fue posible convertir el raster lógico en vista previa."
                return
            }
            previewImage = image
        } catch let error as BridgeError {
            statusMessage = "Vista previa no disponible: \(error.code.rawValue)."
        } catch {
            statusMessage = "Vista previa no disponible."
        }
    }

    private func printOneTest() {
        guard printingAvailable, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            let result = try HardwareController.shared.printTest(options: [
                "copies": 1,
                "width": "80mm",
                "cutMode": "none"
            ])
            let status = result["status"] as? String ?? "unknown"
            statusMessage = "CUPS respondió: \(status). Verifica físicamente la salida."
        } catch let error as BridgeError {
            statusMessage = "Impresión rechazada: \(error.code.rawValue)."
        } catch {
            statusMessage = "La prueba no pudo enviarse."
        }
    }
}

private extension View {
    func statusBadgeStyle() -> some View {
        padding(8)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            .padding(12)
    }
}


/// Reception runs on a dedicated screen: the window opens filling the screen's usable area
/// (menu bar and Dock stay visible so staff can switch apps). The web content reflows to the
/// window, and the green button / ⌃⌘F still enter macOS full screen.
private struct WindowFiller: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            guard let window = view?.window else { return }
            WindowFiller.fill(window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func fill(_ window: NSWindow) {
        window.collectionBehavior.insert(.fullScreenPrimary)
        guard !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main else { return }
        window.setFrame(screen.visibleFrame, display: true, animate: false)
    }
}
