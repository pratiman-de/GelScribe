import CoreGraphics
import Foundation
import GelKit
import Observation
import Vision

// The Measure tool's other way to propose a box (macOS 27 and later, off unless the user turns it on): Apple's tap segmenter
// outlines the band under the click, and the box goes around the outline. Like the band finder's, it is a proposal.

nonisolated enum BandOutline {
    enum Outcome: Sendable {
        case box(PixelRect)
        /// Nothing outlined, or far more than a band (a lane, the whole membrane).
        case notABand
        /// The request threw: the model isn't on this Mac, or can't run.
        case failed(String)
    }

    /// The box around a mask's pixels above half (`mask` is `width` × `height`, top row first), two pixels wider each way, on
    /// whole pixels inside the gel. Nil when nothing is above half, or when they reach over more than a quarter of the gel's
    /// height or most of its width: that is a lane or the membrane, not a band. (A band on a gel with few lanes can be wide,
    /// so the width is checked against the lane where the box is added.)
    static func box(mask: [UInt8], width: Int, height: Int) -> PixelRect? {
        guard width > 0, height > 0, mask.count >= width * height else { return nil }
        var x0 = width, y0 = height, x1 = -1, y1 = -1
        mask.withUnsafeBufferPointer { m in
            for y in 0..<height {
                let row = y * width
                for x in 0..<width where m[row + x] > 127 {
                    if x < x0 { x0 = x }
                    if x > x1 { x1 = x }
                    if y < y0 { y0 = y }
                    y1 = y
                }
            }
        }
        guard x1 >= x0, y1 >= y0 else { return nil }
        guard (x1 - x0 + 1) * 5 <= width * 3, (y1 - y0 + 1) * 4 <= height else { return nil }
        return GelOps.fitted(PixelRect(x0: Double(x0 - 2), y0: Double(y0 - 2), x1: Double(x1 + 3), y1: Double(y1 + 3)), width: width, height: height)
    }

    /// A greyscale mask as bytes, `width` × `height`, top row first.
    static func bytes(of mask: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        var out = [UInt8](repeating: 0, count: width * height)
        let drawn = out.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(mask, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? out : nil
    }

    /// `image` with 8 bits a channel (itself when it has that already): a 16-bit original is shown on the canvas as stored.
    static func eightBit(_ image: CGImage) -> CGImage? {
        if image.bitsPerComponent == 8 { return image }
        let gray = image.colorSpace?.model == .monochrome
        let info = gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
        let own = image.colorSpace.flatMap { $0.model == .monochrome || $0.model == .rgb ? $0 : nil }
        let device = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB()
        func context(_ space: CGColorSpace) -> CGContext? {
            CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info)
        }
        guard let ctx = own.flatMap(context) ?? context(device) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return ctx.makeImage()
    }

    /// Asks the segmenter what is under (`x`, `y`) of `picture` (a gel as the canvas shows it; pixels from the top left) and
    /// boxes the answer. Runs off the main thread; about 80 ms once the model is loaded. Never downloads anything.
    @available(macOS 27, *)
    @concurrent static func outline(_ picture: CGImage, x: Double, y: Double) async -> Outcome {
        guard let image = eightBit(picture) else { return .failed("The picture couldn't be read.") }
        let w = image.width, h = image.height
        // Vision counts from the bottom left, in fractions of the picture
        let request = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: x / Double(w), y: 1 - y / Double(h)))
        request.qualityLevel = .accurate
        do {
            guard let found = try await request.perform(on: image, orientation: nil) else { return .notABand }
            guard let mask = bytes(of: try found.cgImage, width: w, height: h), let rect = box(mask: mask, width: w, height: h) else { return .notABand }
            return .box(rect)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Downloads the segmenter's model (about 55 MB). Only ever called from the panel's Download button. Nil when it worked,
    /// else why not.
    @available(macOS 27, *)
    @concurrent static func downloadModel() async -> String? {
        let request = GenerateIterativeSegmentationRequest(seedPoint: NormalizedPoint(x: 0.5, y: 0.5))
        let progress = ProgressManager(totalCount: 1)
        do {
            try await request.downloadAssets(progress: progress.subprogress(assigningCount: 1))
            return nil
        } catch {
            return error.localizedDescription
        }
    }
}

/// Whether Apple's model is in use and whether it could be used, for every window (the model is the Mac's, not a project's).
@Observable
final class AppleBandModel {
    static let shared = AppleBandModel()
    /// The panel's switch, off until the user turns it on.
    static let defaultsKey = "measureUsesAppleModel"
    static var isOn: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// The last request threw. The model's own status isn't asked: it can say "not ready" while requests work, so a request is
    /// simply tried, and only one that fails brings up the Download button.
    private(set) var missing = false
    private(set) var downloading = false
    private(set) var downloadProblem: String?

    func answered() { if missing { missing = false; downloadProblem = nil } }
    func failed() { missing = true }

    @available(macOS 27, *)
    func download() {
        guard !downloading else { return }
        downloading = true
        downloadProblem = nil
        Task {
            let why = await BandOutline.downloadModel()
            downloading = false
            if let why { downloadProblem = "The download didn't finish: \(why)" } else { missing = false }
        }
    }
}
