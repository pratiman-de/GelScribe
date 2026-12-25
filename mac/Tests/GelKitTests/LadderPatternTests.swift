import Foundation
import Testing
@testable import GelKit

// PageRuler Prestained is named by its pattern: a band missed anywhere never shifts the sizes below it. Every picture is made here.

@Suite struct LadderPatternTests {
    let mes: [Double] = [140, 115, 80, 70, 50, 40, 30, 25, 15, 10]
    let rows: [Double] = [75, 97, 140, 183, 232, 282, 340, 388, 473, 557]

    /// A ladder lane at column 60 (at row 0) running `lean` columns right per row; each band has its strength.
    private func map(_ bands: [(y: Double, strength: Double)], lean: Double = 0, height: Int = 620, width: Int = 200) -> GrayImage {
        var px = [Float](repeating: 0, count: width * height), seed: UInt32 = 9
        for y in 0..<height {
            let mid = 60 + lean * Double(y)
            let v = bands.reduce(0.0) { $0 + $1.strength * exp(-pow((Double(y) - $1.y) / 4, 2) / 2) }
            for x in 0..<width {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                px[y * width + x] = Float(seed >> 8) / Float(1 << 24) * 0.8 + (abs(Double(x) - mid) <= 20 ? Float(v) : 0)
            }
        }
        return GrayImage(width: width, height: height, pixels: px)
    }
    private func project() -> GelProject {
        var p = GelProject()
        p.lanes.centers = [60]; p.lanes.width = 50
        return p
    }
    private func ladder(_ change: [Int: Double] = [:]) -> [(y: Double, strength: Double)] {
        rows.enumerated().map { ($0.element, change[$0.offset] ?? ($0.offset == 3 ? 5 : 200)) }
    }
    private func sizes(_ p: GelProject) -> [Double: Double] {
        Dictionary((p.ladder?.bands ?? []).compactMap { b in b.size.map { ($0, b.y) } }) { a, _ in a }
    }
    private func find(_ p: inout GelProject, _ m: GrayImage, _ list: [Double]? = nil, rows r: ClosedRange<Double>? = nil) throws -> GelOps.FoundLadder {
        try #require(GelOps.findLadderBands(&p, dark: m, strip: nil, lane: 1, sizes: list ?? mes, rows: r ?? 0...620, gelCenterX: 100))
    }
    private func check(_ p: GelProject, without gone: Set<Int> = [], _ why: Comment = "") {
        let got = sizes(p)
        for (k, y) in rows.enumerated() {
            if gone.contains(k) { #expect(got[mes[k]] == nil, why) } else { #expect(got[mes[k]].map { abs($0 - y) <= 4 } == true, "\(mes[k]) at \(got[mes[k]] ?? -1), not \(y)") }
        }
    }

    @Test func aWeakBandOfTheTopPairDoesNotShiftTheRest() throws {
        // the second band of the pair at a tenth of the others, below what counts as a band by itself, and 70 next to nothing
        var p = project()
        let r = try find(&p, map(ladder([1: 20])))
        check(p)
        #expect(r.assigned && r.found == 10 && r.skipped.isEmpty && p.ladder!.bands.allSatisfy(\.auto))
    }

    @Test func aBandThatIsGoneIsLeftOutAndSaid() throws {
        for k in [1, 3, 5] {
            var p = project()
            let r = try find(&p, map(ladder([k: 0])))
            check(p, without: [k], "without \(mes[k])")
            #expect(r.skipped == [mes[k]] && p.ladder!.bands.count == 9)
        }
    }

    @Test func theLadderIsFollowedWhereItLeansOutOfItsLane() throws {
        for lean in [-0.03, 0.03] {
            var p = project()
            _ = try find(&p, map(ladder(), lean: lean))
            check(p, "lean \(lean)")
        }
    }

    @Test func withTheTopCroppedOffTheSizesStillFit() throws {
        var p = project()
        p.crop = PixelRect(x0: 0, y0: 118, x1: 200, y1: 620)
        let r = try find(&p, map(ladder()), rows: 118...620)
        check(p, without: [0, 1])
        #expect(r.skipped.isEmpty)   // they aren't missing: the figure doesn't show them
    }

    @Test func wrongGuessesFromBeforeArePutRight() throws {
        // what handing sizes out from the top made of this ladder: 115 on the 80 band, and so on down
        var p = project()
        p.ladder = Ladder(lane: 1, name: nil, sizes: mes, bands: zip([75.0, 140, 232, 282, 340, 388, 473, 557], [140.0, 115, 80, 70, 50, 40, 25, 15]).map {
            LadderBand(y: $0, size: $1, auto: true)
        })
        let r = try find(&p, map(ladder([1: 20])))
        check(p)
        #expect(r.added == 2 && p.ladder!.bands.count == 10)
    }

    @Test func aConfirmedSizeAndOtherLaddersAreLeftToTheOldWay() throws {
        var p = project()
        p.ladder = Ladder(lane: 1, name: nil, sizes: mes, bands: [LadderBand(y: 75, size: 200)])
        let r = try find(&p, map(ladder()))
        #expect(!r.assigned && p.ladder!.bands.filter { $0.size != nil }.map(\.size) == [200])
        // a list that isn't this ladder's: from the top, as before
        var q = project()
        _ = try find(&q, map(ladder([3: 200])), [200, 150, 100, 75, 50, 37, 25, 20, 15, 10])
        #expect(q.ladder!.bands.map(\.size) == [200, 150, 100, 75, 50, 37, 25, 20, 15, 10])
    }

    @Test func bandsThatAreNoLadderAreNotMadeOne() {
        let pattern = LadderPattern.pageRulerPrestained
        let even = (0..<9).map { LadderPattern.Peak(y: 60 + 55 * Double($0), height: 1) }
        #expect(pattern.fit(even, rows: 0...620) == nil)
        #expect(pattern.fit([], rows: 0...620) == nil)
        #expect(pattern.fit(Array(even.prefix(4)), rows: 0...620) == nil)
        // a flat picture, and one narrower than a lane
        let flat = GrayImage(width: 8, height: 40, pixels: [Float](repeating: 0, count: 320))
        #expect(GelOps.patternBands(pattern, in: flat, line: .init(x: 4, lean: 0, width: 50), rows: 0...40) == nil)
    }
}
