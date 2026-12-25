import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// Find Lanes looks only at the columns the crop keeps, and gives its lanes in the whole picture's columns.

@Suite struct CropLanesTests {
    /// A picture of dark lanes 50 px apart, the first at column 50, each with three bands.
    private func scan(lanes: Int) throws -> SourceImage {
        let width = 50 * (lanes + 1), height = 260
        var px = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                var v = 52000 + Double((x * 7 + y * 13) % 9) * 60
                for l in 1...lanes where abs(x - 50 * l) < 17 { for r in [60, 130, 200] { v -= 36000 * exp(-pow(Double(y - r) / 4, 2) / 2) } }
                px[y * width + x] = UInt16(max(0, v))
            }
        }
        let img = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
                          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                          provider: CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData)!, decode: nil, shouldInterpolate: false,
                          intent: .defaultIntent)!
        let out = NSMutableData(), dest = CGImageDestinationCreateWithData(out, UTType.tiff.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return try SourceImage(data: out as Data)
    }
    private func find(_ s: SourceImage, _ crop: PixelRect?, count: Int? = nil) -> LaneFit {
        var p = GelProject(); p.crop = crop
        let w = WorkingImage(source: s, project: p)
        return GelOps.findLanes(p, count: count) { _ in w }
    }

    @Test func onlyTheLanesInsideTheCropAreFound() throws {
        let s = try scan(lanes: 12)
        #expect(find(s, nil).centers.count == 12)
        let fit = find(s, PixelRect(x0: 175, y0: 0, x1: 475, y1: 260))   // lanes 4 to 9
        #expect(fit.centers.count == 6)
        for (c, want) in zip(fit.centers, [200.0, 250, 300, 350, 400, 450]) { #expect(abs(c - want) < 4, "\(c), not \(want)") }
        // a number typed is the number in the crop
        #expect(find(s, PixelRect(x0: 175, y0: 0, x1: 475, y1: 260), count: 6).centers.allSatisfy { $0 > 175 && $0 < 475 })
        // more than the crop has room for
        #expect(find(s, PixelRect(x0: 175, y0: 0, x1: 275, y1: 260), count: 12).centers.isEmpty)
    }

    @Test func aCropOfRowsOnlyChangesNothing() throws {
        let s = try scan(lanes: 8)
        #expect(find(s, PixelRect(x0: 0, y0: 110, x1: 450, y1: 150)) == find(s, nil))
    }

    @Test func sideBySideAGelsOwnColumnsCount() throws {
        let s = try scan(lanes: 10)
        var p = GelProject(), strip = GelStrip(image: "b.tif")
        strip.left = 125; strip.right = 375
        p.strips = [strip]
        GelOps.setArrangement(&p, .sideBySide)
        let w = WorkingImage(source: s, project: GelProject())
        let fit = GelOps.findLanes(p, gel: 1, count: nil) { _ in w }
        #expect(fit.centers.count == 5 && abs((fit.centers.first ?? 0) - 150) < 4)
        #expect(GelOps.findLanes(p, count: nil) { _ in w }.centers.count == 10)   // the other gel isn't cropped
    }
}
