import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// Scanner counts stored as floating-point numbers (LI-COR Image Studio's raw TIFFs: 16-bit floats, in tiles) open as the
// 16-bit integers they are. Every image here is made in code.

/// The bits of the 16-bit float for `v` (a number that format holds exactly, an infinity or NaN).
private func halfBits(_ v: Double) -> UInt16 {
    if v.isNaN { return 0x7E00 }
    let sign: UInt16 = v < 0 ? 0x8000 : 0, a = abs(v)
    if a == 0 { return sign }
    if a.isInfinite { return sign | 0x7C00 }
    let e = Int(floor(log2(a)))
    return sign | UInt16(e + 15) << 10 | UInt16((a / pow(2, Double(e)) - 1) * 1024)
}

/// A gray floating-point TIFF in 16 x 16 tiles, the way the scanner writes them: 16- or 32-bit, either byte order.
func floatTIFF(_ values: [Double], width: Int, height: Int, bits: Int = 16, bigEndian: Bool = false) -> Data {
    let tile = 16, across = (width + tile - 1) / tile, down = (height + tile - 1) / tile, n = bits / 8
    var out = Data((bigEndian ? "MM" : "II").utf8)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: bigEndian ? v.bigEndian : v.littleEndian) { out.append(contentsOf: $0) } }
    put(UInt16(42)); put(UInt32(8 + across * down * tile * tile * n))
    for ty in 0..<down {
        for tx in 0..<across {
            for y in 0..<tile {
                for x in 0..<tile {
                    let sx = tx * tile + x, sy = ty * tile + y
                    let v = sx < width && sy < height ? values[sy * width + sx] : 0   // a tile's part past the edge is padding
                    if bits == 16 { put(halfBits(v)) } else { put(Float(v).bitPattern) }
                }
            }
        }
    }
    let count = across * down, arrays = UInt32(out.count + 2 + 11 * 12 + 4)
    let tags: [(UInt16, UInt16, UInt32, UInt32)] = [
        (256, 3, 1, UInt32(width)), (257, 3, 1, UInt32(height)), (258, 3, 1, UInt32(bits)), (259, 3, 1, 1), (262, 3, 1, 1), (277, 3, 1, 1),
        (322, 3, 1, UInt32(tile)), (323, 3, 1, UInt32(tile)), (324, 4, UInt32(count), arrays), (325, 4, UInt32(count), arrays + UInt32(count * 4)),
        (339, 3, 1, 3)]
    put(UInt16(tags.count))
    for (tag, type, c, value) in tags {
        put(tag); put(type); put(c)
        if type == 3 { put(UInt16(value)); put(UInt16(0)) } else { put(value) }   // a short fills the first half of the value field
    }
    put(UInt32(0))
    for i in 0..<count { put(UInt32(8 + i * tile * tile * n)) }
    for _ in 0..<count { put(UInt32(tile * tile * n)) }
    return out
}

/// The stored level of every pixel, read back from the gray values.
private func levels(_ s: SourceImage) -> [Int] { s.gray.pixels.map { Int($0 * 65535) } }

private func failure(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch { return error.localizedDescription } }

/// 40 x 24 counts: a ramp that passes the sizes where a 16-bit float's steps grow (1024, 2048 …), all whole numbers it holds.
private let ramp: [Double] = (0..<960).map { (i: Int) -> Double in
    if i < 600 { return Double(i) }
    return Double(min(65504, (i - 599) * 1024))
}

@Suite struct FloatCounts {
    @Test func wholeNumberCountsOpenAsThe16BitIntegersTheyAre() throws {
        for big in [false, true] {
            let s = try SourceImage(data: floatTIFF(ramp, width: 40, height: 24, bigEndian: big))
            #expect(s.width == 40 && s.height == 24 && s.bitsPerComponent == 16 && s.colorModel == "Gray")
            #expect(s.scale == ValueScale(maxValue: 65535) && s.countsFromFloat)
            #expect(levels(s) == ramp.map { Int($0) })
        }
        let wide = try SourceImage(data: floatTIFF(ramp, width: 40, height: 24, bits: 32))   // 32-bit floats of whole numbers too
        #expect(wide.bitsPerComponent == 16 && wide.countsFromFloat && levels(wide) == ramp.map { Int($0) })
        let plain = try SourceImage(data: gelPNG(width: 40, height: 40))
        #expect(!plain.countsFromFloat)
    }

