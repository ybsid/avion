import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

struct CapturedFrame: Sendable {
    let jpegData: Data
    let logicalWidth: Double
    let logicalHeight: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let capturedAt: Date
    let frameHash: UInt64

    init(
        jpegData: Data,
        logicalWidth: Double,
        logicalHeight: Double,
        pixelWidth: Int,
        pixelHeight: Int,
        capturedAt: Date,
        frameHash: UInt64 = 0
    ) {
        self.jpegData = jpegData
        self.logicalWidth = logicalWidth
        self.logicalHeight = logicalHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.capturedAt = capturedAt
        self.frameHash = frameHash
    }

    var scaleX: Double { logicalWidth / Double(max(pixelWidth, 1)) }
    var scaleY: Double { logicalHeight / Double(max(pixelHeight, 1)) }
    var sizeKB: Int { jpegData.count / 1024 }
}

enum ScreenCaptureError: LocalizedError {
    case noDisplayFound
    case encodingFailed
    case noFrameAvailable

    var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return "No active display found to capture."
        case .encodingFailed:
            return "Failed to encode captured frame as JPEG."
        case .noFrameAvailable:
            return "Screen stream did not produce a frame in time."
        }
    }
}

private func computeQuickHash(from pixelBuffer: CVPixelBuffer) -> UInt64 {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return 0 }
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard width > 0, height > 0 else { return 0 }

    let ptr = base.assumingMemoryBound(to: UInt8.self)
    var hash: UInt64 = 14_695_981_039_346_656_037 // FNV-1a offset
    let cols = 16
    let rows = 10

    for r in 0..<rows {
        let y = (r * (height - 1)) / max(rows - 1, 1)
        let rowOffset = y * bytesPerRow
        for c in 0..<cols {
            let x = (c * (width - 1)) / max(cols - 1, 1)
            let px = rowOffset + x * 4
            // BGRA -> coarse bucketed luminance so minor subpixel noise doesn't trigger false diffs
            let b = UInt32(ptr[px])
            let g = UInt32(ptr[px + 1])
            let red = UInt32(ptr[px + 2])
            let lumaBucket = UInt64(((red * 3 + g * 4 + b) >> 3) >> 3)
            hash ^= lumaBucket
            hash &*= 1_099_511_628_211
        }
    }
    return hash
}

private func encodeJPEG(from cgImage: CGImage, quality: Double) throws -> Data {
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let jpeg = rep.representation(
        using: .jpeg,
        properties: [.compressionFactor: NSNumber(value: quality)]
    ) else {
        throw ScreenCaptureError.encodingFailed
    }
    return jpeg
}

private func computeQuickHash(from data: Data) -> UInt64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    let count = data.count
    guard count > 0 else { return 0 }
    let step = max(1, count / 160)
    data.withUnsafeBytes { raw in
        let bytes = raw.bindMemory(to: UInt8.self)
        var i = 0
        while i < count {
            hash ^= UInt64(bytes[i])
            hash &*= 1_099_511_628_211
            i += step
        }
    }
    return hash
}

