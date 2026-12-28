import UIKit
import AVFoundation
import CoreMedia
import SwiftUI

/// Thread-safe one-shot guard used to cancel and invalidate a retiring WebSocket task/session
/// after flushing `stop-stream` without retaining `NativeH264View`.
private final class OneShotTeardown {
    private let lock = NSLock()
    private var completed = false
    private let task: URLSessionWebSocketTask?
    private let session: URLSession?

    init(task: URLSessionWebSocketTask?, session: URLSession?) {
        self.task = task
        self.session = session
    }

    func execute() {
        lock.lock()
        if completed {
            lock.unlock()
            return
        }
        completed = true
        lock.unlock()

        task?.cancel(with: .goingAway, reason: nil)
        session?.invalidateAndCancel()
    }
}

/// Hardware H.264 / HEVC VideoToolbox decoder using AVSampleBufferDisplayLayer.
/// Supports v2.0 length-prefixed `0x03` (H.264 AVCC), `0x04` (HEVC HVCC), `0x02` (JPEG),
/// and legacy `0x01` (single H.264 NAL) over TLS 1.3 `wss://`, plain `ws://`, or USB-C `usbmuxd`.
final class NativeH264View: UIView, URLSessionWebSocketDelegate {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    private var cachedDisplayLayer: AVSampleBufferDisplayLayer!

    var onError: ((String) -> Void)?
    var onVideoAspect: ((CGFloat) -> Void)?
    var onTelemetry: ((StreamTelemetry) -> Void)?
    var onAuthFailure: ((String) -> Void)?
    var onTokenReceived: ((String) -> Void)?
    var onDiagnostic: ((DiagnosticNotice) -> Void)?
    var onVirtualDisplay: ((Bool, Int, [String], String) -> Void)?
    weak var usbManager: UsbListenerManager?

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxWebSocketMessageBytes = 16 * 1024 * 1024

