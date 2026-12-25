import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// Linked overlays: an overlay and the two scans it was made from share their turn, flip, rotation and crop (stacked, their shift and
// stretch too). Every image here is made in code: 120 x 80 16-bit gray scans with a texture, so a misplaced pixel shows.

/// A 16-bit gray PNG of `value(x, y)`.
private func scan(_ width: Int = 120, _ height: Int = 80, _ value: (Int, Int) -> Int) -> Data {
    var px = [UInt8](repeating: 0, count: width * height * 2)
    for y in 0..<height { for x in 0..<width {
        let v = value(x, y)
        px[(y * width + x) * 2] = UInt8(v >> 8); px[(y * width + x) * 2 + 1] = UInt8(v & 255)   // big-endian
    } }
    let img = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: width * 2,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Big.rawValue),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    return pngData(img)
}

private let red700 = scan { x, y in 6 + (x * 191 + y * 97) % 23400 }
private let green800 = scan { x, y in 4 + (x * 13 + y * 7) % 365 }
private let unrelated = scan { x, y in 100 + (x * 31 + y * 17) % 5000 }

/// Which gel the red and green scans are.
enum LinkSetup: CaseIterable {
    /// Red is the gel with the lanes (gel 1), green gel 2, another gel 3, the overlay gel 4.
    case redHasLanes
    /// Another gel has the lanes (gel 1), red is gel 2, green gel 3, the overlay gel 4.
    case redIsAStrip
    /// Green is the gel with the lanes (gel 1), red gel 2, another gel 3, the overlay gel 4.
    case greenHasLanes
}

/// A project with a linked overlay, and where its gels are (nil = the gel with the lanes, k = strip k).
struct LinkedProject {
    var pkg: GelPackage
    var red: Int?
    var green: Int?
    var overlay: Int
    /// The gel that has nothing to do with the overlay.
    var other: Int?
    var members: [Int?] { [red, green, overlay] }
    var sizes: GelFileSizes { { _ in (120, 80) } }
}

/// Every gel adjusts its pixels (so they can be rotated) unless `keep`, and has a tick, a band name and a box of its own.
func linkedProject(_ setup: LinkSetup, side: Bool = false, keep: Bool = false) throws -> LinkedProject {
    var pkg: GelPackage
    var r: Int?, g: Int?, o: Int?
    switch setup {
    case .redHasLanes:
        pkg = try GelPackage.create(imageData: red700, imageName: "S_700.png")
        g = try pkg.addStrip(imageData: green800, imageName: "S_800.png")
        o = try pkg.addStrip(imageData: unrelated, imageName: "U.png")
    case .redIsAStrip:
        pkg = try GelPackage.create(imageData: unrelated, imageName: "U.png")
        r = try pkg.addStrip(imageData: red700, imageName: "S_700.png")
        g = try pkg.addStrip(imageData: green800, imageName: "S_800.png")
    case .greenHasLanes:
        pkg = try GelPackage.create(imageData: green800, imageName: "S_800.png")
        r = try pkg.addStrip(imageData: red700, imageName: "S_700.png")
        o = try pkg.addStrip(imageData: unrelated, imageName: "U.png")
    }
    pkg.project.strict = keep
    for i in pkg.project.strips.indices { pkg.project.strips[i].strict = keep }
    pkg.project.fillMode = .white
    if side { GelOps.setArrangement(&pkg.project, .sideBySide) }
    GelOps.setDividers(&pkg.project, xs: [30, 60, 90], imageWidth: 120, imageHeight: 80)
    if side { for k in pkg.project.strips.indices { GelOps.setDividers(&pkg.project, xs: [40, 80], imageWidth: 120, imageHeight: 80, gel: k + 1) } }
    let k = try pkg.addOverlay(red: r, green: g)
    #expect(pkg.project.strips[k - 1].overlay?.linked == true)
    for (n, gel) in pkg.project.stackOrder.enumerated() {
        let y = Double(20 + 7 * n)
        GelOps.addTick(&pkg.project, y: y, size: nil, lane: 1, gelCenterX: 60, strip: gel)
        GelOps.addAnnotation(&pkg.project, text: "band \(n)", y: y + 13)
        pkg.project.annotations[pkg.project.annotations.count - 1].strip = gel
        GelOps.addBox(&pkg.project, rect: PixelRect(x0: Double(15 + 3 * n), y0: 25, x1: 50, y1: 44), strip: gel, width: 120, height: 80)
    }
    return LinkedProject(pkg: pkg, red: r, green: g, overlay: k, other: o)
}

/// One change to one gel, made as the app and the command line make it.
enum LinkOp: String, CaseIterable {
    case quarterTurn, halfTurn, threeQuarterTurn, flipLeftRight, flipTopBottom, rotate, crop, shift, stretch

