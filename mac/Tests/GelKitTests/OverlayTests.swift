import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import GelKit

// Two gray scans of one membrane (a 700 and an 800 channel) made into a colour overlay gel, and colour gels with a display range
// for each channel. Every image here is made in code.

/// A 16-bit gray PNG (or an 8-bit one with `eight`) of `value(x, y)`.
private func grayScan(width: Int, height: Int, eight: Bool = false, _ value: (Int, Int) -> Int) -> Data {
    let n = eight ? 1 : 2
    var px = [UInt8](repeating: 0, count: width * height * n)
    for y in 0..<height { for x in 0..<width {
        let v = value(x, y)
        if eight { px[y * width + x] = UInt8(v) } else {
            px[(y * width + x) * 2] = UInt8(v >> 8); px[(y * width + x) * 2 + 1] = UInt8(v & 255)   // big-endian
        }
    } }
    let img = CGImage(width: width, height: height, bitsPerComponent: 8 * n, bitsPerPixel: 8 * n, bytesPerRow: width * n,
                      space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!,
                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | (eight ? 0 : CGBitmapInfo.byteOrder16Big.rawValue)),
                      provider: CGDataProvider(data: Data(px) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    return pngData(img)
}

/// An 8-bit sRGB PNG, every pixel the same colour.
private func colorScan(width: Int, height: Int) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return pngData(ctx.makeImage()!)
}

/// The 700 channel: bright (up to about 23000) with texture. The 800 channel: faint (a few hundred).
private func scan700(_ w: Int = 120, _ h: Int = 80) -> Data { grayScan(width: w, height: h) { x, y in 6 + (x * 191 + y * 97) % 23400 } }
private func scan800(_ w: Int = 120, _ h: Int = 80) -> Data { grayScan(width: w, height: h) { x, y in 4 + (x * 13 + y * 7) % 365 } }

/// A project with `S_700.png` as the gel with the lanes and `S_800.png` as gel 2 (strip 1).
private func pair() throws -> GelPackage {
    var pkg = try GelPackage.create(imageData: scan700(), imageName: "S_700.png")
    try pkg.addStrip(imageData: scan800(), imageName: "S_800.png")
    return pkg
}

private func sha(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }

/// The 16-bit R, G, B of every pixel of a colour image, read as `RGB16` holds them.
private func rgbLevels(_ s: SourceImage) throws -> [[UInt16]] {
    let rgb = try #require(RGB16.from(cgImage: s.cgImage))
    let n = rgb.width * rgb.height
    let p = rgb.data.bytes.bindMemory(to: UInt16.self, capacity: n * 4)
    return (0..<3).map { c in (0..<n).map { p[$0 * 4 + c] } }
}

private func failure(_ body: () throws -> Void) -> String? { do { try body(); return nil } catch { return error.localizedDescription } }

@Suite struct OverlayFile {
    /// The input the Python version checks its bytes against: 3 x 2 pixels, rows top to bottom.
    static let red: [UInt16] = [0, 1, 256, 65535, 23424, 6]
    static let green: [UInt16] = [4, 369, 0, 65535, 1000, 2]

    @Test func theTIFFBytesAreFixedAndPinned() throws {
        let d = OverlayTIFF.data(red: Self.red, green: Self.green, width: 3, height: 2)
        #expect(d.count == 140 + 3 * 2 * 6)
        #expect(Array(d[0..<8]) == [0x49, 0x49, 0x2A, 0, 8, 0, 0, 0])
        #expect(Array(d[8..<10]) == [10, 0])
        // the first entry (ImageWidth LONG 1 3), BitsPerSample's (SHORT 3 at 134) and Compression's (SHORT 1 = 1, padded)
        #expect(Array(d[10..<22]) == [0, 1, 4, 0, 1, 0, 0, 0, 3, 0, 0, 0])
        #expect(Array(d[34..<46]) == [2, 1, 3, 0, 3, 0, 0, 0, 134, 0, 0, 0])
        #expect(Array(d[46..<58]) == [3, 1, 3, 0, 1, 0, 0, 0, 1, 0, 0, 0])
        #expect(Array(d[130..<140]) == [0, 0, 0, 0, 16, 0, 16, 0, 16, 0])
        #expect(Array(d[140..<152]) == [0, 0, 4, 0, 0, 0, 1, 0, 0x71, 1, 0, 0])   // (0, 4, 0), (1, 369, 0)
        #expect(sha(d) == "9ac3dc48eb512dad845105b254b93ea1fa17f9c4e92bf2257170a18798e8e356")
    }

