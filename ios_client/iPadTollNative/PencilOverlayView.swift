import UIKit

enum PenToolMode {
    case pen
    case eraser
    case middleMouse
    case rightMouse
}

enum PressureMode: String, CaseIterable, Identifiable {
    case auto = "Automatikus (ajánlott)"
    case on = "Mindig bekapcsolva"
    case off = "Kikapcsolva (Fix 100%)"

    var id: String { rawValue }
}

enum FingerGestureMode: String, CaseIterable, Identifiable {
    case blenderViewport = "Blender (1 ujj Orbit, 2 ujj Zoom, 3 ujj Pan)"
    case localLoupe = "Helyi képernyő nagyítás"

    var id: String { rawValue }
}

enum PencilDoubleTapAction: String, CaseIterable, Identifiable {
    case toggleEraser = "Radír váltás"
    case undo = "Visszavonás (Ctrl+Z)"
    case brushSize = "Ecsetméret (F)"
    case brushStrength = "Ecseterő (Shift+F)"
    case toggleOrbit = "Orbit (MMB) váltás"
    case rightClick = "Jobb klikk"
    case none = "Kikapcsolva"

    var id: String { rawValue }
}

enum PencilSqueezeAction: String, CaseIterable, Identifiable {
    case toggleOrbit = "Orbit (MMB) váltás"
    case brushSize = "Ecsetméret (F)"
    case brushStrength = "Ecseterő (Shift+F)"
    case undo = "Visszavonás (Ctrl+Z)"
    case toggleEraser = "Radír váltás"
    case toggleQuickKeys = "ExpressKeys elrejtése/mutatása"
    case none = "Kikapcsolva"

    var id: String { rawValue }
}

/// Native UIKit overlay implementing Wacom + Astropad Studio input:
/// - True Apple Pencil Hover (UIHoverGestureRecognizer)
/// - 240Hz Pencil pressure/tilt/barrel-roll with configurable pressure curve
/// - 2-finger logarithmic pinch zoom, 3-finger pan, 2/3-finger tap Undo/Redo
/// - Apple Pencil double-tap & Pencil Pro squeeze (UIPencilInteraction)
final class PencilOverlayView: UIView, URLSessionWebSocketDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {
    var onStatusChange: ((String) -> Void)?
    var onMonitorsReceived: (([String]) -> Void)?
    var onTransformChange: ((CGFloat, CGSize, Bool) -> Void)? // (scale, pan, animated)
    var onDoubleTapAction: ((PencilDoubleTapAction) -> Void)?
    var onSqueezeAction: ((PencilSqueezeAction) -> Void)?
    var onAuthFailure: ((String) -> Void)?
    var onHardwarePressureChanged: ((Bool) -> Void)?

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxWebSocketMessageBytes = 16 * 1024 * 1024

    var monitorIndex: Int = 0
    var videoAspectRatio: CGFloat = 16.0 / 9.0
    var toolMode: PenToolMode = .pen {
        didSet { updateCursorStyle() }
    }
    var pressureMode: PressureMode = .auto
    var pressureGamma: Double = 1.0
    var allowFingerDraw: Bool = false
    var fingerGestureMode: FingerGestureMode = .blenderViewport
    var doubleTapAction: PencilDoubleTapAction = .toggleEraser
    var squeezeAction: PencilSqueezeAction = .toggleOrbit
    private(set) var hardwarePressureSupported: Bool = true

    private(set) var zoomScale: CGFloat = 1.0
    private(set) var panOffset: CGSize = .zero
    private var startZoom: CGFloat = 1.0
    private var startPan: CGSize = .zero
    private var lastPinchScale: CGFloat = 1.0
    private var isBlenderPanShiftHeld = false
    private var isOneFingerOrbitActive = false
    private var lastMultiTouchTime: CFTimeInterval = 0

    private weak var oneFingerPanRef: UIPanGestureRecognizer?
    private weak var pinchRef: UIPinchGestureRecognizer?
    private weak var threeFingerPanRef: UIPanGestureRecognizer?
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

    // WebSocket & reconnect state (main queue)
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var activeHost: String = ""
    private var activePort: Int = 8080
    private var activePin: String = ""
    private var hasConfigured = false
    private var isConnected = false
    private var shouldReconnect = false
    private var authFailed = false
    private var reconnectAttempt = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var inFlightSendCount = 0
    private static let maxInFlightSends = 64

    private let hoverRing: UIView = {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
        v.layer.cornerRadius = 14
        v.layer.borderWidth = 1.75
        v.layer.borderColor = UIColor.systemCyan.cgColor
        v.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.12)
        v.isUserInteractionEnabled = false
        v.isHidden = true

        let centerDot = UIView(frame: CGRect(x: 12, y: 12, width: 4, height: 4))
        centerDot.layer.cornerRadius = 2
        centerDot.backgroundColor = UIColor.white
        v.addSubview(centerDot)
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

