import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

struct CapturedFrame: Sendable {
    let jpegData: Data
    let logicalWidth: Double
    let logicalHeight: Double
    let pixelWidth: Int
    let pixelHeight: Int
    let capturedAt: Date

    var scaleX: Double { logicalWidth / Double(max(pixelWidth, 1)) }
    var scaleY: Double { logicalHeight / Double(max(pixelHeight, 1)) }
    var sizeKB: Int { jpegData.count / 1024 }
}

enum ScreenCaptureError: LocalizedError {
    case noDisplayFound
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .noDisplayFound:
            return "No active display found to capture."
        case .encodingFailed:
            return "Failed to encode captured frame as JPEG."
        }
    }
}

enum ScreenCaptureService {
    /// Captures the main display (excluding Avion's own window) as a downscaled JPEG.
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

        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let jpeg = rep.representation(
            using: .jpeg,
            properties: [.compressionFactor: NSNumber(value: jpegQuality)]
        ) else {
            throw ScreenCaptureError.encodingFailed
        }

        return CapturedFrame(
            jpegData: jpeg,
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            capturedAt: Date()
        )
    }
}
