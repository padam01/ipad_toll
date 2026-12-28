import SwiftUI
import WebKit

enum BlenderWorkspaceMode: String, CaseIterable, Identifiable {
    case sculpt = "Sculpt"
    case object = "Object"
    case edit = "Edit"
    case grease = "Grease"

    var id: String { rawValue }
}

struct QuickKeyItem: Identifiable {
    let id = UUID()
    let label: String
    let vks: [Int]
}

struct ContentView: View {
    @AppStorage("pcHost") private var pcHost: String = "192.168.1.50"
    @AppStorage("pcPort") private var pcPort: String = "8080"
    @AppStorage("quickKeysLeft") private var quickKeysLeft: Bool = true
    @AppStorage("useNativeNvenc") private var useNativeNvenc: Bool = true

    @State private var connected = false
    @State private var videoAspect: CGFloat = 16.0 / 9.0
    @State private var statusText = "Nincs csatlakoztatva"
    @State private var monitors: [String] = ["0"]
    @State private var selectedMonitor = 0
    @State private var showHud = true
    @State private var showQuickKeys = true
    @State private var showSettings = false

    @State private var toolMode: PenToolMode = .pen
    @State private var blenderMode: BlenderWorkspaceMode = .sculpt
    @State private var pressureMode: PressureMode = .auto
    @AppStorage("pressureGamma") private var pressureGamma: Double = 1.0
    @State private var fingerGestureMode: FingerGestureMode = .blenderViewport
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

                Toggle("Natív PC NVENC stream (böngésző nélkül, ffmpeg kell)", isOn: $useNativeNvenc)
                    .frame(maxWidth: 360)