    func apply(to m: Int?, _ p: inout GelProject) {
        let t = m.map { p.strips[$0 - 1].turn } ?? p.turn
        let (w, h) = t % 2 == 1 ? (80, 120) : (120, 80)
        switch self {
        case .quarterTurn: GelOps.turn(&p, strip: m, by: 1, width: w, height: h)
        case .halfTurn: GelOps.turn(&p, strip: m, by: 2, width: w, height: h)
        case .threeQuarterTurn: GelOps.turn(&p, strip: m, by: 3, width: w, height: h)
        case .flipLeftRight: GelOps.flip(&p, strip: m, leftRight: true, width: w, height: h)
        case .flipTopBottom: GelOps.flip(&p, strip: m, leftRight: false, width: w, height: h)
        case .rotate:
            if let k = m { GelOps.setStripRotation(&p, strip: k, degrees: 2.5, width: w, height: h) }
            else { GelOps.setRotation(&p, degrees: 2.5, imageWidth: w, imageHeight: h) }
        case .crop:
            if let k = m { GelOps.setStripCrop(&p, strip: k, left: 11, top: 7, right: 101, bottom: 66, width: w, height: h) }
            else { p.crop = PixelRect(x0: 11, y0: 7, x1: 101, y1: 66).normalized(width: w, height: h); p.syncLaneCenters(imageWidth: w, imageHeight: h) }
        case .shift:
            if let k = m { p.strips[k - 1].shift += 6 } else { p.mainShift += 6 }
        case .stretch:
            if let k = m { p.strips[k - 1].scale = 1.03 }
        }
    }
}

/// Gel `g`'s own marks, to compare: its ticks, names, boxes, and its lane dividers and centres.
func linkMarks(_ p: GelProject, _ g: Int?) -> [String] {
    (p.ladder?.bands ?? []).filter { $0.strip == g }.map { "tick \($0.y)" }
        + p.annotations.filter { $0.strip == g }.map { "name \($0.text) \($0.y) \(String(describing: $0.y2))" }
        + p.measure.boxes.filter { $0.strip == g }.map { "box \($0.rect)" }
        + p.lanes(ofGel: g).dividers.map { "divider \($0.xTop) \($0.xBottom) \($0.dotY)" } + p.lanes(ofGel: g).centers.map { "centre \($0)" }
}

/// What of gel `g` can change: its geometry as stored, and its marks.
func linkState(_ p: GelProject, _ g: Int?) -> String {
    let geometry = g.map { k -> String in
        let s = p.strips[k - 1]
        return "\(s.turn) \(s.flip) \(s.rotateDeg) \(String(describing: [s.top, s.bottom, s.left, s.right])) \(s.shift) \(s.scale) \(String(describing: s.lanes))"
    } ?? "\(p.turn) \(p.flip) \(p.rotateDeg) \(String(describing: p.crop)) \(p.mainShift) \(p.lanes)"
    return geometry + " " + linkMarks(p, g).joined(separator: " | ")
}

