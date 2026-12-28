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
/// - 240Hz Pencil pressure/tilt with configurable pressure curve
/// - 2-finger pinch/pan local detail zoom & 2/3-finger tap Undo/Redo
/// - Apple Pencil double-tap (UIPencilInteraction)
final class PencilOverlayView: UIView, URLSessionWebSocketDelegate, UIPencilInteractionDelegate, UIGestureRecognizerDelegate {
    var onStatusChange: ((String) -> Void)?
    var onMonitorsReceived: (([String]) -> Void)?
    var onTransformChange: ((CGFloat, CGSize) -> Void)?
    var onDoubleTapAction: ((PencilDoubleTapAction) -> Void)?
    var onSqueezeAction: ((PencilSqueezeAction) -> Void)?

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

    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var isConnected = false
    private var isContact = false
    private var isModalAdjust = false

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

        // 3. 1-Finger Pan = Blender Orbit (MMB)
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

        // 4. 2-Finger Tap = Undo (Ctrl+Z)
        let twoFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoTap))
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(twoFingerTap)

        // 5. 3-Finger Tap = Redo (Ctrl+Shift+Z)
        let threeFingerTap = UITapGestureRecognizer(target: self, action: #selector(handleRedoTap))
        threeFingerTap.numberOfTouchesRequired = 3
        threeFingerTap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        addGestureRecognizer(threeFingerTap)

        // 6. Apple Pencil Double-Tap
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        addInteraction(pencilInteraction)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === oneFingerPanRef || otherGestureRecognizer === oneFingerPanRef {
            return false
        }
        return true
    }

    func beginModalAdjust(vks: [Int]) {
        isModalAdjust = true
        sendKeyCombo(vks)
        updateCursorStyle()
        onStatusChange?("Húzd a tollat a méret/erő állításához, majd emeld fel!")
    }

    func resetZoom() {
        zoomScale = 1.0
        panOffset = .zero
        onTransformChange?(zoomScale, panOffset)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        lastMultiTouchTime = CACurrentMediaTime()
        if isOneFingerOrbitActive {
            sendMouse(action: "up", button: "middle", point: recognizer.location(in: self))
            isOneFingerOrbitActive = false
        }
        if fingerGestureMode == .blenderViewport {
            if recognizer.state == .began {
                lastPinchScale = 1.0
            } else if recognizer.state == .changed {
                let delta = recognizer.scale - lastPinchScale
                if abs(delta) >= 0.04 {
                    let wheel = delta > 0 ? 120 : -120
                    sendWheel(wheel)
                    lastPinchScale = recognizer.scale
                }
            }
            return
        }

        if recognizer.state == .began {
            startZoom = zoomScale
        } else if recognizer.state == .changed {
            zoomScale = max(1.0, min(5.0, startZoom * recognizer.scale))
            if zoomScale <= 1.01 {
                zoomScale = 1.0
                panOffset = .zero
            }
            onTransformChange?(zoomScale, panOffset)
        }
    }

    @objc private func handleOneFingerOrbit(_ recognizer: UIPanGestureRecognizer) {
        if isModalAdjust {
            let loc = recognizer.location(in: self)
            switch recognizer.state {
            case .began, .changed:
                updateCursor(at: loc, contact: true, visible: true, scale: 1.1)
                sendMouse(action: "move", button: "", point: loc)
            case .ended, .cancelled:
                sendMouse(action: "down", button: "left", point: loc)
                sendMouse(action: "up", button: "left", point: loc)
                isModalAdjust = false
                updateCursorStyle()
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
                sendMouse(action: "up", button: "middle", point: recognizer.location(in: self))
                isOneFingerOrbitActive = false
            }
            return
        }

        let loc = recognizer.location(in: self)
        switch recognizer.state {
        case .began:
            isOneFingerOrbitActive = true
            sendMouse(action: "down", button: "middle", point: loc)
        case .changed:
            if isOneFingerOrbitActive {
                sendMouse(action: "move", button: "", point: loc)
            }
        case .ended, .cancelled:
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
        if isOneFingerOrbitActive {
            sendMouse(action: "up", button: "middle", point: recognizer.location(in: self))
            isOneFingerOrbitActive = false
        }
        if fingerGestureMode == .blenderViewport {
            let loc = recognizer.location(in: self)
            switch recognizer.state {
            case .began:
                isBlenderPanShiftHeld = true
                sendKeyDown(0x10) // Shift
                sendMouse(action: "down", button: "middle", point: loc)
            case .changed:
                sendMouse(action: "move", button: "", point: loc)
            case .ended, .cancelled:
                sendMouse(action: "up", button: "middle", point: loc)
                if isBlenderPanShiftHeld {
                    sendKeyUp(0x10)
                    isBlenderPanShiftHeld = false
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
                panOffset = CGSize(width: startPan.width + t.x, height: startPan.height + t.y)
                onTransformChange?(zoomScale, panOffset)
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

    // MARK: - WebSocket
    func connect(host: String, port: Int) {
        disconnect()
        guard let url = URL(string: "ws://\(host):\(port)") else { return }
        let config = URLSessionConfiguration.default
        urlSession = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        webSocketTask = urlSession?.webSocketTask(with: url)
        webSocketTask?.resume()
        onStatusChange?("WS csatlakozás...")
        listen()
    }

    func disconnect() {
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        isConnected = false
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        isConnected = true
        onStatusChange?("Wacom Mód Aktív")
        sendText("{\"type\":\"register\",\"role\":\"ipad-pen\"}")
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        isConnected = false
        onStatusChange?("WS bontva")
    }

    private func listen() {
        webSocketTask?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                if case .string(let text) = message,
                   let data = text.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let type = json["type"] as? String, type == "monitors",
                   let mons = json["monitors"] as? [String] {
                    DispatchQueue.main.async {
                        self.onMonitorsReceived?(mons)
                    }
                }
                self.listen()
            case .failure:
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.onStatusChange?("WS hiba")
                }
            }
        }
    }

    // MARK: - Hover & Touch
    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        if isContact { return }
        let loc = recognizer.location(in: self)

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
                sendPen(state: "hover", point: loc, pressure: 0, tiltX: tiltX, tiltY: tiltY, twist: twist)
            }
        case .ended, .cancelled:
            updateCursor(at: loc, contact: false, visible: false, scale: 1.0)
            if toolMode == .pen || toolMode == .eraser {
                sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0)
            }
        default:
            break
        }
    }

    private func acceptedTouch(in touches: Set<UITouch>) -> UITouch? {
        if let pencil = touches.first(where: { $0.type == .pencil }) {
            return pencil
        }
        if allowFingerDraw, let finger = touches.first(where: { $0.type == .direct }) {
            return finger
        }
        return nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = acceptedTouch(in: touches) else { return }
        isContact = true
        let loc = touch.preciseLocation(in: self)
        updateCursor(at: loc, contact: true, visible: true, scale: 0.7)

        if isModalAdjust {
            sendMouse(action: "move", button: "", point: loc)
            return
        }

        if toolMode == .middleMouse {
            sendMouse(action: "down", button: "middle", point: loc)
            return
        }
        if toolMode == .rightMouse {
            sendMouse(action: "down", button: "right", point: loc)
            return
        }

        let (tx, ty) = computeTilt(altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: self))
        let p = curvedPressure(touch)
        sendPen(state: "down", point: loc, pressure: p, tiltX: tx, tiltY: ty, twist: 0)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = acceptedTouch(in: touches) else { return }
        if isModalAdjust || toolMode == .middleMouse || toolMode == .rightMouse {
            let loc = touch.preciseLocation(in: self)
            updateCursor(at: loc, contact: true, visible: true, scale: 0.7)
            sendMouse(action: "move", button: "", point: loc)
            return
        }

        let list = event?.coalescedTouches(for: touch) ?? [touch]
        for t in list {
            let loc = t.preciseLocation(in: self)
            let (tx, ty) = computeTilt(altitude: t.altitudeAngle, azimuth: t.azimuthAngle(in: self))
            let p = curvedPressure(t)
            updateCursor(at: loc, contact: true, visible: true, scale: 0.7)
            sendPen(state: "move", point: loc, pressure: p, tiltX: tx, tiltY: ty, twist: 0)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = acceptedTouch(in: touches) else { return }
        isContact = false
        let loc = touch.preciseLocation(in: self)
        updateCursor(at: loc, contact: false, visible: true, scale: 1.0)

        if isModalAdjust {
            sendMouse(action: "down", button: "left", point: loc)
            sendMouse(action: "up", button: "left", point: loc)
            isModalAdjust = false
            updateCursorStyle()
            onStatusChange?("Wacom Mód Aktív")
            return
        }

        if toolMode == .middleMouse {
            sendMouse(action: "up", button: "middle", point: loc)
            return
        }
        if toolMode == .rightMouse {
            sendMouse(action: "up", button: "right", point: loc)
            return
        }

        let (tx, ty) = computeTilt(altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: self))
        sendPen(state: "up", point: loc, pressure: 0, tiltX: tx, tiltY: ty, twist: 0)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = acceptedTouch(in: touches) else { return }
        isContact = false
        let loc = touch.preciseLocation(in: self)
        updateCursor(at: loc, contact: false, visible: false, scale: 1.0)

        if toolMode == .middleMouse {
            sendMouse(action: "up", button: "middle", point: loc)
        } else if toolMode == .rightMouse {
            sendMouse(action: "up", button: "right", point: loc)
        } else {
            sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0)
        }
    }

    // MARK: - Helpers & Senders
    private func curvedPressure(_ touch: UITouch) -> CGFloat {
        // Disable pressure sensitivity on incompatible iPads / styluses (e.g. Apple Pencil USB-C where maximumPossibleForce == 0)
        if touch.maximumPossibleForce <= 0 {
            hardwarePressureSupported = false
            return 1.0
        }
        hardwarePressureSupported = true
        if pressureMode == .off {
            return 1.0
        }
        let raw = min(1.0, max(0.05, touch.force / touch.maximumPossibleForce))
        return pow(raw, CGFloat(pressureGamma))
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

    private func sendPen(state: String, point: CGPoint, pressure: CGFloat, tiltX: Int, tiltY: Int, twist: Int) {
        guard isConnected, bounds.width > 0, bounds.height > 0 else { return }
        let (nx, ny) = mapPointToNormalized(point)
        let eraserFlag = (toolMode == .eraser) ? 1 : 0
        let csv = String(format: "p,%@,%.4f,%.4f,%.4f,%d,%d,%d,0,%d,%d",
                         state, nx, ny, pressure, tiltX, tiltY, twist, monitorIndex, eraserFlag)
        sendText(csv)
    }

    private func sendMouse(action: String, button: String, point: CGPoint) {
        guard isConnected, bounds.width > 0, bounds.height > 0 else { return }
        let (nx, ny) = mapPointToNormalized(point)
        if action == "move" {
            sendText(String(format: "m,move,%.4f,%.4f,%d", nx, ny, monitorIndex))
        } else {
            sendText(String(format: "m,%@,%@,%.4f,%.4f,%d", action, button, nx, ny, monitorIndex))
        }
    }

    func sendKeyDown(_ vk: Int) {
        guard isConnected else { return }
        sendText("k,down,\(vk)")
    }

    func sendKeyUp(_ vk: Int) {
        guard isConnected else { return }
        sendText("k,up,\(vk)")
    }

    func sendKeyCombo(_ vks: [Int]) {
        guard isConnected, !vks.isEmpty else { return }
        let joined = vks.map(String.init).joined(separator: "+")
        sendText("k,tap,\(joined)")
    }

    func sendWheel(_ delta: Int) {
        guard isConnected else { return }
        sendText("m,wheel,\(delta)")
    }

    private func sendText(_ text: String) {
        webSocketTask?.send(.string(text)) { _ in }
    }
}
