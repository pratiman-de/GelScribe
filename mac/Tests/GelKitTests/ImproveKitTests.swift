import CoreGraphics
import Foundation
import Testing
@testable import GelKit

// The checks on a finished layout: labels drawn over each other, and the gel width that gives a page width.

@Suite struct LayoutCheckTests {
    /// Ten lanes 40 pixels apart with these labels.
    private func project(_ labels: [String], angle: Double = 0) -> GelProject {
        var p = GelProject(image: "gel.png")
        p.lanes.centers = (0..<10).map { 20 + 40 * Double($0) }
        p.lanes.width = 40
        p.rows = [LabelRow(type: .lanes, labels: labels, rotation: angle)]
        return p
    }
    private func overlap(_ p: GelProject) -> LaneLabelOverlap? {
        p.laneLabelOverlap(in: FigureLayoutEngine.layout(p, imageWidth: 400, imageHeight: 200), imageWidth: 400, imageHeight: 200)
    }

    @Test func overlapFollowsTheAngle() {
        let long = (1...10).map { "Sample \($0) mut" }
        #expect(overlap(project(long)) == .turn)
        #expect(overlap(project(long, angle: 45)) == nil && overlap(project(long, angle: 90)) == nil)
        #expect(overlap(project(["A", "B", "C"])) == nil && overlap(project([])) == nil)
    }

    @Test func aMinusUnderALongNeighborCounts() {   // it is thinner than half a point
        #expect(overlap(project(["a very long label", "−", "+"])) != nil)
        #expect(overlap(project(["−", "+", "−", "+"])) == nil)
    }

    @Test func fontMeasuresAreTheSameEitherWay() {
        let f = FontSpec(family: "Arial", size: 7)
        #expect(Typesetter.lineHeight(f) == Typesetter.lineHeight(f, Typesetter.metrics(f)))
    }
}