/// Session-scoped SCStream that keeps the latest display frame hot in memory during a visual loop.
/// Tears down cleanly when the loop finishes so idle CPU/battery stay near zero.
final class ScreenStreamSession: NSObject, SCStreamOutput, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.siddharth.avion.screenstream", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let lock = NSLock()

    private var stream: SCStream?
    private var latestBuffer: CVPixelBuffer?
    private var latestSeq: UInt64 = 0
    private var latestHash: UInt64 = 0
    private var encodedSeq: UInt64 = 0
    private var encodedFrame: CapturedFrame?

    private var logicalWidth: Double = 1710
    private var logicalHeight: Double = 1112
    private var jpegQuality: Double = 0.52

    func start(maxWidth: Int = 896, jpegQuality: Double = 0.52, fps: Int = 5) async throws {
        self.jpegQuality = jpegQuality
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        let lw = Double(display.width)
        let lh = Double(display.height)
        let targetW = min(maxWidth, display.width)
        let targetH = max(1, Int((lh * (Double(targetW) / max(lw, 1.0))).rounded()))

        lock.withLock {
            self.logicalWidth = lw
            self.logicalHeight = lh
        }

        let config = SCStreamConfiguration()
        config.width = targetW
        config.height = targetH
        config.showsCursor = true
        config.scalesToFit = true
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: Int32(max(1, fps)))
        config.queueDepth = 3

        let scStream = SCStream(filter: filter, configuration: config, delegate: nil)
        try scStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await scStream.startCapture()

        lock.withLock {
            self.stream = scStream
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              sampleBuffer.isValid,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let hash = computeQuickHash(from: pixelBuffer)
        lock.withLock {
            latestBuffer = pixelBuffer
            latestSeq &+= 1
            latestHash = hash
        }
    }

    func currentHash() -> UInt64 {
        lock.withLock { latestHash }
    }

    func latestFrame(waitUpTo: TimeInterval = 0.8) async throws -> CapturedFrame {
        let deadline = Date().addingTimeInterval(waitUpTo)
        while true {
            let snapshot: (CVPixelBuffer?, UInt64, UInt64, CapturedFrame?, Double, Double) = lock.withLock {
                if let cached = encodedFrame, encodedSeq == latestSeq, latestSeq > 0 {
                    return (nil, latestSeq, latestHash, cached, logicalWidth, logicalHeight)
                }
                return (latestBuffer, latestSeq, latestHash, nil, logicalWidth, logicalHeight)
            }

            if let cached = snapshot.3 {
                return cached
            }
            if let buffer = snapshot.0 {
                let ciImage = CIImage(cvPixelBuffer: buffer)
                guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
                    throw ScreenCaptureError.encodingFailed
                }
                let jpeg = try encodeJPEG(from: cgImage, quality: jpegQuality)
                let frame = CapturedFrame(
                    jpegData: jpeg,
                    logicalWidth: snapshot.4,
                    logicalHeight: snapshot.5,
                    pixelWidth: cgImage.width,
                    pixelHeight: cgImage.height,
                    capturedAt: Date(),
                    frameHash: snapshot.2
                )
                lock.withLock {
                    if snapshot.1 >= encodedSeq {
                        encodedSeq = snapshot.1
                        encodedFrame = frame
                    }
                }
                return frame
            }

            if Date() >= deadline {
                throw ScreenCaptureError.noFrameAvailable
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    /// Waits briefly until the screen's quick luminance hash changes from `previousHash`,
    /// returning immediately once the UI reacts instead of sleeping a fixed duration.
    func waitForChange(after previousHash: UInt64, timeout: TimeInterval = 0.45) async {
        guard previousHash != 0 else {
            try? await Task.sleep(nanoseconds: 80_000_000)
            return
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if currentHash() != previousHash {
                // Brief settle so animations/page loads paint meaningfully before grabbing the frame
                try? await Task.sleep(nanoseconds: 45_000_000)
                return
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    func stop() async {
        let toStop: SCStream? = lock.withLock {
            let s = stream
            stream = nil
            latestBuffer = nil
            encodedFrame = nil
            return s
        }
        guard let toStop else { return }
        try? await toStop.stopCapture()
    }
}

enum ScreenCaptureService {
    /// One-shot capture of the main display (excluding Avion's own window) as a downscaled JPEG.
    static func captureMainDisplay(maxWidth: Int = 896, jpegQuality: Double = 0.52) async throws -> CapturedFrame {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw ScreenCaptureError.noDisplayFound
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownWindows = content.windows.filter { $0.owningApplication?.processID == ownPID }
        let filter = SCContentFilter(display: display, excludingWindows: ownWindows)

        let logicalW = Double(display.width)
        let logicalH = Double(display.height)
        let targetW = min(maxWidth, display.width)
        let targetH = Int((logicalH * (Double(targetW) / max(logicalW, 1.0))).rounded())

        let config = SCStreamConfiguration()
        config.width = targetW
        config.height = max(targetH, 1)
        config.showsCursor = true
        config.scalesToFit = true

        let cgImage = try await SCScreenshotManager.captureImage(
            contentFilter: filter,
            configuration: config
        )

        let jpeg = try encodeJPEG(from: cgImage, quality: jpegQuality)
        return CapturedFrame(
            jpegData: jpeg,
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            capturedAt: Date(),
            frameHash: computeQuickHash(from: jpeg)
        )
    }
}
