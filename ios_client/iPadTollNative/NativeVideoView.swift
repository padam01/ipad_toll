import UIKit
import AVFoundation
import CoreMedia
import SwiftUI

/// Thread-safe one-shot guard used to cancel and invalidate a retiring WebSocket task/session
/// after flushing `stop-nvenc` without retaining `NativeH264View`.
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

/// Hardware H.264 VideoToolbox decoder using AVSampleBufferDisplayLayer.
/// Receives raw Annex-B NAL units (0x01) or fallback JPEG frames (0x02) over WebSocket binary frames
/// from iPadTollPortable.exe.
final class NativeH264View: UIView, URLSessionWebSocketDelegate {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    private var cachedDisplayLayer: AVSampleBufferDisplayLayer!

    var onError: ((String) -> Void)?
    var onVideoAspect: ((CGFloat) -> Void)?
    var onTelemetry: ((Int, Int, String) -> Void)? // (latencyMs, fps, encoder)
    var onAuthFailure: ((String) -> Void)?

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxWebSocketMessageBytes = 16 * 1024 * 1024

    // Dedicated serial .userInteractive queue for WebSocket, H.264 enqueue, and JPEG decode.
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
    private var activeHost: String = ""
    private var activePort: Int = 8080
    private var activePin: String = ""
    private var activeMonitor: Int = 0
    private var activeFps: Int = 60
    private var activeMbps: Int = 30
    private var activeShowCursor: Bool = false

    private var shouldReconnect = false
    private var isAuthenticated = false
    private var authFailed = false
    private var reconnectAttempt = 0

    private var lastDecodeMs: Double = 0
    private var localFrameCount: Int = 0
    private var lastFpsTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var localFps: Int = 0
    private var lastReportedAspect: CGFloat = 0
    private var isShowingJpeg = false

    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?
    private var awaitingIdr: Bool = true

    private let jpegImageView: UIImageView = {
        let iv = UIImageView()
        iv.contentMode = .scaleAspectFit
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
        host: String,
        port: Int,
        pin: String,
        monitor: Int,
        fps: Int,
        mbps: Int,
        showCursor: Bool
    ) {
        decodeQueue.async { [weak self] in
            guard let self else { return }

            let endpointChanged = !self.hasConfigured
                || self.activeHost != host
                || self.activePort != port
                || self.activePin != pin

            let streamParamsChanged = self.activeMonitor != monitor
                || self.activeFps != fps
                || self.activeMbps != mbps
                || self.activeShowCursor != showCursor

            self.activeHost = host
            self.activePort = port
            self.activePin = pin
            self.activeMonitor = monitor
            self.activeFps = fps
            self.activeMbps = mbps
            self.activeShowCursor = showCursor
            self.hasConfigured = true

            if endpointChanged {
                self.authFailed = false
                self.reconnectAttempt = 0
                self.shouldReconnect = true
                self.openSocketOnQueue()
            } else if streamParamsChanged {
                self.resetDecoderStateOnQueue()
                if self.isAuthenticated {
                    self.sendStartStreamOnQueue()
                }
            }
        }
    }

    func handleForegroundResume() {
        decodeQueue.async { [weak self] in
            guard let self, self.shouldReconnect, !self.authFailed else { return }
            self.cachedDisplayLayer.flush()
            self.awaitingIdr = true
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
            self.teardownSocketOnQueue(flushStop: flushStop)
            self.resetDecoderStateOnQueue()
        }
    }

    // MARK: - Connection & Reconnect (decodeQueue)

