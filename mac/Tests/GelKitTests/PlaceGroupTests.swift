import Foundation
import Testing
@testable import GelKit

@Suite struct PlaceGroupTests {
    func gel(_ quick: String = "") -> GelProject {
        var p = GelProject(image: "gel.png")
        p.lanes.dividers = (1...8).map { LaneDivider(x: Double($0) * 20, dotY: 10) }
        p.lanes.outerLanes = true
        if !quick.isEmpty { _ = GelOps.applyQuickLabels(&p, text: quick) }
        return p
    }
    func spans(_ p: GelProject) -> [[String]] { p.rows.map { r in r.type == .lanes ? ["lanes"] : r.groups.map { "\($0.text) \($0.first)-\($0.last)" } } }

    @Test func groupsOfOneKindShareARow() {
        var p = gel()
        GelOps.placeGroup(&p, text: "0", lanes: 2...3)
        GelOps.placeGroup(&p, text: "50", lanes: 4...5)
        #expect(spans(p) == [["0 2-3", "50 4-5"]])
    }
    @Test func aWiderGroupGoesOverAndANarrowerOneUnder() {
        var p = gel("|L|P|L|P|L|P|L|P")
        GelOps.placeGroup(&p, text: "0", lanes: 2...3)
        GelOps.placeGroup(&p, text: "WT", lanes: 2...5)
        #expect(spans(p) == [["lanes"], ["0 2-3"], ["WT 2-5"]])
        // each finds the row of its own kind, whichever comes first
        GelOps.placeGroup(&p, text: "KO", lanes: 6...9)
        GelOps.placeGroup(&p, text: "50", lanes: 4...5)
        GelOps.placeGroup(&p, text: "0", lanes: 6...7)
        #expect(spans(p) == [["lanes"], ["0 2-3", "50 4-5", "0 6-7"], ["WT 2-5", "KO 6-9"]])

        var q = gel("|L|P|L|P|L|P|L|P")   // the wide ones first
        GelOps.placeGroup(&q, text: "WT", lanes: 2...5)
        q.style.textSizes = ["group.1.0": 9, "lane.0.3": 6, "rowname.1": 8, "title": 10]
        let at = GelOps.placeGroup(&q, text: "0", lanes: 2...3)
        #expect(at.row == 1 && at.group == 0)
        #expect(spans(q) == [["lanes"], ["0 2-3"], ["WT 2-5"]])
        #expect(q.style.textSizes == ["group.2.0": 9, "lane.0.3": 6, "rowname.2": 8, "title": 10])
    }
    @Test func theSameLanesAgainAndLanesHalfTakenGetARowAbove() {
        var p = gel()
        GelOps.placeGroup(&p, text: "a", lanes: 2...4)
        GelOps.placeGroup(&p, text: "b", lanes: 2...4)
        GelOps.placeGroup(&p, text: "c", lanes: 4...6)
        #expect(spans(p) == [["a 2-4"], ["b 2-4"], ["c 4-6"]])
    }
    @Test func anEmptyGroupRowIsUsedFirst() {
        var p = gel("|L|P|L|P|L|P|L|P")
        GelOps.placeGroup(&p, text: "0", lanes: 2...3)
        p.rows.append(LabelRow(type: .groups, name: "Strain"))
        GelOps.placeGroup(&p, text: "WT", lanes: 4...5)
        #expect(spans(p) == [["lanes"], ["0 2-3"], ["WT 4-5"]])
    }
    /// What is made by dragging can be written as Quick labels, and read back the same.
    @Test func quickLabelsSaysTheSame() {
        var p = gel("|L|P|L|P|L|P|L|P")
        for (t, l) in [("WT", 2...5), ("KO", 6...9), ("50", 4...5), ("0", 2...3), ("0", 6...7), ("50", 8...9)] { GelOps.placeGroup(&p, text: t, lanes: l) }
        let line = QuickLabels.shorthand(p)
        #expect(line == "|WT{0{L|P}|50{L|P}}|KO{0{L|P}|50{L|P}}")
        var bare = gel()   // no lane labels: the groups alone
        GelOps.placeGroup(&bare, text: "0", lanes: 2...3)
        var back = gel()
        _ = GelOps.applyQuickLabels(&back, text: QuickLabels.shorthand(bare))
        #expect(back.rows.filter { $0.type == .groups }.map { $0.groups.map(\.text) } == [["0"]])
        #expect(back.rows.first { $0.type == .groups }?.groups.first?.first == 2)
    }
}
