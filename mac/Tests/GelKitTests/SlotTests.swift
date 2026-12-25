import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

/// The big picture copies are let go while nobody uses them and made again when somebody does: what comes back must be what was there.
@Suite struct SlotTests {
    @Test func aValueIsMadeOnceWhileInUseAndGoesWhenIdle() async throws {
        let slot = Slot<[Int]>(keep: 0.4)
        var made = 0
        for _ in 0..<3 { #expect(slot.get { made += 1; return [1, 2, 3] } == [1, 2, 3]) }
        #expect(made == 1 && slot.isFull)
        for _ in 0..<200 where slot.isFull { try await Task.sleep(for: .milliseconds(50)) }   // (up to 10 s on a busy Mac)
        #expect(!slot.isFull)
        #expect(slot.get { made += 1; return [1, 2, 3] } == [1, 2, 3])
        #expect(made == 2)
        for _ in 0..<200 where slot.isFull { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!slot.isFull, "it is watched again after being made again")
    }

    @Test func aStartingValueGoesToo() async throws {
        let slot = Slot("here", keep: 0.1)
        for _ in 0..<200 where slot.isFull { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!slot.isFull)
        #expect(slot.get { "again" } == "again")
    }

    @Test func manyAskingAtOnceGetOneValue() {
        let slot = Slot<Int>(), lock = NSLock()
        nonisolated(unsafe) var count = 0
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            #expect(slot.get { lock.withLock { count += 1 }; return 7 } == 7)
        }
        #expect(count == 1)
    }

    @Test(arguments: [0, 1, 63, 64, 65, 1000]) func aMaskHoldsWhatItWasGiven(n: Int) {
        for step in [1, 2, 7, 64] {
            let yes = (0..<n).map { $0 % step == step - 1 }
            let mask = PixelMask(yes)
            #expect(Array(mask) == yes)
            #expect(mask.count == n && mask.any == yes.contains(true))
            #expect(mask.contains(true) == yes.contains(true) && mask.contains(false) == yes.contains(false))
        }
        let none = PixelMask([Bool](repeating: false, count: n))
        #expect(!none.any && Array(none) == [Bool](repeating: false, count: n) && none.contains(false) == (n > 0))
    }

    // MARK: pictures made again

    enum Kind: String, CaseIterable { case gray8, gray16, linearGray, colour }

    /// A made-up scan with bands, two white corner wedges and a dark rim, 260 x 180.
    private func scan(_ kind: Kind) -> Data {
        let w = 260, h = 180
        func level(_ x: Int, _ y: Int, _ c: Int) -> Double {
            if x + y * 3 < 60 || (w - x) + (h - y) * 3 < 60 { return 1 }
            if x < 6 { return 0 }
            let band = exp(-pow(Double(y - 60 - 9 * c) / 4, 2)) + 0.6 * exp(-pow(Double(y - 120) / 6, 2))
            let lane = (x / 40) % 2 == 0 ? 1.0 : 0.3
            return min(1, max(0, 0.82 - 0.6 * band * lane + 0.0003 * Double((x * 31 + y * 17 + c * 5) % 97)))
        }
        let space: CGColorSpace, bits: Int, comps: Int, alpha: UInt32, data: Data
        switch kind {
        case .gray8:
            (space, bits, comps, alpha) = (CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, 8, 1, CGImageAlphaInfo.none.rawValue)
            data = Data((0..<(w * h)).map { UInt8(level($0 % w, $0 / w, 0) * 255) })
        case .gray16, .linearGray:
            space = CGColorSpace(name: kind == .gray16 ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.linearGray)!
            (bits, comps, alpha) = (16, 1, CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
            data = (0..<(w * h)).map { UInt16(level($0 % w, $0 / w, 0) * 65535).littleEndian }.withUnsafeBytes { Data($0) }
        case .colour:
            (space, bits, comps, alpha) = (CGColorSpace(name: CGColorSpace.sRGB)!, 8, 4, CGImageAlphaInfo.noneSkipLast.rawValue)
            data = Data((0..<(w * h * 4)).map { $0 % 4 == 3 ? 255 : UInt8(level(($0 / 4) % w, ($0 / 4) / w, $0 % 4) * 255) })
        }
        let img = CGImage(width: w, height: h, bitsPerComponent: bits, bitsPerPixel: bits * comps, bytesPerRow: w * comps * bits / 8, space: space,
                          bitmapInfo: CGBitmapInfo(rawValue: alpha), provider: CGDataProvider(data: data as CFData)!, decode: nil,
                          shouldInterpolate: false, intent: .defaultIntent)!
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.tiff.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    private func bytes(_ g: GrayImage?) -> [UInt32]? { g?.pixels.map(\.bitPattern) }
    private func bytes(_ c: CGImage?) -> Data? { c?.dataProvider?.data as Data? }

    @Test(arguments: Kind.allCases) func whatIsMadeAgainIsTheSame(kind: Kind) throws {
        let data = scan(kind)
        for (degrees, turn, flip, fills) in [(0.0, 0, GelFlip.none, false), (0, 0, .none, true), (2.3, 0, .none, true), (-6.1, 1, .none, false),
                                             (1.4, 3, .horizontal, true), (0, 2, .vertical, true)] {
            var p = GelProject(image: "x.tif")
            p.strict = false; p.rotateDeg = degrees; p.turn = turn; p.flip = flip; p.fillPadding = fills
            p.display = DisplaySettings(black: 0.1, white: 0.85)
            let source = try SourceImage(data: data), w = WorkingImage(source: source, project: p)
            #expect(source.hasStored == (kind == .linearGray), "the linear scan is here for its second copy")
            struct All: Equatable { var numbers: [[UInt32]?], pictures: [Data?], stats: [String] }
            func all() -> All {
                All(numbers: [source.gray, source.stored, w.analysis, w.measured, w.bandMap(bandsDark: true), w.bandMap(bandsDark: false)].map(bytes),
                    pictures: [w.figureImage(project: p), w.figureImage(project: p, asGray: true), w.viewImage(project: p, enhance: false),
                               w.viewImage(project: p, enhance: true), w.viewImage(project: p, enhance: false, maxSide: 90)].map(bytes),
                    stats: ["\(w.gelStats(crop: PixelRect(x0: 20, y0: 20, x1: 120, y1: 110)))",
                            "\(GelOps.measure(PixelRect(x0: 82, y0: 50, x1: 118, y1: 70), in: w, bandsDark: true, settings: Measurements(border: 3)))"])
            }
            let before = all()
            #expect(before.numbers[2] != nil && before.pictures.allSatisfy { $0 != nil })
            w.letGoOfCopies(); source.letGoOfCopies()
            #expect(all() == before, "\(kind.rawValue) at \(degrees)°, turn \(turn), flip \(flip)")
            // and asked for in another order, each from nothing
            w.letGoOfCopies(); source.letGoOfCopies()
            #expect(bytes(w.measured) == before.numbers[3])
            w.letGoOfCopies(); source.letGoOfCopies()
            #expect(bytes(w.bandMap(bandsDark: true)) == bytes(w.darkness(bandsDark: true)))
            w.letGoOfCopies(); source.letGoOfCopies()
            #expect(bytes(w.figureImage(project: p)) == before.pictures[0])
        }
    }
}