    private func openSocketOnQueue() {
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        teardownSocketOnQueue(flushStop: false)
        resetDecoderStateOnQueue()

        let trimmedHost = activeHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty,
              (1...65535).contains(activePort),
              let url = URL(string: "ws://\(trimmedHost):\(activePort)") else {
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Érvénytelen PC cím vagy port")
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

        task.resume()
        listenOnQueue(task: task)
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
            task.send(.string("{\"type\":\"stop-nvenc\"}")) { _ in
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

    private func scheduleReconnectOnQueue(reason: String) {
        stopPingTimerOnQueue()
        teardownSocketOnQueue(flushStop: false)
        resetDecoderStateOnQueue()

        guard shouldReconnect, !authFailed else { return }

        let delay = min(8.0, pow(2.0, Double(reconnectAttempt)))
        reconnectAttempt = min(reconnectAttempt + 1, 10)

        DispatchQueue.main.async { [weak self] in
            self?.onError?("\(reason) · újracsatlakozás \(Int(delay)) mp...")
        }

        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.shouldReconnect, !self.authFailed else { return }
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
            guard let self, self.isAuthenticated, let task = self.webSocketTask else { return }
            let nowMs = CACurrentMediaTime() * 1000.0
            let ping = String(format: "{\"type\":\"ping\",\"t\":%.2f}", locale: Self.posixLocale, nowMs)
            task.send(.string(ping)) { _ in }
        }
        pingTimer = timer
        timer.resume()
    }

    private func stopPingTimerOnQueue() {
        pingTimer?.cancel()
        pingTimer = nil
    }

    private func sendJSONOnQueue(_ payload: [String: Any]) {
        guard let task = webSocketTask,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func sendStartStreamOnQueue() {
        sendJSONOnQueue([
            "type": "start-nvenc",
            "monitor": activeMonitor,
            "fps": activeFps,
            "mbps": activeMbps,
            "cursor": activeShowCursor ? 1 : 0
        ])
    }

    private func resetDecoderStateOnQueue() {
        spsData = nil
        ppsData = nil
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

    // MARK: - URLSessionWebSocketDelegate (runs on decodeQueue via sessionQueue)

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        guard session === self.urlSession, webSocketTask === self.webSocketTask else { return }
        sendJSONOnQueue([
            "type": "auth",
            "pin": activePin
        ])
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
        guard session === self.urlSession, task === self.webSocketTask else { return }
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
                    self.scheduleReconnectOnQueue(reason: "Videó kapcsolat megszakadt")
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
            sendJSONOnQueue(["type": "register", "role": "ipad-video"])
            sendStartStreamOnQueue()
            startPingTimerOnQueue()

        case "auth-fail":
            authFailed = true
            shouldReconnect = false
            isAuthenticated = false
            let msg = (json["msg"] as? String) ?? "Érvénytelen PIN kód"
            teardownSocketOnQueue(flushStop: false)
            DispatchQueue.main.async { [weak self] in
                self?.onError?("Hitelesítési hiba: \(msg)")
                self?.onAuthFailure?(msg)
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
            let hostFps = (json["fps"] as? Int) ?? 0
            let encoder = (json["encoder"] as? String) ?? ""
            let totalMs = Int((rtt / 2.0 + encMs + lastDecodeMs).rounded())
            let fpsOut = hostFps > 0 ? hostFps : localFps
            DispatchQueue.main.async { [weak self] in
                self?.onTelemetry?(totalMs, fpsOut, encoder)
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
        let payload = packet.subdata(in: 1..<packet.count)

        switch kind {
        case 0x02:
            handleJpegFrameOnQueue(payload)
        case 0x01:
            handleH264NalOnQueue(payload)
        default:
            return
        }
    }

    private func handleJpegFrameOnQueue(_ payload: Data) {
        let t0 = CACurrentMediaTime()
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

    private func handleH264NalOnQueue(_ nal: Data) {
        guard !nal.isEmpty else { return }
        let nalType = nal[0] & 0x1F

        if nalType == 7 { // SPS
            if spsData != nal {
                spsData = nal
                ppsData = nil
                formatDescription = nil
                awaitingIdr = true
            }
            rebuildFormatDescriptionOnQueue()
            return
        }
        if nalType == 8 { // PPS
            if ppsData != nal {
                ppsData = nal
                rebuildFormatDescriptionOnQueue()
            }
            return
        }
        if nalType == 6 || nalType == 9 { // SEI / AUD
            return
        }

        guard nalType == 1 || nalType == 5 else { return }
        let isIdr = (nalType == 5)

        if cachedDisplayLayer.status == .failed {
            cachedDisplayLayer.flush()
            awaitingIdr = true
        }

        if awaitingIdr {
            guard isIdr else { return }
        }

        guard let fmt = formatDescription else { return }

        if !cachedDisplayLayer.isReadyForMoreMediaData {
            if isIdr {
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

        if isShowingJpeg {
            isShowingJpeg = false
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.jpegImageView.isHidden = true
                self.jpegImageView.image = nil
            }
        }

        if enqueueAvccFrameOnQueue(nal: nal, formatDescription: fmt, isIdr: isIdr), isIdr {
            awaitingIdr = false
        }
    }

    private func rebuildFormatDescriptionOnQueue() {
        guard let sps = spsData, let pps = ppsData else { return }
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
        if status == noErr, let desc {
            formatDescription = desc
            let dims = CMVideoFormatDescriptionGetPresentationDimensions(
                desc,
                usePixelAspectRatio: true,
                useCleanAperture: true
            )
            if dims.width > 0 && dims.height > 0 {
                reportAspectIfNeededOnQueue(CGFloat(dims.width / dims.height))
            }
        }
    }

    private func enqueueAvccFrameOnQueue(
        nal: Data,
        formatDescription: CMVideoFormatDescription,
        isIdr: Bool
    ) -> Bool {
        let t0 = CACurrentMediaTime()
        let totalLen = 4 + nal.count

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

        var lenBE = UInt32(nal.count).bigEndian
        let lenStatus: OSStatus = withUnsafeBytes(of: &lenBE) { raw in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: 4
            )
        }
        guard lenStatus == kCMBlockBufferNoErr else { return false }

        let nalStatus: OSStatus = nal.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 4,
                dataLength: nal.count
            )
        }
        guard nalStatus == kCMBlockBufferNoErr else { return false }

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
            if !isIdr {
                CFDictionarySetValue(
                    dict,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }

        cachedDisplayLayer.enqueue(sb)
        recordLocalFrameOnQueue(decodeMs: (CACurrentMediaTime() - t0) * 1000.0)
        return true
    }
}

struct NativeVideoRepresentable: UIViewRepresentable {
    let host: String
    let port: Int
    let pin: String
    let monitor: Int
    let fps: Int
    let mbps: Int
    let showCursor: Bool
    let onViewReady: (NativeH264View) -> Void
    let onError: (String) -> Void
    let onAspect: (CGFloat) -> Void
    let onTelemetry: (Int, Int, String) -> Void
    let onAuthFailure: (String) -> Void

    func makeUIView(context: Context) -> NativeH264View {
        let v = NativeH264View()
        v.onError = onError
        v.onVideoAspect = onAspect
        v.onTelemetry = onTelemetry
        v.onAuthFailure = onAuthFailure
        v.updateConfiguration(
            host: host,
            port: port,
            pin: pin,
            monitor: monitor,
            fps: fps,
            mbps: mbps,
            showCursor: showCursor
        )
        DispatchQueue.main.async {
            onViewReady(v)
        }
        return v
    }

    func updateUIView(_ uiView: NativeH264View, context: Context) {
        uiView.onError = onError
        uiView.onVideoAspect = onAspect
        uiView.onTelemetry = onTelemetry
        uiView.onAuthFailure = onAuthFailure
        uiView.updateConfiguration(
            host: host,
            port: port,
            pin: pin,
            monitor: monitor,
            fps: fps,
            mbps: mbps,
            showCursor: showCursor
        )
    }

    static func dismantleUIView(_ uiView: NativeH264View, coordinator: ()) {
        uiView.disconnect(flushStop: true)
    }
}