    @Test func itReadsBackAs16BitRGBWithTheSameLevels() throws {
        let w = 37, h = 11
        let red = (0..<(w * h)).map { UInt16(truncatingIfNeeded: [0, 1, 2, 255, 256, 257, 32767, 32768, 65534, 65535][$0 % 10] &+ UInt16($0 / 10)) }
        let green = (0..<(w * h)).map { UInt16(truncatingIfNeeded: $0 * 4099 + 3) }
        let s = try SourceImage(data: OverlayTIFF.data(red: red, green: green, width: w, height: h))
        #expect(s.isColor && s.bitsPerComponent == 16 && s.width == w && s.height == h && s.colorStorage == "16-bit RGB")
        let back = try rgbLevels(s)
        #expect(back[0] == red && back[1] == green && back[2] == [UInt16](repeating: 0, count: w * h))
        // and the same after a turn and a flip, which move the decoded pixels without redrawing them
        let turned = try rgbLevels(s.turned(2).flipped(.both))
        #expect(turned[0] == red && turned[1] == green)
    }

    @Test func levelsAreOnThe16BitScale() throws {
        let eight = try SourceImage(data: grayScan(width: 16, height: 16, eight: true) { x, y in (x * 16 + y) % 256 })
        let want: [UInt16] = (0..<256).map { (i: Int) -> UInt16 in
            let v: Int = (i % 16) * 16 + i / 16
            return UInt16(v * 257)
        }
        #expect(OverlayTIFF.levels(eight) == want)
        let sixteen = try SourceImage(data: grayScan(width: 256, height: 256) { x, y in y * 256 + x })
        #expect(OverlayTIFF.levels(sixteen) == (0...65535).map { UInt16($0) })   // every level as itself
    }

    @Test func theNameComesFromTheTwoFiles() {
        #expect(OverlayTIFF.name(red: "X_700.TIF", green: "X_800.TIF") == "X_700+800.tif")
        #expect(OverlayTIFF.name(red: "X_800.TIF", green: "X_700.TIF") == "X_800+700.tif")
        #expect(OverlayTIFF.name(red: "X_700.tif", green: "X_710.tif") == "X_700+710.tif")   // a number isn't split
        #expect(OverlayTIFF.name(red: "blotA.png", green: "blotB.png") == "blotA+B.tif")
        #expect(OverlayTIFF.name(red: "a.png", green: "b.png") == "overlay.tif")
        #expect(OverlayTIFF.name(red: "X.tif", green: "X_2.tif") == "overlay.tif")
        #expect(OverlayTIFF.name(red: "X.tif", green: "X.png") == "overlay.tif")
    }
}

@Suite struct ChannelLevelsDisplay {
    /// A colour gel of known levels: R, G, B for pixels 0 and 1.
    private func colorGel() throws -> (GelProject, WorkingImage) {
        let d = OverlayTIFF.data(red: [400, 65535, 0, 0], green: [1500, 0, 0, 0], width: 2, height: 2)
        var p = try GelPackage.create(imageData: d, imageName: "c.tif").project
        p.strict = false
        p.display = DisplaySettings(black: 0, white: 1)
        return (p, WorkingImage(source: try SourceImage(data: d), project: p))
    }

    @Test func eachChannelGoesThroughItsOwnRange() throws {
        var (p, w) = try colorGel()
        p.display.channels = DisplayChannels(red: ChannelLevels(black: 0, white: 1000.0 / 65535), green: ChannelLevels(black: 1000.0 / 65535, white: 3000.0 / 65535))
        let fig = try #require(w.figureImage(project: p))
        let px = RawPixels(fig).region(x: 0, y: 0, w: 2, h: 1, channels: 3)
        // red 400 of 0...1000 -> 102; green 1500 of 1000...3000 -> 63.75 -> 64; blue 0 through the shared 0...1 -> 0
        #expect(px == [102, 64, 0, 255, 0, 0])
        let view = try #require(w.viewImage(project: p, enhance: false))
        #expect(RawPixels(view).region(x: 0, y: 0, w: 2, h: 1, channels: 3) == px)
        // gamma and invert stay shared
        p.display.invert = true
        #expect(RawPixels(try #require(w.figureImage(project: p))).region(x: 0, y: 0, w: 1, h: 1, channels: 3) == [153, 191, 255])
    }

