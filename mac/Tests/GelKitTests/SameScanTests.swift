import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// Two channels of one scan (a LI-COR 700 and 800) linked without an overlay (`same_scan_as`), the ladder ticks every linked group now
// shares, and one gel of a figure exported on its own. Every image here is made in code.

/// A 16-bit gray PNG of `value(x, y)`.
private func scan16(_ width: Int = 120, _ height: Int = 80, _ value: (Int, Int) -> Int) -> Data {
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

/// A flat 8-bit RGB PNG.
private func colourPNG(_ width: Int = 120, _ height: Int = 80) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.8, green: 0.5, blue: 0.3, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return pngData(ctx.makeImage()!)
}

private let scanA = scan16 { x, y in 6 + (x * 191 + y * 97) % 23400 }
private let scanB = scan16 { x, y in 4 + (x * 13 + y * 7) % 365 }

/// A.png (the gel with the lanes: adjusted, cropped, rotated, five lanes, two sized ticks, a name) and B.png (gel 2, the same size),
/// not linked: their names don't say they are channels of a scan.
private func pair() throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: scanA, imageName: "A.png")
    pkg.project.strict = false
    pkg.project.fillMode = .white
    GelOps.setDividers(&pkg.project, xs: [24, 44, 64, 84], imageWidth: 120, imageHeight: 80)
    pkg.project.crop = PixelRect(x0: 4, y0: 6, x1: 110, y1: 74)
    GelOps.setRotation(&pkg.project, degrees: 1.5, imageWidth: 120, imageHeight: 80)
    GelOps.addTick(&pkg.project, y: 20, size: 250, lane: 1, gelCenterX: 60)
    GelOps.addTick(&pkg.project, y: 50, size: 100, lane: 1, gelCenterX: 60)
    GelOps.addAnnotation(&pkg.project, text: "Protein X", y: 40)
    try pkg.addStrip(imageData: scanB, imageName: "B.png")
    #expect(pkg.project.strips[0].sameScanAs == nil && !pkg.project.hasLinks)
    return pkg
}

/// Gel `g`'s ticks as rows, sizes, guesses and skips, top to bottom.
private func ticks(_ p: GelProject, _ g: Int?) -> [String] {
    p.ticks(of: g).map { "\($0.y) \($0.size.map { String($0) } ?? "-") \($0.auto) \($0.ignore)" }
}

/// `p` changed by `change` on gel `acting`, the links followed, as one edit does it.
private func edited(_ pkg: GelPackage, acting: Int?, _ change: (inout GelProject) -> Void) throws -> GelProject {
    var p = pkg.project
    let before = p
    change(&p)
    return try p.followingLinks(from: before, acting: acting, fileSize: pkg.fileSize(ofGel:))
}

@Suite struct SameScanLink {
    @Test func theKeyIsWrittenOnlyWhenSetAndReadLeniently() throws {
        var p = GelProject(image: "A.png")
        p.strips = [GelStrip(image: "B.png")]
        let plain = String(decoding: try GelProject.encoder().encode(p), as: UTF8.self)
        #expect(!plain.contains("same_scan_as"))
        #expect(try GelProject.decoder().decode(GelProject.self, from: Data(plain.utf8)).strips[0].sameScanAs == nil)
        p.strips[0].sameScanAs = "A.png"
        p.sameScanAs = "B.png"
        let json = try GelProject.encoder().encode(p)
        let dict = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        #expect(dict["same_scan_as"] as? String == "B.png")
        #expect(((dict["strips"] as? [[String: Any]])?.first?["same_scan_as"] as? String) == "A.png")
        let back = try GelProject.decoder().decode(GelProject.self, from: json)
        #expect(back == p && back.strips[0].sameScanAs == "A.png" && back.sameScanAs == "B.png")
        // lenient: a number or an empty name is none, and the project still opens
        let odd = #"{"image": "A.png", "same_scan_as": 5, "strips": [{"image": "B.png", "same_scan_as": ""}]}"#
        let q = try GelProject.decoder().decode(GelProject.self, from: Data(odd.utf8))
        #expect(q.sameScanAs == nil && q.strips[0].sameScanAs == nil && !q.hasLinks && q.linkGroups.isEmpty)
        // a name that is no gel of the project links nothing
        var r = q
        r.strips[0].sameScanAs = "gone.png"
        #expect(r.hasLinks && r.linkGroups.isEmpty && r.linkGroup(of: 1) == nil)
    }