    // Dedicated serial .userInteractive queue for WebSocket, H.264/HEVC enqueue, and JPEG decode.
    private let decodeQueue = DispatchQueue(label: "com.ipadtoll.video.decode", qos: .userInteractive)
    private lazy var sessionQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.ipadtoll.video.ws"
        q.qualityOfService = .userInteractive
        q.maxConcurrentOperationCount = 1
        q.underlyingQueue = decodeQueue
        return q
    }()

    // All properties below are accessed exclusively on `decodeQueue` (except deinit).
    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var pingTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?

    private var hasConfigured = false
    private var activeTransport: ConnectionTransport = .wifi
    private var activeHost: String = ""
    private var activePort: Int = 8080
    private var activePin: String = ""
    private var activeToken: String = ""
    private var activeDeviceId: String = ""
    private var activeFingerprint: String = ""
    private var activeUseTLS: Bool = true
    private var activeMonitor: Int = 0
    private var activeFps: Int = 60
    private var activeMbps: Int = 30
    private var activeShowCursor: Bool = false
    private var activeCodec: VideoCodecChoice = .auto
    private var activePreset: QualityPreset = .balanced
    private var activeCrop: CropRect = .full

    private var shouldReconnect = false
    private var isAuthenticated = false
    private var authFailed = false
    private var triedTokenAuth = false
    private var triedPinAuth = false
    private var pinningRejected = false
    private var reconnectAttempt = 0

    private var lastDecodeMs: Double = 0
    private var localFrameCount: Int = 0
    private var lastFpsTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var localFps: Int = 0
    private var lastReportedAspect: CGFloat = 0
    private var isShowingJpeg = false

    // H.264 / HEVC parameter sets
    private enum ActiveDecoderCodec {
        case none, h264, hevc
    }
    private var decoderCodec: ActiveDecoderCodec = .none
    private var h264Sps: Data?
    private var h264Pps: Data?
    private var hevcVps: Data?
    private var hevcSps: Data?
    private var hevcPps: Data?
    private var formatDescription: CMVideoFormatDescription?
    private var awaitingIdr: Bool = true

    private let jpegImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
        iv.clipsToBounds = true
        iv.backgroundColor = .clear
        iv.isUserInteractionEnabled = false
        iv.isHidden = true
        return iv
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        cachedDisplayLayer = (layer as! AVSampleBufferDisplayLayer)
        backgroundColor = .black
        cachedDisplayLayer.videoGravity = .resizeAspect
        isUserInteractionEnabled = false
        jpegImageView.frame = bounds
        jpegImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(jpegImageView)
    }

    deinit {
        pingTimer?.cancel()
        pingTimer = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
    }

    // MARK: - Public Control

    func updateConfiguration(
        transport: ConnectionTransport,
        host: String,
        port: Int,
        pin: String,
        token: String,
        deviceId: String,
        fingerprint: String,
        useTLS: Bool,
        monitor: Int,
        fps: Int,
        mbps: Int,
        showCursor: Bool,
        codec: VideoCodecChoice,
        preset: QualityPreset,
        crop: CropRect
    ) {
        decodeQueue.async { [weak self] in
            guard let self else { return }

            let endpointChanged = !self.hasConfigured
                || self.activeTransport != transport
                || self.activeHost != host
                || self.activePort != port
                || self.activePin != pin
                || self.activeFingerprint != fingerprint
                || self.activeUseTLS != useTLS

            let streamParamsChanged = self.activeMonitor != monitor
                || self.activeFps != fps
                || self.activeMbps != mbps
                || self.activeShowCursor != showCursor
                || self.activeCodec != codec
                || self.activePreset != preset

            let cropChanged = self.activeCrop != crop

            self.activeTransport = transport
            self.activeHost = host
            self.activePort = port
            self.activePin = pin
            if !token.isEmpty { self.activeToken = token }
            self.activeDeviceId = deviceId
            self.activeFingerprint = fingerprint
            self.activeUseTLS = useTLS
            self.activeMonitor = monitor
            self.activeFps = fps
            self.activeMbps = mbps
            self.activeShowCursor = showCursor
            self.activeCodec = codec
            self.activePreset = preset
            self.activeCrop = crop
            self.hasConfigured = true

            if endpointChanged {
                self.authFailed = false
                self.pinningRejected = false
                self.reconnectAttempt = 0
                self.shouldReconnect = true
                if transport == .usb {
                    self.startUsbModeOnQueue()
                } else {
                    self.openSocketOnQueue()
                }
            } else if streamParamsChanged {
                self.resetDecoderStateOnQueue()
                if self.isAuthenticated {
                    self.sendStartStreamOnQueue()
                }
            } else if cropChanged {
                self.resetDecoderStateOnQueue()
                if self.isAuthenticated {
                    self.sendSetCropOnQueue()
                }
            }
        }
    }

    func requestVirtualDisplay(enable: Bool, width: Int, height: Int) {
        decodeQueue.async { [weak self] in
            guard let self, self.isAuthenticated else { return }
            self.sendJSONOnQueue([
                "type": "ipad-display",
                "enable": enable,
                "width": width,
                "height": height
            ])
        }
    }

    func setFillsScreen(_ fill: Bool) {
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        let jpegMode: UIView.ContentMode = fill ? .scaleAspectFill : .scaleAspectFit
        let apply = {
            self.cachedDisplayLayer.videoGravity = gravity
            self.jpegImageView.contentMode = jpegMode
        }
        if Thread.isMainThread {
            apply()
        } else {
            DispatchQueue.main.async(execute: apply)
        }
    }

    func handleForegroundResume() {
        decodeQueue.async { [weak self] in
            guard let self, self.shouldReconnect, !self.authFailed else { return }
            self.cachedDisplayLayer.flush()
            self.awaitingIdr = true
            if self.activeTransport == .usb {
                self.sendStartStreamOnQueue()
                return
            }
            if self.isAuthenticated, self.webSocketTask != nil {
                self.sendStartStreamOnQueue()
            } else if self.webSocketTask == nil {
                self.reconnectWorkItem?.cancel()
                self.reconnectWorkItem = nil
                self.openSocketOnQueue()
            }
        }
    }

    func disconnect(flushStop: Bool = true) {
        decodeQueue.async { [weak self] in
            guard let self else { return }
            self.shouldReconnect = false
            self.hasConfigured = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            if self.activeTransport == .usb {
                self.stopPingTimerOnQueue()
                if flushStop {
                    self.usbManager?.sendText("{\"type\":\"stop-stream\"}")
                }
                self.isAuthenticated = false
            } else {
                self.teardownSocketOnQueue(flushStop: flushStop)
            }
            self.resetDecoderStateOnQueue()
        }
    }

    /// Feeds binary video frames arriving over the USB-C `NWListener` directly into the decoder queue.
    func ingestExternalBinaryPacket(_ data: Data) {
        decodeQueue.async { [weak self] in
            self?.handleVideoPacketOnQueue(data)
        }
    }

    /// Feeds JSON control messages arriving over USB-C directly into the control handler.
    func ingestExternalControlMessage(_ text: String) {
        decodeQueue.async { [weak self] in
            self?.handleControlMessageOnQueue(text)
        }
    }

    // MARK: - USB-C Mode (decodeQueue)

    private func startUsbModeOnQueue() {
        teardownSocketOnQueue(flushStop: false)
        resetDecoderStateOnQueue()
        isAuthenticated = true
        authFailed = false
        pinningRejected = false
        sendJSONOnQueue(["type": "register", "role": "ipad-video"])
        sendStartStreamOnQueue()
        startPingTimerOnQueue()
    }

    // MARK: - Wi-Fi WebSocket Connection & Reconnect (decodeQueue)

    private func openSocketOnQueue() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        teardownSocketOnQueue(flushStop: false)
        resetDecoderStateOnQueue()

        let trimmedHost = activeHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = activeUseTLS ? "wss" : "ws"
        guard !trimmedHost.isEmpty,
              (1...65535).contains(activePort),
              let url = URL(string: "\(scheme)://\(trimmedHost):\(activePort)") else {
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Érvénytelen PC cím vagy port")
            }
            return
        }

        if activeUseTLS && TLSPinning.normalize(activeFingerprint).isEmpty {
            authFailed = true
            shouldReconnect = false
            DispatchQueue.main.async { [weak self] in
                self?.onError?("TLS ujjlenyomat hiányzik — olvasd be a QR-kódot!")
                self?.onAuthFailure?("TLS ujjlenyomat hiányzik")
            }
            return
        }

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config, delegate: self, delegateQueue: sessionQueue)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = Self.maxWebSocketMessageBytes

        self.urlSession = session
        self.webSocketTask = task
        self.isAuthenticated = false
        self.triedTokenAuth = false
        self.triedPinAuth = false
        self.pinningRejected = false

        task.resume()
        listenOnQueue(task: task)

        decodeQueue.asyncAfter(deadline: .now() + 4.0) { [weak self] in
            guard let self, self.webSocketTask === task, !self.isAuthenticated, !self.authFailed else { return }
            DispatchQueue.main.async {
                self.onError?("A PC nem válaszol. Ellenőrizd a Windows tűzfalat: a tálcán jobb klikk → „Tűzfal ellenőrzése”, és engedélyezd a TCP \(self.activePort) portot.")
            }
        }
    }

    private func teardownSocketOnQueue(flushStop: Bool) {
        stopPingTimerOnQueue()
        let oldTask = webSocketTask
        let oldSession = urlSession
        let wasAuthenticated = isAuthenticated
        webSocketTask = nil
        urlSession = nil
        isAuthenticated = false

        guard oldTask != nil || oldSession != nil else { return }

        if flushStop, wasAuthenticated, let task = oldTask {
            let teardown = OneShotTeardown(task: task, session: oldSession)
            task.send(.string("{\"type\":\"stop-stream\"}")) { _ in
                teardown.execute()
            }
            decodeQueue.asyncAfter(deadline: .now() + 0.15) {
                teardown.execute()
            }
        } else {
            oldTask?.cancel(with: .goingAway, reason: nil)
            oldSession?.invalidateAndCancel()
        }
    }

    private func failPinningOnQueue() {
        authFailed = true
        shouldReconnect = false
        isAuthenticated = false
        stopPingTimerOnQueue()
        teardownSocketOnQueue(flushStop: false)
        resetDecoderStateOnQueue()
        DispatchQueue.main.async { [weak self] in
            self?.onError?("TLS tanúsítvány ujjlenyomat eltérés — olvasd be újra a QR-kódot!")
            self?.onAuthFailure?("TLS tanúsítvány eltérés")
        }
    }

    private func scheduleReconnectOnQueue(reason: String) {
        if pinningRejected {
            failPinningOnQueue()
            return
        }
        stopPingTimerOnQueue()
        teardownSocketOnQueue(flushStop: false)
        resetDecoderStateOnQueue()

        guard shouldReconnect, !authFailed, activeTransport == .wifi else { return }

        let delay = min(8.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt = min(reconnectAttempt + 1, 10)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            var msg = "\(reason) · újracsatlakozás \(Int(delay)) mp..."
            if self.reconnectAttempt >= 2 {
                msg += " Ha a PC nem elérhető, ellenőrizd a Windows tűzfal TCP \(self.activePort) szabályát."
            }
            self.onError?(msg)
        }

        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldReconnect, !self.authFailed, self.activeTransport == .wifi else { return }
            self.openSocketOnQueue()
        }
        reconnectWorkItem = work
        decodeQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startPingTimerOnQueue() {
        stopPingTimerOnQueue()
        let timer = DispatchSource.makeTimerSource(queue: decodeQueue)
        timer.schedule(deadline: .now() + 1.0, repeating: 1.0)
        timer.setEventHandler { [weak self] in
            guard let self, self.isAuthenticated else { return }
            let nowMs = CACurrentMediaTime() * 1000.0
            let ping = String(format: "{\"type\":\"ping\",\"t\":%.2f}", locale: Self.posixLocale, nowMs)
            self.sendRawTextOnQueue(ping)
        }
        pingTimer = timer
        timer.resume()
    }

    private func stopPingTimerOnQueue() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func sendRawTextOnQueue(_ text: String) {
        if activeTransport == .usb {
            usbManager?.sendText(text)
        } else {
            webSocketTask?.send(.string(text)) { _ in }
        }
    }

    private func sendJSONOnQueue(_ payload: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        sendRawTextOnQueue(text)
    }

    private func sendAuthOnQueue() {
        if !activeToken.isEmpty && !triedTokenAuth {
            triedTokenAuth = true
            sendJSONOnQueue([
                "type": "auth",
                "token": activeToken,
                "deviceId": activeDeviceId
            ])
        } else {
            triedPinAuth = true
            sendJSONOnQueue([
                "type": "auth",
                "pin": activePin,
                "deviceId": activeDeviceId,
                "deviceName": "iPad"
            ])
        }
    }

    private func sendStartStreamOnQueue() {
        sendJSONOnQueue([
            "type": "start-stream",
            "monitor": activeMonitor,
            "fps": activeFps,
            "mbps": activeMbps,
            "cursor": activeShowCursor ? 1 : 0,
            "codec": activeCodec.rawValue,
            "preset": activePreset.rawValue,
            "crop": activeCrop.toDictionary()
        ])
    }

    private func sendSetCropOnQueue() {
        let c = activeCrop.clamped()
        sendJSONOnQueue([
            "type": "set-crop",
            "x": c.x,
            "y": c.y,
            "w": c.w,
            "h": c.h
        ])
    }

    private func resetDecoderStateOnQueue() {
        decoderCodec = .none
        h264Sps = nil
        h264Pps = nil
        hevcVps = nil
        hevcSps = nil
        hevcPps = nil
        formatDescription = nil
        awaitingIdr = true
        lastReportedAspect = 0
        localFrameCount = 0
        localFps = 0
        lastFpsTimestamp = CACurrentMediaTime()
        cachedDisplayLayer.flushAndRemoveImage()

        let hadJpeg = isShowingJpeg
        isShowingJpeg = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if hadJpeg || !self.jpegImageView.isHidden || self.jpegImageView.image != nil {
                self.jpegImageView.isHidden = true
                self.jpegImageView.image = nil
            }
        }
    }

    // MARK: - URLSessionDelegate / URLSessionWebSocketDelegate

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
        sendAuthOnQueue()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        guard session === self.urlSession, webSocketTask === self.webSocketTask else { return }
        scheduleReconnectOnQueue(reason: "Videó kapcsolat bontva")
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        if pinningRejected && !authFailed {
            failPinningOnQueue()
            return
        }
        guard session === self.urlSession, task === self.webSocketTask else { return }
        if let err = error as NSError?,
           err.domain == NSURLErrorDomain,
           (err.code == NSURLErrorCancelled || err.code == NSURLErrorServerCertificateUntrusted),
           activeUseTLS, !authFailed, shouldReconnect {
            failPinningOnQueue()
            return
        }
        if error != nil {
            scheduleReconnectOnQueue(reason: "Videó hálózati hiba")
        }
    }

    // MARK: - Receive & Decode Loop (decodeQueue)

    private func listenOnQueue(task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self, task === self.webSocketTask else { return }
            switch result {
            case .success(let message):
                switch message {
                case .data(let packet):
                    self.handleVideoPacketOnQueue(packet)
                case .string(let text):
                    self.handleControlMessageOnQueue(text)
                @unknown default:
                    break
                }
                if task === self.webSocketTask {
                    self.listenOnQueue(task: task)
                }
            case .failure:
                if task === self.webSocketTask {
                    if self.pinningRejected {
                        self.failPinningOnQueue()
                    } else {
                        self.scheduleReconnectOnQueue(reason: "Videó kapcsolat megszakadt")
                    }
                }
            }
        }
    }

    private func handleControlMessageOnQueue(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "auth-ok":
            isAuthenticated = true
            authFailed = false
            reconnectAttempt = 0
            if let token = (json["token"] as? String) ?? (json["deviceToken"] as? String),
               !token.isEmpty, token != "usb" {
                activeToken = token
                DispatchQueue.main.async { [weak self] in
                    self?.onTokenReceived?(token)
                }
            }
            sendJSONOnQueue(["type": "register", "role": "ipad-video"])
            sendStartStreamOnQueue()
            startPingTimerOnQueue()

        case "auth-fail":
            if triedTokenAuth && !triedPinAuth && !activePin.isEmpty {
                activeToken = ""
                sendAuthOnQueue()
                return
            }
            authFailed = true
            shouldReconnect = false
            isAuthenticated = false
            let msg = (json["msg"] as? String) ?? "Érvénytelen PIN kód"
            teardownSocketOnQueue(flushStop: false)
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Hitelesítési hiba: \(msg)")
                self?.onAuthFailure?(msg)
            }

        case "monitors":
            if let mons = json["monitors"] as? [String] {
                DispatchQueue.main.async { [weak self] in
                    self?.onVirtualDisplay?(true, -1, mons, "")
                }
            }

        case "virtual-display":
            let enabled = (json["enabled"] as? Bool) ?? false
            let monitor = (json["monitor"] as? Int) ?? 0
            let mons = (json["monitors"] as? [String]) ?? []
            let msg = (json["msg"] as? String) ?? ""
            DispatchQueue.main.async { [weak self] in
                self?.onVirtualDisplay?(enabled, monitor, mons, msg)
            }

        case "diagnostic":
            let code = (json["code"] as? String) ?? "info"
            let msg = (json["msg"] as? String) ?? ""
            if !msg.isEmpty {
                DispatchQueue.main.async { [weak self] in
                    self?.onDiagnostic?(DiagnosticNotice(code: code, message: msg))
                }
            }

        case "stream-error", "nvenc-error":
            let msg = (json["msg"] as? String) ?? text
            DispatchQueue.main.async { [weak self] in
                self?.onError?(msg)
            }

        case "pong":
            let tSent: Double
            if let d = json["t"] as? Double {
                tSent = d
            } else if let i = json["t"] as? Int {
                tSent = Double(i)
            } else {
                return
            }
            let rtt = max(0, (CACurrentMediaTime() * 1000.0) - tSent)
            let encMs = (json["encMs"] as? Double) ?? Double(json["encMs"] as? Int ?? 0)
            let capToSendMs = (json["capToSendMs"] as? Int) ?? Int(encMs.rounded())
            let hostFps = (json["fps"] as? Int) ?? 0
            let bitrateMbps = (json["bitrateMbps"] as? Double) ?? Double(json["bitrateMbps"] as? Int ?? 0)
            let encoder = (json["encoder"] as? String) ?? ""
            let codec = (json["codec"] as? String) ?? ""
            let transport = (json["transport"] as? String) ?? (activeTransport == .usb ? "usb" : "wifi")
            let totalMs = Int((rtt / 2.0 + Double(capToSendMs) + lastDecodeMs).rounded())
            let fpsOut = hostFps > 0 ? hostFps : localFps

            let telemetry = StreamTelemetry(
                latencyMs: totalMs,
                capToSendMs: capToSendMs,
                fps: fpsOut,
                bitrateMbps: bitrateMbps,
                encoder: encoder,
                codec: codec,
                transport: transport
            )
            DispatchQueue.main.async { [weak self] in
                self?.onTelemetry?(telemetry)
            }

        default:
            break
        }
    }

    private func recordLocalFrameOnQueue(decodeMs: Double) {
        lastDecodeMs = decodeMs
        localFrameCount += 1
        let now = CACurrentMediaTime()
        let elapsed = now - lastFpsTimestamp
        if elapsed >= 1.0 {
            localFps = Int((Double(localFrameCount) / elapsed).rounded())
            localFrameCount = 0
            lastFpsTimestamp = now
        }
    }

    private func reportAspectIfNeededOnQueue(_ aspect: CGFloat) {
        guard aspect.isFinite, aspect > 0.1, abs(aspect - lastReportedAspect) > 0.001 else { return }
        lastReportedAspect = aspect
        DispatchQueue.main.async { [weak self] in
            self?.onVideoAspect?(aspect)
        }
    }

    private func handleVideoPacketOnQueue(_ packet: Data) {
        guard packet.count > 1 else { return }
        let kind = packet[0]

        switch kind {
        case 0x03:
            handleLengthPrefixedFrameOnQueue(packet, isHevc: false)
        case 0x04:
            handleLengthPrefixedFrameOnQueue(packet, isHevc: true)
        case 0x02:
            handleJpegPacketOnQueue(packet)
        case 0x01:
            handleLegacyH264NalOnQueue(packet.subdata(in: 1..<packet.count))
        default:
            return
        }
    }

    // MARK: - v2.0 Length-Prefixed H.264 (0x03) & HEVC (0x04)

    private func handleLengthPrefixedFrameOnQueue(_ packet: Data, isHevc: Bool) {
        // 12-byte header: [0]=type, [1]=flags, [2..9]=capTimestampMs (LE), [10..11]=encMs (LE)
        guard packet.count > 16 else { return }
        let t0 = CACurrentMediaTime()
        let flags = packet[1]
        var isKeyframe = (flags & 0x01) != 0

        let targetCodec: ActiveDecoderCodec = isHevc ? .hevc : .h264
        if decoderCodec != targetCodec {
            decoderCodec = targetCodec
            h264Sps = nil
            h264Pps = nil
            hevcVps = nil
            hevcSps = nil
            hevcPps = nil
            formatDescription = nil
            awaitingIdr = true
            cachedDisplayLayer.flush()
        }

        var vclBuffer = Data()
        vclBuffer.reserveCapacity(packet.count - 12)
        var paramSetsUpdated = false

        var offset = 12
        let total = packet.count
        while offset + 4 <= total {
            let nalLen = Int(
                (UInt32(packet[offset]) << 24)
                | (UInt32(packet[offset + 1]) << 16)
                | (UInt32(packet[offset + 2]) << 8)
                | UInt32(packet[offset + 3])
            )
            offset += 4
            guard nalLen > 0, offset + nalLen <= total else { break }

            let nalStart = offset
            let nalEnd = offset + nalLen
            offset = nalEnd

            let firstByte = packet[nalStart]
            if isHevc {
                let nalType = (firstByte >> 1) & 0x3F
                switch nalType {
                case 32: // VPS
                    let vps = packet.subdata(in: nalStart..<nalEnd)
                    if hevcVps != vps {
                        hevcVps = vps
                        hevcSps = nil
                        hevcPps = nil
                        formatDescription = nil
                        awaitingIdr = true
                        paramSetsUpdated = true
                    }
                case 33: // SPS
                    let sps = packet.subdata(in: nalStart..<nalEnd)
                    if hevcSps != sps {
                        hevcSps = sps
                        hevcPps = nil
                        formatDescription = nil
                        awaitingIdr = true
                        paramSetsUpdated = true
                    }
                case 34: // PPS
                    let pps = packet.subdata(in: nalStart..<nalEnd)
                    if hevcPps != pps {
                        hevcPps = pps
                        formatDescription = nil
                        awaitingIdr = true
                        paramSetsUpdated = true
                    }
                case 35, 39, 40: // AUD / SEI
                    break
                default:
                    if (16...21).contains(nalType) {
                        isKeyframe = true
                    }
                    vclBuffer.append(packet.subdata(in: (nalStart - 4)..<nalEnd))
                }
            } else {
                let nalType = firstByte & 0x1F
                switch nalType {
                case 7: // SPS
                    let sps = packet.subdata(in: nalStart..<nalEnd)
                    if h264Sps != sps {
                        h264Sps = sps
                        h264Pps = nil
                        formatDescription = nil
                        awaitingIdr = true
                        paramSetsUpdated = true
                    }
                case 8: // PPS
                    let pps = packet.subdata(in: nalStart..<nalEnd)
                    if h264Pps != pps {
                        h264Pps = pps
                        formatDescription = nil
                        awaitingIdr = true
                        paramSetsUpdated = true
                    }
                case 6, 9: // SEI / AUD
                    break
                default:
                    if nalType == 5 {
                        isKeyframe = true
                    }
                    vclBuffer.append(packet.subdata(in: (nalStart - 4)..<nalEnd))
                }
            }
        }

        if paramSetsUpdated || formatDescription == nil {
            if isHevc {
                rebuildHevcFormatDescriptionOnQueue()
            } else {
                rebuildH264FormatDescriptionOnQueue()
            }
        }

        guard !vclBuffer.isEmpty, let fmt = formatDescription else { return }

        if cachedDisplayLayer.status == .failed {
            cachedDisplayLayer.flush()
            awaitingIdr = true
        }
        if awaitingIdr && !isKeyframe {
            return
        }

        if !cachedDisplayLayer.isReadyForMoreMediaData {
            if isKeyframe {
                cachedDisplayLayer.flush()
                guard cachedDisplayLayer.isReadyForMoreMediaData else {
                    awaitingIdr = true
                    return
                }
            } else {
                awaitingIdr = true
                return
            }
        }

        hideJpegIfVisibleOnQueue()

        if enqueueLengthPrefixedBufferOnQueue(avccOrHvcc: vclBuffer, formatDescription: fmt, isKeyframe: isKeyframe) {
            if isKeyframe {
                awaitingIdr = false
            }
            recordLocalFrameOnQueue(decodeMs: (CACurrentMediaTime() - t0) * 1000.0)
        }
    }

    // MARK: - JPEG Fallback (0x02)

    private func handleJpegPacketOnQueue(_ packet: Data) {
        let t0 = CACurrentMediaTime()
        let payload: Data
        if packet.count > 13 && packet[11] == 0xFF && packet[12] == 0xD8 {
            payload = packet.subdata(in: 11..<packet.count)
        } else {
            payload = packet.subdata(in: 1..<packet.count)
        }

        guard let rawImage = UIImage(data: payload) else { return }
        let decoded = rawImage.preparingForDisplay() ?? rawImage
        recordLocalFrameOnQueue(decodeMs: (CACurrentMediaTime() - t0) * 1000.0)

        let aspect = decoded.size.width / max(1, decoded.size.height)
        reportAspectIfNeededOnQueue(aspect)

        let transitioned = !isShowingJpeg
        isShowingJpeg = true
        if transitioned {
            cachedDisplayLayer.flushAndRemoveImage()
            awaitingIdr = true
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.jpegImageView.isHidden {
                self.jpegImageView.isHidden = false
            }
            self.jpegImageView.image = decoded
        }
    }

    // MARK: - Legacy Single H.264 NAL (0x01)

    private func handleLegacyH264NalOnQueue(_ nal: Data) {
        guard !nal.isEmpty else { return }
        let t0 = CACurrentMediaTime()
        decoderCodec = .h264
        let nalType = nal[0] & 0x1F

        if nalType == 7 {
            if h264Sps != nal {
                h264Sps = nal
                h264Pps = nil
                formatDescription = nil
                awaitingIdr = true
            }
            rebuildH264FormatDescriptionOnQueue()
            return
        }
        if nalType == 8 {
            if h264Pps != nal {
                h264Pps = nal
                formatDescription = nil
                awaitingIdr = true
                rebuildH264FormatDescriptionOnQueue()
            }
            return
        }
        if nalType == 6 || nalType == 9 { return }
        guard nalType == 1 || nalType == 5 else { return }
        let isIdr = (nalType == 5)

        if cachedDisplayLayer.status == .failed {
            cachedDisplayLayer.flush()
            awaitingIdr = true
        }
        if awaitingIdr && !isIdr { return }
        guard let fmt = formatDescription else { return }
        if !cachedDisplayLayer.isReadyForMoreMediaData {
            if isIdr {
                cachedDisplayLayer.flush()
                guard cachedDisplayLayer.isReadyForMoreMediaData else { awaitingIdr = true; return }
            } else {
                awaitingIdr = true
                return
            }
        }

        hideJpegIfVisibleOnQueue()

        var framed = Data(capacity: 4 + nal.count)
        var lenBE = UInt32(nal.count).bigEndian
        withUnsafeBytes(of: &lenBE) { framed.append(contentsOf: $0) }
        framed.append(nal)

        if enqueueLengthPrefixedBufferOnQueue(avccOrHvcc: framed, formatDescription: fmt, isKeyframe: isIdr) {
            if isIdr { awaitingIdr = false }
            recordLocalFrameOnQueue(decodeMs: (CACurrentMediaTime() - t0) * 1000.0)
        }
    }

    private func hideJpegIfVisibleOnQueue() {
        guard isShowingJpeg else { return }
        isShowingJpeg = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.jpegImageView.isHidden = true
            self.jpegImageView.image = nil
        }
    }

    // MARK: - Format Descriptions & Sample Enqueue

    private func rebuildH264FormatDescriptionOnQueue() {
        guard let sps = h264Sps, let pps = h264Pps else { return }
        var desc: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsBuf in
            pps.withUnsafeBytes { ppsBuf in
                guard let spsPtr = spsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let ppsPtr = ppsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return -1
                }
                let pointers = [spsPtr, ppsPtr]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: pointers,
                    parameterSetSizes: sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
            }
        }
        applyNewFormatDescription(status: status, desc: desc, codecType: kCMVideoCodecType_H264)
    }

    private func rebuildHevcFormatDescriptionOnQueue() {
        guard let vps = hevcVps, let sps = hevcSps, let pps = hevcPps else { return }
        var desc: CMVideoFormatDescription?
        let status: OSStatus = vps.withUnsafeBytes { vpsBuf in
            sps.withUnsafeBytes { spsBuf in
                pps.withUnsafeBytes { ppsBuf in
                    guard let vpsPtr = vpsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let spsPtr = spsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self),
                          let ppsPtr = ppsBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                        return -1
                    }
                    let pointers = [vpsPtr, spsPtr, ppsPtr]
                    let sizes = [vps.count, sps.count, pps.count]
                    return CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                        allocator: kCFAllocatorDefault,
                        parameterSetCount: 3,
                        parameterSetPointers: pointers,
                        parameterSetSizes: sizes,
                        nalUnitHeaderLength: 4,
                        extensions: nil,
                        formatDescriptionOut: &desc
                    )
                }
            }
        }
        applyNewFormatDescription(status: status, desc: desc, codecType: kCMVideoCodecType_HEVC)
    }

    private func applyNewFormatDescription(status: OSStatus, desc: CMVideoFormatDescription?, codecType: CMVideoCodecType) {
        guard status == noErr, let baseDesc = desc else { return }
        let finalDesc = attachSrgbBt709Extensions(to: baseDesc, codecType: codecType)
        formatDescription = finalDesc
        let dims = CMVideoFormatDescriptionGetPresentationDimensions(
            finalDesc,
            usePixelAspectRatio: true,
            useCleanAperture: true
        )
        if dims.width > 0 && dims.height > 0 {
            reportAspectIfNeededOnQueue(CGFloat(dims.width / dims.height))
        }
    }

    /// Tags untagged Windows desktop H.264/HEVC streams as BT.709 Limited Range with sRGB transfer
    /// so AVSampleBufferDisplayLayer avoids Apple's 1.96 Rec.709 gamma lift ("grey veil" on dark UI).
    private func attachSrgbBt709Extensions(
        to baseDesc: CMVideoFormatDescription,
        codecType: CMVideoCodecType
    ) -> CMVideoFormatDescription {
        var merged = (CMFormatDescriptionGetExtensions(baseDesc) as? [CFString: Any]) ?? [:]
        merged[kCMFormatDescriptionExtension_ColorPrimaries] = kCMFormatDescriptionColorPrimaries_ITU_R_709_2
        merged[kCMFormatDescriptionExtension_YCbCrMatrix] = kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2
        merged[kCMFormatDescriptionExtension_TransferFunction] = kCMFormatDescriptionTransferFunction_sRGB
        merged[kCMFormatDescriptionExtension_FullRangeVideo] = kCFBooleanFalse

        let dims = CMVideoFormatDescriptionGetDimensions(baseDesc)
        var tagged: CMVideoFormatDescription?
        let createStatus = CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: codecType,
            width: dims.width,
            height: dims.height,
            extensions: merged as CFDictionary,
            formatDescriptionOut: &tagged
        )
        return (createStatus == noErr && tagged != nil) ? tagged! : baseDesc
    }

    private func enqueueLengthPrefixedBufferOnQueue(
        avccOrHvcc: Data,
        formatDescription: CMVideoFormatDescription,
        isKeyframe: Bool
    ) -> Bool {
        let totalLen = avccOrHvcc.count
        guard totalLen > 4 else { return false }

        var blockBuffer: CMBlockBuffer?
        let createStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: totalLen,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: totalLen,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard createStatus == kCMBlockBufferNoErr, let block = blockBuffer else { return false }

        let copyStatus: OSStatus = avccOrHvcc.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: totalLen
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return false }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = totalLen
        let sbStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: formatDescription,
            sampleCount: 1,
            sampleTimingEntryCount: 0,
            sampleTimingArray: nil,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )
        guard sbStatus == noErr, let sb = sampleBuffer else { return false }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !isKeyframe {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }

        cachedDisplayLayer.enqueue(sb)
        return true
    }
}