    @Test func withoutChannelRangesNothingChanges() throws {
        var (p, w) = try colorGel()
        p.display.black = 0.002; p.display.white = 0.5; p.display.gamma = 1.3
        let t = p.display.channelTables()
        let shared = p.display.lookupTable()
        #expect(t.red == shared && t.green == shared && t.blue == shared)
        let px = RawPixels(try #require(w.figureImage(project: p))).region(x: 0, y: 0, w: 2, h: 2, channels: 3)
        let levels: [UInt16] = [400, 1500, 0, 65535, 0, 0, 0, 0, 0, 0, 0, 0]
        #expect(px == levels.map { UInt16(shared[Int($0)]) })
        // a gray gel ignores channel ranges
        let gray = try SourceImage(data: scan800(20, 10)).gray
        var d = DisplaySettings(black: 0, white: 0.01)
        let before = RawPixels(try #require(gray.cgImage(display: d))).data
        d.channels = DisplayChannels(red: ChannelLevels(black: 0.5, white: 0.6))
        #expect(RawPixels(try #require(gray.cgImage(display: d))).data == before)
    }

    @Test func aChannelRangeIsAChange() {
        var d = DisplaySettings()
        #expect(d.isIdentity)
        d.channels.green = ChannelLevels(black: 0, white: 1)
        #expect(!d.isIdentity)
    }

    @Test func channelsAreStoredOnlyWhenThereAreSome() throws {
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DisplaySettings(black: 0.1, white: 0.7))) as! [String: Any]
        #expect(Set(plain.keys) == ["black", "white", "gamma", "invert", "bands_dark"])
        var d = DisplaySettings(black: 0.1, white: 0.7)
        d.channels = DisplayChannels(red: ChannelLevels(black: 0.0001, white: 0.36), green: ChannelLevels(black: 0.00006, white: 0.0056))
        let data = try GelProject.encoder().encode(d)
        let obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let ch = try #require(obj["channels"] as? [String: Any])
        #expect(Set(ch.keys) == ["red", "green"])
        #expect(try GelProject.decoder().decode(DisplaySettings.self, from: data) == d)
    }

