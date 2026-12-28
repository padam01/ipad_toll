import SwiftUI
import WebKit

struct ContentView: View {
    @AppStorage("pcHost") private var pcHost: String = "192.168.1.50"
    @AppStorage("pcPort") private var pcPort: String = "8080"
    @AppStorage("quickKeysLeft") private var quickKeysLeft: Bool = true

    @State private var connected = false
    @State private var statusText = "Nincs csatlakoztatva"
    @State private var monitors: [String] = ["0"]
    @State private var selectedMonitor = 0
    @State private var showHud = true
    @State private var showQuickKeys = true
    @State private var showSettings = false

    @State private var toolMode: PenToolMode = .pen
    @State private var pressureMode: PressureMode = .auto
    @State private var pressureCurve: PressureCurve = .linear
    @State private var doubleTapAction: PencilDoubleTapAction = .toggleEraser

    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var overlayRef: PencilOverlayView?

    // Momentary modifier states
    @State private var shiftHeld = false
    @State private var ctrlHeld = false
    @State private var altHeld = false

    var body: some View {
        if !connected {
            VStack(spacing: 18) {
                Image(systemName: "applepencil.gen2")
                    .font(.system(size: 44))
                    .foregroundColor(.cyan)
                Text("iPad Toll — Wacom / Astropad Mód")
                    .font(.title.bold())
                Text("Natív Apple Pencil Hover, 240Hz Nyomásgörbe, ExpressKeys, 2-ujjas Zoom & Blender Orbit")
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
            ZStack {
                // Hardware WebRTC video stream scaled/panned with local pinch-zoom
                WebRTCVideoView(urlString: "http://\(pcHost):\(pcPort)/?videoOnly=1")
                    .scaleEffect(zoomScale, anchor: .center)
                    .offset(panOffset)
                    .ignoresSafeArea()

                // Native Apple Pencil Hover, Pressure & Multi-touch overlay
                PencilOverlayRepresentable(
                    host: pcHost,
                    port: Int(pcPort) ?? 8080,
                    monitorIndex: selectedMonitor,
                    toolMode: toolMode,
                    pressureMode: pressureMode,
                    pressureCurve: pressureCurve,
                    doubleTapAction: doubleTapAction,
                    onViewReady: { overlayRef = $0 },
                    onStatus: { statusText = $0 },
                    onMonitors: { monitors = $0.isEmpty ? ["0"] : $0 },
                    onTransform: { z, p in
                        zoomScale = z
                        panOffset = p
                    },
                    onDoubleTap: { action in
                        switch action {
                        case .toggleEraser:
                            toolMode = (toolMode == .eraser) ? .pen : .eraser
                        case .undo:
                            overlayRef?.sendKeyCombo([0x11, 0x5A])
                        case .brushSize:
                            overlayRef?.sendKeyCombo([0x46])
                        case .toggleOrbit:
                            toolMode = (toolMode == .middleMouse) ? .pen : .middleMouse
                        }
                    }
                )
                .ignoresSafeArea()

                // Top HUD
                VStack {
                    HStack(spacing: 8) {
                        Button(showHud ? "HUD" : "HUD +") {
                            showHud.toggle()
                        }
                        .buttonStyle(.bordered)

                        if showHud {
                            Text(statusText)
                                .font(.caption.monospaced())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.ultraThinMaterial, in: Capsule())

                            if zoomScale > 1.01 {
                                Button(String(format: "%.1fx ↺", zoomScale)) {
                                    overlayRef?.resetZoom()
                                }
                                .buttonStyle(.bordered)
                            }

                            Picker("Monitor", selection: $selectedMonitor) {
                                ForEach(monitors.indices, id: \.self) { idx in
                                    Text(monitors[idx]).tag(idx)
                                }
                            }
                            .pickerStyle(.menu)

                            Button {
                                showQuickKeys.toggle()
                            } label: {
                                Label("Gombok", systemImage: "sidebar.left")
                            }
                            .buttonStyle(.bordered)

                            Button {
                                showSettings = true
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                            }
                            .buttonStyle(.bordered)

                            Button("Kilépés", role: .destructive) {
                                connected = false
                            }
                            .buttonStyle(.bordered)
                        }
                        Spacer()
                    }
                    .padding(10)
                    Spacer()
                }

                // Astropad / Wacom ExpressKeys Sidebar
                if showQuickKeys {
                    HStack {
                        if !quickKeysLeft { Spacer() }
                        ExpressKeysBar(
                            toolMode: $toolMode,
                            shiftHeld: $shiftHeld,
                            ctrlHeld: $ctrlHeld,
                            altHeld: $altHeld,
                            onKeyDown: { overlayRef?.sendKeyDown($0) },
                            onKeyUp: { overlayRef?.sendKeyUp($0) },
                            onKeyCombo: { overlayRef?.sendKeyCombo($0) },
                            onWheel: { overlayRef?.sendWheel($0) }
                        )
                        .padding(.horizontal, 8)
                        if quickKeysLeft { Spacer() }
                    }
                }
            }
            .statusBarHidden(true)
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    Form {
                        Section("Wacom Nyomásérzékelés") {
                            Picker("Nyomás mód", selection: $pressureMode) {
                                ForEach(PressureMode.allCases) { m in
                                    Text(m.rawValue).tag(m)
                                }
                            }
                            if pressureMode != .off {
                                Picker("Nyomásgörbe", selection: $pressureCurve) {
                                    ForEach(PressureCurve.allCases) { c in
                                        Text(c.rawValue).tag(c)
                                    }
                                }
                            }
                            Text("Nem kompatibilis iPadeken (ahol a hardver nem ad erő-adatot) automatikusan kikapcsol és fix 100%-ot küld.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Section("Apple Pencil Dupla Koppintás") {
                            Picker("Művelet", selection: $doubleTapAction) {
                                ForEach(PencilDoubleTapAction.allCases) { a in
                                    Text(a.rawValue).tag(a)
                                }
                            }
                        }
                        Section("Elrendezés") {
                            Toggle("ExpressKeys bal oldalon (jobbkezes)", isOn: $quickKeysLeft)
                        }
                        Section("Kézmozdulatok") {
                            Text("2 ujj csípés / húzás: Helyi nagyítás")
                            Text("2 ujj koppintás: Visszavonás (Ctrl+Z)")
                            Text("3 ujj koppintás: Újra (Ctrl+Shift+Z)")
                        }
                    }
                    .navigationTitle("Wacom Beállítások")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Kész") { showSettings = false }
                        }
                    }
                }
            }
        }
    }
}