struct NativeVideoRepresentable: UIViewRepresentable {
    let transport: ConnectionTransport
    let host: String
    let port: Int
    let pin: String
    let token: String
    let deviceId: String
    let fingerprint: String
    let useTLS: Bool
    let monitor: Int
    let fps: Int
    let mbps: Int
    let showCursor: Bool
    let codec: VideoCodecChoice
    let preset: QualityPreset
    let crop: CropRect
    let fillsScreen: Bool
    let usbManager: UsbListenerManager
    let onViewReady: (NativeH264View) -> Void
    let onError: (String) -> Void
    let onAspect: (CGFloat) -> Void
    let onTelemetry: (StreamTelemetry) -> Void
    let onAuthFailure: (String) -> Void
    let onTokenReceived: (String) -> Void
    let onDiagnostic: (DiagnosticNotice) -> Void
    let onVirtualDisplay: (Bool, Int, [String], String) -> Void

    func makeUIView(context: Context) -> NativeH264View {
        let v = NativeH264View()
        v.setFillsScreen(fillsScreen)
        if transport == .usb {
            usbManager.setSessionActive(true)
            usbManager.attachViews(video: v, overlay: nil)
        }
        applyProperties(to: v)
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateUIView(_ uiView: NativeH264View, context: Context) {
        uiView.setFillsScreen(fillsScreen)
        if transport == .usb {
            usbManager.setSessionActive(true)
            usbManager.attachViews(video: uiView, overlay: nil)
        }
        applyProperties(to: uiView)
    }

    private func applyProperties(to v: NativeH264View) {
        v.usbManager = usbManager
        v.onError = onError
        v.onVideoAspect = onAspect
        v.onTelemetry = onTelemetry
        v.onAuthFailure = onAuthFailure
        v.onTokenReceived = onTokenReceived
        v.onDiagnostic = onDiagnostic
        v.onVirtualDisplay = onVirtualDisplay
        v.updateConfiguration(
            transport: transport,
            host: host,
            port: port,
            pin: pin,
            token: token,
            deviceId: deviceId,
            fingerprint: fingerprint,
            useTLS: useTLS,
            monitor: monitor,
            fps: fps,
            mbps: mbps,
            showCursor: showCursor,
            codec: codec,
            preset: preset,
            crop: crop
        )
    }

    static func dismantleUIView(_ uiView: NativeH264View, coordinator: ()) {
        uiView.disconnect(flushStop: true)
    }
}
