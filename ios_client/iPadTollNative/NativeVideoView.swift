import UIKit
import AVFoundation
import CoreMedia
import SwiftUI

/// Hardware H.264 VideoToolbox decoder using AVSampleBufferDisplayLayer.
/// Receives raw Annex-B NAL units over WebSocket binary frames from iPadTollHost.exe (ddagrab + h264_nvenc).
final class NativeH264View: UIView, URLSessionWebSocketDelegate {
    override class var layerClass: AnyClass { AVSampleBufferDisplayLayer.self }

    private var displayLayer: AVSampleBufferDisplayLayer {
        layer as! AVSampleBufferDisplayLayer
    }

    var onError: ((String) -> Void)?
    var onVideoAspect: ((CGFloat) -> Void)?
    var onTelemetry: ((Int, Int) -> Void)? // (latencyMs, fps)

    private var webSocketTask: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var pingTimer: Timer?
    private var lastDecodeMs: Double = 0
    private var localFrameCount: Int = 0
    private var lastFpsTimestamp: CFTimeInterval = CACurrentMediaTime()
    private var localFps: Int = 0

    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?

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
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
        isUserInteractionEnabled = false
        jpegImageView.frame = bounds
        jpegImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(jpegImageView)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        backgroundColor = .black
        displayLayer.videoGravity = .resizeAspect
        isUserInteractionEnabled = false
        jpegImageView.frame = bounds
        jpegImageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(jpegImageView)
    }

    func connect(host: String, port: Int, monitor: Int, fps: Int = 60, mbps: Int = 30) {
        disconnect()
        guard let url = URL(string: "ws://\(host):\(port)") else { return }
        urlSession = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        webSocketTask = urlSession?.webSocketTask(with: url)
        webSocketTask?.resume()
        listen()

        let reg = "{\"type\":\"register\",\"role\":\"ipad-video\"}"
        let start = "{\"type\":\"start-nvenc\",\"monitor\":\(monitor),\"fps\":\(fps),\"mbps\":\(mbps)}"
        webSocketTask?.send(.string(reg)) { _ in }
        webSocketTask?.send(.string(start)) { _ in }

        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            let nowMs = CACurrentMediaTime() * 1000.0
            let ping = String(format: "{\"type\":\"ping\",\"t\":%.2f}", nowMs)
            self.webSocketTask?.send(.string(ping)) { _ in }
        }
    }

    func disconnect() {
        pingTimer?.invalidate()
        pingTimer = nil
        webSocketTask?.send(.string("{\"type\":\"stop-nvenc\"}")) { _ in }
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        webSocketTask = nil
        displayLayer.flushAndRemoveImage()
    }

    private func listen() {
        webSocketTask?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .data(let nal):
                    self.handleNalUnit(nal)
                case .string(let text):
                    if text.contains("nvenc-error") {
                        DispatchQueue.main.async {
                            self.onError?(text)
                        }
                    } else if text.contains("\"type\":\"pong\""),
                              let data = text.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let tSent = json["t"] as? Double {
                        let rtt = max(0, (CACurrentMediaTime() * 1000.0) - tSent)
                        let encMs = (json["encMs"] as? Double) ?? Double(json["encMs"] as? Int ?? 0)
                        let hostFps = (json["fps"] as? Int) ?? 0
                        let totalMs = Int((rtt / 2.0 + encMs + self.lastDecodeMs).rounded())
                        let fpsOut = hostFps > 0 ? hostFps : self.localFps
                        DispatchQueue.main.async {
                            self.onTelemetry?(totalMs, fpsOut)
                        }
                    }
                @unknown default:
                    break
                }
                self.listen()
            case .failure:
                break
            }
        }
    }

    private func handleNalUnit(_ packet: Data) {
        guard packet.count > 1 else { return }
        let kind = packet[0]
        let payload = packet.subdata(in: 1..<packet.count)

        if kind == 0x02 {
            // Built-in zero-download BitBlt+JPEG frame
            let t0 = CACurrentMediaTime()
            if let img = UIImage(data: payload) {
                lastDecodeMs = (CACurrentMediaTime() - t0) * 1000.0
                localFrameCount += 1
                let now = CACurrentMediaTime()
                if now - lastFpsTimestamp >= 1.0 {
                    localFps = Int((Double(localFrameCount) / (now - lastFpsTimestamp)).rounded())
                    localFrameCount = 0
                    lastFpsTimestamp = now
                }
                let aspect = img.size.width / max(1, img.size.height)
                DispatchQueue.main.async {
                    if self.jpegImageView.isHidden {
                        self.jpegImageView.isHidden = false
                        self.displayLayer.flushAndRemoveImage()
                    }
                    self.jpegImageView.image = img
                    self.onVideoAspect?(aspect)
                }
            }
            return
        }

        // kind == 0x01: H.264 Annex-B NAL
        let nal = payload
        guard !nal.isEmpty else { return }
        let nalType = nal[0] & 0x1F

        if nalType == 7 {
            spsData = nal
            rebuildFormatDescription()
            return
        }
        if nalType == 8 {
            ppsData = nal
            rebuildFormatDescription()
            return
        }
        if nalType == 6 { return } // SEI

        guard let fmt = formatDescription else { return }
        if nalType == 1 || nalType == 5 {
            enqueueAvccFrame(nal: nal, formatDescription: fmt)
        }
    }

    private func rebuildFormatDescription() {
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
            let dims = CMVideoFormatDescriptionGetDimensions(desc)
            if dims.width > 0 && dims.height > 0 {
                let aspect = CGFloat(dims.width) / CGFloat(dims.height)
                DispatchQueue.main.async {
                    self.onVideoAspect?(aspect)
                }
            }
        }
    }

    private func enqueueAvccFrame(nal: Data, formatDescription: CMVideoFormatDescription) {
        var lenBE = UInt32(nal.count).bigEndian
        var avcc = Data(bytes: &lenBE, count: 4)
        avcc.append(nal)

        var blockBuffer: CMBlockBuffer?
        let totalLen = avcc.count
        let status = CMBlockBufferCreateWithMemoryBlock(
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
        guard status == kCMBlockBufferNoErr, let block = blockBuffer else { return }

        avcc.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: totalLen)
            }
        }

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
        guard sbStatus == noErr, let sb = sampleBuffer else { return }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict,
                                 Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }

        if displayLayer.status == .failed {
            displayLayer.flush()
        }
        displayLayer.enqueue(sb)
    }
}

struct NativeVideoRepresentable: UIViewRepresentable {
    let host: String
    let port: Int
    let monitor: Int
    let onError: (String) -> Void
    let onAspect: (CGFloat) -> Void
    let onTelemetry: (Int, Int) -> Void

    func makeUIView(context: Context) -> NativeH264View {
        let v = NativeH264View()
        v.onError = onError
        v.onVideoAspect = onAspect
        v.onTelemetry = onTelemetry
        v.connect(host: host, port: port, monitor: monitor)
        return v
    }

    func updateUIView(_ uiView: NativeH264View, context: Context) {}

    static func dismantleUIView(_ uiView: NativeH264View, coordinator: ()) {
        uiView.disconnect()
    }
}
