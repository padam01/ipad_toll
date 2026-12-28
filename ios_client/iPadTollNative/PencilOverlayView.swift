import UIKit

/// Native UIKit overlay implementing Wacom + Astropad Studio v2.1.4 input:
/// - True Apple Pencil Hover with tilt & barrel-roll reactive nib indicator
/// - 240Hz batched 24-byte binary pen frames (`0x10`) with 3-point pressure curve
/// - 300ms palm rejection after lifting Apple Pencil + 1-tap Finger Lock
/// - 2-finger logarithmic pinch zoom, 2-finger pan, 2/3-finger tap Undo/Redo
/// - Apple Pencil double-tap & Pencil Pro squeeze (including Radial Pie Menu)
/// - TLS 1.3 fingerprint pinning, token auth, and USB-C transport support
final class PencilOverlayView: UIView, URLSessionWebSocketDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {
    var onStatusChange: ((String) -> Void)?
    var onMonitorsReceived: (([String]) -> Void)?
    var onTransformChange: ((CGFloat, CGSize, Bool) -> Void)? // (scale, pan, animated)
    var onDoubleTapAction: ((PencilDoubleTapAction) -> Void)?
    var onSqueezeAction: ((PencilSqueezeAction) -> Void)?
    var onAuthFailure: ((String) -> Void)?
    var onTokenReceived: ((String) -> Void)?
    var onDiagnostic: ((DiagnosticNotice) -> Void)?
    var onHardwarePressureChanged: ((Bool) -> Void)?
    weak var usbManager: UsbListenerManager?

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxWebSocketMessageBytes = 16 * 1024 * 1024
    private static let palmRejectionWindowSeconds: CFTimeInterval = 0.30

    var monitorIndex: Int = 0
    var videoAspectRatio: CGFloat = 16.0 / 9.0
    var videoFillsScreen: Bool = false
    var toolMode: PenToolMode = .pen {
        didSet { updateCursorStyle() }
    }
    var pressureMode: PressureMode = .auto
    var pressureCurve: PressureCurveConfig = .linear
    var allowFingerDraw: Bool = false
    var fingerLocked: Bool = false
    var fingerGestureMode: FingerGestureMode = .blenderViewport
    var doubleTapAction: PencilDoubleTapAction = .toggleEraser
    var squeezeAction: PencilSqueezeAction = .pieMenu
    private(set) var hardwarePressureSupported: Bool = true
    private(set) var lastCursorPoint: CGPoint = .zero

    private(set) var zoomScale: CGFloat = 1.0
    private(set) var panOffset: CGSize = .zero
    private var startZoom: CGFloat = 1.0
    private var startPan: CGSize = .zero
    private var lastPinchScale: CGFloat = 1.0
    private var isBlenderPanShiftHeld = false
    private var isOneFingerOrbitActive = false
    private var lastMultiTouchTime: CFTimeInterval = 0
    private var lastPencilLiftTime: CFTimeInterval = 0
    private var lastPenTimestamp: CFTimeInterval = 0

    private weak var oneFingerPanRef: UIPanGestureRecognizer?
    private weak var pinchRef: UIPinchGestureRecognizer?
    private weak var twoFingerPanRef: UIPanGestureRecognizer?
    private weak var twoFingerTapRef: UITapGestureRecognizer?
    private weak var threeFingerTapRef: UITapGestureRecognizer?

    // Active stroke & input state tracking
    private weak var activeTouch: UITouch?
    private var activeStrokeMode: PenToolMode?
    private var activeStrokeIsModal = false
    private var hasSeenHover = false
    private var isContact = false
    private var isModalAdjust = false

    private var expressHeldKeys: Set<Int> = []
    private var activeMouseButtons: Set<String> = []
    private var isPenActiveOnHost = false
    private var lastSentPoint: CGPoint = .zero

    // Connection & reconnect state (main queue)
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var activeTransport: ConnectionTransport = .wifi
    private var activeHost: String = ""
    private var activePort: Int = 8080
    private var activePin: String = ""
    private var activeToken: String = ""
    private var activeDeviceId: String = ""
    private var activeFingerprint: String = ""
    private var activeUseTLS: Bool = true
    private var hasConfigured = false
    private var isConnected = false
    private var shouldReconnect = false
    private var authFailed = false
    private var triedTokenAuth = false
    private var triedPinAuth = false
    private var pinningRejected = false
    private var reconnectAttempt = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var inFlightSendCount = 0
    private static let maxInFlightSends = 64

    private let hoverRing: UIView = {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
        v.layer.cornerRadius = 15
        v.layer.borderWidth = 1.75
        v.layer.borderColor = UIColor.systemCyan.cgColor
        v.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.12)
        v.isUserInteractionEnabled = false
        v.isHidden = true

        let centerDot = UIView(frame: CGRect(x: 13, y: 13, width: 4, height: 4))
        centerDot.layer.cornerRadius = 2
        centerDot.backgroundColor = UIColor.white
        v.addSubview(centerDot)

        // Orientation notch for Pencil tilt & barrel-roll feedback
        let rollTick = UIView(frame: CGRect(x: 14, y: 1, width: 2, height: 7))
        rollTick.layer.cornerRadius = 1
        rollTick.backgroundColor = UIColor.white.withAlphaComponent(0.9)
        v.addSubview(rollTick)
        return v
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    deinit {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    private func setup() {
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        addSubview(hoverRing)

        // 1. Native Apple Pencil Hover
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
        hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
        addGestureRecognizer(hover)

        // 2. Finger Pinch-to-Zoom (Blender Zoom or local detail loupe)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pinch.delegate = self
        addGestureRecognizer(pinch)
        pinchRef = pinch

        // 3. 1-Finger Pan = Blender Orbit (MMB) or Modal Adjust
        let oneFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleOneFingerOrbit(_:)))
        oneFingerPan.minimumNumberOfTouches = 1
        oneFingerPan.maximumNumberOfTouches = 1
        oneFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        oneFingerPan.delegate = self
        addGestureRecognizer(oneFingerPan)
        oneFingerPanRef = oneFingerPan