/// The gels line up: in the figure each takes the same columns and rows of its own image, the same size and place (stacked), and
/// the overlay's red and green channels are the red and green gels as the figure shows them.
func expectLinedUp(_ pkg: GelPackage, _ members: [Int?], red: Int??, green: Int??, overlay: Int,
                   sourceLocation: SourceLocation = #_sourceLocation) throws {
    let p = pkg.project
    let main = p.workingSize(width: 120, height: 80)
    let sizes: [(width: Int, height: Int)?] = p.strips.indices.map { p.stripProject($0 + 1).workingSize(width: 120, height: 80) }
    let g = StackGeometry(project: p, mainWidth: main.width, mainHeight: main.height, stripSizes: sizes)
    let pieces = try members.map { try #require(g.piece(strip: $0), sourceLocation: sourceLocation) }
    let a = pieces[0]
    for b in pieces.dropFirst() {
        #expect(a.sourceLeft == b.sourceLeft && a.sourceRight == b.sourceRight && a.sourceTop == b.sourceTop && a.sourceBottom == b.sourceBottom,
                "\(a) \(b)", sourceLocation: sourceLocation)
        #expect(a.width == b.width && a.height == b.height && a.scale == b.scale, sourceLocation: sourceLocation)
        if !p.isSideBySide { #expect(a.left == b.left && a.right == b.right && a.shift == b.shift, "\(a) \(b)", sourceLocation: sourceLocation) }
    }
    // the pixels, full frame (the crop is the pieces above). A gel that keeps its original pixels is compared as it is shown, mapped.
    func project(_ s: Int?) -> GelProject {
        var q = s.map(p.stripProject) ?? p
        q.crop = nil
        if q.strict { q.strict = false; q.rotateDeg = 0 }
        return q
    }
    let wo = WorkingImage(source: try pkg.decodeStrip(overlay), project: project(overlay))
    let rgb = RawPixels(try #require(wo.figureImage(project: project(overlay)), sourceLocation: sourceLocation))
    for (channel, gel) in [(0, red), (1, green)] {
        guard let gel else { continue }   // gone from the project
        let w = WorkingImage(source: try gel.map(pkg.decodeStrip) ?? pkg.decodeMain(), project: project(gel))
        let gray = RawPixels(try #require(w.figureImage(project: project(gel)), sourceLocation: sourceLocation))
        #expect(gray.width == rgb.width && gray.height == rgb.height, sourceLocation: sourceLocation)
        guard gray.width == rgb.width, gray.height == rgb.height else { continue }
        let v = gray.region(x: 0, y: 0, w: gray.width, h: gray.height, channels: 1)
        let c = rgb.region(x: 0, y: 0, w: rgb.width, h: rgb.height, channels: 3)
        let off = v.indices.map { abs(Int(v[$0]) - Int(c[$0 * 3 + channel])) }.max() ?? 0
        // rotation resamples a gray gel in floating point and a colour one in 16-bit integers: a level or two apart at most
        #expect(off <= (project(gel).effectiveRotation == 0 ? 0 : 2), "channel \(channel) off by \(off)", sourceLocation: sourceLocation)
    }
}

private func failure(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch { return error.localizedDescription } }

@Suite struct LinkedOverlayFile {
    @Test func linkedIsWrittenOnlyWhenOn() throws {
        var o = OverlaySource(red: "a.png", green: "b.png", redSHA256: "1", greenSHA256: "2", linked: false)
        var obj = try JSONSerialization.jsonObject(with: GelProject.encoder().encode(o)) as! [String: Any]
        #expect(Set(obj.keys) == ["red", "green", "red_sha256", "green_sha256"])
        o.linked = true
        #expect(OverlaySource(red: "a.png", green: "b.png", redSHA256: "1", greenSHA256: "2") == o)   // one made in code is linked
        let data = try GelProject.encoder().encode(o)
        obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        #expect(obj["linked"] as? Bool == true)
        #expect(try GelProject.decoder().decode(OverlaySource.self, from: data) == o)
    }

    @Test func absentOrOddMeansUnlinked() throws {
        func load(_ extra: String) throws -> Bool {
            try GelProject.decoder().decode(OverlaySource.self, from: Data(#"{"red": "a.png", "green": "b.png"\#(extra)}"#.utf8)).linked
        }
        #expect(try load("") == false)
        #expect(try load(#", "linked": false"#) == false)
        #expect(try load(#", "linked": "yes""#) == false)
        #expect(try load(#", "linked": 1"#) == false)
        #expect(try load(#", "linked": true"#) == true)
    }

    @Test func aSavedProjectKeepsItsLink() throws {
        let l = try linkedProject(.redHasLanes)
        let dir = tempFolder("linked").appendingPathExtension("gelscribe")
        defer { try? FileManager.default.removeItem(at: dir) }
        try l.pkg.write(to: dir)
        let back = try GelPackage.read(from: dir)
        #expect(back.project == l.pkg.project && back.project.strips[l.overlay - 1].overlay?.linked == true)
        #expect(back.project.linkGroups == [LinkGroup(overlay: 3, sources: [nil, 1])])
    }

    @Test func anOverlayMadeBeforeLinksStaysUnlinkedAndNothingFollows() throws {
        var l = try linkedProject(.redHasLanes)
        // as an older version wrote it: no "linked"
        var obj = try JSONSerialization.jsonObject(with: GelProject.encoder().encode(l.pkg.project)) as! [String: Any]
        var strips = obj["strips"] as! [[String: Any]]
        var o = strips[l.overlay - 1]["overlay"] as! [String: Any]
        o["linked"] = nil
        strips[l.overlay - 1]["overlay"] = o
        // nor a channel link (`same_scan_as` came later still)
        obj["same_scan_as"] = nil
        for i in strips.indices { strips[i]["same_scan_as"] = nil }
        obj["strips"] = strips
        let old = try GelProject.decoder().decode(GelProject.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.strips[l.overlay - 1].overlay?.linked == false && old.linkGroups.isEmpty && !old.hasLinkedOverlay)
        l.pkg.project = old
        var p = old
        LinkOp.crop.apply(to: nil, &p)
        LinkOp.flipLeftRight.apply(to: nil, &p)
        let followed = try p.followingLinks(from: old, acting: nil, fileSize: l.sizes)
        #expect(followed == p)
        #expect(linkState(followed, l.overlay) == linkState(old, l.overlay) && linkState(followed, l.green) == linkState(old, l.green))
    }
}

@Suite struct NewOverlaysAreLinked {
    @Test func addOverlayAndTheZipBothLink() throws {
        var pkg = try GelPackage.create(imageData: red700, imageName: "S_700.png")
        try pkg.addStrip(imageData: green800, imageName: "S_800.png")
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(pkg.project.strips[k - 1].overlay?.linked == true)
        #expect(pkg.project.linkGroup(of: nil) == LinkGroup(overlay: 2, sources: [nil, 1]))
        #expect(pkg.project.linkGroup(of: 1)?.overlay == 2 && pkg.project.linkGroup(of: 2)?.reference == nil)
        // the green gel is made like the red one when the overlay is added
        var adjusted = try GelPackage.create(imageData: red700, imageName: "S_700.png")
        try adjusted.addStrip(imageData: green800, imageName: "S_800.png")
        adjusted.project.strict = false
        adjusted.project.fillMode = .white   // the corners a rotation uncovers: the same white in gray and in colour
        GelOps.flip(&adjusted.project, strip: nil, leftRight: true, width: 120, height: 80)
        GelOps.setRotation(&adjusted.project, degrees: 1.5, imageWidth: 120, imageHeight: 80)
        adjusted.project.crop = PixelRect(x0: 5, y0: 6, x1: 100, y1: 70)
        let o = try adjusted.addOverlay(red: nil, green: 1)
        let s = adjusted.project.strips[0]
        #expect(s.flip == .horizontal && s.rotateDeg == 1.5 && [s.left, s.top, s.right, s.bottom] == [5, 6, 100, 70])
        try expectLinedUp(adjusted, [nil, 1, o], red: .some(nil), green: .some(1), overlay: o)
    }

    @Test func anOverlayThatCantLinkIsMadeUnlinked() throws {
        // the red gel is rotated and the green one keeps its original pixels: linking would leave green unrotated
        var pkg = try GelPackage.create(imageData: red700, imageName: "S_700.png")
        try pkg.addStrip(imageData: green800, imageName: "S_800.png")
        pkg.project.strict = false
        pkg.project.strips[0].strict = true
        GelOps.setRotation(&pkg.project, degrees: 2, imageWidth: 120, imageHeight: 80)
        let before = pkg.project.strips[0]
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(pkg.project.strips[k - 1].overlay?.linked == false && pkg.project.strips[k - 1].rotateDeg == 2)
        #expect(pkg.project.strips[0] == before)
    }
}

@Suite struct LinkedGeometry {
    /// Every shared change, made on every member, in every setup, stacked and side by side: all three line up afterwards, each gel's
    /// marks moved as that change made to it alone moves them, and the other gel is untouched.
    @Test(arguments: LinkSetup.allCases) func everyChangeOnEveryMemberGoesToAllThree(_ setup: LinkSetup) throws {
        for side in [false, true] {
            for op in LinkOp.allCases where !(side && (op == .shift || op == .stretch)) {
                for acting in try linkedProject(setup, side: side).members {
                    if op == .stretch && acting == nil { continue }   // the gel with the lanes isn't stretched
                    let l = try linkedProject(setup, side: side)
                    let before = l.pkg.project
                    var p = before
                    op.apply(to: acting, &p)
                    p = try p.followingLinks(from: before, acting: acting, fileSize: l.sizes)
                    var pkg = l.pkg
                    pkg.project = p
                    let what = "\(setup) \(side ? "side by side" : "stacked") \(op) on \(acting.map { "strip \($0)" } ?? "the lanes gel")"
                    try expectLinedUp(pkg, l.members, red: .some(l.red), green: .some(l.green), overlay: l.overlay)
                    let group = l.members.contains(nil)   // with the gel with the lanes in it, no stretch
                    for m in l.members {
                        var alone = before
                        if op == .stretch && group { /* stays 1 */ } else { op.apply(to: m, &alone) }
                        #expect(linkMarks(p, m) == linkMarks(alone, m), "\(what): marks of \(m.map { "strip \($0)" } ?? "the lanes gel")")
                    }
                    #expect(linkState(p, l.other) == linkState(before, l.other), "\(what): the other gel moved")
                }
            }
        }
    }

    @Test func eachSharedPartArrivesExactly() throws {
        // stacked, red a strip: the overlay turned, flipped, rotated, cropped, moved and stretched; red and green take the same numbers
        let l = try linkedProject(.redIsAStrip)
        var p = l.pkg.project
        for op in [LinkOp.halfTurn, .flipLeftRight, .rotate, .crop, .shift, .stretch] {
            let before = p
            op.apply(to: l.overlay, &p)
            p = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes)
        }
        let o = p.strips[l.overlay - 1]
        #expect(o.turn == 2 && o.flip == .horizontal && o.rotateDeg == 2.5 && [o.left, o.top, o.right, o.bottom] == [11, 7, 101, 66])
        #expect(o.shift == 6 && o.scale == 1.03)
        for k in [l.red!, l.green!] {
            let s = p.strips[k - 1]
            #expect(s.turn == o.turn && s.flip == o.flip && s.rotateDeg == o.rotateDeg && [s.left, s.top, s.right, s.bottom] == [o.left, o.top, o.right, o.bottom])
            #expect(s.shift == o.shift && s.scale == o.scale)
        }
    }

    @Test func aStripsCropBecomesTheLanesGelsCropAndBack() throws {
        // strip to the gel with the lanes: the columns and rows the strip shows, whole pixels; a fractional strip crop shows rounded
        let l = try linkedProject(.redHasLanes)
        var p = l.pkg.project
        var before = p
        GelOps.setStripCrop(&p, strip: l.overlay, left: 10.4, top: 12.6, right: 70.2, bottom: 60.5, width: 120, height: 80)
        p = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes)
        #expect(p.crop == PixelRect(x0: 10, y0: 13, x1: 70, y1: 61))
        #expect(p.strips[0].left == 10.4 && p.strips[0].bottom == 60.5)   // strip to strip: as it is
        var pkg = l.pkg
        pkg.project = p
        try expectLinedUp(pkg, l.members, red: .some(nil), green: .some(1), overlay: l.overlay)
        // the gel with the lanes to the strips: its crop's whole pixels (a fractional crop is shown rounded out)
        before = p
        p.crop = PixelRect(x0: 3.5, y0: 4.2, x1: 90.1, y1: 77.9)
        p = try p.followingLinks(from: before, acting: nil, fileSize: l.sizes)
        #expect([p.strips[0].left, p.strips[0].top, p.strips[0].right, p.strips[0].bottom] == [3, 4, 91, 78])
        pkg.project = p
        try expectLinedUp(pkg, l.members, red: .some(nil), green: .some(1), overlay: l.overlay)
        // Reset on a strip (no sides of its own): the gel with the lanes has no crop either
        before = p
        (p.strips[l.overlay - 1].top, p.strips[l.overlay - 1].bottom, p.strips[l.overlay - 1].left, p.strips[l.overlay - 1].right) = (nil, nil, nil, nil)
        p = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes)
        #expect(p.crop == nil && p.strips[0].top == nil && p.strips[0].left == nil)
    }

    @Test func shiftAndStretchAreSharedOnlyTopToBottom() throws {
        let l = try linkedProject(.redIsAStrip, side: true)
        var p = l.pkg.project
        let before = p
        p.strips[l.overlay - 1].shift = 9; p.strips[l.overlay - 1].scale = 1.2
        p = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes)
        for k in [l.red!, l.green!] { #expect(p.strips[k - 1].shift == before.strips[k - 1].shift && p.strips[k - 1].scale == before.strips[k - 1].scale) }
        #expect(p.strips[l.overlay - 1].shift == 9)
    }

    @Test func backToTopToBottomTheScansGoWhereTheLanesGelIs() throws {
        let l = try linkedProject(.redHasLanes)
        var p = l.pkg.project
        func step(_ change: (inout GelProject) -> Void) throws {
            let before = p
            change(&p)
            p = try p.followingLinks(from: before, acting: nil, fileSize: l.sizes)
        }
        try step { $0.mainShift = 7 }
        try step { GelOps.setArrangement(&$0, .sideBySide) }
        try step { $0.strips[l.overlay - 1].shift = 3 }   // side by side its own
        #expect(p.strips[0].shift == 0 && p.strips[l.overlay - 1].shift == 3)
        try step { GelOps.setArrangement(&$0, .topToBottom) }
        #expect(p.mainShift == 7 && p.strips[0].shift == 7 && p.strips[l.overlay - 1].shift == 7 && p.strips[l.other! - 1].shift == 0)
    }

    @Test func withTheLanesGelInTheGroupThePlaceIsWholePixelsAndUnstretched() throws {
        let l = try linkedProject(.redHasLanes)
        var p = l.pkg.project
        let before = p
        p.strips[l.overlay - 1].shift = 4.6; p.strips[l.overlay - 1].scale = 1.05
        p = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes)
        #expect(p.mainShift == 5 && p.strips[0].shift == 5 && p.strips[0].scale == 1 && p.strips[l.overlay - 1].shift == 5 && p.strips[l.overlay - 1].scale == 1)
        #expect(p.laneAlignment(l.overlay).shift == 0 && p.laneAlignment(1).shift == 0)
        #expect(p.strips[l.other! - 1].shift == 0)   // the other gel stays where it was in the figure
    }

    @Test func aMemberThatKeepsItsPixelsMakesThePlaceWholePixels() throws {
        let l = try linkedProject(.redIsAStrip)
        var p = l.pkg.project
        p.strips[l.green! - 1].strict = true
        let before = p
        p.strips[l.overlay - 1].shift = 4.4; p.strips[l.overlay - 1].scale = 1.05
        p = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes)
        for k in l.members { #expect(p.strips[k! - 1].shift == 4 && p.strips[k! - 1].scale == 1) }
    }

    @Test func whenSeveralChangeTheOneActedOnWins() throws {
        let l = try linkedProject(.redIsAStrip)
        var p = l.pkg.project
        let before = p
        LinkOp.crop.apply(to: l.red, &p)          // red cropped
        LinkOp.flipTopBottom.apply(to: l.green, &p)   // and green flipped, in the same edit
        let byGreen = try p.followingLinks(from: before, acting: l.green, fileSize: l.sizes)
        for k in l.members { #expect(byGreen.strips[k! - 1].flip == .vertical && byGreen.strips[k! - 1].top == nil) }
        // not one of them: the changed one nearest the top (red, gel 2)
        let byTop = try p.followingLinks(from: before, acting: nil, fileSize: l.sizes)
        for k in l.members { #expect(byTop.strips[k! - 1].flip == .none && byTop.strips[k! - 1].top == 7) }
    }
}

@Suite struct LinkedKeepOriginalPixels {
    @Test func aRotationIsRefusedAndNothingChanges() throws {
        let l = try linkedProject(.redHasLanes)
        var p = l.pkg.project
        p.strict = true   // gel 1, the red one
        let before = p
        LinkOp.rotate.apply(to: l.overlay, &p)
        #expect(failure { _ = try p.followingLinks(from: before, acting: l.overlay, fileSize: l.sizes) }
                == "Gel 1 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 1 first.")
        #expect(before.linkedRotationProblem(gel: l.overlay)
                == "Gel 1 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 1 first.")
        #expect(before.linkedRotationProblem(gel: l.other) == nil)   // not linked
        // two and three of them
        var two = before
        two.strips[0].strict = true
        #expect(two.linkedRotationProblem(gel: nil)
                == "Gels 1 and 2 keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for those gels first.")
        two.strips[l.overlay - 1].strict = true
        #expect(two.linkedRotationProblem(gel: 1)
                == "Gels 1, 2 and 4 keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for those gels first.")
        #expect(LinkError.keepsOriginalPixels(gels: [2, 3]).errorDescription
                == "Gels 2 and 3 keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for those gels first.")
    }

    @Test func cropTurnAndFlipStillGoToAll() throws {
        let l = try linkedProject(.redHasLanes, keep: true)
        for op in [LinkOp.crop, .halfTurn, .quarterTurn, .flipLeftRight] {
            var p = l.pkg.project
            op.apply(to: l.green, &p)
            p = try p.followingLinks(from: l.pkg.project, acting: l.green, fileSize: l.sizes)
            var pkg = l.pkg
            pkg.project = p
            try expectLinedUp(pkg, l.members, red: .some(nil), green: .some(1), overlay: l.overlay)
        }
    }
}