    @Test func linkingMakesTheGelLikeTheOtherTicksIncluded() throws {
        var pkg = try pair()
        try pkg.setSameScan(gel: 1, as: .some(nil))
        let p = pkg.project, s = p.strips[0]
        #expect(s.sameScanAs == "A.png" && p.sameScanAs == nil)
        #expect(p.linkGroups == [LinkGroup(overlay: nil, sources: [nil], scans: [1])] && p.linkGroup(of: nil)?.reference == nil)
        #expect(s.rotateDeg == 1.5 && [s.left, s.top, s.right, s.bottom] == [4, 6, 110, 74])
        #expect(ticks(p, 1) == ticks(p, nil) && ticks(p, 1).count == 2)   // row for row, sizes and guesses too
        #expect(s.ownLadder)   // its ticks are a ladder of their own: no "the same size on more than one tick"
        #expect(p.ladderWarnings.isEmpty)
        #expect(p.annotations.filter { $0.strip == 1 }.isEmpty)   // names stay each gel's own
        #expect(p.linkNote(gel: 1) == "Linked: crop, rotation, ladder ticks and lanes follow gel 1")
        #expect(p.linkNote(gel: nil) == "Linked: crop, rotation, ladder ticks and lanes follow gel 2")
        #expect(p.sameScanToggleTitle(other: nil) == "Same scan as gel 1: share crop, rotation, ladder ticks and lanes")
        #expect(GelProject.sameScanHelp == "For two channels of one membrane (700 and 800): they line up pixel for pixel, so a ladder band is at the same place in both.")
        // off: the key goes, each gel keeps what it has and goes its own way
        try pkg.setSameScan(gel: 1, as: .none)
        #expect(pkg.project.strips[0].sameScanAs == nil && !pkg.project.hasLinks)
        let alone = try edited(pkg, acting: nil) { GelOps.addTick(&$0, y: 30, size: 150, lane: 1, gelCenterX: 60) }
        #expect(ticks(alone, nil).count == 3 && ticks(alone, 1).count == 2)
    }

    @Test func turnedOnFromTheGelWithTheLanesItKeepsItsWorkAndGivesIt() throws {
        var pkg = try pair()
        let before = pkg.project
        #expect(before.sameScanCopyNote(gel: nil, other: 1) == "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes.")
        #expect(before.sameScanCopyNote(gel: 1, other: nil) == "Gel 2 takes gel 1's crop, rotation, ladder ticks and lanes.")
        try pkg.setSameScan(gel: nil, as: .some(1))   // from gel 1, which has the crop, rotation and ticks
        let p = pkg.project, s = p.strips[0]
        #expect(p.sameScanAs == nil && s.sameScanAs == "A.png")
        #expect(p.crop == before.crop && p.rotateDeg == 1.5 && ticks(p, nil) == ticks(before, nil))
        #expect(s.rotateDeg == 1.5 && [s.left, s.top, s.right, s.bottom] == [4, 6, 110, 74] && ticks(p, 1) == ticks(p, nil))
        #expect(p.sameScanLinked(with: nil) == .some(1) && p.sameScanLinked(with: 1) == .some(nil))
        // off from the gel that doesn't hold the name
        try pkg.setSameScan(gel: nil, as: .none)
        #expect(pkg.project.strips[0].sameScanAs == nil && !pkg.project.hasLinks)
        // two stacked gels: the higher one is the reference, whichever the link is made from
        try pkg.addStrip(imageData: scanB, imageName: "C.png")
        pkg.project.strips[0].top = 10; pkg.project.strips[0].bottom = 60
        #expect(pkg.project.sameScanCopyNote(gel: 2, other: 1) == "Gel 3 takes gel 2's crop, rotation, ladder ticks and lanes.")
        try pkg.setSameScan(gel: 1, as: .some(2))   // from gel 2
        #expect(pkg.project.strips[1].sameScanAs == "B.png" && pkg.project.strips[0].sameScanAs == nil)
        #expect(pkg.project.strips[0].top == 10 && pkg.project.strips[1].top == 10 && pkg.project.strips[1].bottom == 60)
    }