    @Test func aSaturatedPixelIsTheTopOfTheScale() throws {
        var v = ramp
        v[5 * 40 + 7] = .infinity
        let s = try SourceImage(data: floatTIFF(v, width: 40, height: 24))
        #expect(levels(s)[5 * 40 + 7] == 65535 && levels(s)[5 * 40 + 8] == Int(ramp[5 * 40 + 8]))
    }

    @Test func otherFloatingPointImagesAreStillRefused() throws {
        func message(_ bits: Int) -> String {
            "This image has \(bits)-bit floating-point values, which GelScribe doesn't support. Export it from your scanner's software as a 16-bit TIFF and open that."
        }
        for odd in [0.5, -3, Double.nan, -Double.infinity] {
            var v = ramp
            v[100] = odd
            #expect(failure { _ = try SourceImage(data: floatTIFF(v, width: 40, height: 24)) } == message(16), "\(odd)")
        }
        for odd in [0.5, 70000, Double.infinity] {   // 32-bit floats have no need of infinity for a saturated count
            var v = ramp
            v[100] = odd
            #expect(failure { _ = try SourceImage(data: floatTIFF(v, width: 40, height: 24, bits: 32)) } == message(32), "\(odd)")
        }
    }

    /// 64 x 48: `background` everywhere, three bands of `band` counts, and one saturated speck.
    private func scan(background: Double, band: Double) -> Data {
        var v = [Double](repeating: background, count: 64 * 48)
        for y in [10, 11, 24, 25, 38, 39] { for x in 8..<56 { v[y * 64 + x] = band } }
        v[3 * 64 + 2] = .infinity
        return floatTIFF(v, width: 64, height: 48)
    }

    @Test func aNewProjectStartsAtTheAutoRangeWithThePolarityOfThePicture() throws {
        let bright = try GelPackage.create(imageData: scan(background: 80, band: 500), imageName: "raw.tif").project
        #expect(bright.display.black == 80.0 / 65535 && bright.display.white == 500.0 / 65535)   // not 80 to the speck's 65535
        #expect(!bright.display.bandsDark && !bright.display.invert && bright.display.gamma == 1)
        let dark = try GelPackage.create(imageData: scan(background: 3000, band: 400), imageName: "raw.tif").project
        #expect(dark.display.black == 400.0 / 65535 && dark.display.white == 3000.0 / 65535 && dark.display.bandsDark)
        // a second gel takes the first one's polarity, and its own Auto range
        var pkg = try GelPackage.create(imageData: scan(background: 80, band: 500), imageName: "a.tif")
        try pkg.addStrip(imageData: scan(background: 60, band: 900), imageName: "b.tif")
        let d = pkg.project.strips[0].display
        #expect(d.black == 60.0 / 65535 && d.white == 900.0 / 65535 && !d.bandsDark)
    }

    @Test func theSpeckCountsAsSaturatedWhenMeasured() throws {
        var pkg = try GelPackage.create(imageData: scan(background: 80, band: 500), imageName: "raw.tif")
        pkg.project.measure.boxes = [BandBox(rect: PixelRect(x0: 0, y0: 0, x1: 6, y1: 6), name: "speck"),
                                     BandBox(rect: PixelRect(x0: 8, y0: 8, x1: 56, y1: 14), name: "band")]
        let w = WorkingImage(source: try pkg.decodeMain(), project: pkg.project)
        let rows = GelOps.measureAll(pkg.project) { _ in w }
        #expect(rows.map(\.saturated) == [1, 0])
        #expect(rows[1].background == 80 && rows[1].signal == Double(2 * 48 * (500 - 80)))
    }
}

@Suite struct GrayLevels {
    /// Every level of a 16-bit gray file reads back as itself, not as the level below.
    @Test func every16BitLevelReadsBackAsItself() throws {
        let px = (0..<65536).map { UInt16($0) }
        let img = try #require(CGImage(width: 256, height: 256, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: 512,
                          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
                          provider: CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData)!, decode: nil,
                          shouldInterpolate: false, intent: .defaultIntent))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        #expect(CGImageDestinationFinalize(dest))
        let s = try SourceImage(data: out as Data)
        #expect(s.bitsPerComponent == 16)
        #expect(s.gray.pixels.enumerated().allSatisfy { Int($0.element * 65535) == $0.offset })
        #expect(s.gray.pixels.enumerated().allSatisfy { $0.element == Float($0.offset) / 65535 })
    }
}