@Suite struct TheLinkSwitch {
    @Test func theTitleAndTheRowNotes() throws {
        let l = try linkedProject(.redIsAStrip)
        let p = l.pkg.project
        #expect(p.linkToggleTitle(overlay: l.overlay) == "Same crop and rotation as gels 2 and 3")
        #expect(p.linkToggleTitle(overlay: 1) == nil)   // not an overlay
        #expect(p.linkNote(gel: l.overlay) == "Linked: crop, rotation, turn and flip follow gels 2 and 3")
        #expect(p.linkNote(gel: l.red) == "Linked: crop, rotation, turn and flip follow gels 3 and 4")
        #expect(p.linkNote(gel: nil) == nil)
        #expect(GelProject.linkToggleHelp == "The two scans and the overlay share one crop, rotation, turn and flip. In a top-to-bottom figure they also share the shift and stretch.")
        #expect(GelProject.notOverlayMessage(gel: 2) == "gel 2 is not an overlay, so it has nothing to link.")
        // red then green, counted from the top
        let g = try linkedProject(.greenHasLanes).pkg.project
        #expect(g.linkToggleTitle(overlay: 3) == "Same crop and rotation as gels 2 and 1")
    }

    @Test func offLetsTheOverlayGoItsWayAndOnMakesItLikeRed() throws {
        let l = try linkedProject(.redHasLanes)
        var p = l.pkg.project
        p.strips[l.overlay - 1].overlay?.linked = false
        // the overlay's switch off: the red gel turned, flipped, rotated and cropped; green, still linked to it as the other channel
        // of its scan, goes along, and the overlay stays as it was
        let before = p
        for op in [LinkOp.halfTurn, .flipTopBottom, .rotate, .crop, .shift] { op.apply(to: nil, &p) }
        p = try p.followingLinks(from: before, acting: nil, fileSize: l.sizes)
        #expect(linkState(p, l.overlay) == linkState(before, l.overlay))
        #expect(p.linkGroups == [LinkGroup(overlay: nil, sources: [nil], scans: [l.green])])
        var greenAlone = before
        for op in [LinkOp.halfTurn, .flipTopBottom, .rotate] { op.apply(to: 1, &greenAlone) }
        #expect(linkMarks(p, 1) == linkMarks(greenAlone, 1))
        // on: the overlay becomes like red, its names and boxes going along, with red's ladder ticks
        let unlinked = p
        p.strips[l.overlay - 1].overlay?.linked = true
        p = try p.followingLinks(from: unlinked, acting: l.overlay, fileSize: l.sizes)
        var pkg = l.pkg
        pkg.project = p
        try expectLinedUp(pkg, l.members, red: .some(nil), green: .some(1), overlay: l.overlay)
        var alone = unlinked
        for op in [LinkOp.halfTurn, .flipTopBottom, .rotate] { op.apply(to: l.overlay, &alone) }
        #expect(linkMarks(p, l.overlay).filter { !$0.hasPrefix("tick") } == linkMarks(alone, l.overlay).filter { !$0.hasPrefix("tick") })
        #expect(p.ticks(of: l.overlay).map(\.y) == p.ticks(of: nil).map(\.y) && p.ticks(of: nil).count == 1)
        #expect(p.strips[0].shift == 6 && p.mainShift == 6)
        #expect(linkState(p, nil) == linkState(unlinked, nil))   // the reference itself doesn't move
    }

