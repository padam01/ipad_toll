import Foundation
import Network
import Security
import CryptoKit

// MARK: - TLS 1.3 SHA-256 Certificate Fingerprint Pinning

enum TLSPinning {
    /// Normalizes a SHA-256 hex fingerprint (lowercased, stripped of colons/spaces).
    static func normalize(_ fp: String) -> String {
        fp.lowercased()
            .replacingOccurrences(of: ":", with: "")
            .replacingOccurrences(of: " ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Evaluates a `URLAuthenticationChallenge` against an expected leaf certificate SHA-256 hex fingerprint.
    static func handleChallenge(
        _ challenge: URLAuthenticationChallenge,
        expectedFingerprint: String,
        useTLS: Bool,
        onRejected: (() -> Void)? = nil,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        guard useTLS else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        let expected = normalize(expectedFingerprint)
        guard !expected.isEmpty else {
            onRejected?()
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        guard let certChain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leafCert = certChain.first else {
            onRejected?()
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let derData = SecCertificateCopyData(leafCert) as Data
        let digest = SHA256.hash(data: derData)
        let actualHex = digest.map { String(format: "%02x", $0) }.joined()

        if actualHex == expected {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            onRejected?()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

// MARK: - Bonjour / mDNS PC Discovery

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

// MARK: - USB-C Wired Transport Listener (usbmuxd TCP port 8081)

/// Listens on local TCP port `8081` using `NWProtocolWebSocket` so Windows `UsbmuxdBridge`
/// can tunnel directly over USB-C without Wi-Fi, TLS, or PIN.
final class UsbListenerManager: ObservableObject {
    @Published var isListening: Bool = false
    @Published var isUsbConnected: Bool = false
    @Published var listenError: String? = nil

    var onUsbStateChanged: ((Bool) -> Void)?

    private let queue = DispatchQueue(label: "com.ipadtoll.usb.ws", qos: .userInteractive)
    private var listener: NWListener?
    private var activeConnection: NWConnection?

    // Protected by `queue` so early USB-C frames (e.g. initial SPS/PPS/IDR) are never dropped
    // and callbacks never read SwiftUI @State off the main thread.
    private var sessionActive = false
    private weak var attachedVideoView: NativeH264View?
    private weak var attachedOverlayView: PencilOverlayView?
    private var pendingBinaryFrames: [Data] = []
    private var pendingTextMessages: [String] = []

    deinit {
        listener?.cancel()
        activeConnection?.cancel()
    }

    func setSessionActive(_ active: Bool) {
        queue.async { [weak self] in
            guard let self else { return }
            self.sessionActive = active
            if !active {
                self.pendingBinaryFrames.removeAll()
                self.pendingTextMessages.removeAll()
            }
        }
    }

    func attachViews(video: NativeH264View?, overlay: PencilOverlayView?) {
        queue.async { [weak self] in
            guard let self else { return }
            if let video {
                self.attachedVideoView = video
                if self.sessionActive, !self.pendingBinaryFrames.isEmpty {
                    let buffered = self.pendingBinaryFrames
                    self.pendingBinaryFrames.removeAll()
                    for pkt in buffered {
                        video.ingestExternalBinaryPacket(pkt)
                    }
                }
            }
            if let overlay {
                self.attachedOverlayView = overlay
            }
            if self.sessionActive, !self.pendingTextMessages.isEmpty {
                let bufferedText = self.pendingTextMessages
                self.pendingTextMessages.removeAll()
                for text in bufferedText {
                    self.attachedVideoView?.ingestExternalControlMessage(text)
                    self.attachedOverlayView?.ingestExternalControlMessage(text)
                }
            }
        }
    }

    func detachViews() {
        queue.async { [weak self] in
            guard let self else { return }
            self.sessionActive = false
            self.attachedVideoView = nil
            self.attachedOverlayView = nil
            self.pendingBinaryFrames.removeAll()
            self.pendingTextMessages.removeAll()
        }
    }

    func startListening() {
        queue.async { [weak self] in
            guard let self, self.listener == nil else { return }

            let wsOptions = NWProtocolWebSocket.Options()
            wsOptions.autoReplyPing = true
            wsOptions.maximumMessageSize = 16 * 1024 * 1024

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true

            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

            guard let port = NWEndpoint.Port(rawValue: 8081) else { return }

            let newListener: NWListener
            do {
                newListener = try NWListener(using: params, on: port)
            } catch {
                DispatchQueue.main.async {
                    self.isListening = false
                    self.listenError = "Az USB-C figyelő nem indult el: \(error.localizedDescription)"
                }
                return
            }

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    DispatchQueue.main.async {
                        self.isListening = true
                        self.listenError = nil
                    }
                case .failed(let error):
                    if self.listener === newListener {
                        self.listener = nil
                    }
                    newListener.cancel()
                    DispatchQueue.main.async {
                        self.isListening = false
                        self.listenError = "Az USB-C port nem elérhető: \(error.localizedDescription)"
                    }
                case .cancelled:
                    if self.listener === newListener {
                        self.listener = nil
                    }
                    DispatchQueue.main.async { self.isListening = false }
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                guard let self else { return }
                self.acceptConnectionOnQueue(conn)
            }

            self.listener = newListener
            newListener.start(queue: self.queue)
        }
    }

    func stopListening() {
        queue.async { [weak self] in
            guard let self else { return }
            self.sessionActive = false
            self.pendingBinaryFrames.removeAll()
            self.pendingTextMessages.removeAll()
            self.activeConnection?.cancel()
            self.activeConnection = nil
            self.listener?.cancel()
            self.listener = nil
            DispatchQueue.main.async {
                self.isListening = false
                if self.isUsbConnected {
                    self.isUsbConnected = false
                    self.onUsbStateChanged?(false)
                }
            }
        }
    }

    func disconnectActiveClient() {
        queue.async { [weak self] in
            guard let self else { return }
            self.sessionActive = false
            self.pendingBinaryFrames.removeAll()
            self.pendingTextMessages.removeAll()
            self.activeConnection?.cancel()
            self.activeConnection = nil
            DispatchQueue.main.async {
                if self.isUsbConnected {
                    self.isUsbConnected = false
                    self.onUsbStateChanged?(false)
                }
            }
        }
    }

    func sendText(_ text: String) {
        guard let data = text.data(using: .utf8) else { return }
        queue.async { [weak self] in
            guard let conn = self?.activeConnection else { return }
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let ctx = NWConnection.ContentContext(identifier: "text", metadata: [meta])
            conn.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
        }
    }

    func sendBinary(_ data: Data) {
        queue.async { [weak self] in
            guard let conn = self?.activeConnection else { return }
            let meta = NWProtocolWebSocket.Metadata(opcode: .binary)
            let ctx = NWConnection.ContentContext(identifier: "binary", metadata: [meta])
            conn.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
        }
    }

    private func acceptConnectionOnQueue(_ conn: NWConnection) {
        activeConnection?.cancel()
        activeConnection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self, self.activeConnection === conn else { return }
            switch state {
            case .ready:
                DispatchQueue.main.async {
                    self.isUsbConnected = true
                    self.onUsbStateChanged?(true)
                }
                self.receiveLoopOnQueue(conn: conn)
            case .failed, .cancelled:
                self.activeConnection = nil
                DispatchQueue.main.async {
                    if self.isUsbConnected {
                        self.isUsbConnected = false
                        self.onUsbStateChanged?(false)
                    }
                }
            default:
                break
            }
        }

        conn.start(queue: queue)
    }

    private func dispatchBinaryOnQueue(_ data: Data) {
        guard sessionActive else { return }
        if let video = attachedVideoView {
            video.ingestExternalBinaryPacket(data)
        } else if pendingBinaryFrames.count < 24 {
            pendingBinaryFrames.append(data)
        }
    }

    private func dispatchTextOnQueue(_ text: String) {
        guard sessionActive else { return }
        if attachedVideoView == nil && attachedOverlayView == nil {
            if pendingTextMessages.count < 24 {
                pendingTextMessages.append(text)
            }
            return
        }
        attachedVideoView?.ingestExternalControlMessage(text)
        attachedOverlayView?.ingestExternalControlMessage(text)
    }

    private func receiveLoopOnQueue(conn: NWConnection) {
        conn.receiveMessage { [weak self] content, context, _, error in
            guard let self, self.activeConnection === conn else { return }

            if error != nil {
                conn.cancel()
                return
            }

            if let data = content, !data.isEmpty {
                let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                switch wsMeta?.opcode {
                case .binary:
                    self.dispatchBinaryOnQueue(data)
                case .text:
                    if let text = String(data: data, encoding: .utf8) {
                        self.dispatchTextOnQueue(text)
                    }
                case .close:
                    conn.cancel()
                    return
                default:
                    if let text = String(data: data, encoding: .utf8), text.hasPrefix("{") {
                        self.dispatchTextOnQueue(text)
                    } else {
                        self.dispatchBinaryOnQueue(data)
                    }
                }
            }

            if self.activeConnection === conn {
                self.receiveLoopOnQueue(conn: conn)
            }
        }
    }
}
