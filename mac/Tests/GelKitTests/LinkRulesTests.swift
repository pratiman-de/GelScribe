import CoreGraphics
import Foundation
import Testing
@testable import GelKit

// The rules linked gels keep (one ladder, one set of lanes, one rotation and size, the gel with the lanes as the reference), what a
// gel alone is labelled with, what the export note says of channels and overlays, and long random runs of edits that must keep the
// rules. Every image here is made in code: 120 x 80 16-bit gray scans.

private func scan(_ value: (Int, Int) -> Int) -> Data {
    var px = [UInt8](repeating: 0, count: 120 * 80 * 2)
    for y in 0..<80 { for x in 0..<120 {
        let v = value(x, y)
        px[(y * 120 + x) * 2] = UInt8(v >> 8); px[(y * 120 + x) * 2 + 1] = UInt8(v & 255)   // big-endian
    } }
    return pngData(CGImage(width: 120, height: 80, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: 240,
                           space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                           provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!)
}

private let scan1 = scan { x, y in 6 + (x * 191 + y * 97) % 23400 }
private let scan2 = scan { x, y in 4 + (x * 13 + y * 7) % 3650 }
private let scan3 = scan { x, y in 100 + (x * 31 + y * 17) % 5000 }

private let list: [Double] = [250, 130, 100, 70, 55, 35, 25]
private func sizes(_ g: Int?) -> (width: Int, height: Int)? { (120, 80) }

/// A package whose gels adjust their pixels: `names[0]` has the lanes, the others are strips 1, 2, …
private func package(_ names: String...) throws -> GelPackage {
    let data = [scan1, scan2, scan3]
    var pkg = try GelPackage.create(imageData: data[0], imageName: names[0])
    for (i, n) in names.enumerated().dropFirst() { try pkg.addStrip(imageData: data[i % 3], imageName: n) }
    pkg.project.strict = false
    pkg.project.fillMode = .white
    return pkg
}

/// One edit of `pkg` on gel `acting`, with the linked gels following, as the app and the command line make it.
private func edit(_ pkg: inout GelPackage, _ acting: Int?, _ change: (inout GelProject) -> Void) throws {
    let before = pkg.project
    var p = before
    change(&p)
    pkg.project = try p.followingLinks(from: before, acting: acting, fileSize: sizes)
}

private func addTicks(_ p: inout GelProject, _ g: Int?, _ rows: [Double]) {
    for y in rows { GelOps.addTick(&p, y: y, size: GelOps.suggestedSize(p, forY: y, strip: g, preset: nil), auto: true, lane: 1, gelCenterX: 60, strip: g) }
}

private func tickList(_ p: GelProject, _ g: Int?) -> [String] { p.ticks(of: g).map { "\($0.y) \($0.size.map { String($0) } ?? "-") \($0.ignore)" } }
private func rowsAndSizes(_ p: GelProject, _ g: Int?) -> [Double: Double?] { Dictionary(p.ticks(of: g).map { ($0.y, $0.size) }) { a, _ in a } }
private func dividerXs(_ p: GelProject, _ g: Int?) -> [Double] { p.lanes(ofGel: g).dividers.map(\.xTop) }

private func texts(_ l: FigureLayout) -> [String: Double] {   // each label's place across, in gel pixels
    Dictionary(l.texts.map { ($0.string, l.pixel($0.origin).x) }) { a, _ in a }
}

@Suite struct LinkedLadder {
    /// Linked before there are any ticks, then sizes assigned with any member chosen, in any stack order: always from the top.
    @Test func sizesStartFromTheTopWhicheverGelIsActedOn() throws {
        for order in [[0, 1, 2], [1, 0, 2], [2, 1, 0], [1, 2, 0]] {
            for acting in [nil, 1, 2] as [Int?] {
                var pkg = try package("S_700.png", "S_800.png")
                try pkg.addOverlay(red: nil, green: 1)
                GelOps.reorder(&pkg.project, order)
                pkg.project.ladder = Ladder(lane: 1, sizes: list)
                try edit(&pkg, acting) { addTicks(&$0, acting, [20, 40, 60]) }
                let want: [Double: Double?] = [20: 250, 40: 130, 60: 100]
                for g in [nil, 1, 2] as [Int?] { #expect(rowsAndSizes(pkg.project, g) == want, "\(order) \(String(describing: acting)): added") }
                try edit(&pkg, acting) { $0.assignLadder(sizes: list) }
                for g in [nil, 1, 2] as [Int?] { #expect(rowsAndSizes(pkg.project, g) == want, "\(order) \(String(describing: acting)): assigned") }
                #expect(pkg.project.ladderWarnings.isEmpty)
            }
        }
    }

    @Test func underAnotherGelTheLinkedGelsStillStartFromTheTop() throws {
        var pkg = try package("U.png", "S_700.png", "S_800.png")   // the channels are gels 2 and 3
        pkg.project.ladder = Ladder(lane: 1, sizes: list)
        try edit(&pkg, nil) { addTicks(&$0, nil, [15, 30]) }
        try edit(&pkg, 2) { addTicks(&$0, 2, [20, 40]) }
        try edit(&pkg, 2) { $0.assignLadder(sizes: list) }
        #expect(rowsAndSizes(pkg.project, 1) == [20: 250, 40: 130] && rowsAndSizes(pkg.project, 2) == [20: 250, 40: 130])
        #expect(rowsAndSizes(pkg.project, nil) == [15: 250, 30: 130])
    }

    @Test func aNewOverlayTakesTheScansTicksAndLanes() throws {
        for side in [false, true] {
            var pkg = try package("S_700.png", "S_800.png")
            if side { GelOps.setArrangement(&pkg.project, .sideBySide) }
            pkg.project.ladder = Ladder(lane: 1, sizes: list)
            try edit(&pkg, nil) { p in
                GelOps.setDividers(&p, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80)
                addTicks(&p, nil, [20, 40, 60])
            }
            let k = try pkg.addOverlay(red: nil, green: 1)
            #expect(tickList(pkg.project, k) == tickList(pkg.project, nil) && tickList(pkg.project, k).count == 3)
            if side { #expect(pkg.project.lanes(ofGel: k) == pkg.project.lanes && dividerXs(pkg.project, k) == [30, 60, 90]) }
            // the case found: one more tick on the overlay keeps the others
            try edit(&pkg, k) { addTicks(&$0, k, [70]) }
            for g in [nil, 1, k] as [Int?] { #expect(rowsAndSizes(pkg.project, g) == [20: 250, 40: 130, 60: 100, 70: 70]) }
        }
        // the lanes gel without ticks, the other scan with some: the overlay and the lanes gel take those
        var pkg = try package("A.png", "B.png")
        addTicks(&pkg.project, 1, [25, 50])
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(tickList(pkg.project, k).count == 2 && tickList(pkg.project, nil) == tickList(pkg.project, 1))
    }

    @Test func anOverlayThatCantBeLinkedStillTakesTheRedGelsTicks() throws {
        var pkg = try package("A.png", "B.png")
        addTicks(&pkg.project, nil, [25, 50])
        GelOps.setRotation(&pkg.project, degrees: 2, imageWidth: 120, imageHeight: 80)
        pkg.project.strips[0].strict = true
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(pkg.project.strips[k - 1].overlay?.linked == false)
        #expect(tickList(pkg.project, k) == tickList(pkg.project, nil) && tickList(pkg.project, 1).isEmpty)
    }

    /// A project saved before overlays took their scans' ticks: the overlay is linked and has none.
    @Test func theFirstTickOnAMemberWithoutTicksKeepsTheOthers() throws {
        var pkg = try package("S_700.png", "S_800.png")
        pkg.project.ladder = Ladder(lane: 1, sizes: list)
        let k = try pkg.addOverlay(red: nil, green: 1)
        for g in [nil, 1] as [Int?] { addTicks(&pkg.project, g, [20, 40, 60]) }
        try edit(&pkg, k) { addTicks(&$0, k, [50]) }
        for g in [nil, 1, k] as [Int?] { #expect(pkg.project.ticks(of: g).map(\.y) == [20, 40, 50, 60], "\(String(describing: g))") }
        #expect(rowsAndSizes(pkg.project, k)[50] == 100)   // a guess by its place among all of them
        // and the other way: an edit of a gel that has ticks fills the one without
        var other = try package("S_700.png", "S_800.png")
        let o = try other.addOverlay(red: nil, green: 1)
        for g in [nil, 1] as [Int?] { addTicks(&other.project, g, [20, 40]) }
        try edit(&other, nil) { p in p.ladder!.bands[p.ladder!.bands.firstIndex { $0.strip == nil && $0.y == 40 }!].y = 44 }
        for g in [nil, 1, o] as [Int?] { #expect(other.project.ticks(of: g).map(\.y) == [20, 44]) }
    }

    /// Members whose ticks differ (an older file): an edit of one tick reaches that tick on the others, whose own ticks stay.
    @Test func anEditOfOneTickChangesThatTickNotTheSet() throws {
        var pkg = try package("S_700.png", "S_800.png")
        addTicks(&pkg.project, nil, [20, 40])
        addTicks(&pkg.project, 1, [20, 40, 66])
        try edit(&pkg, nil) { p in p.ladder!.bands[p.ladder!.bands.firstIndex { $0.strip == nil && $0.y == 40 }!].y = 43 }
        #expect(pkg.project.ticks(of: 1).map(\.y) == [20, 43, 66])
        try edit(&pkg, nil) { p in p.ladder!.bands.removeAll { $0.strip == nil && $0.y == 20 } }
        #expect(pkg.project.ticks(of: 1).map(\.y) == [43, 66] && pkg.project.ticks(of: nil).map(\.y) == [43])
        try edit(&pkg, nil) { addTicks(&$0, nil, [30]) }
        #expect(pkg.project.ticks(of: 1).map(\.y) == [30, 43, 66])
    }

    @Test func aTurnAndNewTicksInOneEditBothArrive() throws {
        var pkg = try package("S_700.png", "S_800.png")
        try edit(&pkg, nil) { addTicks(&$0, nil, [20, 40]) }
        try edit(&pkg, 1) { p in
            GelOps.flip(&p, strip: 1, leftRight: false, width: 120, height: 80)
            addTicks(&p, 1, [10])
        }
        #expect(pkg.project.flip == .vertical && pkg.project.ticks(of: nil).map(\.y) == [10, 39, 59])
        #expect(tickList(pkg.project, nil) == tickList(pkg.project, 1))
    }

    @Test func relinkingAnOverlayGivesItTheReferencesTicksButKeepsItsNames() throws {
        var pkg = try package("S_700.png", "S_800.png")
        try edit(&pkg, nil) { addTicks(&$0, nil, [20, 40]) }
        let k = try pkg.addOverlay(red: nil, green: 1)
        try edit(&pkg, k) { $0.strips[k - 1].overlay?.linked = false }
        try edit(&pkg, k) { p in
            p.ladder!.bands.removeAll { $0.strip == k }
            p.annotations.append(BandAnnotation(y: 33, text: "own", strip: k))
        }
        #expect(pkg.project.ticks(of: nil).count == 2 && pkg.project.ticks(of: k).isEmpty)
        try edit(&pkg, k) { $0.strips[k - 1].overlay?.linked = true }
        #expect(tickList(pkg.project, k) == tickList(pkg.project, nil) && pkg.project.ticks(of: k).count == 2)
        #expect(pkg.project.annotations.map(\.text) == ["own"])
    }
}

@Suite struct LinkedLanesSideBySide {
    @Test func switchingToSideBySideGivesEveryMemberTheReferencesLanes() throws {
        var pkg = try package("S_700.png", "S_800.png")
        let k = try pkg.addOverlay(red: nil, green: 1)
        try edit(&pkg, nil) { GelOps.setDividers(&$0, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80) }
        pkg.project.strips[0].lanes = Lanes(centers: [11], width: 9)   // left from an earlier time side by side
        try edit(&pkg, 1) { GelOps.setArrangement(&$0, .sideBySide) }
        for g in [1, k] { #expect(pkg.project.lanes(ofGel: g) == pkg.project.lanes) }
        #expect(pkg.project.laneCount == 12)
        // the case found: a divider on gel 2 adds to the ones there are
        try edit(&pkg, 1) { GelOps.addDivider(&$0, x: 105, y: 20, imageWidth: 120, imageHeight: 80, gel: 1) }
        for g in [nil, 1, k] as [Int?] { #expect(dividerXs(pkg.project, g) == [30, 60, 90, 105]) }
    }

    @Test func aMemberWithoutLanesNeverTakesTheOthersLanesAway() throws {
        var pkg = try package("S_700.png", "S_800.png")
        pkg.project.arrangement = .sideBySide   // an older file: linked, gel 2 without lanes
        GelOps.setDividers(&pkg.project, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80)
        pkg.project.strips[0].lanes = nil
        try edit(&pkg, 1) { GelOps.addDivider(&$0, x: 105, y: 20, imageWidth: 120, imageHeight: 80, gel: 1) }
        for g in [nil, 1] as [Int?] { #expect(dividerXs(pkg.project, g) == [30, 60, 90, 105] && pkg.project.lanes(ofGel: g).centers.count == 5) }
    }

    @Test func aStripsOwnDividersTurnWithItsPicture() throws {
        // not linked: the same scan as the gel with the lanes and as a strip, rotated the same, has the same marks
        var pkg = try package("A.png", "B.png")
        GelOps.setArrangement(&pkg.project, .sideBySide)
        for g in [nil, 1] as [Int?] { GelOps.setDividers(&pkg.project, xs: [25, 50, 75], imageWidth: 120, imageHeight: 80, gel: g) }
        for g in [nil, 1] as [Int?] { addTicks(&pkg.project, g, [20, 60]) }
        GelOps.setRotation(&pkg.project, degrees: 5, imageWidth: 120, imageHeight: 80)
        #expect(pkg.project.lanes(ofGel: 1).dividers[0].xTop == 25)   // the other gel stays
        GelOps.setStripRotation(&pkg.project, strip: 1, degrees: 5, width: 120, height: 80)
        #expect(pkg.project.lanes(ofGel: 1) == pkg.project.lanes && pkg.project.lanes.dividers[0].xTop != 25)
        #expect(tickList(pkg.project, 1) == tickList(pkg.project, nil))
        GelOps.setStripRotation(&pkg.project, strip: 1, degrees: 0, width: 120, height: 80)
        #expect(abs(pkg.project.lanes(ofGel: 1).dividers[0].xTop - 25) < 1e-6)
    }

    @Test func linkedGelsKeepTheSameLanesThroughEveryTurn() throws {
        for op in [LinkOp.rotate, .halfTurn, .flipLeftRight, .flipTopBottom, .crop, .quarterTurn] {
            for acting in [nil, 1] as [Int?] {
                var pkg = try package("S_700.png", "S_800.png")
                try edit(&pkg, nil) { p in
                    GelOps.setArrangement(&p, .sideBySide)
                    GelOps.setDividers(&p, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80)
                    p.lanes.dividers[0].xBottom = 36   // one that leans
                }
                try edit(&pkg, nil) { addTicks(&$0, nil, [20, 60]) }
                try edit(&pkg, acting) { op.apply(to: acting, &$0) }
                #expect(pkg.project.lanes(ofGel: 1) == pkg.project.lanes, "\(op) on \(String(describing: acting))")
                #expect(tickList(pkg.project, 1) == tickList(pkg.project, nil), "\(op) on \(String(describing: acting))")
            }
        }
    }
}

@Suite struct LinkedStrict {
    @Test func turningItOnForARotatedMemberIsRefused() throws {
        var pkg = try package("S_700.png", "S_800.png")
        addTicks(&pkg.project, nil, [20, 60])
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(pkg.project.strictProblem(gel: 1) == nil)   // not rotated
        try edit(&pkg, nil) { GelOps.setRotation(&$0, degrees: 5, imageWidth: 120, imageHeight: 80) }
        let three = "is linked to gels that are rotated by 5 degrees. Set the rotation to 0 or unlink it first, then keep its original pixels."
        #expect(pkg.project.strictProblem(gel: 1) == "Gel 2 \(three)")
        #expect(pkg.project.strictProblem(gel: nil) == "Gel 1 \(three)")
        #expect(pkg.project.strictProblem(gel: 9) == nil)
        let before = pkg.project
        for g in [nil, 1, k] as [Int?] {
            #expect(!GelOps.setStrict(&pkg.project, true, gel: g, imageWidth: 120, imageHeight: 80, stripSizes: [(120, 80), (120, 80)]))
            #expect(pkg.project == before)
        }
        // off is never refused, and with the rotation at 0 it can be turned on
        #expect(GelOps.setStrict(&pkg.project, false, gel: 1, imageWidth: 120, imageHeight: 80, stripSizes: [(120, 80), (120, 80)]))
        try edit(&pkg, nil) { GelOps.setRotation(&$0, degrees: 0, imageWidth: 120, imageHeight: 80) }
        #expect(pkg.project.strictProblem(gel: 1) == nil)
        #expect(GelOps.setStrict(&pkg.project, true, gel: 1, imageWidth: 120, imageHeight: 80, stripSizes: [(120, 80), (120, 80)]))
        #expect(pkg.project.isStrict(gel: 1))
    }

    @Test func theWordsForAPairAndForSeveral() throws {
        var pkg = try package("U.png", "S_700.png", "S_800.png")
        try edit(&pkg, 1) { GelOps.setStripRotation(&$0, strip: 1, degrees: -1.5, width: 120, height: 80) }
        #expect(pkg.project.strictProblem(gel: 2)
                == "Gel 3 is linked to a gel that is rotated by -1.5 degrees. Set the rotation to 0 or unlink it first, then keep its original pixels.")
        #expect(pkg.project.strictProblem(gel: nil) == nil)   // not linked
        // an older project whose strips follow the gel with the lanes' setting: that switch would turn it on for both
        for i in 0..<2 { pkg.project.strips[i].strict = nil }
        #expect(pkg.project.strictProblem(gel: nil)
                == "Gels 2 and 3 are linked and rotated by -1.5 degrees. Set the rotation to 0 or unlink them first, then keep their original pixels.")
        try edit(&pkg, 1) { GelOps.setStripRotation(&$0, strip: 1, degrees: 1, width: 120, height: 80) }
        #expect(pkg.project.strictProblem(gel: 2)?.contains("rotated by 1 degree. ") == true)
        // a rotated gel that isn't linked is free to keep its pixels
        var free = try package("A.png", "B.png")
        GelOps.setRotation(&free.project, degrees: 3, imageWidth: 120, imageHeight: 80)
        #expect(free.project.strictProblem(gel: nil) == nil)
    }

    @Test func whileOneKeepsItsPixelsNoneIsStretched() throws {
        for side in [false, true] {
            var pkg = try package("U.png", "S_700.png", "S_800.png")
            if side { GelOps.setArrangement(&pkg.project, .sideBySide) }
            try edit(&pkg, 1) { p in for i in 0..<2 { p.strips[i].scale = 1.25; p.strips[i].shift = 4.4 } }
            try edit(&pkg, 1) { GelOps.setStrict(&$0, true, gel: 1, imageWidth: 120, imageHeight: 80, stripSizes: [(120, 80), (120, 80)]) }
            #expect(pkg.project.strips.map(\.scale) == [1, 1], "side by side: \(side)")
            if !side { #expect(pkg.project.strips.map(\.shift) == [4, 4]) }
            // nor by a later edit
            try edit(&pkg, 2) { $0.strips[1].scale = 1.1 }
            #expect(pkg.project.strips.map(\.scale) == [1, 1], "side by side: \(side)")
        }
    }
}

@Suite struct TheLanesGelIsTheReference {
    @Test func aNewOverlayWithAnotherGelInRedKeepsTheLanesGelsWork() throws {
        var pkg = try package("A.png", "B.png")
        GelOps.turn(&pkg.project, strip: nil, by: 1, width: 120, height: 80)
        GelOps.setDividers(&pkg.project, xs: [20, 40, 60], imageWidth: 80, imageHeight: 120)
        addTicks(&pkg.project, nil, [30, 60, 90])
        GelOps.addAnnotation(&pkg.project, text: "name", y: 50)
        pkg.project.crop = PixelRect(x0: 4, y0: 6, x1: 70, y1: 110)
        let before = pkg.project
        let k = try pkg.addOverlay(red: 1, green: nil)
        let p = pkg.project
        #expect(p.turn == 1 && p.crop == before.crop && p.lanes == before.lanes && tickList(p, nil) == tickList(before, nil))
        #expect(p.annotations == before.annotations && p.linkGroup(of: k)?.reference == nil)
        #expect(p.strips[k - 1].overlay?.red == "B.png" && p.strips[k - 1].overlay?.green == "A.png")   // the colours as chosen
        for g in [1, k] {
            let s = p.strips[g - 1]
            #expect(s.turn == 1 && [s.left, s.top, s.right, s.bottom] == [4, 6, 70, 110] && tickList(p, g) == tickList(p, nil))
        }
        // and relinking after the lanes gel was worked on
        try edit(&pkg, k) { $0.strips[k - 1].overlay?.linked = false }
        try edit(&pkg, nil) { GelOps.setRotation(&$0, degrees: 3, imageWidth: 80, imageHeight: 120) }
        let worked = pkg.project
        try edit(&pkg, k) { $0.strips[k - 1].overlay?.linked = true }
        #expect(pkg.project.rotateDeg == 3 && pkg.project.lanes == worked.lanes && tickList(pkg.project, nil) == tickList(worked, nil))
        #expect(pkg.project.strips.map(\.rotateDeg) == [3, 3] && tickList(pkg.project, k) == tickList(pkg.project, nil))
    }
}

@Suite struct RemovingAGelOfTwoOverlays {
    /// Two overlays of the same scans: the first has them, the second goes without. With the first removed the second isn't pulled
    /// into the group: it stays as it is, its link off, until it is turned on.
    @Test func theOtherOverlayStaysAsItIsUnlinked() throws {
        var pkg = try package("S_700.png", "S_800.png")
        try edit(&pkg, nil) { addTicks(&$0, nil, [20, 40]) }
        let first = try pkg.addOverlay(red: nil, green: 1)
        let second = try pkg.addOverlay(red: 1, green: nil)
        try edit(&pkg, nil) { GelOps.setRotation(&$0, degrees: 3, imageWidth: 120, imageHeight: 80) }
        let before = pkg.project.strips[second - 1]
        #expect(before.rotateDeg == 0)
        pkg.removeStrip(first)
        let left = pkg.project.strips[second - 2]
        #expect(left.overlay?.linked == false && left.rotateDeg == 0 && pkg.project.linkGroups == [LinkGroup(overlay: nil, sources: [nil], scans: [1])])
        try edit(&pkg, second - 1) { $0.strips[second - 2].overlay?.linked = true }
        #expect(pkg.project.strips[second - 2].rotateDeg == 3 && tickList(pkg.project, second - 1) == tickList(pkg.project, nil))
    }
}

@Suite struct LabelsOfOneGel {
    /// Two unlinked gels side by side, three lanes each, a row of labels across both and a group over lanes 3 and 4 (one on each).
    private func figure(mainPosition: Int) throws -> StackedFigure {
        var pkg = try package("A.png", "B.png")
        GelOps.setArrangement(&pkg.project, .sideBySide)
        for g in [nil, 1] as [Int?] { GelOps.setDividers(&pkg.project, xs: [40, 80], imageWidth: 120, imageHeight: 80, gel: g) }
        pkg.project.mainPosition = mainPosition
        pkg.project.title = nil
        pkg.project.rows = [LabelRow(type: .lanes, labels: ["a", "b", "c", "d", "e", "f"]),
                            LabelRow(type: .groups, groups: [LabelGroup(text: "both", lanes: [3, 4]), LabelGroup(text: "left", lanes: [1, 2])])]
        return try GelFigureSet(pkg).stackedFigure(1)
    }

    @Test func aGelAloneHasTheLabelsItHasInTheFigure() throws {
        for m in [0, 1] {
            let fig = try figure(mainPosition: m)
            for g in [nil, 1] as [Int?] {
                let first = fig.project.position(of: g) == 0
                let alone = try #require(fig.alone(g))
                let t = texts(alone.layout)
                #expect(Set(t.keys) == (first ? ["a", "b", "c", "left", "both"] : ["d", "e", "f", "both"]), "\(m) \(String(describing: g)): \(t.keys)")
                // each over the lane it is over in the figure: the same distance from the gel's left edge
                let whole = texts(fig.layout), piece = try #require(fig.stack.piece(strip: g))
                for lab in first ? ["a", "b", "c"] : ["d", "e", "f"] {
                    #expect(abs((t[lab]! - alone.layout.crop.x0) - (whole[lab]! - piece.left)) < 1e-6, "\(lab)")
                }
                // the group over both gels stands over the one lane of it that shows
                #expect(abs(t["both"]! - t[first ? "c" : "d"]!) < 1e-6)
            }
            #expect(texts(fig.layout)["both"] != nil)
        }
    }

    @Test func aGroupStaysOverTheLanesOfItThatShow() throws {
        var pkg = try package("A.png")
        GelOps.setDividers(&pkg.project, xs: [24, 48, 72, 96], imageWidth: 120, imageHeight: 80)   // centres 12, 36, 60, 84, 108
        pkg.project.rows = [LabelRow(type: .groups, groups: [LabelGroup(text: "g", lanes: [2, 5]), LabelGroup(text: "h", lanes: [1, 1])])]
        pkg.project.crop = PixelRect(x0: 20, y0: 0, x1: 100, y1: 80)
        let l = FigureLayoutEngine.layout(pkg.project, imageWidth: 120, imageHeight: 80)
        let at = try #require(texts(l)["g"])
        #expect(texts(l)["h"] == nil && abs(at - 60) < 1e-6)   // lanes 2 to 4 show
        #expect(l.lines.count == 1)   // its underline, over the same lanes
        let xs = try #require(l.lines.first).points.map { l.pixel($0).x }
        #expect(abs((xs[0] + xs[1]) / 2 - 60) < 1e-6)
        // a lane that doesn't exist (fewer dividers now): the group isn't drawn, as in 0.1.2
        pkg.project.rows[0].groups = [LabelGroup(text: "g", lanes: [2, 6])]
        #expect(texts(FigureLayoutEngine.layout(pkg.project, imageWidth: 120, imageHeight: 80))["g"] == nil)
    }
}

@Suite struct TheNoteOnLinkedScans {
    @Test func channelsAndOverlaysAreNotCalledSeparateScans() throws {
        func note(_ pkg: GelPackage) throws -> String { try GelFigureSet(pkg).stackedFigure(1).info().description }
        var pkg = try package("S_700.png", "S_800.png")
        var n = try note(pkg)
        #expect(n.contains(" 2 gels, top to bottom, with a black line between each:") && !n.contains("separately"))
        #expect(n.contains("Gels 1 and 2 are channels of one scan."))
        try pkg.addOverlay(red: nil, green: 1)
        n = try note(pkg)
        #expect(n.contains(" 3 gels, top to bottom,") && !n.contains("separately") && n.contains("Gels 1 and 2 are channels of one scan."))
        #expect(n.contains("Gel 3 was made by GelScribe from S_700.png (red) and S_800.png (green)"))
        // an overlay of two gels nobody said are one scan: nothing is claimed about them
        var two = try package("A.png", "B.png")
        #expect(try note(two).contains(" 2 separately scanned gels, top to bottom,"))
        try two.addOverlay(red: nil, green: 1)
        n = try note(two)
        #expect(n.contains(" 3 gels, top to bottom,") && !n.contains("separately") && !n.contains("one scan"))
        #expect(!n.contains("\u{2014}"))
    }
}

@Suite struct MarksInManySmallTurns {
    /// A 1200 x 900 gel and a strip of that size with ticks, names and a unit label near the top, middle and bottom. Only the numbers count.
    private func start(side: Bool, linked: Bool, dividers: Bool = true) -> GelProject {
        var p = GelProject(image: "S.png", strict: false)
        p.strips = [GelStrip(image: "T.png", strict: false)]
        if linked { p.strips[0].sameScanAs = "S.png" }
        if side { p.arrangement = .sideBySide }
        for g in side ? [nil, 1] : [nil] as [Int?] {
            if dividers { GelOps.setDividers(&p, xs: [300, 500, 700, 900], imageWidth: 1200, imageHeight: 900, gel: g) }
            else { p.setLanes(Lanes(centers: [200, 400, 600, 800, 1000], width: 150), ofGel: g) }
        }
        p.ladder = Ladder(lane: 1, bands: [])
        for g in [nil, 1] as [Int?] {
            for y in [60.0, 450, 850] {
                p.ladder!.bands.append(LadderBand(y: y, strip: g))
                p.annotations.append(BandAnnotation(y: y, y2: y + 20, text: "n", marker: .bracket, side: y == 450 ? .left : .right, strip: g))
            }
        }
        return p
    }

    /// Gel `g` rotated to `degrees`, 2 × `degrees`, …, each step an edit that linked gels follow.
    private func turned(_ p: GelProject, _ g: Int?, steps: Int, of degrees: Double) throws -> GelProject {
        var q = p
        for i in 1...steps {
            let before = q, to = degrees * Double(i)
            if let k = g { GelOps.setStripRotation(&q, strip: k, degrees: to, width: 1200, height: 900) }
            else { GelOps.setRotation(&q, degrees: to, imageWidth: 1200, imageHeight: 900) }
            q = try q.followingLinks(from: before, acting: g, fileSize: { _ in (1200, 900) })
        }
        return q
    }

    private func rows(_ p: GelProject, _ g: Int?) -> [Double] {
        p.ticks(of: g).map(\.y) + p.annotations.filter { $0.strip == g }.flatMap { [$0.y, $0.y2!] }
    }

    @Test func thirtyStepsOfATenthEndWhereOneOfThreeDegreesDoes() throws {
        for side in [false, true] {
            for linked in [false, true] {
                for g in [nil, 1] as [Int?] {
                    let p = start(side: side, linked: linked)
                    let small = try turned(p, g, steps: 30, of: 0.1)
                    let many = rows(small, g), one = try rows(turned(p, g, steps: 1, of: 3), g)
                    #expect(many.count == 9 && many != rows(p, g))
                    let off = zip(many, one).map { abs($0 - $1) }.max()!
                    #expect(off < 0.01, "side \(side) linked \(linked) gel \(String(describing: g)): \(off)")
                    // and back to 0, where they were
                    let back = try turned(small, g, steps: 1, of: 0)
                    #expect(zip(rows(back, g), rows(p, g)).allSatisfy { abs($0 - $1) < 0.01 })
                    if linked { #expect(rows(small, nil) == rows(small, 1) && rows(back, nil) == rows(back, 1)) }
                }
            }
        }
    }

    @Test func soDoLanesWithOnlyCentres() throws {
        for side in [false, true] {
            for g in [nil, 1] as [Int?] {
                let p = start(side: side, linked: false, dividers: false)
                let off = try zip(rows(turned(p, g, steps: 30, of: 0.1), g), rows(turned(p, g, steps: 1, of: 3), g)).map { abs($0 - $1) }.max()!
                #expect(off < 0.01, "\(off)")
            }
        }
    }

    @Test func aTickTurnsWithTheBandItIsOn() throws {
        // lane 1's centre is 200, the gel's centre 599.5, 449.5: the point (200, 60) after 3 degrees
        let t = 3 * Double.pi / 180
        let want = -sin(t) * (200 - 599.5) + cos(t) * (60 - 449.5) + 449.5
        for g in [nil, 1] as [Int?] { let y = try rows(turned(start(side: true, linked: false), g, steps: 30, of: 0.1), g)[0]; #expect(abs(y - want) < 0.01) }
    }
}

@Suite struct OwnLadderSwitch {
    @Test func onlyTheGelsItConcernsGetNewSizes() {
        var p = GelProject(image: "a.png")
        p.strips = ["b.png", "c.png", "d.png"].map { GelStrip(image: $0) }
        // gel 1's faint 70 was skipped by Find Bands; gel 2 carries on after 55; gel 3 has its own ladder with a skip of its own
        p.strips[1].ownLadder = true
        p.ladder = Ladder(lane: 1, sizes: list, bands: [
            LadderBand(y: 10, size: 250), LadderBand(y: 20, size: 130), LadderBand(y: 30, size: 100), LadderBand(y: 50, size: 55),
            LadderBand(y: 10, size: 35, strip: 1), LadderBand(y: 20, size: 25, strip: 1),
            LadderBand(y: 10, size: 250, strip: 2), LadderBand(y: 20, size: 100, strip: 2), LadderBand(y: 30, size: 70, strip: 3)])
        func sizes(_ g: Int?) -> [Double?] { p.ticks(of: g).map(\.size) }
        GelOps.setOwnLadder(&p, strip: 1, true)
        #expect(sizes(1) == [250, 130])
        #expect(sizes(nil) == [250, 130, 100, 55] && sizes(2) == [250, 100] && sizes(3) == [70])
        GelOps.setOwnLadder(&p, strip: 1, false)   // carries on after gel 1's last size again, not after a count of four
        #expect(sizes(1) == [35, 25])
        #expect(sizes(nil) == [250, 130, 100, 55] && sizes(2) == [250, 100] && sizes(3) == [70])
        // the gels that carry the changed one on go with it
        GelOps.setOwnLadder(&p, strip: 3, true)
        #expect(sizes(3) == [250] && sizes(2) == [250, 100])
        GelOps.setOwnLadder(&p, strip: 2, false)
        #expect(sizes(2) == [nil, nil] && sizes(3) == [250] && sizes(1) == [35, 25] && sizes(nil) == [250, 130, 100, 55])
    }
}

/// A small generator, so every run makes the same sequences.
private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {   // splitmix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct RandomLinkedEdits {
    /// Every rule at once, after each edit.
    private func broken(_ p: GelProject) -> [String] {
        var out: [String] = []
        func turn(_ g: Int?) -> String { g.map { "\(p.strips[$0 - 1].turn) \(p.strips[$0 - 1].flip)" } ?? "\(p.turn) \(p.flip)" }
        func angle(_ g: Int?) -> Double { p.isStrict(gel: g) ? 0 : g.map { p.strips[$0 - 1].rotateDeg } ?? p.rotateDeg }
        let main = p.workingSize(width: 120, height: 80)
        let all: [(width: Int, height: Int)?] = p.strips.indices.map { p.stripProject($0 + 1).workingSize(width: 120, height: 80) }
        let stack = StackGeometry(project: p, mainWidth: main.width, mainHeight: main.height, stripSizes: all)
        for group in p.linkGroups {
            let m = group.members
            func same<T: Hashable>(_ what: String, _ f: (Int?) -> T) { if Set(m.map(f)).count > 1 { out.append("\(what): \(m.map(f))") } }
            same("turn") { turn($0) }
            same("rotation") { angle($0) }
            same("rows and columns") { g -> [Double] in stack.piece(strip: g).map { [$0.sourceLeft, $0.sourceRight, $0.sourceTop, $0.sourceBottom].map { ($0 * 1e6).rounded() / 1e6 } } ?? [] }
            same("ticks") { tickList(p, $0) }
            if p.isSideBySide {
                same("lanes") { g in p.lanes(ofGel: g).dividers.map { [$0.xTop, $0.xBottom, $0.dotY] } + [p.lanes(ofGel: g).centers] }
            } else {
                same("place") { g -> [Double] in stack.piece(strip: g).map { [$0.left, $0.right, $0.scale] } ?? [] }
            }
            if m.contains(where: { p.isStrict(gel: $0) }), m.contains(where: { $0 != nil && p.strips[$0! - 1].scale != 1 }) { out.append("stretched with one kept") }
            if let r = m.first(where: { !p.ticks(of: $0).isEmpty }) {
                // sizes given in turn are the list's, from the top
                let auto = p.ticks(of: r).filter { !$0.ignore && p.isInFigure(strip: r, y: $0.y) }
                if auto.allSatisfy(\.auto), let s = p.ladder?.sizes, !p.ladderWarnings.isEmpty, auto.compactMap(\.size) == s { out.append("warnings \(p.ladderWarnings)") }
            }
        }
        return out
    }

    @Test func theRulesHoldThroughLongRandomRuns() throws {
        let runs = ProcessInfo.processInfo.environment["GELSCRIBE_RANDOM_RUNS"].flatMap(Int.init) ?? 60
        let first = ProcessInfo.processInfo.environment["GELSCRIBE_RANDOM_FIRST"].flatMap(Int.init) ?? 1
        // made once: the same three setups each run starts from
        let starts = [try package("S_700.png", "S_800.png", "U.png"), try package("U.png", "S_700.png", "S_800.png"), try package("A.png", "B.png", "S_800.png")]
        var failures = 0
        for seed in first..<(first + runs) where failures < 3 {
            var r = Random(state: UInt64(seed)), log: [String] = []
            var pkg = starts[seed % 3]
            pkg.project.ladder = Ladder(lane: 1, sizes: list)
            GelOps.setDividers(&pkg.project, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80)
            for _ in 0..<25 {
                let before = pkg.project
                let gels = before.stackOrder, g = gels.randomElement(using: &r)!, other = gels.randomElement(using: &r)!
                let turned = (g.map { before.strips[$0 - 1].turn } ?? before.turn) % 2 == 1
                let (w, h) = turned ? (80, 120) : (120, 80)
                let overlays = before.strips.indices.filter { before.strips[$0].overlay != nil }.map { $0 + 1 }
                let op = Int.random(in: 0..<20, using: &r), y = Double(Int.random(in: 3..<(h - 3), using: &r)), x = Double(Int.random(in: 3..<(w - 3), using: &r))
                let laneGel = before.isSideBySide ? g : nil
                let stripSizes: [(width: Int, height: Int)?] = before.strips.indices.map { before.stripProject($0 + 1).workingSize(width: 120, height: 80) }
                log.append("op \(op) gel \(String(describing: g)) other \(String(describing: other)) x \(x) y \(y)")
                do {
                    switch op {
                    case 0: try edit(&pkg, g) { LinkOp.allCases[Int(x) % 5].apply(to: g, &$0) }   // turns and flips
                    case 1, 2:
                        if before.linkedRotationProblem(gel: g) == nil {
                            let d = [0, 2, -3.5, 5][Int(x) % 4]
                            try edit(&pkg, g) { p in
                                if let k = g { GelOps.setStripRotation(&p, strip: k, degrees: d, width: w, height: h) }
                                else { GelOps.setRotation(&p, degrees: d, imageWidth: w, imageHeight: h) }
                            }
                        }
                    case 3, 4: try edit(&pkg, g) { p in
                        let l = min(x, Double(w) - 20), t = min(y, Double(h) - 20)
                        if let k = g { GelOps.setStripCrop(&p, strip: k, left: l, top: t, right: l + 18, bottom: t + 19, width: w, height: h) }
                        else { p.crop = PixelRect(x0: l, y0: t, x1: l + 18, y1: t + 19); p.syncLaneCenters(imageWidth: w, imageHeight: h) }
                    }
                    case 5: if let k = g { try edit(&pkg, g) { $0.strips[k - 1].shift = x - 40.5 } } else if !before.isSideBySide { try edit(&pkg, g) { $0.mainShift = x - 40 } }
                    case 6: if let k = g, !before.isStrict(gel: k) { try edit(&pkg, g) { $0.strips[k - 1].scale = 1 + y / 200 } }
                    case 7: try edit(&pkg, g) { GelOps.setArrangement(&$0, before.isSideBySide ? .topToBottom : .sideBySide) }
                    case 8, 9: try edit(&pkg, g) { addTicks(&$0, g, [y]) }
                    case 10:
                        if let b = before.ticks(of: g).randomElement(using: &r) {
                            try edit(&pkg, g) { p in p.ladder!.bands[p.ladder!.bands.firstIndex { $0.id == b.id }!].y = y }
                        }
                    case 11:
                        if let b = before.ticks(of: g).randomElement(using: &r) {
                            try edit(&pkg, g) { p in p.ladder!.bands.removeAll { $0.id == b.id } }
                            for m in before.linkGroup(of: g)?.members ?? [g] {
                                #expect(pkg.project.ticks(of: m).count == before.ticks(of: m).count - 1, "seed \(seed): \(log)")
                            }
                        }
                    case 12: try edit(&pkg, g) { $0.assignLadder(sizes: list) }
                    case 13: try edit(&pkg, g) { GelOps.addDivider(&$0, x: x, y: y, imageWidth: w, imageHeight: h, gel: laneGel) }
                    case 14: if let o = overlays.randomElement(using: &r) { try edit(&pkg, o) { $0.strips[o - 1].overlay?.linked.toggle() } }
                    case 15: if g != other { try pkg.setSameScan(gel: g, as: .some(other)) }
                    case 16: try pkg.setSameScan(gel: g, as: .none)
                    case 17:
                        if let k = g, before.strips.count > 1 { pkg.removeStrip(k) }
                        else if before.strips.count < 5, g != other { try pkg.addOverlay(red: g, green: other) }
                    case 18:
                        let on = !before.isStrict(gel: g), problem = on ? before.strictProblem(gel: g) : nil
                        var changed = true
                        try edit(&pkg, g) { changed = GelOps.setStrict(&$0, on, gel: g, imageWidth: before.workingSize(width: 120, height: 80).width,
                                                                       imageHeight: before.workingSize(width: 120, height: 80).height, stripSizes: stripSizes) }
                        #expect(changed == (problem == nil))
                    default: try edit(&pkg, g) { p in var o = Array(p.stackOrder.indices); o.shuffle(using: &r); GelOps.reorder(&p, o) }
                    }
                } catch {
                    #expect(pkg.project == before, "seed \(seed): a refused change left something behind")
                }
                // linking never costs the gel with the lanes its work
                if op == 14 || op == 15 || (op == 17 && pkg.project.strips.count > before.strips.count) {
                    if !before.ticks(of: nil).isEmpty { #expect(tickList(pkg.project, nil) == tickList(before, nil), "seed \(seed): \(log)") }
                    if !before.lanes.dividers.isEmpty { #expect(pkg.project.lanes.dividers == before.lanes.dividers, "seed \(seed): \(log)") }
                    #expect(pkg.project.turn == before.turn && pkg.project.flip == before.flip && pkg.project.crop == before.crop)
                }
                let wrong = broken(pkg.project)
                if !wrong.isEmpty {
                    failures += 1
                    Issue.record("seed \(seed), after \(log.count): \(wrong.joined(separator: "; "))\n\(log.joined(separator: "\n"))")
                    break
                }
            }
        }
    }
}
