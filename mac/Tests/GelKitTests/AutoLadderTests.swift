import Foundation
import Testing
@testable import GelKit

@Suite struct AutoLadderTests {
    /// A signal map with Gaussian bands: `bands` are (lane centre x, row y, strength 0…255).
    func dark(_ bands: [(Double, Double, Float)], width: Int = 300, height: Int = 600) -> GrayImage {
        var px = [Float](repeating: 0, count: width * height)
        for (cx, cy, a) in bands {
            for y in max(0, Int(cy) - 15)...min(height - 1, Int(cy) + 15) {
                let g = a * Float(exp(-pow(Double(y) - cy, 2) / (2 * 16)))
                for x in max(0, Int(cx) - 22)...min(width - 1, Int(cx) + 22) { px[y * width + x] += g }
            }
        }
        return GrayImage(width: width, height: height, pixels: px)
    }
    let ys: [Double] = [80, 140, 220, 320, 450]
    func project() -> GelProject {
        var p = GelProject()
        p.lanes.centers = [50, 150, 250]; p.lanes.width = 60
        return p
    }
    func ladderMap() -> GrayImage { dark(ys.map { (50, $0, 200) } + [(150, 300, 250), (250, 100, 250)]) }

    @Test func ticksEveryBandOfTheLaneAndGuessesTheSizes() throws {
        var p = project()
        let r = try #require(GelOps.findLadderBands(&p, dark: ladderMap(), strip: nil, lane: 1, sizes: [100, 70, 50, 35, 25],
                                                    rows: 0...600, gelCenterX: 150))
        #expect(r == GelOps.FoundLadder(lane: 1, found: 5, added: 5, assigned: true))
        let b = try #require(p.ladder?.bands)
        #expect(b.map(\.y) == ys)                       // the bands of lane 1 only
        #expect(b.map(\.size) == [100, 70, 50, 35, 25])
        #expect(b.allSatisfy { $0.auto })                   // every size is a guess until confirmed
        #expect(p.ladder?.lane == 1 && p.ladder?.side == .left)
    }

    @Test func aSecondRunAddsNothingAndConfirmedSizesStay() throws {
        var p = project()
        _ = GelOps.findLadderBands(&p, dark: ladderMap(), strip: nil, lane: 1, sizes: [100, 70, 50, 35, 25], rows: 0...600, gelCenterX: 150)
        let once = p
        let again = try #require(GelOps.findLadderBands(&p, dark: ladderMap(), strip: nil, lane: 1, sizes: [100, 70, 50, 35, 25],
                                                        rows: 0...600, gelCenterX: 150))
        #expect(again.added == 0 && !again.assigned)
        #expect(p == once)

        // the user confirms one size and deletes a tick: finding again brings the tick back without a size, and re-assigns nothing
        p.ladder!.bands[0].size = 130; p.ladder!.bands[0].auto = false
        p.ladder!.bands.remove(at: 2)
        let third = try #require(GelOps.findLadderBands(&p, dark: ladderMap(), strip: nil, lane: 3, sizes: [100, 70, 50, 35, 25],
                                                        rows: 0...600, gelCenterX: 150))
        #expect(third == GelOps.FoundLadder(lane: 1, found: 5, added: 1, assigned: false))   // the ladder keeps its lane
        #expect(p.ladder!.bands.map(\.size) == [130, 70, nil, 35, 25])
        #expect(third.summary(sizes: 5).contains("already confirmed"))
    }

    @Test func onlyBandsTheFigureShowsAndOnlyALaneThatExists() throws {
        var p = project()
        let r = try #require(GelOps.findLadderBands(&p, dark: ladderMap(), strip: nil, lane: 1, sizes: [100, 70, 50], rows: 100...400, gelCenterX: 150))
        #expect(r.found == 3)
        #expect(p.ladder!.bands.map(\.y) == [140, 220, 320])
        var q = project()
        #expect(GelOps.findLadderBands(&q, dark: ladderMap(), strip: nil, lane: 4, sizes: [], rows: 0...600, gelCenterX: 150) == nil)
        #expect(q == project())
        var none = GelProject()
        #expect(GelOps.findLadderBands(&none, dark: ladderMap(), strip: nil, lane: 1, sizes: [], rows: 0...600, gelCenterX: 150) == nil)
    }

    @Test func moreBandsThanSizesLeavesTheExtraUnsized() throws {
        var p = project()
        let r = try #require(GelOps.findLadderBands(&p, dark: ladderMap(), strip: nil, lane: 1, sizes: [100, 70, 50], rows: 0...600, gelCenterX: 150))
        #expect(r.found == 5 && r.assigned)
        #expect(p.ladder!.bands.map(\.size) == [100, 70, 50, nil, nil])
        #expect(r.summary(sizes: 3) == "Found 5 bands in lane 1.")
    }

    // A real ladder's rows and sizes: the fourth band (70) is a coloured reference band that can scan very faint.
    let rows10: [Double] = [262, 315, 418, 455, 549, 612, 692, 744, 887, 999]
    let sizes10: [Double] = [140, 115, 80, 70, 50, 40, 30, 25, 15, 10]

    @Test func theSpacingShowsWhichBandIsMissing() throws {
        let without70 = rows10.filter { $0 != 455 }
        // the faint band is there: it is ticked, and a stray faint peak elsewhere is not
        let add = try #require(GelOps.missingBand(strong: without70, faint: [455, 500, 830], sizes: sizes10))
        #expect(add.add == [455] && add.drop.isEmpty)
        // it isn't there at all: its size is left out, so the sizes below it stay on their own bands
        let drop = try #require(GelOps.missingBand(strong: without70, faint: [], sizes: sizes10))
        #expect(drop.add.isEmpty && drop.drop == [3])
        // nothing is missing, or the bands simply stop before the list does: the plain top-down guess stands
        #expect(GelOps.missingBand(strong: rows10, faint: [500], sizes: sizes10) == nil)
        #expect(GelOps.missingBand(strong: Array(rows10.prefix(7)), faint: [], sizes: sizes10) == nil)
        #expect(GelOps.missingBand(strong: [100, 200, 300], faint: [150], sizes: sizes10) == nil)   // too few bands to judge
    }

    @Test func aFaintLadderBandIsTickedAndTheSizesStayRight() throws {
        var p = project()
        let map = dark(rows10.map { (50, $0, $0 == 455 ? 14 : 200) }, height: 1100)   // the 70 band at 7 % of the others
        let r = try #require(GelOps.findLadderBands(&p, dark: map, strip: nil, lane: 1, sizes: sizes10, rows: 0...1100, gelCenterX: 150))
        #expect(r.found == 10 && r.added == 10 && r.assigned && r.faint == [455] && r.skipped.isEmpty)
        #expect(p.ladder!.bands.map(\.y) == rows10)
        #expect(p.ladder!.bands.map(\.size) == sizes10)
        #expect(r.summary(sizes: 10) == "Found 10 bands in lane 1. One is faint (row 455), ticked because the spacing fits a band there.")

        // too faint to find at all: nine ticks, and 70 is skipped instead of shifting every size below it
        var q = project()
        let gone = dark(rows10.filter { $0 != 455 }.map { (50, $0, 200) }, height: 1100)
        let s = try #require(GelOps.findLadderBands(&q, dark: gone, strip: nil, lane: 1, sizes: sizes10, rows: 0...1100, gelCenterX: 150))
        #expect(s.found == 9 && s.faint.isEmpty && s.skipped == [70])
        #expect(q.ladder!.bands.map(\.size) == [140, 115, 80, 50, 40, 30, 25, 15, 10])
        #expect(s.summary(sizes: 10) == "Found 9 bands in lane 1. No band was found for 70, so the sizes skip it.")
    }
}