        // 4. 3-Finger Pan = Blender Pan (Shift+MMB) or local pan
        let threeFingerPan = UIPanGestureRecognizer(target: self, action: #selector(handleThreeFingerPan(_:)))
        threeFingerPan.minimumNumberOfTouches = 3
        threeFingerPan.maximumNumberOfTouches = 3
        threeFingerPan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        threeFingerPan.delegate = self
        addGestureRecognizer(threeFingerPan)
        threeFingerPanRef = threeFingerPan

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

        // Prevent 3-finger Redo tap from firing 2-finger Undo tap first
        twoFingerTap.require(toFail: threeFingerTap)

        // 7. Apple Pencil Double-Tap & Squeeze
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
    }

    // MARK: - UIGestureRecognizerDelegate

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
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
        lastMultiTouchTime = CACurrentMediaTime()
        if isOneFingerOrbitActive {
            sendMouse(action: "up", button: "middle", point: recognizer.location(in: self))
            isOneFingerOrbitActive = false
        }

        if fingerGestureMode == .blenderViewport {
            if recognizer.state == .began {
                lastPinchScale = max(0.01, recognizer.scale)
            } else if recognizer.state == .changed {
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

        guard !allowFingerDraw, fingerGestureMode == .blenderViewport else { return }
        if (pinchRef?.state == .began || pinchRef?.state == .changed) ||
           (threeFingerPanRef?.state == .began || threeFingerPanRef?.state == .changed) ||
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

    @objc private func handleThreeFingerPan(_ recognizer: UIPanGestureRecognizer) {
        lastMultiTouchTime = CACurrentMediaTime()
        let loc = recognizer.location(in: self)
        if isOneFingerOrbitActive {
            sendMouse(action: "up", button: "middle", point: loc)
            isOneFingerOrbitActive = false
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
        sendKeyCombo([0x11, 0x5A]) // Ctrl + Z
    }

    @objc private func handleRedoTap() {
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

    // MARK: - WebSocket & Reconnect

    func updateConnection(host: String, port: Int, pin: String) {
        if hasConfigured && activeHost == host && activePort == port && activePin == pin {
            return
        }
        activeHost = host
        activePort = port
        activePin = pin
        hasConfigured = true
        authFailed = false
        reconnectAttempt = 0
        shouldReconnect = true
        openSocket()
    }

    func handleForegroundResume() {
        guard shouldReconnect, !authFailed, webSocketTask == nil else { return }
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
        guard !trimmedHost.isEmpty,
              (1...65535).contains(activePort),
              let url = URL(string: "ws://\(trimmedHost):\(activePort)") else {
            onStatusChange?("Érvénytelen PC cím vagy port")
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

    private func scheduleReconnect(status: String) {
        releaseAllInputs(sendToHost: false)
        teardownSocketImmediate()

        guard shouldReconnect, !authFailed else { return }

        let delay = min(8.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt = min(reconnectAttempt + 1, 10)
        onStatusChange?("\(status) · újracsatlakozás \(Int(delay)) mp...")

        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldReconnect, !self.authFailed else { return }
            self.openSocket()
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard session === self.urlSession, webSocketTask === self.webSocketTask else { return }
        onStatusChange?("Hitelesítés...")
        sendJSON(["type": "auth", "pin": activePin])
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
        guard session === self.urlSession, task === self.webSocketTask else { return }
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
                    self.scheduleReconnect(status: "WS megszakadt")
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
            onStatusChange?("Wacom Mód Aktív")
            sendJSON(["type": "register", "role": "ipad-pen"])

        case "auth-fail":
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
                let (nx, ny) = mapPointToNormalized(lastSentPoint)
                sendRawText(String(format: "p,leave,%.4f,%.4f,0.0000,0,0,0,0,%d,0",
                                   locale: Self.posixLocale, nx, ny, monitorIndex))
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

        if recognizer.state == .ended || recognizer.state == .cancelled {
            if !isContact {
                updateCursor(at: loc, contact: false, visible: false, scale: 1.0)
                if toolMode == .pen || toolMode == .eraser {
                    sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0, mode: toolMode)
                }
            }
            return
        }

        hasSeenHover = true
        if isContact { return }

        var tiltX = 0
        var tiltY = 0
        var twist = 0
        var zScale: CGFloat = 1.0
        if #available(iOS 16.4, *) {
            let az = recognizer.azimuthAngle(in: self)
            let alt = recognizer.altitudeAngle
            (tiltX, tiltY) = computeTilt(altitude: alt, azimuth: az)
            zScale = 0.75 + min(0.6, recognizer.zOffset * 0.6)
        }
        if #available(iOS 17.5, *) {
            twist = Int((recognizer.rollAngle * 180.0 / .pi).rounded())
        }

        switch recognizer.state {
        case .began, .changed:
            updateCursor(at: loc, contact: false, visible: true, scale: zScale)
            if toolMode == .middleMouse || toolMode == .rightMouse {
                sendMouse(action: "move", button: "", point: loc)
            } else {
                sendPen(state: "hover", point: loc, pressure: 0, tiltX: tiltX, tiltY: tiltY, twist: twist, mode: toolMode)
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
            sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0, mode: mode)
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
        } else if activeTouch == nil, allowFingerDraw, let finger = touches.first(where: { $0.type == .direct }) {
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
        updateCursor(at: loc, contact: true, visible: true, scale: 0.7)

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

        let (tx, ty) = contactTilt(for: touch)
        let twist = contactTwist(for: touch)
        let p = curvedPressure(touch)
        sendPen(state: "down", point: loc, pressure: p, tiltX: tx, tiltY: ty, twist: twist, mode: mode)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let mode = activeStrokeMode ?? toolMode

        if activeStrokeIsModal || mode == .middleMouse || mode == .rightMouse {
            let loc = touch.preciseLocation(in: self)
            updateCursor(at: loc, contact: true, visible: true, scale: 0.7)
            sendMouse(action: "move", button: "", point: loc)
            return
        }

        let list = event?.coalescedTouches(for: touch) ?? [touch]
        for t in list {
            let loc = t.preciseLocation(in: self)
            let (tx, ty) = contactTilt(for: t)
            let twist = contactTwist(for: t)
            let p = curvedPressure(t)
            sendPen(state: "move", point: loc, pressure: p, tiltX: tx, tiltY: ty, twist: twist, mode: mode)
        }
        // Update CoreAnimation cursor ring once per frame, outside the 240Hz coalesced loop.
        updateCursor(at: touch.preciseLocation(in: self), contact: true, visible: true, scale: 0.7)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let mode = activeStrokeMode ?? toolMode
        let wasModal = activeStrokeIsModal || isModalAdjust
        activeTouch = nil
        activeStrokeMode = nil
        activeStrokeIsModal = false
        isContact = false

        let loc = touch.preciseLocation(in: self)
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

        let (tx, ty) = contactTilt(for: touch)
        let twist = contactTwist(for: touch)
        sendPen(state: "up", point: loc, pressure: 0, tiltX: tx, tiltY: ty, twist: twist, mode: mode)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = activeTouch, touches.contains(touch) else { return }
        let mode = activeStrokeMode ?? toolMode
        let wasModal = activeStrokeIsModal || isModalAdjust
        activeTouch = nil
        activeStrokeMode = nil
        activeStrokeIsModal = false
        isContact = false

        let loc = touch.preciseLocation(in: self)
        updateCursor(at: loc, contact: false, visible: false, scale: 1.0)

        if wasModal {
            // Cancel modal adjustment without sending left-click confirm.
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
            sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0, mode: mode)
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
            return pow(raw, CGFloat(pressureGamma))
        }

        // Finger (.direct) touch: do not clobber hardwarePressureSupported.
        if pressureMode == .auto {
            return 1.0
        }

        // PressureMode.on: apply force curve for any touch reporting maximumPossibleForce > 0.
        guard touch.maximumPossibleForce > 0 else { return 1.0 }
        let raw = min(1.0, max(0.001, touch.force / touch.maximumPossibleForce))
        return pow(raw, CGFloat(pressureGamma))
    }

    private func contactTilt(for touch: UITouch) -> (Int, Int) {
        guard touch.type == .pencil else { return (0, 0) }
        return computeTilt(altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: self))
    }

    private func contactTwist(for touch: UITouch) -> Int {
        guard touch.type == .pencil else { return 0 }
        if #available(iOS 17.5, *) {
            return Int((touch.rollAngle * 180.0 / .pi).rounded())
        }
        return 0
    }

    private func computeTilt(altitude: CGFloat, azimuth: CGFloat) -> (Int, Int) {
        let zenith = max(0, min(.pi / 2.0 - 0.001, (.pi / 2.0) - altitude))
        let tx = atan(tan(zenith) * cos(azimuth)) * 180.0 / .pi
        let ty = atan(tan(zenith) * sin(azimuth)) * 180.0 / .pi
        return (Int(tx.rounded()), Int(ty.rounded()))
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
        if videoAspectRatio > stageRatio {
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

    private func mouseCsv(action: String, button: String, point: CGPoint) -> String {
        let (nx, ny) = mapPointToNormalized(point)
        if action == "move" {
            return String(format: "m,move,%.4f,%.4f,%d", locale: Self.posixLocale, nx, ny, monitorIndex)
        }
        return String(format: "m,%@,%@,%.4f,%.4f,%d", locale: Self.posixLocale, action, button, nx, ny, monitorIndex)
    }

    private func sendPen(
        state: String,
        point: CGPoint,
        pressure: CGFloat,
        tiltX: Int,
        tiltY: Int,
        twist: Int,
        mode: PenToolMode
    ) {
        guard isConnected, bounds.width > 0, bounds.height > 0 else { return }
        lastSentPoint = point
        isPenActiveOnHost = (state != "leave")
        let (nx, ny) = mapPointToNormalized(point)
        let eraserFlag = (mode == .eraser) ? 1 : 0
        let csv = String(
            format: "p,%@,%.4f,%.4f,%.4f,%d,%d,%d,0,%d,%d",
            locale: Self.posixLocale,
            state, nx, ny, pressure, tiltX, tiltY, twist, monitorIndex, eraserFlag
        )
        sendText(csv, droppable: state == "move" || state == "hover")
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
        if droppable && inFlightSendCount >= Self.maxInFlightSends {
            return
        }
        sendRawText(text)
    }

    private func sendRawText(_ text: String) {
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