    @Test func withRedGoneGreenIsTheReference() throws {
        var l = try linkedProject(.redIsAStrip)
        l.pkg.project.strips[l.overlay - 1].overlay?.linked = false
        l.pkg.removeStrip(l.red!)   // gel 2 out: green is strip 1, the overlay strip 2
        var p = l.pkg.project
        GelOps.flip(&p, strip: 1, leftRight: true, width: 120, height: 80)
        GelOps.setStripCrop(&p, strip: 1, left: 4, top: 5, right: 90, bottom: 70, width: 120, height: 80)
        #expect(p.linkToggleTitle(overlay: 2) == "Same crop and rotation as gel 2")
        let unlinked = p
        p.strips[1].overlay?.linked = true
        p = try p.followingLinks(from: unlinked, acting: 2, fileSize: l.sizes)
        #expect(p.linkGroups == [LinkGroup(overlay: 2, sources: [1])])
        #expect(p.strips[1].flip == .horizontal && p.strips[1].left == 4 && p.strips[1].bottom == 70)
        #expect(p.strips[0] == unlinked.strips[0])
        // and both gone: no switch, no group
        var none = p
        GelOps.removeStrip(&none, 1)
        #expect(none.linkToggleTitle(overlay: 1) == nil && none.linkGroups.isEmpty && none.linkNote(gel: 1) == nil)
    }

