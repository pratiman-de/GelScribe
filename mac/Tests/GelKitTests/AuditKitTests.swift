import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// The findings of the audit of 2026-12-23 in GelKit. Every image here is made in code.

/// An 8-bit gray image of `value(x, y)`.
private func gray(_ w: Int, _ h: Int, _ value: (Int, Int) -> Double) -> GrayImage {
    var px = [Float](repeating: 0, count: w * h)
    for y in 0..<h { for x in 0..<w { px[y * w + x] = Float((min(255, max(0, value(x, y)))).rounded() / 255) } }
    return GrayImage(width: w, height: h, pixels: px)
}

private func file(_ g: GrayImage, type: UTType = .png, props: [CFString: Any] = [:], pages: Int = 1) -> Data {
    let img = g.cgImage(display: DisplaySettings())!, out = NSMutableData()
    let d = CGImageDestinationCreateWithData(out, type.identifier as CFString, pages, nil)!
    for _ in 0..<pages { CGImageDestinationAddImage(d, img, props as CFDictionary) }
    CGImageDestinationFinalize(d)
    return out as Data
}

/// Repeatable noise, about -1...1.
private func noise(_ x: Int, _ y: Int) -> Double {
    var v = UInt64(truncatingIfNeeded: x &* 73_856_093 ^ y &* 19_349_663) &* 0x9E37_79B9_7F4A_7C15
    v ^= v >> 31; v = v &* 0xBF58_476D_1CE4_E5B9; v ^= v >> 29
    return Double(v % 2001) / 1000 - 1
}

/// Six lanes of one band each on light gray with noise.
private func gel(_ w: Int = 600, _ h: Int = 400) -> GrayImage {
    gray(w, h) { x, y in
        let dx = Double(x % 100) - 50, dy = Double(y) - 200
        return 205 + 8 * noise(x, y) - 150 * exp(-dx * dx / 500 - dy * dy / 60)
    }
}

private func painted(_ g: GrayImage) -> Int { WorkingImage.paddingMask(g).filter { $0 }.count }

private func cropped(_ g: GrayImage, _ x0: Int, _ y0: Int, _ x1: Int, _ y1: Int) -> GrayImage {
    gray(x1 - x0, y1 - y0) { x, y in Double(g[x0 + x, y0 + y]) * 255 }
}

