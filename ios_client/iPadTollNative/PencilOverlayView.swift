import UIKit

/// Native UIKit overlay that captures true Apple Pencil Hover (UIHoverGestureRecognizer)
/// and 240Hz Pencil touch/pressure/tilt (UITouch) without Safari WebKit limitations.
final class PencilOverlayView: UIView, URLSessionWebSocketDelegate {
    var onStatusChange: ((String) -> Void)?
    var onMonitorsReceived: (([String]) -> Void)?
    var monitorIndex: Int = 0
    var videoAspectRatio: CGFloat = 16.0 / 9.0

    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var isConnected = false
    private var isContact = false
    private var barrelPressed = false

    private let cursorDot: UIView = {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 14, height: 14))
        v.layer.cornerRadius = 7
        v.layer.borderWidth = 2
        v.layer.borderColor = UIColor.systemCyan.cgColor
        v.backgroundColor = UIColor.systemCyan.withAlphaComponent(0.2)
        v.isUserInteractionEnabled = false
        v.isHidden = true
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
        isMultipleTouchEnabled = false
        addSubview(cursorDot)

        // Native iPadOS Apple Pencil Hover recognizer
        if #available(iOS 13.0, *) {
            let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleHover(_:)))
            hover.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
            addGestureRecognizer(hover)
        }
    }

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
        onStatusChange?("WS OK (Natív Pencil)")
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

    @objc private func handleHover(_ recognizer: UIHoverGestureRecognizer) {
        if isContact { return }
        let loc = recognizer.location(in: self)

        var tiltX = 0
        var tiltY = 0
        var twist = 0
        if #available(iOS 16.4, *) {
            let az = recognizer.azimuthAngle(in: self)
            let alt = recognizer.altitudeAngle
            (tiltX, tiltY) = computeTilt(altitude: alt, azimuth: az)
        }
        if #available(iOS 17.5, *) {
            twist = Int((recognizer.rollAngle * 180.0 / .pi).rounded())
        }

        switch recognizer.state {
        case .began, .changed:
            updateDot(at: loc, contact: false, visible: true)
            sendPen(state: "hover", point: loc, pressure: 0, tiltX: tiltX, tiltY: tiltY, twist: twist)
        case .ended, .cancelled:
            updateDot(at: loc, contact: false, visible: false)
            sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0)
        default:
            break
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, touch.type == .pencil else { return }
        isContact = true
        let loc = touch.preciseLocation(in: self)
        let (tx, ty) = computeTilt(altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: self))
        let p = normalizedPressure(touch)
        updateDot(at: loc, contact: true, visible: true)
        sendPen(state: "down", point: loc, pressure: p, tiltX: tx, tiltY: ty, twist: 0)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, touch.type == .pencil else { return }
        let list = event?.coalescedTouches(for: touch) ?? [touch]
        for t in list {
            let loc = t.preciseLocation(in: self)
            let (tx, ty) = computeTilt(altitude: t.altitudeAngle, azimuth: t.azimuthAngle(in: self))
            let p = normalizedPressure(t)
            updateDot(at: loc, contact: true, visible: true)
            sendPen(state: "move", point: loc, pressure: p, tiltX: tx, tiltY: ty, twist: 0)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, touch.type == .pencil else { return }
        isContact = false
        let loc = touch.preciseLocation(in: self)
        let (tx, ty) = computeTilt(altitude: touch.altitudeAngle, azimuth: touch.azimuthAngle(in: self))
        updateDot(at: loc, contact: false, visible: true)
        sendPen(state: "up", point: loc, pressure: 0, tiltX: tx, tiltY: ty, twist: 0)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first, touch.type == .pencil else { return }
        isContact = false
        let loc = touch.preciseLocation(in: self)
        updateDot(at: loc, contact: false, visible: false)
        sendPen(state: "leave", point: loc, pressure: 0, tiltX: 0, tiltY: 0, twist: 0)
    }

    private func normalizedPressure(_ touch: UITouch) -> CGFloat {
        guard touch.maximumPossibleForce > 0 else { return 0.5 }
        return min(1.0, max(0.01, touch.force / touch.maximumPossibleForce))
    }

    private func computeTilt(altitude: CGFloat, azimuth: CGFloat) -> (Int, Int) {
        let zenith = max(0, min(.pi / 2.0 - 0.001, (.pi / 2.0) - altitude))
        let tx = atan(tan(zenith) * cos(azimuth)) * 180.0 / .pi
        let ty = atan(tan(zenith) * sin(azimuth)) * 180.0 / .pi
        return (Int(tx.rounded()), Int(ty.rounded()))
    }

    private func updateDot(at point: CGPoint, contact: Bool, visible: Bool) {
        cursorDot.isHidden = !visible
        cursorDot.center = point
        cursorDot.layer.borderColor = (contact ? UIColor.systemGreen : UIColor.systemCyan).cgColor
        cursorDot.backgroundColor = (contact ? UIColor.systemGreen : UIColor.systemCyan).withAlphaComponent(contact ? 0.45 : 0.2)
    }

    private func sendPen(state: String, point: CGPoint, pressure: CGFloat, tiltX: Int, tiltY: Int, twist: Int) {
        guard isConnected, bounds.width > 0, bounds.height > 0 else { return }
        // Map point into the aspect-fitted video rect (object-fit: contain)
        let sw = bounds.width
        let sh = bounds.height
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

        let nx = min(1.0, max(0.0, (point.x - rx) / rw))
        let ny = min(1.0, max(0.0, (point.y - ry) / rh))
        let csv = String(format: "p,%@,%.4f,%.4f,%.4f,%d,%d,%d,%d,%d",
                         state, nx, ny, pressure, tiltX, tiltY, twist, barrelPressed ? 1 : 0, monitorIndex)
        sendText(csv)
    }

    private func sendText(_ text: String) {
        webSocketTask?.send(.string(text)) { _ in }
    }
}