struct ExpressKeysBar: View {
    @Binding var toolMode: PenToolMode
    @Binding var shiftHeld: Bool
    @Binding var ctrlHeld: Bool
    @Binding var altHeld: Bool

    let onKeyDown: (Int) -> Void
    let onKeyUp: (Int) -> Void
    let onKeyCombo: ([Int]) -> Void
    let onWheel: (Int) -> Void

    var body: some View {
        VStack(spacing: 6) {
            // Mode switches
            modeButton(title: "Toll", icon: "pencil", active: toolMode == .pen, tint: .cyan) {
                toolMode = .pen
            }
            modeButton(title: "Radír", icon: "eraser", active: toolMode == .eraser, tint: .pink) {
                toolMode = (toolMode == .eraser) ? .pen : .eraser
            }
            holdModeButton(title: "Orbit", icon: "rotate.3d", active: toolMode == .middleMouse, tint: .yellow) { down in
                toolMode = down ? .middleMouse : .pen
            }
            holdModeButton(title: "Jobb", icon: "computermouse", active: toolMode == .rightMouse, tint: .orange) { down in
                toolMode = down ? .rightMouse : .pen
            }

            Divider().frame(width: 36)

            // Momentary Modifiers (hold while sculpting/orbiting)
            holdKeyButton(title: "Shift", held: $shiftHeld, vk: 0x10)
            holdKeyButton(title: "Ctrl", held: $ctrlHeld, vk: 0x11)
            holdKeyButton(title: "Alt", held: $altHeld, vk: 0x12)

            Divider().frame(width: 36)

            // Blender Quick Actions
            tapButton("Undo") { onKeyCombo([0x11, 0x5A]) }        // Ctrl+Z
            tapButton("Redo") { onKeyCombo([0x11, 0x10, 0x5A]) }  // Ctrl+Shift+Z
            tapButton("Méret") { onKeyCombo([0x46]) }             // F
            tapButton("Erő") { onKeyCombo([0x10, 0x46]) }         // Shift+F
            tapButton("Tab") { onKeyCombo([0x09]) }               // Tab
            HStack(spacing: 4) {
                tapButton("+") { onWheel(120) }
                tapButton("-") { onWheel(-120) }
            }
        }
        .padding(7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.15), lineWidth: 1)
        )
    }

    private func modeButton(title: String, icon: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(systemName: icon).font(.caption)
                Text(title).font(.system(size: 10, weight: .semibold))
            }
            .frame(width: 48, height: 34)
            .background(active ? tint.opacity(0.32) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? tint : .clear, lineWidth: 1.2))
        }
        .buttonStyle(.plain)
    }

    private func holdModeButton(title: String, icon: String, active: Bool, tint: Color, onChange: @escaping (Bool) -> Void) -> some View {
        VStack(spacing: 2) {
            Image(systemName: icon).font(.caption)
            Text(title).font(.system(size: 10, weight: .semibold))
        }
        .frame(width: 48, height: 34)
        .background(active ? tint.opacity(0.35) : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(active ? tint : .clear, lineWidth: 1.2))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !active { onChange(true) } }
                .onEnded { _ in onChange(false) }
        )
    }

    private func holdKeyButton(title: String, held: Binding<Bool>, vk: Int) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .bold))
            .frame(width: 48, height: 28)
            .background(held.wrappedValue ? Color.blue.opacity(0.5) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(held.wrappedValue ? Color.blue : .clear, lineWidth: 1))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !held.wrappedValue {
                            held.wrappedValue = true
                            onKeyDown(vk)
                        }
                    }
                    .onEnded { _ in
                        if held.wrappedValue {
                            held.wrappedValue = false
                            onKeyUp(vk)
                        }
                    }
            )
    }

    private func tapButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .frame(minWidth: 22, maxWidth: 48, minHeight: 24)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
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
    let toolMode: PenToolMode
    let pressureMode: PressureMode
    let pressureCurve: PressureCurve
    let doubleTapAction: PencilDoubleTapAction
    let onViewReady: (PencilOverlayView) -> Void
    let onStatus: (String) -> Void
    let onMonitors: ([String]) -> Void
    let onTransform: (CGFloat, CGSize) -> Void
    let onDoubleTap: (PencilDoubleTapAction) -> Void

    func makeUIView(context: Context) -> PencilOverlayView {
        let v = PencilOverlayView()
        v.onStatusChange = onStatus
        v.onMonitorsReceived = onMonitors
        v.onTransformChange = onTransform
        v.onDoubleTapAction = onDoubleTap
        v.monitorIndex = monitorIndex
        v.toolMode = toolMode
        v.pressureMode = pressureMode
        v.pressureCurve = pressureCurve
        v.doubleTapAction = doubleTapAction
        v.connect(host: host, port: port)
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateUIView(_ uiView: PencilOverlayView, context: Context) {
        uiView.monitorIndex = monitorIndex
        uiView.toolMode = toolMode
        uiView.pressureMode = pressureMode
        uiView.pressureCurve = pressureCurve
        uiView.doubleTapAction = doubleTapAction
    }

    static func dismantleUIView(_ uiView: PencilOverlayView, coordinator: ()) {
        uiView.disconnect()
    }
}