    @Test func everySharedEditGoesBothWays() throws {
        var pkg = try pair()
        try pkg.setSameScan(gel: 1, as: .some(nil))
        func same(_ p: GelProject, _ what: String) {
            #expect(ticks(p, nil) == ticks(p, 1), "\(what): \(ticks(p, nil)) against \(ticks(p, 1))")
        }
        // a tick added on gel 2 is on gel 1, one edit
        pkg.project = try edited(pkg, acting: 1) { GelOps.addTick(&$0, y: 35, size: nil, lane: 1, gelCenterX: 60, strip: 1) }
        #expect(ticks(pkg.project, nil).contains { $0.hasPrefix("35.0 ") })
        same(pkg.project, "added on gel 2")
        // moved on gel 1
        pkg.project = try edited(pkg, acting: nil) { p in
            let i = p.ladder!.bands.firstIndex { $0.strip == nil && $0.y == 35 }!
            p.ladder!.bands[i].y = 38
        }
        #expect(ticks(pkg.project, 1).contains { $0.hasPrefix("38.0 ") } && !ticks(pkg.project, 1).contains { $0.hasPrefix("35.0 ") })
        same(pkg.project, "moved on gel 1")
        // a size given (no longer a guess) and a skip on gel 2
        pkg.project = try edited(pkg, acting: 1) { p in
            let i = p.ladder!.bands.firstIndex { $0.strip == 1 && $0.y == 38 }!
            p.ladder!.bands[i].size = 150; p.ladder!.bands[i].auto = false
            let j = p.ladder!.bands.firstIndex { $0.strip == 1 && $0.y == 50 }!
            p.ladder!.bands[j].ignore = true; p.ladder!.bands[j].size = nil
        }
        #expect(ticks(pkg.project, nil).contains("38.0 150.0 false false") && ticks(pkg.project, nil).contains("50.0 - false true"))
        same(pkg.project, "sized on gel 2")
        // deleted on gel 1
        pkg.project = try edited(pkg, acting: nil) { p in p.ladder!.bands.removeAll { $0.strip == nil && $0.y == 38 } }
        #expect(!ticks(pkg.project, 1).contains { $0.hasPrefix("38.0 ") })
        same(pkg.project, "deleted on gel 1")
        // the geometry too: gel 2's rows cropped go to gel 1's crop, gel 1 rotated turns gel 2, a flip and a half turn
        pkg.project = try edited(pkg, acting: 1) { p in p.strips[0].top = 10; p.strips[0].bottom = 70 }
        #expect(pkg.project.crop?.y0 == 10 && pkg.project.crop?.y1 == 70)
        pkg.project = try edited(pkg, acting: nil) { GelOps.setRotation(&$0, degrees: -2, imageWidth: 120, imageHeight: 80) }
        #expect(pkg.project.strips[0].rotateDeg == -2)
        same(pkg.project, "rotated")
        pkg.project = try edited(pkg, acting: 1) { GelOps.flip(&$0, strip: 1, leftRight: true, width: 120, height: 80) }
        #expect(pkg.project.flip == .horizontal)
        pkg.project = try edited(pkg, acting: nil) { GelOps.turn(&$0, strip: nil, by: 2, width: 120, height: 80) }
        #expect(pkg.project.strips[0].turn == 2)
        same(pkg.project, "turned and flipped")
    }

