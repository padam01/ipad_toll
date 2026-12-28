import SwiftUI
import WebKit

struct ContentView: View {
    @AppStorage("pcHost") private var pcHost: String = "192.168.1.100"
    @AppStorage("pcPort") private var pcPort: String = "8080"
    @State private var connected = false
    @State private var statusText = "Nincs csatlakoztatva"
    @State private var monitors: [String] = ["0"]
    @State private var selectedMonitor = 0
    @State private var showHud = true

    var body: some View {
        if !connected {
            VStack(spacing: 18) {
                Text("iPad Toll Natív")
                    .font(.largeTitle.bold())
                Text("Natív UIHoverGestureRecognizer (Apple Pencil Hover + 240Hz Nyomás/Dőlés) + WebRTC képátvitel")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                HStack(spacing: 12) {
                    TextField("PC IP cím (pl. 192.168.1.50)", text: $pcHost)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.decimalPad)
                        .frame(width: 240)
                    TextField("Port", text: $pcPort)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.numberPad)
                        .frame(width: 80)
                }

                Button("Csatlakozás") {
                    connected = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
        } else {
            ZStack(alignment: .topLeading) {
                // Hardware WebRTC video stream (non-interactive)
                WebRTCVideoView(urlString: "http://\(pcHost):\(pcPort)/?videoOnly=1")
                    .ignoresSafeArea()

                // Native Apple Pencil Hover & Touch overlay
                PencilOverlayRepresentable(
                    host: pcHost,
                    port: Int(pcPort) ?? 8080,
                    monitorIndex: selectedMonitor,
                    onStatus: { statusText = $0 },
                    onMonitors: { monitors = $0.isEmpty ? ["0"] : $0 }
                )
                .ignoresSafeArea()

                // Compact floating HUD
                HStack(spacing: 10) {
                    Button(showHud ? "HUD elrejtése" : "HUD") {
                        showHud.toggle()
                    }
                    .buttonStyle(.bordered)
                    if showHud {
                        Text(statusText)
                            .font(.caption.monospaced())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())

                        Picker("Monitor", selection: $selectedMonitor) {
                            ForEach(monitors.indices, id: \.self) { idx in
                                Text(monitors[idx]).tag(idx)
                            }
                        }
                        .pickerStyle(.menu)

                        Button("Kilépés", role: .destructive) {
                            connected = false
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(12)
            }
            .statusBarHidden(true)
        }
    }
}

struct WebRTCVideoView: UIViewRepresentable {
    let urlString: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.isUserInteractionEnabled = false
        wv.backgroundColor = .black
        wv.isOpaque = true
        if let url = URL(string: urlString) {
            wv.load(URLRequest(url: url))
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct PencilOverlayRepresentable: UIViewRepresentable {
    let host: String
    let port: Int
    let monitorIndex: Int
    let onStatus: (String) -> Void
    let onMonitors: ([String]) -> Void

    func makeUIView(context: Context) -> PencilOverlayView {
        let v = PencilOverlayView()
        v.onStatusChange = onStatus
        v.onMonitorsReceived = onMonitors
        v.monitorIndex = monitorIndex
        v.connect(host: host, port: port)
        return v
    }

    func updateUIView(_ uiView: PencilOverlayView, context: Context) {
        uiView.monitorIndex = monitorIndex
    }

    static func dismantleUIView(_ uiView: PencilOverlayView, coordinator: ()) {
        uiView.disconnect()
    }
}
