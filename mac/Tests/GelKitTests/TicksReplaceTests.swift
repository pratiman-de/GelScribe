import Foundation
import Testing
@testable import GelKit

// `gelscribe edit --ticks Y,Y,…` sets the ticks of the gel it acts on: it replaces the ticks that gel had (made by --find-ladder,
// say), and leaves every other gel's alone. Every image here is made in code (`Bench`).

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct TicksReplaceCommandLine {
    private func project(_ b: Bench, _ name: String = "P.gelscribe") throws -> GelProject {
        try GelProject.decoder().decode(GelProject.self, from: b.projectBytes(name))
    }

    private func ok(_ r: Ran, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(r.status == 0, "\(r.err)", sourceLocation: sourceLocation)
    }

    @Test func ticksReplaceTheOnesFindLadderMade() throws {
        let b = try Bench()
        ok(try b.run("new", "gel.png", "-o", "P.gelscribe"))
        ok(try b.run("edit", "P.gelscribe", "--dividers", "95,165,235,305,375,445,515", "--preset", "thermo-pageruler-plus"))
        ok(try b.run("edit", "P.gelscribe", "--find-ladder", "1"))
        let found = try project(b)
        let sizes = try #require(found.ladder?.sizes)
        #expect(found.ticks(of: nil).count == 2)   // the bands at rows 60 and 110
        // the case found on a real project: --figure, --no-snap and --ticks on a gel that already had ticks
        ok(try b.run("edit", "P.gelscribe", "--figure", "1", "--no-snap", "--ticks", "30,80,130"))
        let p = try project(b)
        #expect(p.ticks(of: nil).map(\.y) == [30, 80, 130])
        // sizes from the ladder's list, top down, as guesses
        #expect(p.ticks(of: nil).map(\.size) == Array(sizes.prefix(3)).map { Optional($0) })
        #expect(p.ticks(of: nil).allSatisfy { $0.auto })
        // again: still only the new ones
        ok(try b.run("edit", "P.gelscribe", "--no-snap", "--ticks", "50"))
        let again = try project(b)
        #expect(again.ticks(of: nil).map(\.y) == [50] && again.ticks(of: nil).map(\.size) == [sizes[0]])
    }

    @Test func onlyTheGelActedOnAndItsLinkedChannelChange() throws {
        let b = try Bench()
        try b.twoGels()
        ok(try b.run("edit", "P.gelscribe", "--no-snap", "--ticks", "40,90"))
        ok(try b.run("edit", "P.gelscribe", "--gel", "2", "--no-snap", "--ticks", "50,100,150"))
        ok(try b.run("edit", "P.gelscribe", "--gel", "2", "--no-snap", "--ticks", "70"))
        let p = try project(b)
        #expect(p.ticks(of: nil).map(\.y) == [40, 90] && p.ticks(of: 1).map(\.y) == [70])

        // two channels of one scan: the other channel follows, whichever is acted on
        try FileManager.default.copyItem(at: b.file("gel.png"), to: b.file("S_700.png"))
        try FileManager.default.copyItem(at: b.file("gel.png"), to: b.file("S_800.png"))
        ok(try b.run("new", "S_700.png", "-o", "L.gelscribe"))
        ok(try b.run("edit", "L.gelscribe", "--add-gel", "S_800.png"))
        #expect(try project(b, "L.gelscribe").strips[0].sameScanAs == "S_700.png")
        ok(try b.run("edit", "L.gelscribe", "--no-snap", "--ticks", "60,110"))
        ok(try b.run("edit", "L.gelscribe", "--no-snap", "--ticks", "30,80"))
        var l = try project(b, "L.gelscribe")
        #expect(l.ticks(of: nil).map(\.y) == [30, 80] && l.ticks(of: 1).map(\.y) == [30, 80])
        ok(try b.run("edit", "L.gelscribe", "--gel", "2", "--no-snap", "--ticks", "45"))
        l = try project(b, "L.gelscribe")
        #expect(l.ticks(of: nil).map(\.y) == [45] && l.ticks(of: 1).map(\.y) == [45])
    }
}