    @Test func turningItOnIsRefusedWhenItWouldRotateAGelThatKeepsItsPixels() throws {
        let l = try linkedProject(.redHasLanes)
        var p = l.pkg.project
        p.strips[l.overlay - 1].overlay?.linked = false
        GelOps.setRotation(&p, degrees: 3, imageWidth: 120, imageHeight: 80)
        p.strips[0].strict = true   // green, gel 2
        let unlinked = p
        p.strips[l.overlay - 1].overlay?.linked = true
        #expect(failure { _ = try p.followingLinks(from: unlinked, acting: l.overlay, fileSize: l.sizes) }
                == "Gel 2 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 2 first.")
        // a reference that keeps its own pixels shows no rotation: the others take none, and its stored angle goes to 0 with them
        var q = unlinked
        q.strips[0].strict = false
        q.strict = true
        let keeping = q
        q.strips[l.overlay - 1].overlay?.linked = true
        q = try q.followingLinks(from: keeping, acting: l.overlay, fileSize: l.sizes)
        #expect(q.rotateDeg == 0 && q.strips[0].rotateDeg == 0 && q.strips[l.overlay - 1].rotateDeg == 0)
        #expect(linkMarks(q, nil) == linkMarks(keeping, nil))   // nothing it showed moved
    }
}

