import SwiftUI
import Network
import UIKit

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
    var id: String { label }
    let label: String
    let vks: [Int]
}

struct DiscoveredPC: Identifiable, Equatable {
    let id: String
    let name: String
    let host: String
    let port: Int
}

/// Discovers Windows iPad Toll hosts on the local network via Bonjour (`_ipadtoll._tcp`).
final class BonjourPCBrowser: ObservableObject {
    @Published var discoveredPCs: [DiscoveredPC] = []
    @Published var isScanning: Bool = false
    @Published var browseMessage: String? = nil

    private let queue = DispatchQueue(label: "com.ipadtoll.bonjour", qos: .userInitiated)
    private var browser: NWBrowser?
    private var probes: [NWEndpoint: NWConnection] = [:]
    private var resolvedByEndpoint: [NWEndpoint: DiscoveredPC] = [:]

    deinit {
        browser?.cancel()
        for (_, conn) in probes {
            conn.cancel()
        }
    }

    func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue()

            let params = NWParameters.tcp
            params.includePeerToPeer = false
            let b = NWBrowser(for: .bonjour(type: "_ipadtoll._tcp", domain: nil), using: params)
            self.browser = b

            b.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    DispatchQueue.main.async {
                        self.isScanning = true
                        self.browseMessage = nil
                    }
                case .waiting(let err):
                    DispatchQueue.main.async {
                        self.isScanning = false
                        self.browseMessage = "Helyi hálózat várakozik: \(err.localizedDescription)"
                    }
                case .failed(let err):
                    DispatchQueue.main.async {
                        self.isScanning = false
                        self.browseMessage = "Felderítési hiba: \(err.localizedDescription)"
                    }
                case .cancelled:
                    DispatchQueue.main.async {
                        self.isScanning = false
                    }
                default:
                    break
                }
            }

            b.browseResultsChangedHandler = { [weak self] results, _ in
                guard let self else { return }
                let activeEndpoints = Set(results.map(\.endpoint))

                // Remove services that disappeared
                for key in Array(self.resolvedByEndpoint.keys) where !activeEndpoints.contains(key) {
                    self.resolvedByEndpoint.removeValue(forKey: key)
                }
                for key in Array(self.probes.keys) where !activeEndpoints.contains(key) {
                    self.probes.removeValue(forKey: key)?.cancel()
                }
                self.publishResolvedOnQueue()

                for result in results {
                    if self.resolvedByEndpoint[result.endpoint] != nil || self.probes[result.endpoint] != nil {
                        continue
                    }
                    self.resolveEndpointOnQueue(result.endpoint, preferIPv4: true)
                }
            }

            DispatchQueue.main.async {
                self.isScanning = true
                self.browseMessage = nil
            }
            b.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue()
        }
    }

    private func stopOnQueue() {
        browser?.cancel()
        browser = nil
        for (_, conn) in probes {
            conn.cancel()
        }
        probes.removeAll()
        resolvedByEndpoint.removeAll()
        DispatchQueue.main.async { [weak self] in
            self?.isScanning = false
        }
    }

    private func resolveEndpointOnQueue(_ endpoint: NWEndpoint, preferIPv4: Bool) {
        let displayName: String
        switch endpoint {
        case .service(let name, _, _, _):
            displayName = name
        default:
            displayName = endpoint.debugDescription
        }

        let params = NWParameters.tcp
        if preferIPv4, let ipOpts = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ipOpts.version = .v4
        }

        let conn = NWConnection(to: endpoint, using: params)
        probes[endpoint] = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                if let remote = conn.currentPath?.remoteEndpoint,
                   case .hostPort(let host, let port) = remote,
                   let hostStr = Self.formatHost(host) {
                    let portNum = Int(port.rawValue)
                    let pc = DiscoveredPC(
                        id: "\(displayName)-\(hostStr):\(portNum)",
                        name: displayName,
                        host: hostStr,
                        port: portNum
                    )
                    self.resolvedByEndpoint[endpoint] = pc
                    self.publishResolvedOnQueue()
                }
                self.probes.removeValue(forKey: endpoint)
                conn.cancel()

            case .failed:
                self.probes.removeValue(forKey: endpoint)
                conn.cancel()
                if preferIPv4, self.resolvedByEndpoint[endpoint] == nil {
                    self.resolveEndpointOnQueue(endpoint, preferIPv4: false)
                }

            case .cancelled:
                self.probes.removeValue(forKey: endpoint)

            default:
                break
            }
        }

        conn.start(queue: queue)

        // Bound probe lifetime
        queue.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self, self.probes[endpoint] === conn else { return }
            self.probes.removeValue(forKey: endpoint)
            conn.cancel()
        }
    }

    private func publishResolvedOnQueue() {
        let sorted = resolvedByEndpoint.values.sorted {
            if $0.name != $1.name { return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return $0.host < $1.host
        }
        DispatchQueue.main.async { [weak self] in
            self?.discoveredPCs = sorted
        }
    }

    private static func formatHost(_ host: NWEndpoint.Host) -> String? {
        switch host {
        case .ipv4(let addr):
            let b = [UInt8](addr.rawValue)
            guard b.count == 4 else { return nil }
            return "\(b[0]).\(b[1]).\(b[2]).\(b[3])"
        case .ipv6(let addr):
            if let v4 = addr.asIPv4 {
                let b = [UInt8](v4.rawValue)
                if b.count == 4 {
                    return "\(b[0]).\(b[1]).\(b[2]).\(b[3])"
                }
            }
            let raw = addr.debugDescription.components(separatedBy: "%").first ?? addr.debugDescription
            return "[\(raw)]"
        case .name(let name, _):
            return name
        @unknown default:
            return nil
        }
    }
}

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("pcHost") private var pcHost: String = "192.168.1.50"
    @AppStorage("pcPort") private var pcPort: String = "8080"
    @AppStorage("pcPin") private var pcPin: String = ""
    @AppStorage("menuDockRaw") private var menuDockRaw: String = MenuDockPosition.left.rawValue
    @AppStorage("menuScale") private var menuScale: Double = 1.15

    // In-app Video Quality Settings
    @AppStorage("streamFps") private var targetFps: Int = 60
    @AppStorage("streamMbps") private var targetMbps: Int = 30
    @AppStorage("showPcCursor") private var showPcCursor: Bool = false

    @StateObject private var bonjourBrowser = BonjourPCBrowser()

    @State private var connected = false
    @State private var connectError: String? = nil
    @State private var videoAspect: CGFloat = 16.0 / 9.0
    @State private var statusText = "Nincs csatlakoztatva"
    @State private var latencyMs: Int = 0
    @State private var streamFps: Int = 0
    @State private var activeEncoder: String = ""
    @State private var monitors: [String] = ["0"]
    @State private var selectedMonitor = 0
    @State private var showHud = true
    @State private var showQuickKeys = true
    @State private var showSettings = false
    @State private var hardwarePressureSupported = true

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
    @State private var videoRef: NativeH264View?

    // Momentary modifier states
    @State private var shiftHeld = false
    @State private var ctrlHeld = false
    @State private var altHeld = false

    private var menuDock: MenuDockPosition {
        MenuDockPosition(rawValue: menuDockRaw) ?? .left
    }

    private var activePortInt: Int {
        Int(pcPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 8080
    }

    var body: some View {
        Group {
            if !connected {
                connectScreen
            } else {
                connectedScreen
            }
        }
        .onAppear {
            if !connected {
                bonjourBrowser.start()
            }
            UIApplication.shared.isIdleTimerDisabled = connected && (scenePhase == .active)
        }
        .onDisappear {
            bonjourBrowser.stop()
            releaseModifiersAndInputs()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: connected) { isConnected in
            UIApplication.shared.isIdleTimerDisabled = isConnected && (scenePhase == .active)
            if isConnected {
                bonjourBrowser.stop()
            } else {
                bonjourBrowser.start()
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                releaseModifiersAndInputs()
                UIApplication.shared.isIdleTimerDisabled = false
            } else if connected {
                UIApplication.shared.isIdleTimerDisabled = true
                videoRef?.handleForegroundResume()
                overlayRef?.handleForegroundResume()
            }
        }
    }

    // MARK: - Connect Screen

    private var connectScreen: some View {
        ScrollView {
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

                // Bonjour / mDNS Discovered PCs
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "bonjour")
                            .foregroundColor(.cyan)
                        Text("Helyi hálózaton talált PC-k")
                            .font(.subheadline.weight(.semibold))
                        if bonjourBrowser.isScanning {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Spacer()
                        Button {
                            bonjourBrowser.start()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .frame(maxWidth: 460)

                    if bonjourBrowser.discoveredPCs.isEmpty {
                        Text(bonjourBrowser.browseMessage ?? "Keresés a helyi hálózaton (_ipadtoll._tcp)...")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .frame(maxWidth: 460, alignment: .leading)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(bonjourBrowser.discoveredPCs) { pc in
                                    Button {
                                        pcHost = pc.host
                                        pcPort = String(pc.port)
                                        connectError = nil
                                    } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: "desktopcomputer")
                                                .foregroundColor(.cyan)
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(pc.name)
                                                    .font(.subheadline.weight(.semibold))
                                                    .foregroundColor(.primary)
                                                Text("\(pc.host):\(pc.port)")
                                                    .font(.caption.monospaced())
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10)
                                                .stroke(
                                                    pcHost == pc.host && pcPort == String(pc.port)
                                                        ? Color.cyan : Color.white.opacity(0.16),
                                                    lineWidth: 1.2
                                                )
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(maxWidth: 460)
                    }
                }
                .padding(12)
                .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                .frame(maxWidth: 484)

                // Manual IP, Port & PIN Entry
                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        TextField("PC IP cím (pl. 192.168.1.50)", text: $pcHost)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .frame(width: 240)
                            .onChange(of: pcHost) { _ in connectError = nil }

                        TextField("Port", text: $pcPort)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numberPad)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .frame(width: 84)
                            .onChange(of: pcPort) { _ in connectError = nil }

                        TextField("6 jegyű PIN", text: $pcPin)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numberPad)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .frame(width: 120)
                            .onChange(of: pcPin) { _ in connectError = nil }
                    }

                    if let err = connectError {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                            Text(err)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                    }
                }

                Button("Csatlakozás") {
                    validateAndConnect()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Connected Workspace Screen

    private var connectedScreen: some View {
        GeometryReader { geo in
            ZStack {
                NativeVideoRepresentable(
                    host: pcHost,
                    port: activePortInt,
                    pin: pcPin,
                    monitor: selectedMonitor,
                    fps: targetFps,
                    mbps: targetMbps,
                    showCursor: showPcCursor,
                    onViewReady: { videoRef = $0 },
                    onError: { err in statusText = err },
                    onAspect: { asp in
                        videoAspect = asp
                        overlayRef?.videoAspectRatio = asp
                    },
                    onTelemetry: { ms, fps, encoder in
                        latencyMs = ms
                        streamFps = fps
                        activeEncoder = encoder
                    },
                    onAuthFailure: { msg in
                        showHud = true
                        statusText = "Hibás PIN: \(msg)"
                        connectError = "Hibás PIN kód: \(msg)"
                    }
                )
                .scaleEffect(zoomScale, anchor: .center)
                .offset(panOffset)
                .ignoresSafeArea()

                // Native Apple Pencil Hover, Pressure & Multi-touch overlay
                PencilOverlayRepresentable(
                    host: pcHost,
                    port: activePortInt,
                    pin: pcPin,
                    monitorIndex: selectedMonitor,
                    videoAspect: videoAspect,
                    toolMode: toolMode,
                    pressureMode: pressureMode,
                    pressureGamma: pressureGamma,
                    allowFingerDraw: allowFingerDraw,
                    fingerGestureMode: fingerGestureMode,
                    doubleTapAction: doubleTapAction,
                    squeezeAction: squeezeAction,
                    onViewReady: { overlayRef = $0 },
                    onStatus: { statusText = $0 },
                    onMonitors: { list in
                        let updated = list.isEmpty ? ["0"] : list
                        monitors = updated
                        if selectedMonitor >= updated.count {
                            selectedMonitor = max(0, updated.count - 1)
                        }
                    },
                    onTransform: { z, p, animated in
                        if animated {
                            withAnimation(.easeOut(duration: 0.18)) {
                                zoomScale = z
                                panOffset = p
                            }
                        } else {
                            zoomScale = z
                            panOffset = p
                        }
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
                    },
                    onAuthFailure: { msg in
                        showHud = true
                        statusText = "Hibás PIN: \(msg)"
                        connectError = "Hibás PIN kód: \(msg)"
                    },
                    onHardwarePressureChanged: { supported in
                        hardwarePressureSupported = supported
                    }
                )
                .ignoresSafeArea()

                // Top HUD + optional Top-Docked ExpressKeys in a shared VStack to prevent collision
                VStack(spacing: 6) {
                    topHudBar

                    if showQuickKeys && menuDock == .top {
                        expressKeysBar(containerSize: geo.size)
                    }

                    Spacer()
                }
                .padding(.top, 8)
                .padding(.horizontal, 10)

                // Left / Right / Bottom ExpressKeys Bar
                if showQuickKeys && menuDock != .top {
                    let bar = expressKeysBar(containerSize: geo.size)
                    switch menuDock {
                    case .left:
                        HStack { bar.padding(.leading, 8); Spacer() }
                    case .right:
                        HStack { Spacer(); bar.padding(.trailing, 8) }
                    case .bottom:
                        VStack { Spacer(); bar.padding(.bottom, 10) }
                    case .top:
                        EmptyView()
                    }
                }
            }
        }
        .statusBarHidden(true)
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSettings) {
            settingsSheet
        }
    }

    private var topHudBar: some View {
        HStack(spacing: 8) {
            Button(showHud ? "HUD" : "HUD +") {
                showHud.toggle()
            }
            .buttonStyle(.bordered)
            .fixedSize()

            if showHud {
                Text(statusText)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())

                if latencyMs > 0 || streamFps > 0 {
                    let encSuffix = activeEncoder.isEmpty ? "" : " · \(activeEncoder)"
                    Text("\(latencyMs) ms · \(streamFps) FPS\(encSuffix)")
                        .font(.caption.monospaced().bold())
                        .lineLimit(1)
                        .foregroundColor(latencyMs < 25 ? .green : (latencyMs < 55 ? .yellow : .red))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.ultraThinMaterial, in: Capsule())
                        .fixedSize()
                }

                if zoomScale > 1.01 {
                    Button(String(format: "%.1fx ↺", zoomScale)) {
                        overlayRef?.resetZoom(animated: true)
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                }

                Picker("Monitor", selection: $selectedMonitor) {
                    ForEach(monitors.indices, id: \.self) { idx in
                        Text(monitors[idx]).tag(idx)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()

                Button {
                    showQuickKeys.toggle()
                } label: {
                    Label("Gombok", systemImage: "sidebar.left")
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Button {
                    showSettings = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Button("Kilépés", role: .destructive) {
                    disconnectAndResetSession()
                }
                .buttonStyle(.bordered)
                .fixedSize()
            }
            Spacer(minLength: 0)
        }
    }

    private func expressKeysBar(containerSize: CGSize) -> some View {
        let isHorizontal = (menuDock == .top || menuDock == .bottom)
        let maxScale: CGFloat
        if isHorizontal {
            maxScale = max(0.65, (containerSize.width - 24) / 530.0)
        } else {
            maxScale = max(0.65, (containerSize.height - 96) / 365.0)
        }
        let effectiveScale = min(CGFloat(menuScale), maxScale)

        return ExpressKeysBar(
            toolMode: $toolMode,
            blenderMode: $blenderMode,
            dockPosition: Binding(
                get: { MenuDockPosition(rawValue: menuDockRaw) ?? .left },
                set: { menuDockRaw = $0.rawValue }
            ),
            menuScale: Double(effectiveScale),
            shiftHeld: $shiftHeld,
            ctrlHeld: $ctrlHeld,
            altHeld: $altHeld,
            onKeyDown: { overlayRef?.sendKeyDown($0) },
            onKeyUp: { overlayRef?.sendKeyUp($0) },
            onKeyCombo: { overlayRef?.sendKeyCombo($0) },
            onModalAdjust: { overlayRef?.beginModalAdjust(vks: $0) },
            onWheel: { overlayRef?.sendWheel($0) }
        )
    }

    // MARK: - Settings Sheet

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Videó minőség") {
                    Picker("Képfrissítés (FPS)", selection: $targetFps) {
                        Text("30 FPS").tag(30)
                        Text("60 FPS").tag(60)
                        Text("120 FPS (ProMotion)").tag(120)
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Bitráta")
                            Spacer()
                            Text("\(targetMbps) Mbps")
                                .font(.caption.monospaced())
                                .foregroundColor(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(targetMbps) },
                                set: { targetMbps = Int($0.rounded()) }
                            ),
                            in: 10...50,
                            step: 5
                        )
                    }

                    Toggle("PC kurzor mutatása", isOn: $showPcCursor)

                    if !activeEncoder.isEmpty {
                        HStack {
                            Text("Aktív kódoló")
                            Spacer()
                            Text(activeEncoder)
                                .font(.caption.monospaced())
                                .foregroundColor(.cyan)
                        }
                    }
                }

                Section("Wacom Nyomásérzékelés") {
                    HStack {
                        Text("Hardveres nyomásérzékelés")
                        Spacer()
                        Label(
                            hardwarePressureSupported ? "Aktív" : "Nem támogatott (Fix 100%)",
                            systemImage: hardwarePressureSupported ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundColor(hardwarePressureSupported ? .green : .orange)
                    }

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

                    Text("Automatikus: csak Apple Pencil hardveres nyomást használ (ujjnál fix 100%). Mindig bekapcsolva: minden erőérzékeny érintésre alkalmazza a görbét.")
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

                Section("Aktív kézmozdulatok") {
                    if fingerGestureMode == .blenderViewport {
                        if allowFingerDraw {
                            Text("1 ujj húzás: Rajzolás / kattintás (Orbit az ExpressKeys gombbal)")
                        } else {
                            Text("1 ujj húzás: Blender Orbit (MMB)")
                        }
                        Text("2 ujj csípés: Blender Zoom (egérgörgő a csípés helyén)")
                        Text("3 ujj húzás: Blender Pan (Shift + MMB)")
                    } else {
                        Text("2 ujj csípés: Helyi képernyő nagyítás (1x–5x)")
                        Text("3 ujj húzás: Nagyított nézet mozgatása")
                    }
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

    // MARK: - Actions & Session Lifecycle

    private func validateAndConnect() {
        let trimmedHost = pcHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPort = pcPort.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPin = pcPin.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedHost.isEmpty else {
            connectError = "Add meg a Windows PC IP címét vagy gépnevét!"
            return
        }
        guard trimmedHost.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            connectError = "Az IP cím nem tartalmazhat szóközt!"
            return
        }
        guard let portNum = Int(trimmedPort), (1...65535).contains(portNum) else {
            connectError = "A portnak 1 és 65535 közötti számnak kell lennie!"
            return
        }
        guard URL(string: "ws://\(trimmedHost):\(portNum)") != nil else {
            connectError = "Érvénytelen PC cím formátum!"
            return
        }

        pcHost = trimmedHost
        pcPort = String(portNum)
        pcPin = trimmedPin
        connectError = nil

        zoomScale = 1.0
        panOffset = .zero
        latencyMs = 0
        streamFps = 0
        activeEncoder = ""
        statusText = "Csatlakozás..."
        connected = true
    }

    private func releaseModifiersAndInputs() {
        shiftHeld = false
        ctrlHeld = false
        altHeld = false
        overlayRef?.releaseAllInputs(sendToHost: true)
    }

    private func disconnectAndResetSession() {
        releaseModifiersAndInputs()
        zoomScale = 1.0
        panOffset = .zero
        latencyMs = 0
        streamFps = 0
        activeEncoder = ""
        statusText = "Nincs csatlakoztatva"
        toolMode = .pen
        showSettings = false
        overlayRef = nil
        videoRef = nil
        UIApplication.shared.isIdleTimerDisabled = false
        connected = false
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

/// Cancellation-safe momentary tool hold button using `@GestureState`.
private struct HoldModeButton: View {
    let title: String
    let icon: String
    let active: Bool
    let tint: Color
    let width: CGFloat
    let height: CGFloat
    let iconSize: CGFloat
    let fontSize: CGFloat
    let spacing: CGFloat
    let onChange: (Bool) -> Void

    @GestureState private var isPressing = false
    @State private var didEngage = false

    var body: some View {
        VStack(spacing: spacing) {
            Image(systemName: icon).font(.system(size: iconSize, weight: .semibold))
            Text(title)
                .font(.system(size: fontSize, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .foregroundColor(active ? .white : .white.opacity(0.85))
        .frame(width: width, height: height)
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
                .updating($isPressing) { _, state, _ in
                    state = true
                }
        )
        .onChange(of: isPressing) { pressing in
            if pressing {
                if !didEngage {
                    didEngage = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onChange(true)
                }
            } else if didEngage {
                didEngage = false
                onChange(false)
            }
        }
        .onDisappear {
            if didEngage {
                didEngage = false
                onChange(false)
            }
        }
    }
}

/// Cancellation-safe momentary modifier key hold button using `@GestureState`.
private struct HoldKeyButton: View {
    let title: String
    @Binding var held: Bool
    let vk: Int
    let width: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let onKeyDown: (Int) -> Void
    let onKeyUp: (Int) -> Void

    @GestureState private var isPressing = false

    var body: some View {
        Text(title)
            .font(.system(size: fontSize, weight: .bold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundColor(held ? .white : .white.opacity(0.88))
            .frame(width: width, height: height)
            .scaleEffect(held ? 0.92 : 1.0)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(held ? Color.blue.opacity(0.65) : Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(held ? Color.cyan : Color.white.opacity(0.12), lineWidth: held ? 1.8 : 1.0)
            )
            .shadow(color: held ? Color.blue.opacity(0.6) : .clear, radius: 6)
            .animation(.easeOut(duration: 0.08), value: held)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressing) { _, state, _ in
                        state = true
                    }
            )
            .onChange(of: isPressing) { pressing in
                if pressing {
                    if !held {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        held = true
                        onKeyDown(vk)
                    }
                } else if held {
                    held = false
                    onKeyUp(vk)
                }
            }
            .onDisappear {
                if held {
                    held = false
                    onKeyUp(vk)
                }
            }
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
    @State private var previousDrawToolMode: PenToolMode = .pen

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
                    .frame(width: 88 * s)

                    LazyVGrid(
                        columns: [
                            GridItem(.fixed(42 * s), spacing: 4 * s),
                            GridItem(.fixed(42 * s), spacing: 4 * s)
                        ],
                        spacing: 4 * s
                    ) {
                        modeButton(title: "Toll", icon: "pencil.tip", active: toolMode == .pen, tint: .cyan, width: 42 * s) {
                            toolMode = .pen
                            previousDrawToolMode = .pen
                        }
                        modeButton(title: "Radír", icon: "eraser.fill", active: toolMode == .eraser, tint: .pink, width: 42 * s) {
                            let next: PenToolMode = (toolMode == .eraser) ? .pen : .eraser
                            toolMode = next
                            previousDrawToolMode = next
                        }
                        holdModeButton(title: "Orbit", icon: "rotate.3d", active: toolMode == .middleMouse, tint: .yellow, width: 42 * s) { down in
                            applyHoldToolMode(.middleMouse, down: down)
                        }
                        holdModeButton(title: "Jobb", icon: "computermouse.fill", active: toolMode == .rightMouse, tint: .orange, width: 42 * s) { down in
                            applyHoldToolMode(.rightMouse, down: down)
                        }
                    }
                    .frame(width: 88 * s)

                    HStack(spacing: 3 * s) {
                        holdKeyButton(title: "Shf", held: $shiftHeld, vk: 0x10, width: 28 * s)
                        holdKeyButton(title: "Ctrl", held: $ctrlHeld, vk: 0x11, width: 28 * s)
                        holdKeyButton(title: "Alt", held: $altHeld, vk: 0x12, width: 26 * s)
                    }
                    .frame(width: 88 * s)

                    Divider().frame(width: 80 * s)

                    LazyVGrid(
                        columns: [
                            GridItem(.fixed(42 * s), spacing: 4 * s),
                            GridItem(.fixed(42 * s), spacing: 4 * s)
                        ],
                        spacing: 4 * s
                    ) {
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
        .onChange(of: toolMode) { newMode in
            if newMode == .pen || newMode == .eraser {
                previousDrawToolMode = newMode
            }
        }
    }

    private func applyHoldToolMode(_ holdMode: PenToolMode, down: Bool) {
        if down {
            if toolMode == .pen || toolMode == .eraser {
                previousDrawToolMode = toolMode
            }
            toolMode = holdMode
        } else if toolMode == holdMode {
            toolMode = previousDrawToolMode
        }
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
                .font(.system(size: 11 * s, weight: .semibold))
                .frame(width: 28 * s, height: 24 * s)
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
            HStack(spacing: 2 * s) {
                Text(blenderMode.rawValue)
                    .font(.system(size: 10 * s, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7 * s, weight: .bold))
            }
            .frame(width: 56 * s, height: 24 * s)
            .foregroundColor(.orange)
            .background(Color.orange.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.orange.opacity(0.85), lineWidth: 1.2))
        }
    }

    @ViewBuilder
    private var toolModeButtons: some View {
        modeButton(title: "Toll", icon: "pencil.tip", active: toolMode == .pen, tint: .cyan, width: 46 * s) {
            toolMode = .pen
            previousDrawToolMode = .pen
        }
        modeButton(title: "Radír", icon: "eraser.fill", active: toolMode == .eraser, tint: .pink, width: 46 * s) {
            let next: PenToolMode = (toolMode == .eraser) ? .pen : .eraser
            toolMode = next
            previousDrawToolMode = next
        }
        holdModeButton(title: "Orbit", icon: "rotate.3d", active: toolMode == .middleMouse, tint: .yellow, width: 46 * s) { down in
            applyHoldToolMode(.middleMouse, down: down)
        }
        holdModeButton(title: "Jobb", icon: "computermouse.fill", active: toolMode == .rightMouse, tint: .orange, width: 46 * s) { down in
            applyHoldToolMode(.rightMouse, down: down)
        }
    }

    @ViewBuilder
    private var modifierButtons: some View {
        holdKeyButton(title: "Shift", held: $shiftHeld, vk: 0x10, width: 40 * s)
        holdKeyButton(title: "Ctrl", held: $ctrlHeld, vk: 0x11, width: 38 * s)
        holdKeyButton(title: "Alt", held: $altHeld, vk: 0x12, width: 34 * s)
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

    private func modeButton(
        title: String,
        icon: String,
        active: Bool,
        tint: Color,
        width: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            haptic()
            action()
        } label: {
            VStack(spacing: 2 * s) {
                Image(systemName: icon).font(.system(size: 13 * s, weight: .semibold))
                Text(title)
                    .font(.system(size: 10 * s, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundColor(active ? .white : .white.opacity(0.82))
            .frame(width: width, height: 36 * s)
        }
        .buttonStyle(ExpressTapButtonStyle(active: active, tint: tint))
    }

    private func holdModeButton(
        title: String,
        icon: String,
        active: Bool,
        tint: Color,
        width: CGFloat,
        onChange: @escaping (Bool) -> Void
    ) -> some View {
        HoldModeButton(
            title: title,
            icon: icon,
            active: active,
            tint: tint,
            width: width,
            height: 36 * s,
            iconSize: 13 * s,
            fontSize: 10 * s,
            spacing: 2 * s,
            onChange: onChange
        )
    }

    private func holdKeyButton(
        title: String,
        held: Binding<Bool>,
        vk: Int,
        width: CGFloat
    ) -> some View {
        HoldKeyButton(
            title: title,
            held: held,
            vk: vk,
            width: width,
            height: 28 * s,
            fontSize: 10 * s,
            onKeyDown: onKeyDown,
            onKeyUp: onKeyUp
        )
    }

    private func tapButton(
        _ title: String,
        id: String,
        width: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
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
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(.white)
                .frame(width: width, height: 28 * s)
        }
        .buttonStyle(ExpressTapButtonStyle(active: isRecent, tint: .cyan))
    }
}

struct PencilOverlayRepresentable: UIViewRepresentable {
    let host: String
    let port: Int
    let pin: String
    let monitorIndex: Int
    let videoAspect: CGFloat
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
    let onTransform: (CGFloat, CGSize, Bool) -> Void
    let onDoubleTap: (PencilDoubleTapAction) -> Void
    let onSqueeze: (PencilSqueezeAction) -> Void
    let onAuthFailure: (String) -> Void
    let onHardwarePressureChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PencilOverlayView {
        let v = PencilOverlayView()
        applyProperties(to: v)
        v.updateConnection(host: host, port: port, pin: pin)
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateUIView(_ uiView: PencilOverlayView, context: Context) {
        applyProperties(to: uiView)
        uiView.updateConnection(host: host, port: port, pin: pin)
    }

    private func applyProperties(to view: PencilOverlayView) {
        view.onStatusChange = onStatus
        view.onMonitorsReceived = onMonitors
        view.onTransformChange = onTransform
        view.onDoubleTapAction = onDoubleTap
        view.onSqueezeAction = onSqueeze
        view.onAuthFailure = onAuthFailure
        view.onHardwarePressureChanged = onHardwarePressureChanged
        view.monitorIndex = monitorIndex
        view.videoAspectRatio = videoAspect
        view.toolMode = toolMode
        view.pressureMode = pressureMode
        view.pressureGamma = pressureGamma
        view.allowFingerDraw = allowFingerDraw
        view.fingerGestureMode = fingerGestureMode
        view.doubleTapAction = doubleTapAction
        view.squeezeAction = squeezeAction
    }

    static func dismantleUIView(_ uiView: PencilOverlayView, coordinator: ()) {
        uiView.disconnect()
    }
}
