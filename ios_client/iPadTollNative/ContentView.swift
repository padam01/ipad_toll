import SwiftUI

enum BlenderWorkspaceMode: String, CaseIterable, Identifiable {
    case sculpt = "Sculpt"
    case object = "Object"
    case edit = "Edit"
    case grease = "Grease"

    var id: String { rawValue }
}

enum MenuDockPosition: String, CaseIterable, Identifiable {
    case left = "Bal"
    case right = "Jobb"
    case top = "Fent"
    case bottom = "Lent"

    var id: String { rawValue }

    var next: MenuDockPosition {
        let all = Self.allCases
        let idx = all.firstIndex(of: self) ?? 0
        return all[(idx + 1) % all.count]
    }
}

struct QuickKeyItem: Identifiable {
    let id = UUID()
    let label: String
    let vks: [Int]
}

struct ContentView: View {
    @AppStorage("pcHost") private var pcHost: String = "192.168.1.50"
    @AppStorage("pcPort") private var pcPort: String = "8080"
    @AppStorage("menuDockRaw") private var menuDockRaw: String = MenuDockPosition.left.rawValue
    @AppStorage("menuScale") private var menuScale: Double = 1.15

    @State private var connected = false
    @State private var videoAspect: CGFloat = 16.0 / 9.0
    @State private var statusText = "Nincs csatlakoztatva"
    @State private var latencyMs: Int = 0
    @State private var streamFps: Int = 0
    @State private var monitors: [String] = ["0"]
    @State private var selectedMonitor = 0
    @State private var showHud = true
    @State private var showQuickKeys = true
    @State private var showSettings = false

    @State private var toolMode: PenToolMode = .pen
    @State private var blenderMode: BlenderWorkspaceMode = .sculpt
    @AppStorage("pressureModeRaw") private var pressureModeRaw: String = PressureMode.auto.rawValue
    @AppStorage("pressureGamma") private var pressureGamma: Double = 1.0
    @AppStorage("allowFingerDraw") private var allowFingerDraw: Bool = false
    @AppStorage("fingerGestureRaw") private var fingerGestureRaw: String = FingerGestureMode.blenderViewport.rawValue
    @AppStorage("doubleTapRaw") private var doubleTapRaw: String = PencilDoubleTapAction.toggleEraser.rawValue
    @AppStorage("squeezeRaw") private var squeezeRaw: String = PencilSqueezeAction.toggleOrbit.rawValue

    private var pressureMode: PressureMode { PressureMode(rawValue: pressureModeRaw) ?? .auto }
    private var fingerGestureMode: FingerGestureMode { FingerGestureMode(rawValue: fingerGestureRaw) ?? .blenderViewport }
    private var doubleTapAction: PencilDoubleTapAction { PencilDoubleTapAction(rawValue: doubleTapRaw) ?? .toggleEraser }
    private var squeezeAction: PencilSqueezeAction { PencilSqueezeAction(rawValue: squeezeRaw) ?? .toggleOrbit }

    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var overlayRef: PencilOverlayView?

    // Momentary modifier states
    @State private var shiftHeld = false
    @State private var ctrlHeld = false
    @State private var altHeld = false

    private var menuDock: MenuDockPosition {
        get { MenuDockPosition(rawValue: menuDockRaw) ?? .left }
    }

