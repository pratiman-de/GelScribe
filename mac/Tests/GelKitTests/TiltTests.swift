import Foundation
import Testing
@testable import GelKit

/// How far a gel is turned, judged from its bands.
@Suite struct TiltTests {
    struct Dice { var s: UInt64; mutating func next() -> Double { s = s &* 6364136223846793005 &+ 1442695040888963407; return Double(s >> 33) / Double(1 << 31) } }

    /// The signal map of a gel turned by `degrees` (its bands fall to the right when positive): `lanes` lanes with the bands at `rows`,
    /// each lane's own a little higher or lower, each band bent by `bow` rows, and some grain.
    func gel(_ degrees: Double, lanes: Int = 10, rows: (Int) -> [Double] = { _ in [80, 170, 260, 400] }, bow: Double = 2, uneven: Double = 1, grain: Double = 2) -> GrayImage {
        var dice = Dice(s: 7)
        let W = lanes * 80 + 60, H = 520, t = degrees * .pi / 180
        var px = [Float](repeating: 0, count: W * H)
        var bands: [(x: Double, y: Double, a: Double)] = []
        for l in 0..<lanes {
            for row in rows(l) {
                let off = uneven * (2 * dice.next() - 1), strength = 60 + 120 * dice.next()
                bands.append((70 + 80 * Double(l), row + off, strength))
            }
        }
        for y in 0..<H {
            for x in 0..<W {
                let dx = Double(x) - Double(W) / 2, dy = Double(y) - Double(H) / 2
                let u = dx * cos(t) + dy * sin(t) + Double(W) / 2, v = -dx * sin(t) + dy * cos(t) + Double(H) / 2
                var s = grain * dice.next()
                for b in bands where abs(u - b.x) < 45 {
                    let c = (u - b.x) / 27, d = v - b.y + bow * c * c
                    let edge = 1 + exp((abs(u - b.x) - 27) / 1.5)
                    if abs(d) < 25 { s += b.a * exp(-d * d / 40) / edge }
                }
                px[y * W + x] = Float(s)
            }
        }
        return GrayImage(width: W, height: H, pixels: px)
    }

    @Test(arguments: [-24, -15, -10, -7, -3, -1, 0, 0.5, 2, 5, 9, 10, 12, 18, 22]) func findsTheAngleItWasTurnedBy(_ a: Double) throws {
        let t = try #require(Detect.tilt(in: gel(a)))
        #expect(abs(t.degrees - a) < 0.25, "\(t)")
        #expect(!t.isRough)
    }

    @Test func lanesWithOtherBandsEachDoNotMislead() throws {
        // a staircase: every lane's bands stand 12 rows under the last one's, which is no tilt
        for a in [-2.0, 0, 3] {
            let t = try #require(Detect.tilt(in: gel(a, rows: { l in [60 + 12 * Double(l), 250 + 12 * Double(l)] })))
            #expect(abs(t.degrees - a) < 0.5, "\(a): \(t)")
        }
    }

    @Test func turningByWhatItSaysLevelsTheGel() throws {
        let g = gel(4)
        let t = try #require(Detect.tilt(in: g))
        let after = try #require(Detect.tilt(in: g.rotated(degrees: t.degrees, fill: 0)))
        #expect(abs(after.degrees) < 0.25, "\(t) then \(after)")
    }

    @Test func nothingToGoByIsNoAngle() {
        #expect(Detect.tilt(in: GrayImage(width: 400, height: 300, pixels: [Float](repeating: 0, count: 120_000))) == nil)
        #expect(Detect.tilt(in: gel(3, rows: { _ in [] })) == nil)
        #expect(Detect.tilt(in: GrayImage(width: 5, height: 5, pixels: [Float](repeating: 9, count: 25))) == nil)
    }

    @Test func oneStrongBandDoesNotSpeakForTheGel() {
        #expect(Detect.tilt(in: gel(3, rows: { $0 == 4 ? [200] : [] })) == nil)
        #expect(Detect.tilt(in: gel(3, rows: { $0 == 4 ? [100, 300] : [] })) == nil)
    }

    @Test func onlyWhatTheCropShowsCounts() throws {
        // the upper half leans one way, the lower half the other
        let a = gel(3, rows: { _ in [60, 130, 200] }), b = gel(-3, rows: { _ in [320, 390, 460] })
        let both = GrayImage(width: a.width, height: a.height, pixels: Array(a.pixels[..<(260 * a.width)] + b.pixels[(260 * a.width)...]))
        let up = try #require(both.tilt(inside: PixelRect(x0: 0, y0: 0, x1: Double(a.width), y1: 260)))
        let down = try #require(both.tilt(inside: PixelRect(x0: 0, y0: 265, x1: Double(a.width), y1: 520)))
        #expect(abs(up.degrees - 3) < 0.4 && abs(down.degrees + 3) < 0.4, "\(up) \(down)")
        #expect(both.tilt(inside: PixelRect(x0: 900, y0: 900, x1: 950, y1: 950)) == nil)
    }
}