@Suite struct LinkGroups {
    @Test func aRemovedMemberLeavesAWorkingPair() throws {
        var l = try linkedProject(.redIsAStrip)
        l.pkg.removeStrip(l.green!)   // the overlay is strip 2 now, red strip 1
        let p0 = l.pkg.project
        #expect(p0.linkGroups == [LinkGroup(overlay: 2, sources: [1])])
        #expect(p0.linkNote(gel: 1) == "Linked: crop, rotation, turn and flip follow gel 3")
        for op in [LinkOp.quarterTurn, .flipLeftRight, .rotate, .crop, .shift, .stretch] {
            var p = p0
            op.apply(to: 2, &p)
            p = try p.followingLinks(from: p0, acting: 2, fileSize: l.sizes)
            var pkg = l.pkg
            pkg.project = p
            try expectLinedUp(pkg, [1, 2], red: .some(1), green: .none, overlay: 2)
            #expect(linkState(p, nil) == linkState(p0, nil))
        }
    }

    @Test func aGelIsInOneGroupTheFirstOverlaysAndNamesMatchAsTheDiskDoes() throws {
        var pkg = try GelPackage.create(imageData: red700, imageName: "S_700.png")
        try pkg.addStrip(imageData: green800, imageName: "S_800.png")
        try pkg.addOverlay(red: nil, green: 1)
        try pkg.addOverlay(red: 1, green: nil)
        let p = pkg.project
        #expect(p.strips[2].overlay?.linked == true)
        #expect(p.linkGroups == [LinkGroup(overlay: 2, sources: [nil, 1])])
        #expect(p.linkToggleTitle(overlay: 3) == nil && p.linkNote(gel: 3) == nil)
        // the first one unlinked: the second has them
        var q = p
        q.strips[1].overlay?.linked = false
        #expect(q.linkGroups == [LinkGroup(overlay: 3, sources: [1, nil])])
        // a name in other capitals is the same file
        var r = p
        r.strips[1].overlay?.red = "s_700.PNG"
        #expect(r.linkGroups == [LinkGroup(overlay: 2, sources: [nil, 1])])
    }

