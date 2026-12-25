import Foundation
import Testing
@testable import GelKit

// The sample a measured band is in, read off its lane's labels.

@Suite struct SampleNames {
    private func project(_ labels: String, lanes: Int) -> GelProject {
        var p = GelProject(image: "a.png")
        GelOps.setDividers(&p, xs: (1..<lanes).map { Double($0) * 100 }, imageWidth: lanes * 100, imageHeight: 200)
        _ = GelOps.applyQuickLabels(&p, text: labels)
        return p
    }

    @Test func aLanesLabelsAreReadFromTheTopDown() {
        let p = project("Strain, µM: ladder|WT{0{L|P}|10{L|}}|KO{0{L|P}}", lanes: 7)
        #expect((1...7).map { GelOps.sampleName(p, lane: $0) }
            == ["ladder", "WT Strain, 0 µM, L", "WT Strain, 0 µM, P", "WT Strain, 10 µM, L", "WT Strain, 10 µM", "KO Strain, 0 µM, L", "KO Strain, 0 µM, P"])
        #expect(GelOps.sampleName(p, lane: 0) == "" && GelOps.sampleName(p, lane: 8) == "")
        #expect(GelOps.sampleName(GelProject(image: "a.png"), lane: 1) == "")
    }

    @Test func blankLabelsAreSkippedAndLineBreaksTakenOut() {
        var p = project("a|b|c", lanes: 3)
        p.rows[0].labels = ["one\ntwo", "  ", "10⁵ cells"]
        p.rows[0].name = "\n"
        p.rows.append(LabelRow(type: .groups, name: "min\n(37 °C)", groups: [LabelGroup(text: "", lanes: [1]), LabelGroup(text: "5", lanes: [2, 3])]))
        #expect((1...3).map { GelOps.sampleName(p, lane: $0) } == ["one two", "5 min (37 °C)", "5 min (37 °C), 10⁵ cells"])
        p.rows[1].groups[1].lanes = [2, 4]   // over a lane there isn't: the figure doesn't draw it
        #expect(GelOps.sampleName(p, lane: 3) == "10⁵ cells")
    }

    @Test func theTableNamesTheSampleOfEachBox() {
        let p = project("µM: ladder|0{L|P}", lanes: 3)
        func row(_ lane: Int?) -> BoxMeasurement {
            BoxMeasurement(id: UUID(), name: "a", strip: nil, lane: lane, rect: PixelRect(x0: 0, y0: 0, x1: 1, y1: 1), area: 1, mean: 1, background: 1, signal: 0, saturated: 0)
        }
        let lines = GelOps.csv([row(2), row(nil)], project: p).split(separator: "\n")
        #expect(lines[0].hasPrefix("name,gel,lane,sample,x0,"))
        #expect(lines[1].hasPrefix("a,,2,\"0 µM, L\",0,0,1,1,") && lines[2].hasPrefix("a,,,,0,0,1,1,"))
    }

    @Test func sideBySideARightGelsBoxHasItsOwnLabels() {
        var p = GelProject(image: "a.png")
        p.strips = [GelStrip(image: "b.png")]
        GelOps.setArrangement(&p, .sideBySide)
        GelOps.setDividers(&p, xs: [100], imageWidth: 200, imageHeight: 100)
        p.setLanes(p.lanes, ofGel: 1)
        _ = GelOps.applyQuickLabels(&p, text: "a|b|c|d")
        let lane = GelOps.lane(p, ofBox: BandBox(rect: PixelRect(x0: 20, y0: 20, x1: 60, y1: 40), strip: 1), width: 200, height: 100)
        #expect(lane == 3 && GelOps.sampleName(p, lane: 3) == "c")
    }
}