    @Test func sideBySideTheLanesAreSharedToo() throws {
        var pkg = try pair()
        GelOps.setArrangement(&pkg.project, .sideBySide)
        try pkg.setSameScan(gel: 1, as: .some(nil))
        #expect(pkg.project.lanes(ofGel: 1) == pkg.project.lanes(ofGel: nil))   // the reference's lanes, made like it
        pkg.project = try edited(pkg, acting: 1) { GelOps.addDivider(&$0, x: 100, y: 30, imageWidth: 120, imageHeight: 80, gel: 1) }
        #expect(pkg.project.lanes(ofGel: nil).dividers.count == 5 && pkg.project.lanes(ofGel: nil) == pkg.project.lanes(ofGel: 1))
    }

    @Test func anOverlaysGroupSharesTickEditsToo() throws {
        var pkg = try pair()
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(pkg.project.strips[k - 1].overlay?.linked == true)
        pkg.project = try edited(pkg, acting: k) { GelOps.addTick(&$0, y: 33, size: 75, lane: 1, gelCenterX: 60, strip: k) }
        let p = pkg.project
        #expect(ticks(p, nil) == ticks(p, k) && ticks(p, 1) == ticks(p, k) && ticks(p, k).contains { $0.hasPrefix("33.0 75.0") })
    }

    @Test func itIsRefusedForAnotherSizeAColourGelOrARotationItCantFollow() throws {
        var pkg = try pair()
        try pkg.addStrip(imageData: scan16(100, 80) { x, _ in 10 + x }, imageName: "C.png")
        try pkg.addStrip(imageData: colourPNG(), imageName: "D.png")
        func refusal(_ g: Int?, _ o: Int?) -> String? {
            do { try pkg.setSameScan(gel: g, as: .some(o)); return nil } catch { return error.localizedDescription }
        }
        #expect(refusal(2, nil) == "gel 3 is 100×80 px and gel 1 is 120×80 px, so they can't be one scan.")
        #expect(refusal(3, nil) == "gel 4 is in color, so it isn't a channel of a scan.")
        #expect(refusal(nil, 3) == "gel 4 is in color, so it isn't a channel of a scan.")
        #expect(refusal(1, 1) == "gel 2 can't be the same scan as itself.")
        #expect(!pkg.project.hasLinks)
        // gel 2 keeps its original pixels and gel 1 is rotated: refused as the overlay link is, nothing changed
        pkg.project.strips[0].strict = true
        let before = pkg.project
        #expect(refusal(1, nil) == "Gel 2 keeps its original pixels, so the linked gels can't be rotated. Turn off Keep original pixels for gel 2 first.")
        #expect(pkg.project == before)
    }

    @Test func theOtherLicorChannelIsLinkedWhenAdded() throws {
        #expect(GelProject.otherChannelName(of: "Blot 7_700.TIF") == "Blot 7_800.TIF")
        #expect(GelProject.otherChannelName(of: "x_800.tif") == "x_700.tif")
        #expect(GelProject.otherChannelName(of: "_700.tif") == nil && GelProject.otherChannelName(of: "B.png") == nil)
        var pkg = try GelPackage.create(imageData: scanA, imageName: "Q_700.TIF")
        GelOps.addTick(&pkg.project, y: 20, size: 250, lane: 1, gelCenterX: 60)
        let k = try pkg.addStrip(imageData: scanB, imageName: "q_800.tif")   // any letter case
        #expect(pkg.project.strips[k - 1].sameScanAs == "Q_700.TIF" && ticks(pkg.project, k) == ticks(pkg.project, nil))
        // not for another name, another size or a colour image
        let u = try pkg.addStrip(imageData: scanB, imageName: "U.png")
        #expect(pkg.project.strips[u - 1].sameScanAs == nil)
        var odd = try GelPackage.create(imageData: scanA, imageName: "Z_700.png")
        let small = try odd.addStrip(imageData: scan16(100, 80) { x, _ in x }, imageName: "Z_800.png")
        #expect(odd.project.strips[small - 1].sameScanAs == nil)
        var colour = try GelPackage.create(imageData: scanA, imageName: "Y_700.png")
        let c = try colour.addStrip(imageData: colourPNG(), imageName: "Y_800.png")
        #expect(colour.project.strips[c - 1].sameScanAs == nil)
        // an overlay of the two joins their link and leaves it as it is
        let o = try pkg.addOverlay(red: nil, green: k)
        #expect(pkg.project.strips[k - 1].sameScanAs == "Q_700.TIF" && pkg.project.linkGroup(of: k)?.overlay == o)
        #expect(pkg.project.linkGroup(of: nil)?.members == [nil, k, o])
    }