@Suite struct AuditWedges {
    @Test(arguments: [0.5, 1, 2, 3, 5, 10, 15, 20], [255.0, 128, 0])
    func wedgesOfAnEarlierRotationAreStillFound(degrees: Double, fill: Double) {
        for sign in [1.0, -1] {
            let w = degrees < 1 ? 1600 : 600, g = gel(w, 400).rotated(degrees: sign * degrees, fill: Float(fill / 255))
            let mask = WorkingImage.paddingMask(gray(w, 400) { Double(g[$0, $1]) * 255 })
            // turning uncovers all four corners. As ever, one under 500 px is too small to count, and a fill that is the picture's
            // commonest value (the large angles here) is taken for its background
            let t = degrees * .pi / 180
            func big(_ half: Double) -> Bool { half * half * tan(t) / 2 * pow(1 - tan(t / 2), 2) > 600 }
            var levels = [Int](repeating: 0, count: 256)
            for v in g.pixels { levels[Int((v * 255).rounded())] += 1 }
            guard levels.firstIndex(of: levels.max()!) != Int(fill) else { continue }
            let along = sign > 0 ? [mask[0], mask[400 * w - 1]] : [mask[w - 1], mask[399 * w]]
            let down = sign > 0 ? [mask[w - 1], mask[399 * w]] : [mask[0], mask[400 * w - 1]]
            if big(Double(w) / 2) { #expect(along == [true, true], "\(sign * degrees) degrees, fill \(fill)") }
            if big(200) { #expect(down == [true, true], "\(sign * degrees) degrees, fill \(fill)") }
            #expect(!mask[200 * w + w / 2])
        }
    }

    @Test func wedgesCroppedAfterRotatingAreStillFound() {
        for fill in [255.0, 128, 0] {
            let r = gel().rotated(degrees: 6, fill: Float(fill / 255)), g = gray(600, 400) { Double(r[$0, $1]) * 255 }
            for c in [(0, 0, 200, 400), (0, 0, 600, 200), (20, 10, 600, 400), (0, 0, 130, 390), (300, 0, 600, 390)] {
                let cut = cropped(g, c.0, c.1, c.2, c.3)
                let flat = cut.pixels.filter { abs(Double($0) * 255 - fill) < 1 }.count
                #expect(painted(cut) >= flat * 8 / 10, "fill \(fill), crop \(c): \(painted(cut)) of \(flat)")
            }
        }
    }

    @Test func aWedgeInAJPEGIsStillFound() throws {
        let r = gel().rotated(degrees: 4, fill: 1), g = gray(600, 400) { Double(r[$0, $1]) * 255 }
        let back = try SourceImage(data: file(g, type: .jpeg, props: [kCGImageDestinationLossyCompressionQuality: 0.9])).gray
        #expect(WorkingImage.paddingMask(back)[0] && WorkingImage.paddingMask(back)[600 * 400 - 1])
    }

    /// Saturated bands that hold a corner: an oval, a flat bar, a tall smear, and light ones on dark.
    @Test func aSaturatedBandAtACornerIsNeverPainted() {
        for flip in [false, true] {
            func g(_ v: @escaping (Int, Int) -> Double) -> GrayImage { gray(400, 300) { x, y in flip ? 255 - v(x, y) : v(x, y) } }
            for (rx, ry) in [(30.0, 25.0), (60, 20), (150, 12), (200, 7), (300, 5), (25, 90), (100, 60)] {
                #expect(painted(g { x, y in
                    let a = Double(x) / rx, b = Double(299 - y) / ry
                    return a * a + b * b < 1 ? 0 : 205 + 6 * noise(x, y)
                }) == 0, "oval \(rx) x \(ry)")
                #expect(painted(g { x, y in   // soft edges, its middle cut flat by saturation
                    let a = Double(x) / rx, b = Double(299 - y) / ry
                    return 205 - 500 * exp(-(a * a + b * b)) + 6 * noise(x, y)
                }) == 0, "soft \(rx) x \(ry)")
            }
            #expect(painted(g { x, y in y >= 280 ? 0 : 205 + 6 * noise(x, y) }) == 0, "a bar across the whole edge")
            #expect(painted(g { x, y in x < 40 && y >= 270 ? 0 : 205 + 6 * noise(x, y) }) == 0, "a square")
        }
    }

    @Test func aCornerOfUnevenBackgroundClippedToWhiteIsNeverPainted() {
        let round = gray(500, 400) { x, y in 300 - 0.22 * hypot(Double(x), Double(y)) + 3 * noise(x, y) }
        #expect(painted(round) == 0)
        let flat = gray(500, 400) { x, y in 290 - 0.12 * Double(x) - 0.2 * Double(y) }   // a straight edge, but no step
        #expect(painted(flat) == 0)
    }

    /// A membrane on an empty scanner bed: the bed is part of the scan, so it is never painted, but detection and the Auto range work
    /// from the membrane alone. A saturated band that holds a corner is still a band to them.
    @Test(arguments: [false, true]) func theEmptyBedAroundAMembraneIsShownButNotTakenForGel(dark: Bool) throws {
        // bright bands on a membrane at about 100, the bed at 0; or all of it the other way round
        func v(_ x: Int, _ y: Int) -> Double {
            let edge = 90 + 12 * sin(Double(y) / 23) + 5 * sin(Double(y) / 7), top = 60 + 9 * sin(Double(x) / 31)
            if Double(x) < edge || Double(x) > 500 + edge / 2 || Double(y) < top { return 0 }
            let dx = Double((x - 100) % 70) - 35, dy = Double(y) - 200
            return 100 + 0.6 * noise(x, y) + 90 * exp(-dx * dx / 300 - dy * dy / 40)
        }
        let g = gray(600, 400) { x, y in dark ? 255 - v(x, y) : v(x, y) }
        let source = try SourceImage(data: file(g, type: .png))
        var p = GelProject(image: ""); p.strict = false
        let w = WorkingImage(source: source, project: p)
        #expect(painted(source.gray) == 0)
        let auto = w.gelStats(crop: PixelRect(x0: 0, y0: 0, x1: 600, y1: 400)).auto
        if dark { #expect(auto.upperBound < 165.0 / 255 && abs(w.background * 255 - 155) < 2) }
        else { #expect(auto.lowerBound > 90.0 / 255 && abs(w.background * 255 - 100) < 2) }
        #expect(w.measured[3, 3] == source.gray[3, 3])   // measured, and drawn, as scanned
        let map = w.darkness(bandsDark: dark)
        #expect(map[3, 3] == 0 && map[597, 200] == 0)

        // the same bed with the bands on its side of the background: flat, but it may be a saturated band, so it stays visible
        #expect(w.darkness(bandsDark: !dark)[3, 3] > 50)
    }

    @Test func aBandAtACornerIsMeasuredInFullAndAWedgeIsLeftOut() throws {
        // six equal saturated bands, the first over the bottom left corner pixel
        let g = gray(480, 140) { x, y in
            let dx = Double((x + 10) % 80) - 25, dy = Double(y) - 128
            return 220 - 900 * exp(-dx * dx / 600 - dy * dy / 200)
        }
        #expect(g[0, 139] == 0)
        let w = WorkingImage(source: try SourceImage(data: file(g)), project: GelProject(image: "x", strict: false))
        #expect(!w.padding.contains(true))
        let m = GelOps.measure(PixelRect(x0: 0, y0: 100, x1: 60, y1: 140), in: w, bandsDark: true, settings: Measurements())
        #expect(m.area == 60 * 40 && m.saturated > 300)

        let r = gel().rotated(degrees: 5, fill: 1), t = gray(600, 400) { Double(r[$0, $1]) * 255 }
        let wt = WorkingImage(source: try SourceImage(data: file(t)), project: GelProject(image: "x"))
        let left = GelOps.measure(PixelRect(x0: 0, y0: 0, x1: 100, y1: 30), in: wt, bandsDark: true, settings: Measurements())
        #expect(left.area < 100 * 30)
    }
}

@Suite struct AuditLeaningLanes {
    static let lean = 40.0
    /// Six lanes 40 px apart, leaning 40 px over 400 rows, a band in each at row 340 of a height that tells the lanes apart.
    static func picture() -> GrayImage {
        gray(420, 400) { x, y in
            var v = 220.0
            for i in 0..<6 {
                let c = 60 + 40 * Double(i) + lean * Double(y) / 400, row = 320 + 6 * Double(i)
                if abs(Double(x) - c) < 13, abs(Double(y) - row) < 4 { v = 40 }
            }
            return v
        }
    }
    static func project() -> GelProject {
        var p = GelProject(image: "a.png")
        p.lanes = Lanes(dividers: (0..<7).map { LaneDivider(xTop: 40 + 40 * Double($0), xBottom: 40 + 40 * Double($0) + lean, dotY: 30) }, outerLanes: false)
        p.syncLaneCenters(imageWidth: 420, imageHeight: 400)
        return p
    }
    static func box(_ i: Int) -> PixelRect {
        let c = (60 + 40 * Double(i) + lean * 335 / 400).rounded()
        return PixelRect(x0: c - 12, y0: 312 + 6 * Double(i), x1: c + 12, y1: 328 + 6 * Double(i))
    }

    @Test func aBoxGetsTheLaneAtItsOwnRow() {
        let p = Self.project()
        #expect((0..<6).map { GelOps.lane(p, ofBox: BandBox(rect: Self.box($0)), width: 420, height: 400) } == [1, 2, 3, 4, 5, 6])
    }

    @Test func measuringFindingAndSnappingFollowTheLane() throws {
        var p = Self.project()
        let w = WorkingImage(source: try SourceImage(data: file(Self.picture())), project: p), dark = w.darkness(bandsDark: true)
        for i in 0..<6 {
            let row = 320 + 6 * Double(i)
            let found = GelOps.measureLane(p, w, lane: i + 1)
            #expect(found.count == 1 && abs((found.first?.y ?? 0) - row) <= 1, "lane \(i + 1): \(found.map(\.y)), true \(row)")
            let col = try #require(GelOps.laneColumns(p, strip: nil, lane: i + 1, atY: row, width: 420, height: 400))
            #expect(abs(col.x - (60 + 40 * Double(i) + Self.lean * row / 400)) < 0.5)
            let snapped = try #require(Detect.snapBand(in: dark, x: col.x, y: row + 5, laneWidth: col.width))
            #expect(abs(snapped - row) <= 1)
        }
        let r = GelOps.findLadderBands(&p, dark: dark, strip: nil, lane: 3, sizes: [100], rows: 0...400, gelCenterX: 210)
        #expect(r?.found == 1 && abs((p.ladder?.bands.first?.y ?? 0) - 332) <= 1)
    }

    @Test func aLinkedGelLeansAlikeAndAnotherGelRunsStraight() throws {
        var pkg = try GelPackage.create(imageData: file(Self.picture()), imageName: "S_700.png")
        pkg.project.lanes = Self.project().lanes
        let first = Self.picture()
        try pkg.addStrip(imageData: file(gray(420, 400) { Double(first[$0, $1]) * 200 }), imageName: "S_800.png")
        #expect(pkg.project.linkGroup(of: 1)?.members.contains(nil) == true)
        let there = (0..<6).map { GelOps.lane(pkg.project, ofBox: BandBox(rect: Self.box($0), strip: 1), width: 420, height: 400) }
        #expect(there == [1, 2, 3, 4, 5, 6])
        // a gel of its own says nothing of a lean: its lanes are where Auto-align puts them, as before
        pkg.project.strips[0].sameScanAs = nil; pkg.project.sameScanAs = nil
        let at = try #require(GelOps.laneX(pkg.project, lane: 3, strip: 1))
        let r = PixelRect(x0: at - 5, y0: 330, x1: at + 5, y1: 340)
        #expect(GelOps.lane(pkg.project, ofBox: BandBox(rect: r, strip: 1), width: 420, height: 400) == 3)
    }

    @Test func centersWithoutDividersWorkAsBefore() {
        var p = GelProject(image: "a.png")
        p.lanes = Lanes(centers: [60, 100, 140], width: 34)
        func lane(_ x: Double) -> Int? { GelOps.lane(p, ofBox: BandBox(rect: PixelRect(x0: x - 2, y0: 300, x1: x + 2, y1: 310)), width: 420, height: 400) }
        #expect(lane(100) == 2 && lane(117) == 2 && lane(119) == nil && lane(123) == 3)
        #expect(GelOps.laneLine(p, strip: nil, lane: 2, width: 420, height: 400) == .init(x: 100, lean: 0, width: 34))
    }
}

@Suite struct AuditText {
    @Test func aNullInAnyTextOpensAgainAndIsGone() throws {
        let img = file(gel(100, 80))
        var pkg = try GelPackage.create(imageData: img, imageName: "a.png")
        pkg.project.title = "a\u{0}b"
        pkg.project.rows = [LabelRow(type: .lanes, name: "r\u{1}", labels: ["one\u{B}two", "x\u{2028}y", "tab\there\nline"]),
                            LabelRow(type: .groups, groups: [LabelGroup(text: "g\u{0}", lanes: [1])])]
        pkg.project.annotations = [BandAnnotation(y: 10, text: "n\u{0}ame")]
        pkg.project.style.font = "Ari\u{0}al"
        pkg.project.ladder = Ladder(name: "l\u{0}", unit: "k\u{0}Da", bands: [])
        pkg.project.figureName = "f\u{0}"
        let back = try GelPackage(fileWrapper: pkg.fileWrapper()).project
        #expect(back.title == "ab" && back.rows[0].name == "r" && back.rows[0].labels == ["one\ntwo", "x\ny", "tab\there\nline"])
        #expect(back.rows[1].groups[0].text == "g" && back.annotations[0].text == "name" && back.style.font == "Arial")
        #expect(back.ladder?.unit == "kDa" && back.ladder?.name == "l" && back.figureName == "f")
    }

    @Test func damagedBytesAndJSON5AreTakenAsBefore() throws {
        #expect(throws: (any Error).self) { try CheckedJSON.decode(GelProject.self, from: Data([0x7B, 0x22, 0xFF, 0x22, 0x7D])) }
        #expect(throws: (any Error).self) { try CheckedJSON.decode(GelProject.self, from: Data("{\"title\": \"a\0\"}".utf8)) }
        let five = try CheckedJSON.decode(GelProject.self, from: Data("{image: 'a.png', /* hand made */ rotate_deg: NaN,}".utf8))
        #expect(five.image == "a.png" && five.rotateDeg == 0)
        #expect(try CheckedJSON.decode(GelProject.self, from: Data([0xEF, 0xBB, 0xBF] + Array("{\"image\": \"a.png\"}".utf8))).image == "a.png")
    }

    @Test func anSVGWithControlCharactersIsWellFormed() throws {
        var p = GelProject(image: "a.png", title: "t\u{1}\u{FFFF}<b>")
        p.lanes = Lanes(centers: [50], width: 40)
        p.rows = [LabelRow(type: .lanes, labels: ["a\u{B}b\u{0}"])]
        let f = StackedFigure(project: p, main: WorkingImage(source: try SourceImage(data: file(gel(100, 80))), project: p), strips: [])
        let svg = FigureRenderer.svg(f.layout, gel: nil, info: ExportInfo(title: "t\u{1}", description: "d\u{B}"))
        #expect(XMLParser(data: Data(svg.utf8)).parse() && svg.contains("&lt;b&gt;"))
    }

    @Test func unknownKeysSurviveAndOthersAddNothing() throws {
        let img = file(gel(100, 80))
        var pkg = try GelPackage.create(imageData: img, imageName: "a.png")
        try pkg.addStrip(imageData: img, imageName: "b.png")
        let plain = try GelProject.encoder().encode(pkg.project)
        #expect(try GelProject.encoder().encode(CheckedJSON.decode(GelProject.self, from: plain)) == plain)
        var o = try #require(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        o["later"] = ["list": [1, 2.5, "x", NSNull(), true], "n": 7] as [String: Any]
        var s = try #require(o["strips"] as? [[String: Any]])
        s[0]["later_too"] = "kept"
        o["strips"] = s
        let p = try CheckedJSON.decode(GelProject.self, from: JSONSerialization.data(withJSONObject: o))
        #expect(p.strips[0].extra == ["later_too": .string("kept")])
        let out = try GelProject.encoder().encode(p)
        #expect(NSDictionary(dictionary: try #require(JSONSerialization.jsonObject(with: out) as? [String: Any])).isEqual(to: o))
        #expect(try GelProject.encoder().encode(CheckedJSON.decode(GelProject.self, from: out)) == out)
    }

    @Test func aReservedImageNameIsRefused() throws {
        let img = FileWrapper(regularFileWithContents: file(gel(100, 80)))
        for name in ["project.json", "figures.json", "Figure-2.json"] {
            let json = FileWrapper(regularFileWithContents: Data("{\"image\": \"\(name)\"}".utf8))
            var files = [name: img]
            if name != "figures.json" { files["project.json"] = json }
            #expect(throws: (any Error).self) { try GelPackage(fileWrapper: FileWrapper(directoryWithFileWrappers: files)) }
            #expect(throws: (any Error).self) { try GelPackage.refuseReservedNames(GelProject(image: name)) }
        }
    }
}

@Suite struct AuditOverlay {
    /// Lane 1 has a band in both scans, lane 2 only in the red one, lane 3 only in the green one.
    static func scan(dark: Bool, lanes: Set<Int>) -> Data {
        file(gray(300, 100) { x, y in
            let band = lanes.contains(x / 100) && abs(x % 100 - 50) < 25 && abs(y - 50) < 8
            return dark ? (band ? 20 : 250) : (band ? 235 : 5)
        })
    }
    static func colors(redDark: Bool, greenDark: Bool) throws -> (package: GelPackage, both: [UInt8], red: [UInt8], green: [UInt8], none: [UInt8]) {
        var pkg = try GelPackage.create(imageData: scan(dark: redDark, lanes: [0, 1]), imageName: "M_a.png")
        try pkg.addStrip(imageData: scan(dark: greenDark, lanes: [0, 2]), imageName: "M_b.png")
        let k = try pkg.addOverlay(red: nil, green: 1)
        let q = pkg.project.stripProject(k), w = WorkingImage(source: try pkg.decodeStrip(k), project: q)
        let img = try #require(w.figureImage(project: q)), data = try #require(img.dataProvider?.data as Data?)
        func at(_ x: Int, _ y: Int) -> [UInt8] { (0..<3).map { data[y * img.bytesPerRow + x * 4 + $0] } }
        return (pkg, at(50, 50), at(150, 50), at(250, 50), at(100, 10))
    }

    @Test func bandsAreBrightInTheirColourWhicheverWayTheScansAre() throws {
        for (r, g) in [(true, true), (true, false), (false, true), (false, false)] {
            let c = try Self.colors(redDark: r, greenDark: g)
            #expect(c.both[0] > 200 && c.both[1] > 200 && c.both[2] == 0, "both: \(c.both)")
            #expect(c.red[0] > 200 && c.red[1] < 40 && c.red[2] == 0, "red only: \(c.red)")
            #expect(c.green[0] < 40 && c.green[1] > 200 && c.green[2] == 0, "green only: \(c.green)")
            #expect(c.none.allSatisfy { $0 < 40 })
            #expect((c.package.project.overlayNote(strip: 2) != nil) == (r || g))
            // the file keeps the levels, and the setting comes back from the project file
            let rgb = try #require(RGB16.from(cgImage: c.package.decodeStrip(2).cgImage))
            #expect(Int(rgb.data.bytes.load(fromByteOffset: (50 * 300 + 150) * 8, as: UInt16.self)) == (r ? 20 : 235) * 257)
            let back = try GelPackage(fileWrapper: c.package.fileWrapper()).project
            #expect(back == c.package.project && back.strips[1].display.channels.red?.invert == r)
        }
    }

    @Test func anOlderOverlayIsReadWithoutInversion() throws {
        let l = try JSONDecoder().decode(ChannelLevels.self, from: Data("{\"black\": 0, \"white\": 1}".utf8))
        let text = String(decoding: try GelProject.encoder().encode(l), as: UTF8.self)
        #expect(!l.invert && !text.contains("invert"))
    }
}

@Suite struct AuditGeometry {
    @Test func aKeptGelBesideAResizedOneKeepsEveryPixel() throws {
        for scale in [1.37, 0.83, 1.5, 1] {
            let kept = gray(151, 120) { x, y in Double((x * 37 + y * 91) % 256) }
            var pkg = try GelPackage.create(imageData: file(gel(200, 120)), imageName: "a.png")
            try pkg.addStrip(imageData: file(gel(211, 140)), imageName: "b.png")
            try pkg.addStrip(imageData: file(kept), imageName: "c.png")
            pkg.project.strict = false
            GelOps.setArrangement(&pkg.project, .sideBySide)
            pkg.project.strips[0].scale = scale
            pkg.project.strips[1].strict = true
            let p = pkg.project
            let main = WorkingImage(source: try pkg.decodeMain(), project: p)
            let strips = try (1...2).map { WorkingImage(source: try pkg.decodeStrip($0), project: p.stripProject($0)) }
            let stack = StackGeometry(project: p, mainWidth: 200, mainHeight: 120, stripSizes: strips.map { ($0.width, $0.height) })
            let img = try #require(StripStack.figureImage(main: main, strips: strips, project: p, stack: stack))
            let data = try #require(img.dataProvider?.data as Data?), bpp = img.bitsPerPixel / 8
            let x0 = Int(stack.pieces[2].left), y0 = Int(stack.pieces[2].top - stack.crop.y0)
            var off = 0
            for y in 0..<120 { for x in 0..<151 where data[(y0 + y) * img.bytesPerRow + (x0 + x) * bpp] != UInt8((x * 37 + y * 91) % 256) { off += 1 } }
            #expect(off == 0 && stack.pieces[2].left == Double(x0), "scale \(scale): \(off) pixels moved")
            // without a kept gel after it, the resized gel keeps its exact width
            var q = p
            q.strips[1].strict = false
            let free = StackGeometry(project: q, mainWidth: 200, mainHeight: 120, stripSizes: strips.map { ($0.width, $0.height) })
            #expect(abs(free.pieces[1].right - free.pieces[1].left - 211 / scale) < 1e-9)
        }
    }

    @Test func centersWithoutDividersAreMirroredWithTheGel() throws {
        var p = GelProject(image: "a.png")
        p.lanes = Lanes(centers: [60, 120, 180], width: 40)
        p.strips = [GelStrip(image: "b.png")]
        p.strips[0].lanes = p.lanes
        for k in [nil, 1] as [Int?] {
            GelOps.flip(&p, strip: k, leftRight: true, width: 400, height: 200)
            #expect(p.lanes(ofGel: k).centers == [219, 279, 339])
            GelOps.flip(&p, strip: k, leftRight: false, width: 400, height: 200)
            #expect(p.lanes(ofGel: k).centers == [219, 279, 339])
            GelOps.turn(&p, strip: k, by: 2, width: 400, height: 200)
            #expect(p.lanes(ofGel: k).centers == [60, 120, 180])
        }
    }

    /// Each tag's file opens looking as ImageIO's own thumbnail (what Preview shows) does.
    @Test(arguments: 1...8) func anOrientationTagIsFollowed(tag: Int) throws {
        let g = gray(64, 48) { x, y in x < 20 && y < 12 ? 0 : x < 20 ? 90 : 220 }
        let data = file(g, type: .tiff, props: [kCGImagePropertyOrientation: tag])
        let pkg = try GelPackage.create(imageData: data, imageName: "a.tif")
        #expect((tag == 1) == (pkg.project.turn == 0 && pkg.project.flip == .none))
        #expect(GelPackage.openingNotes(for: data).count == (tag == 1 ? 0 : 1))
        let w = WorkingImage(source: try pkg.decodeMain(), project: pkg.project)
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let shown = try #require(CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary))
        let want = try GrayImage.from(cgImage: shown)
        #expect(want.width == w.width && want.height == w.height)
        #expect(zip(want.pixels, w.source.gray.pixels).allSatisfy { abs($0 - $1) < 0.1 })
        var other = try GelPackage.create(imageData: file(gel(100, 80)), imageName: "m.png")
        try other.addStrip(imageData: data, imageName: "a.tif")
        #expect(other.project.strips[0].turn == pkg.project.turn && other.project.strips[0].flip == pkg.project.flip)
    }

    @Test func pagesHugeImagesAndCropsAreSaid() throws {
        let two = file(gel(100, 80), type: .tiff, pages: 3)
        #expect(GelPackage.openingNotes(for: two).first?.contains("3 images") == true)
        #expect(GelPackage.openingNotes(for: file(gel(100, 80))).isEmpty)
        // 20000 x 13000 pixels of one bit each
        let bits = Data(repeating: 255, count: 2500 * 13000)
        let big = try #require(CGImage(width: 20000, height: 13000, bitsPerComponent: 1, bitsPerPixel: 1, bytesPerRow: 2500,
                                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [], provider: CGDataProvider(data: bits as CFData)!,
                                       decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, big, nil)
        #expect(CGImageDestinationFinalize(dest))
        let huge = out as Data
        #expect { try SourceImage(data: huge) } throws: { "\($0.localizedDescription)".contains("250 megapixels") }

        #expect(GelOps.checkedCrop(PixelRect(x0: 500, y0: 500, x1: 900, y1: 900), width: 300, height: 200).crop == nil)
        let part = GelOps.checkedCrop(PixelRect(x0: 100, y0: 50, x1: 900, y1: 150), width: 300, height: 200)
        #expect(part.crop == PixelRect(x0: 100, y0: 50, x1: 300, y1: 150) && part.note != nil)
        #expect(GelOps.checkedCrop(PixelRect(x0: 0, y0: 0, x1: 300, y1: 200), width: 300, height: 200).note == nil)
    }

    @Test func namesCarriedByASchemeStayInsideAndAreCounted() {
        var from = GelProject(image: "a.png")
        from.annotations = [BandAnnotation(y: 250, text: "A"), BandAnnotation(y: 40, y2: 300, text: "B", marker: .bracket)]
        from.lanes = Lanes(centers: [50], width: 40)
        var to = GelProject(image: "b.png")
        #expect(LabelScheme(from: from, positions: false).apply(to: &to, imageWidth: 300, imageHeight: 200) == 2)
        #expect(to.annotations.map(\.y) == [200, 40] && to.annotations[1].y2 == 200)
        #expect(LabelScheme(from: from, positions: true).apply(to: &to, imageWidth: 300, imageHeight: 400) == 0)
        #expect(LabelScheme.carriedNote(0) == nil && LabelScheme.carriedNote(2)?.hasPrefix("2 band names") == true)
    }

    @Test func aSeeThroughImageIsBlendedInTheSVGAndAnOpaqueOneIsNot() throws {
        func picture(alpha: Double) throws -> CGImage {
            let ctx = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: alpha))
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
            return try #require(ctx.makeImage())
        }
        let opaque = try picture(alpha: 1), clear = try picture(alpha: 0.5)
        #expect(FigureRenderer.onWhite(opaque) === opaque)
        let flat = FigureRenderer.onWhite(clear), d = try #require(flat.dataProvider?.data as Data?)
        #expect(flat.alphaInfo == .noneSkipLast)
        // as the PNG export draws it: half of the colour, half white
        let o = try #require(opaque.dataProvider?.data as Data?)
        for c in 0..<3 { #expect(abs(Int(d[c]) - (Int(o[c]) + 255) / 2) <= 2, "\(Array(o[0..<4])) became \(Array(d[0..<4]))") }
    }

    @Test func anotherLadderLeavesNoOldSizeOnAHiddenTick() throws {
        let all = LadderLibrary.all(), a = try #require(all.first), b = try #require(all.first { $0.unit != a.unit })
        var p = GelProject(image: "a.png")
        p.ladder = Ladder(name: a.displayName, unit: a.unit, sizes: a.sizes, bands: [LadderBand(y: 50, size: 100), LadderBand(y: 180, size: 25)])
        p.crop = PixelRect(x0: 0, y0: 0, x1: 100, y1: 100)
        var same = p
        GelOps.applyPreset(&same, a)
        #expect(same.ladder?.bands[1].size == 25)
        GelOps.applyPreset(&p, b)
        #expect(p.ladder?.bands[1].size == nil && p.ladder?.bands[0].size == b.sizes.first)
    }
}
