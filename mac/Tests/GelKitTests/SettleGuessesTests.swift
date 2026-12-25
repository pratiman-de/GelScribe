import Foundation
import Testing
@testable import GelKit

/// One size put right by the user, and the guesses that follow it.
@Suite struct SettleGuessesTests {
    let list: [Double] = [250, 150, 100, 75, 50, 37, 25, 20, 15, 10]
    /// Rows where these sizes run on a gel whose log(size) falls evenly down the lane.
    func rows(_ sizes: [Double]) -> [Double] { sizes.map { (100 + 500 * log10(250 / $0)).rounded() } }

    /// A ladder whose bands are those of `real`, sized from the top of the list as guesses.
    func project(_ real: [Double], given: [Double?]? = nil) -> GelProject {
        var p = GelProject()
        p.ladder = Ladder(sizes: list)
        let given = given ?? real.indices.map { list[$0] }
        p.ladder!.bands = zip(rows(real), given).map { LadderBand(y: $0, size: $1, auto: $1 != nil) }
        return p
    }
    func correct(_ p: inout GelProject, _ i: Int, _ size: Double) -> Int {
        p.ladder!.bands[i].size = size; p.ladder!.bands[i].auto = false
        return GelOps.settleGuesses(&p, around: p.ladder!.bands[i].id, sizes: list, systems: [])
    }
    func sizes(_ p: GelProject) -> [Double?] { p.ladder!.bands.map(\.size) }

    @Test func oneCorrectionPutsTheOthersRightWhenTheTopBandsAreMissing() {
        for gone in 1...3 {
            let real = Array(list.dropFirst(gone))
            for i in real.indices {
                var p = project(real)
                #expect(correct(&p, i, real[i]) == real.count - 1)
                #expect(sizes(p) == real)
                #expect(p.ladder!.bands.filter(\.auto).count == real.count - 1)   // the others are still guesses
            }
        }
    }

    @Test func aBandMissingInsideIsLeftOutWhereTheGapIs() {
        let real: [Double] = [250, 150, 100, 50, 37, 25, 20, 15, 10]   // no 75
        var p = project(real)
        #expect(correct(&p, 5, 25) == 5)
        #expect(sizes(p) == real)
    }

    @Test func sizesTheUserSetNeverChange() {
        let real = Array(list.dropFirst())
        var p = project(real)
        p.ladder!.bands[8].size = 12; p.ladder!.bands[8].auto = false   // typed, and not in the list
        #expect(correct(&p, 0, 150) == 7)
        #expect(sizes(p) == [150, 100, 75, 50, 37, 25, 20, 15, 12])

        // two of the user's sizes that can't both be right in this order: only the typed one changes
        p = project(real)
        p.ladder!.bands[1].auto = false   // confirmed as 150
        let before = p
        #expect(correct(&p, 0, 75) == 0)
        #expect(sizes(p) == [75] + sizes(before).dropFirst())
    }

    @Test func aSizeThatIsNotInTheListAndASkippedTickChangeNothingElse() {
        var p = project(Array(list.dropFirst()))
        #expect(correct(&p, 0, 160) == 0)
        p.ladder!.bands[3].ignore = true; p.ladder!.bands[3].size = nil; p.ladder!.bands[3].auto = false
        #expect(GelOps.settleGuesses(&p, around: p.ladder!.bands[3].id, sizes: list, systems: []) == 0)
        #expect(GelOps.settleGuesses(&p, around: UUID(), sizes: list, systems: []) == 0)
        // the skipped one stays skipped when another is put right
        #expect(correct(&p, 0, 150) == 7)
        #expect(p.ladder!.bands[3].size == nil && p.ladder!.bands[3].ignore)
    }

    @Test func aBandAtTheBottomWithNoSizeLeftLosesItsGuess() {
        // the top band is missing and the dye front was ticked as the last one
        var p = project(Array(list.dropFirst()))
        p.ladder!.bands.append(LadderBand(y: 900, size: 10, auto: true))
        #expect(correct(&p, 0, 150) == 9)
        #expect(sizes(p) == Array(list.dropFirst()) + [nil])
        #expect(p.ladder!.bands.last?.auto == false)
    }

    @Test func gelsUnderItThatCarryTheLadderOnFollow() {
        var p = GelProject()
        p.strips = [GelStrip(image: "b.png")]
        p.ladder = Ladder(sizes: list)
        let top: [Double] = [150, 100, 75, 50], under: [Double] = [37, 25, 20, 15, 10]
        p.ladder!.bands = zip(rows(top), list).map { LadderBand(y: $0, size: $1, auto: true) }
            + zip(rows(under).map { $0 - 400 }, list.dropFirst(4)).map { LadderBand(y: $0, size: $1, auto: true, strip: 1) }
        #expect(correct(&p, 0, 150) == 8)
        #expect(sizes(p) == top + under)
    }

    @Test func aLongListOfOnesOwnIsQuick() {
        let long = (0..<200).map { 1000.0 - 4 * Double($0) }
        let start = Date()
        let r = GelOps.sizesAgreeing(ys: (0..<100).map { Double($0) * 8 }, fixed: [40: 60], from: 0, to: 200, lists: [long])
        #expect(r?.count == 100 && r?[40] == 60)
        #expect(Date().timeIntervalSince(start) < 3)
    }
}