    @Test func oddChannelEntriesAreLeftOutNotRefused() throws {
        func load(_ channels: String) throws -> DisplayChannels {
            let json = #"{"image": "a.png", "display": {"black": 0, "white": 1, "channels": \#(channels)}}"#
            return try GelProject.decoder().decode(GelProject.self, from: Data(json.utf8)).display.channels
        }
        #expect(try load(#""loud""#).isEmpty)
        #expect(try load("[1, 2]").isEmpty)
        let some = try load(#"{"red": {"black": "x", "white": 1}, "green": {"black": 0.1, "white": 0.2}, "blue": {"white": 1}, "alpha": 3}"#)
        #expect(some == DisplayChannels(green: ChannelLevels(black: 0.1, white: 0.2)))
        let wild = try load(#"{"red": {"black": NaN, "white": 1}, "green": {"black": -1e300, "white": 1e300}}"#)   // put right on load
        #expect(wild == DisplayChannels(green: ChannelLevels(black: -10, white: 10)))
    }
}

@Suite struct OverlayGel {
    @Test func itIsWrittenIntoTheProjectAndRecordsItsSources() throws {
        var pkg = try pair()
        pkg.project.display.black = 0.0001; pkg.project.display.white = 0.36
        pkg.project.strips[0].display.black = 0.00006; pkg.project.strips[0].display.white = 0.0056
        pkg.project.strips[0].display.bandsDark = false
        let k = try pkg.addOverlay(red: nil, green: 1)
        #expect(k == 2)
        let s = pkg.project.strips[1]
        #expect(s.image == "S_700+800.tif" && s.strict == false)
        let file = try #require(pkg.stripData(2))
        #expect(s.imageSHA256 == sha(file))
        let main = try pkg.decodeMain(), other = try pkg.decodeStrip(1)
        #expect(file == OverlayTIFF.data(red: OverlayTIFF.levels(main), green: OverlayTIFF.levels(other), width: 120, height: 80))
        #expect(s.overlay == OverlaySource(red: "S_700.png", green: "S_800.png", redSHA256: sha(pkg.imageData), greenSHA256: sha(pkg.stripData(1)!)))
        // the red gel's polarity, nothing inverted, and each channel with its gel's range
        #expect(s.display.bandsDark == true && !s.display.invert && s.display.gamma == 1 && s.display.black == 0 && s.display.white == 1)
        #expect(s.display.channels == DisplayChannels(red: ChannelLevels(black: 0.0001, white: 0.36), green: ChannelLevels(black: 0.00006, white: 0.0056)))
        // a second one gets a name of its own
        #expect(pkg.project.strips[try pkg.addOverlay(red: 1, green: nil) - 1].image == "S_800+700.tif")
        #expect(try pkg.addOverlay(red: nil, green: 1) == 4 && pkg.project.strips[3].image == "S_700+800_1.tif")
    }

    @Test func itSurvivesSavingAndTheSourcesGoingAway() throws {
        var pkg = try pair()
        try pkg.addOverlay(red: nil, green: 1)
        let dir = tempFolder("overlay").appendingPathExtension("gelscribe")
        defer { try? FileManager.default.removeItem(at: dir) }
        try pkg.write(to: dir)
        var back = try GelPackage.read(from: dir)
        #expect(back.project == pkg.project && back.project.strips[1].overlay != nil)
        #expect(back.stripIntact(2) == true)
        // the scans it was made from taken out and the rest moved: the overlay is an ordinary gel with its own file
        back.removeStrip(1)
        GelOps.reorder(&back.project, [1, 0])
        let w = WorkingImage(source: try back.decodeMain(), project: back.project)
        let fig = StackedFigure(project: back.project, main: w, strips: try StackedFigure.stripImages(back))
        #expect(fig.unreadableGel == nil && fig.gel != nil)
        #expect(fig.info().description.contains("Gel 1 was made by GelScribe from S_700.png (red) and S_800.png (green)"))
    }

    @Test func anOrdinaryProjectHasNeitherKey() throws {
        let pkg = try pair()
        let json = String(decoding: try GelProject.encoder().encode(pkg.project), as: UTF8.self)
        #expect(!json.contains("channels") && !json.contains("overlay"))
        // and an odd record is none, never a project that won't open
        var obj = try JSONSerialization.jsonObject(with: GelProject.encoder().encode(pkg.project)) as! [String: Any]
        var strips = obj["strips"] as! [[String: Any]]
        strips[0]["overlay"] = ["red": 5]
        obj["strips"] = strips
        let odd = try GelProject.decoder().decode(GelProject.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(odd.strips[0].overlay == nil)
    }

    @Test func theExportNoteSaysWhatItWasMadeFrom() throws {
        var pkg = try pair()
        pkg.project.display.black = 6.0 / 65535; pkg.project.display.white = 23424.0 / 65535
        pkg.project.strips[0].display.black = 4.0 / 65535; pkg.project.strips[0].display.white = 369.0 / 65535
        try pkg.addOverlay(red: nil, green: 1)
        let w = WorkingImage(source: try pkg.decodeMain(), project: pkg.project)
        var fig = StackedFigure(project: pkg.project, main: w, strips: try StackedFigure.stripImages(pkg))
        let note = fig.info().description
        #expect(note.contains("Gel 3 was made by GelScribe from S_700.png (red) and S_800.png (green), their levels unchanged."))
        #expect(note.contains("display range red 6–23424, green 4–369, blue 0–65535 of 65535"))
        #expect(!note.contains("\u{2014}"))   // no em dash
        pkg.project.exportFileNames = false
        fig = StackedFigure(project: pkg.project, main: w, strips: try StackedFigure.stripImages(pkg))
        let hidden = fig.info().description
        #expect(!hidden.contains("S_700") && hidden.contains("from the scan with sha256 \(sha(pkg.imageData)) (red)"))
    }

    @Test func everyRefusal() throws {
        var pkg = try pair()
        let before = pkg.project
        #expect(failure { try pkg.addOverlay(red: nil, green: nil) } == "The overlay needs two different gels; gel 1 was given for both red and green.")
        #expect(failure { try pkg.addOverlay(red: 1, green: 1) } == "The overlay needs two different gels; gel 2 was given for both red and green.")
        #expect(failure { try pkg.addOverlay(red: nil, green: 5) } == "The overlay needs two of the project's gels.")
        try pkg.addStrip(imageData: colorScan(width: 120, height: 80), imageName: "colour.png")
        #expect(failure { try pkg.addOverlay(red: 2, green: nil) } == "Gel 3 is a color image. An overlay is made from two gray scans.")
        #expect(failure { try pkg.addOverlay(red: nil, green: 2) } == "Gel 3 is a color image. An overlay is made from two gray scans.")
        try pkg.addStrip(imageData: scan800(121, 80), imageName: "wide.png")
        #expect(failure { try pkg.addOverlay(red: nil, green: 3) } == "Gel 1 is 120×80 pixels and gel 4 121×80. An overlay needs two scans of the same size.")
        pkg.stripImages["S_800.png"] = Data("not an image".utf8)
        #expect(failure { try pkg.addOverlay(red: nil, green: 1) } == "Gel 2's image (S_800.png) can't be read.")
        #expect(pkg.project.strips.count == before.strips.count + 2)   // nothing was added by any of them
    }

    /// The overlay's piece in the figure is the red gel's: the same columns, rows, size and alignment.
    private func samePlace(_ pkg: GelPackage, red: Int?, overlay k: Int) throws {
        let p = pkg.project
        let main = p.workingSize(width: 120, height: 80)
        let sizes: [(width: Int, height: Int)?] = p.strips.indices.map { i in p.stripProject(i + 1).workingSize(width: 120, height: 80) }
        let g = StackGeometry(project: p, mainWidth: main.width, mainHeight: main.height, stripSizes: sizes)
        let a = try #require(g.piece(strip: red)), b = try #require(g.piece(strip: k))
        #expect(abs((a.right - a.left) - (b.right - b.left)) < 1e-9 && a.bottom - a.top == b.bottom - b.top)
        #expect(a.sourceLeft == b.sourceLeft && a.sourceRight == b.sourceRight && a.sourceTop == b.sourceTop)
        #expect(a.scale == b.scale && a.width == b.width && a.height == b.height)
        if p.isSideBySide { #expect(a.top == b.top && a.bottom == b.bottom) } else { #expect(a.left == b.left && a.shift == b.shift) }
        // and the pixels: the overlay's red channel is the red gel as the figure shows it. Rotation resamples a gray gel in floating point
        // and a colour one in 16-bit integers, a level apart at most, which a steep range (here about 200 levels across 255) shows as 2
        // a red gel that keeps its original pixels exports them unmapped, so it is compared as it is shown: unrotated, mapped
        func project(_ s: Int?) -> GelProject {
            var q = s.map(p.stripProject) ?? p
            q.crop = nil
            if q.strict { q.strict = false; q.rotateDeg = 0 }
            return q
        }
        let wa = WorkingImage(source: try red.map(pkg.decodeStrip) ?? pkg.decodeMain(), project: project(red))
        let wb = WorkingImage(source: try pkg.decodeStrip(k), project: project(k))
        let ga = RawPixels(try #require(wa.figureImage(project: project(red)))), gb = RawPixels(try #require(wb.figureImage(project: project(k))))
        #expect(ga.width == gb.width && ga.height == gb.height)
        let gray = ga.region(x: 0, y: 0, w: ga.width, h: ga.height, channels: 1)
        let rgb = gb.region(x: 0, y: 0, w: gb.width, h: gb.height, channels: 3)
        let off = gray.indices.map { abs(Int(gray[$0]) - Int(rgb[$0 * 3])) }.max() ?? 0
        #expect(off <= (project(red).effectiveRotation == 0 ? 0 : 2))
    }

    @Test func itLinesUpWithTheRedGelWhenThatHasTheLanes() throws {
        for side in [false, true] {
            var pkg = try pair()
            if side { GelOps.setArrangement(&pkg.project, .sideBySide) }
            pkg.project.strict = false
            pkg.project.fillMode = .white
            pkg.project.turn = 1; pkg.project.flip = .horizontal
            pkg.project.rotateDeg = 3
            pkg.project.crop = PixelRect(x0: 10.4, y0: 12.6, x1: 70.2, y1: 100.5)
            if !side { pkg.project.mainShift = 7 }
            pkg.project.display.black = 0.05; pkg.project.display.white = 0.3
            GelOps.setDividers(&pkg.project, xs: [30, 50], imageWidth: 80, imageHeight: 120)
            let k = try pkg.addOverlay(red: nil, green: 1)
            let s = pkg.project.strips[k - 1]
            #expect(s.turn == 1 && s.flip == .horizontal && s.rotateDeg == 3 && s.scale == 1 && s.shift == (side ? 0 : 7))
            #expect(s.left == 10 && s.top == 12 && s.right == 71 && s.bottom == 101)   // the crop's whole pixels
            #expect(s.lanes == (side ? pkg.project.lanes : nil))
            #expect(pkg.project.laneAlignment(k).shift == 0 || side)
            try samePlace(pkg, red: nil, overlay: k)
        }
    }

    @Test func itLinesUpWithARedGelThatIsAStrip() throws {
        for side in [false, true] {
            for keeps in [false, true] {
                var pkg = try pair()
                // green is a third gel: with the gel with the lanes in the overlay, that one would be the reference
                let green = try pkg.addStrip(imageData: scan700(), imageName: "T.png")
                pkg.project.strips[0].sameScanAs = nil   // nor is it linked with it as the other channel
                if side { GelOps.setArrangement(&pkg.project, .sideBySide) }
                pkg.project.fillMode = .white
                pkg.project.strips[0].strict = keeps
                pkg.project.strips[0].turn = 2; pkg.project.strips[0].flip = .vertical
                pkg.project.strips[0].rotateDeg = -2
                pkg.project.strips[0].top = 5; pkg.project.strips[0].bottom = 70
                pkg.project.strips[0].left = 3; pkg.project.strips[0].right = 100
                pkg.project.strips[0].shift = 4.5; pkg.project.strips[0].scale = 1.05
                pkg.project.strips[0].lanes = Lanes(centers: [20, 60], width: 30)
                pkg.project.strips[0].display.black = 0.001; pkg.project.strips[0].display.white = 0.004
                let k = try pkg.addOverlay(red: 1, green: green)
                let s = pkg.project.strips[k - 1]
                #expect(s.turn == 2 && s.flip == .vertical && s.top == 5 && s.bottom == 70 && s.left == 3 && s.right == 100)
                #expect(s.lanes == Lanes(centers: [20, 60], width: 30))
                // what applies to the red gel's pixels: a gel that keeps them has no rotation, a whole-pixel shift and no stretch
                #expect(s.rotateDeg == (keeps ? 0 : -2) && s.shift == (keeps ? 5 : 4.5) && s.scale == (keeps ? 1 : 1.05))
                try samePlace(pkg, red: 1, overlay: k)
            }
        }
    }
}

@Suite(.enabled(if: hasCLI, "needs the built gelscribe")) struct OverlayCommandLine {
    @Test func addOverlayAfterAddGel() throws {
        let b = try Bench()
        try scan700().write(to: b.file("S_700.png"))
        try scan800().write(to: b.file("S_800.png"))
        #expect(try b.run("new", "S_700.png", "-o", "P.gelscribe").status == 0)
        let r = try b.run("edit", "P.gelscribe", "--add-gel", "S_800.png", "--add-overlay", "1,2")
        #expect(r.status == 0, "\(r.err)")
        #expect(r.err.contains("gel 3: S_700+800.tif, gel 1 in red and gel 2 in green"))
        let strips = try #require(try b.json("P.gelscribe")["strips"] as? [[String: Any]])
        #expect(strips.count == 2 && strips[1]["image"] as? String == "S_700+800.tif" && strips[1]["strict"] as? Bool == false)
        let o = try #require(strips[1]["overlay"] as? [String: Any])
        #expect(o["red"] as? String == "S_700.png" && o["green"] as? String == "S_800.png")
        #expect(o["red_sha256"] as? String == sha(try Data(contentsOf: b.file("S_700.png"))))
        let display = try #require(strips[1]["display"] as? [String: Any])
        #expect((display["channels"] as? [String: Any]).map { Set($0.keys) } == ["red", "green"])
        #expect(FileManager.default.fileExists(atPath: b.file("P.gelscribe/S_700+800.tif").path))
        let v = try b.run("verify", "P.gelscribe")
        #expect(v.status == 0 && v.out.contains("Gel 3 was made by GelScribe from S_700.png (red) and S_800.png (green)"))
        #expect(try b.run("render", "P.gelscribe", "--formats", "png").status == 0)
        // red and green the other way round, from gels already there
        #expect(try b.run("edit", "P.gelscribe", "--add-overlay", "2,1").status == 0)
        #expect((try b.json("P.gelscribe")["strips"] as? [[String: Any]])?.last?["image"] as? String == "S_800+700.tif")
    }

    @Test func mistakesAreRefusedAndChangeNothing() throws {
        let b = try Bench()
        try b.twoGels()
        let before = try b.projectBytes("P.gelscribe")
        for (bad, says) in [("1,1", "two different gels"), ("1", "two gel numbers"), ("1,2,3", "two gel numbers"), ("x,2", "two gel numbers"),
                            ("1,9", "there's no gel 9"), ("1,2", "Gel 1 is 620×160 pixels and gel 2 700×220")] {
            let r = try b.run("edit", "P.gelscribe", "--add-overlay", bad)
            #expect(r.status == 1 && !r.crashed && r.err.contains(says) && r.err.split(separator: "\n").count == 1, "\(bad): \(r.err)")
        }
        #expect(try b.projectBytes("P.gelscribe") == before)
    }
}
