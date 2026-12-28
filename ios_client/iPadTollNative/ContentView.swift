import SwiftUI
import UIKit

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("pcHost") private var pcHost: String = "192.168.1.50"
    @AppStorage("pcPort") private var pcPort: String = "8080"
    @AppStorage("pcPin") private var pcPin: String = ""
    @AppStorage("pcFingerprint") private var pcFingerprint: String = ""
    @AppStorage("pcUseTLS") private var pcUseTLS: Bool = true
    @AppStorage("menuDockRaw") private var menuDockRaw: String = MenuDockPosition.left.rawValue
    @AppStorage("menuScale") private var menuScale: Double = 1.15

    // In-app Video Quality Settings
    @AppStorage("streamFps") private var targetFps: Int = 60
    @AppStorage("streamMbps") private var targetMbps: Int = 30
    @AppStorage("showPcCursor") private var showPcCursor: Bool = false
    @AppStorage("videoCodecRaw") private var videoCodecRaw: String = VideoCodecChoice.auto.rawValue
    @AppStorage("qualityPresetRaw") private var qualityPresetRaw: String = QualityPreset.balanced.rawValue
    @AppStorage("pcDisplayFill") private var autoIpadFill: Bool = false

    // App Profile & Input Preferences
    @AppStorage("appProfileRaw") private var appProfileRaw: String = AppProfile.blender.rawValue
    @AppStorage("blenderModeRaw") private var blenderModeRaw: String = BlenderWorkspaceMode.sculpt.rawValue
    @AppStorage("pressureModeRaw") private var pressureModeRaw: String = PressureMode.auto.rawValue
    @AppStorage("allowFingerDraw") private var allowFingerDraw: Bool = false
    @AppStorage("fingerGestureRaw") private var fingerGestureRaw: String = FingerGestureMode.blenderViewport.rawValue
    @AppStorage("doubleTapRaw") private var doubleTapRaw: String = PencilDoubleTapAction.toggleEraser.rawValue
    @AppStorage("squeezeRaw") private var squeezeRaw: String = PencilSqueezeAction.pieMenu.rawValue

    @StateObject private var bonjourBrowser = BonjourPCBrowser()
    @StateObject private var usbManager = UsbListenerManager()
    @StateObject private var savedPCStore = SavedPCStore()
    @StateObject private var expressKeyStore = ExpressKeyStore()
    @StateObject private var profileStore = ProfileStore()

    @State private var connected = false
    @State private var activeTransport: ConnectionTransport = .wifi
    @State private var activeToken: String = ""
    @State private var connectError: String? = nil
    @State private var showQRScanner = false

    @State private var videoAspect: CGFloat = 16.0 / 9.0
    @State private var statusText = "Nincs csatlakoztatva"
    @State private var telemetry = StreamTelemetry()
    @State private var diagnosticNotice: DiagnosticNotice? = nil
    @State private var monitors: [String] = ["0"]
    @State private var selectedMonitor = 0
    @State private var cropRect: CropRect = .full
    @State private var stageSize: CGSize = UIScreen.main.bounds.size
    @State private var virtualDisplayActive = false
    @State private var userLockedCrop = false

    @State private var showHud = false
    @State private var showQuickKeys = true
    @State private var zenMode = false
    @State private var fingerLocked = false
    @State private var showSettings = false
    @State private var settingsSheetLocked = false
    @State private var showNumpad = false
    @State private var showPieMenu = false
    @State private var pieMenuOrigin: CGPoint = .zero
    @State private var showCropOverlay = false
    @State private var showKeyEditor = false
    @State private var newProfileName = ""
    @State private var copyKeysOnCreate = true
    @State private var profileNotice: String? = nil
    @State private var renameProfileText = ""
    @State private var profilePendingDelete: CustomAppProfile? = nil
    @State private var hardwarePressureSupported = true
    @State private var pressureCurve: PressureCurveConfig = PressureCurveConfig.load()

    @State private var toolMode: PenToolMode = .pen
    @State private var zoomScale: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var overlayRef: PencilOverlayView?
    @State private var videoRef: NativeH264View?

    // Momentary modifier states
    @State private var shiftHeld = false
    @State private var ctrlHeld = false
    @State private var altHeld = false

    private var videoCodec: VideoCodecChoice { VideoCodecChoice(rawValue: videoCodecRaw) ?? .auto }
    private var qualityPreset: QualityPreset { QualityPreset(rawValue: qualityPresetRaw) ?? .balanced }
    private var resolvedProfileId: String {
        profileStore.isKnown(appProfileRaw) ? appProfileRaw : AppProfile.blender.rawValue
    }
    private var activeProfileTitle: String {
        if resolvedProfileId == AppProfile.blender.rawValue {
            return "Blender · \(blenderMode.rawValue)"
        }
        return profileStore.displayName(for: resolvedProfileId)
    }
    private var isCustomProfileSelected: Bool {
        profileStore.contains(resolvedProfileId)
    }
    private var blenderMode: BlenderWorkspaceMode { BlenderWorkspaceMode(rawValue: blenderModeRaw) ?? .sculpt }
    private var pressureMode: PressureMode { PressureMode(rawValue: pressureModeRaw) ?? .auto }
    private var fingerGestureMode: FingerGestureMode {
        if fingerGestureRaw == "Blender (1 ujj Orbit, 2 ujj Zoom, 3 ujj Pan)" {
            return .blenderViewport
        }
        return FingerGestureMode(rawValue: fingerGestureRaw) ?? .blenderViewport
    }
    private var doubleTapAction: PencilDoubleTapAction { PencilDoubleTapAction(rawValue: doubleTapRaw) ?? .toggleEraser }
    private var squeezeAction: PencilSqueezeAction { PencilSqueezeAction(rawValue: squeezeRaw) ?? .pieMenu }
    private var menuDock: MenuDockPosition { MenuDockPosition(rawValue: menuDockRaw) ?? .left }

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
            if !profileStore.isKnown(appProfileRaw) {
                appProfileRaw = AppProfile.blender.rawValue
            }
            if fingerGestureRaw == "Blender (1 ujj Orbit, 2 ujj Zoom, 3 ujj Pan)" {
                fingerGestureRaw = FingerGestureMode.blenderViewport.rawValue
            }
            configureUsbCallbacks()
            usbManager.startListening()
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
        .sheet(isPresented: $showQRScanner) {
            QRScannerSheet(
                onPaired: { payload in
                    showQRScanner = false
                    applyQRPairing(payload)
                },
                onCancel: {
                    showQRScanner = false
                }
            )
        }
    }

    private func configureUsbCallbacks() {
        usbManager.onUsbStateChanged = { isUsb in
            if isUsb {
                // A kábel csak felajánlja az USB-C módot. A csatlakozóképernyőn
                // a webcím melletti gombbal lehet belépni, Wi-Fi közben nem váltunk át magunktól.
                if !connected {
                    connectError = nil
                }
            } else if connected && activeTransport == .usb {
                disconnectAndResetSession()
                statusText = "USB-C bontva"
            }
        }
        usbManager.onBinaryFrame = { data in
            guard connected, activeTransport == .usb else { return }
            videoRef?.ingestExternalBinaryPacket(data)
        }
        usbManager.onTextMessage = { text in
            guard connected, activeTransport == .usb else { return }
            videoRef?.ingestExternalControlMessage(text)
            overlayRef?.ingestExternalControlMessage(text)
        }
    }

    // MARK: - Connect Screen

    private var connectScreen: some View {
        ScrollView {
            VStack(spacing: 18) {
                Image(systemName: "applepencil.gen2")
                    .font(.system(size: 44))
                    .foregroundColor(.cyan)

                Text("iPad Toll v2.1.1 — Wacom / Astropad Mód")
                    .font(.title.bold())

                Text("TLS 1.3 QR Párosítás · USB-C (<1 ms) · HEVC/H.264 · 240Hz Bináris Toll · Pie Menü · Numpad")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                // Prominent QR Code Pairing Button
                Button {
                    showQRScanner = true
                } label: {
                    Label("QR-kód beolvasása (TLS 1.3 párosítás)", systemImage: "qrcode.viewfinder")
                        .font(.headline)
                        .frame(maxWidth: 440)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(.cyan)
                .controlSize(.large)

                // Saved PCs (1-tap reconnect with stored token)
                if !savedPCStore.savedPCs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: "bookmark.fill")
                                .foregroundColor(.cyan)
                            Text("Mentett PC-k (1 koppintásos újracsatlakozás)")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(savedPCStore.savedPCs) { pc in
                                    HStack(spacing: 8) {
                                        Button {
                                            connectToSavedPC(pc)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: pc.useTLS ? "lock.shield.fill" : "desktopcomputer")
                                                    .foregroundColor(pc.useTLS ? .green : .cyan)
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(pc.name)
                                                        .font(.subheadline.weight(.semibold))
                                                        .foregroundColor(.primary)
                                                    Text("\(pc.host):\(pc.port)" + (pc.token.isEmpty ? "" : " · Mentett"))
                                                        .font(.caption2.monospaced())
                                                        .foregroundColor(.secondary)
                                                }
                                            }
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            savedPCStore.remove(pc)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                                    )
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: 484)
                }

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
                                        if pcUseTLS && TLSPinning.normalize(pcFingerprint).isEmpty {
                                            connectError = "TLS 1.3 párosításhoz olvasd be a Windows QR-kódját!"
                                        } else {
                                            connectError = nil
                                        }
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

                // Manual IP, Port, PIN & TLS Entry
                VStack(spacing: 10) {
                    HStack(alignment: .center, spacing: 10) {
                        TextField("PC webcím / IP (pl. 192.168.1.50)", text: $pcHost)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .frame(minWidth: 180, maxWidth: 230)
                            .onChange(of: pcHost) { _ in connectError = nil }

                        TextField("Port", text: $pcPort)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numberPad)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .frame(width: 72)
                            .onChange(of: pcPort) { _ in connectError = nil }

                        TextField("6 jegyű PIN", text: $pcPin)
                            .textFieldStyle(.roundedBorder)
                            .keyboardType(.numberPad)
                            .autocorrectionDisabled(true)
                            .textInputAutocapitalization(.never)
                            .frame(width: 108)
                            .onChange(of: pcPin) { _ in connectError = nil }

                        usbAddressButton
                    }

                    HStack(spacing: 12) {
                        Toggle("TLS 1.3 titkosítás (wss://)", isOn: $pcUseTLS)
                            .toggleStyle(.switch)
                            .font(.caption)
                            .frame(maxWidth: 260)

                        if pcUseTLS {
                            Text(pcFingerprint.isEmpty ? "Nincs ujjlenyomat (olvass QR-t)" : "SHA-256: \(pcFingerprint.prefix(12))…")
                                .font(.caption2.monospaced())
                                .foregroundColor(pcFingerprint.isEmpty ? .orange : .green)
                        }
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
                .frame(maxWidth: 620)

                usbConnectCard

                Button("Csatlakozás") {
                    validateAndConnectWifi()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }

    private var usbAddressButton: some View {
        Button {
            connectOverUsb()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "cable.connector.horizontal")
                Text("USB-C")
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                (usbManager.isUsbConnected ? Color.green : Color.cyan).opacity(usbManager.isUsbConnected ? 0.9 : 0.55),
                in: RoundedRectangle(cornerRadius: 8)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("USB-C csatlakozás")
    }

    private var usbConnectCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "cable.connector.horizontal")
                    .foregroundColor(usbManager.isUsbConnected ? .green : .cyan)
                Text("USB-C a webcím mellett")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(usbStatusLabel)
                    .font(.caption.monospaced())
                    .foregroundColor(usbManager.isUsbConnected ? .green : .secondary)
            }

            Text("1. A PC-n fusson az iPadTollPortable.exe, és legyen telepítve az Apple Devices vagy az iTunes.")
            Text("2. Dugd össze az iPadet és a PC-t USB-C kábellel.")
            Text("3. Az iPaden fogadd el: „Megbízol ebben a számítógépben?”")
            Text("4. A webcím mellett koppints az USB-C gombra. PIN és Wi-Fi nem kell.")
        }
        .font(.caption)
        .foregroundColor(.secondary)
        .padding(12)
        .frame(maxWidth: 620, alignment: .leading)
        .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
    }

    private var usbStatusLabel: String {
        if usbManager.isUsbConnected { return "Csatlakozva" }
        if let err = usbManager.listenError { return err }
        if usbManager.isListening { return "Kábelre vár" }
        return "Indítás..."
    }

    // MARK: - Connected Workspace Screen

    private var connectedScreen: some View {
        GeometryReader { geo in
            ZStack {
                NativeVideoRepresentable(
                    transport: activeTransport,
                    host: pcHost,
                    port: activePortInt,
                    pin: pcPin,
                    token: activeToken,
                    deviceId: savedPCStore.deviceId,
                    fingerprint: pcFingerprint,
                    useTLS: pcUseTLS,
                    monitor: selectedMonitor,
                    fps: targetFps,
                    mbps: targetMbps,
                    showCursor: showPcCursor,
                    codec: videoCodec,
                    preset: qualityPreset,
                    crop: cropRect,
                    fillsScreen: autoIpadFill,
                    usbManager: usbManager,
                    onViewReady: { videoRef = $0 },
                    onError: { err in statusText = err },
                    onAspect: { asp in
                        videoAspect = asp
                        overlayRef?.videoAspectRatio = asp
                        overlayRef?.videoFillsScreen = autoIpadFill
                    },
                    onTelemetry: { t in
                        telemetry = t
                    },
                    onAuthFailure: { msg in
                        zenMode = false
                        showHud = true
                        statusText = "Hibás PIN / TLS: \(msg)"
                        connectError = "Hitelesítési hiba: \(msg)"
                        savedPCStore.clearToken(host: pcHost, port: activePortInt)
                        activeToken = ""
                    },
                    onTokenReceived: { tok in
                        activeToken = tok
                        savedPCStore.updateToken(host: pcHost, port: activePortInt, token: tok)
                    },
                    onDiagnostic: { notice in
                        diagnosticNotice = notice
                    },
                    onVirtualDisplay: { enabled, monitor, mons, msg in
                        handleVirtualDisplay(enabled: enabled, monitor: monitor, monitors: mons, message: msg)
                    }
                )
                .scaleEffect(zoomScale, anchor: .center)
                .offset(panOffset)
                .ignoresSafeArea()
                .onAppear {
                    stageSize = geo.size
                    applyIpadFillIfNeeded()
                }
                .onChange(of: geo.size) { newSize in
                    stageSize = newSize
                    applyIpadFillIfNeeded()
                }
                .onChange(of: selectedMonitor) { _ in
                    applyIpadFillIfNeeded()
                }

                // Native Apple Pencil Hover, 240Hz Binary Pen & Multi-touch overlay
                PencilOverlayRepresentable(
                    transport: activeTransport,
                    host: pcHost,
                    port: activePortInt,
                    pin: pcPin,
                    token: activeToken,
                    deviceId: savedPCStore.deviceId,
                    fingerprint: pcFingerprint,
                    useTLS: pcUseTLS,
                    monitorIndex: selectedMonitor,
                    videoAspect: videoAspect,
                    videoFillsScreen: autoIpadFill,
                    toolMode: toolMode,
                    pressureMode: pressureMode,
                    pressureCurve: pressureCurve,
                    allowFingerDraw: allowFingerDraw,
                    fingerLocked: fingerLocked,
                    fingerGestureMode: fingerGestureMode,
                    doubleTapAction: doubleTapAction,
                    squeezeAction: squeezeAction,
                    usbManager: usbManager,
                    onViewReady: { overlayRef = $0 },
                    onStatus: { statusText = $0 },
                    onMonitors: { list in
                        let updated = list.isEmpty ? ["0"] : list
                        monitors = updated
                        if selectedMonitor >= updated.count {
                            selectedMonitor = max(0, updated.count - 1)
                        }
                        applyIpadFillIfNeeded()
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
                        handleDoubleTap(action, containerSize: geo.size)
                    },
                    onSqueeze: { action in
                        handleSqueeze(action, containerSize: geo.size)
                    },
                    onAuthFailure: { msg in
                        zenMode = false
                        showHud = true
                        statusText = "Hibás PIN / TLS: \(msg)"
                        connectError = "Hitelesítési hiba: \(msg)"
                        savedPCStore.clearToken(host: pcHost, port: activePortInt)
                        activeToken = ""
                    },
                    onTokenReceived: { tok in
                        activeToken = tok
                        savedPCStore.updateToken(host: pcHost, port: activePortInt, token: tok)
                    },
                    onDiagnostic: { notice in
                        diagnosticNotice = notice
                    },
                    onHardwarePressureChanged: { supported in
                        hardwarePressureSupported = supported
                    }
                )
                .ignoresSafeArea()

                // Zen Mode restore pill OR Full HUD + Diagnostic + Top ExpressKeys
                if zenMode {
                    VStack {
                        HStack {
                            Button {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    zenMode = false
                                }
                            } label: {
                                Label("Zen ki", systemImage: "eye")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(.ultraThinMaterial, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .opacity(0.65)
                            Spacer()
                        }
                        .padding(10)
                        Spacer()
                    }
                } else {
                    VStack(spacing: 6) {
                        if showHud {
                            topHudBar
                        } else {
                            HStack {
                                Button {
                                    showHud = true
                                } label: {
                                    Label("HUD", systemImage: "menubar.rectangle")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(.ultraThinMaterial, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .opacity(0.72)
                                Spacer()
                            }
                        }

                        if let diag = diagnosticNotice {
                            diagnosticBanner(diag)
                        }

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

                // Floating Blender Numpad & Unicode Keyboard
                if showNumpad {
                    FloatingNumpadView(
                        onKeyCombo: { overlayRef?.sendKeyCombo($0) },
                        onSendUnicodeText: { overlayRef?.sendTextInput($0) },
                        onClose: { showNumpad = false }
                    )
                }

                // 8-Slice Radial Pie Menu
                if showPieMenu {
                    RadialPieMenuView(
                        center: pieMenuOrigin,
                        containerSize: geo.size,
                        onSelect: { item in
                            showPieMenu = false
                            executePieMenuItem(item)
                        },
                        onDismiss: {
                            showPieMenu = false
                        }
                    )
                }

                // Interactive Region Crop ("Csak vászon") Overlay
                if showCropOverlay {
                    RegionCropOverlayView(
                        initialCrop: cropRect,
                        onApply: { nextCrop in
                            userLockedCrop = true
                            cropRect = nextCrop
                            showCropOverlay = false
                        },
                        onResetFull: {
                            showFullComputerDisplay()
                            showCropOverlay = false
                        },
                        onCancel: {
                            showCropOverlay = false
                        }
                    )
                }
            }
        }
        .ignoresSafeArea()
        .statusBarHidden(true)
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showSettings) {
            settingsSheet
                .interactiveDismissDisabled(settingsSheetLocked)
        }
        .sheet(isPresented: $showKeyEditor) {
            ExpressKeyEditorSheet(
                profileId: resolvedProfileId,
                profileTitle: activeProfileTitle,
                blenderMode: blenderMode,
                store: expressKeyStore,
                onClose: { showKeyEditor = false }
            )
        }
    }

    private var topHudBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
            Button("HUD") {
                showHud = false
            }
            .buttonStyle(.bordered)
            .fixedSize()

            if showHud {
                // Transport badge (green USB-C or Wi-Fi/TLS)
                HStack(spacing: 4) {
                    Image(systemName: activeTransport == .usb ? "cable.connector.horizontal" : (pcUseTLS ? "lock.fill" : "wifi"))
                    Text(activeTransport == .usb ? "USB-C" : (pcUseTLS ? "Wi-Fi TLS" : "Wi-Fi"))
                }
                .font(.caption2.monospaced().bold())
                .foregroundColor(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    (activeTransport == .usb ? Color.green : (pcUseTLS ? Color.cyan : Color.orange)).opacity(0.75),
                    in: Capsule()
                )
                .fixedSize()

                Text(statusText)
                    .font(.caption.monospaced())
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())

                if telemetry.latencyMs > 0 || telemetry.fps > 0 {
                    let codecPart = telemetry.codec.isEmpty ? telemetry.encoder : telemetry.codec.uppercased()
                    let mbpsPart = telemetry.bitrateMbps > 0 ? String(format: " · %.0fM", telemetry.bitrateMbps) : ""
                    let suffix = codecPart.isEmpty ? mbpsPart : " · \(codecPart)\(mbpsPart)"
                    Text("\(telemetry.latencyMs) ms · \(telemetry.fps) FPS\(suffix)")
                        .font(.caption.monospaced().bold())
                        .lineLimit(1)
                        .foregroundColor(telemetry.latencyMs < 20 ? .green : (telemetry.latencyMs < 50 ? .yellow : .red))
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

                if !cropRect.isFull {
                    Button("Teljes ↺") {
                        showFullComputerDisplay()
                    }
                    .buttonStyle(.bordered)
                    .tint(.cyan)
                    .fixedSize()
                }

                Button {
                    toggleVirtualDisplay()
                } label: {
                    Image(systemName: virtualDisplayActive ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle")
                }
                .buttonStyle(.bordered)
                .tint(virtualDisplayActive ? .cyan : .primary)
                .fixedSize()

                Picker("Monitor", selection: $selectedMonitor) {
                    ForEach(monitors.indices, id: \.self) { idx in
                        Text(monitors[idx]).tag(idx)
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()

                // 1-Tap Finger Lock ("Csak Pencil")
                Button {
                    fingerLocked.toggle()
                } label: {
                    Image(systemName: fingerLocked ? "hand.raised.slash.fill" : "hand.raised")
                }
                .buttonStyle(.bordered)
                .tint(fingerLocked ? .orange : .primary)
                .fixedSize()

                // Pie Menu quick trigger
                Button {
                    openPieMenu(containerSize: UIScreen.main.bounds.size)
                } label: {
                    Image(systemName: "circle.grid.cross")
                }
                .buttonStyle(.bordered)
                .fixedSize()

                // Floating Numpad toggle
                Button {
                    showNumpad.toggle()
                } label: {
                    Image(systemName: "number.square")
                }
                .buttonStyle(.bordered)
                .tint(showNumpad ? .cyan : .primary)
                .fixedSize()

                // Region Crop ("Csak vászon")
                Button {
                    showCropOverlay = true
                } label: {
                    Image(systemName: "crop")
                }
                .buttonStyle(.bordered)
                .tint(cropRect.isFull ? .primary : .cyan)
                .fixedSize()

                // Zen Mode
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        zenMode = true
                    }
                } label: {
                    Image(systemName: "eye.slash")
                }
                .buttonStyle(.bordered)
                .fixedSize()

                Button {
                    showQuickKeys.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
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
        }
        }
        .background(Color.clear)
    }

    private func diagnosticBanner(_ notice: DiagnosticNotice) -> some View {
        let tint: Color = (notice.code == "uipi_blocked" || notice.code == "firewall_hint") ? .orange : .cyan
        return HStack(spacing: 10) {
            Image(systemName: notice.code == "info" ? "info.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundColor(tint)
            Text(notice.message)
                .font(.caption.weight(.medium))
                .foregroundColor(.white)
                .lineLimit(2)
            Spacer()
            Button {
                diagnosticNotice = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.white.opacity(0.75))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(tint.opacity(0.28), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(tint.opacity(0.75), lineWidth: 1))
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
            profileId: Binding(
                get: { resolvedProfileId },
                set: { appProfileRaw = $0 }
            ),
            customProfiles: profileStore.profiles,
            blenderMode: Binding(
                get: { blenderMode },
                set: { blenderModeRaw = $0.rawValue }
            ),
            dockPosition: Binding(
                get: { menuDock },
                set: { menuDockRaw = $0.rawValue }
            ),
            customKeys: expressKeyStore.keys(forProfileId: resolvedProfileId, blenderMode: blenderMode),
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
                Section("Videó minőség & Kódoló") {
                    Picker("Minőség preset", selection: $qualityPresetRaw) {
                        ForEach(QualityPreset.allCases) { p in
                            Text(p.displayName).tag(p.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Kodek", selection: $videoCodecRaw) {
                        ForEach(VideoCodecChoice.allCases) { c in
                            Text(c.displayName).tag(c.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)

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

                    if !telemetry.encoder.isEmpty || !telemetry.codec.isEmpty {
                        HStack {
                            Text("Aktív kódoló")
                            Spacer()
                            Text("\(telemetry.codec.uppercased()) · \(telemetry.encoder)")
                                .font(.caption.monospaced())
                                .foregroundColor(.cyan)
                        }
                    }
                }

                Section("Vászon kivágás & Virtuális 2. kijelző") {
                    Toggle("Kitöltés, fekete csík nélkül (a szélek levágódnak)", isOn: $autoIpadFill)
                        .onChange(of: autoIpadFill) { enabled in
                            userLockedCrop = false
                            if enabled {
                                applyIpadFillIfNeeded()
                            } else {
                                cropRect = .full
                            }
                        }

                    HStack {
                        Button("Csak vászon kiválasztása") {
                            showSettings = false
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                                showCropOverlay = true
                            }
                        }
                        Spacer()
                        if !cropRect.isFull || autoIpadFill {
                            Button("Teljes képernyő") {
                                showFullComputerDisplay()
                            }
                            .foregroundColor(.orange)
                        }
                    }

                    Button(virtualDisplayActive ? "Virtuális iPad kijelző kikapcsolása" : "Virtuális iPad kijelző bekapcsolása") {
                        toggleVirtualDisplay()
                    }

                    Text("A host először a Windows második kijelzőjét használja, ha van. Egyébként megnyit egy iPad felbontású vásznat, amit az iPad önálló rajzmonitorként kap. Húzd a Blender ablakát erre a vászonra.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("Wacom Nyomásgörbe & Élő Tesztpad") {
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
                        PressureCurveEditorView(curve: $pressureCurve) { locked in
                            settingsSheetLocked = locked
                        }
                    }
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
                }

                Section("Ujjmozdulatok & Tenyérvédelem") {
                    Toggle("Ujj-zár (csak Apple Pencil)", isOn: $fingerLocked)
                    Toggle("Rajzolás / kattintás ujjal és Pencillel is", isOn: $allowFingerDraw)
                    Picker("Ujj gesztusok", selection: $fingerGestureRaw) {
                        ForEach(FingerGestureMode.allCases) { g in
                            Text(g.rawValue).tag(g.rawValue)
                        }
                    }
                    Text("A 300 ms-os tenyérvédelem automatikusan elnyomja a véletlen ujjgesztusokat az Apple Pencil felemelése után.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Section("App profil & ExpressKeys") {
                    Picker("Alkalmazás profil", selection: $appProfileRaw) {
                        ForEach(AppProfile.allCases) { p in
                            Text(p.rawValue).tag(p.rawValue)
                        }
                        ForEach(profileStore.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }

                    TextField("Új egyedi profil neve", text: $newProfileName)
                    Toggle("Aktuális gombok másolása", isOn: $copyKeysOnCreate)
                    Button("Egyedi profil készítése") {
                        createCustomProfile()
                    }
                    if let profileNotice {
                        Text(profileNotice)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }

                    if isCustomProfileSelected {
                        TextField("Profil átnevezése", text: $renameProfileText)
                        Button("Név mentése") {
                            renameSelectedCustomProfile()
                        }
                        Button("Egyedi profil törlése", role: .destructive) {
                            profilePendingDelete = profileStore.profiles.first { $0.id == resolvedProfileId }
                        }
                    }

                    Button {
                        showSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                            showKeyEditor = true
                        }
                    } label: {
                        Label("ExpressKeys gombok testreszabása...", systemImage: "slider.horizontal.below.rectangle")
                    }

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
                        Text("2 ujj húzás: Blender Pan (Shift + MMB)")
                    } else {
                        Text("2 ujj csípés: Helyi képernyő nagyítás (1x–5x)")
                        Text("2 ujj húzás: Nagyított nézet mozgatása")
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
            .onAppear {
                renameProfileText = profileStore.displayName(for: resolvedProfileId)
            }
            .onChange(of: appProfileRaw) { _ in
                renameProfileText = profileStore.displayName(for: resolvedProfileId)
            }
            .alert("Egyedi profil törlése", isPresented: Binding(
                get: { profilePendingDelete != nil },
                set: { if !$0 { profilePendingDelete = nil } }
            )) {
                Button("Törlés", role: .destructive) {
                    if let profile = profilePendingDelete {
                        deleteCustomProfile(profile)
                    }
                    profilePendingDelete = nil
                }
                Button("Mégse", role: .cancel) {
                    profilePendingDelete = nil
                }
            } message: {
                Text(profilePendingDelete.map { "A(z) \($0.name) profil és a hozzá tartozó gombok törlődnek." } ?? "")
            }
        }
    }

    private func createCustomProfile() {
        switch profileStore.create(name: newProfileName) {
        case .failure(let error):
            profileNotice = error.message
        case .success(let profile):
            if copyKeysOnCreate {
                let sourceId = resolvedProfileId
                let keys = expressKeyStore.keys(forProfileId: sourceId, blenderMode: blenderMode)
                expressKeyStore.setKeys(keys, forProfileId: profile.id, blenderMode: blenderMode)
            }
            appProfileRaw = profile.id
            newProfileName = ""
            renameProfileText = profile.name
            profileNotice = "Létrejött: \(profile.name)"
        }
    }

    private func renameSelectedCustomProfile() {
        switch profileStore.rename(id: resolvedProfileId, name: renameProfileText) {
        case .failure(let error):
            profileNotice = error.message
        case .success:
            profileNotice = "A profil neve mentve."
            renameProfileText = profileStore.displayName(for: resolvedProfileId)
        }
    }

    private func deleteCustomProfile(_ profile: CustomAppProfile) {
        expressKeyStore.removeKeys(forProfileId: profile.id)
        profileStore.delete(id: profile.id)
        if appProfileRaw == profile.id {
            appProfileRaw = AppProfile.blender.rawValue
        }
        profileNotice = "Törölve: \(profile.name)"
    }

    // MARK: - Actions & Session Lifecycle

    private func applyQRPairing(_ payload: QRPairingPayload) {
        let host = payload.ip.trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = (payload.pin ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let fp = TLSPinning.normalize(payload.fp ?? "")
        let tls = payload.tls ?? !fp.isEmpty

        pcHost = host
        pcPort = String(payload.port)
        pcPin = pin
        pcFingerprint = fp
        pcUseTLS = tls
        activeToken = savedPCStore.token(for: host, port: payload.port)
        activeTransport = .wifi
        connectError = nil
        usbManager.disconnectActiveClient()

        savedPCStore.upsert(
            name: host,
            host: host,
            port: payload.port,
            pin: pin,
            fingerprint: fp,
            useTLS: tls,
            token: activeToken
        )

        resetTransientSessionState()
        connected = true
    }

    private func connectToSavedPC(_ pc: SavedPC) {
        pcHost = pc.host
        pcPort = String(pc.port)
        pcPin = pc.pin
        pcFingerprint = pc.fingerprint
        pcUseTLS = pc.useTLS
        activeToken = pc.token
        activeTransport = .wifi
        connectError = nil
        usbManager.disconnectActiveClient()
        resetTransientSessionState()
        connected = true
    }

    private func connectOverUsb() {
        guard usbManager.isUsbConnected else {
            connectError = usbManager.listenError
                ?? "Az USB-C még nem él. Dugd össze a kábelt, a PC-n fusson az iPad Toll, és fogadd el a megbízást."
            return
        }
        activeTransport = .usb
        connectError = nil
        resetTransientSessionState()
        statusText = "USB-C csatlakozva"
        connected = true
    }

    private func validateAndConnectWifi() {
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
        let scheme = pcUseTLS ? "wss" : "ws"
        guard URL(string: "\(scheme)://\(trimmedHost):\(portNum)") != nil else {
            connectError = "Érvénytelen PC cím formátum!"
            return
        }
        if pcUseTLS && TLSPinning.normalize(pcFingerprint).isEmpty {
            connectError = "TLS 1.3 módhoz olvasd be a Windows QR-kódját (vagy kapcsold ki a TLS-t debug módhoz)!"
            return
        }

        pcHost = trimmedHost
        pcPort = String(portNum)
        pcPin = trimmedPin
        activeToken = savedPCStore.token(for: trimmedHost, port: portNum)
        activeTransport = .wifi
        connectError = nil
        usbManager.disconnectActiveClient()

        savedPCStore.upsert(
            name: trimmedHost,
            host: trimmedHost,
            port: portNum,
            pin: trimmedPin,
            fingerprint: pcFingerprint,
            useTLS: pcUseTLS,
            token: activeToken
        )

        resetTransientSessionState()
        connected = true
    }

    private func resetTransientSessionState() {
        zoomScale = 1.0
        panOffset = .zero
        telemetry = StreamTelemetry()
        diagnosticNotice = nil
        cropRect = .full
        userLockedCrop = false
        virtualDisplayActive = false
        zenMode = false
        showNumpad = false
        showPieMenu = false
        showCropOverlay = false
        statusText = "Csatlakozás..."
    }

    private func showFullComputerDisplay() {
        autoIpadFill = false
        userLockedCrop = false
        cropRect = .full
    }

    private func applyIpadFillIfNeeded() {
        guard !userLockedCrop, connected else { return }
        guard autoIpadFill else {
            if cropRect != .full {
                cropRect = .full
            }
            return
        }
        guard selectedMonitor < monitors.count,
              let size = CropRect.parseMonitorSize(monitors[selectedMonitor]) else { return }
        let next = CropRect.ipadFill(monitorWidth: size.width, monitorHeight: size.height, stageSize: stageSize)
        if next != cropRect {
            cropRect = next
        }
    }

    private func toggleVirtualDisplay() {
        let enable = !virtualDisplayActive
        let bounds = UIScreen.main.nativeBounds
        let width = Int(max(bounds.width, bounds.height).rounded())
        let height = Int(min(bounds.width, bounds.height).rounded())
        videoRef?.requestVirtualDisplay(enable: enable, width: width, height: height)
        if !enable {
            virtualDisplayActive = false
            selectedMonitor = 0
        }
    }

    private func handleVirtualDisplay(enabled: Bool, monitor: Int, monitors mons: [String], message: String) {
        if !mons.isEmpty {
            monitors = mons
        }
        if monitor >= 0 {
            virtualDisplayActive = enabled
            if enabled {
                selectedMonitor = min(max(0, monitor), max(0, monitors.count - 1))
                userLockedCrop = false
                applyIpadFillIfNeeded()
            }
        }
        if !message.isEmpty {
            diagnosticNotice = DiagnosticNotice(code: "virtual_display", message: message)
        }
    }

    private func openPieMenu(containerSize: CGSize) {
        if let pt = overlayRef?.lastCursorPoint, pt.x > 10, pt.y > 10 {
            pieMenuOrigin = pt
        } else {
            pieMenuOrigin = CGPoint(x: containerSize.width * 0.5, y: containerSize.height * 0.5)
        }
        showPieMenu = true
    }

    private func executePieMenuItem(_ item: PieMenuItem) {
        switch item {
        case .undo:
            overlayRef?.sendKeyCombo([0x11, 0x5A])
        case .redo:
            overlayRef?.sendKeyCombo([0x11, 0x10, 0x5A])
        case .brushSize:
            overlayRef?.beginModalAdjust(vks: [0x46])
        case .brushStrength:
            overlayRef?.beginModalAdjust(vks: [0x10, 0x46])
        case .grab:
            overlayRef?.sendKeyCombo([0x47])
        case .smooth:
            overlayRef?.sendKeyCombo([0x53])
        case .numpad:
            showNumpad.toggle()
        case .zen:
            withAnimation(.easeOut(duration: 0.18)) {
                zenMode.toggle()
            }
        }
    }

    private func handleDoubleTap(_ action: PencilDoubleTapAction, containerSize: CGSize) {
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
        case .pieMenu:
            openPieMenu(containerSize: containerSize)
        case .none:
            break
        }
    }

    private func handleSqueeze(_ action: PencilSqueezeAction, containerSize: CGSize) {
        switch action {
        case .pieMenu:
            openPieMenu(containerSize: containerSize)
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

    private func releaseModifiersAndInputs() {
        shiftHeld = false
        ctrlHeld = false
        altHeld = false
        overlayRef?.releaseAllInputs(sendToHost: true)
    }

    private func disconnectAndResetSession() {
        releaseModifiersAndInputs()
        if activeTransport == .usb {
            usbManager.disconnectActiveClient()
        }
        zoomScale = 1.0
        panOffset = .zero
        telemetry = StreamTelemetry()
        diagnosticNotice = nil
        cropRect = .full
        userLockedCrop = false
        virtualDisplayActive = false
        zenMode = false
        showHud = false
        showNumpad = false
        showPieMenu = false
        showCropOverlay = false
        statusText = "Nincs csatlakoztatva"
        toolMode = .pen
        showSettings = false
        overlayRef = nil
        videoRef = nil
        UIApplication.shared.isIdleTimerDisabled = false
        activeTransport = .wifi
        connected = false
    }
}

// MARK: - ExpressKeys Bar & Styles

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

private struct CustomHoldComboButton: View {
    let title: String
    let vks: [Int]
    let width: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let onKeyDown: (Int) -> Void
    let onKeyUp: (Int) -> Void

    @GestureState private var isPressing = false
    @State private var isHeld = false

    var body: some View {
        Text(title)
            .font(.system(size: fontSize, weight: .semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundColor(.white)
            .frame(width: width, height: height)
            .scaleEffect(isHeld ? 0.92 : 1.0)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .fill(isHeld ? Color.cyan.opacity(0.55) : Color.white.opacity(0.08))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9)
                    .stroke(isHeld ? Color.cyan : Color.white.opacity(0.12), lineWidth: isHeld ? 1.8 : 1.0)
            )
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressing) { _, state, _ in state = true }
            )
            .onChange(of: isPressing) { pressing in
                if pressing && !isHeld {
                    isHeld = true
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    for vk in vks { onKeyDown(vk) }
                } else if !pressing && isHeld {
                    isHeld = false
                    for vk in vks.reversed() { onKeyUp(vk) }
                }
            }
            .onDisappear {
                if isHeld {
                    isHeld = false
                    for vk in vks.reversed() { onKeyUp(vk) }
                }
            }
    }
}

struct ExpressKeysBar: View {
    @Binding var toolMode: PenToolMode
    @Binding var profileId: String
    let customProfiles: [CustomAppProfile]
    @Binding var blenderMode: BlenderWorkspaceMode
    @Binding var dockPosition: MenuDockPosition
    let customKeys: [CustomExpressKey]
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
    private var isHorizontal: Bool { dockPosition == .top || dockPosition == .bottom }

    private var profileBadgeTitle: String {
        if profileId == AppProfile.blender.rawValue { return blenderMode.rawValue }
        if let builtIn = AppProfile(rawValue: profileId) { return builtIn.rawValue }
        return customProfiles.first { $0.id == profileId }?.name ?? "Profil"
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
                        ForEach(customKeys) { item in
                            customKeyView(item, width: 44 * s)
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
                        ForEach(customKeys) { item in
                            customKeyView(item, width: 42 * s)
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

    @ViewBuilder
    private func customKeyView(_ item: CustomExpressKey, width: CGFloat) -> some View {
        if item.isHold {
            CustomHoldComboButton(
                title: item.label,
                vks: item.vks,
                width: width,
                height: 28 * s,
                fontSize: 11 * s,
                onKeyDown: onKeyDown,
                onKeyUp: onKeyUp
            )
        } else {
            tapButton(item.label, id: "k_\(item.id)", width: width) {
                if item.isModal {
                    onModalAdjust(item.vks)
                } else {
                    onKeyCombo(item.vks)
                }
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
            Section("Blender módok") {
                ForEach(BlenderWorkspaceMode.allCases) { mode in
                    Button {
                        haptic()
                        profileId = AppProfile.blender.rawValue
                        blenderMode = mode
                    } label: {
                        if profileId == AppProfile.blender.rawValue && blenderMode == mode {
                            Label("Blender · \(mode.rawValue)", systemImage: "checkmark")
                        } else {
                            Text("Blender · \(mode.rawValue)")
                        }
                    }
                }
            }
            Section("További profilok") {
                ForEach(AppProfile.allCases.filter { $0 != .blender }) { prof in
                    Button {
                        haptic()
                        profileId = prof.rawValue
                    } label: {
                        if profileId == prof.rawValue {
                            Label(prof.rawValue, systemImage: "checkmark")
                        } else {
                            Text(prof.rawValue)
                        }
                    }
                }
            }
            if !customProfiles.isEmpty {
                Section("Egyedi profilok") {
                    ForEach(customProfiles) { profile in
                        Button {
                            haptic()
                            profileId = profile.id
                        } label: {
                            if profileId == profile.id {
                                Label(profile.name, systemImage: "checkmark")
                            } else {
                                Text(profile.name)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 2 * s) {
                Text(profileBadgeTitle)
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
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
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
    let transport: ConnectionTransport
    let host: String
    let port: Int
    let pin: String
    let token: String
    let deviceId: String
    let fingerprint: String
    let useTLS: Bool
    let monitorIndex: Int
    let videoAspect: CGFloat
    let videoFillsScreen: Bool
    let toolMode: PenToolMode
    let pressureMode: PressureMode
    let pressureCurve: PressureCurveConfig
    let allowFingerDraw: Bool
    let fingerLocked: Bool
    let fingerGestureMode: FingerGestureMode
    let doubleTapAction: PencilDoubleTapAction
    let squeezeAction: PencilSqueezeAction
    let usbManager: UsbListenerManager
    let onViewReady: (PencilOverlayView) -> Void
    let onStatus: (String) -> Void
    let onMonitors: ([String]) -> Void
    let onTransform: (CGFloat, CGSize, Bool) -> Void
    let onDoubleTap: (PencilDoubleTapAction) -> Void
    let onSqueeze: (PencilSqueezeAction) -> Void
    let onAuthFailure: (String) -> Void
    let onTokenReceived: (String) -> Void
    let onDiagnostic: (DiagnosticNotice) -> Void
    let onHardwarePressureChanged: (Bool) -> Void

    func makeUIView(context: Context) -> PencilOverlayView {
        let v = PencilOverlayView()
        applyProperties(to: v)
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateUIView(_ uiView: PencilOverlayView, context: Context) {
        applyProperties(to: uiView)
    }

    private func applyProperties(to view: PencilOverlayView) {
        view.usbManager = usbManager
        view.onStatusChange = onStatus
        view.onMonitorsReceived = onMonitors
        view.onTransformChange = onTransform
        view.onDoubleTapAction = onDoubleTap
        view.onSqueezeAction = onSqueeze
        view.onAuthFailure = onAuthFailure
        view.onTokenReceived = onTokenReceived
        view.onDiagnostic = onDiagnostic
        view.onHardwarePressureChanged = onHardwarePressureChanged
        view.monitorIndex = monitorIndex
        view.videoAspectRatio = videoAspect
        view.videoFillsScreen = videoFillsScreen
        view.toolMode = toolMode
        view.pressureMode = pressureMode
        view.pressureCurve = pressureCurve
        view.allowFingerDraw = allowFingerDraw
        view.fingerLocked = fingerLocked
        view.fingerGestureMode = fingerGestureMode
        view.doubleTapAction = doubleTapAction
        view.squeezeAction = squeezeAction
        view.updateConnection(
            transport: transport,
            host: host,
            port: port,
            pin: pin,
            token: token,
            deviceId: deviceId,
            fingerprint: fingerprint,
            useTLS: useTLS
        )
    }

    static func dismantleUIView(_ uiView: PencilOverlayView, coordinator: ()) {
        uiView.disconnect()
    }
}