                Button("Csatlakozás") {
                    connected = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding()
        } else {
            ZStack {
                if useNativeNvenc {
                    NativeVideoRepresentable(
                        host: pcHost,
                        port: Int(pcPort) ?? 8080,
                        monitor: selectedMonitor,
                        onError: { err in statusText = err },
                        onAspect: { asp in
                            videoAspect = asp
                            overlayRef?.videoAspectRatio = asp
                        }
                    )
                    .scaleEffect(zoomScale, anchor: .center)
                    .offset(panOffset)
                    .ignoresSafeArea()
                } else {
                    // Hardware WebRTC video stream scaled/panned with local pinch-zoom
                    WebRTCVideoView(urlString: "http://\(pcHost):\(pcPort)/?videoOnly=1")
                        .scaleEffect(zoomScale, anchor: .center)
                        .offset(panOffset)
                        .ignoresSafeArea()
                }

                // Native Apple Pencil Hover, Pressure & Multi-touch overlay
                PencilOverlayRepresentable(
                    host: pcHost,
                    port: Int(pcPort) ?? 8080,
                    monitorIndex: selectedMonitor,
                    toolMode: toolMode,
                    pressureMode: pressureMode,
                    pressureGamma: pressureGamma,
                    fingerGestureMode: fingerGestureMode,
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
                            blenderMode: $blenderMode,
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
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text("Nyomásérzékenység (Gamma)")
                                        Spacer()
                                        Text(String(format: "%.2f", pressureGamma))
                                            .font(.caption.monospaced())
                                            .foregroundColor(.secondary)
                                    }
                                    Slider(value: $pressureGamma, in: 0.2...3.0, step: 0.05)
                                    HStack {
                                        Text("Puha (0.2)").font(.caption2).foregroundColor(.secondary)
                                        Spacer()
                                        Text("Lineáris (1.0)").font(.caption2).foregroundColor(.secondary)
                                        Spacer()
                                        Text("Kemény (3.0)").font(.caption2).foregroundColor(.secondary)
                                    }
                                }
                            }
                            Text("Nem kompatibilis iPadeken (ahol a hardver nem ad erő-adatot) automatikusan kikapcsol és fix 100%-ot küld.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Section("Ujjmozdulatok (Orbit & Zoom)") {
                            Picker("Ujj gesztusok", selection: $fingerGestureMode) {
                                ForEach(FingerGestureMode.allCases) { g in
                                    Text(g.rawValue).tag(g)
                                }
                            }
                            Text("1 ujj húzás: Blender Orbit (MMB) · 2 ujj húzás: Pan · 2 ujj csípés: Zoom · 2/3 ujj koppintás: Undo/Redo")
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
    @Binding var blenderMode: BlenderWorkspaceMode
    @Binding var shiftHeld: Bool
    @Binding var ctrlHeld: Bool
    @Binding var altHeld: Bool

    let onKeyDown: (Int) -> Void
    let onKeyUp: (Int) -> Void
    let onKeyCombo: ([Int]) -> Void
    let onWheel: (Int) -> Void

    private var modeKeys: [QuickKeyItem] {
        switch blenderMode {
        case .sculpt:
            return [
                QuickKeyItem(label: "Méret", vks: [0x46]),            // F
                QuickKeyItem(label: "Erő", vks: [0x10, 0x46]),        // Shift+F
                QuickKeyItem(label: "Grab", vks: [0x47]),             // G
                QuickKeyItem(label: "Smooth", vks: [0x53]),           // S
                QuickKeyItem(label: "Clay", vks: [0x43]),             // C
                QuickKeyItem(label: "Mask", vks: [0x4D]),             // M
                QuickKeyItem(label: "Dynto", vks: [0x11, 0x44])       // Ctrl+D
            ]
        case .object:
            return [
                QuickKeyItem(label: "Grab", vks: [0x47]),             // G
                QuickKeyItem(label: "Rot", vks: [0x52]),              // R
                QuickKeyItem(label: "Scale", vks: [0x53]),            // S
                QuickKeyItem(label: "Add", vks: [0x10, 0x41]),        // Shift+A
                QuickKeyItem(label: "Dup", vks: [0x10, 0x44]),        // Shift+D
                QuickKeyItem(label: "Del", vks: [0x58]),              // X
                QuickKeyItem(label: "Tab", vks: [0x09])               // Tab
            ]
        case .edit:
            return [
                QuickKeyItem(label: "Extr", vks: [0x45]),             // E
                QuickKeyItem(label: "Inset", vks: [0x49]),            // I
                QuickKeyItem(label: "Bevel", vks: [0x11, 0x42]),      // Ctrl+B
                QuickKeyItem(label: "Loop", vks: [0x11, 0x52]),       // Ctrl+R
                QuickKeyItem(label: "Grab", vks: [0x47]),             // G
                QuickKeyItem(label: "All", vks: [0x41]),              // A
                QuickKeyItem(label: "Tab", vks: [0x09])               // Tab
            ]
        case .grease:
            return [
                QuickKeyItem(label: "Méret", vks: [0x46]),            // F
                QuickKeyItem(label: "Erő", vks: [0x10, 0x46]),        // Shift+F
                QuickKeyItem(label: "Grab", vks: [0x47]),             // G
                QuickKeyItem(label: "Play", vks: [0x20]),             // Space
                QuickKeyItem(label: "Előző", vks: [0x25]),            // Left
                QuickKeyItem(label: "Köv", vks: [0x27]),              // Right
                QuickKeyItem(label: "Tab", vks: [0x09])               // Tab
            ]
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 6) {
                // Blender Mode Switcher
                Menu {
                    ForEach(BlenderWorkspaceMode.allCases) { mode in
                        Button {
                            blenderMode = mode
                        } label: {
                            if blenderMode == mode {
                                Label(mode.rawValue, systemImage: "checkmark")
                            } else {
                                Text(mode.rawValue)
                            }
                        }
                    }
                } label: {
                    Text(blenderMode.rawValue)
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: 48, height: 24)
                        .background(Color.orange.opacity(0.28), in: RoundedRectangle(cornerRadius: 7))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.orange, lineWidth: 1))
                }

                // Pen / Mouse modes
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

                // Momentary Modifiers
                holdKeyButton(title: "Shift", held: $shiftHeld, vk: 0x10)
                holdKeyButton(title: "Ctrl", held: $ctrlHeld, vk: 0x11)
                holdKeyButton(title: "Alt", held: $altHeld, vk: 0x12)

                Divider().frame(width: 36)

                // Dynamic Blender Mode Keys
                ForEach(modeKeys) { item in
                    tapButton(item.label) { onKeyCombo(item.vks) }
                }

                Divider().frame(width: 36)

                tapButton("Undo") { onKeyCombo([0x11, 0x5A]) }
                tapButton("Redo") { onKeyCombo([0x11, 0x10, 0x5A]) }
                HStack(spacing: 4) {
                    tapButton("+") { onWheel(120) }
                    tapButton("-") { onWheel(-120) }
                }
            }
            .padding(7)
        }
        .frame(maxHeight: 540)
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
    let pressureGamma: Double
    let fingerGestureMode: FingerGestureMode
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
        v.pressureGamma = pressureGamma
        v.fingerGestureMode = fingerGestureMode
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
        uiView.pressureGamma = pressureGamma
        uiView.fingerGestureMode = fingerGestureMode
        uiView.doubleTapAction = doubleTapAction
    }

    static func dismantleUIView(_ uiView: PencilOverlayView, coordinator: ()) {
        uiView.disconnect()
    }
}