    @Test func theChannelsStayLinkedWithTheOverlayOffOrGone() throws {
        var pkg = try GelPackage.create(imageData: scanA, imageName: "Q_700.TIF")
        pkg.project.strict = false
        let k = try pkg.addStrip(imageData: scanB, imageName: "Q_800.TIF")
        pkg.project.strips[k - 1].strict = false
        let o = try pkg.addOverlay(red: nil, green: k)
        let channels = [LinkGroup(overlay: nil, sources: [nil], scans: [k])]
        // the overlay's switch off takes only the overlay out
        var off = pkg.project
        off.strips[o - 1].overlay?.linked = false
        #expect(off.linkGroups == channels && off.strips[k - 1].sameScanAs == "Q_700.TIF")
        // a turn of the 700 still goes to the 800, not to the overlay
        let before = off
        GelOps.turn(&off, strip: nil, by: 1, width: 120, height: 80)
        off = try off.followingLinks(from: before, acting: nil, fileSize: { _ in (120, 80) })
        #expect(off.turn == 1 && off.strips[k - 1].turn == 1 && off.strips[o - 1].turn == 0)
        // the overlay removed: the two channels are still linked
        var gone = pkg
        gone.removeStrip(o)
        #expect(gone.project.linkGroups == channels && gone.project.strips[k - 1].sameScanAs == "Q_700.TIF")
    }
}

@Suite struct OneGelOnItsOwn {
    /// The pair, not linked, gel 2 lined up 3 px to the right and stretched a little, with a tick and a name of its own and two names
    /// on gel 1 (the second with a size of its own).
    private func figure() throws -> (pkg: GelPackage, fig: StackedFigure) {
        var pkg = try pair()
        pkg.project.title = "P1 blot"
        GelOps.applyQuickLabels(&pkg.project, text: "L|W|1|2|3")
        pkg.project.strips[0].shift = 3
        pkg.project.strips[0].scale = 1.02
        pkg.project.strips[0].top = 10; pkg.project.strips[0].bottom = 70
        GelOps.addTick(&pkg.project, y: 30, size: 250, lane: 1, gelCenterX: 60, strip: 1)
        GelOps.addAnnotation(&pkg.project, text: "P2", y: 60)
        pkg.project.style.setSize(9, forLabel: .annotation(1))
        pkg.project.annotations.append(BandAnnotation(y: 40, text: "Band", strip: 1))
        let fig = try GelFigureSet(pkg).stackedFigure(1)
        return (pkg, fig)
    }

    @Test func aStackedGelIsAOneGelProjectOfItsOwn() throws {
        let (pkg, _) = try figure()
        let one = try pkg.oneGel(1, name: "P1 blot - Gel 2")
        let q = one.project, p = pkg.project
        #expect(q.image == "B.png" && one.imageData == pkg.stripData(1) && q.imageSHA256 == p.strips[0].imageSHA256 && q.strips.isEmpty)
        #expect(q.figureName == "P1 blot - Gel 2" && q.title == "P1 blot" && q.rows == p.rows && q.strict == p.isStrict(gel: 1))
        // its kept rectangle as the crop, the lanes where the alignment puts them on it
        let cols = p.keptColumns(strip: 1, width: 120, mainWidth: 120, mainHeight: 80)
        #expect(q.crop == PixelRect(x0: cols.left, y0: 10, x1: cols.right, y1: 70))
        #expect(q.lanes.centers == p.lanes.centers.map { 1.02 * $0 + 3 } && q.lanes.dividers.map(\.id) == p.lanes.dividers.map(\.id))
        // only its own marks, as the gel with the lanes' now; a name's own size stays with it
        #expect(q.ladder?.bands.map(\.y) == [30] && q.ladder?.bands.allSatisfy { $0.strip == nil } == true)
        #expect(q.annotations.map(\.text) == ["Band"] && q.style.textSizes["name.0"] == nil)
        let lanes = try pkg.oneGel(nil)
        #expect(lanes.project.image == "A.png" && lanes.project.annotations.map(\.text) == ["Protein X", "P2"])
        #expect(lanes.project.style.textSizes["name.1"] == 9 && lanes.project.ladder?.bands.count == 2)
        // on the clipboard and back: the same one-gel figure
        let back = try FigureClip.read(FigureClip.data(one, name: "P1 blot - Gel 2"))
        #expect(back.package.project == one.project && back.name == "P1 blot - Gel 2")
    }

