import Foundation
import Testing
@testable import GelKit

// Lanes found on a two-channel scan like a LI-COR one: the 700 channel has a very bright ladder and faint sample lanes (one band
// each) with specks of dust, the 800 channel has the same lanes clearly. Darkness maps (bands positive) made here.

/// A darkness map `lanes` lanes `pitch` px apart (centres at pitch, 2 pitch, …), lane 1 the ladder. `ladder` and `sample`: band
/// strength; `bands`: how many bands a sample lane has; `specks`: dust dots between the lanes.
private func map(lanes: Int = 13, pitch: Int = 60, height: Int = 400, ladder: Float, sample: Float, bands: Int, specks: Bool) -> GrayImage {
    let width = pitch * (lanes + 1)
    var px = [Float](repeating: 0, count: width * height)
    var seed: UInt32 = 7
    func noise() -> Float { seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 8) / Float(1 << 24) * 0.006 }
    for y in 0..<height {
        for x in 0..<width {
            var v = noise()
            for l in 1...lanes {
                let dx = Double(x - pitch * l)
                guard abs(dx) < Double(pitch) * 0.38 else { continue }
                v += (l == 1 ? ladder : sample) * 0.25   // a lane's smear: every lane is a little darker than the gaps
                let rows = l == 1 ? stride(from: 40, to: height - 20, by: 40).map { $0 } : (0..<bands).map { 60 + $0 * (height - 100) / max(1, bands) }
                for r in rows { v += (l == 1 ? ladder : sample) * Float(exp(-pow(Double(y - r) / 4, 2) / 2)) }
            }
            px[y * width + x] = v
        }
    }
    if specks {   // small dots in the gaps, and one big blot
        for (cx, cy, r) in [(90, 200, 3), (150, 80, 2), (330, 300, 3), (510, 150, 2), (630, 330, 14), (750, 220, 3)] {
            for y in max(0, cy - r)...min(height - 1, cy + r) { for x in max(0, cx - r)...min(width - 1, cx + r) where (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r {
                px[y * width + x] = 0.9
            } }
        }
    }
    return GrayImage(width: width, height: height, pixels: px, sourceBits: 16)
}

@Suite struct LaneFinding {
    private let c700 = map(ladder: 0.9, sample: 0.03, bands: 1, specks: true)
    private let c800 = map(ladder: 0.3, sample: 0.25, bands: 6, specks: false)

    private func check(_ fit: LaneFit, _ why: Comment) {
        #expect(fit.centers.count == 13, why)
        for (i, c) in fit.centers.enumerated() where i < 13 { #expect(abs(c - Double(60 * (i + 1))) < 5, "\(why): lane \(i + 1) at \(c)") }
    }

    @Test func theOldWayLosesTheFaintLanes() {
        #expect(Detect.lanes(in: c700).centers.count != 13)   // what went wrong before: the ladder drowns them
    }

    @Test func bothChannelsTogetherFindEveryLane() {
        check(Detect.lanes(inAll: [c700, c800]), "both channels")
        check(Detect.lanes(inAll: [c700, c800], count: 13), "both channels, 13 asked for")
        check(Detect.lanes(inAll: [c800]), "the 800 channel alone")
    }

    @Test func aFaintEmptyLaneInTheMiddleIsStillALane() {
        var m = c800
        let W = m.width
        for y in 0..<m.height { for x in (60 * 6 - 25)...(60 * 6 + 25) { m.pixels[y * W + x] = 0.002 } }   // lane 6 left empty
        check(Detect.lanes(inAll: [m]), "an empty lane 6")
    }

    @Test func mapsOfAnotherWidthAreRefused() {
        #expect(Detect.lanes(inAll: [c700, map(lanes: 5, ladder: 1, sample: 1, bands: 2, specks: false)]).centers.isEmpty)
        #expect(Detect.lanes(inAll: []).centers.isEmpty)
    }
}
