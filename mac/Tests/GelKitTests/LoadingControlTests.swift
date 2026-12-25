import Foundation
import Testing
@testable import GelKit

// The loading control: each band over the control in its own lane, and no number where that can't be stood by.

@Suite struct LoadingControlTests {
    /// Boxes in lanes 1…n: a target at row 50, the control at row 200 + `slope` a lane.
    private func figure(_ n: Int, slope: Double = 0, names: Bool = false) -> (p: GelProject, rows: [BoxMeasurement]) {
        var p = GelProject(), rows: [BoxMeasurement] = []
        for (row, y) in [50.0, 200].enumerated() {
            for lane in 1...n {
                let at = y + (row == 1 ? slope * Double(lane) : 0)
                let r = PixelRect(x0: Double(lane * 50), y0: at, x1: Double(lane * 50 + 30), y1: at + 20)
                let b = BandBox(rect: r, name: names ? ["target", "control"][row] : nil)
                p.measure.boxes.append(b)
                rows.append(BoxMeasurement(id: b.id, name: b.name, strip: nil, lane: lane, rect: r, area: 600, mean: 0, background: 0,
                                           signal: row == 0 ? Double(lane) * 100 : 1000 / Double(lane), saturated: 0))
            }
        }
        return (p, rows)
    }
    private func mark(_ p: inout GelProject, _ ids: Set<UUID>) { for i in p.measure.boxes.indices { p.measure.boxes[i].isLoading = ids.contains(p.measure.boxes[i].id) } }

    @Test func everyBandIsDividedByTheControlInItsLane() throws {
        var (p, rows) = figure(4)
        #expect(GelOps.normalized(p, rows).isEmpty && GelOps.loadingNotes(p, rows).isEmpty)
        mark(&p, GelOps.loadingRow(p, of: rows[5].id, in: rows))
        let n = GelOps.normalized(p, rows)
        #expect(n.count == 4)
        for lane in 1...4 { #expect(abs(try #require(n[rows[lane - 1].id]).value - Double(lane * lane) / 10) < 1e-12) }
        #expect(GelOps.loadingNotes(p, rows).isEmpty)
    }

    @Test func aRowIsFollowedWhereItSlopesAndANameCollectsItsOwn() {
        let (p, rows) = figure(8, slope: 10)   // 70 rows lower at the far end, more than a band's height
        for i in 8..<16 { #expect(GelOps.loadingRow(p, of: rows[i].id, in: rows) == Set(rows[8...].map(\.id))) }
        let (q, named) = figure(3, slope: 90, names: true)
        #expect(GelOps.loadingRow(q, of: named[4].id, in: named) == Set(named[3...].map(\.id)))
    }

    @Test func noNumberWhereTheControlCannotBeStoodBy() {
        var (p, rows) = figure(5)
        mark(&p, Set(rows[5...].map(\.id)))
        rows[5].signal = -3                                  // lane 1: nothing above the background
        rows[6].saturated = 12                               // lane 2: too low, so said, but a number
        p.measure.boxes[7].isLoading = false                 // lane 3: not marked, so none
        rows[8].lane = 5                                     // lane 4 has none, lane 5 has two
        let n = GelOps.normalized(p, rows)
        #expect(Set(n.keys) == [rows[1].id])
        let notes = GelOps.loadingNotes(p, rows)
        #expect(notes == ["No loading control in lanes 3, 4, so nothing there is normalized.",
                          "More than one loading control in lane 5, so nothing there is normalized.",
                          "The loading control in lane 1 has no signal above the background, so nothing there is normalized.",
                          "The loading control is saturated in lane 2: the normalized values there are too high."])
    }

    @Test func aControlOnAnotherGelIsSaid() {
        var (p, rows) = figure(2)
        p.strips = [GelStrip(image: "other.tif")]
        for i in 2..<4 { p.measure.boxes[i].strip = 1; rows[i].strip = 1 }
        mark(&p, Set(rows[2...].map(\.id)))
        #expect(GelOps.normalized(p, rows).count == 2)
        #expect(GelOps.loadingNotes(p, rows).count == 1 && GelOps.loadingNotes(p, rows)[0].contains("another gel"))
    }

    @Test func theFileAndTheTableChangeOnlyWithAControl() throws {
        var (p, rows) = figure(2, names: true)
        let plain = try GelProject.encoder().encode(p)
        #expect(!String(decoding: plain, as: UTF8.self).contains("loading"))
        #expect(!GelOps.csv(rows, project: p).contains("loading"))
        mark(&p, Set(rows[2...].map(\.id)))
        let back = try GelProject.decoder().decode(GelProject.self, from: GelProject.encoder().encode(p))
        #expect(back.measure.boxes.map(\.isLoading) == [false, false, true, true])
        let lines = GelOps.csv(rows, project: p).split(separator: "\n").map { $0.split(separator: ",", omittingEmptySubsequences: false).suffix(3).joined(separator: ",") }
        #expect(lines == ["loading_control,loading_signal,normalized", ",1000,0.1", ",500,0.4", "yes,,", "yes,,"])
    }
}