    var body: some View {
        if !connected {
            VStack(spacing: 18) {
                Image(systemName: "applepencil.gen2")
                    .font(.system(size: 44))
                    .foregroundColor(.cyan)
                Text("iPad Toll — Wacom / Astropad Mód")
                    .font(.title.bold())
                Text("Natív Apple Pencil Hover, 240Hz Nyomásgörbe, ExpressKeys, Blender Orbit/Zoom & Natív PC Stream")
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
                NativeVideoRepresentable(
                    host: pcHost,
                    port: Int(pcPort) ?? 8080,
                    monitor: selectedMonitor,
                    onError: { err in statusText = err },
                    onAspect: { asp in
                        videoAspect = asp
                        overlayRef?.videoAspectRatio = asp
                    },
                    onTelemetry: { ms, fps in
                        latencyMs = ms
                        streamFps = fps
                    }
                )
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
                    pressureGamma: pressureGamma,
                    allowFingerDraw: allowFingerDraw,
                    fingerGestureMode: fingerGestureMode,
                    doubleTapAction: doubleTapAction,
                    squeezeAction: squeezeAction,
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
                            overlayRef?.beginModalAdjust(vks: [0x46])
                        case .brushStrength:
                            overlayRef?.beginModalAdjust(vks: [0x10, 0x46])
                        case .toggleOrbit:
                            toolMode = (toolMode == .middleMouse) ? .pen : .middleMouse
                        case .rightClick:
                            toolMode = (toolMode == .rightMouse) ? .pen : .rightMouse
                        case .none:
                            break
                        }
                    },
                    onSqueeze: { action in
                        switch action {
                        case .toggleOrbit:
                            toolMode = (toolMode == .middleMouse) ? .pen : .middleMouse
                        case .brushSize:
                            overlayRef?.beginModalAdjust(vks: [0x46])
                        case .brushStrength:
                            overlayRef?.beginModalAdjust(vks: [0x10, 0x46])
                        case .undo:
                            overlayRef?.sendKeyCombo([0x11, 0x5A])
                        case .toggleEraser:
                            toolMode = (toolMode == .eraser) ? .pen : .eraser
                        case .toggleQuickKeys:
                            showQuickKeys.toggle()
                        case .none:
                            break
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

                            if latencyMs > 0 || streamFps > 0 {
                                Text("\(latencyMs) ms · \(streamFps) FPS")
                                    .font(.caption.monospaced().bold())
                                    .foregroundColor(latencyMs < 25 ? .green : (latencyMs < 55 ? .yellow : .red))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }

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

                // Astropad / Wacom ExpressKeys Bar (Left / Right / Top / Bottom)
                if showQuickKeys {
                    let bar = ExpressKeysBar(
                        toolMode: $toolMode,
                        blenderMode: $blenderMode,
                        dockPosition: Binding(
                            get: { MenuDockPosition(rawValue: menuDockRaw) ?? .left },
                            set: { menuDockRaw = $0.rawValue }
                        ),
                        menuScale: menuScale,
                        shiftHeld: $shiftHeld,
                        ctrlHeld: $ctrlHeld,
                        altHeld: $altHeld,
                        onKeyDown: { overlayRef?.sendKeyDown($0) },
                        onKeyUp: { overlayRef?.sendKeyUp($0) },
                        onKeyCombo: { overlayRef?.sendKeyCombo($0) },
                        onModalAdjust: { overlayRef?.beginModalAdjust(vks: $0) },
                        onWheel: { overlayRef?.sendWheel($0) }
                    )

                    switch menuDock {
                    case .left:
                        HStack { bar.padding(.leading, 8); Spacer() }
                    case .right:
                        HStack { Spacer(); bar.padding(.trailing, 8) }
                    case .top:
                        VStack { bar.padding(.top, 52); Spacer() }
                    case .bottom:
                        VStack { Spacer(); bar.padding(.bottom, 10) }
                    }
                }
            }
            .statusBarHidden(true)
            .sheet(isPresented: $showSettings) {
                NavigationStack {
                    Form {
                        Section("Wacom Nyomásérzékelés") {
                            Picker("Nyomás mód", selection: $pressureModeRaw) {
                                ForEach(PressureMode.allCases) { m in
                                    Text(m.rawValue).tag(m.rawValue)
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
                        Section("Apple Pencil Gombok (2. gen & Pro)") {
                            Picker("Dupla koppintás", selection: $doubleTapRaw) {
                                ForEach(PencilDoubleTapAction.allCases) { a in
                                    Text(a.rawValue).tag(a.rawValue)
                                }
                            }
                            Picker("Szorítás (Pencil Pro)", selection: $squeezeRaw) {
                                ForEach(PencilSqueezeAction.allCases) { s in
                                    Text(s.rawValue).tag(s.rawValue)
                                }
                            }
                            Text("A dupla koppintás Apple Pencil 2 / Pro-n, a szorítás pedig Apple Pencil Pro-n működik. Minden beállítás automatikusan mentődik.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Section("Ujjmozdulatok (Orbit & Zoom)") {
                            Toggle("Rajzolás / kattintás ujjal és Pencillel is", isOn: $allowFingerDraw)
                            Picker("Ujj gesztusok", selection: $fingerGestureRaw) {
                                ForEach(FingerGestureMode.allCases) { g in
                                    Text(g.rawValue).tag(g.rawValue)
                                }
                            }
                            Text(allowFingerDraw
                                 ? "1 ujj: rajzolás/kattintás · 2 ujj csípés: Zoom · 3 ujj húzás: Pan · Orbit: ExpressKeys gombbal"
                                 : "1 ujj húzás: Blender Orbit (MMB) · 2 ujj csípés: Zoom · 3 ujj húzás: Pan · 2/3 ujj koppintás: Undo/Redo")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Section("Menü pozíciója és mérete") {
                            Picker("ExpressKeys helye", selection: $menuDockRaw) {
                                ForEach(MenuDockPosition.allCases) { pos in
                                    Text(pos.rawValue).tag(pos.rawValue)
                                }
                            }
                            .pickerStyle(.segmented)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("Gombok mérete")
                                    Spacer()
                                    Text(String(format: "%.0f%%", menuScale * 100))
                                        .font(.caption.monospaced())
                                        .foregroundColor(.secondary)
                                }
                                Slider(value: $menuScale, in: 0.75...1.60, step: 0.05)
                            }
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

struct ExpressTapButtonStyle: ButtonStyle {
    var active: Bool = false
    var tint: Color = .cyan

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.90 : 1.0)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(
                        configuration.isPressed
                            ? tint.opacity(0.55)
                            : (active ? tint.opacity(0.28) : Color.white.opacity(0.08))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(
                        configuration.isPressed ? tint : (active ? tint.opacity(0.9) : Color.white.opacity(0.12)),
                        lineWidth: configuration.isPressed ? 1.8 : 1.0
                    )
            )
            .shadow(color: configuration.isPressed ? tint.opacity(0.6) : .clear, radius: 6)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

struct ExpressKeysBar: View {
    @Binding var toolMode: PenToolMode
    @Binding var blenderMode: BlenderWorkspaceMode
    @Binding var dockPosition: MenuDockPosition
    var menuScale: Double = 1.15
    @Binding var shiftHeld: Bool
    @Binding var ctrlHeld: Bool
    @Binding var altHeld: Bool

    let onKeyDown: (Int) -> Void
    let onKeyUp: (Int) -> Void
    let onKeyCombo: ([Int]) -> Void
    let onModalAdjust: ([Int]) -> Void
    let onWheel: (Int) -> Void

    @State private var lastTriggeredId: String? = nil

    private var s: CGFloat { CGFloat(menuScale) }

    private var isHorizontal: Bool {
        dockPosition == .top || dockPosition == .bottom
    }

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
        Group {
            if isHorizontal {
                VStack(spacing: 5 * s) {
                    HStack(spacing: 5 * s) {
                        dockAndModeControls
                        toolModeButtons
                        modifierButtons
                    }
                    HStack(spacing: 5 * s) {
                        ForEach(modeKeys) { item in
                            tapButton(item.label, id: "m_\(item.label)", width: 44 * s) {
                                if item.vks == [0x46] || item.vks == [0x10, 0x46] {
                                    onModalAdjust(item.vks)
                                } else {
                                    onKeyCombo(item.vks)
                                }
                            }
                        }
                        tapButton("Undo", id: "undo", width: 42 * s) { onKeyCombo([0x11, 0x5A]) }
                        tapButton("Redo", id: "redo", width: 42 * s) { onKeyCombo([0x11, 0x10, 0x5A]) }
                        tapButton("+", id: "zp", width: 26 * s) { onWheel(120) }
                        tapButton("-", id: "zm", width: 26 * s) { onWheel(-120) }
                    }
                }
                .padding(6 * s)
                .fixedSize()
            } else {
                VStack(spacing: 5 * s) {
                    HStack(spacing: 4 * s) {
                        dockAndModeControls
                    }

                    LazyVGrid(columns: [GridItem(.fixed(42 * s), spacing: 4 * s), GridItem(.fixed(42 * s), spacing: 4 * s)], spacing: 4 * s) {
                        modeButton(title: "Toll", icon: "pencil.tip", active: toolMode == .pen, tint: .cyan, width: 42 * s) {
                            toolMode = .pen
                        }
                        modeButton(title: "Radír", icon: "eraser.fill", active: toolMode == .eraser, tint: .pink, width: 42 * s) {
                            toolMode = (toolMode == .eraser) ? .pen : .eraser
                        }
                        holdModeButton(title: "Orbit", icon: "rotate.3d", active: toolMode == .middleMouse, tint: .yellow, width: 42 * s) { down in
                            toolMode = down ? .middleMouse : .pen
                        }
                        holdModeButton(title: "Jobb", icon: "computermouse.fill", active: toolMode == .rightMouse, tint: .orange, width: 42 * s) { down in
                            toolMode = down ? .rightMouse : .pen
                        }
                    }
                    .frame(width: 88 * s)

                    HStack(spacing: 3 * s) {
                        holdKeyButton(title: "Shf", held: $shiftHeld, vk: 0x10, width: 28 * s)
                        holdKeyButton(title: "Ctrl", held: $ctrlHeld, vk: 0x11, width: 28 * s)
                        holdKeyButton(title: "Alt", held: $altHeld, vk: 0x12, width: 26 * s)
                    }

                    Divider().frame(width: 80 * s)

                    LazyVGrid(columns: [GridItem(.fixed(42 * s), spacing: 4 * s), GridItem(.fixed(42 * s), spacing: 4 * s)], spacing: 4 * s) {
                        ForEach(modeKeys) { item in
                            tapButton(item.label, id: "m_\(item.label)", width: 42 * s) {
                                if item.vks == [0x46] || item.vks == [0x10, 0x46] {
                                    onModalAdjust(item.vks)
                                } else {
                                    onKeyCombo(item.vks)
                                }
                            }
                        }
                        tapButton("Undo", id: "undo", width: 42 * s) { onKeyCombo([0x11, 0x5A]) }
                        tapButton("Redo", id: "redo", width: 42 * s) { onKeyCombo([0x11, 0x10, 0x5A]) }
                        tapButton("+", id: "zp", width: 42 * s) { onWheel(120) }
                        tapButton("-", id: "zm", width: 42 * s) { onWheel(-120) }
                    }
                    .frame(width: 88 * s)
                }
                .padding(6 * s)
                .frame(width: 100 * s)
            }
        }
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 4)
    }

    @ViewBuilder
    private var dockAndModeControls: some View {
        Button {
            haptic()
            withAnimation(.spring(response: 0.25)) {
                dockPosition = dockPosition.next
            }
        } label: {
            Image(systemName: dockIcon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 28, height: 24)
                .foregroundColor(.white.opacity(0.9))
        }
        .buttonStyle(ExpressTapButtonStyle(tint: .white))

        Menu {
            ForEach(BlenderWorkspaceMode.allCases) { mode in
                Button {
                    haptic()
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
            HStack(spacing: 2) {
                Text(blenderMode.rawValue)
                    .font(.system(size: 10, weight: .bold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .frame(width: 52, height: 24)
            .foregroundColor(.orange)
            .background(Color.orange.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.85), lineWidth: 1.2))
        }
    }

    @ViewBuilder
    private var toolModeButtons: some View {
        modeButton(title: "Toll", icon: "pencil.tip", active: toolMode == .pen, tint: .cyan, width: 46) {
            toolMode = .pen
        }
        modeButton(title: "Radír", icon: "eraser.fill", active: toolMode == .eraser, tint: .pink, width: 46) {
            toolMode = (toolMode == .eraser) ? .pen : .eraser
        }
        holdModeButton(title: "Orbit", icon: "rotate.3d", active: toolMode == .middleMouse, tint: .yellow, width: 46) { down in
            toolMode = down ? .middleMouse : .pen
        }
        holdModeButton(title: "Jobb", icon: "computermouse.fill", active: toolMode == .rightMouse, tint: .orange, width: 46) { down in
            toolMode = down ? .rightMouse : .pen
        }
    }

    @ViewBuilder
    private var modifierButtons: some View {
        holdKeyButton(title: "Shift", held: $shiftHeld, vk: 0x10, width: 40)
        holdKeyButton(title: "Ctrl", held: $ctrlHeld, vk: 0x11, width: 38)
        holdKeyButton(title: "Alt", held: $altHeld, vk: 0x12, width: 34)
    }

    private var dockIcon: String {
        switch dockPosition {
        case .left: return "rectangle.lefthalf.inset.filled"
        case .right: return "rectangle.righthalf.inset.filled"
        case .top: return "rectangle.tophalf.inset.filled"
        case .bottom: return "rectangle.bottomhalf.inset.filled"
        }
    }

    private func haptic() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred()
    }

    private func modeButton(title: String, icon: String, active: Bool, tint: Color, width: CGFloat = 54, action: @escaping () -> Void) -> some View {
        Button {
            haptic()
            action()
        } label: {
            VStack(spacing: 2 * s) {
                Image(systemName: icon).font(.system(size: 13 * s, weight: .semibold))
                Text(title).font(.system(size: 10 * s, weight: .bold))
            }
            .foregroundColor(active ? .white : .white.opacity(0.82))
            .frame(width: width, height: 36 * s)
        }
        .buttonStyle(ExpressTapButtonStyle(active: active, tint: tint))
    }

    private func holdModeButton(title: String, icon: String, active: Bool, tint: Color, width: CGFloat = 54, onChange: @escaping (Bool) -> Void) -> some View {
        VStack(spacing: 2 * s) {
            Image(systemName: icon).font(.system(size: 13 * s, weight: .semibold))
            Text(title).font(.system(size: 10 * s, weight: .bold))
        }
        .foregroundColor(active ? .white : .white.opacity(0.85))
        .frame(width: width, height: 36 * s)
        .scaleEffect(active ? 0.92 : 1.0)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(active ? tint.opacity(0.5) : Color.white.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .stroke(active ? tint : Color.white.opacity(0.12), lineWidth: active ? 1.8 : 1.0)
        )
        .shadow(color: active ? tint.opacity(0.55) : .clear, radius: 6)
        .animation(.easeOut(duration: 0.08), value: active)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !active {
                        haptic()
                        onChange(true)
                    }
                }
                .onEnded { _ in onChange(false) }
        )
    }

    private func holdKeyButton(title: String, held: Binding<Bool>, vk: Int, width: CGFloat = 54) -> some View {
        Text(title)
            .font(.system(size: 10 * s, weight: .bold))
            .foregroundColor(held.wrappedValue ? .white : .white.opacity(0.88))
            .frame(width: width, height: 28 * s)
            .scaleEffect(held.wrappedValue ? 0.92 : 1.0)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(held.wrappedValue ? Color.blue.opacity(0.65) : Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(held.wrappedValue ? Color.cyan : Color.white.opacity(0.12), lineWidth: held.wrappedValue ? 1.8 : 1.0)
            )
            .shadow(color: held.wrappedValue ? Color.blue.opacity(0.6) : .clear, radius: 6)
            .animation(.easeOut(duration: 0.08), value: held.wrappedValue)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !held.wrappedValue {
                            haptic()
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

    private func tapButton(_ title: String, id: String, width: CGFloat = 54, action: @escaping () -> Void) -> some View {
        let isRecent = (lastTriggeredId == id)
        return Button {
            haptic()
            lastTriggeredId = id
            action()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                if lastTriggeredId == id {
                    lastTriggeredId = nil
                }
            }
        } label: {
            Text(title)
                .font(.system(size: 11 * s, weight: .semibold))
                .foregroundColor(.white)
                .frame(width: width, height: 28 * s)
        }
        .buttonStyle(ExpressTapButtonStyle(active: isRecent, tint: .cyan))
    }
}

struct PencilOverlayRepresentable: UIViewRepresentable {
    let host: String
    let port: Int
    let monitorIndex: Int
    let toolMode: PenToolMode
    let pressureMode: PressureMode
    let pressureGamma: Double
    let allowFingerDraw: Bool
    let fingerGestureMode: FingerGestureMode
    let doubleTapAction: PencilDoubleTapAction
    let squeezeAction: PencilSqueezeAction
    let onViewReady: (PencilOverlayView) -> Void
    let onStatus: (String) -> Void
    let onMonitors: ([String]) -> Void
    let onTransform: (CGFloat, CGSize) -> Void
    let onDoubleTap: (PencilDoubleTapAction) -> Void
    let onSqueeze: (PencilSqueezeAction) -> Void

    func makeUIView(context: Context) -> PencilOverlayView {
        let v = PencilOverlayView()
        v.onStatusChange = onStatus
        v.onMonitorsReceived = onMonitors
        v.onTransformChange = onTransform
        v.onDoubleTapAction = onDoubleTap
        v.onSqueezeAction = onSqueeze
        v.monitorIndex = monitorIndex
        v.toolMode = toolMode
        v.pressureMode = pressureMode
        v.pressureGamma = pressureGamma
        v.allowFingerDraw = allowFingerDraw
        v.fingerGestureMode = fingerGestureMode
        v.doubleTapAction = doubleTapAction
        v.squeezeAction = squeezeAction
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
        uiView.allowFingerDraw = allowFingerDraw
        uiView.fingerGestureMode = fingerGestureMode
        uiView.doubleTapAction = doubleTapAction
        uiView.squeezeAction = squeezeAction
    }

    static func dismantleUIView(_ uiView: PencilOverlayView, coordinator: ()) {
        uiView.disconnect()
    }
}