        // 4. 2-Finger Pan = Blender Pan (Shift+MMB) or local pan
        let twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerPan.delegate = self
        addGestureRecognizer(twoFingerPan)
        twoFingerPanRef = twoFingerPan

        // 5. 2-Finger Tap = Undo (Ctrl+Z)
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoTap))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        twoFingerTap.delegate = self
        addGestureRecognizer(twoFingerTap)
        twoFingerTapRef = twoFingerTap

        // 6. 3-Finger Tap = Redo (Ctrl+Shift+Z)
        let threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleRedoTap))
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerTap.delegate = self
        addGestureRecognizer(threeFingerTap)
        threeFingerTapRef = threeFingerTap

        // Prevent staggered 2/3-finger taps from racing with 1-finger Orbit, 2-finger Pan, or Pinch.
        twoFingerTap.require(toFail: oneFingerPan)
        threeFingerTap.require(toFail: oneFingerPan)
        twoFingerTap.require(toFail: twoFingerPan)
        threeFingerTap.require(toFail: twoFingerPan)
        twoFingerTap.require(toFail: pinch)
        threeFingerTap.require(toFail: pinch)
        twoFingerTap.require(toFail: threeFingerTap)

        // 7. Apple Pencil Double-Tap & Squeeze
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
    }

    // MARK: - Palm Rejection & Gesture Delegate

    private var isWithinPalmRejectionWindow: Bool {
        if activeTouch?.type == .pencil { return true }
        return (CACurrentMediaTime() - lastPencilLiftTime) < Self.palmRejectionWindowSeconds
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let isFingerGesture = (gestureRecognizer === pinchRef)
            || (gestureRecognizer === oneFingerPanRef)
            || (gestureRecognizer === twoFingerPanRef)
            || (gestureRecognizer === twoFingerTapRef)
            || (gestureRecognizer === threeFingerTapRef)

        if isFingerGesture {
            if fingerLocked {
                return false
            }
            if isWithinPalmRejectionWindow {
                return false
            }
        }

        if gestureRecognizer === oneFingerPanRef {
            return isModalAdjust || (!allowFingerDraw && fingerGestureMode == .blenderViewport)
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === oneFingerPanRef || otherGestureRecognizer === oneFingerPanRef {
            return false
        }
        if gestureRecognizer === twoFingerTapRef || otherGestureRecognizer === twoFingerTapRef ||
           gestureRecognizer === threeFingerTapRef || otherGestureRecognizer === threeFingerTapRef {
            return false
        }
        return true
    }

    // MARK: - Modal & Loupe Controls

    func beginModalAdjust(vks: [Int]) {
        isModalAdjust = true
        sendKeyComboAtCursor(vks)
        updateCursorStyle()
        onStatusChange?("Húzd a tollat a méret/erő állításához, majd emeld fel!")
    }

    func resetZoom(animated: Bool = true) {
        zoomScale = 1.0
        panOffset = .zero
        onTransformChange?(zoomScale, panOffset, animated)
    }

    private func clampedPanOffset(_ offset: CGSize, for scale: CGFloat) -> CGSize {
        guard scale > 1.0 else { return .zero }
        let maxX = bounds.width * (scale - 1.0) * 0.5
        let maxY = bounds.height * (scale - 1.0) * 0.5
        return CGSize(
            width: max(-maxX, min(maxX, offset.width)),
            height: max(-maxY, min(maxY, offset.height))
        )
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        guard !fingerLocked else { return }
        lastMultiTouchTime = CACurrentMediaTime()
        if isOneFingerOrbitActive {
            sendMouse(action: "up", button: "middle", point: recognizer.location(in: self))
            isOneFingerOrbitActive = false
        }

        if fingerGestureMode == .blenderViewport {
            // Always initialize lastPinchScale on .began even if pan looks dominant initially.
            if recognizer.state == .began {
                lastPinchScale = max(0.01, recognizer.scale)
            }
            if twoFingerPanLooksDominant {
                return
            }
            if recognizer.state == .changed {
                let currentScale = max(0.01, recognizer.scale)
                let logDelta = log2(currentScale / lastPinchScale)
                let step: CGFloat = 0.08
                if abs(logDelta) >= step {
                    let notches = Int((logDelta / step).rounded(.towardZero))
                    if notches != 0 {
                        let midpoint = recognizer.location(in: self)
                        sendWheel(notches * 120, at: midpoint)
                        lastPinchScale *= pow(2.0, CGFloat(notches) * step)
                    }
                }
            }
            return
        }

        switch recognizer.state {
        case .began:
            startZoom = zoomScale
        case .changed:
            zoomScale = max(1.0, min(5.0, startZoom * recognizer.scale))
            panOffset = clampedPanOffset(panOffset, for: zoomScale)
            onTransformChange?(zoomScale, panOffset, false)
        case .ended, .cancelled:
            if zoomScale <= 1.02 {
                resetZoom(animated: true)
            } else {
                panOffset = clampedPanOffset(panOffset, for: zoomScale)
                onTransformChange?(zoomScale, panOffset, false)
            }
        default:
            break
        }
    }

    @objc private func handleOneFingerOrbit(_ recognizer: UIPanGestureRecognizer) {
        let loc = recognizer.location(in: self)
        if isModalAdjust {
            switch recognizer.state {
            case .began, .changed:
                updateCursor(at: loc, contact: true, visible: true, scale: 1.1)
                sendMouse(action: "move", button: "", point: loc)
            case .ended:
                sendMouse(action: "down", button: "left", point: loc)
                sendMouse(action: "up", button: "left", point: loc)
                isModalAdjust = false
                updateCursor(at: loc, contact: false, visible: false, scale: 1.0)
                onStatusChange?("Wacom Mód Aktív")
            case .cancelled, .failed:
                isModalAdjust = false
                updateCursor(at: loc, contact: false, visible: false, scale: 1.0)
                onStatusChange?("Wacom Mód Aktív")
            default:
                break
            }
            return
        }

        guard !fingerLocked, !allowFingerDraw, fingerGestureMode == .blenderViewport else { return }
        if (pinchRef?.state == .began || pinchRef?.state == .changed) ||
           (twoFingerPanRef?.state == .began || twoFingerPanRef?.state == .changed) ||
           (CACurrentMediaTime() - lastMultiTouchTime < 0.22) {
            if isOneFingerOrbitActive {
                sendMouse(action: "up", button: "middle", point: loc)
                isOneFingerOrbitActive = false
            }
            return
        }

        switch recognizer.state {
        case .began:
            isOneFingerOrbitActive = true
            sendMouse(action: "down", button: "middle", point: loc)
        case .changed:
            if isOneFingerOrbitActive {
                sendMouse(action: "move", button: "", point: loc)
            }
        case .ended, .cancelled, .failed:
            if isOneFingerOrbitActive {
                sendMouse(action: "up", button: "middle", point: loc)
                isOneFingerOrbitActive = false
            }
        default:
            break
        }
    }

    private var pinchLooksLikeZoom: Bool {
        guard let pinch = pinchRef else { return false }
        let active = pinch.state == .began || pinch.state == .changed
        return active && abs(pinch.scale - 1) > 0.06
    }

    private var twoFingerPanLooksDominant: Bool {
        guard let pan = twoFingerPanRef else { return false }
        let active = pan.state == .began || pan.state == .changed
        guard active else { return false }
        let t = pan.translation(in: self)
        let travel = hypot(t.x, t.y)
        let scaleDelta = abs((pinchRef?.scale ?? 1) - 1)
        return travel > 18 && scaleDelta < 0.05
    }

    @objc private func handleTwoFingerPan(_ recognizer: UIPanGestureRecognizer) {
        guard !fingerLocked else { return }
        lastMultiTouchTime = CACurrentMediaTime()
        let loc = recognizer.location(in: self)
        if isOneFingerOrbitActive {
            sendMouse(action: "up", button: "middle", point: loc)
            isOneFingerOrbitActive = false
        }

        if fingerGestureMode == .blenderViewport, pinchLooksLikeZoom {
            if isBlenderPanShiftHeld {
                sendMouse(action: "up", button: "middle", point: loc)
                isBlenderPanShiftHeld = false
                if !expressHeldKeys.contains(0x10) {
                    sendRawKeyUp(0x10)
                }
            }
            return
        }

        if fingerGestureMode == .blenderViewport {
            switch recognizer.state {
            case .began:
                if !isBlenderPanShiftHeld {
                    isBlenderPanShiftHeld = true
                    if !expressHeldKeys.contains(0x10) {
                        sendRawKeyDown(0x10) // Shift
                    }
                }
                sendMouse(action: "down", button: "middle", point: loc)
            case .changed:
                sendMouse(action: "move", button: "", point: loc)
            case .ended, .cancelled, .failed:
                sendMouse(action: "up", button: "middle", point: loc)
                if isBlenderPanShiftHeld {
                    isBlenderPanShiftHeld = false
                    if !expressHeldKeys.contains(0x10) {
                        sendRawKeyUp(0x10)
                    }
                }
            default:
                break
            }
            return
        }

        if recognizer.state == .began {
            startPan = panOffset
        } else if recognizer.state == .changed {
            let t = recognizer.translation(in: self)
            if zoomScale > 1.0 {
                let raw = CGSize(width: startPan.width + t.x, height: startPan.height + t.y)
                panOffset = clampedPanOffset(raw, for: zoomScale)
                onTransformChange?(zoomScale, panOffset, false)
            }
        }
    }

    @objc private func handleUndoTap() {
        guard !fingerLocked, !isWithinPalmRejectionWindow else { return }
        sendKeyCombo([0x11, 0x5A]) // Ctrl + Z
    }

    @objc private func handleRedoTap() {
        guard !fingerLocked, !isWithinPalmRejectionWindow else { return }
        sendKeyCombo([0x11, 0x10, 0x5A]) // Ctrl + Shift + Z
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
        DispatchQueue.main.async {
            self.onDoubleTapAction?(self.doubleTapAction)
        }
    }

    @available(iOS 17.5, *)
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        DispatchQueue.main.async {
            self.onSqueezeAction?(self.squeezeAction)
        }
    }

    // MARK: - WebSocket, USB-C & Reconnect

    func updateConnection(
        transport: ConnectionTransport,
        host: String,
        port: Int,
        pin: String,
        token: String,
        deviceId: String,
        fingerprint: String,
        useTLS: Bool
    ) {
        if hasConfigured
            && activeTransport == transport
            && activeHost == host
            && activePort == port
            && activePin == pin
            && activeFingerprint == fingerprint
            && activeUseTLS == useTLS {
            if !token.isEmpty { activeToken = token }
            return
        }

        activeTransport = transport
        activeHost = host
        activePort = port
        activePin = pin
        if !token.isEmpty { activeToken = token }
        activeDeviceId = deviceId
        activeFingerprint = fingerprint
        activeUseTLS = useTLS
        hasConfigured = true
        authFailed = false
        pinningRejected = false
        reconnectAttempt = 0
        shouldReconnect = true

        if transport == .usb {
            teardownSocketImmediate()
            isConnected = true
            onStatusChange?("USB-C Wacom Mód Aktív")
            sendJSON(["type": "register", "role": "ipad-pen"])
        } else {
            openSocket()
        }
    }

    func ingestExternalControlMessage(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.handleServerMessage(text)
        }
    }

    func handleForegroundResume() {
        guard activeTransport == .wifi, shouldReconnect, !authFailed, webSocketTask == nil else { return }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        openSocket()
    }

    func disconnect() {
        shouldReconnect = false
        hasConfigured = false
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil

        let hadConnection = isConnected
        releaseAllInputs(sendToHost: hadConnection)

        if activeTransport == .usb {
            isConnected = false
            return
        }

        let oldTask = webSocketTask
        let oldSession = urlSession
        webSocketTask = nil
        urlSession = nil
        isConnected = false
        inFlightSendCount = 0

        if hadConnection, let task = oldTask {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                task.cancel(with: .goingAway, reason: nil)
                oldSession?.invalidateAndCancel()
            }
        } else {
            oldTask?.cancel(with: .goingAway, reason: nil)
            oldSession?.invalidateAndCancel()
        }
    }

    private func openSocket() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        teardownSocketImmediate()

        let trimmedHost = activeHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = activeUseTLS ? "wss" : "ws"
        guard !trimmedHost.isEmpty,
              (1...65535).contains(activePort),
              let url = URL(string: "\(scheme)://\(trimmedHost):\(activePort)") else {
            onStatusChange?("Érvénytelen PC cím vagy port")
            return
        }

        if activeUseTLS && TLSPinning.normalize(activeFingerprint).isEmpty {
            authFailed = true
            shouldReconnect = false
            onStatusChange?("TLS ujjlenyomat hiányzik — olvasd be a QR-kódot!")
            onAuthFailure?("TLS ujjlenyomat hiányzik")
            return
        }

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = Self.maxWebSocketMessageBytes

        urlSession = session
        webSocketTask = task
        isConnected = false
        triedTokenAuth = false
        triedPinAuth = false
        pinningRejected = false
        inFlightSendCount = 0

        task.resume()
        onStatusChange?("WS csatlakozás...")
        listen(task: task)
    }

    private func teardownSocketImmediate() {
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        isConnected = false
        inFlightSendCount = 0
    }

    private func failPinning() {
        authFailed = true
        shouldReconnect = false
        isConnected = false
        releaseAllInputs(sendToHost: false)
        teardownSocketImmediate()
        onStatusChange?("TLS tanúsítvány eltérés")
        onAuthFailure?("TLS tanúsítvány eltérés")
    }

    private func scheduleReconnect(status: String) {
        if pinningRejected {
            failPinning()
            return
        }
        releaseAllInputs(sendToHost: false)
        teardownSocketImmediate()

        guard shouldReconnect, !authFailed, activeTransport == .wifi else { return }

        let delay = min(8.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt = min(reconnectAttempt + 1, 10)
        onStatusChange?("\(status) · újracsatlakozás \(Int(delay)) mp...")

        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldReconnect, !self.authFailed, self.activeTransport == .wifi else { return }
            self.openSocket()
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func sendAuth() {
        if !activeToken.isEmpty && !triedTokenAuth {
            triedTokenAuth = true
            sendJSON([
                "type": "auth",
                "token": activeToken,
                "deviceId": activeDeviceId
            ])
        } else {
            triedPinAuth = true
            sendJSON([
                "type": "auth",
                "pin": activePin,
                "deviceId": activeDeviceId,
                "deviceName": "iPad"
            ])
        }
    }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        TLSPinning.handleChallenge(
            challenge,
            expectedFingerprint: activeFingerprint,
            useTLS: activeUseTLS,
            onRejected: { [weak self] in
                guard let self, session === self.urlSession else { return }
                self.pinningRejected = true
            },
            completionHandler: completionHandler
        )
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard session === self.urlSession, webSocketTask === self.webSocketTask else { return }
        onStatusChange?("Hitelesítés...")
        sendAuth()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard session === self.urlSession, webSocketTask === self.webSocketTask else { return }
        scheduleReconnect(status: "WS bontva")
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if pinningRejected && !authFailed {
            failPinning()
            return
        }
        guard session === self.urlSession, task === self.webSocketTask else { return }
        if let err = error as NSError?,
           err.domain == NSURLErrorDomain,
           (err.code == NSURLErrorCancelled || err.code == NSURLErrorServerCertificateUntrusted),
           activeUseTLS, !authFailed, shouldReconnect {
            failPinning()
            return
        }
        if error != nil {
            scheduleReconnect(status: "WS hiba")
        }
    }

    private func listen(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, task === self.webSocketTask else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message {
                    self.handleServerMessage(text)
                }
                if task === self.webSocketTask {
                    self.listen(task: task)
                }
            case .failure:
                if task === self.webSocketTask {
                    if self.pinningRejected {
                        self.failPinning()
                    } else {
                        self.scheduleReconnect(status: "WS megszakadt")
                    }
                }
            }
        }
    }

    private func handleServerMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "auth-ok":
            isConnected = true
            authFailed = false
            reconnectAttempt = 0
            if let token = (json["token"] as? String) ?? (json["deviceToken"] as? String),
               !token.isEmpty, token != "usb" {
                activeToken = token
                onTokenReceived?(token)
            }
            onStatusChange?(activeTransport == .usb ? "USB-C Wacom Mód Aktív" : "Wacom Mód Aktív")
            sendJSON(["type": "register", "role": "ipad-pen"])

        case "auth-fail":
            if triedTokenAuth && !triedPinAuth && !activePin.isEmpty {
                activeToken = ""
                sendAuth()
                return
            }
            authFailed = true
            shouldReconnect = false
            isConnected = false
            let msg = (json["msg"] as? String) ?? "Érvénytelen PIN kód"
            teardownSocketImmediate()
            onStatusChange?("Hibás PIN: \(msg)")
            onAuthFailure?(msg)

        case "monitors":
            if let mons = json["monitors"] as? [String] {
                onMonitorsReceived?(mons)
            }

        case "virtual-display":
            if let mons = json["monitors"] as? [String] {
                onMonitorsReceived?(mons)
            }

        case "diagnostic":
            let code = (json["code"] as? String) ?? "info"
            let msg = (json["msg"] as? String) ?? ""
            if !msg.isEmpty {
                onDiagnostic?(DiagnosticNotice(code: code, message: msg))
            }

        default:
            break
        }
    }

    // MARK: - Release All Held Inputs

    func releaseAllInputs(sendToHost: Bool = true) {
        if sendToHost && isConnected {
            for button in activeMouseButtons {
                sendRawText(mouseCsv(action: "up", button: button, point: lastSentPoint))
            }
            if isPenActiveOnHost {
                let sample = makePenSample(
                    state: 4, // leave
                    point: lastSentPoint,
                    pressure: 0,
                    tiltXDeg: 0,
                    tiltYDeg: 0,
                    twistDeg: 0,
                    mode: .pen,
                    isFinger: false
                )
                sendBinaryPenBatch([sample], droppable: false)
            }
            var keysToRelease = expressHeldKeys
            if isBlenderPanShiftHeld {
                keysToRelease.insert(0x10)
            }
            for vk in keysToRelease {
                sendRawText("k,up,\(vk)")
            }
        }

        activeMouseButtons.removeAll()
        expressHeldKeys.removeAll()
        isPenActiveOnHost = false
        isBlenderPanShiftHeld = false
        isOneFingerOrbitActive = false
        isModalAdjust = false
        activeStrokeIsModal = false
        activeStrokeMode = nil
        activeTouch = nil
        isContact = false
        hoverRing.isHidden = true
        updateCursorStyle()
    }

    // MARK: - Hover & Touch

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        let loc = recognizer.location(in: self)
        lastCursorPoint = loc

        if recognizer.state == .ended || recognizer.state == .cancelled {
            if !isContact {
                updateCursor(at: loc, contact: false, visible: false, scale: 1.0)
                if toolMode == .pen || toolMode == .eraser {
                    let sample = makePenSample(
                        state: 4, // leave
                        point: loc,
                        pressure: 0,
                        tiltXDeg: 0,
                        tiltYDeg: 0,
                        twistDeg: 0,
                        mode: toolMode,
                        isFinger: false
                    )
                    sendBinaryPenBatch([sample], droppable: false)
                }
            }
            return
        }

        hasSeenHover = true
        if isContact { return }

        var tiltXDeg: CGFloat = 0
        var tiltYDeg: CGFloat = 0
        var twistDeg: CGFloat = 0
        var zScale: CGFloat = 1.0
        var altitude: CGFloat = .pi / 2.0
        var azimuth: CGFloat = 0
        var rollRad: CGFloat = 0

        if #available(iOS 16.4, *) {
            azimuth = recognizer.azimuthAngle(in: self)
            altitude = recognizer.altitudeAngle
            (tiltXDeg, tiltYDeg) = computeTiltDegrees(altitude: altitude, azimuth: azimuth)
            zScale = 0.78 + min(0.55, recognizer.zOffset * 0.55)
        }
        if #available(iOS 17.5, *) {
            rollRad = recognizer.rollAngle
            twistDeg = normalizeDegrees360(rollRad * 180.0 / .pi)
        }

        switch recognizer.state {
        case .began, .changed:
            updateTiltRollCursor(
                at: loc,
                contact: false,
                visible: true,
                baseScale: zScale,
                altitude: altitude,
                azimuth: azimuth,
                rollAngle: rollRad
            )
            if toolMode == .middleMouse || toolMode == .rightMouse {
                sendMouse(action: "move", button: "", point: loc)
            } else {
                let sample = makePenSample(
                    state: 0, // hover
                    point: loc,
                    pressure: 0,
                    tiltXDeg: tiltXDeg,
                    tiltYDeg: tiltYDeg,
                    twistDeg: twistDeg,
                    mode: toolMode,
                    isFinger: false
                )
                sendBinaryPenBatch([sample], droppable: true)
            }
        default:
            break
        }
    }

    private func cancelExistingTouchForPencilTakeover() {
        guard let prev = activeTouch else { return }
        let loc = prev.preciseLocation(in: self)
        let mode = activeStrokeMode ?? toolMode
        if activeStrokeIsModal || isModalAdjust {
            isModalAdjust = false
            activeStrokeIsModal = false
        } else if mode == .middleMouse {
            sendMouse(action: "up", button: "middle", point: loc)
        } else if mode == .rightMouse {
            sendMouse(action: "up", button: "right", point: loc)
        } else {
            let sample = makePenSample(
                state: 4, // leave
                point: loc,
                pressure: 0,
                tiltXDeg: 0,
                tiltYDeg: 0,
                twistDeg: 0,
                mode: mode,
                isFinger: prev.type != .pencil
            )
            sendBinaryPenBatch([sample], droppable: false)
        }
        activeTouch = nil
        activeStrokeMode = nil
        isContact = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let candidate: UITouch?
        if let pencil = touches.first(where: { $0.type == .pencil }) {
            if let existing = activeTouch, existing !== pencil {
                if existing.type == .pencil {
                    return
                }
                cancelExistingTouchForPencilTakeover()
            }
            candidate = pencil
        } else if activeTouch == nil,
                  allowFingerDraw,
                  !fingerLocked,
                  !isWithinPalmRejectionWindow,
                  let finger = touches.first(where: { $0.type == .direct }) {
            candidate = finger
        } else {
            return
        }

        guard let touch = candidate else { return }
        activeTouch = touch
        activeStrokeMode = toolMode
        activeStrokeIsModal = isModalAdjust
        isContact = true

        let loc = touch.preciseLocation(in: self)
        lastCursorPoint = loc
        updateCursor(at: loc, contact: true, visible: true, scale: 0.72)

        if activeStrokeIsModal {
            sendMouse(action: "move", button: "", point: loc)
            return
        }

        let mode = activeStrokeMode ?? .pen
        if mode == .middleMouse {
            sendMouse(action: "down", button: "middle", point: loc)
            return
        }
        if mode == .rightMouse {
            sendMouse(action: "down", button: "right", point: loc)
            return
        }

        let (tx, ty) = contactTiltDegrees(for: touch)
        let twist = contactTwistDegrees(for: touch)
        let p = curvedPressure(touch)
        let sample = makePenSample(
            state: 1, // down
            point: loc,
            pressure: p,
            tiltXDeg: tx,
            tiltYDeg: ty,
            twistDeg: twist,
            mode: mode,
            isFinger: touch.type != .pencil
        )
        sendBinaryPenBatch([sample], droppable: false)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let mode = activeStrokeMode ?? toolMode
        let latestLoc = touch.preciseLocation(in: self)
        lastCursorPoint = latestLoc

        if activeStrokeIsModal || mode == .middleMouse || mode == .rightMouse {
            updateCursor(at: latestLoc, contact: true, visible: true, scale: 0.72)
            sendMouse(action: "move", button: "", point: latestLoc)
            return
        }

        let list = event?.coalescedTouches(for: touch) ?? [touch]
        var batch: [BinaryPenSample] = []
        batch.reserveCapacity(min(32, list.count))

        for t in list {
            let loc = t.preciseLocation(in: self)
            let (tx, ty) = contactTiltDegrees(for: t)
            let twist = contactTwistDegrees(for: t)
            let p = curvedPressure(t)
            batch.append(
                makePenSample(
                    state: 2, // move
                    point: loc,
                    pressure: p,
                    tiltXDeg: tx,
                    tiltYDeg: ty,
                    twistDeg: twist,
                    mode: mode,
                    isFinger: t.type != .pencil
                )
            )
            if batch.count == 32 {
                sendBinaryPenBatch(batch, droppable: true)
                batch.removeAll(keepingCapacity: true)
            }
        }
        if !batch.isEmpty {
            sendBinaryPenBatch(batch, droppable: true)
        }

        // Update CoreAnimation cursor ring once per frame, outside the 240Hz coalesced loop.
        updateCursor(at: latestLoc, contact: true, visible: true, scale: 0.72)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        if touch.type == .pencil {
            lastPencilLiftTime = CACurrentMediaTime()
        }
        let mode = activeStrokeMode ?? toolMode
        let wasModal = activeStrokeIsModal || isModalAdjust
        activeTouch = nil
        activeStrokeMode = nil
        activeStrokeIsModal = false
        isContact = false

        let loc = touch.preciseLocation(in: self)
        lastCursorPoint = loc
        let keepHoverVisible = (touch.type == .pencil && hasSeenHover)
        updateCursor(at: loc, contact: false, visible: keepHoverVisible, scale: 1.0)

        if wasModal {
            sendMouse(action: "down", button: "left", point: loc)
            sendMouse(action: "up", button: "left", point: loc)
            isModalAdjust = false
            updateCursorStyle()
            onStatusChange?("Wacom Mód Aktív")
            return
        }

        if mode == .middleMouse {
            sendMouse(action: "up", button: "middle", point: loc)
            return
        }
        if mode == .rightMouse {
            sendMouse(action: "up", button: "right", point: loc)
            return
        }

        let (tx, ty) = contactTiltDegrees(for: touch)
        let twist = contactTwistDegrees(for: touch)
        let isFinger = (touch.type != .pencil)
        let upSample = makePenSample(
            state: 3, // up
            point: loc,
            pressure: 0,
            tiltXDeg: tx,
            tiltYDeg: ty,
            twistDeg: twist,
            mode: mode,
            isFinger: isFinger
        )

        // On iPads without Pencil Hover (or for finger touches), emit `leave` (state=4) right after `up`
        // so Windows clears POINTER_FLAG_INRANGE between strokes.
        if isFinger || !hasSeenHover {
            let leaveSample = makePenSample(
                state: 4, // leave
                point: loc,
                pressure: 0,
                tiltXDeg: 0,
                tiltYDeg: 0,
                twistDeg: 0,
                mode: mode,
                isFinger: isFinger
            )
            sendBinaryPenBatch([upSample, leaveSample], droppable: false)
        } else {
            sendBinaryPenBatch([upSample], droppable: false)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        if touch.type == .pencil {
            lastPencilLiftTime = CACurrentMediaTime()
        }
        let mode = activeStrokeMode ?? toolMode
        let wasModal = activeStrokeIsModal || isModalAdjust
        activeTouch = nil
        activeStrokeMode = nil
        activeStrokeIsModal = false
        isContact = false

        let loc = touch.preciseLocation(in: self)
        updateCursor(at: loc, contact: false, visible: false, scale: 1.0)

        if wasModal {
            isModalAdjust = false
            updateCursorStyle()
            onStatusChange?("Wacom Mód Aktív")
            return
        }

        if mode == .middleMouse {
            sendMouse(action: "up", button: "middle", point: loc)
        } else if mode == .rightMouse {
            sendMouse(action: "up", button: "right", point: loc)
        } else {
            let sample = makePenSample(
                state: 4, // leave
                point: loc,
                pressure: 0,
                tiltXDeg: 0,
                tiltYDeg: 0,
                twistDeg: 0,
                mode: mode,
                isFinger: touch.type != .pencil
            )
            sendBinaryPenBatch([sample], droppable: false)
        }
    }

    // MARK: - Helpers & Senders

    private func updateHardwarePressureSupport(_ supported: Bool) {
        if hardwarePressureSupported != supported {
            hardwarePressureSupported = supported
            DispatchQueue.main.async { [weak self] in
                self?.onHardwarePressureChanged?(supported)
            }
        }
    }

    private func curvedPressure(_ touch: UITouch) -> CGFloat {
        if pressureMode == .off {
            return 1.0
        }

        if touch.type == .pencil {
            if touch.maximumPossibleForce <= 0 {
                updateHardwarePressureSupport(false)
                return 1.0
            }
            updateHardwarePressureSupport(true)
            let raw = min(1.0, max(0.001, touch.force / touch.maximumPossibleForce))
            return pressureCurve.evaluate(raw)
        }

        // Finger (.direct) touches always send 100% without overwriting Pencil hardware capability.
        return 1.0
    }

    private func contactTiltDegrees(for touch: UITouch) -> (CGFloat, CGFloat) {
        guard touch.type == .pencil else { return (0, 0) }
        return computeTiltDegrees(altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: self))
    }

    private func contactTwistDegrees(for touch: UITouch) -> CGFloat {
        guard touch.type == .pencil else { return 0 }
        if #available(iOS 17.5, *) {
            return normalizeDegrees360(touch.rollAngle * 180.0 / .pi)
        }
        return 0
    }

    private func normalizeDegrees360(_ deg: CGFloat) -> CGFloat {
        var d = deg.truncatingRemainder(dividingBy: 360.0)
        if d < 0 { d += 360.0 }
        return d
    }

    private func computeTiltDegrees(altitude: CGFloat, azimuth: CGFloat) -> (CGFloat, CGFloat) {
        let zenith = max(0, min(.pi / 2.0 - 0.001, (.pi / 2.0) - altitude))
        let tx = atan(tan(zenith) * cos(azimuth)) * 180.0 / .pi
        let ty = atan(tan(zenith) * sin(azimuth)) * 180.0 / .pi
        return (max(-90, min(90, tx)), max(-90, min(90, ty)))
    }

    private func updateCursorStyle() {
        let color: UIColor
        switch toolMode {
        case .pen: color = .systemCyan
        case .eraser: color = .systemPink
        case .middleMouse: color = .systemYellow
        case .rightMouse: color = .systemOrange
        }
        hoverRing.layer.borderColor = color.cgColor
        hoverRing.backgroundColor = color.withAlphaComponent(0.14)
    }

    private func updateCursor(at point: CGPoint, contact: Bool, visible: Bool, scale: CGFloat) {
        hoverRing.isHidden = !visible
        hoverRing.center = point
        hoverRing.transform = CGAffineTransform(scaleX: scale, y: scale)
        if contact {
            hoverRing.layer.borderColor = UIColor.systemGreen.cgColor
            hoverRing.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.35)
        } else {
            updateCursorStyle()
        }
    }

    private func updateTiltRollCursor(
        at point: CGPoint,
        contact: Bool,
        visible: Bool,
        baseScale: CGFloat,
        altitude: CGFloat,
        azimuth: CGFloat,
        rollAngle: CGFloat
    ) {
        hoverRing.isHidden = !visible
        hoverRing.center = point
        // Elongate hover ring proportionally to tilt zenith and rotate with azimuth/roll
        let tiltSquash = max(0.55, min(1.0, sin(altitude)))
        let rotation = rollAngle != 0 ? rollAngle : azimuth
        let transform = CGAffineTransform(rotationAngle: rotation)
            .scaledBy(x: baseScale / tiltSquash, y: baseScale * tiltSquash)
        hoverRing.transform = transform
        if contact {
            hoverRing.layer.borderColor = UIColor.systemGreen.cgColor
            hoverRing.backgroundColor = UIColor.systemGreen.withAlphaComponent(0.35)
        } else {
            updateCursorStyle()
        }
    }

    private func mapPointToNormalized(_ point: CGPoint) -> (CGFloat, CGFloat) {
        let sw = max(1, bounds.width)
        let sh = max(1, bounds.height)
        let cx = sw / 2.0
        let cy = sh / 2.0

        // Unproject local pinch-zoom & pan back to unzoomed stage space
        let ux = cx + (point.x - panOffset.width - cx) / zoomScale
        let uy = cy + (point.y - panOffset.height - cy) / zoomScale

        let stageRatio = sw / sh
        let rx: CGFloat, ry: CGFloat, rw: CGFloat, rh: CGFloat
        if videoFillsScreen {
            if videoAspectRatio > stageRatio {
                rh = sh
                rw = sh * videoAspectRatio
                rx = (sw - rw) / 2.0
                ry = 0
            } else {
                rw = sw
                rh = sw / videoAspectRatio
                rx = 0
                ry = (sh - rh) / 2.0
            }
        } else if videoAspectRatio > stageRatio {
            rw = sw
            rh = sw / videoAspectRatio
            rx = 0
            ry = (sh - rh) / 2.0
        } else {
            rh = sh
            rw = sh * videoAspectRatio
            rx = (sw - rw) / 2.0
            ry = 0
        }

        let nx = min(1.0, max(0.0, (ux - rx) / rw))
        let ny = min(1.0, max(0.0, (uy - ry) / rh))
        return (nx, ny)
    }

    private func makePenSample(
        state: UInt8,
        point: CGPoint,
        pressure: CGFloat,
        tiltXDeg: CGFloat,
        tiltYDeg: CGFloat,
        twistDeg: CGFloat,
        mode: PenToolMode,
        isFinger: Bool
    ) -> BinaryPenSample {
        let (nx, ny) = mapPointToNormalized(point)
        let now = CACurrentMediaTime()
        let deltaMs: UInt16
        if lastPenTimestamp > 0 {
            let ms = Int(((now - lastPenTimestamp) * 1000.0).rounded())
            deltaMs = UInt16(max(0, min(65535, ms)))
        } else {
            deltaMs = 0
        }
        lastPenTimestamp = now
        lastSentPoint = point
        isPenActiveOnHost = (state != 4)

        var flags: UInt8 = 0
        if mode == .eraser { flags |= 0x01 }
        if isFinger { flags |= 0x04 }

        let txScaled = Int16(max(-9000, min(9000, Int((tiltXDeg * 100.0).rounded()))))
        let tyScaled = Int16(max(-9000, min(9000, Int((tiltYDeg * 100.0).rounded()))))
        let twScaled = UInt16(max(0, min(3599, Int((twistDeg * 10.0).rounded()))))

        return BinaryPenSample(
            state: state,
            flags: flags,
            monitor: UInt8(max(0, min(255, monitorIndex))),
            nx: Float32(nx),
            ny: Float32(ny),
            pressure: Float32(pressure),
            tiltX: txScaled,
            tiltY: tyScaled,
            twist: twScaled,
            deltaMs: deltaMs
        )
    }

    private func sendBinaryPenBatch(_ samples: [BinaryPenSample], droppable: Bool) {
        guard isConnected, !samples.isEmpty, bounds.width > 0, bounds.height > 0 else { return }
        if droppable && activeTransport == .wifi && inFlightSendCount >= Self.maxInFlightSends {
            return
        }
        let payload = BinaryPenSample.encodeBatch(samples)
        if activeTransport == .usb {
            usbManager?.sendBinary(payload)
            return
        }
        guard let task = webSocketTask else { return }
        inFlightSendCount += 1
        task.send(.data(payload)) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlightSendCount = max(0, self.inFlightSendCount - 1)
                if error != nil, task === self.webSocketTask {
                    self.scheduleReconnect(status: "WS küldési hiba")
                }
            }
        }
    }

    private func mouseCsv(action: String, button: String, point: CGPoint) -> String {
        let (nx, ny) = mapPointToNormalized(point)
        if action == "move" {
            return String(format: "m,move,%.4f,%.4f,%d", locale: Self.posixLocale, nx, ny, monitorIndex)
        }
        return String(format: "m,%@,%@,%.4f,%.4f,%d", locale: Self.posixLocale, action, button, nx, ny, monitorIndex)
    }

    private func sendMouse(action: String, button: String, point: CGPoint) {
        guard isConnected, bounds.width > 0, bounds.height > 0 else { return }
        lastSentPoint = point
        if action == "down", !button.isEmpty {
            activeMouseButtons.insert(button)
        } else if action == "up", !button.isEmpty {
            activeMouseButtons.remove(button)
        }
        sendText(mouseCsv(action: action, button: button, point: point), droppable: action == "move")
    }

    func sendKeyDown(_ vk: Int) {
        guard isConnected else { return }
        expressHeldKeys.insert(vk)
        sendRawKeyDown(vk)
    }

    func sendKeyUp(_ vk: Int) {
        expressHeldKeys.remove(vk)
        guard isConnected else { return }
        if vk == 0x10 && isBlenderPanShiftHeld {
            return
        }
        sendRawKeyUp(vk)
    }

    private func sendRawKeyDown(_ vk: Int) {
        guard isConnected else { return }
        sendText("k,down,\(vk)", droppable: false)
    }

    private func sendRawKeyUp(_ vk: Int) {
        guard isConnected else { return }
        sendText("k,up,\(vk)", droppable: false)
    }

    func sendKeyCombo(_ vks: [Int]) {
        guard isConnected, !vks.isEmpty else { return }
        let joined = vks.map(String.init).joined(separator: "+")
        sendText("k,tap,\(joined)", droppable: false)
    }

    func sendKeyComboAtCursor(_ vks: [Int]) {
        guard isConnected, !vks.isEmpty else { return }
        let joined = vks.map(String.init).joined(separator: "+")
        sendText("k,tap_at,\(joined)", droppable: false)
    }

    func sendTextInput(_ text: String) {
        guard isConnected, !text.isEmpty else { return }
        sendJSON(["type": "text-input", "text": text])
    }

    func sendWheel(_ delta: Int) {
        guard isConnected else { return }
        sendText("m,wheel,\(delta)", droppable: false)
    }

    func sendWheel(_ delta: Int, at point: CGPoint) {
        guard isConnected, bounds.width > 0, bounds.height > 0 else { return }
        let (nx, ny) = mapPointToNormalized(point)
        let csv = String(
            format: "m,wheel,%d,%.4f,%.4f,%d",
            locale: Self.posixLocale,
            delta, nx, ny, monitorIndex
        )
        sendText(csv, droppable: false)
    }

    private func sendJSON(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        sendRawText(text)
    }

    private func sendText(_ text: String, droppable: Bool) {
        guard isConnected else { return }
        if droppable && activeTransport == .wifi && inFlightSendCount >= Self.maxInFlightSends {
            return
        }
        sendRawText(text)
    }

    private func sendRawText(_ text: String) {
        if activeTransport == .usb {
            usbManager?.sendText(text)
            return
        }
        guard let task = webSocketTask else { return }
        inFlightSendCount += 1
        task.send(.string(text)) { [weak self] error in
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlightSendCount = max(0, self.inFlightSendCount - 1)
                if error != nil, task === self.webSocketTask {
                    self.scheduleReconnect(status: "WS küldési hiba")
                }
            }
        }
    }
}
