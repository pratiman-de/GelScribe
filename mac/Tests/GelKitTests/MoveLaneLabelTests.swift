import Testing
@testable import GelKit

@Suite struct MoveLaneLabelTests {
    func project() -> GelProject {
        var p = GelProject()
        p.lanes.centers = [10, 20, 30, 40, 50]
        p.rows = [LabelRow(type: .lanes, labels: ["Ladder", "A", "B", "C"]),   // one short: lane 5 has no label yet
                  LabelRow(type: .groups, groups: [LabelGroup(text: "WT", lanes: [2, 3])])]
        p.style.textSizes = ["lane.0.2": 9, "lane.0.4": 6, "group.1.0": 11]
        return p
    }

    @Test func movesDownAndUpLikeAList() {
        var p = project()
        #expect(GelOps.moveLaneLabel(&p, from: 2, to: 4))
        #expect(p.rows[0].labels == ["Ladder", "B", "C", "A", ""])
        #expect(p.style.textSizes == ["lane.0.4": 9, "lane.0.3": 6, "group.1.0": 11])   // sizes go with their labels
        #expect(GelOps.moveLaneLabel(&p, from: 4, to: 2))
        #expect(p.rows[0].labels == ["Ladder", "A", "B", "C", ""])
        #expect(p.style.textSizes == project().style.textSizes)
    }

    @Test func lanesAndGroupsStay() {
        var p = project()
        GelOps.moveLaneLabel(&p, from: 5, to: 1)
        #expect(p.rows[0].labels == ["", "Ladder", "A", "B", "C"])
        #expect(p.lanes.centers == [10, 20, 30, 40, 50])
        #expect(p.rows[1] == project().rows[1])
    }

    @Test func refusesNonsense() {
        var p = project()
        for (f, t) in [(2, 2), (0, 2), (2, 6), (6, 1)] { #expect(!GelOps.moveLaneLabel(&p, from: f, to: t)) }
        #expect(p == project())
        var none = GelProject()
        #expect(!GelOps.moveLaneLabel(&none, from: 1, to: 2))
    }
}