    @Test func aGelAloneExportsAsItsViewShowsIt() throws {
        let (pkg, fig) = try figure()
        let alone = try #require(fig.alone(1))
        #expect(alone.isAlone && alone.aloneGel == 1 && alone.stack.pieces.map(\.strip) == [1])
        let piece = try #require(fig.stack.piece(strip: 1))
        #expect(alone.layout.crop.y0 == piece.top && alone.layout.crop.y1 == piece.bottom)   // its rows, where they are in the figure
        let strings = Set(alone.layout.texts.map(\.string))
        #expect(strings.isSuperset(of: ["P1 blot", "L", "W", "1", "2", "3", "250", "kDa", "Band"]) && !strings.contains("Protein X"))
        let png = try #require(alone.export(.png)), whole = try #require(fig.export(.png))
        let a = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil))
        let b = try #require(CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(whole as CFData, nil)!, 0, nil))
        #expect(a.height < b.height)
        #expect(alone.export(.pdf) != nil && alone.export(.svg) != nil && alone.export(.tiff) != nil)
        // the note: that gel only, and where it sits
        let note = alone.info().description
        #expect(note.contains("Source B.png sha256 \(pkg.project.strips[0].imageSHA256!)") && !note.contains("A.png"))
        #expect(note.contains("Gel 2 of a figure of 2 gels, exported on its own.") && note.contains("Stretched (scaled 1.0200×), as in the figure."))
        #expect(fig.info().description.contains("A.png") && fig.info().description.contains("B.png"))
        // the gel with the lanes alone is drawn as its own view always was
        let lanes = try #require(fig.alone(nil))
        #expect(lanes.layout.size == FigureLayoutEngine.layout(pkg.project, imageWidth: 120, imageHeight: 80).size)
        #expect(lanes.info().description.contains("Gel 1 of a figure of 2 gels, exported on its own."))
    }

    @Test func aGelThatKeepsItsPixelsExportsThemUntouched() throws {
        var (pkg, _) = try figure()
        pkg.project.strips[0].strict = true   // a whole-pixel shift, no stretch: its own 16-bit values
        let fig = try GelFigureSet(pkg).stackedFigure(1)
        let gel = try #require(fig.alone(1)?.gel)
        #expect(gel.bitsPerComponent == 16 && gel.height == 60)
        // the lanes gel keeping its pixels in another format doesn't matter to gel 2 alone (a colour gel 3 does to the figure)
        try pkg.addStrip(imageData: colourPNG(), imageName: "D.png")
        pkg.project.strips[1].strict = true
        let mixed = try GelFigureSet(pkg).stackedFigure(1)
        #expect(mixed.strictProblem != nil && mixed.alone(1)?.strictProblem == nil && mixed.alone(1)?.gel != nil)
    }
}

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct SameScanAndOneGelCommandLine {
    @Test func sameScanAsLinksRefusesAndUnlinks() throws {
        let dir = tempFolder("samescan")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = (0..<5).map { 60 + 70 * Double($0) }
        try gelPNG(width: 420, height: 160, lanes: c, bandRows: [60, 110]).write(to: dir.appendingPathComponent("A.png"))
        try gelPNG(width: 420, height: 160, lanes: c, bandRows: [60, 110], noiseSeed: 3).write(to: dir.appendingPathComponent("B.png"))
        try gelPNG(width: 500, height: 220, lanes: c, bandRows: [90]).write(to: dir.appendingPathComponent("C.png"))
        try colourPNG(420, 160).write(to: dir.appendingPathComponent("D.png"))
        func run(_ a: String...) throws -> Ran { try gelscribe(a, in: dir) }
        func strip(_ i: Int) throws -> [String: Any] {
            let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("P.gelscribe/project.json"))) as? [String: Any])
            return try #require((json["strips"] as? [[String: Any]])?[i])
        }
        #expect(try run("new", "A.png", "-o", "P.gelscribe").status == 0)
        #expect(try run("edit", "P.gelscribe", "--ticks", "60,110", "--add-gel", "B.png", "--add-gel", "C.png", "--add-gel", "D.png").status == 0)
        #expect(try strip(0)["same_scan_as"] == nil)
        var r = try run("edit", "P.gelscribe", "--gel", "2", "--same-scan-as", "1")
        #expect(r.status == 0, "\(r.err)")
        let linked = try strip(0)
        #expect(linked["same_scan_as"] as? String == "A.png" && linked["own_ladder"] as? Bool == true)
        r = try run("edit", "P.gelscribe", "--gel", "3", "--same-scan-as", "1")
        #expect(r.status == 1 && r.err == "gelscribe: gel 3 is 500×220 px and gel 1 is 420×160 px, so they can't be one scan.\n")
        r = try run("edit", "P.gelscribe", "--gel", "4", "--same-scan-as", "1")
        #expect(r.status == 1 && r.err == "gelscribe: gel 4 is in color, so it isn't a channel of a scan.\n")
        r = try run("edit", "P.gelscribe", "--same-scan-as", "1")
        #expect(r.status == 1 && r.err == "gelscribe: --same-scan-as is for one gel: say which with --gel N\n")
        r = try run("edit", "P.gelscribe", "--gel", "2", "--same-scan-as", "none")
        let unlinked = try strip(0)
        #expect(r.status == 0 && unlinked["same_scan_as"] == nil)
    }

    @Test func renderGelRendersThatGelAlone() throws {
        let dir = tempFolder("rendergel")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let c = (0..<5).map { 60 + 70 * Double($0) }
        try gelPNG(width: 420, height: 160, lanes: c, bandRows: [60, 110]).write(to: dir.appendingPathComponent("A.png"))
        try gelPNG(width: 420, height: 120, lanes: c, bandRows: [50]).write(to: dir.appendingPathComponent("B.png"))
        func run(_ a: String...) throws -> Ran { try gelscribe(a, in: dir) }
        #expect(try run("new", "A.png", "-o", "P.gelscribe").status == 0)
        #expect(try run("edit", "P.gelscribe", "--title", "P1 blot", "--add-gel", "B.png").status == 0)
        var r = try run("render", "P.gelscribe", "--formats", "png,pdf")
        #expect(r.status == 0, "\(r.err)")
        r = try run("render", "P.gelscribe", "--gel", "2", "--formats", "png,pdf")
        #expect(r.status == 0, "\(r.err)")
        func height(_ name: String) throws -> Int {
            let src = try #require(CGImageSourceCreateWithURL(dir.appendingPathComponent(name) as CFURL, nil))
            return try #require(CGImageSourceCreateImageAtIndex(src, 0, nil)).height
        }
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("P - Gel 2.pdf").path))
        let one = try height("P - Gel 2.png"), all = try height("P.figure.png")
        #expect(one < all)
        r = try run("render", "P.gelscribe", "--gel", "1", "-o", "one", "--formats", "png")
        #expect(r.status == 0 && FileManager.default.fileExists(atPath: dir.appendingPathComponent("one.png").path))
        r = try run("render", "P.gelscribe", "--gel", "3")
        #expect(r.status == 1 && r.err == "gelscribe: there's no gel 3: the figure has 2\n")
    }
}