    @Test func aProjectWithoutALinkIsLeftAlone() throws {
        var pkg = try GelPackage.create(imageData: red700, imageName: "S_700.png")
        try pkg.addStrip(imageData: green800, imageName: "S_800.png")
        let before = pkg.project
        var p = before
        LinkOp.flipLeftRight.apply(to: nil, &p)
        #expect(try p.followingLinks(from: before, acting: nil, fileSize: { _ in nil }) == p)
    }
}

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct LinkedCommandLine {
    /// gel.png has the lanes; R.png, G.png (the same size, lanes 20 px to the right) and their overlay are gels 2, 3 and 4.
    private func bench() throws -> Bench {
        let b = try Bench()
        let c = (0..<8).map { 80 + 70 * Double($0) }
        try gelPNG(width: 620, height: 160, lanes: c, bandRows: [60, 110]).write(to: b.file("R.png"))
        try gelPNG(width: 620, height: 160, lanes: c, bandRows: [60, 110], base: 210).write(to: b.file("G.png"))
        #expect(try b.run("new", "gel.png", "-o", "P.gelscribe").status == 0)
        let r = try b.run("edit", "P.gelscribe", "--auto-lanes", "8", "--add-gel", "R.png", "--add-gel", "G.png", "--add-overlay", "2,3")
        #expect(r.status == 0, "\(r.err)")
        return b
    }

    private func strips(_ b: Bench) throws -> [[String: Any]] { try #require(try b.json("P.gelscribe")["strips"] as? [[String: Any]]) }

    @Test func aChangeToOneGoesToAllThree() throws {
        let b = try bench()
        #expect(((try strips(b))[2]["overlay"] as? [String: Any])?["linked"] as? Bool == true)
        let r = try b.run("edit", "P.gelscribe", "--gel", "4", "--crop", "10,12,600,150", "--flip", "horizontal")
        #expect(r.status == 0, "\(r.err)")
        for s in try strips(b) {
            #expect(s["left"] as? Double == 10 && s["top"] as? Double == 12 && s["right"] as? Double == 600 && s["bottom"] as? Double == 150)
            #expect(s["flip"] as? String == "horizontal")
        }
        // auto-align on one: the found shift and stretch go to all three
        let a = try b.run("edit", "P.gelscribe", "--gel", "2", "--align", "auto")
        #expect(a.status == 0, "\(a.err)")
        let s = try strips(b)
        #expect(s[0]["shift"] as? Double == s[1]["shift"] as? Double && s[1]["shift"] as? Double == s[2]["shift"] as? Double)
        #expect(s[0]["scale"] as? Double == s[2]["scale"] as? Double && (s[2]["shift"] as? Double ?? 0) != 0)
        #expect(try b.json("P.gelscribe")["crop"] == nil)   // the gel with the lanes isn't one of them
        // a half turn, rows and a shift on another of them
        let t = try b.run("edit", "P.gelscribe", "--gel", "3", "--turn", "180", "--rows", "20,140", "--shift", "7")
        #expect(t.status == 0, "\(t.err)")
        for s in try strips(b) {
            #expect(s["turn"] as? Int == 2 && s["top"] as? Double == 20 && s["bottom"] as? Double == 140 && s["shift"] as? Double == 7)
            #expect(s["left"] as? Double == 20 && s["right"] as? Double == 610)   // the half turn mirrored the columns
        }
    }

    @Test func theSwitchAndItsMessages() throws {
        let b = try bench()
        let not = try b.run("edit", "P.gelscribe", "--gel", "2", "--linked", "on")
        #expect(not.status == 1 && not.err == "gelscribe: gel 2 is not an overlay, so it has nothing to link.\n", "\(not.err)")
        #expect(try b.run("edit", "P.gelscribe", "--linked", "on").status == 1)
        #expect(try b.run("edit", "P.gelscribe", "--gel", "4", "--linked", "maybe").status == 1)
        #expect(try b.run("edit", "P.gelscribe", "--gel", "4", "--linked", "off").status == 0)
        #expect(((try strips(b))[2]["overlay"] as? [String: Any])?["linked"] == nil)
        #expect(try b.run("edit", "P.gelscribe", "--gel", "2", "--rotate", "2", "--crop", "5,5,500,150").status == 0)
        var s = try strips(b)
        #expect(s[1]["rotate_deg"] as? Double == 0 && s[2]["left"] == nil)
        // on: green and the overlay like red
        #expect(try b.run("edit", "P.gelscribe", "--gel", "4", "--linked", "on").status == 0)
        s = try strips(b)
        for i in [1, 2] { #expect(s[i]["rotate_deg"] as? Double == 2 && s[i]["left"] as? Double == 5 && s[i]["right"] as? Double == 500) }
    }

    @Test func aRotationIsRefusedWhileOneKeepsItsPixels() throws {
        let b = try bench()
        #expect(try b.run("edit", "P.gelscribe", "--gel", "3", "--strict", "on").status == 0)
        let before = try b.projectBytes("P.gelscribe")
        let r = try b.run("edit", "P.gelscribe", "--gel", "2", "--rotate", "1.5")
        #expect(r.status == 1 && r.err == "gelscribe: Gel 3 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 3 first.\n", "\(r.err)")
        #expect(try b.run("edit", "P.gelscribe", "--gel", "2", "--strict", "on").status == 0)
        let two = try b.projectBytes("P.gelscribe")
        let r2 = try b.run("edit", "P.gelscribe", "--gel", "4", "--rotate", "1.5")
        #expect(r2.status == 1 && r2.err.contains("Gels 2 and 3 keep their original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for those gels first."))
        #expect(try b.projectBytes("P.gelscribe") == two && two != before)
    }
}
